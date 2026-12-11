import AVFoundation
import SwiftUI
import TranscribeKit

/// What the sidebar selects: an interview.
enum SidebarItem: Hashable {
    case interview(UUID)
}

/// A project window: the interviews in the sidebar, the selected one in the middle, the review and the dictionary
/// in the inspector.
struct ProjectView: View {
    @ObservedObject var document: ProjectDocument
    let fileURL: URL?
    @Environment(\.undoManager) private var undoManager
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @State private var selection: SidebarItem?
    @State private var transcriber = Transcriber()
    @State private var editor = EditorModel()
    @State private var showsInspector = false
    @State private var inspectorTab = InspectorTab.review
    @State private var showsOriginal = false
    @State private var choosing = false
    @State private var exporting = false
    @State private var problem: Problem?
    @State private var removing: Interview?
    /// The window's entry in `OpenProjects`, for the command line.
    @State private var registration = UUID()
    @State private var hider = WindowHider()
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var query = ""
    @FocusState private var searching: Bool

    /// The widest the sidebar and the inspector can be dragged.
    static let sidebarMax: CGFloat = 320
    static let inspectorMax: CGFloat = 380

    var projectName: String {
        fileURL.map { $0.deletingPathExtension().lastPathComponent } ?? String(localized: "Untitled")
    }

