import AVFoundation
import SwiftUI
import Synchronization
import TranscribeKit
import UniformTypeIdentifiers

extension UTType {
    /// A project: a package with the interviews, their dictionaries and their transcripts.
    static let rigoProject = UTType(exportedAs: "io.github.janishahn.rigo.project")
    /// A project from before the app was called Rigo, in the same format; it saves in its place, under its name.
    static let transcribeProject = UTType(exportedAs: "io.github.janishahn.transcribe.project")
    /// One transcript as JSON, as earlier versions saved it; it opens as a project with one interview.
    static let transcript = UTType(exportedAs: "io.github.janishahn.transcribe.transcript")
}

extension Recording {
    /// The recording in a file, or nil when macOS cannot play it. Its bookmark finds the file later, also after it was
    /// moved or renamed.
    init?(reading url: URL) {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        self.init(
            name: url.lastPathComponent, bookmark: try? url.bookmarkData(),
            duration: Double(file.length) / file.processingFormat.sampleRate)
    }
}

/// A project file: a package holding `Project.json` and a `.transcript` file per transcribed interview. Recordings
/// stay where they are. The window owns a `Transcriber` that works through the interviews still to transcribe.
final class ProjectDocument: ReferenceFileDocument {
    static let readableContentTypes: [UTType] = [.rigoProject, .transcribeProject, .transcript]
    static let writableContentTypes: [UTType] = [.rigoProject]

    /// SwiftUI reads and saves documents on other threads than the main one.
    private let storage: Mutex<Project>
    /// The revision of each transcript file last made for saving, and when it was made, to reuse unchanged files. An
    /// existing file older than that is from before a save that failed, so it is not taken for the newer.
    private let written = Mutex<[UUID: (revision: Int, made: Date)]>([:])

    var project: Project { storage.withLock { $0 } }
    /// The history of each interview's changes, for undo.
    let edits = Edits()
    /// Recordings dropped on or chosen in the start window for a new project; its window adds them when it opens.
    private let recordingsToAdd: Mutex<[URL]>

    init(adding recordings: [URL] = []) {
        storage = Mutex(Project())
        recordingsToAdd = Mutex(recordings)
    }

    /// The recordings to add, once.
    func takeRecordingsToAdd() -> [URL] {
        recordingsToAdd.withLock { urls in
            defer { urls = [] }
            return urls
        }
    }

    init(configuration: ReadConfiguration) throws {
        recordingsToAdd = Mutex([])
        storage = Mutex(try Project(file: configuration.file, isTranscript: configuration.contentType == .transcript))
    }

    func snapshot(contentType: UTType) throws -> Project {
        project
    }

