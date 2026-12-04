import AppKit
import SwiftUI
import TranscribeKit

/// The app's repository on GitHub, for issues and releases.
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
                Divider()
                CodingCommands()
            }
            CommandMenu("Playback") {
                PlaybackCommands()
            }
            CommandGroup(replacing: .help) {
                Link("Report an Issue…", destination: URL(string: "https://github.com/\(repository)/issues")!)
            }
        }
        // Instead of an open panel, the app shows a window of its own when no project is open: at launch, and when the
        // last project closes.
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
        Task.detached(priority: .background) { Pipeline.removeUnusedModels() }
        // Started by an agent, the app may have no one in front of it.
        if !UserDefaults.standard.bool(forKey: Agent.launchedKey) { Updater.shared.start() }
    }

    /// Quitting stops the projects the user closed while they transcribe, so it asks first. Relaunching for an update
    /// asked already (`Updater.update`), and replaces the app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Updater.shared.relaunching != nil {
            do { try Updater.shared.install() } catch { return .terminateCancel }
            return .terminateNow
        }
        let closed = OpenProjects.shared.windows.values.filter { $0.transcriber.windowClosed }
        return Self.confirmStopping(Array(closed), relaunch: false) ? .terminateNow : .terminateCancel
    }

    /// Asks whether to stop the projects that transcribe; true when there are none or the user agrees.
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
        // The projects open in windows open again with the new version, and go on transcribing.
        Updater.shared.relaunch()
    }
}

/// Settings, in panes listed in a sidebar as macOS's own settings are.
struct SettingsView: View {
    enum Pane: Hashable, CaseIterable {
        case transcription, agents, updates
    }

    @State private var pane: Pane? = .transcription

    var body: some View {
        NavigationSplitView {
            List(Pane.allCases, id: \.self, selection: $pane) { pane in
                switch pane {
                case .transcription: Label("Transcription", systemImage: "waveform")
                case .agents: Label("AI Agents", systemImage: "terminal")
                case .updates: Label("Updates", systemImage: "arrow.down.circle")
                }
            }
            // The width alone is not kept in the Settings window: the split view starts at its own default.
            .frame(minWidth: 200)
            .navigationSplitViewColumnWidth(200)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            Group {
                switch pane ?? .transcription {
                case .transcription: TranscriptionSettings().navigationTitle("Transcription")
                case .agents: Form { AgentCommandRow() }.navigationTitle("AI Agents")
                case .updates: UpdateSettings().navigationTitle("Updates")
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 720, height: 460)
    }
}

private struct TranscriptionSettings: View {
    @AppStorage(Transcriber.cohereKey) private var cohere = Transcriber.cohereByDefault
    @AppStorage(Transcriber.cleanupKey) private var cleanup = true
    @AppStorage(Transcriber.smoothKey) private var smooth = false

    var body: some View {
        // How long the smoothing takes per hour of recording, and the memory the larger model needs.
        let smoothingTime = Duration.seconds(20 * 60).formatted(.units(allowed: [.minutes], width: .condensedAbbreviated))
        let cohereMemory = Int64(4 << 30).formatted(.byteCount(style: .memory))
        Form {
            Section("Recognition") {
                Toggle(isOn: $cohere) {
                    Text("Transcribe unclear passages again with a larger model")
                    Text("\(ProgressDetail.size(ProgressDetail.cohereMegabytes)) download, about \(cohereMemory) of memory.")
                }
            }
            Section {
                Toggle(isOn: $cleanup) {
                    Text("Remove fillers and repetitions")
                    Text("\(ProgressDetail.size(ProgressDetail.cleanupMegabytes)) download. “Show original transcript” still shows every word.")
                }
                Toggle(isOn: $smooth) {
                    Text("Smooth the wording with a language model")
                    Text(
                        "\(ProgressDetail.size(ProgressDetail.smoothingMegabytes)) download, about \(smoothingTime) per hour of recording. Can change the meaning; undo each change in Review."
                    )
                }
            } header: {
                Text("German transcripts")
            } footer: {
                Text("Changes apply to new transcriptions.")
            }
        }
    }
}

private struct UpdateSettings: View {
    @AppStorage(Updater.automaticKey) private var automatic = true
    private let updater = Updater.shared

    var body: some View {
        Form {
            Section {
                if updater.release != nil {
                    VStack(alignment: .leading, spacing: Space.s) {
                        UpdateStatus(updater: updater)
                        UpdateActions(updater: updater)
                    }
                } else {
                    LabeledContent {
                        if updater.state == .checking || updater.state == .unchecked {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Check Now") { Task { await updater.check() } }
                        }
                    } label: {
                        UpdateStatus(updater: updater)
                    }
                }
            }
            Section {
                Toggle(isOn: $automatic) {
                    Text("Download updates automatically")
                    Text("Rigo installs one only when you choose Update and Relaunch.")
                }
            }
        }
        // Opened while nothing has checked yet, as when an agent started the app.
        .task { if updater.state == .unchecked { await updater.check() } }
        .onChange(of: automatic) { updater.automaticChanged() }
    }
}

/// Installs or removes the `rigo` command (`AgentCommand`).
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
    /// The front window's transcript editor, when it shows a transcript.
    @Entry var editor: EditorModel?
    /// Plays or pauses the passage selected in Codes, or played last in the Table.
    @Entry var passagePlayback: PassagePlaybackAction?
    /// Asks the front window for recordings to add.
    @Entry var addRecording: AddRecordingAction?
    /// Asks the front window to export the open transcript.
    @Entry var export: ExportAction?
    /// The history of the interview the front window shows.
    @Entry var history: HistoryActions?
    /// Shows the front window's search.
    @Entry var findInProject: FindInProjectAction?
    /// Set while a text field has the keyboard, whose typing Undo and Redo then take back.
    @Entry var textField: Bool?
}

struct HistoryActions {
    let document: ProjectDocument
    /// The interview the window shows; nil where it shows every interview, as Codes and Table do.
    let id: UUID?
    let undoManager: UndoManager?
}

/// Undo and Redo take back the changes of the interview the window shows, or of every interview in Codes and Table,
/// and of the project's codes, facts and guide, from their histories in the document (`Edits`), the newest first; in a
/// text field, its typing.
struct UndoCommands: View {
    @FocusedValue(\.history) private var focusedHistory
    @FocusedValue(\.textField) private var textField

