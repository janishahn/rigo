import AVFoundation
import SwiftUI
import TranscribeKit
import UserNotifications

@Observable @MainActor
final class Transcriber {
    struct Job {
        enum Kind { case transcription, dictionaryCheck, laughter, smoothing }
        var kind = Kind.transcription
        var checking: [String] = []
        var cleanup = false
        var stage = Pipeline.Stage.preparing
        var download: Pipeline.Download?
        var speakers: Double?
        var draft: Transcript?
        var stepSince: (date: Date, fraction: Double)?
        var progressed: (date: Date, fraction: Double)?
    }

    enum Failure: Equatable {
        case noSpeech
        case download(String)
        case unreadable
        case failed(String)
    }

    enum DictionaryFailure {
        case missingRecording
        case search(String)
    }

    nonisolated static let cleanupKey = "cleanup"
    nonisolated static var cleanup: Bool { UserDefaults.standard.object(forKey: cleanupKey) as? Bool ?? true }

    static func removeSwitchedOffModels() async {
        await Turns.shared.take()
        defer { Turns.shared.give() }
        let cleanup = cleanup
        await Task.detached(priority: .utility) {
            Pipeline.removeSwitchedOffModels(cleanup: cleanup)
        }.value
    }

    private(set) var running: (id: UUID, job: Job)?
    private(set) var failures: [UUID: Failure] = [:]
    private(set) var finished: Set<UUID> = []
    private(set) var dictionaryFailures: [UUID: [String: DictionaryFailure]] = [:]
    private var unheard: Set<UUID> = []
    private(set) var toSmooth: [UUID] = []
    private(set) var smoothingFailures: [UUID: String] = [:]
    private var task: Task<Void, Never>?
    private var current: (id: UUID, task: Task<Void, Never>)?
    private var stopped = false

    weak var document: ProjectDocument?
    var undoManager: UndoManager?
    var windowClosed = false

    var transcribing: Bool {
        document?.project.interviews.contains { $0.queued != nil && failures[$0.id] == nil } == true
    }

    func job(_ id: UUID) -> Job? {
        running?.id == id ? running?.job : nil
    }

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

    func dictionaryChanged() {
        for (id, failed) in dictionaryFailures {
            let terms = document?.dictionary(of: id) ?? []
            dictionaryFailures[id] = failed.filter { terms.contains($0.key) }
        }
        start()
    }

    func stop() {
        stopped = true
        current?.task.cancel()
    }

    func remove(_ id: UUID) {
        if current?.id == id { current?.task.cancel() }
        failures[id] = nil
        dictionaryFailures[id] = nil
        document?.remove(id, undoManager: undoManager)
    }

    func smooth(_ id: UUID) {
        smoothingFailures[id] = nil
        if !toSmooth.contains(id), running?.id != id || running?.job.kind != .smoothing { toSmooth.append(id) }
        start()
    }

    func stopSmoothing(_ id: UUID) {
        toSmooth.removeAll { $0 == id }
        if running?.id == id, running?.job.kind == .smoothing { current?.task.cancel() }
    }

    func retry(_ id: UUID) {
        if job(id)?.kind == .dictionaryCheck { current?.task.cancel() }
        dictionaryFailures[id] = nil
        failures[id] = nil
        start()
    }

    func retry(_ term: String, in id: UUID) {
        dictionaryFailures[id]?[term] = nil
        start()
    }

    func dismissFinished(_ id: UUID) {
        finished.remove(id)
    }

    private func next() -> Interview? {
        document?.project.interviews.filter { $0.queued != nil && failures[$0.id] == nil }.min { $0.added < $1.added }
    }

    private func nextCheck() -> (UUID, [String])? {
        guard let project = document?.project else { return nil }
        for interview in project.interviews.reversed() {
            guard let transcript = project.transcripts[interview.id] else { continue }
            let failed = dictionaryFailures[interview.id]
            let terms = interview.dictionary.filter { failed?[$0] == nil && !transcript.judgedTerms.contains($0) }
            if !terms.isEmpty { return (interview.id, terms) }
        }
        return nil
    }

