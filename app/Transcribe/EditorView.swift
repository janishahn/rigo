import AppKit
import SwiftUI
import TranscribeKit

/// What a transcript window's commands act on: its recording and where the caret is.
@Observable @MainActor
final class EditorModel {
    let playback = Playback()
    /// The start of the word at the caret, and whether the caret moved since playback last paused.
    var caretTime: TimeInterval?
    var caretMoved = false
    /// Counts jumps in the recording (seeks, clicks on a time), which the transcript scrolls to.
    private(set) var jumps = 0
    weak var transcriptView: TranscriptView.Coordinator?
    var locate: (() -> Void)?

    var player: Player? { playback.player }

    /// Plays from the word at the caret if the caret moved since the last pause, else resumes; pauses if playing.
    func playPause() {
        guard let player else { return }
        NowPlaying.claim(self)
        if player.isPlaying {
            player.pause()
        } else if caretMoved, let caretTime {
            player.play(from: caretTime)
            jumps += 1
        } else {
            player.resume()
        }
        caretMoved = false
    }

    func play(from start: TimeInterval) {
        guard let player else { return }
        NowPlaying.claim(self)
        player.play(from: start)
        caretMoved = false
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
}

/// A window with a transcript: the text, and below it the recording's controls.
struct EditorView: View {
    @ObservedObject var document: TranscriptDocument
    let fileURL: URL?
    @State private var editor = EditorModel()
    @AppStorage("showsUncertainWords") private var showsUncertain = true
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let transcript = document.transcript!
        VStack(spacing: 0) {
            TranscriptView(
                document: document, editor: editor, time: editor.player?.time, isPlaying: editor.player?.isPlaying == true,
                showsUncertain: showsUncertain)
            Divider()
            PlayerBar(editor: editor, recording: transcript.recording, duration: transcript.duration)
        }
        .focusedSceneValue(\.editor, editor)
        .onAppear {
            editor.locate = locate
            open()
        }
        .onDisappear { editor.playback.close() }
    }

    private func open() {
        guard let transcript = document.transcript else { return }
        if let fresh = editor.playback.open(transcript.recordingBookmark, duration: transcript.duration) {
            document.refreshBookmark(fresh)
        }
    }

    /// Asks where the recording is now, starting in the transcript's folder.
    private func locate() {
        guard let transcript = document.transcript else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audiovisualContent]
        panel.message = "Where is “\(transcript.recording)”?"
        panel.prompt = "Locate"
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.begin { response in
            guard response == .OK, let url = panel.url,
                let bookmark = try? url.bookmarkData(options: .withSecurityScope)
            else { return }
            document.setRecording(url.lastPathComponent, bookmark: bookmark, undoManager: undoManager)
            open()
        }
    }
}

/// The recording's controls: skip back, play or pause, skip forward, the time, the waveform to seek in, the speed.
/// Without a playable recording it says so and offers to locate it.
struct PlayerBar: View {
    let editor: EditorModel
    let recording: String
    let duration: TimeInterval

    static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    var body: some View {
        HStack(spacing: 14) {
            if let player = editor.player, player.failure == nil {
                controls(player)
            } else {
                Image(systemName: "waveform.slash")
                    .foregroundStyle(.secondary)
                Text(editor.player?.failure.map { "“\(recording)” can’t be played: \($0)" }
                    ?? "“\(recording)” isn’t available")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Locate…") { editor.locate?() }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(.bar)
    }

    @ViewBuilder
    private func controls(_ player: Player) -> some View {
        HStack(spacing: 6) {
            Button { editor.skip(by: -5) } label: { Image(systemName: "gobackward.5") }
                .help("Back 5 Seconds (⌥⌘←)")
            Button { editor.playPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 24)
            }
            .help(player.isPlaying ? "Pause (⌘↩)" : "Play from the Caret (⌘↩)")
            Button { editor.skip(by: 5) } label: { Image(systemName: "goforward.5") }
                .help("Forward 5 Seconds (⌥⌘→)")
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        Text("\(Style.clock(player.time, duration: duration)) / \(Style.clock(duration, duration: duration))")
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("playback time")
        WaveformScrubber(levels: editor.playback.levels, progress: duration > 0 ? player.time / duration : 0) {
            editor.seek(to: $0 * duration)
        }
        Menu {
            Picker("Speed", selection: Binding(get: { player.rate }, set: { player.rate = $0 })) {
                ForEach(Self.rates, id: \.self) { Text(Self.label($0)).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Text(Self.label(player.rate)).monospacedDigit()
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Speed")
    }

    static func label(_ rate: Float) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

/// The recording's sketched waveform: the part already played in color. Clicking or dragging seeks.
struct WaveformScrubber: View {
    let levels: [Float]?
    let progress: Double
    let seek: (Double) -> Void
    @State private var dragged: Double?

    var body: some View {
        GeometryReader { geometry in
            SketchedWaveform(levels: levels ?? Array(repeating: 0.08, count: 240), progress: dragged ?? progress)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { dragged = min(max($0.location.x / geometry.size.width, 0), 1) }
                        .onEnded {
                            seek(min(max($0.location.x / geometry.size.width, 0), 1))
                            dragged = nil
                        })
        }
        .frame(height: 26)
        .accessibilityElement()
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int(progress * 100)) percent")
        .accessibilityAdjustableAction { direction in
            seek(min(max(progress + (direction == .increment ? 0.02 : -0.02), 0), 1))
        }
    }
}
