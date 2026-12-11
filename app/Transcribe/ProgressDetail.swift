import AVFoundation
import SwiftUI
import TranscribeKit

// MARK: - Transcribing

/// An interview on its way to a transcript: one picture built up as the steps go (the recording's waveform as it is
/// read, inked by the words, in the speakers' colours once they are known, beside a small page of the transcript to be),
/// a line that says what runs and how long it will take, and the steps, ticked off as they finish. A model downloading
/// shows on a quiet line above the picture.
struct ProgressDetail: View {
    @ObservedObject var document: ProjectDocument
    let interview: Interview
    let transcriber: Transcriber
    /// Removes the interview as the sidebar's Remove does.
    let remove: () -> Void
    /// Asks where the missing recording is now.
    let locate: () -> Void
    /// Whether a model this transcription needs was missing, so the download line keeps its place.
    @State private var downloads = false
    /// The settings of the transcription under way or just finished, as the settings may change meanwhile.
    @State private var settings: (cleanup: Bool, smooth: Bool)?
    @State private var levels: [Float]?
    /// Who speaks when and where the words to check are, from the transcript before its cleanup, or the finished one
    /// for a page opened after: kept once known, so the picture does not change when the cleanup is done.
    @State private var drawn: (spans: [SpeakerSpan], marks: [(time: TimeInterval, kind: Mark.Kind)])?
    /// The height the title, picture, steps and buttons need, so a short window keeps the buttons in view.
    @State private var contentHeight: CGFloat = 0
    /// The steps done when the page last updated, nil before it shows: only a step done since draws its tick.
    @State private var wereDone: Set<Step>?

    /// The download size of the speaker model, of Parakeet, of its dictionary judge, and of the cleanup model.
    nonisolated static let speakerMegabytes = Pipeline.speakerModelBytes / 1e6
    nonisolated static let parakeetMegabytes = 630.0
    nonisolated static let judgeMegabytes = 36.0
    nonisolated static let cleanupMegabytes = 580.0
    nonisolated static let smoothingMegabytes = 5200.0

    /// The words are the speech model's transcription; the speakers run beside them.
    enum Step: CaseIterable { case words, speakers, cleanup, smooth }
    enum State { case todo, now, done, failed }

