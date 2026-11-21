import AVFoundation
import CryptoKit
import SwiftUI
import Synchronization
import TranscribeKit
import UniformTypeIdentifiers

extension UTType {
    /// A project: a package with the interviews, their dictionaries and their transcripts.
    static let transcribeProject = UTType(exportedAs: "io.github.janishahn.transcribe.project")
    /// One transcript as JSON, as earlier versions saved it; it opens as a project with one interview.
    static let transcript = UTType(exportedAs: "io.github.janishahn.transcribe.transcript")
}

/// One interview of a project: a recording, and once it is transcribed, its transcript.
struct Interview: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var added: Date
    /// The recording waiting to be transcribed; nil once there is a transcript.
    var queued: Recording?
    /// Names and terms the recognition should know in this interview.
    var dictionary: [String] = []
    /// The stretches of the recording that have played in the app, in order and apart.
    var played: [Range<TimeInterval>] = []
}

extension Interview {
    /// Projects saved before interviews had a dictionary, or kept what played, have none.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        added = try container.decode(Date.self, forKey: .added)
        queued = try container.decodeIfPresent(Recording.self, forKey: .queued)
        dictionary = try container.decodeIfPresent([String].self, forKey: .dictionary) ?? []
        played = try container.decodeIfPresent([Range<TimeInterval>].self, forKey: .played) ?? []
    }

    /// How long the recording has played, and whether all its speech has, but for a second: the user has listened
    /// to it, though not necessarily checked it.
    func listening(to transcript: Transcript) -> (played: TimeInterval, toEnd: Bool) {
        guard let first = transcript.words.first, let last = transcript.words.last else { return (played.total, false) }
        let speech = first.start..<last.end
        let heard = played.reduce(0) { $0 + max(0, min($1.upperBound, speech.upperBound) - max($1.lowerBound, speech.lowerBound)) }
        return (played.total, !played.isEmpty && speech.upperBound - speech.lowerBound - heard < 1)
    }
}

