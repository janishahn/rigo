import AppKit
import TranscribeKit

extension URL {
    /// The one form of a file's path that the app and the command line compare: absolute, links resolved, and
    /// `/tmp` as `/private/tmp`.
    var canonicalPath: String {
        let resolved = standardizedFileURL.resolvingSymlinksInPath()
        return (try? resolved.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath) ?? resolved.path
    }
}

/// The project windows that are open, for the command line and the start window. Each window registers itself.
@MainActor @Observable
final class OpenProjects {
    static let shared = OpenProjects()

    struct Window {
        let url: URL?
        let document: ProjectDocument
        let transcriber: Transcriber
        /// What the window shows: the sidebar's selection, the panel on the right if it is open, and whether the
        /// export sheet is.
        let view: @MainActor () -> (selection: SidebarItem?, panel: InspectorTab?, exporting: Bool)
        /// Stores what was typed last into the document, as before saving.
        let storeEdits: @MainActor () -> Void
        /// Shows the window, also one the user closed while it transcribes.
        let show: @MainActor () -> Void
        /// Closes the window, also while it transcribes.
        let close: @MainActor () -> Void
        /// Shows an interview, at recognized words or a mark if given (`EditorModel.reveal`).
        let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void
        /// Removes an interview as the sidebar's Remove does, without asking.
        let remove: @MainActor (UUID) -> Void

        var name: String { url?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled") }
    }

    var windows: [UUID: Window] = [:]
    /// Projects AppKit was asked to open, until their window is there, and why those that could not be opened failed.
    @ObservationIgnored private var opening: Set<String> = []
    @ObservationIgnored private var failures: [String: String] = [:]
    @ObservationIgnored private var waiters: [String: [DispatchSemaphore]] = [:]

    func register(_ window: Window, for id: UUID) {
        windows[id] = window
        if let path = window.url?.canonicalPath {
            wakeWaiters(for: path)
        }
    }

    func unregister(_ id: UUID) {
        windows[id] = nil
    }

    private func wakeWaiters(for path: String) {
        for waiter in waiters.removeValue(forKey: path) ?? [] {
            waiter.signal()
        }
    }

    func window(of path: String) -> Window? {
        windows.values.first { $0.url?.canonicalPath == path }
    }

    func status() -> Agent.AppStatus {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
        let start = NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix(StartView.id) == true && $0.isVisible }
        return Agent.AppStatus(
            version: version, app: Bundle.main.bundlePath, pid: getpid(), active: NSApp.isActive, startWindow: start,
            dialog: NSApp.modalWindow.map(texts),
            projects: windows.values.map(status).sorted { ($0.path ?? "") < ($1.path ?? "") })
    }

    private func status(of window: Window) -> Agent.ProjectStatus {
        let shown = window.view()
        let nsWindow = document(of: window)?.windowControllers.first?.window
        let rows = window.document.project.interviews.map { interview in
            let row = InterviewRow(document: window.document, interview: interview, transcriber: window.transcriber)
            let state =
                window.transcriber.failures[interview.id] != nil ? "failed"
                : window.transcriber.job(interview.id) != nil || window.transcriber.toSmooth.contains(interview.id) ? "working"
                : interview.queued != nil ? "waiting" : "transcribed"
            return Agent.InterviewStatus(
                id: interview.id.uuidString, title: interview.title, state: state, sidebar: row.line, percent: row.percent,
                toCheck: row.toCheck,
                smoothingFailed: window.transcriber.smoothingFailures[interview.id])
        }
        var shows = "overview"
        var selected: Agent.InterviewStatus?
        if case .interview(let id) = shown.selection, let row = rows.first(where: { $0.id == id.uuidString }) {
            selected = row
            let interview = window.document.project.interviews.first { $0.id == id }
            shows = interview?.queued != nil || window.transcriber.finished.contains(id) ? "progress" : "transcript"
        }
        var sheet = nsWindow?.attachedSheet.map(texts)
        if shown.exporting, sheet?.isEmpty ?? true { sheet = ["Export"] }
        return Agent.ProjectStatus(
            path: window.url?.canonicalPath,
            name: window.name,
            edited: document(of: window)?.isDocumentEdited, front: nsWindow?.isKeyWindow,
            minimized: nsWindow?.isMiniaturized, closed: window.transcriber.windowClosed ? true : nil,
            shows: shows, interview: selected,
            panel: shown.panel.map { $0 == .review ? "review" : "dictionary" }, sheet: sheet, interviews: rows)
    }

