import AVFoundation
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
}

extension Interview {
    /// Projects saved before interviews had a dictionary have none.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        added = try container.decode(Date.self, forKey: .added)
        queued = try container.decodeIfPresent(Recording.self, forKey: .queued)
        dictionary = try container.decodeIfPresent([String].self, forKey: .dictionary) ?? []
    }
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
    /// Whether dictionary terms the judge is sure of replace the recognized words without asking.
    var appliesClearMatches = true
    /// Counts the changes of each transcript, so saving writes only the transcripts that changed.
    var revisions: [UUID: Int] = [:]

    /// What `Project.json` holds; the transcripts are files of their own.
    struct Index: Codable {
        var interviews: [Interview]
        var appliesClearMatches: Bool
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
            let id = UUID()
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
        self.init(interviews: read.interviews, transcripts: transcripts, appliesClearMatches: read.appliesClearMatches)
    }

    /// A project's package: its index, the transcripts' files, and a README.
    static func package(of project: Project, transcripts: [String: FileWrapper]) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let index = Index(interviews: project.interviews, appliesClearMatches: project.appliesClearMatches)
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

        - `Project.json`: the interviews and their dictionaries.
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
    /// The target of the undo entries that only mark the document as edited, so clearing them clears nothing else.
    private let editMarker = EditMarker()
    private final class EditMarker: Sendable {}
    /// The revision of each transcript file last written, to reuse unchanged files when saving.
    private let written = Mutex<[UUID: Int]>([:])

    var project: Project { storage.withLock { $0 } }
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
        let written = written.withLock { $0 }
        var files: [String: FileWrapper] = [:]
        var now: [UUID: Int] = [:]
        for (id, transcript) in snapshot.transcripts {
            let name = "\(id.uuidString).transcript"
            let revision = snapshot.revisions[id] ?? 0
            if let old = existing[name], written[id] == revision {
                // Left as it is: it has its name, and naming it again reads the folders that hold it, which an earlier
                // save may be letting go of on another thread.
                files[name] = old
            } else {
                let file = FileWrapper(regularFileWithContents: try encoder.encode(transcript))
                file.preferredFilename = name
                files[name] = file
            }
            now[id] = revision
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

    /// Marks the document as edited by a change that is not undone on its own. Registering with the undo manager
    /// marks it; the entry is cleared on the next turn of the run loop.
    @MainActor
    private func markEdited(_ undoManager: UndoManager?) {
        let marker = editMarker
        undoManager?.registerUndo(withTarget: marker) { _ in }
        DispatchQueue.main.async { undoManager?.removeAllActions(withTarget: marker) }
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

    /// Stores a finished transcription. Clear dictionary matches replace their words right away when the project
    /// allows it.
    @MainActor
    func finish(_ id: UUID, with transcript: Transcript, undoManager: UndoManager?) {
        var transcript = transcript
        // Terms removed during the transcription are left out.
        let dictionary = dictionary(of: id)
        transcript.matches.removeAll { $0.source == .dictionary && !dictionary.contains($0.term) }
        transcript.judgedTerms.removeAll { !dictionary.contains($0) }
        if project.appliesClearMatches { transcript.acceptClearMatches() }
        if transcript.speakerColors.isEmpty { transcript.speakerColors = Palette.colors(for: transcript.speakerCount) }
        change { project in
            guard let i = project.interviews.firstIndex(where: { $0.id == id }) else { return }
            project.interviews[i].queued = nil
            project.transcripts[id] = transcript
            project.revisions[id, default: 0] += 1
        }
        markEdited(undoManager)
    }

    /// Removes an interview and its transcript. It cannot be undone: undo is kept per transcript, and switching away
    /// from one clears it, so the window asks first.
    @MainActor
    func remove(_ id: UUID, undoManager: UndoManager?) {
        change {
            $0.interviews.removeAll { $0.id == id }
            $0.transcripts[id] = nil
        }
        markEdited(undoManager)
    }

    @MainActor
    func rename(_ id: UUID, to title: String, undoManager: UndoManager?) {
        guard let old = project.interviews.first(where: { $0.id == id })?.title, old != title, !title.isEmpty else {
            return
        }
        change { project in
            if let i = project.interviews.firstIndex(where: { $0.id == id }) { project.interviews[i].title = title }
        }
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in
            $0.rename(id, to: old, undoManager: undoManager)
        }
        undoManager?.setActionName(String(localized: "Rename Interview"))
    }

    /// Stores the text of a paragraph, as a correction unless it is the recognized text, and the laughter tags
    /// removed from it and added to it. The text view has registered the undo for the typing, which also marks the
    /// document as edited.
    @MainActor
    func setText(
        _ text: String, of paragraph: Transcript.Paragraph, in id: UUID, removing removed: [Transcript.Laugh],
        adding added: [Transcript.Laugh]
    ) {
        changeTranscript(id) { transcript in
            // Corrections of paragraphs the words were in before a change of speakers go too.
            transcript.edits.removeAll { $0.words.overlaps(paragraph.words) }
            if text != transcript.words[paragraph.words].map(\.text).joined(separator: " ") {
                transcript.edits.append(Transcript.Edit(words: paragraph.words, text: text))
            }
            guard !removed.isEmpty || !added.isEmpty else { return }
            var laughs = transcript.laughs ?? []
            for laugh in removed {
                if let i = laughs.firstIndex(of: laugh) { laughs.remove(at: i) }
            }
            transcript.laughs = (laughs + added).sorted { $0.start < $1.start }
        }
    }

    /// Stores the laughter heard in a transcript from before laughter was listened for.
    @MainActor
    func setLaughs(_ laughs: [Transcript.Laugh], of id: UUID, undoManager: UndoManager?) {
        changeTranscript(id) { $0.laughs = laughs }
        markEdited(undoManager)
    }

    /// Changes a transcript's own data, as a change that can be undone. The text view registers changes of the
    /// text itself, laughter tags included, so undoing this keeps the text as it is.
    @MainActor
    func update(_ id: UUID, _ action: LocalizedStringResource, undoManager: UndoManager?, _ body: (inout Transcript) -> Void) {
        guard let old = project.transcripts[id] else { return }
        changeTranscript(id, body)
        registerRestore(id, to: old, String(localized: action), undoManager: undoManager)
    }

    @MainActor
    private func registerRestore(_ id: UUID, to old: Transcript, _ action: String, undoManager: UndoManager?) {
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] document in
            guard let current = document.project.transcripts[id] else { return }
            document.changeTranscript(id) {
                $0 = old
                $0.edits = current.edits
                $0.laughs = current.laughs
                // What a dictionary check found since stays.
                $0.judgedTerms = current.judgedTerms
                $0.matches += current.matches.filter { match in
                    !old.matches.contains { $0.words == match.words && $0.term == match.term }
                }
            }
            document.registerRestore(id, to: current, action, undoManager: undoManager)
        }
        undoManager?.setActionName(action)
    }

    /// Replaces a stale bookmark; it is saved with the next change.
    @MainActor
    func refreshBookmark(_ bookmark: Data, of id: UUID) {
        change { $0.transcripts[id]?.recordingBookmark = bookmark }
    }

    func dictionary(of id: UUID) -> [String] {
        project.interviews.first { $0.id == id }?.dictionary ?? []
    }

    /// Changes an interview's dictionary, as a change that can be undone. A removed term's pending suggestions go,
    /// and its matches are forgotten, so adding it again checks the recording again.
    @MainActor
    func setDictionary(_ terms: [String], of id: UUID, undoManager: UndoManager?) {
        let old = dictionary(of: id)
        guard terms != old else { return }
        let removed = Set(old).subtracting(terms)
        change { project in
            guard let i = project.interviews.firstIndex(where: { $0.id == id }) else { return }
            project.interviews[i].dictionary = terms
            guard !removed.isEmpty, project.transcripts[id] != nil else { return }
            project.transcripts[id]!.matches.removeAll {
                $0.source == .dictionary && $0.state == .pending && removed.contains($0.term)
            }
            project.transcripts[id]!.judgedTerms.removeAll { removed.contains($0) }
            project.revisions[id, default: 0] += 1
        }
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in
            $0.setDictionary(old, of: id, undoManager: undoManager)
        }
        undoManager?.setActionName(String(localized: "Change Dictionary"))
    }

    /// Stores what the judge found for terms added after the transcription. Words that already have a match keep
    /// it; clear matches replace their words right away when the project allows it.
    @MainActor
    func addMatches(_ matches: [Transcript.Match], checked terms: [String], to id: UUID, undoManager: UndoManager?) {
        let applies = project.appliesClearMatches
        // Terms removed while they were checked are left out.
        let terms = terms.filter(dictionary(of: id).contains)
        let matches = matches.filter { terms.contains($0.term) }
        changeTranscript(id) { transcript in
            for match in matches where !transcript.matches.contains(where: { $0.words.overlaps(match.words) }) {
                transcript.matches.append(match)
            }
            transcript.judgedTerms += terms.filter { !transcript.judgedTerms.contains($0) }
            if applies { transcript.acceptClearMatches() }
        }
        markEdited(undoManager)
    }

    @MainActor
    func setAppliesClearMatches(_ applies: Bool, undoManager: UndoManager?) {
        change { $0.appliesClearMatches = applies }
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