    private func nextLaughter() -> UUID? {
        guard let project = document?.project else { return nil }
        return project.interviews.reversed().first {
            !unheard.contains($0.id) && project.transcripts[$0.id].map { $0.laughs == nil } == true
        }?.id
    }

    private func transcribe(_ interview: Interview) async {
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
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        let cleanup = Self.cleanup
        running = (interview.id, Job(cleanup: cleanup))
        defer { running = nil }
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
            var transcript = try await Pipeline.transcribe(url, terms: terms, cleanup: cleanup) {
                reported.yield($0)
            }
            guard !Task.isCancelled else { return }
            transcript.recordingBookmark = stale ? (try? url.bookmarkData()) : bookmark
            transcript.judgedTerms = terms
            if transcript.words.isEmpty {
                failures[interview.id] = .noSpeech
            } else {
                document.finish(interview.id, with: transcript, undoManager: undoManager)
                finished.insert(interview.id)
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    finished.remove(interview.id)
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            failures[interview.id] =
                error is Pipeline.DownloadFailed ? .download(error.localizedDescription) : .failed(error.localizedDescription)
        }
        guard !NSApp.isActive else { return }
        let content = UNMutableNotificationContent()
        content.title = interview.title
        content.body = failures[interview.id] == nil ? String(localized: "Transcribed.") : String(localized: "Couldn’t be transcribed.")
        content.sound = .default
        let request = UNNotificationRequest(identifier: interview.id.uuidString, content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }

    private func check(_ id: UUID, for terms: [String]) async {
        guard let document, let transcript = document.project.transcripts[id] else { return }
        var stale = false
        guard let bookmark = transcript.recordingBookmark,
            let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale),
            FileManager.default.isReadableFile(atPath: url.path)
        else {
            for term in terms { dictionaryFailures[id, default: [:]][term] = .missingRecording }
            return
        }
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Checking a recording")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        running = (id, Job(kind: .dictionaryCheck, checking: terms))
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
            guard !Task.isCancelled else { return }
            let dictionary = document.dictionary(of: id)
            for term in terms where dictionary.contains(term) {
                dictionaryFailures[id, default: [:]][term] = .search(error.localizedDescription)
            }
        }
    }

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
        running!.job.stage = stage
        if !stage.isSameStep(as: previous) || running!.job.stepSince == nil {
            running!.job.stepSince = stage.fraction.map { (.now, $0) }
            running!.job.progressed = running!.job.stepSince
        } else if let fraction = stage.fraction, fraction > running!.job.progressed?.fraction ?? 0 {
            running!.job.progressed = (.now, fraction)
        }
    }
}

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
    var fraction: Double? { stage.fraction }

    var secondsLeft: Double? {
        guard let since = stepSince, let last = progressed else { return nil }
        let elapsed = last.date.timeIntervalSince(since.date), done = last.fraction - since.fraction
        guard elapsed > 2, done >= 0.2 * (1 - since.fraction) else { return nil }
        return max(0, (1 - last.fraction) / done * elapsed - Date.now.timeIntervalSince(last.date))
    }
}

extension Pipeline.Stage {
    var fraction: Double? {
        switch self {
        case .transcribing(let fraction), .downloadingSmoothing(let fraction): fraction
        case .findingSpeakers(let fraction), .cleaningUp(let fraction), .smoothing(let fraction): fraction
        case .preparing: nil
        }
    }

    var isWords: Bool {
        if case .transcribing = self { true } else { false }
    }

    func isSameStep(as other: Self) -> Bool {
        switch (self, other) {
        case (.preparing, .preparing), (.transcribing, .transcribing), (.findingSpeakers, .findingSpeakers),
            (.cleaningUp, .cleaningUp), (.downloadingSmoothing, .downloadingSmoothing), (.smoothing, .smoothing):
            true
        default:
            false
        }
    }
}