extension [Range<TimeInterval>] {
    /// The stretches with others added, in order, joined where they overlap or nearly touch.
    func adding(_ more: [Range<TimeInterval>]) -> Self {
        var out: Self = []
        for range in (self + more).sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = out.last, range.lowerBound <= last.upperBound + 0.25 {
                out[out.count - 1] = last.lowerBound..<Swift.max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    var total: TimeInterval { reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
}

/// A recording on disk, found again through a bookmark.
struct Recording: Codable, Equatable, Sendable {
    var name: String
    var bookmark: Data?
    var duration: TimeInterval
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

/// A project's contents: the interviews, newest first, and their transcripts.
struct Project: Sendable {
    var interviews: [Interview] = []
    var transcripts: [UUID: Transcript] = [:]
    /// Counts the changes of each transcript, so saving writes only the transcripts that changed.
    var revisions: [UUID: Int] = [:]

    /// What `Project.json` holds; the transcripts are files of their own.
    struct Index: Codable {
        var interviews: [Interview]
    }
}

extension Project {
    /// Reads a project file: a package, or a transcript from an earlier version, which opens as a project with one
    /// interview named after the file.
    init(file: FileWrapper, isTranscript: Bool) throws {
        let decoder = JSONDecoder()
        if isTranscript {
            guard let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            let transcript = try decoder.decode(Transcript.self, from: data)
            // The same each time the file is read, so the command line and the window name the interview alike, and
            // another for each file, so that each keeps its own place (`Place`).
            let id = SHA256.hash(data: data).withUnsafeBytes { UUID(uuid: $0.load(as: uuid_t.self)) }
            let title = file.filename.map { ($0 as NSString).deletingPathExtension }
                ?? (transcript.recording as NSString).deletingPathExtension
            self.init(
                interviews: [Interview(id: id, title: title, added: .now)], transcripts: [id: transcript],
                revisions: [id: 1])
            return
        }
        guard let files = file.fileWrappers, let index = files["Project.json"]?.regularFileContents
        else { throw CocoaError(.fileReadCorruptFile) }
        let read = try decoder.decode(Project.Index.self, from: index)
        let folder = files["Transcripts"]?.fileWrappers ?? [:]
        var transcripts: [UUID: Transcript] = [:]
        for interview in read.interviews where interview.queued == nil {
            guard let data = folder["\(interview.id.uuidString).transcript"]?.regularFileContents else {
                throw CocoaError(.fileReadCorruptFile)
            }
            transcripts[interview.id] = try decoder.decode(Transcript.self, from: data)
        }
        self.init(interviews: read.interviews, transcripts: transcripts)
    }

    /// A project's package: its index, the transcripts' files, and a README.
    static func package(of project: Project, transcripts: [String: FileWrapper]) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let index = Index(interviews: project.interviews)
        return FileWrapper(directoryWithFileWrappers: [
            "Project.json": FileWrapper(regularFileWithContents: try encoder.encode(index)),
            "Transcripts": FileWrapper(directoryWithFileWrappers: transcripts),
            "README.md": FileWrapper(regularFileWithContents: Data(readme.utf8)),
        ])
    }

    /// For whoever finds a project package's files, an agent most likely: what they are, and how to use them.
    static let readme = """
        # Transcribe project

        This folder is a project of Transcribe, a Mac app that transcribes interviews. The app reads and writes \
        these files; do not change them by hand.

        To read or change the project, use the app's command line. `transcribe guide` explains the app, what the \
        user sees in it, and every command. If `transcribe` is not on the PATH, run \
        `Transcribe.app/Contents/MacOS/Transcribe` instead; to find the app, run \
        `mdfind "kMDItemCFBundleIdentifier == io.github.janishahn.Transcribe"`.

        - `Project.json`: the interviews, their dictionaries, and the stretches of their recordings that have played.
        - `Transcripts/<interview id>.transcript`: the transcript of each transcribed interview, as JSON.

        The recordings stay where the user keeps them; transcripts find them through a bookmark.

        """
}

/// A project file: a package holding `Project.json` and a `.transcript` file per transcribed interview. Recordings
/// stay where they are. The window owns a `Transcriber` that works through the interviews still to transcribe.
final class ProjectDocument: ReferenceFileDocument {
    static let readableContentTypes: [UTType] = [.transcribeProject, .transcript]
    static let writableContentTypes: [UTType] = [.transcribeProject]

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
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        // Saved as a project for the first time, the existing file is that transcript; asking it for children throws.
        let package = configuration.existingFile.flatMap { $0.isDirectory ? $0 : nil }
        let existing = package?.fileWrappers?["Transcripts"]?.fileWrappers ?? [:]
        let written = written.withLock { $0 }, made = Date.now
        var files: [String: FileWrapper] = [:]
        var now: [UUID: (revision: Int, made: Date)] = [:]
        for (id, transcript) in snapshot.transcripts {
            let name = "\(id.uuidString).transcript"
            let revision = snapshot.revisions[id] ?? 0
            if let old = existing[name], let last = written[id], last.revision == revision,
                let date = old.fileAttributes[FileAttributeKey.modificationDate.rawValue] as? Date, date >= last.made
            {
                // Left as it is: it has its name, and naming it again reads the folders that hold it, which an earlier
                // save may be letting go of on another thread.
                files[name] = old
                now[id] = last
            } else {
                let file = FileWrapper(regularFileWithContents: try encoder.encode(transcript))
                file.preferredFilename = name
                files[name] = file
                now[id] = (revision, made)
            }
        }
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
            guard project.transcripts[id] != nil else { return }
            body(&project.transcripts[id]!)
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
    /// change leaves it, or nil when it changes nothing; a dry run only returns it.
    @MainActor
    @discardableResult
    func apply(
        _ change: Change, to id: UUID, by actor: Actor, dryRun: Bool = false, undoManager: UndoManager?
    ) throws -> InterviewState? {
        guard let before = state(of: id) else { throw Refusal(message: "The interview is not in the project any more.") }
        var after = before
        try after.apply(change)
        guard after != before else { return nil }
        guard !dryRun else { return after }
        // Typing in one paragraph adds to one step, until the caret moves or something else changes.
        var typing: Int?
        if case .text(let paragraphs) = change, actor == .user, paragraphs.count == 1 { typing = paragraphs[0].words.lowerBound }
        store(after)
        edits.record(
            Edits.Entry(name: change.name(by: actor), actor: actor, date: .now, before: before, after: after, typing: typing),
            of: id, from: actor == .agent ? .agent : .window)
        markEdited(undoManager)
        return after
    }

    /// Takes back the interview's newest change, or does again the one last taken back. Returns it.
    @MainActor
    @discardableResult
    func undo(_ id: UUID, redo: Bool = false, undoManager: UndoManager?) -> Edits.Entry? {
        guard let entry = redo ? edits.takeRedo(id) : edits.takeUndo(id), let now = state(of: id) else { return nil }
        store(redo ? now.undoing(entry.after, entry.before) : now.undoing(entry.before, entry.after))
        if redo { edits.redid(entry, of: id) } else { edits.undid(entry, of: id) }
        markEdited(undoManager)
        return entry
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
                transcript.matches.append(match)
            }
            transcript.judgedTerms += terms.filter { !transcript.judgedTerms.contains($0) }
            transcript.acceptClearMatches()
        }
        markEdited(undoManager)
    }
}

extension Transcript {
    /// Accepts pending dictionary matches the judge is sure of: respellings and margins above `Judge.auto`, where the
    /// recognized words are still as recognized. Names are only suggested.
    mutating func acceptClearMatches() {
        for i in matches.indices
        where matches[i].source == .dictionary && matches[i].state == .pending
            && (matches[i].margin ?? .infinity) > Judge.auto
        {
            if accept(match: i) { matches[i].state = .accepted }
        }
    }

    /// Replaces the recognized words of a match with its text in their paragraph, if they are unchanged there.
    /// Returns whether it did.
    @discardableResult
    mutating func accept(match i: Int) -> Bool {
        let match = matches[i]
        guard let paragraph = paragraphs.first(where: { $0.words.contains(match.words.lowerBound) }),
            paragraph.words.contains(match.words.upperBound - 1)
        else { return false }
        let tokens = tokens(of: paragraph)
        guard let first = tokens.firstIndex(where: { !$0.changed && $0.recognized.lowerBound == match.words.lowerBound }),
            first + match.words.count <= tokens.count,
            tokens[first..<first + match.words.count].enumerated().allSatisfy({
                !$1.changed && $1.recognized.lowerBound == match.words.lowerBound + $0
            })
        else { return false }
        var words = tokens.map(\.word.text)
        words.replaceSubrange(first..<first + match.words.count, with: [match.text])
        let text = words.joined(separator: " ")
        edits.removeAll { $0.words == paragraph.words }
        edits.append(Edit(words: paragraph.words, text: text))
        return true
    }
}
