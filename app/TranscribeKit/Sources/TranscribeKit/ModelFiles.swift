import Foundation
import Synchronization

/// A model's files on Hugging Face at a fixed commit, which the benchmark measured. They download with the other
/// models, the first time the model is used, into Application Support.
struct ModelFiles: Sendable {
    let name: String
    let source: URL
    let directory: URL
    /// Each file with its size in bytes, as Hugging Face lists it, so a cut-off download is never loaded.
    let files: [(String, Int)]

    init(name: String, repository: String, commit: String, files: [(String, Int)]) {
        self.name = name
        source = URL(string: "https://huggingface.co/\(repository)/resolve/\(commit)/")!
        directory = URL.applicationSupportDirectory.appending(path: "Transcribe/\(name)/\(commit)/")
        self.files = files
    }

    /// Cohere Transcribe (`Cohere`): speech-swift's 8-bit MLX conversion.
    static let cohere = ModelFiles(
        name: "Cohere", repository: "aufklarer/Cohere-Transcribe-2B-MLX-8bit",
        commit: "924ad09b5bc13619c16248d2c6b625b430e9e192",
        files: [
            ("config.json", 4906), ("tokenizer.model", 492_827), ("tokenizer_config.json", 48138),
            ("model.safetensors", 2_420_195_133),
        ])

    /// mmBERT-small for the cleanup (`Tagger`): the weights the tagger was trained from, as the Hub's safetensors
    /// conversion stores them (a pull request's commit; the repository's own file is a PyTorch pickle).
    static let cleanup = ModelFiles(
        name: "Cleanup", repository: "jhu-clsp/mmBERT-small", commit: "49ff50dae52fc168e356bbad2c3e1e17f48d2471",
        files: [("tokenizer.json", 17_525_329), ("model.safetensors", 563_604_304)])

    var areDownloaded: Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: directory.appending(path: $0.0).path) }
    }

    /// Downloads the files that are missing, reporting the fraction of their bytes done. A file is moved into place
    /// only when it is complete, so a download that stops starts that file again the next time.
    func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        progress(0)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let total = Double(files.map(\.1).reduce(0, +))
        var done = 0
        for (name, size) in files {
            let file = directory.appending(path: name)
            if !FileManager.default.fileExists(atPath: file.path) {
                let base = done
                try await download(source.appending(path: name), size: size, to: file) {
                    progress(Double(base + $0) / total)
                }
            }
            done += size
            progress(Double(done) / total)
        }
    }

    /// Downloads a file of `size` bytes to `destination`, reporting the bytes written so far.
    private func download(
        _ url: URL, size: Int, to destination: URL, written: @escaping @Sendable (Int) -> Void
    ) async throws {
        let task = URLSession.shared.downloadTask(with: url)
        let receiver = Receiver(name: name, destination: destination, size: size, written: written)
        task.delegate = receiver
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { receiver.start(task, continuation: $0) }
        } onCancel: {
            task.cancel()
        }
    }

    /// Moves a download task's file into place when it is complete and has its size, and resumes the download that
    /// waits for it when the task completes. A task cancelled before it starts completes at once, before anything
    /// waits.
    private final class Receiver: NSObject, URLSessionDownloadDelegate, Sendable {
        private let name: String
        private let destination: URL
        private let size: Int
        private let written: @Sendable (Int) -> Void
        private let state = Mutex<
            (moved: Result<Void, any Error>?, waiting: CheckedContinuation<Void, any Error>?, result: Result<Void, any Error>?)
        >((nil, nil, nil))

        init(name: String, destination: URL, size: Int, written: @escaping @Sendable (Int) -> Void) {
            self.name = name
            self.destination = destination
            self.size = size
            self.written = written
        }

        func start(_ task: URLSessionTask, continuation: CheckedContinuation<Void, any Error>) {
            let result = state.withLock { state in
                if state.result == nil { state.waiting = continuation }
                return state.result
            }
            if let result { continuation.resume(with: result) } else { task.resume() }
        }

        func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
        ) {
            written(Int(totalBytesWritten))
        }

        // The file is deleted when this returns, so it is moved here.
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            let length = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            let moved = Result<Void, any Error> {
                guard status == 200, length == size else {
                    throw ModelFilesError.download(name, downloadTask.originalRequest?.url ?? destination, status: status)
                }
                try FileManager.default.moveItem(at: location, to: destination)
            }
            state.withLock { $0.moved = moved }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (waiting, result) = state.withLock { state in
                let result = error.map { .failure($0) } ?? state.moved ?? .failure(URLError(.cannotCreateFile))
                if state.waiting == nil { state.result = result }
                return (state.waiting, result)
            }
            waiting?.resume(with: result)
        }
    }
}

enum ModelFilesError: LocalizedError {
    /// The server did not answer a download with the file asked for.
    case download(String, URL, status: Int)

    var errorDescription: String? {
        switch self {
        case .download(let name, let url, let status):
            "The \(name) model could not be downloaded: \(url.host() ?? "the server") answered with status \(status)."
        }
    }
}
