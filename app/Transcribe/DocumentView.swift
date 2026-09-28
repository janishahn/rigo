import AVFoundation
import SwiftUI
import TranscribeKit

/// A document window: the transcript, or while there is none, choosing a recording and transcribing it.
struct DocumentView: View {
    @ObservedObject var document: TranscriptDocument
    let fileURL: URL?
    @Environment(\.undoManager) private var undoManager
    @State private var recording: URL?
    @State private var duration: TimeInterval = 0
    @State private var levels: [Float]?
    @State private var stage = Pipeline.Stage.preparing
    @State private var job: Task<Void, Never>?
    @State private var cancelling = false
    @State private var choosing = false
    @State private var problem: Problem?

    var body: some View {
        Group {
            if let transcript = document.transcript {
                EditorView(document: document, fileURL: fileURL)
                    .id(ObjectIdentifier(document))
                    .background(DocumentNamer(name: (transcript.recording as NSString).deletingPathExtension))
            } else if let recording {
                ProgressPane(
                    recording: recording.lastPathComponent, duration: duration, levels: levels, stage: stage,
                    cancelling: cancelling
                ) {
                    cancelling = true
                    job?.cancel()
                }
            } else {
                EmptyPane(choose: { choosing = true }, drop: start)
            }
        }
        .frame(minWidth: 480, minHeight: 360)
        // Untitled, the window already has the recording's name; saved, it has the file's, and the subtitle names the
        // recording.
        .navigationSubtitle(fileURL == nil ? "" : document.transcript?.recording ?? "")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.audiovisualContent]) { result in
            if case .success(let url) = result { start(url) }
        }
        .focusedSceneValue(\.choosingRecording, document.transcript == nil && recording == nil ? $choosing : nil)
        .alert(
            problem?.title ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } }),
            presenting: problem, actions: { _ in }, message: { Text($0.message) }
        )
        .onDisappear { job?.cancel() }
    }

    func start(_ url: URL) {
        // A recording from the open panel is readable only inside its security scope; a dropped one always is.
        let scoped = url.startAccessingSecurityScopedResource()
        guard let file = try? AVAudioFile(forReading: url) else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            problem = Problem(
                title: "“\(url.lastPathComponent)” can’t be transcribed",
                message: "Choose an audio or video file that macOS can play, such as M4A, MP3, WAV or MP4.")
            return
        }
        // Made now, while the app may read the file, so the transcript can find its recording again later.
        let bookmark = try? url.bookmarkData(options: .withSecurityScope)
        recording = url
        duration = Double(file.length) / file.processingFormat.sampleRate
        levels = nil
        stage = .preparing
        Task {
            levels = try? await Task.detached(priority: .utility) { try Levels.load(url, count: 90) }.value
        }
        job = Task {
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                recording = nil
                job = nil
                cancelling = false
            }
            // The pipeline reports stages from its own threads; the stream keeps them in order.
            let (stages, reported) = AsyncStream.makeStream(of: Pipeline.Stage.self)
            Task {
                for await new in stages { stage = new }
            }
            defer { reported.finish() }
            do {
                var transcript = try await Pipeline.transcribe(url) { reported.yield($0) }
                transcript.recordingBookmark = bookmark
                if transcript.words.isEmpty {
                    problem = Problem(
                        title: "No speech found", message: "No speech was recognized in “\(url.lastPathComponent)”.")
                } else {
                    document.setTranscript(transcript, undoManager: undoManager)
                }
            } catch {
                // Cancelling can surface as FluidAudio's own errors.
                if !Task.isCancelled {
                    problem = Problem(
                        title: "“\(url.lastPathComponent)” couldn’t be transcribed", message: error.localizedDescription)
                }
            }
        }
    }
}

struct Problem {
    let title: String
    let message: String
}

/// Names an untitled document after its recording, so its window title and the save panel show that name
/// instead of "Untitled".
struct DocumentNamer: NSViewRepresentable {
    let name: String

    func makeNSView(context: Context) -> NamingView {
        let view = NamingView()
        view.name = name
        return view
    }

    func updateNSView(_ view: NamingView, context: Context) {
        view.name = name
        view.rename()
    }

    final class NamingView: NSView {
        var name = ""

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            rename()
        }

        func rename() {
            guard let window, let document = NSDocumentController.shared.document(for: window),
                document.fileURL == nil, document.displayName != name
            else { return }
            document.displayName = name
            document.windowControllers.forEach { $0.synchronizeWindowTitleWithDocumentName() }
        }
    }
}
