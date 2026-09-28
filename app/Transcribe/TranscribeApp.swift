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
            }
            CommandGroup(replacing: .help) {}
        }
    }
}

extension FocusedValues {
    /// Whether the front document window shows the open panel for a recording; nil when that window has one.
    @Entry var choosingRecording: Binding<Bool>?
}

struct ChooseRecordingButton: View {
    @FocusedBinding(\.choosingRecording) private var choosing

    var body: some View {
        Button("Choose Recording…") { choosing = true }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(choosing == nil)
    }
}