    var body: some View {
        let transcript = document.project.transcripts[interview.id]
        let duration = interview.queued?.duration ?? transcript?.duration ?? 0
        GeometryReader { proxy in
            // Scrolls in a window too short for it, which the page never makes taller.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(interview.title)
                        .font(.title2.weight(.semibold))
                    // The recording's length at the end of the waveform below.
                    HStack(spacing: Space.m) {
                        Text(interview.queued?.name ?? transcript?.recording ?? "")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(Self.length(duration))
                            .monospacedDigit()
                            .fixedSize()
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, Space.xxs)
                    .padding(.bottom, Space.xxl)
                    if downloads {
                        downloadLine
                            .padding(.bottom, Space.m)
                    }
                    // Updated every second, so the time left counts down between reports.
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(alignment: .leading, spacing: 0) {
                            VStack(alignment: .leading, spacing: Space.s) {
                                RecordingProgress(
                                    levels: levels, duration: duration, read: read, inked: inked, spans: drawn?.spans ?? [])
                                status()
                            }
                            HStack(alignment: .top, spacing: Space.xxl) {
                                PageOutline(
                                    levels: levels, duration: duration, inked: inked, spans: drawn?.spans ?? [],
                                    marks: drawn?.marks)
                                VStack(alignment: .leading, spacing: Space.m) {
                                    ForEach(steps, id: \.self) { step in
                                        row(step)
                                    }
                                }
                                // The page gives way first in a narrow window.
                                .frame(maxWidth: 260, alignment: .leading)
                                .layoutPriority(1)
                            }
                            .padding(.top, Space.xxl)
                        }
                    }
                    actions
                        .padding(.top, Space.xxl)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .padding(.horizontal, Space.page)
                // At a fixed height from the top, so steps and messages appearing below do not move the waveform. The height
                // is read in the same pass, so the first frame is in place. In a short window less, so the buttons stay in it.
                .padding(.top, max(Space.page, min(proxy.size.height * 0.22, proxy.size.height - contentHeight - Space.page)))
                .padding(.bottom, Space.page)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(nsColor: Palette.paper))
        .onChange(of: Set(Step.allCases.filter { state($0) == .done }), initial: true) { _, done in wereDone = done }
        .onChange(of: job?.stage, initial: true) { _, stage in
            guard let job else { return }
            settings = (job.cleanup, job.smooth)
            // A transcription that starts again draws its picture again, with the settings it runs with.
            if stage == .preparing, job.draft == nil {
                drawn = nil
                // A line the queued page kept stays, though another job has downloaded the models since.
                downloads = downloads || Self.missingModels(cleanup: job.cleanup)
            }
        }
        .onChange(of: job?.draft != nil, initial: true) { _, drafted in
            if drafted, let draft = job?.draft { draw(draft) }
        }
        .onChange(of: job?.download != nil) { _, downloading in
            if downloading { downloads = true }
        }
        .onChange(of: finished) { _, finished in
            // The transcript before its cleanup can come too late to be drawn when nothing follows it.
            if finished, drawn == nil, let transcript { draw(transcript) }
        }
        .task(id: interview.id) {
            settings = job.map { ($0.cleanup, $0.smooth) }
            if let transcript, transcriber.finished.contains(interview.id) { draw(transcript) }
            // Once the page shows, so the line does not appear when the transcription starts.
            downloads = interview.queued != nil && Self.missingModels(cleanup: settings?.cleanup ?? Transcriber.cleanup)
        }
        // Again once the missing recording was found, not when the queue lets go of it.
        .task(id: interview.queued?.bookmark) {
            guard interview.queued != nil || levels == nil else { return }
            let loaded = await Self.levels(of: interview.queued?.bookmark ?? transcript?.recordingBookmark)
            // Another interview may have been chosen while it was read.
            guard !Task.isCancelled else { return }
            levels = loaded
        }
        .task(id: transcriber.finished.contains(interview.id)) {
            // A moment of "done", then the transcript.
            guard transcriber.finished.contains(interview.id) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            transcriber.dismissFinished(interview.id)
        }
    }

    private var job: Transcriber.Job? { transcriber.job(interview.id) }
    private var failure: Transcriber.Failure? { transcriber.failures[interview.id] }
    private var finished: Bool { transcriber.finished.contains(interview.id) }

    /// Whether a model a transcription with these settings needs is not on the Mac. Parakeet and its judge are needed
    /// only in a language Cohere does not know, which the transcription finds out.
    static func missingModels(cleanup: Bool) -> Bool {
        !Pipeline.speechModelIsDownloaded || !Pipeline.speakerModelIsDownloaded || cleanup && !Pipeline.cleanupIsDownloaded
    }

    /// Keeps who speaks when and the words to check of a transcript, coloured as the project will colour it.
    private func draw(_ transcript: Transcript) {
        var transcript = transcript
        // The draft's clear dictionary matches are accepted when it is stored, so they are no words to check.
        transcript.acceptClearMatches()
        if transcript.speakerColors.isEmpty { transcript.speakerColors = Palette.colors(for: transcript.speakerCount) }
        drawn = (transcript.speakerSpans, transcript.review.filter(\.mark.needsCheck).map { ($0.time, $0.mark.kind) })
    }

    /// How much of the recording has been read: the first part of the speaker model's progress.
    private var read: Double {
        if finished { return 1 }
        return min(1, (job?.speakers ?? 0) / Pipeline.readShare)
    }

    /// How far the words are.
    private var inked: Double {
        if finished { return 1 }
        switch job?.stage {
        case .transcribing(let fraction): return fraction
        case .preparing, nil: return 0
        default: return 1
        }
    }

    /// The model downloading and how much of it is done, on a line kept in place for the whole transcription.
    private var downloadLine: some View {
        let download = job?.download
        let name = download?.name ?? " ", megabytes = download?.megabytes ?? 0
        let fraction = download?.fraction ?? 0
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.m) {
                Text(name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                // In the unit of the whole, so the part never reads "Zero kB" or changes its unit.
                let style = ByteCountFormatStyle(style: .file, allowedUnits: megabytes < 1000 ? .mb : .gb, spellsOutZero: false)
                Text(String(localized: "\(Int64(megabytes * fraction * 1_000_000).formatted(style)) of \(Self.size(megabytes))"))
                    .fixedSize()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            Capsule()
                .fill(.quaternary)
                .overlay(alignment: .leading) {
                    GeometryReader { size in
                        Capsule().fill(.secondary).frame(width: size.size.width * fraction)
                    }
                }
                .frame(height: 3)
        }
        .opacity(download == nil ? 0 : 1)
        .accessibilityElement(children: .combine)
    }

    private var steps: [Step] {
        Step.allCases.filter { step in
            (step != .cleanup || (settings?.cleanup ?? Transcriber.cleanup))
                && (step != .smooth || (settings?.smooth ?? Transcriber.smooth))
        }
    }

    private func state(_ step: Step) -> State {
        if finished { return .done }
        if let failure {
            // The recording is looked for before any step starts; anything else stops the words.
            return failure != .unreadable && step == .words ? .failed : .todo
        }
        guard let stage = job?.stage, stage != .preparing else { return .todo }
        switch step {
        case .words: return stage.isWords ? .now : .done
        case .speakers:
            if stage.isWords { return .now }
            if case .findingSpeakers = stage { return .now }
            return .done
        case .cleanup:
            switch stage {
            case .cleaningUp: return .now
            case .downloadingSmoothing, .smoothing: return .done
            default: return .todo
            }
        case .smooth:
            switch stage {
            case .downloadingSmoothing, .smoothing: return .now
            default: return .todo
            }
        }
    }

    /// How far a running step has got, at the end of its row.
    private func fraction(_ step: Step) -> Double? {
        guard state(step) == .now, let job else { return nil }
        return step == .speakers ? job.speakers : job.fraction
    }

    /// Under the picture: why the transcription stopped, what runs with the time it has left at the line's end, or
    /// what it waits for. A blank line meanwhile, so the steps below stay where they are.
    private func status() -> some View {
        let (text, left) = statusText() ?? (" ", nil)
        return HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Text(text)
                // One line while it changes, so the steps below never move; a failure's message in full.
                .lineLimit(failure == nil ? 1 : nil)
            if let left {
                Spacer(minLength: 0)
                Text(left)
                    .fixedSize()
            }
        }
        .foregroundStyle(failure == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([text, left].compactMap { $0 }.filter { $0 != " " }.joined(separator: ", "))
    }

    /// The status line's text, and the time left that goes at its end.
    private func statusText() -> (String, String?)? {
        if let failure { return (message(failure), nil) }
        if finished { return (String(localized: "Done"), nil) }
        if let job { return caption(job) }
        if let running = transcriber.running.flatMap({ running in document.project.interviews.first { $0.id == running.id } }) {
            return (String(localized: "Waiting for “\(running.title)”"), nil)
        }
        return (String(localized: "Waiting"), nil)
    }

    /// The model a step loads before it can tell how far it is, or how long the step will take, in the same form for
    /// every step, such as "about 2 min left". The steps beside the picture name what runs, and the download line a
    /// download the step waits for.
    private func caption(_ job: Transcriber.Job) -> (String, String?) {
        if let download = job.download, download.blocks(job.stage) { return (" ", nil) }
        // The last percent includes putting the results together, which reports no progress.
        let left = (job.fraction ?? 0) >= 0.99 ? nil
            : job.secondsLeft.flatMap { $0 > 0 ? String(localized: "about \(Self.remaining($0)) left") : nil }
        switch job.stage {
        case .preparing: return (String(localized: "Loading models"), nil)
        case .findingSpeakers(nil): return (String(localized: "Loading the speaker model…"), nil)
        case .cleaningUp(nil): return (String(localized: "Loading the cleanup model…"), nil)
        case .smoothing(nil): return (String(localized: "Loading the smoothing model…"), nil)
        case .transcribing, .findingSpeakers, .cleaningUp, .smoothing: return (" ", left)
        case .downloadingSmoothing(let fraction):
            return (String(localized: "\(Self.percent(fraction)) of \(Self.size(Self.smoothingMegabytes))"), left)
        }
    }

    @ViewBuilder
    private func row(_ step: Step) -> some View {
        let state = state(step)
        // The cleanup is for German, and needs its model; so does the smoothing.
        let transcript = document.project.transcripts[interview.id]
        let skipped = state == .done
            && (step == .cleanup && (transcript.map { $0.cleanup == nil } ?? (job?.cleanedUp == false))
                || step == .smooth && transcript.map { $0.smoothing == nil } == true)
        HStack(alignment: .firstTextBaseline, spacing: Space.row) {
            Group {
                switch state {
                case _ where skipped: Color.clear
                case .done: DrawnSymbol(name: "checkmark", draws: wereDone.map { !$0.contains(step) } ?? false)
                    .foregroundStyle(.secondary)
                case .now: ProgressView().controlSize(.small)
                case .failed: Image(systemName: "xmark").foregroundStyle(.red)
                case .todo: Color.clear
                }
            }
            .frame(width: 16, height: 16)
            .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
            // One line per step, the reason for a skipped one beside it, so no step moves when another finishes.
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(title(step))
                    .strikethrough(skipped)
                    .foregroundStyle(state == .todo || skipped ? .tertiary : .primary)
                    .layoutPriority(1)
                if skipped {
                    let reason: LocalizedStringKey = (transcript ?? job?.draft)?.language == .german
                        ? "Model couldn’t be downloaded or loaded" : "Not available for this language yet"
                    // Cut in a narrow window rather than wrapped, so the steps below stay where they are.
                    Text(reason)
                        .font(.caption).foregroundStyle(.secondary)
                        .help(Text(reason))
                }
                Spacer(minLength: 0)
                if let fraction = fraction(step) {
                    Text(Self.percent(fraction))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .lineLimit(1)
        }
        .font(.title3)
        .accessibilityElement(children: .combine)
    }

    private func title(_ step: Step) -> String {
        switch step {
        case .words: String(localized: "Recognizing words")
        case .speakers: String(localized: "Finding speakers")
        case .cleanup: String(localized: "Removing fillers")
        case .smooth: String(localized: "Smoothing")
        }
    }

    private func message(_ failure: Transcriber.Failure) -> String {
        switch failure {
        case .noSpeech: String(localized: "No speech found in “\(interview.title)”. The recording may be silent or mostly noise.")
        case .download: String(localized: "Couldn’t download the speech models. Check your internet connection and try again.")
        case .unreadable: String(localized: "The recording isn’t where it was.")
        case .failed(let reason): String(localized: "Transcription failed: \(reason)")
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: Space.s) {
            if transcriber.finished.contains(interview.id) {
                Button("Open Transcript") { transcriber.dismissFinished(interview.id) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else if let failure {
                if failure == .unreadable {
                    Button("Locate…", action: locate)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Try Again") { transcriber.retry(interview.id) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                Button("Remove", action: remove)
            } else if job != nil {
                Button("Remove", action: remove)
            }
        }
        .frame(minHeight: 28)
    }

    /// The recording's loudness, read through its bookmark.
    static func levels(of bookmark: Data?) async -> [Float]? {
        var stale = false
        guard let bookmark,
            let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        else { return nil }
        return try? await Task.detached(priority: .utility) { try Levels.load(url) }.value
    }

    /// A recording's length on the clock, such as "2:37" or "1:01:12".
    nonisolated static func length(_ seconds: TimeInterval) -> String {
        Style.clock(seconds, duration: seconds)
    }

    /// A total length over interviews, cut off: hours and minutes from 10 minutes on, minutes and seconds below.
    static func total(_ seconds: TimeInterval) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 600 ? [.hours, .minutes] : [.minutes, .seconds]
        return Duration.seconds(Int(seconds)).formatted(
            .units(allowed: units, width: .condensedAbbreviated, maximumUnitCount: 2, fractionalPart: .hide(rounded: .down)))
    }

    static func progress(_ done: TimeInterval, of total: TimeInterval) -> String {
        String(localized: "\(Style.clock(done, duration: total)) of \(length(total))")
    }

    /// "37 %", as the language writes it, of work still running: rounded down and at most 99 %, so it never says 100 %
    /// before the work is done.
    nonisolated static func percent(_ fraction: Double) -> String {
        min(fraction, 0.99).formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
    }

    /// A download's size, such as "830 MB" or "2.4 GB".
    nonisolated static func size(_ megabytes: Double) -> String {
        Int64(megabytes * 1_000_000).formatted(.byteCount(style: .file))
    }

    /// An estimate of the time left: seconds below a minute, then minutes, and hours from an hour on.
    static func remaining(_ seconds: Double) -> String {
        let rounded = seconds < 59.5 ? max(1, seconds.rounded()) : (seconds / 60).rounded() * 60
        let units: Set<Duration.UnitsFormatStyle.Unit> = rounded < 60 ? [.seconds] : [.hours, .minutes]
        return Duration.seconds(rounded).formatted(.units(allowed: units, width: .condensedAbbreviated, maximumUnitCount: 2))
    }
}

extension Pipeline.Download {
    /// Whether the work waits for it: the speech models; the judge, which what follows the speakers waits for; or the
    /// model of a step that waits to start.
    func blocks(_ stage: Pipeline.Stage) -> Bool {
        switch (model, stage) {
        case (.speech, _), (.parakeet, _), (.judge, .findingSpeakers), (.cleanup, .cleaningUp(nil)):
            true
        default: false
        }
    }

    /// What downloads, as the sidebar and the download line say it. The judge is a part of the speech model.
    var name: String {
        switch model {
        case .speech, .parakeet, .judge: String(localized: "Downloading speech models")
        case .cleanup: String(localized: "Downloading the cleanup model")
        }
    }

    var megabytes: Double {
        switch model {
        case .speech: Pipeline.speechDownloadMegabytes
        case .parakeet: ProgressDetail.parakeetMegabytes
        case .judge: ProgressDetail.judgeMegabytes
        case .cleanup: ProgressDetail.cleanupMegabytes
        }
    }
}
