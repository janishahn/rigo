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
        if !UserDefaults.standard.bool(forKey: Agent.launchedKey) { Task { await announceUpdate() } }
    }

    /// Quitting stops the projects the user closed while they transcribe, so it asks first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let closed = OpenProjects.shared.windows.values.filter { $0.transcriber.windowClosed }
        guard !closed.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = String(localized: "Quit and stop transcribing?")
        let names = closed.map(\.name).sorted().formatted(.list(type: .and))
        alert.informativeText = String(
            localized: "Still transcribing: \(names). Unfinished transcriptions resume when you reopen the project.")
        alert.addButton(withTitle: String(localized: "Quit"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AgentServer.stop()
    }

    /// Asks GitHub for the latest release and says once when one is newer than this version. Without a connection,
    /// or while the repository has no public release, it says nothing.
    private func announceUpdate() async {
        guard let release = try? await latestRelease() else { return }
        let latest = release.version
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard latest.compare(current, options: .numeric) == .orderedDescending,
            UserDefaults.standard.string(forKey: "announcedVersion") != latest
        else { return }
        UserDefaults.standard.set(latest, forKey: "announcedVersion")
        let alert = NSAlert()
        alert.messageText = String(localized: "Rigo \(latest) is available.")
        alert.informativeText = String(localized: "You have version \(current).")
        alert.addButton(withTitle: String(localized: "Download"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
    }
}

/// The latest release on GitHub: its version and its page; nil while the repository has no public release.
func latestRelease() async throws -> (version: String, page: URL)? {
    struct Release: Decodable {
        let tagName: String
        let htmlUrl: URL
    }
    let (data, response) = try await URLSession.shared.data(
        from: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
    switch (response as? HTTPURLResponse)?.statusCode {
    case 200:
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Release.self, from: data)
        return (String(release.tagName.trimmingPrefix("v")), release.htmlUrl)
    case 404: return nil
    case let status:
        throw URLError(
            .badServerResponse,
            userInfo: [
                NSLocalizedDescriptionKey: "GitHub returned an unexpected response (\(status.map(String.init) ?? "no status"))."
            ])
    }
}

struct SettingsView: View {
    @AppStorage(Transcriber.cohereKey) private var cohere = Transcriber.cohereByDefault
    @AppStorage(Transcriber.cleanupKey) private var cleanup = true
    @AppStorage(Transcriber.smoothKey) private var smooth = false

    var body: some View {
        // How long the smoothing takes per hour of recording, and the memory the larger model needs.
        let smoothingTime = Duration.seconds(20 * 60).formatted(.units(allowed: [.minutes], width: .condensedAbbreviated))
        let cohereMemory = Int64(4 << 30).formatted(.byteCount(style: .memory))
        Form {
            Section {
                Toggle(isOn: $cleanup) {
                    Text("Remove fillers and repetitions")
                    Text("German only; \(ProgressDetail.size(ProgressDetail.cleanupMegabytes)) download. “Show original transcript” still shows every word.")
                }
                Toggle(isOn: $smooth) {
                    Text("Smooth the wording with a language model")
                    Text(
                        "German only; \(ProgressDetail.size(ProgressDetail.smoothingMegabytes)) download, about \(smoothingTime) per hour of recording. Can change the meaning; undo each change in Review."
                    )
                }
                Toggle(isOn: $cohere) {
                    Text("Transcribe unclear passages again with a larger model")
                    Text("\(ProgressDetail.size(ProgressDetail.cohereMegabytes)) download, about \(cohereMemory) of memory.")
                }
            } footer: {
                Text("Changes apply to new transcriptions.")
            }
            Section {
                AgentCommandRow()
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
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
    let id: UUID
    let undoManager: UndoManager?
}

/// Undo and Redo take back the changes of the interview the window shows, from its history in the document
/// (`Edits`); in a text field, its typing.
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
        // The keyboard decides, as a popover's text field still counts as focused for a moment after the popover closed.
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

/// Play/Pause is Escape or Command-K, and skipping Command-J and Command-L: no shortcut types or deletes text.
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
