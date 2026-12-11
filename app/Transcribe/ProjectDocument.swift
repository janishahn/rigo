import AVFoundation
import SwiftUI
import Synchronization
import TranscribeKit
import UniformTypeIdentifiers

extension UTType {
    static let rigoProject = UTType(exportedAs: "io.github.janishahn.rigo.project")
    static let transcribeProject = UTType(exportedAs: "io.github.janishahn.transcribe.project")
    static let transcript = UTType(exportedAs: "io.github.janishahn.transcribe.transcript")
}

extension Recording {
    init?(reading url: URL) {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        self.init(
            name: url.lastPathComponent, bookmark: try? url.bookmarkData(),
            duration: Double(file.length) / file.processingFormat.sampleRate)
    }
}

final class ProjectDocument: ReferenceFileDocument {
    static let readableContentTypes: [UTType] = [.rigoProject, .transcribeProject, .transcript]
    static let writableContentTypes: [UTType] = [.rigoProject]

    private let storage: Mutex<Project>
    private let written = Mutex<[UUID: (revision: Int, made: Date)]>([:])

    var project: Project { storage.withLock { $0 } }
    let edits = Edits()
    private let recordingsToAdd: Mutex<[URL]>

    init(adding recordings: [URL] = []) {
        storage = Mutex(Project())
        recordingsToAdd = Mutex(recordings)
    }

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
        if configuration.contentType == .transcript {
            throw CocoaError(.fileWriteUnknown, userInfo: [
                NSLocalizedRecoverySuggestionErrorKey: String(localized: "Choose File > Save As… to save it as a project.")
            ])
        }
        let package = configuration.existingFile.flatMap { $0.isDirectory ? $0 : nil }
        let existing = package?.fileWrappers?["Transcripts"]?.fileWrappers ?? [:]
        let (files, now) = try Project.transcriptFiles(of: snapshot, existing: existing, written: written.withLock { $0 }, made: .now)
        self.written.withLock { $0 = now }
        return try Project.package(of: snapshot, transcripts: files)
    }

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

    @MainActor
    private func markEdited(_ undoManager: UndoManager?) {
        NSDocumentController.shared.documents.first { $0.undoManager === undoManager }?.updateChangeCount(.changeDone)
    }

    @MainActor
    func addPlayed(_ played: [Range<TimeInterval>], to id: UUID, undoManager: UndoManager?) -> Bool {
        guard let document = NSDocumentController.shared.documents.first(where: { $0.undoManager === undoManager })
        else { return false }
        guard document.fileType != UTType.transcript.identifier else { return true }
        change { project in
            guard let i = project.interviews.firstIndex(where: { $0.id == id }) else { return }
            project.interviews[i].played = project.interviews[i].played.adding(played)
        }
        document.updateChangeCount(.changeDone)
        return true
    }

    @MainActor
    func add(_ recording: Recording, undoManager: UndoManager?) -> UUID {
        let interview = Interview(
            id: UUID(), title: (recording.name as NSString).deletingPathExtension, added: .now, queued: recording)
        change { $0.interviews.insert(interview, at: 0) }
        markEdited(undoManager)
        return interview.id
    }

    @MainActor
    func relocate(_ id: UUID, to recording: Recording, undoManager: UndoManager?) {
        change { project in
            guard let i = project.interviews.firstIndex(where: { $0.id == id && $0.queued != nil }) else { return }
            project.interviews[i].queued = recording
        }
        markEdited(undoManager)
    }

    @MainActor
    func finish(_ id: UUID, with transcript: Transcript, undoManager: UndoManager?) {
        var transcript = transcript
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

    @MainActor
    func remove(_ id: UUID, undoManager: UndoManager?) {
        change {
            $0.interviews.removeAll { $0.id == id }
            $0.transcripts[id] = nil
        }
        edits.forget(id)
        markEdited(undoManager)
    }

    @MainActor
    func setLaughs(_ laughs: [Transcript.Laugh], of id: UUID, undoManager: UndoManager?) {
        edits.closeTyping(id)
        changeTranscript(id) { $0.laughs = (($0.laughs ?? []) + laughs).sorted { $0.start < $1.start } }
        markEdited(undoManager)
    }

    @MainActor
    func setSmoothing(_ smoothing: Transcript.Smoothing, of id: UUID, undoManager: UndoManager?) {
        edits.closeTyping(id)
        changeTranscript(id) { $0.add(smoothing: smoothing) }
        markEdited(undoManager)
    }

    @MainActor
    func refreshBookmark(_ bookmark: Data, of id: UUID) {
        change { $0.transcripts[id]?.recordingBookmark = bookmark }
    }

    func dictionary(of id: UUID) -> [String] {
        project.interviews.first { $0.id == id }?.dictionary ?? []
    }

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
        var typing: Int?
        if case .text(let paragraphs) = change, actor == .user, paragraphs.count == 1 { typing = paragraphs[0].words.lowerBound }
        store(after)
        edits.record(
            Edits.Entry(name: change.name(by: actor), actor: actor, date: .now, before: before, after: after, typing: typing),
            of: id, from: actor == .agent ? .agent : .window)
        markEdited(undoManager)
        return after
    }

    @MainActor
    @discardableResult
    func undo(_ id: UUID, redo: Bool = false, undoManager: UndoManager?) -> Edits.Entry? {
        guard let entry = redo ? edits.takeRedo(id) : edits.takeUndo(id), let now = state(of: id) else { return nil }
        store(redo ? now.undoing(entry.after, entry.before) : now.undoing(entry.before, entry.after))
        if redo { edits.redid(entry, of: id) } else { edits.undid(entry, of: id) }
        markEdited(undoManager)
        return entry
    }

    @MainActor
    func addMatches(_ matches: [Transcript.Match], checked terms: [String], to id: UUID, undoManager: UndoManager?) {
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
