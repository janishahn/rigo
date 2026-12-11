import AppKit
import SwiftUI
import TranscribeKit

let repository = "janishahn/rigo"

struct TranscribeApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        DocumentGroup(newDocument: { ProjectDocument() }) { file in
            ProjectView(document: file.document, fileURL: file.fileURL)
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                UndoCommands()
            }
            SidebarCommands()
            InspectorCommands()
            CommandGroup(after: .newItem) {
                AddRecordingButton()
                LocateRecordingButton()
            }
            CommandGroup(replacing: .importExport) {
                ExportButton()
            }
            CommandGroup(after: .pasteboard) {
                FindCommands()
                Divider()
                ReviewCommands()
            }
            CommandMenu("Playback") {
                PlaybackCommands()
            }
            CommandGroup(replacing: .help) {
                Link("Report an Issue…", destination: URL(string: "https://github.com/\(repository)/issues")!)
            }
        }
        Window("Welcome to Rigo", id: StartView.id) {
            StartView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(.presented)
        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AgentServer.start()
        AgentCommand.repair()
        #if !DEBUG
        Task.detached(priority: .background) { Pipeline.removeOtherModelVersions() }
        #endif
        Task { await Transcriber.removeSwitchedOffModels() }
        if !UserDefaults.standard.bool(forKey: Agent.launchedKey) { Updater.shared.start() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Updater.shared.relaunching != nil {
            do { try Updater.shared.install() } catch { return .terminateCancel }
            return .terminateNow
        }
        let closed = OpenProjects.shared.windows.values.filter { $0.transcriber.windowClosed }
        return Self.confirmStopping(Array(closed), relaunch: false) ? .terminateNow : .terminateCancel
    }

    static func confirmStopping(_ projects: [OpenProjects.Window], relaunch: Bool) -> Bool {
        guard !projects.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = relaunch
            ? String(localized: "Relaunch and stop transcribing?") : String(localized: "Quit and stop transcribing?")
        let names = projects.map(\.name).sorted().formatted(.list(type: .and))
        alert.informativeText = String(
            localized: "Still transcribing: \(names). Unfinished transcriptions resume when you reopen the project.")
        alert.addButton(withTitle: relaunch ? String(localized: "Relaunch") : String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        AgentServer.stop()
        Updater.shared.relaunch()
    }
}

struct SettingsView: View {
    var body: some View {
        Form {
            TranscriptionSettings()
            UpdateSettings()
            Section { AgentCommandRow() }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TranscriptionSettings: View {
    @AppStorage(Transcriber.cleanupKey) private var cleanup = true
    @AppStorage(Transcriber.smoothKey) private var smooth = false

    var body: some View {
        let smoothingTime = Duration.seconds(20 * 60).formatted(.units(allowed: [.minutes], width: .condensedAbbreviated))
        Section("Transcription") {
            Toggle(isOn: $cleanup) {
                Text("Remove fillers and repetitions")
                Text("Downloads \(ProgressDetail.size(ProgressDetail.cleanupMegabytes)). Works only on German transcripts.")
            }
            Toggle(isOn: $smooth) {
                Text("Smooth the wording with a language model")
                Text(
                    "Downloads \(ProgressDetail.size(ProgressDetail.smoothingMegabytes)) and takes about \(smoothingTime) per hour of recording. Works only on German transcripts and can change the meaning."
                )
            }
        }
        .onChange(of: cleanup) { Task { await Transcriber.removeSwitchedOffModels() } }
    }
}

private struct UpdateSettings: View {
    @AppStorage(Updater.automaticKey) private var automatic = true
    private let updater = Updater.shared

    var body: some View {
        Section("Updates") {
            if updater.release != nil {
                VStack(alignment: .leading, spacing: Space.s) {
                    UpdateStatus(updater: updater)
                    UpdateActions(updater: updater)
                }
            } else {
                LabeledContent {
                    let checking = updater.state == .checking || updater.state == .unchecked
                    Button("Check Now") { Task { await updater.check() } }
                        .opacity(checking ? 0 : 1)
                        .disabled(checking)
                        .accessibilityHidden(checking)
                        .overlay(alignment: .trailing) {
                            if checking { ProgressView().controlSize(.small) }
                        }
                } label: {
                    UpdateStatus(updater: updater)
                }
            }
            Toggle("Download updates automatically", isOn: $automatic)
        }
        .task { if updater.state == .unchecked { await updater.check() } }
        .onChange(of: automatic) { updater.automaticChanged() }
    }
}

struct AgentCommandRow: View {
    @State private var state = AgentCommand.state
    @State private var problem: String?

    var body: some View {
        LabeledContent {
            if state == .installed {
                HStack {
                    Text("Installed").foregroundStyle(.secondary)
                    Button("Remove") { act(AgentCommand.remove) { String(localized: "Couldn’t remove: \($0)") } }
                }
            } else {
                Button("Install") { act(AgentCommand.install) { String(localized: "Couldn’t install: \($0)") } }
                    .disabled(state == .taken || state == .translocated)
            }
        } label: {
            Text("“rigo” command for AI agents")
            if let problem {
                Text(problem)
            } else {
                switch state {
                case .notInstalled:
                    Text("Links “rigo” in /usr/local/bin. macOS may ask for your password.")
                case .installed:
                    EmptyView()
                case .otherCopy(let app):
                    Text("Linked to the copy at \((app as NSString).abbreviatingWithTildeInPath). Install switches to the running app.")
                case .taken:
                    Text("Another program is already installed as “rigo”.")
                case .translocated:
                    Text("Move Rigo to Applications first.")
                }
            }
        }
        .onAppear { state = AgentCommand.state }
    }

    private func act(_ action: () throws -> Void, failed: (String) -> String) {
        do {
            try action()
            problem = nil
        } catch {
            problem = failed(error.localizedDescription)
        }
        state = AgentCommand.state
    }
}

extension FocusedValues {
    @Entry var editor: EditorModel?
    @Entry var addRecording: AddRecordingAction?
    @Entry var export: ExportAction?
    @Entry var history: HistoryActions?
    @Entry var findInProject: FindInProjectAction?
    @Entry var textField: Bool?
}

struct HistoryActions {
    let document: ProjectDocument
    let id: UUID
    let undoManager: UndoManager?
}

struct UndoCommands: View {
    @FocusedValue(\.history) private var focusedHistory
    @FocusedValue(\.textField) private var textField

    private var history: HistoryActions? { textField == true ? nil : focusedHistory }

    var body: some View {
        let entries = history.flatMap { $0.document.edits.histories[$0.id] }
        Button(entries?.done.last.map { String(localized: "Undo \($0.title)") } ?? String(localized: "Undo")) { act(redo: false) }
            .keyboardShortcut("z")
            .disabled(history != nil && entries?.done.isEmpty != false)
        Button(entries?.undone.last.map { String(localized: "Redo \($0.title)") } ?? String(localized: "Redo")) { act(redo: true) }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(history != nil && entries?.undone.isEmpty != false)
    }

    private func act(redo: Bool) {
        if let history = focusedHistory, (NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor != true {
            history.document.undo(history.id, redo: redo, undoManager: history.undoManager)
        } else {
            NSApp.sendAction(Selector(redo ? "redo:" : "undo:"), to: nil, from: nil)
        }
    }
}

struct AddRecordingAction {
    let run: () -> Void
}

struct ExportAction {
    let run: () -> Void
}

struct FindInProjectAction {
    let run: () -> Void
}

struct AddRecordingButton: View {
    @FocusedValue(\.addRecording) private var addRecording

    var body: some View {
        Button("Add Recording…") { addRecording?.run() }
            .keyboardShortcut("i", modifiers: [.command, .shift])
            .disabled(addRecording == nil)
    }
}

struct ExportButton: View {
    @FocusedValue(\.export) private var export

    var body: some View {
        Button("Export…") { export?.run() }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(export == nil)
    }
}

struct LocateRecordingButton: View {
    @FocusedValue(\.editor) private var editor

    var body: some View {
        Button("Locate Recording…") { editor?.locate?() }
            .disabled(editor == nil)
    }
}

struct FindCommands: View {
    @FocusedValue(\.findInProject) private var findInProject

    var body: some View {
        Menu("Find") {
            Button("Find…") { find(.showFindInterface) }
                .keyboardShortcut("f")
            Button("Find and Replace…") { find(.showReplaceInterface) }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Find in Project…") { findInProject?.run() }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(findInProject == nil)
            Button("Find Next") { find(.nextMatch) }
                .keyboardShortcut("g")
            Button("Find Previous") { find(.previousMatch) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
            Button("Use Selection for Find") { find(.setSearchString) }
                .keyboardShortcut("e")
        }
    }

    private func find(_ action: NSTextFinder.Action) {
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: sender)
    }
}

struct ReviewCommands: View {
    @FocusedValue(\.editor) private var editor

    var body: some View {
        Button("Next Word to Check") { editor?.transcriptView?.step(1) }
            .keyboardShortcut("u")
            .disabled(editor == nil)
        Button("Previous Word to Check") { editor?.transcriptView?.step(-1) }
            .keyboardShortcut("u", modifiers: [.command, .shift])
            .disabled(editor == nil)
        Button("Add to Dictionary") {
            guard let textView = editor?.transcriptView?.textView else { return }
            let term = Style.term((textView.string as NSString).substring(with: textView.selectedRange()))
            if term.isEmpty { NSSound.beep() } else { editor?.addToDictionary?(term) }
        }
        .keyboardShortcut("d")
        .disabled(editor == nil)
        Button("Rename Speaker…") { editor?.transcriptView?.renameSpeakerAtCaret() }
            .disabled(editor == nil)
    }
}

struct PlaybackCommands: View {
    @FocusedValue(\.editor) private var editor

    var body: some View {
        Button { editor?.playPause() } label: { editor?.player?.isPlaying == true ? Text("Pause") : Text("Play") }
            .keyboardShortcut("k")
            .disabled(editor?.player == nil)
        Button("Play from Caret") { editor?.playFromCaret() }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(editor?.player == nil)
        Divider()
        Button("Back 3 Seconds") { editor?.skip(by: -EditorModel.skip) }
            .keyboardShortcut("j")
            .disabled(editor?.player == nil)
        Button("Forward 3 Seconds") { editor?.skip(by: EditorModel.skip) }
            .keyboardShortcut("l")
            .disabled(editor?.player == nil)
        Divider()
        Button("Slower") { editor?.stepRate(-1) }
            .keyboardShortcut("j", modifiers: [.command, .shift])
            .disabled(editor?.player == nil)
        Button("Faster") { editor?.stepRate(1) }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(editor?.player == nil)
        Picker("Speed", selection: Binding(get: { editor?.player?.rate ?? 1 }, set: { editor?.player?.rate = $0 })) {
            ForEach(EditorModel.rates, id: \.self) { Text(PlayerBar.label($0)).tag($0) }
        }
        .disabled(editor?.player == nil)
    }
}
