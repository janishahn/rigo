import AppKit
import Darwin
import TranscribeKit

/// What the command line (`CLI`) and the running app say to each other: one request per connection to a Unix socket,
/// as a line of JSON, and one reply. The app answers what its windows show and makes every change to a project; the
/// command line does the rest itself.
enum Agent {
    /// Raised when a request or reply changes, so a command line of one version does not misread an app of another.
    static let protocolVersion = 8
    static let socketPath = URL.applicationSupportDirectory.appending(path: "Rigo/agent.sock").path
    /// Set (`-launchedByAgent YES`) when the command line starts the app, which then leaves news of an update for a
    /// launch by the user.
    static let launchedKey = "launchedByAgent"

    /// The settings the command line reads and changes, by name, with their values: Cohere Transcribe, the cleanup
    /// and the smoothing in Settings, and how far the player goes back when it resumes ("Rewind on Resume").
    static let settings: [(name: String, values: [String])] = [
        ("cohere", ["on", "off"]), ("cleanup", ["on", "off"]), ("smooth", ["on", "off"]), ("rewind", ["0", "1", "2", "3", "5"]),
    ]

    /// A setting's value as the app has it.
    static func setting(_ name: String) -> String {
        switch name {
        case "cohere": Transcriber.cohere ? "on" : "off"
        case "cleanup": Transcriber.cleanup ? "on" : "off"
        case "smooth": Transcriber.smooth ? "on" : "off"
        default: String(Int(UserDefaults.standard.object(forKey: "resumeRewind") as? Double ?? 2))
        }
    }

    /// Stores a setting, one of `settings` with one of its values, in this process's defaults, which are the app's.
    static func store(_ name: String, _ value: String) {
        switch name {
        case "cohere": UserDefaults.standard.set(value == "on", forKey: Transcriber.cohereKey)
        case "cleanup": UserDefaults.standard.set(value == "on", forKey: Transcriber.cleanupKey)
        case "smooth": UserDefaults.standard.set(value == "on", forKey: Transcriber.smoothKey)
        default: UserDefaults.standard.set(Double(value)!, forKey: "resumeRewind")
        }
    }

    struct Request: Codable {
        enum Kind: String, Codable {
            case status, snapshot
            /// Opens the project in a window, which resumes its waiting interviews; with an interview, shows it, at a
            /// place if one is given, in front of the user.
            case open
            case add, retry
            /// Smooths an interview's transcript, as its Smooth does.
            case smooth
            /// Removes an interview, stopping its transcription.
            case remove
            /// Changes a setting of the app (`Agent.settings`).
            case setting
            /// Makes a change of an interview, takes back its newest, or lists its history; without an interview, of the
            /// project's codes, facts and guide.
            case change, undo, history
        }
        var `protocol` = Agent.protocolVersion
        var kind: Kind
        /// The project file, as `URL.canonicalPath`; for all kinds but status and setting.
        var path: String?
        /// For add: the recordings' files, absolute.
        var recordings: [String]?
        /// For open, retry, smooth, remove, change, undo and history: the interview's id; nil for change, undo and
        /// history of the project's codes, facts and guide.
        var interview: String?
        /// For open: the place to show, as recognized words (a paragraph or words) or a mark's address.
        var words: Range<Int>?
        var mark: String?
        /// For setting: its name and value.
        var setting: String?
        var value: String?
        /// For remove: also an interview with a transcript.
        var force: Bool?
        var change: Change?
        /// For change without an interview: a change of the project's codes, facts or guide.
        var projectChange: ProjectChange?
        /// For change: only say what it would do.
        var dryRun: Bool?
        /// For change: carry corrections of single words to the same words further on, as the window does when the
        /// caret leaves a paragraph.
        var fixLater: Bool?
    }

    struct Reply: Codable {
        var `protocol` = Agent.protocolVersion
        var status: AppStatus?
        /// For a snapshot: the project as its window has it, or nil when no window has it open.
        var snapshot: Snapshot?
        /// For open, add, retry and remove: the project's window afterwards.
        var project: ProjectStatus?
        /// For add: the ids of the interviews added, and the files macOS cannot play.
        var added: [String]?
        var unreadable: [String]?
        /// For change and undo: what changed.
        var changed: Changed?
        /// For history: the interview's changes, the newest first.
        var history: [Step]?
        /// For remove: where the copy of the removed transcript is, in the Trash.
        var trashed: String?
        var error: String?
    }

