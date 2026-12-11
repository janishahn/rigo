import AppKit
import SwiftUI
import TranscribeKit

/// What a window's commands act on while it shows a transcript: its recording, where the caret is, and the text.
@Observable @MainActor
final class EditorModel {
    let playback = Playback()
    /// The interview whose recording `playback` has open.
    var interview: UUID?
    /// The start of the word at the caret, and whether the caret moved since playback last paused.
    var caretTime: TimeInterval?
    var caretMoved = false
    /// Counts jumps in the recording (seeks, clicks on a time), which the transcript scrolls to.
    private(set) var jumps = 0
    /// Whether the transcript keeps the playhead in view; the user scrolling away while it plays stops that.
    var following = true
    weak var transcriptView: TranscriptView.Coordinator?
    var locate: (() -> Void)?
    /// A place in an interview's transcript to show: recognized words, or a mark's address, which the command line
    /// asked for (`project open --at`) or the search found and the view highlights, or where the user left off. Its
    /// transcript view shows it once, when it is on screen, and takes the keyboard unless the search keeps it.
    var reveal: (id: UUID, words: Range<Int>?, mark: String?, highlights: Bool, focuses: Bool)?
    var addToDictionary: ((String) -> Void)?
    /// What Review lists; ⌘U keeps to it while Review is on screen, and steps through the words to check otherwise.
    var reviewFilter = ReviewFilter.toCheck
    var reviewShown = false
    /// The mark whose check is open, which Review shows selected.
    var checking: (paragraph: Int, mark: Mark)?
    /// Set to have the header's title field take the keyboard with its text selected, as renaming the interview asks.
    var focusesTitle = false
    /// A brief note on something the app did by itself, such as correcting a word further on; it goes after a few
    /// seconds.
    private(set) var notice: String?
    private var noticeTask: Task<Void, Never>?

    /// Skipping goes this far.
    static let skip: TimeInterval = 3

    var player: Player? { playback.player }

    /// Pauses if playing; otherwise resumes a little before where it paused.
    func playPause() {
        guard let player else { return }
        NowPlaying.claim(self)
        if player.isPlaying {
            player.pause()
        } else {
            player.resume()
        }
        caretMoved = false
    }

    /// Plays from the word at the caret.
    func playFromCaret() {
        // With a word's popover open, its words, as the popover's Play (⌘↩) says.
        if transcriptView?.playChecked() == true { return }
        guard let caretTime else { return playPause() }
        play(from: caretTime)
    }

    func play(from start: TimeInterval) {
        guard let player else { return }
        NowPlaying.claim(self)
        player.play(from: start)
        caretMoved = false
        jumps += 1
    }

    /// Plays a stretch, such as a paragraph, and pauses at its end.
    func playSection(from start: TimeInterval, to end: TimeInterval) {
        guard let player else { return }
        NowPlaying.claim(self)
        player.play(from: start, until: end, restingAt: end)
        caretMoved = false
        jumps += 1
    }

    /// Plays a word with a little around it, then pauses on the word.
    func playClip(from start: TimeInterval, to end: TimeInterval) {
        guard let player else { return }
        NowPlaying.claim(self)
        player.play(from: max(0, start - 1.5), until: end + 0.6, restingAt: start)
        jumps += 1
    }

    func skip(by seconds: TimeInterval) {
        player?.skip(by: seconds)
        jumps += 1
    }

    func seek(to seconds: TimeInterval) {
        player?.seek(to: seconds)
        jumps += 1
    }

    func show(notice: String) {
        self.notice = notice
        AccessibilityNotification.Announcement(notice).post()
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self.notice = nil }
        }
    }

    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    /// One speed slower or faster.
    func stepRate(_ direction: Int) {
        guard let player, let i = Self.rates.firstIndex(of: player.rate) ?? Self.rates.firstIndex(of: 1) else { return }
        player.rate = Self.rates[min(max(i + direction, 0), Self.rates.count - 1)]
    }
}

/// Where the user was in an interview: the recognized word at the caret, the playhead, and when it was last shown.
/// It changes all the time and is the user's own, so it is kept in the app's settings, not in the project.
struct Place {
    var word: Int?
    var time: TimeInterval?
    var shown: Date?