    private var history: HistoryActions? { textField == true ? nil : focusedHistory }

    var body: some View {
        let edits = history?.document.edits
        let undo = history.flatMap { edits?.undoSource(showing: $0.id) }.flatMap { edits?.title(of: $0, redo: false) }
        let redo = history.flatMap { edits?.redoSource(showing: $0.id) }.flatMap { edits?.title(of: $0, redo: true) }
        Button(undo.map { String(localized: "Undo \($0)") } ?? String(localized: "Undo")) { act(redo: false) }
            .keyboardShortcut("z")
            .disabled(history != nil && undo == nil)
        Button(redo.map { String(localized: "Redo \($0)") } ?? String(localized: "Redo")) { act(redo: true) }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(history != nil && redo == nil)
    }

    private func act(redo: Bool) {
        // The keyboard decides, as a popover's text field still counts as focused for a moment after the popover closed.
        // A sheet's typing, and a text editor marked as a text field, take back their own.
        let responder = NSApp.keyWindow?.firstResponder
        let inSheet = NSApp.keyWindow?.sheetParent != nil
        let isNativeText = (responder as? NSTextView)?.isFieldEditor == true || (textField == true && responder is NSTextView)
        if let history = focusedHistory, !inSheet, !isNativeText {
            history.document.undo(showing: history.id, redo: redo, undoManager: history.undoManager)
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

struct PassagePlaybackAction {
    let isPlaying: Bool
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

/// Export is Shift-Command-E: Command-E is Use Selection for Find.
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

/// Find, without Jump to Selection: its Command-J skips back in the recording here.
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

/// Play/Pause is Escape or Command-K, and skipping Command-J and Command-L: no shortcut types or deletes text. In
/// Codes and the Table, Play and Pause are the passage's.
struct PlaybackCommands: View {
    @FocusedValue(\.editor) private var editor
    @FocusedValue(\.passagePlayback) private var passage

    var body: some View {
        Button {
            if let passage { passage.run() } else { editor?.playPause() }
        } label: {
            (passage?.isPlaying ?? editor?.player?.isPlaying) == true ? Text("Pause") : Text("Play")
        }
        .keyboardShortcut("k")
        .disabled(passage == nil && editor?.player == nil)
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