    /// A change as the command line reports it.
    struct Changed: Codable {
        /// Its name in the Edit menu; empty when it changed nothing.
        var name: String
        var dryRun: Bool
        /// Where the user sees it: "transcript" (with its passages in the margin), "sidebar" for a new name,
        /// "dictionary", the Dictionary tab of the window's inspector, "codes" or "table", the sidebar's Codes and
        /// Table, or "questions", the Questions pop-up of each transcript.
        var place: String
        /// Whether the window shows that place now (for "transcript", the interview's), where the user sees the change
        /// at once.
        var shown: Bool
        var paragraphs: [ParagraphChange]
        /// Corrections carried further on (`fixLater`).
        var later: [WordChange]
    }

    /// A paragraph whose text, laughter or speaker changed, as it reads with its laughter tags.
    struct ParagraphChange: Codable {
        struct Reading: Codable, Equatable {
            var speaker: String
            var text: String
        }
        var address: String
        /// Nil for a paragraph whose words were in other paragraphs before, as a change of speaker makes.
        var before: Reading?
        var after: Reading
    }

    struct WordChange: Codable {
        var address: String
        var before: String
        var after: String
    }

    struct Step: Codable {
        var name: String
        var actor: Actor
        var date: Date
        /// Taken back; redo does it again.
        var undone: Bool
    }

    /// What the app shows.
    struct AppStatus: Codable {
        var version: String
        var app: String
        var pid: Int32
        /// Whether the app is in front, where the user sees it.
        var active: Bool
        var startWindow: Bool
        /// The text of a dialog that blocks the whole app until it is answered.
        var dialog: [String]?
        var projects: [ProjectStatus]
    }

    struct ProjectStatus: Codable {
        /// Nil for a project never saved.
        var path: String?
        var name: String
        var edited: Bool?
        /// Whether its window is the one the user works in.
        var front: Bool?
        var minimized: Bool?
        /// Whether the user closed its window, which hides while it transcribes.
        var closed: Bool?
        /// "overview", "codes", "table", "transcript" or "progress".
        var shows: String
        var interview: InterviewStatus?
        /// "review" or "dictionary", when the panel on the right is open.
        var panel: String?
        /// What a sheet over the window shows, until it is answered.
        var sheet: [String]?
        var interviews: [InterviewStatus]
    }

    struct InterviewStatus: Codable {
        var id: String
        var title: String
        /// "waiting", "working", "failed" or "transcribed".
        var state: String
        /// The line under its name in the sidebar, as the user reads it.
        var sidebar: String
        /// Why its last smoothing failed, until it is smoothed again.
        var smoothingFailed: String?
    }

    /// A project's contents as a window has them, with what was typed last.
    struct Snapshot: Codable {
        var interviews: [Interview]
        var transcripts: [String: Transcript]
        var codes: [Code]
        var facts: [Fact]
        var guide: [GuideQuestion]
        var edited: Bool?
    }

