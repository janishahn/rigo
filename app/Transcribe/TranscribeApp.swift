import SwiftUI

@main
struct TranscribeApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: { TranscriptDocument() }) { file in
            DocumentView(document: file.document, fileURL: file.fileURL)
        }
        .defaultSize(width: 720, height: 820)
        .commands {
            TextEditingCommands()
            CommandGroup(after: .newItem) {
                ChooseRecordingButton()
                LocateRecordingButton()
            }
            CommandGroup(after: .pasteboard) {
                RenameSpeakerButton()
            }
            CommandGroup(before: .toolbar) {
                UncertainWordsToggle()
            }
            CommandMenu("Playback") {
                PlaybackCommands()
            }
            CommandGroup(replacing: .help) {}
        }
    }
}

extension FocusedValues {
    /// Whether the front document window shows the open panel for a recording; nil when that window has one.
    @Entry var choosingRecording: Binding<Bool>?
    /// The front window's transcript editor, when it has a transcript.
    @Entry var editor: EditorModel?
}

struct ChooseRecordingButton: View {
    @FocusedBinding(\.choosingRecording) private var choosing

    var body: some View {
        Button("Choose Recording…") { choosing = true }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(choosing == nil)
    }
}

struct LocateRecordingButton: View {
    @FocusedValue(\.editor) private var editor

    var body: some View {
        Button("Locate Recording…") { editor?.locate?() }
            .disabled(editor == nil)
    }
}

struct RenameSpeakerButton: View {
    @FocusedValue(\.editor) private var editor

    var body: some View {
        Button("Rename Speaker…") { editor?.transcriptView?.renameSpeakerAtCaret() }
            .disabled(editor == nil)
    }
}

struct UncertainWordsToggle: View {
    @AppStorage("showsUncertainWords") private var showsUncertain = true

    var body: some View {
        Toggle("Uncertain Words", isOn: $showsUncertain)
    }
}

/// Play/Pause is Command-Return and skipping Option-Command-Arrow: Space and Escape belong to the text.
struct PlaybackCommands: View {
    @FocusedValue(\.editor) private var editor

    var body: some View {
        Button(editor?.player?.isPlaying == true ? "Pause" : "Play") { editor?.playPause() }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(editor?.player == nil)
        Button("Back 5 Seconds") { editor?.skip(by: -5) }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            .disabled(editor?.player == nil)
        Button("Forward 5 Seconds") { editor?.skip(by: 5) }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            .disabled(editor?.player == nil)
        Divider()
        Picker("Speed", selection: Binding(get: { editor?.player?.rate ?? 1 }, set: { editor?.player?.rate = $0 })) {
            ForEach(PlayerBar.rates, id: \.self) { Text(PlayerBar.label($0)).tag($0) }
        }
        .disabled(editor?.player == nil)
    }
}