    static subscript(id: UUID) -> Place {
        get {
            let stored = UserDefaults.standard.dictionary(forKey: "place." + id.uuidString) ?? [:]
            return Place(word: stored["word"] as? Int, time: stored["time"] as? Double, shown: stored["shown"] as? Date)
        }
        set {
            let stored: [String: Any?] = ["word": newValue.word, "time": newValue.time, "shown": newValue.shown]
            UserDefaults.standard.set(stored.compactMapValues { $0 }, forKey: "place." + id.uuidString)
        }
    }
}

/// An interview's transcript: its name and speakers, the text, and below it the recording's controls.
struct EditorView: View {
    @ObservedObject var document: ProjectDocument
    let id: UUID
    let editor: EditorModel
    let transcriber: Transcriber
    let showsOriginal: Bool
    @Environment(\.undoManager) private var undoManager
    @State private var title = ""
    @FocusState private var titleFocused: Bool
    @State private var hoveringTitle = false
    @State private var renaming: Int?
    /// Whether the transcript is German, which the smoothing is for; told once per interview.
    @State private var german = false
    /// Whether Smooth asks first, as its model is not downloaded yet.
    @State private var confirmingSmooth = false

    var body: some View {
        if let transcript = document.project.transcripts[id] {
            VStack(spacing: 0) {
                header(transcript)
                TranscriptView(
                    document: document, id: id, editor: editor, transcript: transcript,
                    time: editor.player.flatMap { $0.isPlaying || $0.time > 0 ? $0.time : nil },
                    isPlaying: editor.player?.isPlaying == true, showsOriginal: showsOriginal)
                    .overlay(alignment: .top) {
                        if showsOriginal {
                            // A status of the page, not an action; the lock says it cannot be edited.
                            // ast-grep-ignore: title-case
                            Label("Original transcript", systemImage: "lock")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, Space.row).padding(.vertical, Space.xs)
                                .background(.regularMaterial, in: Capsule())
                                .padding(.top, Space.s)
                        }
                    }
                    .overlay(alignment: .bottom) {
                        VStack(spacing: Space.s) {
                            if let notice = editor.notice {
                                Label(notice, systemImage: "pencil.line")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, Space.row).padding(.vertical, Space.xs)
                                    .background(.regularMaterial, in: Capsule())
                                    .transition(.opacity)
                            }
                            // Laid out while hidden too, so the note above keeps its place when it appears.
                            let follows = !editor.following && editor.player?.isPlaying == true
                            Button {
                                editor.transcriptView?.followPlayhead()
                            } label: {
                                Label("Follow Playback", systemImage: "arrow.down")
                            }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .opacity(follows ? 1 : 0)
                            .allowsHitTesting(follows)
                            .disabled(!follows)
                            .accessibilityHidden(!follows)
                        }
                        .padding(.bottom, Space.m)
                        .animation(.easeOut(duration: 0.2), value: editor.notice)
                    }
                Divider()
                PlayerBar(editor: editor, transcript: transcript)
            }
            .background(Color(nsColor: Palette.paper))
            .focusedSceneValue(\.editor, editor)
            .onAppear {
                editor.locate = { locate(transcript) }
                open(transcript)
                Place[id].shown = .now
            }
            .onDisappear {
                // The next interview's editor may already have opened its recording.
                guard editor.interview == id else { return }
                editor.playback.close()
                editor.interview = nil
            }
        }
    }

    private func header(_ transcript: Transcript) -> some View {
        HStack(spacing: Space.l) {
            // As wide as the name, up to 240 pt; a longer name ends in an ellipsis. It gives way before the speakers
            // run out of room for a dot and an ellipsis each.
            AtMost(width: 240) {
                Text(title.isEmpty ? "Name" : title)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .hidden()
            }
            .overlay(alignment: .leading) {
                TextField("Name", text: $title)
                    .textFieldStyle(.plain)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(title)
                    .onSubmit { commitTitle() }
                    .focused($titleFocused)
                    .focusedValue(\.textField, true)
                    .accessibilityLabel("Interview name")
            }
            // Reads as a field under the pointer, around the name so the name stays where it is.
            .background(
                hoveringTitle ? Color.primary.opacity(0.05) : .clear,
                in: RoundedRectangle(cornerRadius: 6).inset(by: -Space.xs))
            .onHover { hoveringTitle = $0 }
            .layoutPriority(1)
            .onAppear { title = document.project.interviews.first { $0.id == id }?.title ?? "" }
            .onChange(of: document.project.interviews.first { $0.id == id }?.title) { _, new in title = new ?? title }
            // Renaming the interview from the sidebar; the transcript leaves the keyboard to the name meanwhile.
            .onChange(of: editor.focusesTitle, initial: true) { _, focuses in
                if focuses { titleFocused = true }
            }
            .onChange(of: titleFocused) { _, focused in
                if !focused { editor.focusesTitle = false }
            }
            HStack(spacing: Space.xxs) {
                ForEach(0..<transcript.speakerCount, id: \.self) { speaker in
                    Button {
                        renaming = speaker
                    } label: {
                        HStack(spacing: Space.xs) {
                            Circle()
                                .fill(Color(nsColor: Palette.speakers[transcript.colorIndex(of: speaker)]))
                                .frame(width: 8, height: 8)
                            Text(transcript.speakerName(speaker))
                                .lineLimit(1)
                        }
                    }
                    .buttonStyle(.accessoryBar)
                    .foregroundStyle(.secondary)
                    .help("Rename Speaker")
                    .popover(isPresented: Binding(get: { renaming == speaker }, set: { if !$0 { renaming = nil } })) {
                        RenameSpeaker(transcript: transcript, speaker: speaker) { name, color, interviewer in
                            // The popover can close as another interview opens: the change goes to this one's document.
                            if let view = editor.transcriptView, view.id == id {
                                view.setSpeaker(speaker, name: name, color: color, interviewer: interviewer)
                            } else {
                                let change = Change.speaker(speaker, name: name, color: color, interviewer: interviewer)
                                _ = try? document.apply(change, to: id, by: .user, undoManager: undoManager)
                            }
                        } close: {
                            renaming = nil
                        }
                    }
                }
            }
            // Takes the room left by the name and Smooth; long speaker names end in an ellipsis when it runs out.
            .frame(maxWidth: .infinity, alignment: .leading)
            smoothing(transcript)
        }
        .task(id: id) {
            german = transcript.language == .german
            if let language = transcript.spellLanguage {
                await NSSpellChecker.shared.warmWords(of: language)
            }
        }
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.m)
        .padding(.bottom, Space.row)
    }

    /// Lays out its view as wide as it wants, up to `width`, and narrower when there is less room.
    private struct AtMost: Layout {
        let width: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            subviews[0].sizeThatFits(ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    /// Smooth, for a German transcript that is not smoothed yet, and how far the smoothing is once asked.
    @ViewBuilder
    private func smoothing(_ transcript: Transcript) -> some View {
        if transcript.smoothing == nil, german {
            HStack(spacing: Space.s) {
                if let job = transcriber.job(id), job.kind == .smoothing {
                    // As wide as the step's widest form, so the speakers keep their room while it counts.
                    let widest: Pipeline.Stage = switch job.stage {
                    case .downloadingSmoothing: .downloadingSmoothing(0.88)
                    default: job.stage
                    }
                    Text(smoothingStep(widest))
                        .hidden()
                        .accessibilityHidden(true)
                        .overlay(alignment: .trailing) {
                            Text(smoothingStep(job.stage)).lineLimit(1)
                        }
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if let fraction = job.stage.fraction {
                        ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.mini)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                    // The time left after the ring, in room kept from the start, as wide as below an hour, so the ring
                    // stays put when the estimate comes; an hour or more ends in an ellipsis.
                    if case .smoothing(.some) = job.stage {
                        Text("about \(ProgressDetail.remaining(59 * 60)) left")
                            .hidden()
                            .accessibilityHidden(true)
                            .overlay(alignment: .leading) {
                                if let secondsLeft = job.secondsLeft {
                                    Text("about \(ProgressDetail.remaining(secondsLeft)) left").lineLimit(1)
                                }
                            }
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Button("Stop") { transcriber.stopSmoothing(id) }
                        .buttonStyle(.accessoryBar)
                } else if transcriber.toSmooth.contains(id) {
                    Text("Waiting to smooth").font(.caption).foregroundStyle(.secondary)
                    Button("Stop") { transcriber.stopSmoothing(id) }
                        .buttonStyle(.accessoryBar)
                } else {
                    if transcriber.smoothingFailures[id] != nil {
                        Text("Couldn’t smooth").font(.caption).foregroundStyle(.red)
                            .help(transcriber.smoothingFailures[id] ?? "")
                    }
                    Button("Smooth") {
                        if Pipeline.smoothingIsDownloaded { transcriber.smooth(id) } else { confirmingSmooth = true }
                    }
                    .buttonStyle(.accessoryBar)
                    .confirmationDialog(
                        "Downloads \(ProgressDetail.size(ProgressDetail.smoothingMegabytes)) once.", isPresented: $confirmingSmooth
                    ) {
                        Button("Download and Smooth") { transcriber.smooth(id) }
                    }
                }
            }
            .fixedSize()
        }
    }

    /// The smoothing's step: the download's percent of its size, Smoothing, whose ring shows how far it is, or the model
    /// it loads.
    private func smoothingStep(_ stage: Pipeline.Stage) -> String {
        switch stage {
        case .downloadingSmoothing(let fraction):
            return String(localized: "\(ProgressDetail.percent(fraction)) of \(ProgressDetail.size(ProgressDetail.smoothingMegabytes))")
        case .smoothing(.some):
            return String(localized: "Smoothing")
        default:
            return String(localized: "Loading the smoothing model…")
        }
    }

    private func commitTitle() {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            // An interview keeps a name: the field shows it again.
            self.title = document.project.interviews.first { $0.id == id }?.title ?? ""
        } else {
            _ = try? document.apply(.title(title), to: id, by: .user, undoManager: undoManager)
        }
        editor.transcriptView?.textView?.window?.makeFirstResponder(editor.transcriptView?.textView)
    }

    /// Opens the recording where the user left it, and keeps what plays.
    private func open(_ transcript: Transcript) {
        editor.interview = id
        let fresh = editor.playback.open(transcript.recordingBookmark, duration: transcript.duration) {
            [document, id, undoManager] played, time in
            // The window closed while it played: the place stays where what was kept ends, so the rest plays again.
            guard played.isEmpty || document.addPlayed(played, to: id, undoManager: undoManager) else { return }
            Place[id].time = time
            guard !played.isEmpty else { return }
            // Where listening stopped is newer than where the caret was.
            if let words = document.project.transcripts[id]?.words { Place[id].word = words.lastIndex { $0.start <= time } ?? 0 }
        }
        if let fresh { document.refreshBookmark(fresh, of: id) }
        if let time = Place[id].time, time > 0 { editor.player?.seek(to: min(time, transcript.duration)) }
    }

    /// Asks where the recording is now.
    private func locate(_ transcript: Transcript) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audiovisualContent]
        panel.message = String(localized: "Where is “\(transcript.recording)”?")
        panel.prompt = String(localized: "Locate")
        panel.begin { response in
            guard response == .OK, let url = panel.url,
                let bookmark = try? url.bookmarkData()
            else { return }
            _ = try? document.apply(.recording(url.lastPathComponent, bookmark), to: id, by: .user, undoManager: undoManager)
            if let transcript = document.project.transcripts[id] { open(transcript) }
        }
    }
}