    struct Failure: Error {
        var message: String
    }
}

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
                id: interview.id.uuidString, title: interview.title, state: state, sidebar: row.line,
                smoothingFailed: window.transcriber.smoothingFailures[interview.id])
        }
        var shows = shown.selection == .codes ? "codes" : shown.selection == .table ? "table" : "overview"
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
            codes: project.codes, facts: project.facts, guide: project.guide, edited: document(of: window)?.isDocumentEdited))
    }

    /// The status of a project's window once it is open; until then nil, after asking AppKit to open it behind the app
    /// the user works in. `shows` shows the window again if the user closed it while it transcribes.
    func opened(_ path: String, shows: Bool) -> Result<Agent.ProjectStatus?, Agent.Failure> {
        if let window = window(of: path) {
            opening.remove(path)
            if shows, window.transcriber.windowClosed { window.show() }
            return .success(status(of: window))
        }
        if let failure = failures.removeValue(forKey: path) {
            opening.remove(path)
            return .failure(Agent.Failure(message: failure))
        }
        if opening.insert(path).inserted {
            NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { _, _, error in
                guard let error else { return }
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // Not for a command that gave up already: the next would read it as its own.
                        if OpenProjects.shared.opening.contains(path) { OpenProjects.shared.failures[path] = message }
                    }
                }
            }
        }
        return .success(nil)
    }

    /// Gives up on a project whose window did not open.
    func stopOpening(_ path: String) {
        opening.remove(path)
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

    /// Removes an interview, as the window's Remove does, which stops its transcription. One with a transcript only
    /// with `force`, and after a copy of the transcript went to the Trash, as a file the app opens: the window asks
    /// the user first, as removing it cannot be undone.
    func remove(_ interview: String?, in path: String, force: Bool) -> Result<(project: Agent.ProjectStatus, trashed: String?), Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        window.storeEdits()
        guard let id = interview.flatMap(UUID.init(uuidString:)),
            let found = window.document.project.interviews.first(where: { $0.id == id })
        else { return .failure(Agent.Failure(message: "The project has no interview \(interview ?? "").")) }
        var trashed: String?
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

    /// Makes an agent's change of the project's codes, facts or guide.
    func change(_ change: ProjectChange, in path: String, dryRun: Bool) -> Result<Agent.Changed, Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        window.storeEdits()
        do {
            let changed = try window.document.apply(change, by: .agent, dryRun: dryRun, undoManager: window.transcriber.undoManager)
            return .success(self.changed(change, in: window, name: changed == nil ? "" : change.name, dryRun: dryRun))
        } catch let refusal as Refusal {
            return .failure(Agent.Failure(message: refusal.message))
        } catch {
            return .failure(Agent.Failure(message: error.localizedDescription))
        }
    }

    /// Takes back the interview's newest change, or without an interview the newest of the project's codes, facts
    /// and guide, if the agent made it.
    func undo(_ interview: String?, in path: String) -> Result<Agent.Changed, Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        window.storeEdits()
        if interview == nil {
            guard let top = window.document.edits.project.done.last else {
                return .failure(Agent.Failure(message: "The project's codes, facts and guide have no change to take back."))
            }
            guard top.actor == .agent else {
                return .failure(Agent.Failure(message: """
                    The newest change of the project's codes, facts and guide is the user's (“\(top.name)”), so the command \
                    line leaves it; the user takes it back with Edit > Undo (⌘Z).
                    """))
            }
            window.document.undoProject(undoManager: window.transcriber.undoManager)
            return .success(changed(top.change, in: window, name: top.name, dryRun: false))
        }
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

    /// An interview's history, or without one the project's, the newest change first.
    func history(of interview: String?, in path: String) -> Result<[Agent.Step], Agent.Failure> {
        guard let window = window(of: path) else { return .failure(Agent.Failure(message: "The project's window closed.")) }
        window.storeEdits()
        if interview == nil {
            let history = window.document.edits.project
            let step = { (entry: Edits.ProjectEntry, undone: Bool) in
                Agent.Step(name: entry.name, actor: entry.actor, date: entry.date, undone: undone)
            }
            return .success(history.undone.map { step($0, true) } + history.done.reversed().map { step($0, false) })
        }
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
        let (old, new) = (before.interview, after.interview)
        let place =
            old.title != new.title ? "sidebar"
            : old.dictionary != new.dictionary ? "dictionary"
            : old.summaries != new.summaries || old.facts != new.facts || old.caseSummary != new.caseSummary ? "table" : "transcript"
        return Agent.Changed(
            name: name, dryRun: dryRun, place: place,
            shown: place == "table" ? shown.shows == "table" : shown.interview?.id == id.uuidString && shown.shows == "transcript",
            paragraphs: paragraphs, later: later)
    }

    /// Where a change of the project's codes, facts or guide shows, and whether the window shows it now.
    private func changed(_ change: ProjectChange, in window: Window, name: String, dryRun: Bool) -> Agent.Changed {
        let shown = status(of: window).shows
        let place: String
        switch change {
        case .newFact, .renameFact, .deleteFact: place = "table"
        case .guide: place = "questions"
        default: place = "codes"
        }
        return Agent.Changed(
            name: name, dryRun: dryRun, place: place, shown: shown == (place == "questions" ? "transcript" : place), paragraphs: [],
            later: [])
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

/// The app's end of the socket: it answers on a thread of its own, and reads the windows on the main thread.
@MainActor
enum AgentServer {
    /// Whether the socket is this copy's of the app, and so its to remove.
    private static var listening = false

    static func start() {
        let path = Agent.socketPath
        try? FileManager.default.createDirectory(
            atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        // Another copy of the app that answers keeps its socket.
        if case .connected(let fd) = Socket.connect(to: path) {
            close(fd)
            return
        }
        unlink(path)
        guard let fd = Socket.listen(at: path) else { return }
        listening = true
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                // Each on a thread of its own: opening a project waits for its window, and reading a recording may wait
                // for the user to let the app into a folder, while other commands go on.
                Thread.detachNewThread {
                    // A client that hung up, or sends or reads nothing for a while, gets no answer.
                    var timeout = timeval(tv_sec: 10, tv_usec: 0)
                    setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                    setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                    if let line = Socket.readLine(client) {
                        Socket.write((try? JSONEncoder().encode(reply(to: line))) ?? Data(), to: client)
                    }
                    close(client)
                }
            }
        }
    }

    nonisolated private static func reply(to line: Data) -> Agent.Reply {
        // The version first: a request of another version may not be read at all.
        struct Version: Decodable { var `protocol`: Int }
        guard let version = try? JSONDecoder().decode(Version.self, from: line) else {
            return Agent.Reply(error: "The app could not read the request.")
        }
        guard version.protocol == Agent.protocolVersion else {
            return Agent.Reply(error: """
                This copy of Rigo, at \(Bundle.main.bundlePath), speaks version \(Agent.protocolVersion) of the command \
                line's protocol, not \(version.protocol): run the command line of the copy that is running.
                """)
        }
        guard let request = try? JSONDecoder().decode(Agent.Request.self, from: line) else {
            return Agent.Reply(error: "The app could not read the request.")
        }
        func onMain<T: Sendable>(_ body: @MainActor () -> T) -> T {
            DispatchQueue.main.sync { MainActor.assumeIsolated(body) }
        }
        guard request.kind != .status else { return onMain { Agent.Reply(status: OpenProjects.shared.status()) } }
        if request.kind == .setting {
            guard let name = request.setting, let value = request.value,
                Agent.settings.contains(where: { $0.name == name && $0.values.contains(value) })
            else { return Agent.Reply(error: "There is no such setting or value.") }
            onMain { Agent.store(name, value) }
            return Agent.Reply()
        }
        guard let path = request.path else { return Agent.Reply(error: "The request names no project.") }
        if request.kind == .snapshot { return onMain { OpenProjects.shared.snapshot(of: path) } }
        // A history lives in a project's window while it is open; opening one gives an empty one.
        if request.kind == .history || request.kind == .undo, onMain({ OpenProjects.shared.window(of: path) == nil }) {
            return Agent.Reply(error: """
                The project is not open in the app, so its interviews have no history: a project's window keeps the \
                history of its changes while it is open.
                """)
        }

        // The window registers once SwiftUI shows it.
        let deadline = Date.now + 20
        var project: Agent.ProjectStatus?
        while project == nil {
            switch onMain({ OpenProjects.shared.opened(path, shows: request.kind == .open) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let opened): project = opened
            }
            if project == nil {
                guard Date.now < deadline else {
                    onMain { OpenProjects.shared.stopOpening(path) }
                    return Agent.Reply(error: """
                        The project's window did not open within 20 seconds. macOS may be asking the user whether \
                        Rigo may read its folder; once they answered, run the command again.
                        """)
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        switch request.kind {
        case .add:
            var recordings: [Recording] = []
            var unreadable: [String] = []
            // Here rather than on the main thread: macOS may first ask the user whether the app may read the folder.
            for file in request.recordings ?? [] {
                if let recording = Recording(reading: URL(fileURLWithPath: file)) { recordings.append(recording) } else { unreadable.append(file) }
            }
            switch onMain({ OpenProjects.shared.add(recordings, to: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let added): return Agent.Reply(project: added.project, added: added.ids, unreadable: unreadable)
            }
        case .retry:
            switch onMain({ OpenProjects.shared.retry(request.interview, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let project): return Agent.Reply(project: project)
            }
        case .smooth:
            switch onMain({ OpenProjects.shared.smooth(request.interview, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let project): return Agent.Reply(project: project)
            }
        case .change where request.projectChange != nil:
            switch onMain({ OpenProjects.shared.change(request.projectChange!, in: path, dryRun: request.dryRun ?? false) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let changed): return Agent.Reply(changed: changed)
            }
        case .change:
            guard let change = request.change else { return Agent.Reply(error: "The request has no change.") }
            let result = onMain {
                OpenProjects.shared.change(
                    change, of: request.interview, in: path, dryRun: request.dryRun ?? false, fixLater: request.fixLater ?? false)
            }
            switch result {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let changed): return Agent.Reply(changed: changed)
            }
        case .undo:
            switch onMain({ OpenProjects.shared.undo(request.interview, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let changed): return Agent.Reply(changed: changed)
            }
        case .history:
            switch onMain({ OpenProjects.shared.history(of: request.interview, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let steps): return Agent.Reply(history: steps)
            }
        case .remove:
            switch onMain({ OpenProjects.shared.remove(request.interview, in: path, force: request.force ?? false) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let removed): return Agent.Reply(project: removed.project, trashed: removed.trashed)
            }
        case .open where request.interview != nil:
            switch onMain({ OpenProjects.shared.show(request.interview, words: request.words, mark: request.mark, in: path) }) {
            case .failure(let failure): return Agent.Reply(error: failure.message)
            case .success(let project): return Agent.Reply(project: project)
            }
        default:
            return Agent.Reply(project: project)
        }
    }

    /// Removes the socket when the app quits, so the command line knows at once that it is not running.
    static func stop() {
        if listening { unlink(Agent.socketPath) }
    }
}

/// The `rigo` command on the PATH, which the user installs in Settings: a link in /usr/local/bin to the app's
/// executable, which `Entry` follows back into the app.
@MainActor
enum AgentCommand {
    static let link = "/usr/local/bin/rigo"
    private static let folder = "/usr/local/bin"
    /// The command under the app's earlier name, Transcribe, which installing `rigo` replaces.
    private static let oldLink = "/usr/local/bin/transcribe"

    /// Where `oldLink` points, when it is a link to a copy of Transcribe.
    private static var oldLinkDestination: String? {
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: oldLink),
            destination.hasSuffix(".app/Contents/MacOS/Transcribe")
        else { return nil }
        return destination
    }

    enum State: Equatable {
        case notInstalled
        case installed
        /// A link to another copy of the app, at this path; it may have moved since.
        case otherCopy(String)
        /// Another program has the name, which the app leaves alone.
        case taken
        /// macOS runs the app from a temporary place until it is moved, so a link to it would not last.
        case translocated
    }

    static var state: State {
        if Bundle.main.bundlePath.contains("/AppTranslocation/") { return .translocated }
        guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else {
            return FileManager.default.fileExists(atPath: link) ? .taken : .notInstalled
        }
        let target = URL(fileURLWithPath: destination, relativeTo: URL(fileURLWithPath: folder, isDirectory: true))
        guard target.path.hasSuffix(".app/Contents/MacOS/Rigo") else { return .taken }
        if target.canonicalPath == Bundle.main.executableURL!.canonicalPath { return .installed }
        return .otherCopy(target.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().path)
    }

    /// Links the command to this copy of the app, in place of a link to another copy. macOS asks for the user's
    /// password when the folder needs it; nothing happens when they cancel.
    static func install() throws {
        // Settings may show an older state: a program that took the name since stays.
        switch state {
        case .notInstalled, .otherCopy: break
        default: return
        }
        let executable = Bundle.main.executableURL!.path
        let old = oldLinkDestination
        if FileManager.default.isWritableFile(atPath: folder) {
            if case .otherCopy = state { try FileManager.default.removeItem(atPath: link) }
            try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: executable)
            if old != nil { try FileManager.default.removeItem(atPath: oldLink) }
        } else {
            let seen = unchanged(try? FileManager.default.destinationOfSymbolicLink(atPath: link))
            let removeOld = old.map { "; if [ \"$(readlink \(quoted(oldLink)))\" = \(quoted($0)) ]; then rm -f \(quoted(oldLink)); fi" } ?? ""
            try asAdministrator(
                "mkdir -p \(quoted(folder)) && if \(seen); then ln -sfn \(quoted(executable)) \(quoted(link)); fi\(removeOld)")
        }
    }

    static func remove() throws {
        guard state == .installed, let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { return }
        if FileManager.default.isWritableFile(atPath: folder) {
            try FileManager.default.removeItem(atPath: link)
        } else {
            try asAdministrator("if \(unchanged(destination)); then rm -f \(quoted(link)); fi")
        }
    }

    /// A shell test that the command's name is as the app saw it before macOS asked for the password, which the user
    /// may take their time over: a link to `destination`, or nothing when nil.
    private static func unchanged(_ destination: String?) -> String {
        destination.map { "[ \"$(readlink \(quoted(link)))\" = \(quoted($0)) ]" }
            ?? "[ ! -e \(quoted(link)) ] && [ ! -L \(quoted(link)) ]"
    }

    /// At launch, when that needs no password: after the app moved, a link left pointing at its old place points at
    /// it again, and the `transcribe` command of Transcribe becomes `rigo`.
    static func repair() {
        guard FileManager.default.isWritableFile(atPath: folder) else { return }
        switch state {
        case .otherCopy(let app) where !FileManager.default.fileExists(atPath: app): try? install()
        case .notInstalled where oldLinkDestination != nil: try? install()
        default: break
        }
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    private static func asAdministrator(_ command: String) throws {
        let literal = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \"\(literal)\" with administrator privileges")?.executeAndReturnError(&error)
        guard let error, error[NSAppleScript.errorNumber] as? Int != userCanceledErr else { return }
        throw Failure(errorDescription: error[NSAppleScript.errorMessage] as? String)
    }

    private static func quoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// A Unix socket, at the level of file descriptors.
enum Socket {
    enum Connection {
        case connected(Int32)
        /// Nothing listens: the app is not running.
        case absent
        /// The system refused, most likely an agent's sandbox, with the error number.
        case refused(Int32)
    }

    static func connect(to path: String) -> Connection {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .refused(errno) }
        ignoreHangUps(fd)
        guard var address = address(of: path) else {
            close(fd)
            return .refused(ENAMETOOLONG)
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            let error = errno
            close(fd)
            return error == ENOENT || error == ECONNREFUSED ? .absent : .refused(error)
        }
        return .connected(fd)
    }

    static func listen(at path: String) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, var address = address(of: path) else { return nil }
        // The sockets it accepts inherit this, even one whose client hung up before it was accepted.
        ignoreHangUps(fd)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, SOMAXCONN) == 0 else {
            close(fd)
            return nil
        }
        // Only this user may talk to the app.
        guard chmod(path, 0o600) == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// Writing to a socket whose other end hung up then fails instead of ending the process with SIGPIPE.
    static func ignoreHangUps(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Nil when the path does not fit a socket address.
    private static func address(of path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            bytes.withUnsafeBytes { buffer.copyMemory(from: $0) }
        }
        return address
    }

    static func readLine(_ fd: Int32) -> Data? {
        var line = Data()
        var byte: UInt8 = 0
        while read(fd, &byte, 1) == 1 {
            if byte == 10 { return line }
            line.append(byte)
        }
        return line.isEmpty ? nil : line
    }

    static func readAll(_ fd: Int32) -> Data {
        var out = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return out }
            out.append(contentsOf: chunk[0..<n])
        }
    }

    static func write(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let n = Darwin.write(fd, buffer.baseAddress! + sent, buffer.count - sent)
                if n <= 0 { return }
                sent += n
            }
        }
    }
}