    var selectedID: UUID? {
        if case .interview(let id) = selection { id } else { nil }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            // A project with interviews always shows one, so a click beside the rows keeps the selection.
            Sidebar(
                document: document, transcriber: transcriber, name: projectName,
                selection: Binding(get: { selection }, set: { if $0 != nil { selection = $0 } }), query: query,
                reveal: revealer(focuses: false), add: { choosing = true }, remove: remove, rename: rename)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: Self.sidebarMax)
        } detail: {
            // The inspector on the detail column: on the whole split view, it sends the window into an endless layout
            // loop. The detail lies under the sidebar and the inspector, and SwiftUI adds their widths to its minimum,
            // so a minimum of its own would grow with them and with what it shows (a header's speakers, the smoothing's
            // progress) and widen the window. It has none, and the window's minimum below is the most they add.
            detail
                .overlay(alignment: .bottomTrailing) { UpdateNotice(bottom: showsPlayer ? PlayerBar.height + 1 : 0) }
                .frame(minWidth: 0, maxWidth: .infinity)
                // The project's overview has nothing to review and no dictionary, so the inspector waits for an
                // interview.
                .inspector(isPresented: Binding(get: { showsInspector && selectedID != nil }, set: { showsInspector = $0 })) {
                    Inspector(
                        document: document, id: selectedID, editor: editor, transcriber: transcriber, tab: $inspectorTab,
                        showsOriginal: $showsOriginal)
                        .inspectorColumnWidth(min: 260, ideal: 290, max: Self.inspectorMax)
                }
        }
        // The sidebar counts twice, as the detail lies under it: the window then never needs more than it has, and only
        // the user resizes it.
        .frame(minWidth: 2 * Self.sidebarMax + Self.inspectorMax)
        .searchable(text: $query, placement: .sidebar, prompt: "Find in Project")
        .searchFocused($searching)
        // The search reads what the view shows.
        .onChange(of: query) {
            editor.transcriptView?.storeEdits()
            editor.transcriptView?.textView?.found = nil
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: export) {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export (⇧⌘E)")
                .disabled(!canExport)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    if showsInspector && inspectorTab != .review { inspectorTab = .review } else { showsInspector.toggle() }
                } label: {
                    Label("Review", systemImage: "checklist")
                }
                .help("Review (⌃⌘I)")
                .disabled(selectedID == nil)
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audiovisualContent], allowsMultipleSelection: true) {
            if case .success(let urls) = $0 { add(urls) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            add(urls)
            return true
        }
        .alert(
            problem?.title ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
            presenting: problem, actions: { _ in }, message: { Text($0.message) }
        )
        .confirmationDialog(
            "Remove “\(removing?.title ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { interview in
            Button("Remove", role: .destructive) { removeNow(interview.id) }
        } message: { interview in
            // As it is now: it may finish while this asks.
            if document.project.transcripts[interview.id] != nil {
                Text("Deletes its transcript and corrections; the recording file stays.")
            } else {
                Text("Deletes its dictionary; the recording file stays.")
            }
        }
        .sheet(isPresented: $exporting) {
            if let id = selectedID { ExportSheet(document: document, id: id) }
        }
        .background(
            HidesWhileTranscribing(hider: hider, transcribing: transcriber.transcribing, failed: !transcriber.failures.isEmpty))
        .focusedSceneValue(\.addRecording, AddRecordingAction { choosing = true })
        .focusedSceneValue(\.findInProject, FindInProjectAction {
            columns = .all
            searching = true
        })
        .focusedSceneValue(\.export, canExport ? ExportAction(run: export) : nil)
        .focusedSceneValue(\.history, selectedID.map { HistoryActions(document: document, id: $0, undoManager: undoManager) })
        .onAppear {
            transcriber.document = document
            transcriber.undoManager = undoManager
            transcriber.start()
            editor.addToDictionary = { addTerm($0) }
            hider.closedChanged = { [transcriber] closed in
                transcriber.windowClosed = closed
                let shown = NSDocumentController.shared.documents.contains {
                    $0.windowControllers.contains { $0.window?.isVisible == true }
                }
                // Shown again, as a project that opens; hidden, as when the last project closes: then the start window
                // shows what goes on transcribing.
                if !closed {
                    dismissWindow(id: StartView.id)
                } else if !shown {
                    openWindow(id: StartView.id)
                }
            }
            // A project is open: the start window has done its job. Not before the next turn: while its file sheet is
            // still closing, the start window stays.
            DispatchQueue.main.async { dismissWindow(id: StartView.id) }
            // The interview shown last, where the user left off, or else the first.
            let shown = document.project.interviews.compactMap { interview in Place[interview.id].shown.map { (interview.id, $0) } }
            selection = (shown.max(by: { $0.1 < $1.1 })?.0 ?? document.project.interviews.first?.id).map { .interview($0) }
            let dropped = document.takeRecordingsToAdd()
            if !dropped.isEmpty { add(dropped) }
            register()
        }
        .onChange(of: fileURL) { _, _ in register() }
        .onDisappear {
            transcriber.stop()
            OpenProjects.shared.unregister(registration)
            // The last project closed: back to the start window rather than an app without a window. The document
            // leaves the document controller after its window, so this looks once it has.
            DispatchQueue.main.async {
                if NSDocumentController.shared.documents.isEmpty { openWindow(id: StartView.id) }
            }
        }
        .onChange(of: document.project.interviews.filter { $0.queued != nil }.count) { _, _ in transcriber.start() }
        .onChange(of: document.project.interviews.map(\.dictionary)) { _, _ in transcriber.dictionaryChanged() }
        // A project with interviews always shows one, also after the command line adds the first.
        .onChange(of: document.project.interviews.map(\.id)) { _, ids in
            if selectedID.map(ids.contains) != true { selection = ids.first.map { .interview($0) } }
        }
        .onChange(of: selection) { _, new in
            // "Done" is for someone who watched the interview finish: chosen afterwards, it opens its transcript.
            if case .interview(let id) = new, transcriber.finished.contains(id) { transcriber.dismissFinished(id) }
            // Where the user left off, unless the command line asked for a place.
            if case .interview(let id) = new, editor.reveal?.id != id, let word = Place[id].word {
                editor.reveal = (id, word..<word + 1, nil, false, true)
                if editor.transcriptView?.id == id { editor.transcriptView?.revealPending() }
            }
            showsOriginal = false
            // Terms belong to their interview, so another one starts with the words to check.
            editor.reviewFilter = .toCheck
            // The window's own undo has only the typing in its fields, which belongs to the views that are gone; each
            // interview's changes have their history in the document.
            undoManager?.removeAllActions()
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .interview(let id):
            if let interview = document.project.interviews.first(where: { $0.id == id }) {
                if interview.queued != nil || transcriber.finished.contains(id) {
                    ProgressDetail(
                        document: document, interview: interview, transcriber: transcriber, remove: { remove(interview) },
                        locate: { locate(interview) })
                        .id(id)
                } else {
                    EditorView(document: document, id: id, editor: editor, transcriber: transcriber, showsOriginal: showsOriginal)
                        .id(id)
                }
            } else {
                overview
            }
        default:
            overview
        }
    }

    /// Whether the detail shows a transcript, with the player bar at its bottom.
    private var showsPlayer: Bool {
        guard let id = selectedID, let interview = document.project.interviews.first(where: { $0.id == id }) else { return false }
        return interview.queued == nil && !transcriber.finished.contains(id) && document.project.transcripts[id] != nil
    }

    private var overview: some View {
        Overview(add: { choosing = true }, drop: add)
    }

    private var canExport: Bool {
        selectedID.map { document.project.transcripts[$0] != nil } ?? false
    }

    /// Tells the command line about the window, and again when its file changes.
    private func register() {
        let editor = editor
        OpenProjects.shared.register(OpenProjects.Window(
            url: fileURL, document: document, transcriber: transcriber,
            view: { [selection = $selection, showsInspector = $showsInspector, tab = $inspectorTab, exporting = $exporting] in
                // Only an interview shows the inspector.
                guard case .interview = selection.wrappedValue, showsInspector.wrappedValue else {
                    return (selection.wrappedValue, nil, exporting.wrappedValue)
                }
                return (selection.wrappedValue, tab.wrappedValue, exporting.wrappedValue)
            },
            storeEdits: { editor.transcriptView?.storeEdits() },
            show: { [hider] in hider.show() },
            close: { [hider] in hider.close() },
            reveal: revealer(focuses: true),
            remove: { [selection = $selection, document, transcriber] id in
                Self.remove(id, selection: selection, document: document, transcriber: transcriber)
            }), for: registration)
    }

    /// Shows an interview, and in its transcript recognized words or a mark if given (`EditorModel.reveal`).
    private func revealer(focuses: Bool) -> @MainActor (UUID, Range<Int>?, String?) -> Void {
        { [selection = $selection, editor] id, words, mark in
            selection.wrappedValue = .interview(id)
            guard words != nil || mark != nil else { return }
            editor.reveal = (id, words, mark, true, focuses)
            // A transcript already on screen shows it now; one that opens, once it is laid out.
            if editor.transcriptView?.id == id { editor.transcriptView?.revealPending() }
        }
    }

    /// Removes an interview; one with a transcript or a dictionary only after asking.
    private func remove(_ interview: Interview) {
        if interview.queued == nil || !interview.dictionary.isEmpty {
            removing = interview
        } else {
            removeNow(interview.id)
        }
    }

    private func removeNow(_ id: UUID) {
        Self.remove(id, selection: $selection, document: document, transcriber: transcriber)
    }

    /// Removes an interview without asking; when it is shown, its neighbour below, or else above, is shown instead.
    private static func remove(_ id: UUID, selection: Binding<SidebarItem?>, document: ProjectDocument, transcriber: Transcriber) {
        if selection.wrappedValue == .interview(id) {
            let interviews = document.project.interviews
            let index = interviews.firstIndex { $0.id == id } ?? 0
            let rest = interviews.filter { $0.id != id }
            selection.wrappedValue = rest.isEmpty ? nil : .interview(rest[min(index, rest.count - 1)].id)
        }
        transcriber.remove(id)
    }

    /// Shows a transcribed interview with its name in the header ready to type over.
    private func rename(_ id: UUID) {
        selection = .interview(id)
        editor.focusesTitle = true
    }

    /// Asks where a queued interview's recording is now, and transcribes it from there.
    private func locate(_ interview: Interview) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audiovisualContent]
        panel.message = String(localized: "Where is “\(interview.queued?.name ?? interview.title)”?")
        panel.prompt = String(localized: "Locate")
        panel.begin { response in
            // Not when the command line's retry found the recording meanwhile.
            guard response == .OK, let url = panel.url, transcriber.failures[interview.id] == .unreadable else { return }
            guard let recording = Recording(reading: url) else {
                problem = Problem(
                    // An alert's title that is a sentence, as Add Recording… writes it.
                    // ast-grep-ignore: title-case
                    title: String(localized: "Rigo can’t read “\(url.lastPathComponent)”."),
                    message: String(localized: "Add an audio or video recording that macOS can play, such as M4A, MP3, WAV, MP4 or MOV."))
                return
            }
            document.relocate(interview.id, to: recording, undoManager: undoManager)
            transcriber.retry(interview.id)
        }
    }

    /// Stores what was typed last, then asks how to export.
    private func export() {
        editor.transcriptView?.storeEdits()
        exporting = true
    }

    private func showDictionary() {
        inspectorTab = .dictionary
        showsInspector = true
    }

    /// Adds recordings to the project; the transcriber picks them up. The first one is shown.
    private func add(_ urls: [URL]) {
        var first: UUID?
        var unreadable: [String] = []
        for url in urls {
            guard let recording = Recording(reading: url) else {
                unreadable.append(url.lastPathComponent)
                continue
            }
            let id = document.add(recording, undoManager: undoManager)
            first = first ?? id
        }
        if let first { selection = .interview(first) }
        transcriber.start()
        if !unreadable.isEmpty {
            problem = Problem(
                title: unreadable.count == 1
                    ? String(localized: "Rigo can’t read “\(unreadable[0])”.")
                    : String(localized: "Rigo can’t read \(unreadable.count) files."),
                message: String(localized: "Add an audio or video recording that macOS can play, such as M4A, MP3, WAV, MP4 or MOV."))
        }
    }

    /// Adds a term to the open interview's dictionary.
    private func addTerm(_ term: String) {
        guard let id = selectedID else { return }
        guard !term.isEmpty else { return }
        _ = try? document.apply(.dictionary(add: [term], remove: []), to: id, by: .user, undoManager: undoManager)
        showDictionary()
    }
}

struct Problem {
    let title: String
    let message: String
}

