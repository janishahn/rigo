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
            OpenProjects.shared.windows[registration] = nil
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
        OpenProjects.shared.windows[registration] = OpenProjects.Window(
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
            })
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

// MARK: - Sidebar

struct Sidebar: View {
    @ObservedObject var document: ProjectDocument
    let transcriber: Transcriber
    let name: String
    @Binding var selection: SidebarItem?
    let query: String
    let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void
    let add: () -> Void
    let remove: (Interview) -> Void
    let rename: (UUID) -> Void

    var body: some View {
        if query.count >= Transcript.shortestSearch {
            SearchResults(document: document, query: query, reveal: reveal)
        } else {
            interviews
        }
    }

    private var interviews: some View {
        List(selection: $selection) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text(name).font(.headline)
                Text(summary).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.vertical, Space.xxs)
            .selectionDisabled()
            if !document.project.interviews.isEmpty {
                Section {
                    ForEach(document.project.interviews) { interview in
                        InterviewRow(
                            document: document, interview: interview, transcriber: transcriber,
                            selected: selection == .interview(interview.id))
                            .tag(SidebarItem.interview(interview.id))
                            .contextMenu {
                                Button("Rename") { rename(interview.id) }
                                    .disabled(!renamable(interview))
                                Button("Remove", role: .destructive) { remove(interview) }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onKeyPress(.return) {
            guard case .interview(let id) = selection, let interview = document.project.interviews.first(where: { $0.id == id }),
                renamable(interview)
            else { return .ignored }
            rename(id)
            return .handled
        }
        // The rows scrolled under Add Recording… don't show through its label.
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .onDeleteCommand {
            if case .interview(let id) = selection, let interview = document.project.interviews.first(where: { $0.id == id }) {
                remove(interview)
            }
        }
        .safeAreaBar(edge: .bottom) {
            Button(action: add) {
                HStack {
                    Label("Add Recording…", systemImage: "plus")
                    Spacer()
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Add Recording…")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.row)
        }
    }

    /// Whether the interview shows its transcript, whose header holds its name.
    private func renamable(_ interview: Interview) -> Bool {
        interview.queued == nil && !transcriber.finished.contains(interview.id)
    }

    private var summary: String {
        let interviews = document.project.interviews
        guard !interviews.isEmpty else { return String(localized: "No interviews yet") }
        let seconds = interviews.reduce(0) { total, interview in
            total + (interview.queued?.duration ?? document.project.transcripts[interview.id]?.duration ?? 0)
        }
        return String(localized: "\(ProgressDetail.total(seconds)) in \(interviews.count) interviews")
    }
}

/// An interview in the sidebar: its name, a line that says where it is with its step's percent at the end, and the
/// number of words left to check.
struct InterviewRow: View {
    @ObservedObject var document: ProjectDocument
    let interview: Interview
    let transcriber: Transcriber
    /// Whether the sidebar has the row selected: red does not read on its selection's background.
    var selected = false
    /// Increased on a selected row, whose background is the accent colour.
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(interview.title)
                .lineLimit(1)
                .truncationMode(.middle)
            // A long step's name is cut at its end; its percent stays in view at the row's end.
            HStack(spacing: Space.s) {
                Text(state.text)
                    .truncationMode(.tail)
                if let percent {
                    Spacer(minLength: 0)
                    Text(percent)
                        .fixedSize()
                }
            }
            .font(.caption)
            .foregroundStyle(state.isProblem && !selected ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .monospacedDigit()
            .lineLimit(1)
            // Kept from when the interview waits to be transcribed or smoothed until it is, also through steps that
            // report no progress, so the row keeps its height. Not for a dictionary check, whose line has the percent,
            // nor for one that failed, which waits for Try Again.
            if (interview.queued != nil && transcriber.failures[interview.id] == nil) || transcriber.toSmooth.contains(interview.id)
                || transcriber.job(interview.id)?.kind == .smoothing
            {
                // Drawn rather than a ProgressView, which eases to each new value: it lagged the percent beside it and
                // refilled from empty at each step. The height is a mini bar's.
                Capsule()
                    .fill(.quaternary)
                    .overlay(alignment: .leading) {
                        GeometryReader { size in
                            Capsule().fill(prominence == .increased ? Color.white : Color.accentColor)
                                .frame(width: size.size.width * (state.fraction ?? 0))
                        }
                    }
                    .frame(height: 6)
                    .frame(height: 12)
                    // Hidden also while a dictionary check runs in a slot kept for smoothing.
                    .opacity(state.fraction == nil || transcriber.job(interview.id)?.kind == .dictionaryCheck ? 0 : 1)
                    // The percent beside the step says it.
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, Space.xxs)
        // As Mail counts unread messages: nothing when none are left.
        .badge(toCheck ?? 0)
    }

    /// The line under the interview's name, also what `rigo status` reports for it: where it is.
    var line: String { state.text }

    /// How far the step under way has got, at the end of the line.
    var percent: String? { state.fraction.map(ProgressDetail.percent) }

    /// The words left to check in the interview's transcript, as Review counts them; nil before it has one.
    var toCheck: Int? {
        guard interview.queued == nil, let transcript = document.project.transcripts[interview.id] else { return nil }
        let revision = document.project.revisions[interview.id] ?? 0
        if let counted = Self.counted[ObjectIdentifier(document)]?[interview.id], counted.revision == revision {
            return counted.count
        }
        let count = transcript.review.filter(\.mark.needsCheck).count
        Self.counted[ObjectIdentifier(document), default: [:]][interview.id] = (revision, count)
        return count
    }

    /// The words to check of each document's transcripts as last counted, by the transcript's revision: Review's list
    /// takes long to build, and the rows are drawn again on every change in the project and every step of progress. By
    /// document, as a copy of a project has the same interviews.
    private static var counted: [ObjectIdentifier: [UUID: (revision: Int, count: Int)]] = [:]

    /// Where the interview is, and how far its step has got: never all the way while it runs.
    var state: (text: String, isProblem: Bool, fraction: Double?) {
        if let failure = transcriber.failures[interview.id] {
            switch failure {
            case .noSpeech: return (String(localized: "No speech found"), true, nil)
            case .download: return (String(localized: "Couldn’t download the models"), true, nil)
            case .unreadable: return (String(localized: "Recording not found"), true, nil)
            case .failed: return (String(localized: "Couldn’t be transcribed"), true, nil)
            }
        }
        if let job = transcriber.job(interview.id) {
            // A download is the line while the work waits for it; those beside the work show on the progress page.
            if let download = job.download, download.blocks(job.stage) || job.kind == .dictionaryCheck {
                return (download.name, false, min(download.fraction, 0.99))
            }
            let step: String
            switch job.stage {
            case _ where job.kind == .dictionaryCheck: step = String(localized: "Looking for dictionary terms")
            case _ where job.kind == .laughter: return (String(localized: "Finding laughter"), false, nil)
            case .downloadingSmoothing: step = String(localized: "Downloading the smoothing model")
            case .preparing: step = String(localized: "Loading models")
            case .transcribing, .checkingWords, .retranscribing: step = String(localized: "Recognizing words")
            case .findingSpeakers: step = String(localized: "Finding speakers")
            case .cleaningUp: step = String(localized: "Removing fillers")
            case .smoothing: step = String(localized: "Smoothing")
            }
            return (step, false, job.fraction.map { min($0, 0.99) })
        }
        if interview.queued != nil { return (String(localized: "Waiting"), false, nil) }
        guard let transcript = document.project.transcripts[interview.id] else { return ("", false, nil) }
        return (ProgressDetail.length(transcript.duration), false, nil)
    }
}

// MARK: - Overview

/// A project without interviews: where recordings come in.
struct Overview: View {
    let add: () -> Void
    let drop: ([URL]) -> Void

    var body: some View {
        // Lower in a short window, which it never makes taller.
        DropZone(title: "Drop a recording here", detail: "Or [choose a file…](transcribe:choose)", choose: add, drop: drop)
            .frame(maxHeight: 260)
            .frame(maxWidth: 520)
            .padding(Space.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: Palette.paper))
    }

    /// A made-up conversation for the empty project's illustration.
    static let doodle: [SpeakerSpan] = [(0, 24, 0), (24, 90, 1), (90, 106, 0), (106, 172, 1), (172, 188, 0), (188, 200, 1)]
        .map { SpeakerSpan(start: $0.0, end: $0.1, color: Color(nsColor: Palette.speakers[$0.2])) }
    static let doodleLevels: [Float] = (0..<46).map { Float(0.35 + 0.35 * abs(Sketch.wobble($0 * 7))) }
}

/// Where recordings are dropped, in a hand-drawn outline, with a link that chooses them instead.
struct DropZone: View {
    let title: LocalizedStringKey
    /// Markdown whose `transcribe:choose` link calls `choose`.
    let detail: LocalizedStringKey
    let choose: () -> Void
    let drop: ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(spacing: Space.s) {
            PencilWaveform(levels: Overview.doodleLevels, spans: Overview.doodle, duration: 200, progress: 1, height: 28)
                .frame(width: 160)
            Text(title)
                .font(.title2.weight(.semibold))
            Text(detail)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .environment(\.openURL, OpenURLAction { _ in
                    choose()
                    return .handled
                })
        }
        .padding(Space.xxl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            SketchedOutline()
                .stroke(
                    targeted ? Color.accentColor : Color(nsColor: .tertiaryLabelColor),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: targeted ? [] : [5, 4]))
                .background(targeted ? Color.accentColor.opacity(0.06) : .clear, in: RoundedRectangle(cornerRadius: 16))
        }
        .dropDestination(for: URL.self) { urls, _ in
            drop(urls)
            return true
        } isTargeted: { targeted = $0 }
    }
}

// MARK: - Transcribing

/// An interview on its way to a transcript: one picture built up as the steps go (the recording's waveform as it is
/// read, inked by the words, in the speakers' colours once they are known, beside a small page of the transcript to be),
/// a line that says what runs and how long it will take, and the steps, ticked off as they finish. A model downloading
/// shows on a quiet line above the picture.
struct ProgressDetail: View {
    @ObservedObject var document: ProjectDocument
    let interview: Interview
    let transcriber: Transcriber
    /// Removes the interview as the sidebar's Remove does.
    let remove: () -> Void
    /// Asks where the missing recording is now.
    let locate: () -> Void
    /// Whether a model this transcription needs was missing, so the download line keeps its place.
    @State private var downloads = false
    /// The settings of the transcription under way or just finished, as the settings may change meanwhile.
    @State private var settings: (cohere: Bool, cleanup: Bool, smooth: Bool)?
    @State private var levels: [Float]?
    /// Who speaks when and where the words to check are, from the transcript before its cleanup, or the finished one
    /// for a page opened after: kept once known, so the picture does not change when the cleanup is done.
    @State private var drawn: (spans: [SpeakerSpan], marks: [(time: TimeInterval, kind: Mark.Kind)])?
    /// The height the title, picture, steps and buttons need, so a short window keeps the buttons in view.
    @State private var contentHeight: CGFloat = 0
    /// The steps done when the page last updated, nil before it shows: only a step done since draws its tick.
    @State private var wereDone: Set<Step>?

    /// The download size of both speech models, of the dictionary's part of the speech model, of Cohere Transcribe, and
    /// of the cleanup model.
    nonisolated static let modelMegabytes = 830.0
    nonisolated static let judgeMegabytes = 36.0
    nonisolated static let cohereMegabytes = 2400.0
    nonisolated static let cleanupMegabytes = 580.0
    nonisolated static let smoothingMegabytes = 5200.0

    /// The words cover Parakeet's transcription, Apple's second opinion and Cohere's; the speakers run beside them.
    enum Step: CaseIterable { case words, speakers, cleanup, smooth }
    enum State { case todo, now, done, failed }

    var body: some View {
        let transcript = document.project.transcripts[interview.id]
        let duration = interview.queued?.duration ?? transcript?.duration ?? 0
        GeometryReader { proxy in
            // Scrolls in a window too short for it, which the page never makes taller.
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(interview.title)
                        .font(.title2.weight(.semibold))
                    // The recording's length at the end of the waveform below.
                    HStack(spacing: Space.m) {
                        Text(interview.queued?.name ?? transcript?.recording ?? "")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(Self.length(duration))
                            .monospacedDigit()
                            .fixedSize()
                    }
                    .foregroundStyle(.secondary)
                    .padding(.top, Space.xxs)
                    .padding(.bottom, Space.xxl)
                    if downloads {
                        downloadLine
                            .padding(.bottom, Space.m)
                    }
                    // Updated every second, so the time left counts down between reports.
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        VStack(alignment: .leading, spacing: 0) {
                            VStack(alignment: .leading, spacing: Space.s) {
                                RecordingProgress(
                                    levels: levels, duration: duration, read: read, inked: inked, spans: drawn?.spans ?? [])
                                status()
                            }
                            HStack(alignment: .top, spacing: Space.xxl) {
                                PageOutline(
                                    levels: levels, duration: duration, inked: inked, spans: drawn?.spans ?? [],
                                    marks: drawn?.marks)
                                VStack(alignment: .leading, spacing: Space.m) {
                                    ForEach(steps, id: \.self) { step in
                                        row(step)
                                    }
                                }
                                // The page gives way first in a narrow window.
                                .frame(maxWidth: 260, alignment: .leading)
                                .layoutPriority(1)
                            }
                            .padding(.top, Space.xxl)
                        }
                    }
                    actions
                        .padding(.top, Space.xxl)
                }
                .frame(maxWidth: 640, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                .padding(.horizontal, Space.page)
                // At a fixed height from the top, so steps and messages appearing below do not move the waveform. The height
                // is read in the same pass, so the first frame is in place. In a short window less, so the buttons stay in it.
                .padding(.top, max(Space.page, min(proxy.size.height * 0.22, proxy.size.height - contentHeight - Space.page)))
                .padding(.bottom, Space.page)
                .frame(maxWidth: .infinity, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .background(Color(nsColor: Palette.paper))
        .onChange(of: Set(Step.allCases.filter { state($0) == .done }), initial: true) { _, done in wereDone = done }
        .onChange(of: job?.stage, initial: true) { _, stage in
            guard let job else { return }
            settings = (job.cohere, job.cleanup, job.smooth)
            // A transcription that starts again draws its picture again, with the settings it runs with.
            if stage == .preparing, job.draft == nil {
                drawn = nil
                // A line the queued page kept stays, though another job has downloaded the models since.
                downloads = downloads || Self.missingModels(cohere: job.cohere, cleanup: job.cleanup)
            }
        }
        .onChange(of: job?.draft != nil, initial: true) { _, drafted in
            if drafted, let draft = job?.draft { draw(draft) }
        }
        .onChange(of: job?.download != nil) { _, downloading in
            if downloading { downloads = true }
        }
        .onChange(of: finished) { _, finished in
            // The transcript before its cleanup can come too late to be drawn when nothing follows it.
            if finished, drawn == nil, let transcript { draw(transcript) }
        }
        .task(id: interview.id) {
            settings = job.map { ($0.cohere, $0.cleanup, $0.smooth) }
            if let transcript, transcriber.finished.contains(interview.id) { draw(transcript) }
            // Once the page shows, so the line does not appear when the transcription starts.
            let (cohere, cleanup) = settings.map { ($0.cohere, $0.cleanup) } ?? (Transcriber.cohere, Transcriber.cleanup)
            downloads = interview.queued != nil && Self.missingModels(cohere: cohere, cleanup: cleanup)
        }
        // Again once the missing recording was found, not when the queue lets go of it.
        .task(id: interview.queued?.bookmark) {
            guard interview.queued != nil || levels == nil else { return }
            let loaded = await Self.levels(of: interview.queued?.bookmark ?? transcript?.recordingBookmark)
            // Another interview may have been chosen while it was read.
            guard !Task.isCancelled else { return }
            levels = loaded
        }
        .task(id: transcriber.finished.contains(interview.id)) {
            // A moment of "done", then the transcript.
            guard transcriber.finished.contains(interview.id) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            transcriber.dismissFinished(interview.id)
        }
    }

    private var job: Transcriber.Job? { transcriber.job(interview.id) }
    private var failure: Transcriber.Failure? { transcriber.failures[interview.id] }
    private var finished: Bool { transcriber.finished.contains(interview.id) }

    /// Whether a model a transcription with these settings needs is not on the Mac.
    static func missingModels(cohere: Bool, cleanup: Bool) -> Bool {
        !Pipeline.speechModelIsDownloaded || !Pipeline.speakerModelIsDownloaded || !Pipeline.judgeIsDownloaded
            || cohere && !Pipeline.cohereIsDownloaded || cleanup && !Pipeline.cleanupIsDownloaded
    }

    /// Keeps who speaks when and the words to check of a transcript, coloured as the project will colour it.
    private func draw(_ transcript: Transcript) {
        var transcript = transcript
        // The draft's clear dictionary matches are accepted when it is stored, so they are no words to check.
        transcript.acceptClearMatches()
        if transcript.speakerColors.isEmpty { transcript.speakerColors = Palette.colors(for: transcript.speakerCount) }
        drawn = (transcript.speakerSpans, transcript.review.filter(\.mark.needsCheck).map { ($0.time, $0.mark.kind) })
    }

    /// How much of the recording has been read: the first part of the speaker model's progress.
    private var read: Double {
        if finished { return 1 }
        return min(1, (job?.speakers ?? 0) / Pipeline.readShare)
    }

    /// How far the words are.
    private var inked: Double {
        if finished { return 1 }
        switch job?.stage {
        case .transcribing(let fraction): return fraction
        case .preparing, nil: return 0
        default: return 1
        }
    }

    /// The model downloading and how much of it is done, on a line kept in place for the whole transcription.
    private var downloadLine: some View {
        let download = job?.download
        let name = download?.name ?? " ", megabytes = download?.megabytes ?? 0
        let fraction = download?.fraction ?? 0
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.m) {
                Text(name)
                    .lineLimit(1)
                Spacer(minLength: 0)
                // In the unit of the whole, so the part never reads "Zero kB" or changes its unit.
                let style = ByteCountFormatStyle(style: .file, allowedUnits: megabytes < 1000 ? .mb : .gb, spellsOutZero: false)
                Text(String(localized: "\(Int64(megabytes * fraction * 1_000_000).formatted(style)) of \(Self.size(megabytes))"))
                    .fixedSize()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            Capsule()
                .fill(.quaternary)
                .overlay(alignment: .leading) {
                    GeometryReader { size in
                        Capsule().fill(.secondary).frame(width: size.size.width * fraction)
                    }
                }
                .frame(height: 3)
        }
        .opacity(download == nil ? 0 : 1)
        .accessibilityElement(children: .combine)
    }

    private var steps: [Step] {
        Step.allCases.filter { step in
            (step != .cleanup || (settings?.cleanup ?? Transcriber.cleanup))
                && (step != .smooth || (settings?.smooth ?? Transcriber.smooth))
        }
    }

    private func state(_ step: Step) -> State {
        if finished { return .done }
        if let failure {
            // The recording is looked for before any step starts; anything else stops the words.
            return failure != .unreadable && step == .words ? .failed : .todo
        }
        guard let stage = job?.stage, stage != .preparing else { return .todo }
        switch step {
        case .words: return stage.isWords ? .now : .done
        case .speakers:
            if stage.isWords { return .now }
            if case .findingSpeakers = stage { return .now }
            return .done
        case .cleanup:
            switch stage {
            case .cleaningUp: return .now
            case .downloadingSmoothing, .smoothing: return .done
            default: return .todo
            }
        case .smooth:
            switch stage {
            case .downloadingSmoothing, .smoothing: return .now
            default: return .todo
            }
        }
    }

    /// How far a running step has got, at the end of its row.
    private func fraction(_ step: Step) -> Double? {
        guard state(step) == .now, let job else { return nil }
        return step == .speakers ? job.speakers : job.fraction
    }

    /// Under the picture: why the transcription stopped, what runs with the time it has left at the line's end, or
    /// what it waits for. A blank line meanwhile, so the steps below stay where they are.
    private func status() -> some View {
        let (text, left) = statusText() ?? (" ", nil)
        return HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Text(text)
                // One line while it changes, so the steps below never move; a failure's message in full.
                .lineLimit(failure == nil ? 1 : nil)
            if let left {
                Spacer(minLength: 0)
                Text(left)
                    .fixedSize()
            }
        }
        .foregroundStyle(failure == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([text, left].compactMap { $0 }.filter { $0 != " " }.joined(separator: ", "))
    }

    /// The status line's text, and the time left that goes at its end.
    private func statusText() -> (String, String?)? {
        if let failure { return (message(failure), nil) }
        if finished { return (String(localized: "Done"), nil) }
        if let job { return caption(job) }
        if let running = transcriber.running.flatMap({ running in document.project.interviews.first { $0.id == running.id } }) {
            return (String(localized: "Waiting for “\(running.title)”"), nil)
        }
        return (String(localized: "Waiting"), nil)
    }

    /// The model a step loads before it can tell how far it is, or how long the step will take, in the same form for
    /// every step, such as "about 2 min left". The steps beside the picture name what runs, and the download line a
    /// download the step waits for.
    private func caption(_ job: Transcriber.Job) -> (String, String?) {
        if let download = job.download, download.blocks(job.stage) { return (" ", nil) }
        // The last percent includes putting the results together, which reports no progress.
        let left = (job.fraction ?? 0) >= 0.99 ? nil
            : job.secondsLeft.flatMap { $0 > 0 ? String(localized: "about \(Self.remaining($0)) left") : nil }
        switch job.stage {
        case .preparing: return (String(localized: "Loading models"), nil)
        case .checkingWords(nil): return (String(localized: "Loading the speech recognizer…"), nil)
        case .retranscribing(nil): return (String(localized: "Loading Cohere Transcribe…"), nil)
        case .findingSpeakers(nil): return (String(localized: "Loading the speaker model…"), nil)
        case .cleaningUp(nil): return (String(localized: "Loading the cleanup model…"), nil)
        case .smoothing(nil): return (String(localized: "Loading the smoothing model…"), nil)
        case .transcribing, .checkingWords, .retranscribing, .findingSpeakers, .cleaningUp, .smoothing: return (" ", left)
        case .downloadingSmoothing(let fraction):
            return (String(localized: "\(Self.percent(fraction)) of \(Self.size(Self.smoothingMegabytes))"), left)
        }
    }

    @ViewBuilder
    private func row(_ step: Step) -> some View {
        let state = state(step)
        // The cleanup is for German, and needs its model; so does the smoothing.
        let transcript = document.project.transcripts[interview.id]
        let skipped = state == .done
            && (step == .cleanup && (transcript.map { $0.cleanup == nil } ?? (job?.cleanedUp == false))
                || step == .smooth && transcript.map { $0.smoothing == nil } == true)
        HStack(alignment: .firstTextBaseline, spacing: Space.row) {
            Group {
                switch state {
                case _ where skipped: Color.clear
                case .done: DrawnSymbol(name: "checkmark", draws: wereDone.map { !$0.contains(step) } ?? false)
                    .foregroundStyle(.secondary)
                case .now: ProgressView().controlSize(.small)
                case .failed: Image(systemName: "xmark").foregroundStyle(.red)
                case .todo: Color.clear
                }
            }
            .frame(width: 16, height: 16)
            .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
            // One line per step, the reason for a skipped one beside it, so no step moves when another finishes.
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(title(step))
                    .strikethrough(skipped)
                    .foregroundStyle(state == .todo || skipped ? .tertiary : .primary)
                    .layoutPriority(1)
                if skipped {
                    let reason: LocalizedStringKey = (transcript ?? job?.draft)?.language == .german
                        ? "Model couldn’t be downloaded or loaded" : "Not available for this language yet"
                    // Cut in a narrow window rather than wrapped, so the steps below stay where they are.
                    Text(reason)
                        .font(.caption).foregroundStyle(.secondary)
                        .help(Text(reason))
                }
                Spacer(minLength: 0)
                if let fraction = fraction(step) {
                    Text(Self.percent(fraction))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
            .lineLimit(1)
        }
        .font(.title3)
        .accessibilityElement(children: .combine)
    }

    private func title(_ step: Step) -> String {
        switch step {
        case .words: String(localized: "Recognizing words")
        case .speakers: String(localized: "Finding speakers")
        case .cleanup: String(localized: "Removing fillers")
        case .smooth: String(localized: "Smoothing")
        }
    }

    private func message(_ failure: Transcriber.Failure) -> String {
        switch failure {
        case .noSpeech: String(localized: "No speech found in “\(interview.title)”. The recording may be silent or mostly noise.")
        case .download: String(localized: "Couldn’t download the speech models. Check your internet connection and try again.")
        case .unreadable: String(localized: "The recording isn’t where it was.")
        case .failed(let reason): String(localized: "Transcription failed: \(reason)")
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: Space.s) {
            if transcriber.finished.contains(interview.id) {
                Button("Open Transcript") { transcriber.dismissFinished(interview.id) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else if let failure {
                if failure == .unreadable {
                    Button("Locate…", action: locate)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Try Again") { transcriber.retry(interview.id) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                Button("Remove", action: remove)
            } else if job != nil {
                Button("Remove", action: remove)
            }
        }
        .frame(minHeight: 28)
    }

    /// The recording's loudness, read through its bookmark.
    static func levels(of bookmark: Data?) async -> [Float]? {
        var stale = false
        guard let bookmark,
            let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        else { return nil }
        return try? await Task.detached(priority: .utility) { try Levels.load(url) }.value
    }

    /// A recording's length on the clock, such as "2:37" or "1:01:12".
    nonisolated static func length(_ seconds: TimeInterval) -> String {
        Style.clock(seconds, duration: seconds)
    }

    /// A total length over interviews, cut off: hours and minutes from 10 minutes on, minutes and seconds below.
    static func total(_ seconds: TimeInterval) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 600 ? [.hours, .minutes] : [.minutes, .seconds]
        return Duration.seconds(Int(seconds)).formatted(
            .units(allowed: units, width: .condensedAbbreviated, maximumUnitCount: 2, fractionalPart: .hide(rounded: .down)))
    }

    static func progress(_ done: TimeInterval, of total: TimeInterval) -> String {
        String(localized: "\(Style.clock(done, duration: total)) of \(length(total))")
    }

    /// "37 %", as the language writes it, of work still running: rounded down and at most 99 %, so it never says 100 %
    /// before the work is done.
    nonisolated static func percent(_ fraction: Double) -> String {
        min(fraction, 0.99).formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
    }

    /// A download's size, such as "830 MB" or "2.4 GB".
    static func size(_ megabytes: Double) -> String {
        Int64(megabytes * 1_000_000).formatted(.byteCount(style: .file))
    }

    /// An estimate of the time left: seconds below a minute, then minutes, and hours from an hour on.
    static func remaining(_ seconds: Double) -> String {
        let rounded = seconds < 59.5 ? max(1, seconds.rounded()) : (seconds / 60).rounded() * 60
        let units: Set<Duration.UnitsFormatStyle.Unit> = rounded < 60 ? [.seconds] : [.hours, .minutes]
        return Duration.seconds(rounded).formatted(.units(allowed: units, width: .condensedAbbreviated, maximumUnitCount: 2))
    }
}

extension Pipeline.Download {
    /// Whether the work waits for it: the speech models; the judge, which Cohere's download and what follows the
    /// speakers wait for; or the model of a step that waits to start.
    func blocks(_ stage: Pipeline.Stage) -> Bool {
        switch (model, stage) {
        case (.speech, _), (.judge, .retranscribing(nil)), (.judge, .findingSpeakers), (.cohere, .retranscribing(nil)),
            (.cleanup, .cleaningUp(nil)):
            true
        default: false
        }
    }

    /// What downloads, as the sidebar and the download line say it. The judge is a part of the speech model.
    var name: String {
        switch model {
        case .speech, .judge: String(localized: "Downloading speech models")
        case .cohere: String(localized: "Downloading Cohere Transcribe")
        case .cleanup: String(localized: "Downloading the cleanup model")
        }
    }

    var megabytes: Double {
        switch model {
        case .speech: ProgressDetail.modelMegabytes
        case .judge: ProgressDetail.judgeMegabytes
        case .cohere: ProgressDetail.cohereMegabytes
        case .cleanup: ProgressDetail.cleanupMegabytes
        }
    }
}
