import AVFoundation
import SwiftUI
import TranscribeKit
import UserNotifications

/// Transcribes a project's queued recordings, the oldest first, with Apple's recognizer as a second opinion on the words
/// and, when the setting is on, Cohere Transcribe on the passages Parakeet is least sure of; then checks transcribed
/// interviews for terms added to their dictionaries since, and listens for laughter in those transcribed before laughter
/// was. It goes on after the user closes the window, which only hides until the recordings are done
/// (`HidesWhileTranscribing`). Queued recordings stay in the project, so quitting pauses the queue and opening the
/// project again resumes it.
@Observable @MainActor
final class Transcriber {
    /// A transcription, a check for new dictionary terms, or listening for laughter, under way.
    struct Job {
        enum Kind { case transcription, dictionaryCheck, laughter, smoothing }
        var kind = Kind.transcription
        /// Whether Cohere Transcribe transcribes the unclear passages again.
        var cohere = false
        /// Whether the transcript is cleaned up for reading.
        var cleanup = false
        /// Whether the transcript is smoothed after the cleanup.
        var smooth = false
        var stage = Pipeline.Stage.preparing
        /// The model downloading, beside the stage or before it.
        var download: Pipeline.Download?
        /// How far the speaker model has got, reading the recording included, which it does from the start.
        var speakers: Double?
        /// The transcript before its cleanup, once the words and speakers are done.
        var draft: Transcript?
        /// Whether the cleanup changed the transcript, once it is done.
        var cleanedUp: Bool?
        /// When the step under way started to report its progress, and how far it had got then, for the time left.
        var stepSince: (date: Date, fraction: Double)?
        /// When the step last got further, and how far.
        var progressed: (date: Date, fraction: Double)?
    }

    enum Failure: Equatable {
        case noSpeech
        /// The models could not be downloaded, most likely because there is no connection.
        case download(String)
        case unreadable
        case failed(String)
    }

    /// The setting for Cohere Transcribe (`Cohere` in TranscribeKit). It takes about 4 GB of memory while it runs, so it
    /// is on by default only with more than 8 GB, and it downloads only when on.
    nonisolated static let cohereKey = "cohere"
    nonisolated static let cohereByDefault = ProcessInfo.processInfo.physicalMemory > 8 << 30
    nonisolated static var cohere: Bool { UserDefaults.standard.object(forKey: cohereKey) as? Bool ?? cohereByDefault }
    /// The setting for the cleanup (`Cleanup` in TranscribeKit), on by default.
    nonisolated static let cleanupKey = "cleanup"
    nonisolated static var cleanup: Bool { UserDefaults.standard.object(forKey: cleanupKey) as? Bool ?? true }
    /// The setting for the smoothing (`Smoother` in TranscribeKit), off by default: it changes what was said a few
    /// times per 1,000 words.
    nonisolated static let smoothKey = "smooth"
    nonisolated static var smooth: Bool { UserDefaults.standard.object(forKey: smoothKey) as? Bool ?? false }

    /// Deletes the models of the settings that are off, once no job uses a model: it waits for its turn, as a job does.
    static func removeSwitchedOffModels() async {
        await Turns.shared.take()
        defer { Turns.shared.give() }
        let (cohere, cleanup) = (cohere, cleanup)
        await Task.detached(priority: .utility) {
            Pipeline.removeSwitchedOffModels(cohere: cohere, cleanup: cleanup)
        }.value
    }

    private(set) var running: (id: UUID, job: Job)?
    private(set) var failures: [UUID: Failure] = [:]
    /// Interviews that finished a moment ago, for a moment of "done" before the transcript opens.
    private(set) var finished: Set<UUID> = []
    /// Interviews whose recording could not be checked for their dictionary, left alone until a dictionary changes.
    private var uncheckable: Set<UUID> = []
    /// Interviews whose recording could not be listened to for laughter, left alone while the window is open.
    private var unheard: Set<UUID> = []
    /// Transcribed interviews to smooth, the first asked first, as their Smooth asked.
    private(set) var toSmooth: [UUID] = []
    /// Why smoothing an interview failed, by interview, until it is asked again.
    private(set) var smoothingFailures: [UUID: String] = [:]
    private var task: Task<Void, Never>?
    /// The queue's job under way and its interview, which removing the interview cancels, and not the queue.
    private var current: (id: UUID, task: Task<Void, Never>)?
    private var stopped = false

