import AVFoundation
import SwiftUI
import TranscribeKit

/// A document window: the transcript, or while there is none, choosing a recording and transcribing it.
struct DocumentView: View {
    @ObservedObject var document: TranscriptDocument
    let fileURL: URL?
    @Environment(\.undoManager) private var undoManager
    @State private var recording: URL?
    @State private var stage = Pipeline.Stage.preparing
    @State private var job: Task<Void, Never>?
    @State private var cancelling = false
    @State private var choosing = false
    @State private var problem: Problem?

    var body: some View {
        Group {
            if let transcript = document.transcript {
                TranscriptView(transcript: transcript)
                    .background(DocumentNamer(name: (transcript.recording as NSString).deletingPathExtension))
            } else if let recording {
                ProgressPane(recording: recording.lastPathComponent, stage: stage, cancelling: cancelling) {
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
        guard (try? AVAudioFile(forReading: url)) != nil else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            problem = Problem(
                title: "“\(url.lastPathComponent)” can’t be transcribed",
                message: "Choose an audio or video file that macOS can play, such as M4A, MP3, WAV or MP4.")
            return
        }
        recording = url
        stage = .preparing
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
                let transcript = try await Pipeline.transcribe(url) { reported.yield($0) }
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

struct EmptyPane: View {
    let choose: () -> Void
    let drop: (URL) -> Void
    @State private var targeted = false

    var body: some View {
        ContentUnavailableView {
            Label("No Recording", systemImage: "waveform")
        } description: {
            Text("Drop an audio or video file here or choose one. It is transcribed on this Mac and never uploaded.")
        } actions: {
            Button("Choose Recording…", action: choose)
                .keyboardShortcut(.defaultAction)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))
                    .padding(12)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            drop(url)
            return true
        } isTargeted: { targeted = $0 }
    }
}

struct ProgressPane: View {
    let recording: String
    let stage: Pipeline.Stage
    let cancelling: Bool
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Text(recording)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
            VStack(alignment: .leading, spacing: 6) {
                switch stage {
                case .preparing:
                    ProgressView("Preparing…")
                case .downloading(let fraction):
                    ProgressView("Downloading the speech models…", value: fraction)
                case .transcribing(let fraction):
                    ProgressView("Transcribing…", value: fraction)
                case .findingSpeakers:
                    ProgressView("Finding speakers…")
                }
                // Always laid out, so the pane keeps its height from stage to stage.
                Text("This happens once. The models take about 1 GB.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .opacity(stage.isDownloading ? 1 : 0)
                    .accessibilityHidden(!stage.isDownloading)
            }
            .progressViewStyle(.linear)
            .frame(width: 320)
            Button(cancelling ? "Cancelling…" : "Cancel", role: .cancel, action: cancel)
                .keyboardShortcut(.cancelAction)
                .disabled(cancelling)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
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

extension Pipeline.Stage {
    var isDownloading: Bool {
        if case .downloading = self { true } else { false }
    }
}
