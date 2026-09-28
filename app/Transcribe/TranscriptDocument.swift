import SwiftUI
import Synchronization
import TranscribeKit
import UniformTypeIdentifiers

extension UTType {
    static let transcript = UTType(exportedAs: "io.github.janishahn.transcribe.transcript")
}

/// A transcript file: the transcript of one recording as JSON. The recording itself stays where it is. A new document
/// has no transcript until a recording is transcribed in its window.
final class TranscriptDocument: ReferenceFileDocument {
    static let readableContentTypes: [UTType] = [.transcript]

    /// SwiftUI reads and saves documents on other threads than the main one.
    private let storage: Mutex<Transcript?>

    private(set) var transcript: Transcript? {
        get { storage.withLock { $0 } }
        set {
            objectWillChange.send()
            storage.withLock { $0 = newValue }
        }
    }

    init() {
        storage = Mutex(nil)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        storage = Mutex(try JSONDecoder().decode(Transcript.self, from: data))
    }

    func snapshot(contentType: UTType) throws -> Transcript {
        guard let transcript else { throw NothingToSave() }
        return transcript
    }

    func fileWrapper(snapshot: Transcript, configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return FileWrapper(regularFileWithContents: try encoder.encode(snapshot))
    }

    /// Sets a new transcript. Registering it with the undo manager marks the document as edited; the entry is
    /// cleared on the next turn of the run loop, because undoing the transcription under the text view's own
    /// typing entries would leave them pointing at a text view that no longer exists.
    @MainActor
    func setTranscript(_ new: Transcript, undoManager: UndoManager?) {
        transcript = new
        undoManager?.registerUndo(withTarget: self) { _ in }
        DispatchQueue.main.async { undoManager?.removeAllActions(withTarget: self) }
    }

    /// Stores the text of a paragraph, as a correction unless it is the recognized text. The text view has
    /// registered the undo for the typing, which also marks the document as edited.
    @MainActor
    func setText(_ text: String, of paragraph: Transcript.Paragraph) {
        guard var new = transcript else { return }
        new.edits.removeAll { $0.words == paragraph.words }
        if text != new.words[paragraph.words].map(\.text).joined(separator: " ") {
            new.edits.append(Transcript.Edit(words: paragraph.words, text: text))
        }
        transcript = new
    }

    /// Sets the speakers' names as a change that can be undone. The text view registers the change of the labels.
    @MainActor
    func setSpeakerNames(_ names: [String?], undoManager: UndoManager?) {
        guard var new = transcript else { return }
        let old = new.speakerNames
        new.speakerNames = names
        transcript = new
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in
            $0.setSpeakerNames(old, undoManager: undoManager)
        }
    }

    /// Points the transcript at a recording the user located, as a change that can be undone.
    @MainActor
    func setRecording(_ name: String, bookmark: Data?, undoManager: UndoManager?) {
        guard var new = transcript else { return }
        let oldName = new.recording, oldBookmark = new.recordingBookmark
        new.recording = name
        new.recordingBookmark = bookmark
        transcript = new
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in
            $0.setRecording(oldName, bookmark: oldBookmark, undoManager: undoManager)
        }
        undoManager?.setActionName("Locate Recording")
    }

    /// Replaces a stale bookmark; it is saved with the next change.
    @MainActor
    func refreshBookmark(_ bookmark: Data) {
        transcript?.recordingBookmark = bookmark
    }
}

struct NothingToSave: LocalizedError {
    var errorDescription: String? { "There is nothing to save yet." }
    var recoverySuggestion: String? { "Choose a recording to transcribe first." }
}