    func snapshot(of path: String) -> Agent.Reply {
        guard let window = window(of: path) else { return Agent.Reply() }
        window.storeEdits()
        let project = window.document.project
        return Agent.Reply(snapshot: Agent.Snapshot(
            interviews: project.interviews,
            transcripts: Dictionary(uniqueKeysWithValues: project.transcripts.map { ($0.uuidString, $1) }),
            edited: document(of: window)?.isDocumentEdited))
    }

    enum OpenState {
        case open(Agent.ProjectStatus)
        case failed(Agent.Failure)
        case waiting(DispatchSemaphore)
    }

    /// The status of a project's window once it is open; until then a semaphore signaled when the window registers
    /// or fails to open, after asking AppKit to open it behind the app the user works in. `shows` shows the window
    /// again if the user closed it while it transcribes.
    func openOrWait(_ path: String, shows: Bool) -> OpenState {
        if let window = window(of: path) {
            opening.remove(path)
            if shows, window.transcriber.windowClosed { window.show() }
            return .open(status(of: window))
        }
        if let failure = failures.removeValue(forKey: path) {
            opening.remove(path)
            return .failed(Agent.Failure(message: failure))
        }
        let semaphore = DispatchSemaphore(value: 0)
        waiters[path, default: []].append(semaphore)
        if opening.insert(path).inserted {
            NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { _, _, error in
                guard let error else { return }
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // Not for a command that gave up already: the next would read it as its own.
                        if OpenProjects.shared.opening.contains(path) {
                            OpenProjects.shared.failures[path] = message
                            OpenProjects.shared.wakeWaiters(for: path)
                        }
                    }
                }
            }
        }
        if let window = window(of: path) {
            opening.remove(path)
            wakeWaiters(for: path)
            if shows, window.transcriber.windowClosed { window.show() }
            return .open(status(of: window))
        }
        return .waiting(semaphore)
    }

    /// Gives up on a project whose window did not open.
    func stopOpening(_ path: String) {
        opening.remove(path)
        wakeWaiters(for: path)
    }

    /// Adds recordings as the window does, without changing what it shows; its transcriber picks them up.
    func add(_ recordings: [Recording], to path: String) -> Result<(ids: [String], project: Agent.ProjectStatus), Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        let ids = recordings.map { window.document.add($0, undoManager: window.transcriber.undoManager).uuidString }
        window.transcriber.start()
        return .success((ids, status(of: window)))
    }

    /// Transcribes an interview again whose transcription failed, as its "Try Again" does.
    func retry(_ interview: String?, in path: String) -> Result<Agent.ProjectStatus, Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        guard let id = interview.flatMap(UUID.init(uuidString:)), window.document.project.interviews.contains(where: { $0.id == id })
        else { return .failure(Agent.Failure(message: "The project has no interview \(interview ?? "").")) }
        if window.transcriber.failures[id] != nil { window.transcriber.retry(id) }
        return .success(status(of: window))
    }

    /// Smooths an interview's transcript, as its Smooth does; what was typed is stored first, and corrected paragraphs
    /// stay as they are.
    func smooth(_ interview: String?, in path: String) -> Result<Agent.ProjectStatus, Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        guard let id = interview.flatMap(UUID.init(uuidString:)), window.document.project.interviews.contains(where: { $0.id == id })
        else { return .failure(Agent.Failure(message: "The project has no interview \(interview ?? "").")) }
        guard let transcript = window.document.project.transcripts[id] else {
            return .failure(Agent.Failure(message: "The interview has no transcript yet: it is waiting to be transcribed."))
        }
        guard transcript.smoothing == nil else {
            return .failure(Agent.Failure(message: "The transcript is smoothed already; `rigo review list --kind smoothing` lists the changes."))
        }
        guard transcript.language == .german else {
            return .failure(Agent.Failure(message: "The smoothing is for German transcripts only."))
        }
        window.storeEdits()
        window.transcriber.smooth(id)
        return .success(status(of: window))
    }

    /// Removes an interview, as the window's Remove does, which stops its transcription. One with a transcript or a
    /// dictionary only with `force`, as the window asks the user first, removing it cannot be undone; a transcript
    /// first goes to the Trash as a copy, a file the app opens.
    func remove(_ interview: String?, in path: String, force: Bool) -> Result<(project: Agent.ProjectStatus, trashed: String?), Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        window.storeEdits()
        guard let id = interview.flatMap(UUID.init(uuidString:)),
            let found = window.document.project.interviews.first(where: { $0.id == id })
        else { return .failure(Agent.Failure(message: "The project has no interview \(interview ?? "").")) }
        var trashed: String?
        if window.document.project.transcripts[id] == nil, !found.dictionary.isEmpty, !force {
            return .failure(Agent.Failure(message: """
                “\(found.title)” has a dictionary, and removing it cannot be undone, so the window asks the user first. \
                With --force the app removes it.
                """))
        }
        if let transcript = window.document.project.transcripts[id] {
            guard force else {
                return .failure(Agent.Failure(message: """
                    “\(found.title)” has a transcript, and removing it cannot be undone, so the window asks the user \
                    first. With --force the app removes it, and puts a copy of the transcript in the Trash, which the app \
                    opens.
                    """))
            }
            do {
                let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: folder) }
                let name = found.title.replacing(/[\/:]/, with: "-")
                let file = folder.appending(path: "\(name).transcript")
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                try encoder.encode(transcript).write(to: file)
                var moved: NSURL?
                try FileManager.default.trashItem(at: file, resultingItemURL: &moved)
                trashed = moved?.path
            } catch {
                return .failure(Agent.Failure(message: """
                    The transcript of “\(found.title)” could not be put in the Trash (\(error.localizedDescription)), so \
                    the interview stays.
                    """))
            }
        }
        window.remove(id)
        return .success((status(of: window), trashed))
    }

    /// Shows an interview in its window, at a place if given, and brings the window to the front.
    func show(_ interview: String?, words: Range<Int>?, mark: String?, in path: String) -> Result<Agent.ProjectStatus, Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        guard let id = interview.flatMap(UUID.init(uuidString:)), window.document.project.interviews.contains(where: { $0.id == id })
        else { return .failure(Agent.Failure(message: "The project has no interview \(interview ?? "").")) }
        window.reveal(id, words, mark)
        document(of: window)?.windowControllers.first?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return .success(status(of: window))
    }

    /// Makes an agent's change of an interview, and the corrections it carries further on when asked to.
    func spellLanguage(of interview: String?, in path: String) -> String? {
        guard let window = window(of: path), let id = interview.flatMap(UUID.init(uuidString:)) else { return nil }
        return window.document.project.transcripts[id]?.spellLanguage
    }

    func change(
        _ change: Change, of interview: String?, in path: String, dryRun: Bool, fixLater: Bool
    ) -> Result<Agent.Changed, Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        // Typing not stored yet comes first, as the user's.
        window.storeEdits()
        guard let id = interview.flatMap(UUID.init(uuidString:)), let before = window.document.state(of: id) else {
            return .failure(Agent.Failure(message: "The project has no interview \(interview ?? "").")) }
        let document = window.document, undoManager = window.transcriber.undoManager
        do {
            guard let after = try document.apply(change, to: id, by: .agent, dryRun: dryRun, undoManager: undoManager)
            else { return .success(changed(id, in: window, name: "", dryRun: dryRun, before: before, after: before, later: [])) }
            var later: [Change.Correction] = []
            if fixLater, let old = before.transcript, let new = after.transcript, let language = new.spellLanguage {
                for paragraph in new.paragraphs where old.paragraphs.contains(paragraph) {
                    let earlier = old.wordCorrections(in: paragraph)
                    guard new.wordCorrections(in: paragraph) != earlier else { continue }
                    later += new.laterCorrections(since: earlier, in: paragraph.words, language: language)
                }
            }
            // The reply shows the change and the later corrections apart, so `after` stays without the latter.
            if !later.isEmpty {
                if dryRun {
                    var carried = after
                    try carried.apply(.laterCorrections(later))
                } else {
                    _ = try document.apply(.laterCorrections(later), to: id, by: .agent, undoManager: undoManager)
                }
            }
            return .success(changed(
                id, in: window, name: change.name(by: .agent), dryRun: dryRun, before: before, after: after,
                later: later.map { correction in
                    let address = "w\(correction.words.lowerBound)"
                    let old = after.transcript.flatMap { t in
                        t.paragraphs.first { $0.words.contains(correction.words.lowerBound) }.flatMap { p in
                            t.tokens(of: p).first { $0.recognized == correction.words }?.word.text
                        }
                    }
                    return Agent.WordChange(address: address, before: old ?? "", after: correction.text)
                }))
        } catch let refusal as Refusal {
            return .failure(Agent.Failure(message: refusal.message))
        } catch {
            return .failure(Agent.Failure(message: error.localizedDescription))
        }
    }

    /// Takes back the interview's newest change, if the agent made it.
    func undo(_ interview: String?, in path: String) -> Result<Agent.Changed, Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        window.storeEdits()
        guard let id = interview.flatMap(UUID.init(uuidString:)), let before = window.document.state(of: id) else {
            return .failure(Agent.Failure(message: "The project has no interview \(interview ?? "").")) }
        guard let top = window.document.edits.histories[id]?.done.last else {
            return .failure(Agent.Failure(message: "“\(before.interview.title)” has no change to take back."))
        }
        guard top.actor == .agent else {
            return .failure(Agent.Failure(message: """
                The newest change of “\(before.interview.title)” is the user's (“\(top.name)”), so the command line leaves \
                it; the user takes it back with Edit > Undo (⌘Z).
                """))
        }
        window.document.undo(id, undoManager: window.transcriber.undoManager)
        let after = window.document.state(of: id) ?? before
        return .success(changed(id, in: window, name: top.name, dryRun: false, before: before, after: after, later: []))
    }

    /// An interview's history, the newest change first.
    func history(of interview: String?, in path: String) -> Result<[Agent.Step], Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        window.storeEdits()
        guard let id = interview.flatMap(UUID.init(uuidString:)) else {
            return .failure(Agent.Failure(message: "The project has no interview \(interview ?? "").")) }
        let history = window.document.edits.histories[id] ?? Edits.History()
        let step = { (entry: Edits.Entry, undone: Bool) in
            Agent.Step(name: entry.name, actor: entry.actor, date: entry.date, undone: undone)
        }
        return .success(history.undone.map { step($0, true) } + history.done.reversed().map { step($0, false) })
    }

    /// What a change did to the paragraphs, and whether the user sees it.
    private func changed(
        _ id: UUID, in window: Window, name: String, dryRun: Bool, before: InterviewState, after: InterviewState,
        later: [Agent.WordChange]
    ) -> Agent.Changed {
        var paragraphs: [Agent.ParagraphChange] = []
        if let old = before.transcript, let new = after.transcript {
            // By speaker number, so renaming a speaker lists only the paragraphs whose tags name them.
            var was: [Range<Int>: (speaker: Int, text: String)] = [:]
            for (paragraph, text) in zip(old.paragraphs, old.readings()) { was[paragraph.words] = (paragraph.speaker, text) }
            for (paragraph, text) in zip(new.paragraphs, new.readings()) {
                let previous = was[paragraph.words]
                guard previous.map({ $0 != (paragraph.speaker, text) }) ?? true else { continue }
                paragraphs.append(Agent.ParagraphChange(
                    address: Transcript.address(of: paragraph),
                    before: previous.map { Agent.ParagraphChange.Reading(speaker: old.speakerName($0.speaker), text: $0.text) },
                    after: Agent.ParagraphChange.Reading(speaker: new.speakerName(paragraph.speaker), text: text)))
            }
        }
        let shown = status(of: window)
        let place =
            before.interview.title != after.interview.title ? "sidebar"
            : before.interview.dictionary != after.interview.dictionary ? "dictionary" : "transcript"
        return Agent.Changed(
            name: name, dryRun: dryRun, place: place, shown: shown.interview?.id == id.uuidString && shown.shows == "transcript",
            paragraphs: paragraphs, later: later)
    }

    /// The AppKit document of a window, found by its file; an untitled one only while it is the only one.
    private func document(of window: Window) -> NSDocument? {
        let documents = NSDocumentController.shared.documents
        if let url = window.url { return documents.first { $0.fileURL?.canonicalPath == url.canonicalPath } }
        let untitled = documents.filter { $0.fileURL == nil }
        return untitled.count == 1 && windows.values.filter({ $0.url == nil }).count == 1 ? untitled.first : nil
    }

    /// What a dialog or sheet says: an open or save panel by its kind, else the texts of its labels and buttons.
    private func texts(of window: NSWindow) -> [String] {
        if let panel = window as? NSOpenPanel { return ["Open panel", panel.message].filter { !$0.isEmpty } }
        if let panel = window as? NSSavePanel { return ["Save panel", panel.message].filter { !$0.isEmpty } }
        var out: [String] = []
        func collect(_ view: NSView) {
            if let field = view as? NSTextField, !field.isEditable, !field.stringValue.isEmpty { out.append(field.stringValue) }
            if let button = view as? NSButton, !button.title.isEmpty, button.bezelStyle != .disclosure {
                out.append("[\(button.title)]")
            }
            view.subviews.forEach(collect)
        }
        window.contentView.map(collect)
        return out
    }
}