    weak var document: ProjectDocument?
    var undoManager: UndoManager?
    /// Whether the user closed the window, which hides while recordings wait.
    var windowClosed = false

    /// Whether recordings wait that it can transcribe.
    var transcribing: Bool {
        document?.project.interviews.contains { $0.queued != nil && failures[$0.id] == nil } == true
    }

    func job(_ id: UUID) -> Job? {
        running?.id == id ? running?.job : nil
    }

    /// Starts working through the queue unless it already is.
    func start() {
        stopped = false
        guard task == nil else { return }
        task = Task {
            while !stopped {
                await Turns.shared.take()
                defer { Turns.shared.give() }
                let id: UUID, job: Task<Void, Never>
                if stopped {
                    break
                } else if let next = next() {
                    (id, job) = (next.id, Task { await transcribe(next) })
                } else if let smoothed = toSmooth.first {
                    // Running from the same turn it leaves the queue, so the interview never looks idle in between.
                    toSmooth.removeFirst()
                    running = (smoothed, Job(kind: .smoothing))
                    (id, job) = (smoothed, Task { await smooth(smoothed) })
                } else if let (checked, terms) = nextCheck() {
                    (id, job) = (checked, Task { await check(checked, for: terms) })
                } else if let heard = nextLaughter() {
                    (id, job) = (heard, Task { await listen(heard) })
                } else {
                    break
                }
                current = (id, job)
                await job.value
                current = nil
            }
            task = nil
        }
    }

    /// A dictionary changed: its interview gets checked for the new terms, and so do those that could not be before.
    func dictionaryChanged() {
        uncheckable = []
        start()
    }

    /// Stops when the window closes for good; the current recording starts over next time.
    func stop() {
        stopped = true
        current?.task.cancel()
    }

    /// Removes an interview, stopping its transcription if it is running.
    func remove(_ id: UUID) {
        if current?.id == id { current?.task.cancel() }
        failures[id] = nil
        document?.remove(id, undoManager: undoManager)
    }

    /// Smooths a transcribed interview, after the recordings waiting to be transcribed.
    func smooth(_ id: UUID) {
        smoothingFailures[id] = nil
        if !toSmooth.contains(id), running?.id != id || running?.job.kind != .smoothing { toSmooth.append(id) }
        start()
    }

    /// Stops smoothing an interview, or takes it out of the queue.
    func stopSmoothing(_ id: UUID) {
        toSmooth.removeAll { $0 == id }
        if running?.id == id, running?.job.kind == .smoothing { current?.task.cancel() }
    }

    func retry(_ id: UUID) {
        failures[id] = nil
        start()
    }

    func dismissFinished(_ id: UUID) {
        finished.remove(id)
    }

    private func next() -> Interview? {
        document?.project.interviews.filter { $0.queued != nil && failures[$0.id] == nil }.min { $0.added < $1.added }
    }

    /// A transcribed interview, the oldest first, with terms in its dictionary it was not checked for.
    private func nextCheck() -> (UUID, [String])? {
        guard let project = document?.project else { return nil }
        for interview in project.interviews.reversed() where !uncheckable.contains(interview.id) {
            guard let transcript = project.transcripts[interview.id] else { continue }
            let terms = interview.dictionary.filter { !transcript.judgedTerms.contains($0) }
            if !terms.isEmpty { return (interview.id, terms) }
        }
        return nil
    }

    /// A transcribed interview, the oldest first, that has not been listened to for laughter.
    private func nextLaughter() -> UUID? {
        guard let project = document?.project else { return nil }
        return project.interviews.reversed().first {
            !unheard.contains($0.id) && project.transcripts[$0.id].map { $0.laughs == nil } == true
        }?.id
    }

