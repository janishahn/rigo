import AVFoundation
import SwiftUI
import TranscribeKit

/// What the sidebar selects: the project itself, or one interview.
enum SidebarItem: Hashable {
    case project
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
    @State private var selection: SidebarItem? = .project
    @State private var transcriber = Transcriber()
    @State private var editor = EditorModel()
    @State private var showsInspector = false
    @State private var inspectorTab = InspectorTab.review
    @State private var showsOriginal = false
    @State private var choosing = false
    @State private var exporting = false
    @State private var problem: Problem?
    /// The window's entry in `OpenProjects`, for the command line.
    @State private var registration = UUID()
    @State private var hider = WindowHider()
    @State private var columns = NavigationSplitViewVisibility.automatic
    @State private var query = ""
    @FocusState private var searching: Bool

    var projectName: String {
        fileURL.map { $0.deletingPathExtension().lastPathComponent } ?? String(localized: "Untitled")
    }

    var selectedID: UUID? {
        if case .interview(let id) = selection { id } else { nil }
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar(
                document: document, transcriber: transcriber, name: projectName, selection: $selection, query: query,
                reveal: revealer(focuses: false), add: { choosing = true })
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            // On the detail column: on the whole split view, the inspector sends the window into an endless layout
            // loop when it opens in a narrow window.
            detail
                .frame(minWidth: 460)
                .inspector(isPresented: $showsInspector) {
                    Inspector(
                        document: document, id: selectedID, editor: editor, transcriber: transcriber, tab: $inspectorTab,
                        showsOriginal: $showsOriginal)
                        .inspectorColumnWidth(min: 260, ideal: 290, max: 380)
                }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Find in Project")
        .searchFocused($searching)
        // The search reads what the view shows.
        .onChange(of: query) { editor.transcriptView?.storeEdits() }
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
                .badge(reviewCount)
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
        .focusedSceneValue(\.review, ReviewActions(showInspector: { tab in
            inspectorTab = tab
            showsInspector = true
        }))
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
            // The interview shown last, where the user left off.
            let shown = document.project.interviews.compactMap { interview in Place[interview.id].shown.map { (interview.id, $0) } }
            if let last = shown.max(by: { $0.1 < $1.1 }) { selection = .interview(last.0) }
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
        .onChange(of: selection) { _, new in
            // Where the user left off, unless the command line asked for a place.
            if case .interview(let id) = new, editor.reveal?.id != id, let word = Place[id].word {
                editor.reveal = (id, word..<word + 1, nil, false, true)
                if editor.transcriptView?.id == id { editor.transcriptView?.revealPending() }
            }
            showsOriginal = false
            // Terms belong to their interview, so another one starts with every mark shown.
            editor.reviewFilter = .everything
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
                    ProgressDetail(document: document, interview: interview, transcriber: transcriber)
                } else {
                    EditorView(document: document, id: id, editor: editor, showsOriginal: showsOriginal)
                        .id(id)
                }
            } else {
                overview
            }
        default:
            overview
        }
    }

    private var overview: some View {
        Overview(document: document, name: projectName, add: { choosing = true }, drop: add)
    }

    private var reviewCount: Int {
        guard let id = selectedID, let transcript = document.project.transcripts[id] else { return 0 }
        return transcript.review.filter(\.mark.needsCheck).count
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
                (selection.wrappedValue, showsInspector.wrappedValue ? tab.wrappedValue : nil, exporting.wrappedValue)
            },
            storeEdits: { editor.transcriptView?.storeEdits() },
            show: { [hider] in hider.show() },
            close: { [hider] in hider.close() },
            reveal: revealer(focuses: true),
            remove: { [selection = $selection, transcriber] id in
                if selection.wrappedValue == .interview(id) { selection.wrappedValue = .project }
                transcriber.remove(id)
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
                    ? String(localized: "Can’t read “\(unreadable[0])”") : String(localized: "Can’t read \(unreadable.count) files"),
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
    @State private var removing: Interview?

    var body: some View {
        if query.count >= Transcript.shortestSearch {
            SearchResults(document: document, query: query, reveal: reveal)
        } else {
            interviews
        }
    }

    private var interviews: some View {
        List(selection: $selection) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.headline)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .tag(SidebarItem.project)
            if !document.project.interviews.isEmpty {
                Section("Interviews") {
                    ForEach(document.project.interviews) { interview in
                        InterviewRow(document: document, interview: interview, transcriber: transcriber)
                            .tag(SidebarItem.interview(interview.id))
                            .contextMenu {
                                Button("Remove…", role: .destructive) { remove(interview) }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .onDeleteCommand {
            if case .interview(let id) = selection, let interview = document.project.interviews.first(where: { $0.id == id }) {
                remove(interview)
            }
        }
        .confirmationDialog(
            "Remove “\(removing?.title ?? "")”?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { interview in
            Button("Remove", role: .destructive) {
                if selection == .interview(interview.id) { selection = .project }
                transcriber.remove(interview.id)
            }
        } message: { _ in
            Text("Its transcript and corrections are deleted from the project. The recording stays where it is.")
        }
        .safeAreaInset(edge: .bottom) {
            Button(action: add) {
                HStack {
                    Label("Add Recording…", systemImage: "plus")
                    Spacer()
                    Text("⇧⌘I").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Add Recording…")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    /// Removes an interview; one with a transcript only after asking.
    private func remove(_ interview: Interview) {
        if interview.queued == nil {
            removing = interview
        } else {
            if selection == .interview(interview.id) { selection = .project }
            transcriber.remove(interview.id)
        }
    }

    private var summary: String {
        let interviews = document.project.interviews
        guard !interviews.isEmpty else { return String(localized: "No interviews yet") }
        let seconds = interviews.reduce(0) { total, interview in
            total + (interview.queued?.duration ?? document.project.transcripts[interview.id]?.duration ?? 0)
        }
        return String(localized: "\(interviews.count) interviews · \(ProgressDetail.total(seconds))")
    }
}

/// An interview in the sidebar: its name, and a line that says where it is.
struct InterviewRow: View {
    @ObservedObject var document: ProjectDocument
    let interview: Interview
    let transcriber: Transcriber

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(interview.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(state.text)
                .font(.caption)
                .foregroundStyle(state.isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .monospacedDigit()
                .lineLimit(1)
            if let fraction = state.fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .controlSize(.mini)
            }
        }
        .padding(.vertical, 3)
    }

    /// Also what `transcribe status` reports for the interview.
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
            let duration = interview.queued?.duration ?? document.project.transcripts[interview.id]?.duration ?? 0
            switch job.stage {
            case .downloading(let fraction): return (String(localized: "Downloading models · \(Int(fraction * 100)) %"), false, fraction)
            case .downloadingJudge(let fraction):
                return (String(localized: "Downloading the word-checking model · \(Int(fraction * 100)) %"), false, fraction)
            case .downloadingCohere(let fraction):
                return (String(localized: "Downloading Cohere Transcribe · \(Int(fraction * 100)) %"), false, fraction)
            case .downloadingCleanup(let fraction):
                return (String(localized: "Downloading the cleanup model · \(Int(fraction * 100)) %"), false, fraction)
            case _ where job.kind == .dictionaryCheck:
                if case .transcribing(let fraction) = job.stage { return (String(localized: "Checking the dictionary"), false, fraction) }
                return (String(localized: "Checking the dictionary"), false, nil)
            case _ where job.kind == .laughter:
                return (String(localized: "Listening for laughter"), false, nil)
            case .preparing: return (String(localized: "Loading models"), false, nil)
            case .transcribing(let fraction):
                return (String(localized: "Transcribing · \(ProgressDetail.progress(fraction * duration, of: duration))"), false, fraction)
            case .retranscribing(let fraction):
                return (
                    fraction.map { String(localized: "Transcribing unclear passages again · \(Int($0 * 100)) %") }
                        ?? String(localized: "Loading Cohere Transcribe"), false, fraction)
            case .findingSpeakers(let fraction):
                return (
                    fraction.map { String(localized: "Telling speakers apart · \(Int($0 * 100)) %") }
                        ?? String(localized: "Telling speakers apart"), false, fraction)
            case .checkingWords(let fraction):
                return (
                    fraction.map { String(localized: "Checking words · \(Int($0 * 100)) %") } ?? String(localized: "Checking words"),
                    false, fraction)
            case .cleaningUp(let fraction):
                return (
                    fraction.map { String(localized: "Cleaning up · \(Int($0 * 100)) %") } ?? String(localized: "Cleaning up"),
                    false, fraction)
            }
        }
        if interview.queued != nil { return (String(localized: "Waiting"), false, nil) }
        guard let transcript = document.project.transcripts[interview.id] else { return ("", false, nil) }
        return (Self.summary(of: interview, transcript), false, nil)
    }

    /// The line under a transcribed interview's name: its length, speakers, and how much has played.
    nonisolated static func summary(of interview: Interview, _ transcript: Transcript) -> String {
        String(localized: "\(ProgressDetail.length(transcript.duration)) · \(transcript.speakerCount) speakers")
            + (ProgressDetail.listening(interview, transcript).map { " · " + $0 } ?? "")
    }
}

// MARK: - Overview

/// The project with nothing selected: where recordings come in. Empty, it explains itself once.
struct Overview: View {
    @ObservedObject var document: ProjectDocument
    let name: String
    let add: () -> Void
    let drop: ([URL]) -> Void

    var body: some View {
        let empty = document.project.interviews.isEmpty
        VStack(spacing: 16) {
            if !empty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.largeTitle.weight(.semibold))
                    Text(summary).font(.title3).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 12)
            }
            dropZone(empty: empty)
            if empty {
                Text("Transcription runs on this Mac. Recordings and transcripts stay in your folders.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 8)
            }
        }
        .frame(maxWidth: empty ? 520 : 680)
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: empty ? .center : .top)
        .background(Color(nsColor: Palette.paper))
    }

    private func dropZone(empty: Bool) -> some View {
        DropZone(
            title: "Drop a recording here",
            detail: "M4A, MP3, WAV, MP4, MOV and most others. Or [choose a file…](transcribe:choose)",
            doodle: empty, choose: add, drop: drop)
            .frame(height: empty ? 260 : 160)
    }

    /// A made-up conversation for the empty project's illustration.
    static let doodle: [SpeakerSpan] = [(0, 24, 0), (24, 90, 1), (90, 106, 0), (106, 172, 1), (172, 188, 0), (188, 200, 1)]
        .map { SpeakerSpan(start: $0.0, end: $0.1, color: Color(nsColor: Palette.speakers[$0.2])) }
    static let doodleLevels: [Float] = (0..<46).map { Float(0.35 + 0.35 * abs(Sketch.wobble($0 * 7))) }

    private var summary: String {
        let project = document.project
        let seconds = project.interviews.reduce(0) { total, interview in
            total + (interview.queued?.duration ?? project.transcripts[interview.id]?.duration ?? 0)
        }
        let played = project.interviews.reduce(0) { $0 + $1.played.total }
        return String(localized: "\(project.interviews.count) interviews · \(ProgressDetail.total(seconds))")
            + (played >= 1 ? " · " + String(localized: "\(ProgressDetail.total(played)) played") : "")
    }
}

/// Where recordings are dropped, in a hand-drawn outline, with a link that chooses them instead.
struct DropZone: View {
    let title: LocalizedStringKey
    /// Markdown whose `transcribe:choose` link calls `choose`.
    let detail: LocalizedStringKey
    /// Whether it shows the made-up conversation above the title, where there is room for it.
    let doodle: Bool
    let choose: () -> Void
    let drop: ([URL]) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 8) {
            if doodle {
                PencilWaveform(levels: Overview.doodleLevels, spans: Overview.doodle, duration: 200, progress: 1, height: 28)
                    .frame(width: 160)
            }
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
        .padding(24)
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

/// An interview on its way to a transcript: its waveform inked as it is transcribed, a line that says how far it is
/// and how long it will take, and the steps, ticked off as they finish.
struct ProgressDetail: View {
    @ObservedObject var document: ProjectDocument
    let interview: Interview
    let transcriber: Transcriber
    @State private var sawDownload = false
    /// The settings of the transcription under way or just finished, as the settings may change meanwhile.
    @State private var settings: (cohere: Bool, cleanup: Bool)?
    @State private var levels: [Float]?
    @State private var height: CGFloat = 0

    /// The download size of both speech models, of the dictionary's part of the speech model, and of Cohere Transcribe.
    static let modelMegabytes = 1030.0
    static let judgeMegabytes = 72.0
    static let cohereMegabytes = 2421.0
    static let cleanupMegabytes = 581.0

    enum Step: CaseIterable { case download, load, transcribe, retranscribe, speakers, words, cleanup, done }
    enum State { case todo, now, done, failed }

    var body: some View {
        let transcript = document.project.transcripts[interview.id]
        let duration = interview.queued?.duration ?? transcript?.duration ?? 0
        VStack(alignment: .leading, spacing: 0) {
            Text(interview.title)
                .font(.title2.weight(.semibold))
            Text("\(Self.length(duration)) · \(interview.queued?.name ?? transcript?.recording ?? "")")
                .foregroundStyle(.secondary)
                .padding(.top, 2)
                .padding(.bottom, 24)
            // Updated every second, so the time left counts down between reports.
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                VStack(alignment: .leading, spacing: 8) {
                    RecordingProgress(levels: levels, duration: duration, phase: phase(transcript))
                    status(transcript, duration: duration)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(steps, id: \.self) { step in
                    row(step)
                }
            }
            .padding(.top, 24)
            actions
                .padding(.top, 28)
        }
        .frame(maxWidth: 640, alignment: .leading)
        .padding(.horizontal, 40)
        // At a fixed height from the top, as in the design reference, so steps and messages appearing below do not
        // move the waveform.
        .padding(.top, max(48, height * 0.22))
        .padding(.bottom, 48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .background(Color(nsColor: Palette.paper))
        .onChange(of: job?.stage, initial: true) { _, stage in
            if let job { settings = (job.cohere, job.cleanup) }
            switch stage {
            case .downloading, .downloadingJudge, .downloadingCohere: sawDownload = true
            default: break
            }
        }
        .task(id: interview.id) {
            settings = job.map { ($0.cohere, $0.cleanup) }
            levels = await Self.levels(of: interview.queued?.bookmark ?? transcript?.recordingBookmark)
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

    private var steps: [Step] {
        let download = sawDownload || failure.map { if case .download = $0 { true } else { false } } == true
        return Step.allCases.filter { step in
            (step != .download || download) && (step != .retranscribe || (settings?.cohere ?? Transcriber.cohere))
                && (step != .cleanup || (settings?.cleanup ?? Transcriber.cleanup))
        }
    }

    /// Which step is under way, or failed.
    private var current: Step? {
        if transcriber.finished.contains(interview.id) { return nil }
        if let failure {
            switch failure {
            case .download: return .download
            case .noSpeech, .failed, .unreadable: return .transcribe
            }
        }
        switch job?.stage {
        case .downloading, .downloadingJudge, .downloadingCohere: return .download
        case .preparing: return .load
        case .transcribing: return .transcribe
        case .retranscribing: return .retranscribe
        case .findingSpeakers: return .speakers
        case .checkingWords: return .words
        case .downloadingCleanup, .cleaningUp: return .cleanup
        case nil: return nil
        }
    }

    private func state(_ step: Step) -> State {
        if transcriber.finished.contains(interview.id) { return .done }
        guard let current else { return .todo }
        let order = Step.allCases
        if step == current { return failure == nil ? .now : .failed }
        return order.firstIndex(of: step)! < order.firstIndex(of: current)! ? .done : .todo
    }

    private func phase(_ transcript: Transcript?) -> RecordingProgress.Phase {
        if let transcript, transcriber.finished.contains(interview.id) {
            return .done(transcript.speakerSpans)
        }
        switch job?.stage {
        case .transcribing(let fraction): return .transcribing(fraction)
        case .retranscribing: return .transcribing(1)
        case .findingSpeakers(let fraction): return .speakers(fraction ?? 0)
        case .checkingWords(let fraction): return .checking(fraction ?? 0)
        case .downloadingCleanup, .cleaningUp: return .checking(1)
        default: return .waiting
        }
    }

    /// Where the step under way is, and how long it will take: always there, under the waveform.
    @ViewBuilder
    private func status(_ transcript: Transcript?, duration: TimeInterval) -> some View {
        let (what, left) = statusTexts(transcript, duration: duration)
        HStack(alignment: .firstTextBaseline) {
            Text(what)
                .foregroundStyle(failure == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.red))
            Spacer()
            Text(left).foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    private func statusTexts(_ transcript: Transcript?, duration: TimeInterval) -> (String, String) {
        if transcriber.finished.contains(interview.id), let transcript {
            let checks = transcript.review.filter(\.mark.needsCheck).count
            let speakers = transcript.speakerCount
            return (String(localized: "Done · \(speakers) speakers") + " · "
                + (checks == 0 ? String(localized: "no marks") : String(localized: "\(checks) words to check")), "")
        }
        if let failure { return (message(failure), "") }
        // The last percent includes putting the results together, which reports no progress.
        let left = (job?.stage.fraction ?? 0) >= 0.99 || job?.secondsLeft == 0 ? String(localized: "finishing…")
            : job?.secondsLeft.map { String(localized: "about \(Self.remaining($0)) left") }
                ?? String(localized: "estimating the time left…")
        switch job?.stage {
        case .downloading(let fraction)?:
            let gigabytes = (Self.modelMegabytes / 1000).formatted(.number.precision(.fractionLength(1)))
            return (String(localized: "\(Int(fraction * Self.modelMegabytes)) MB of \(gigabytes) GB downloaded"), left)
        case .downloadingJudge(let fraction)?:
            return (
                String(localized: "\(Int(fraction * Self.judgeMegabytes)) of \(Int(Self.judgeMegabytes)) MB of the word-checking model downloaded"),
                left)
        case .downloadingCohere(let fraction)?:
            return (
                String(localized: "\(Int(fraction * Self.cohereMegabytes)) of \(Int(Self.cohereMegabytes)) MB of Cohere Transcribe downloaded"),
                left)
        case .downloadingCleanup(let fraction)?:
            return (
                String(localized: "\(Int(fraction * Self.cleanupMegabytes)) of \(Int(Self.cleanupMegabytes)) MB of the cleanup model downloaded"),
                left)
        case .preparing?:
            return (String(localized: "Loading the models…"), "")
        case .transcribing(let fraction)?:
            return (String(localized: "\(Self.progress(fraction * duration, of: duration)) of the recording transcribed"), left)
        case .retranscribing(nil)?:
            return (String(localized: "Loading Cohere Transcribe…"), "")
        case .retranscribing(let fraction?)?:
            return (
                fraction >= 1
                    ? String(localized: "Unclear passages transcribed again; finishing…")
                    : String(localized: "Transcribing unclear passages again · \(Int(fraction * 100)) %"),
                fraction >= 1 ? "" : left)
        case .findingSpeakers(nil)?:
            return (String(localized: "Loading the speaker model…"), left)
        case .findingSpeakers(let fraction?)?:
            return (
                fraction >= 1
                    ? String(localized: "Speakers told apart; finishing…")
                    : String(localized: "Telling speakers apart · \(Int(fraction * 100)) %"),
                fraction >= 1 ? "" : left)
        case .checkingWords(nil)?:
            return (String(localized: "Loading the speech recognizer…"), left)
        case .checkingWords(let fraction?)?:
            return (
                fraction >= 1 ? String(localized: "Words checked; finishing…") : String(localized: "Checking words · \(Int(fraction * 100)) %"),
                fraction >= 1 ? "" : left)
        case .cleaningUp(nil)?:
            return (String(localized: "Loading the cleanup model…"), "")
        case .cleaningUp(let fraction?)?:
            return (
                fraction >= 1 ? String(localized: "Cleaned up; finishing…") : String(localized: "Cleaning up · \(Int(fraction * 100)) %"),
                fraction >= 1 ? "" : left)
        case nil:
            if let running = transcriber.running.flatMap({ running in document.project.interviews.first { $0.id == running.id } }) {
                return (String(localized: "Waiting · starts after \(running.title)"), "")
            }
            return (String(localized: "Waiting"), "")
        }
    }

    @ViewBuilder
    private func row(_ step: Step) -> some View {
        let state = state(step)
        // Without Apple's recognizer for the language, or its model and a connection, the words are not checked; the
        // cleanup is for German, and needs its model.
        let transcript = document.project.transcripts[interview.id]
        let skipped = state == .done
            && (step == .words && transcript.map { $0.alternatives == nil } == true
                || step == .cleanup && transcript.map { $0.cleanup == nil } == true)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch state {
                case _ where skipped: Color.clear
                case .done: SketchedCheck()
                case .now: SketchedCircle()
                case .failed: SketchedCross()
                case .todo: Color.clear
                }
            }
            .frame(width: 16, height: 16)
            .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
            VStack(alignment: .leading, spacing: 2) {
                Text(title(step))
                    .strikethrough(skipped)
                    .foregroundStyle(state == .todo || skipped ? .tertiary : .primary)
                if skipped {
                    Group {
                        if step == .cleanup && transcript?.language == .german {
                            Text("Its model couldn’t be downloaded or loaded")
                        } else {
                            Text("Not available for this language yet")
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                if step == .download, state == .now {
                    Text("Only this once. Afterwards nothing needs the network.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .font(.title3)
        .accessibilityElement(children: .combine)
    }

    private func title(_ step: Step) -> String {
        switch step {
        case .download: String(localized: "Downloading speech models")
        case .load: String(localized: "Loading models")
        case .transcribe: String(localized: "Transcribing")
        case .retranscribe: String(localized: "Transcribing unclear passages again")
        case .speakers: String(localized: "Telling speakers apart")
        case .words: String(localized: "Checking words")
        case .cleanup: String(localized: "Cleaning up")
        case .done: String(localized: "Done")
        }
    }

    private func message(_ failure: Transcriber.Failure) -> String {
        switch failure {
        case .noSpeech: String(localized: "No speech found in “\(interview.title)”. The recording may be silent or mostly noise.")
        case .download: String(localized: "Couldn’t download the speech models. Check the connection, then try again.")
        case .unreadable: String(localized: "The recording isn’t where it was. Remove the interview and add the recording again.")
        case .failed(let reason): String(localized: "It couldn’t be transcribed: \(reason)")
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: 8) {
            if transcriber.finished.contains(interview.id) {
                Button { transcriber.dismissFinished(interview.id) } label: { KeyLabel("Open Transcript", key: "↩") }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            } else if failure != nil {
                Button("Try Again") { transcriber.retry(interview.id) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                Button("Remove") { transcriber.remove(interview.id) }
            } else if job != nil {
                Button { transcriber.remove(interview.id) } label: { KeyLabel("Cancel", key: "Esc") }
                    .keyboardShortcut(.cancelAction)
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

    /// "2:37" for short recordings, "61 min" for long ones.
    nonisolated static func length(_ seconds: TimeInterval) -> String {
        seconds < 600
            ? Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
            : String(localized: "\(Int((seconds / 60).rounded())) min")
    }

    /// A total length: hours and minutes from 10 minutes on, minutes and seconds below.
    static func total(_ seconds: TimeInterval) -> String {
        let units: Set<Duration.UnitsFormatStyle.Unit> = seconds >= 600 ? [.hours, .minutes] : [.minutes, .seconds]
        return Duration.seconds(seconds.rounded()).formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 2))
    }

    static func progress(_ done: TimeInterval, of total: TimeInterval) -> String {
        total < 600
            ? String(localized: "\(length(done)) of \(length(total))")
            : String(localized: "\(Int(done / 60)) of \(Int((total / 60).rounded())) min")
    }

    /// How much of an interview's recording has played, such as "1:30 played", or "all played" once all its speech
    /// has; nil before any has.
    nonisolated static func listening(_ interview: Interview, _ transcript: Transcript) -> String? {
        let (played, toEnd) = interview.listening(to: transcript)
        if toEnd { return String(localized: "all played") }
        guard played >= 1 else { return nil }
        // Whole minutes down, so it does not read as the whole length before it is.
        return played < 600
            ? String(localized: "\(length(played.rounded(.down))) played") : String(localized: "\(Int(played / 60)) min played")
    }

    static func remaining(_ seconds: Double) -> String {
        seconds < 60 ? String(localized: "\(max(1, Int(seconds.rounded()))) s") : String(localized: "\(Int((seconds / 60).rounded())) min")
    }
}