/// The recording's controls: back, play or pause, forward, the time, the waveform to seek in, the speed. Without a
/// playable recording it says so and offers to locate it.
struct PlayerBar: View {
    static let height: CGFloat = 56

    let editor: EditorModel
    let transcript: Transcript
    @AppStorage("resumeRewind") private var rewind = 2.0
    /// Where a drag on the waveform is, as a fraction, until it seeks there on release.
    @State private var dragged: Double?

    var body: some View {
        HStack(spacing: Space.m) {
            if let player = editor.player, player.failure == nil {
                controls(player)
            } else {
                Image(systemName: "waveform.slash")
                    .foregroundStyle(.secondary)
                Text(editor.player?.failure.map {
                    $0.isEmpty ? String(localized: "“\(transcript.recording)” can’t be played.")
                        : String(localized: "“\(transcript.recording)” can’t be played: \($0)")
                } ?? String(localized: "“\(transcript.recording)” isn’t where it was"))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Locate…") { editor.locate?() }
            }
        }
        .padding(.horizontal, Space.l)
        .frame(height: Self.height)
        .background(.bar)
    }

    @ViewBuilder
    private func controls(_ player: Player) -> some View {
        Button { editor.skip(by: -EditorModel.skip) } label: { Image(systemName: "gobackward").font(.title3) }
            .buttonStyle(.accessoryBar)
            .foregroundStyle(.secondary)
            .help("Back 3 Seconds (⌘J)")
            .accessibilityLabel("Back 3 Seconds")
        Button { editor.playPause() } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.body)
                .frame(width: 32, height: 32)
                .foregroundStyle(.white)
                .background(Circle().fill(Color.accentColor))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(player.isPlaying ? Text("Pause (Esc or ⌘K)") : Text("Play (Esc or ⌘K)"))
        .accessibilityLabel(player.isPlaying ? Text("Pause") : Text("Play"))
        Button { editor.skip(by: EditorModel.skip) } label: { Image(systemName: "goforward").font(.title3) }
            .buttonStyle(.accessoryBar)
            .foregroundStyle(.secondary)
            .help("Forward 3 Seconds (⌘L)")
            .accessibilityLabel("Forward 3 Seconds")
        let length = Style.clock(transcript.duration, duration: transcript.duration)
        // As wide as the time gets, so the waveform keeps its width while it counts.
        ZStack(alignment: .trailing) {
            Text(verbatim: "\(length) / \(length)")
                .hidden()
                .accessibilityHidden(true)
            let time = dragged.map { $0 * transcript.duration } ?? player.time
            Text("\(Text(Style.clock(time, duration: transcript.duration)).foregroundStyle(.primary)) / \(length)")
                .accessibilityIdentifier("playback time")
        }
        .monospacedDigit()
        .foregroundStyle(.secondary)
        // On one line in a narrow window: the waveform gives way.
        .fixedSize()
        WaveformScrubber(
            levels: editor.playback.levels, spans: transcript.speakerSpans, duration: transcript.duration,
            progress: transcript.duration > 0 ? player.time / transcript.duration : 0, dragged: $dragged
        ) { editor.seek(to: $0 * transcript.duration) }
        // As wide as with the widest speed, so the waveform keeps its width when the speed changes.
        let widest = EditorModel.rates.map(Self.label).max { $0.count < $1.count } ?? ""
        ZStack(alignment: .leading) {
            Menu {} label: { Text(verbatim: widest).monospacedDigit() }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .hidden()
                .accessibilityHidden(true)
            speed(player)
        }
    }

    private func speed(_ player: Player) -> some View {
        Menu {
            Picker("Speed", selection: Binding(get: { player.rate }, set: { player.rate = $0 })) {
                ForEach(EditorModel.rates, id: \.self) { Text(Self.label($0)).tag($0) }
            }
            .pickerStyle(.inline)
            Divider()
            Picker("Rewind on Resume", selection: $rewind) {
                ForEach([0.0, 1, 2, 3, 5], id: \.self) { ($0 == 0 ? Text("None") : Text("\(Int($0)) Seconds")).tag($0) }
            }
        } label: {
            Text(Self.label(player.rate)).monospacedDigit()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Speed (⇧⌘J slower, ⇧⌘L faster)")
        .accessibilityLabel("Speed")
        .accessibilityValue(Self.label(player.rate))
    }

    static func label(_ rate: Float) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

/// The recording's pencil waveform, coloured by speaker: the part already played in full. Clicking or dragging
/// seeks; the playhead is a drawn stroke.
struct WaveformScrubber: View {
    let levels: [Float]?
    let spans: [SpeakerSpan]
    let duration: TimeInterval
    let progress: Double
    @Binding var dragged: Double?
    let seek: (Double) -> Void

    var body: some View {
        GeometryReader { geometry in
            let shown = dragged ?? progress
            ZStack(alignment: .leading) {
                // Nothing while the recording is read: a flat placeholder would be drawn at full height.
                PencilWaveform(levels: levels ?? [], spans: spans, duration: duration, progress: shown)
                Canvas { context, size in
                    let x = size.width * CGFloat(shown)
                    let head = Sketch.stroke(through: [CGPoint(x: x + 0.3, y: 1), CGPoint(x: x - 0.3, y: size.height - 1)], seed: 4, bend: 0.3)
                    context.stroke(head, with: .color(.primary), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { dragged = min(max($0.location.x / geometry.size.width, 0), 1) }
                    .onEnded {
                        seek(min(max($0.location.x / geometry.size.width, 0), 1))
                        dragged = nil
                    })
        }
        // A drag the recording's failure cut short leaves no place behind when the controls come back.
        .onDisappear { dragged = nil }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(Style.clock(progress * duration, duration: duration))
        .accessibilityAdjustableAction { direction in
            seek(min(max(progress + (direction == .increment ? 0.02 : -0.02), 0), 1))
        }
    }
}
