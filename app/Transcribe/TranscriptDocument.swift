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

    /// Sets the transcript as a change that can be undone, which also marks the document as edited.
    @MainActor
    func setTranscript(_ new: Transcript?, undoManager: UndoManager?) {
        let old = transcript
        transcript = new
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] in $0.setTranscript(old, undoManager: undoManager) }
        undoManager?.setActionName("Transcription")
    }
}

struct NothingToSave: LocalizedError {
    var errorDescription: String? { "There is nothing to save yet." }
    var recoverySuggestion: String? { "Choose a recording to transcribe first." }
}
