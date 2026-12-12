import AVFoundation
import SwiftUI
import TranscribeKit

enum SidebarItem: Hashable {
    case interview(UUID)
}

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
    @State private var registration = UUID()
    @State private var hider = WindowHider()
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var query = ""
    @FocusState private var searching: Bool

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
            Sidebar(
                document: document, transcriber: transcriber, name: projectName,
                selection: Binding(get: { selection }, set: { if $0 != nil { selection = $0 } }), query: query,
                reveal: revealer(focuses: false), add: { choosing = true }, remove: remove, rename: rename)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: Self.sidebarMax)
        } detail: {
            detail
                .overlay(alignment: .bottomTrailing) { UpdateNotice(bottom: showsPlayer ? PlayerBar.height + 1 : 0) }
                .frame(minWidth: 0, maxWidth: .infinity)
                .inspector(isPresented: Binding(get: { showsInspector && selectedID != nil }, set: { showsInspector = $0 })) {
                    Inspector(
                        document: document, id: selectedID, editor: editor, transcriber: transcriber, tab: $inspectorTab,
                        showsOriginal: $showsOriginal)
                        .inspectorColumnWidth(min: 260, ideal: 290, max: Self.inspectorMax)
                }
        }
        .frame(minWidth: 2 * Self.sidebarMax + Self.inspectorMax)
        .searchable(text: $query, placement: .sidebar, prompt: "Find in Project")
        .searchFocused($searching)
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
            if document.project.transcripts[interview.id] != nil {
                Text("Deletes its transcript and corrections; the recording file stays.")
            } else {
                Text("Deletes its dictionary; the recording file stays.")
            }
        }
        .sheet(isPresented: $exporting) {
            if let id = selectedID { ExportSheet(document: document, id: id, showsOriginal: showsOriginal) }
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
                if !closed {
                    dismissWindow(id: StartView.id)
                } else if !shown {
                    openWindow(id: StartView.id)
                }
            }
            DispatchQueue.main.async { dismissWindow(id: StartView.id) }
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
            DispatchQueue.main.async {
                if NSDocumentController.shared.documents.isEmpty { openWindow(id: StartView.id) }
            }
        }
        .onChange(of: document.project.interviews.filter { $0.queued != nil }.count) { _, _ in transcriber.start() }
        .onChange(of: document.project.interviews.map(\.dictionary)) { _, _ in transcriber.dictionaryChanged() }
        .onChange(of: document.project.interviews.map(\.id)) { _, ids in
            if selectedID.map(ids.contains) != true { selection = ids.first.map { .interview($0) } }
        }
        .onChange(of: selection) { _, new in
            if case .interview(let id) = new, transcriber.finished.contains(id) { transcriber.dismissFinished(id) }
            if case .interview(let id) = new, editor.reveal?.id != id, let word = Place[id].word {
                editor.reveal = (id, word..<word + 1, nil, false, true)
                if editor.transcriptView?.id == id { editor.transcriptView?.revealPending() }
            }
            showsOriginal = false
            editor.reviewFilter = .toCheck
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

    private func register() {
        let editor = editor
        OpenProjects.shared.register(OpenProjects.Window(
            url: fileURL, document: document, transcriber: transcriber,
            view: { [selection = $selection, showsInspector = $showsInspector, tab = $inspectorTab, exporting = $exporting] in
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

    private func revealer(focuses: Bool) -> @MainActor (UUID, Range<Int>?, String?) -> Void {
        { [selection = $selection, editor] id, words, mark in
            selection.wrappedValue = .interview(id)
            guard words != nil || mark != nil else { return }
            editor.reveal = (id, words, mark, true, focuses)
            if editor.transcriptView?.id == id { editor.transcriptView?.revealPending() }
        }
    }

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

    private static func remove(_ id: UUID, selection: Binding<SidebarItem?>, document: ProjectDocument, transcriber: Transcriber) {
        if selection.wrappedValue == .interview(id) {
            let interviews = document.project.interviews
            let index = interviews.firstIndex { $0.id == id } ?? 0
            let rest = interviews.filter { $0.id != id }
            selection.wrappedValue = rest.isEmpty ? nil : .interview(rest[min(index, rest.count - 1)].id)
        }
        transcriber.remove(id)
    }

    private func rename(_ id: UUID) {
        selection = .interview(id)
        editor.focusesTitle = true
    }

    private func locate(_ interview: Interview) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audiovisualContent]
        panel.message = String(localized: "Where is “\(interview.queued?.name ?? interview.title)”?")
        panel.prompt = String(localized: "Locate")
        panel.begin { response in
            guard response == .OK, let url = panel.url, transcriber.failures[interview.id] == .unreadable else { return }
            guard let recording = Recording(reading: url) else {
                problem = Problem(
                    // ast-grep-ignore: title-case
                    title: String(localized: "Rigo can’t read “\(url.lastPathComponent)”."),
                    message: String(localized: "Add an audio or video recording that macOS can play, such as M4A, MP3, WAV, MP4 or MOV."))
                return
            }
            document.relocate(interview.id, to: recording, undoManager: undoManager)
            transcriber.retry(interview.id)
        }
    }

    private func export() {
        editor.transcriptView?.storeEdits()
        exporting = true
    }

    private func showDictionary() {
        inspectorTab = .dictionary
        showsInspector = true
    }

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