    func fileWrapper(snapshot: Project, configuration: WriteConfiguration) throws -> FileWrapper {
        // A transcript from an earlier version opens as a project, which its file cannot hold.
        if configuration.contentType == .transcript {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedRecoverySuggestionErrorKey: String(localized: "Choose File > Save As… to save it as a project.")
            ])
        }
        // Saved as a project for the first time, the existing file is that transcript; asking it for children throws.
        let package = configuration.existingFile.flatMap { $0.isDirectory ? $0 : nil }
        let existing = package?.fileWrappers?["Transcripts"]?.fileWrappers ?? [:]
        let (files, now) = try Project.transcriptFiles(of: snapshot, existing: existing, written: written.withLock { $0 }, made: .now)
        self.written.withLock { $0 = now }
        return try Project.package(of: snapshot, transcripts: files)
    }

    // MARK: Changes

    /// Changes the project; every change is announced for the window's views.
    @MainActor
    private func change(_ body: (inout Project) -> Void) {
        objectWillChange.send()
        storage.withLock { body(&$0) }
    }

    @MainActor
    private func changeTranscript(_ id: UUID, _ body: (inout Transcript) -> Void) {
        change { project in
            guard let i = project.transcripts.index(forKey: id) else { return }
            body(&project.transcripts.values[i])
            project.revisions[id, default: 0] += 1
        }
    }

    /// Marks the document as edited, so it is saved, through the document AppKit keeps for it, whose undo manager the
    /// window has. Not by registering an undo entry, as SwiftUI documents usually are: undo goes by `edits`, and an
    /// entry taken out again before its undo group closed left the document unmarked.
    @MainActor
    private func markEdited(_ undoManager: UndoManager?) {
        NSDocumentController.shared.documents.first { $0.undoManager === undoManager }?.updateChangeCount(.changeDone)
    }

    /// Keeps the stretches of an interview's recording that played. Not a change of the interview: it has no step in
    /// the history, and undo leaves it. False when the document has closed, and saved, already.
    @MainActor
    func addPlayed(_ played: [Range<TimeInterval>], to id: UUID, undoManager: UndoManager?) -> Bool {
        guard let document = NSDocumentController.shared.documents.first(where: { $0.undoManager === undoManager })
        else { return false }
        // A transcript from an earlier version cannot be saved as it is; listening to it is no reason to ask.
        guard document.fileType != UTType.transcript.identifier else { return true }
        change { project in
            guard let i = project.interviews.firstIndex(where: { $0.id == id }) else { return }
            project.interviews[i].played = project.interviews[i].played.adding(played)
        }
        document.updateChangeCount(.changeDone)
        return true
    }

    /// Adds a recording to transcribe, as the newest interview.
    @MainActor
    func add(_ recording: Recording, undoManager: UndoManager?) -> UUID {
        let interview = Interview(
            id: UUID(), title: (recording.name as NSString).deletingPathExtension, added: .now, queued: recording)
        change { $0.interviews.insert(interview, at: 0) }
        markEdited(undoManager)
        return interview.id
    }

    /// Stores a finished transcription. Clear dictionary matches replace their words right away.
    @MainActor
    func finish(_ id: UUID, with transcript: Transcript, undoManager: UndoManager?) {
        var transcript = transcript
        // Terms removed during the transcription are left out.
        let dictionary = dictionary(of: id)
        transcript.matches.removeAll { $0.source == .dictionary && !dictionary.contains($0.term) }
        transcript.judgedTerms.removeAll { !dictionary.contains($0) }
        transcript.acceptClearMatches()
        if transcript.speakerColors.isEmpty { transcript.speakerColors = Palette.colors(for: transcript.speakerCount) }
        edits.closeTyping(id)
        change { project in
            guard let i = project.interviews.firstIndex(where: { $0.id == id }) else { return }
            project.interviews[i].queued = nil
            project.transcripts[id] = transcript
            project.revisions[id, default: 0] += 1
        }
        markEdited(undoManager)
    }

    /// Removes an interview and its transcript. It cannot be undone, so the window asks first.
    @MainActor
    func remove(_ id: UUID, undoManager: UndoManager?) {
        change {
            $0.interviews.removeAll { $0.id == id }
            $0.transcripts[id] = nil
        }
        edits.forget(id)
        markEdited(undoManager)
    }

    /// Stores the laughter heard in a transcript from before laughter was listened for.
    @MainActor
    func setLaughs(_ laughs: [Transcript.Laugh], of id: UUID, undoManager: UndoManager?) {
        edits.closeTyping(id)
        // With laughs added while the recording was listened to.
        changeTranscript(id) { $0.laughs = (($0.laughs ?? []) + laughs).sorted { $0.start < $1.start } }
        markEdited(undoManager)
    }

    /// Stores the smoothing of a transcript, outside its history, like what a dictionary check finds; the window's
    /// Revert All Smoothing takes it back. Changes in paragraphs corrected while it ran are left out.
    @MainActor
    func setSmoothing(_ smoothing: Transcript.Smoothing, of id: UUID, undoManager: UndoManager?) {
        edits.closeTyping(id)
        changeTranscript(id) { $0.add(smoothing: smoothing) }
        markEdited(undoManager)
    }

    /// Replaces a stale bookmark; it is saved with the next change.
    @MainActor
    func refreshBookmark(_ bookmark: Data, of id: UUID) {
        change { $0.transcripts[id]?.recordingBookmark = bookmark }
    }

    func dictionary(of id: UUID) -> [String] {
        project.interviews.first { $0.id == id }?.dictionary ?? []
    }

    // MARK: Editing

    /// An interview and its transcript as they are now.
    func state(of id: UUID) -> InterviewState? {
        let project = project
        return project.interviews.first { $0.id == id }.map { InterviewState(interview: $0, transcript: project.transcripts[id]) }
    }

    @MainActor
    private func store(_ state: InterviewState) {
        let id = state.interview.id
        change { project in
            guard let i = project.interviews.firstIndex(where: { $0.id == id }) else { return }
            project.interviews[i] = state.interview
            project.transcripts[id] = state.transcript
            project.revisions[id, default: 0] += 1
        }
    }

    /// Makes a change of an interview as a step of its history, which undo takes back. Returns the interview as the
    /// change leaves it, or nil when it changes nothing; a dry run only returns it. One that names a code or fact the
    /// project does not have is refused.
    @MainActor
    @discardableResult
    func apply(
        _ change: Change, to id: UUID, by actor: Actor, dryRun: Bool = false, undoManager: UndoManager?
    ) throws -> InterviewState? {
        guard let before = state(of: id) else { throw Refusal(message: "The interview is not in the project any more.") }
        try project.check(change)
        var after = before
        try after.apply(change)
        guard after != before else { return nil }
        guard !dryRun else { return after }
        // Typing in one paragraph or summary adds to one step, until the caret or the keyboard moves or something else
        // changes.
        var typing: Edits.Typing?
        switch change {
        case .text(let paragraphs) where actor == .user && paragraphs.count == 1: typing = .paragraph(paragraphs[0].words.lowerBound)
        case .summary(let code, _) where actor == .user: typing = .summary(code)
        case .caseSummary where actor == .user: typing = .caseSummary
        default: break
        }
        store(after)
        edits.record(
            Edits.Entry(name: change.name(by: actor), actor: actor, date: .now, before: before, after: after, typing: typing),
            of: id, from: actor == .agent ? .agent : .window)
        markEdited(undoManager)
        return after
    }

    /// Takes back the interview's newest change, or does again the one last taken back. Returns it. Codes and facts
    /// the project deleted since stay out of the interview.
    @MainActor
    @discardableResult
    func undo(_ id: UUID, redo: Bool = false, undoManager: UndoManager?) -> Edits.Entry? {
        guard let entry = redo ? edits.takeRedo(id) : edits.takeUndo(id), let now = state(of: id) else { return nil }
        store(project.keepingKnown(redo ? now.undoing(entry.after, entry.before) : now.undoing(entry.before, entry.after)))
        if redo { edits.redid(entry, of: id) } else { edits.undid(entry, of: id) }
        markEdited(undoManager)
        return entry
    }

    /// Makes a change of the project's codes, facts or guide as a step of the project's history, which undo takes back
    /// together with what it changed in every interview. Returns the project as the change leaves it, or nil when it
    /// changes nothing; a dry run only returns it.
    @MainActor
    @discardableResult
    func apply(_ change: ProjectChange, by actor: Actor, dryRun: Bool = false, undoManager: UndoManager?) throws -> Project? {
        let before = project
        var after = before
        try after.apply(change)
        guard after.codes != before.codes || after.facts != before.facts || after.guide != before.guide
            || after.interviews != before.interviews || after.transcripts != before.transcripts
        else { return nil }
        guard !dryRun else { return after }
        self.change { $0 = after }
        edits.record(Edits.ProjectEntry(change: change, name: change.name, actor: actor, date: .now, before: before, after: after))
        markEdited(undoManager)
        return after
    }

    /// Takes back the newest change of the project's codes, facts or guide, or makes again the one last taken back.
    /// Returns it.
    @MainActor
    @discardableResult
    func undoProject(redo: Bool = false, undoManager: UndoManager?) -> Edits.ProjectEntry? {
        guard var entry = redo ? edits.takeProjectRedo() : edits.takeProjectUndo() else { return nil }
        let now = project
        let then = redo ? now.undoing(entry.after, entry.before) : now.undoing(entry.before, entry.after)
        change { $0 = then }
        // The step keeps the project as it is now with and without it, so that making it again gives back what taking
        // it back took, also from passages coded since with a code it brings back.
        (entry.before, entry.after) = redo ? (now, then) : (then, now)
        if redo { edits.projectRedid(entry) } else { edits.projectUndid(entry) }
        markEdited(undoManager)
        return entry
    }

    /// Undo or Redo as the Edit menu has them in a window that shows an interview, or every interview (nil): of the
    /// histories it shows, the one that changed last (`Edits.undoSource(showing:)`).
    @MainActor
    func undo(showing id: UUID?, redo: Bool, undoManager: UndoManager?) {
        switch redo ? edits.redoSource(showing: id) : edits.undoSource(showing: id) {
        case .interview(let id)?: undo(id, redo: redo, undoManager: undoManager)
        case .project?: undoProject(redo: redo, undoManager: undoManager)
        case nil: break
        }
    }

    /// Stores what the judge found for terms added after the transcription. Words that already have a match keep
    /// it; clear matches replace their words right away.
    @MainActor
    func addMatches(_ matches: [Transcript.Match], checked terms: [String], to id: UUID, undoManager: UndoManager?) {
        // Terms removed while they were checked are left out.
        let terms = terms.filter(dictionary(of: id).contains)
        let matches = matches.filter { terms.contains($0.term) }
        edits.closeTyping(id)
        changeTranscript(id) { transcript in
            for match in matches where !transcript.matches.contains(where: { $0.words.overlaps(match.words) }) {
                transcript.add(match: match)
            }
            transcript.judgedTerms += terms.filter { !transcript.judgedTerms.contains($0) }
            transcript.acceptClearMatches()
        }
        markEdited(undoManager)
    }
}