    private func transcribe(_ interview: Interview) async {
        // Removed or the window closed before the job started.
        guard let document, let recording = interview.queued, !Task.isCancelled else { return }
        var stale = false
        guard let bookmark = recording.bookmark,
            let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        else {
            failures[interview.id] = .unreadable
            return
        }
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Transcribing a recording")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        // macOS asks the first time whether the app may say when a transcription is done.
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        let cohere = Self.cohere, cleanup = Self.cleanup, smooth = Self.smooth
        running = (interview.id, Job(cohere: cohere, cleanup: cleanup, smooth: smooth))
        defer { running = nil }
        // The pipeline reports stages from its own threads; the stream keeps them in order.
        let (reports, reported) = AsyncStream.makeStream(of: Pipeline.Report.self)
        let reader = Task {
            for await report in reports { self.report(report, for: interview.id) }
        }
        defer {
            reported.finish()
            reader.cancel()
        }
        do {
            let terms = interview.dictionary
            var transcript = try await Pipeline.transcribe(
                url, terms: terms, cohere: cohere, secondOpinion: true, cleanup: cleanup
            ) {
                reported.yield($0)
            }
            running?.job.cleanedUp = transcript.cleanup != nil
            // A smoothing that fails leaves the transcript as cleaned up, and says why, as Smooth does.
            if smooth, transcript.language == .german {
                do {
                    transcript.smoothing = try await Pipeline.smoothing(of: transcript) { reported.yield(.stage($0)) }
                } catch {
                    if !Task.isCancelled { smoothingFailures[interview.id] = error.localizedDescription }
                }
            }
            // Stopped or removed: the pipeline does not always notice, and the recording starts over next time.
            guard !Task.isCancelled else { return }
            transcript.recordingBookmark = stale ? (try? url.bookmarkData()) : bookmark
            transcript.judgedTerms = terms
            if transcript.words.isEmpty {
                failures[interview.id] = .noSpeech
            } else {
                document.finish(interview.id, with: transcript, undoManager: undoManager)
                // "Done" shows only to someone watching it finish; later the transcript opens directly.
                finished.insert(interview.id)
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    finished.remove(interview.id)
                }
            }
        } catch {
            // Cancelling can surface as FluidAudio's own errors.
            guard !Task.isCancelled else { return }
            failures[interview.id] =
                error is Pipeline.DownloadFailed ? .download(error.localizedDescription) : .failed(error.localizedDescription)
        }
        // Someone who went to another app while it transcribed hears that it is done.
        guard !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = interview.title
        content.body =
            failures[interview.id] != nil ? String(localized: "Couldn’t be transcribed.")
            : smoothingFailures[interview.id] != nil ? String(localized: "Transcribed, but couldn’t be smoothed.")
            : String(localized: "Transcribed.")
        content.sound = .default
        let request = UNNotificationRequest(identifier: interview.id.uuidString, content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }

    /// Checks a transcribed interview's recording for dictionary terms. It is transcribed again, which takes a few
    /// seconds per ten minutes, because the judge listens to the speech model's view of the audio.
    private func check(_ id: UUID, for terms: [String]) async {
        guard let document, let transcript = document.project.transcripts[id] else { return }
        var stale = false
        guard let bookmark = transcript.recordingBookmark,
            let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        else {
            uncheckable.insert(id)
            return
        }
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Checking a recording")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        running = (id, Job(kind: .dictionaryCheck))
        defer { running = nil }
        let (reports, reported) = AsyncStream.makeStream(of: Pipeline.Report.self)
        let reader = Task {
            for await report in reports { self.report(report, for: id) }
        }
        defer {
            reported.finish()
            reader.cancel()
        }
        do {
            let matches = try await Pipeline.judge(url, words: transcript.words, terms: terms) { reported.yield($0) }
            guard !Task.isCancelled else { return }
            document.addMatches(matches, checked: terms, to: id, undoManager: undoManager)
        } catch {
            if !Task.isCancelled { uncheckable.insert(id) }
        }
    }

    /// Smooths a transcribed interview (`Smoother`), downloading the model the first time. Its corrected paragraphs
    /// stay as they are.
    private func smooth(_ id: UUID) async {
        defer { running = nil }
        guard let document, let transcript = document.project.transcripts[id], transcript.smoothing == nil else { return }
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Smoothing a transcript")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let (reports, reported) = AsyncStream.makeStream(of: Pipeline.Report.self)
        let reader = Task {
            for await report in reports { self.report(report, for: id) }
        }
        defer {
            reported.finish()
            reader.cancel()
        }
        do {
            let smoothing = try await Pipeline.smoothing(of: transcript) { reported.yield(.stage($0)) }
            guard !Task.isCancelled else { return }
            document.setSmoothing(smoothing, of: id, undoManager: undoManager)
        } catch {
            if !Task.isCancelled { smoothingFailures[id] = error.localizedDescription }
        }
    }

