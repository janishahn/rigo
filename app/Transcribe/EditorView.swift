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
    /// Whether the transcript shows the original words, which are read-only.
    var showsOriginal = false
    var locate: (() -> Void)?
    /// A place in an interview's transcript to show: recognized words, or a mark's address, which the command line
    /// asked for (`project open --at`) or the search found and the view highlights, or where the user left off. Its
    /// transcript view shows it once, when it is on screen, and takes the keyboard unless the search keeps it. A
    /// passage opened from Codes or the Table is selected, so it can be played, coded or copied at once.
    var reveal: (id: UUID, words: Range<Int>?, mark: String?, highlights: Bool, focuses: Bool, selects: Bool)?
    var addToDictionary: ((String) -> Void)?
    /// What Review lists; ⌘U keeps to it while Review is on screen, and steps through every mark otherwise.
    var reviewFilter = ReviewFilter.everything
    var reviewShown = false
    /// The codes Code Selection… gave last, the newest first, while the window is open.
    private(set) var recentCodes: [UUID] = []
    /// A brief note on something the app did by itself, such as correcting a word further on; it goes after a few
    /// seconds.
    private(set) var notice: String?
    private var noticeTask: Task<Void, Never>?

    /// Skipping goes this far.
    static let skip: TimeInterval = 3

    var player: Player? { playback.player }

    /// Opens an interview's recording where the user left it, and keeps what plays: the transcript opens its own, and
    /// Codes and Table open the one of a passage to play it.
    func open(_ id: UUID, of document: ProjectDocument, undoManager: UndoManager?) {
        guard let transcript = document.project.transcripts[id] else { return }
        interview = id
        let fresh = playback.open(transcript.recordingBookmark, duration: transcript.duration) {
            [document, id, undoManager] played, time in
            // The window closed while it played: the place stays where what was kept ends, so the rest plays again.
            guard played.isEmpty || document.addPlayed(played, to: id, undoManager: undoManager) else { return }
            Place[id].time = time
            guard !played.isEmpty else { return }
            // Where listening stopped is newer than where the caret was.
            if let words = document.project.transcripts[id]?.words { Place[id].word = words.lastIndex { $0.start <= time } ?? 0 }
        }
        if let fresh { document.refreshBookmark(fresh, of: id) }
        if let time = Place[id].time, time > 0 { player?.seek(to: min(time, transcript.duration)) }
    }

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

    func remember(_ code: UUID) {
        recentCodes = [code] + recentCodes.filter { $0 != code }.prefix(2)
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
    @State private var renaming: Int?
    /// Whether the transcript is German, which the smoothing is for; told once per interview.
    @State private var german = false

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
                            // A status of the page, not an action.
                            // ast-grep-ignore: title-case
                            Label("Original transcript · read-only", systemImage: "text.badge.checkmark")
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
                            if !editor.following, editor.player?.isPlaying == true {
                                Button {
                                    editor.transcriptView?.followPlayhead()
                                } label: {
                                    Label("Follow Playback", systemImage: "arrow.down")
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                            }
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
            // As wide as the name, up to 240 pt; a longer name is cut in the middle, as names often differ at their
            // end, and the speakers stay in view.
            Text(title.isEmpty ? "Name" : title)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .hidden()
                .frame(maxWidth: 240, alignment: .leading)
                .fixedSize()
                .overlay(alignment: .leading) {
                    TextField("Name", text: $title)
                        .textFieldStyle(.plain)
                        .font(.title2.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(title)
                        .onSubmit { commitTitle() }
                        .focusedValue(\.textField, true)
                        .accessibilityLabel("Interview name")
                }
                .onAppear { title = document.project.interviews.first { $0.id == id }?.title ?? "" }
                .onChange(of: document.project.interviews.first { $0.id == id }?.title) { _, new in title = new ?? title }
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
                        }
                    }
                    .buttonStyle(.accessoryBar)
                    .foregroundStyle(.secondary)
                    .help("Rename Speaker")
                    .popover(isPresented: Binding(get: { renaming == speaker }, set: { if !$0 { renaming = nil } })) {
                        RenameSpeaker(transcript: transcript, speaker: speaker) { name, color, interviewer in
                            renaming = nil
                            editor.transcriptView?.setSpeaker(speaker, name: name, color: color, interviewer: interviewer)
                        }
                    }
                }
            }
            .fixedSize()
            Spacer()
            smoothing(transcript)
            if !document.project.guide.isEmpty {
                QuestionsMenu(guide: document.project.guide, transcript: transcript) { words in
                    editor.reveal = (id: id, words: words, mark: nil, highlights: false, focuses: true, selects: false)
                    editor.transcriptView?.revealPending()
                }
            }
        }
        .task(id: id) { german = transcript.language == .german }
        .padding(.horizontal, Space.xl)
        .padding(.top, Space.m)
        .padding(.bottom, Space.row)
    }

    /// Smooth, for a German transcript that is not smoothed yet, and how far the smoothing is once asked.
    @ViewBuilder
    private func smoothing(_ transcript: Transcript) -> some View {
        if transcript.smoothing == nil, german {
            HStack(spacing: Space.s) {
                if let job = transcriber.job(id), job.kind == .smoothing {
                    // The text grows to the left as it changes; the spinner after it stays put.
                    Text(smoothingStep(job))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    if let fraction = job.stage.fraction {
                        ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.mini)
                    } else {
                        ProgressView().controlSize(.mini)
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
                    Button("Smooth") { transcriber.smooth(id) }
                        .buttonStyle(.accessoryBar)
                        .help("Smooths the wording with a language model, which can change the meaning. Undo each change in Review > Smoothing; paragraphs you corrected stay as they are.")
                }
            }
            .fixedSize()
        }
    }

    private func smoothingStep(_ job: Transcriber.Job) -> String {
        switch job.stage {
        case .downloadingSmoothing(let fraction):
            return String(localized: "Downloading the model") + " · "
                + String(localized: "\(ProgressDetail.percent(fraction)) of \(ProgressDetail.size(ProgressDetail.smoothingMegabytes))")
        case .smoothing(let fraction?):
            let left = job.secondsLeft.map { " · " + String(localized: "about \(ProgressDetail.remaining($0)) left") } ?? ""
            return String(localized: "Smoothing") + " · " + ProgressDetail.percent(fraction) + left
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
        editor.open(id, of: document, undoManager: undoManager)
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
            Text("\(Text(Style.clock(player.time, duration: transcript.duration)).foregroundStyle(.primary)) / \(length)")
                .accessibilityIdentifier("playback time")
        }
        .monospacedDigit()
        .foregroundStyle(.secondary)
        WaveformScrubber(
            levels: editor.playback.levels, spans: transcript.speakerSpans, duration: transcript.duration,
            progress: transcript.duration > 0 ? player.time / transcript.duration : 0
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
    let seek: (Double) -> Void
    @State private var dragged: Double?
    @State private var hover: CGFloat?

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
            .onContinuousHover { phase in
                if case .active(let point) = phase { hover = point.x } else { hover = nil }
            }
            .help(hover.map { Style.clock(duration * Double($0 / max(geometry.size.width, 1)), duration: duration) } ?? "")
        }
        .frame(height: 32)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue(Style.clock(progress * duration, duration: duration))
        .accessibilityAdjustableAction { direction in
            seek(min(max(progress + (direction == .increment ? 0.02 : -0.02), 0), 1))
        }
    }
}