    /// Listens for laughter in a transcribed interview's recording; it takes a few seconds.
    private func listen(_ id: UUID) async {
        guard let document, let transcript = document.project.transcripts[id] else { return }
        var stale = false
        guard let bookmark = transcript.recordingBookmark,
            let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        else {
            unheard.insert(id)
            return
        }
        running = (id, Job(kind: .laughter))
        defer { running = nil }
        // Off the main actor: the classifier reads the recording as it goes.
        let listening = Task.detached {
            return try? Laughter.laughs(in: url)
        }
        let laughs = await withTaskCancellationHandler { await listening.value } onCancel: { listening.cancel() }
        guard !Task.isCancelled else { return }
        if let laughs {
            document.setLaughs(laughs, of: id, undoManager: undoManager)
        } else {
            unheard.insert(id)
        }
    }

    private func report(_ report: Pipeline.Report, for id: UUID) {
        guard running?.id == id else { return }
        let stage: Pipeline.Stage
        switch report {
        case .stage(let reported): stage = reported
        case .download(let download):
            running!.job.download = download
            return
        case .speakers(let fraction):
            running!.job.speakers = fraction
            return
        case .draft(let draft):
            running!.job.draft = draft
            return
        }
        let previous = running!.job.stage
        // The words' step never goes back, also when Apple starts again in another language than the first minute's.
        var next = running!.job
        next.stage = stage
        if stage.isWords, previous.isWords, let before = running!.job.fraction, let after = next.fraction, after < before {
            return
        }
        running!.job.stage = stage
        // The time left is the stage's own: a part of the words' step goes at its own pace to its own end.
        if !stage.isSameStep(as: previous) || running!.job.stepSince == nil {
            running!.job.stepSince = stage.fraction.map { (.now, $0) }
            running!.job.progressed = running!.job.stepSince
        } else if let fraction = stage.fraction, fraction > running!.job.progressed?.fraction ?? 0 {
            running!.job.progressed = (.now, fraction)
        }
    }
}

/// Lets the windows' transcribers run one job at a time, in turn: each takes gigabytes of memory.
@MainActor
final class Turns {
    static let shared = Turns()
    private var taken = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func take() async {
        guard taken else {
            taken = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func give() {
        if waiting.isEmpty { taken = false } else { waiting.removeFirst().resume() }
    }
}

extension Transcriber.Job {
    /// How far the step under way has got. A transcription's words are one step: Parakeet's transcription is its first
    /// 75 %, what Apple's recognizer has left to hear the next 10 %, and Cohere's the rest.
    var fraction: Double? {
        guard kind == .transcription else { return stage.fraction }
        switch stage {
        case .transcribing(let fraction): return 0.75 * fraction
        case .checkingWords(let fraction): return 0.75 + 0.1 * (fraction ?? 0)
        case .retranscribing(let fraction): return 0.85 + 0.15 * (fraction ?? 0)
        default: return stage.fraction
        }
    }

    /// Seconds left of the stage under way, a part of the words' step on its own: its pace since it started, counted
    /// down between reports. Only once a fifth of it is done: the steps start slowly, and earlier estimates came out up
    /// to twice too long.
    var secondsLeft: Double? {
        guard let since = stepSince, let last = progressed else { return nil }
        let elapsed = last.date.timeIntervalSince(since.date), done = last.fraction - since.fraction
        guard elapsed > 2, done >= 0.2 * (1 - since.fraction) else { return nil }
        return max(0, (1 - last.fraction) / done * elapsed - Date.now.timeIntervalSince(last.date))
    }
}

extension Pipeline.Stage {
    /// How far a step that reports its progress has got.
    var fraction: Double? {
        switch self {
        case .transcribing(let fraction), .downloadingSmoothing(let fraction): fraction
        case .retranscribing(let fraction), .findingSpeakers(let fraction), .checkingWords(let fraction),
            .cleaningUp(let fraction), .smoothing(let fraction):
            fraction
        case .preparing: nil
        }
    }

    /// Whether the stage is a part of the words' step: Parakeet's transcription, Apple's second opinion or Cohere's.
    var isWords: Bool {
        switch self {
        case .transcribing, .checkingWords, .retranscribing: true
        default: false
        }
    }

    /// Whether two stages are the same step, whatever their progress. The parts of the words' step count apart, so
    /// each one's pace gives the time left.
    func isSameStep(as other: Self) -> Bool {
        switch (self, other) {
        case (.preparing, .preparing), (.transcribing, .transcribing), (.checkingWords, .checkingWords),
            (.retranscribing, .retranscribing), (.findingSpeakers, .findingSpeakers), (.cleaningUp, .cleaningUp),
            (.downloadingSmoothing, .downloadingSmoothing), (.smoothing, .smoothing):
            true
        default:
            false
        }
    }
}
