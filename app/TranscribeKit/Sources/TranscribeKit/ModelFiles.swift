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
        directory = URL.applicationSupportDirectory.appending(path: "Rigo/\(name)/\(commit)/")
        self.files = files
    }

    /// Parakeet Ultra, the speech model: Moondream's further training of NVIDIA Parakeet TDT 0.6B v3 (CC BY 4.0), in
    /// FluidInference's Core ML conversion, which has v3's files and runs as v3 does. Its compiled models, which load
    /// as they are, and its vocabulary.
    static let parakeet = ModelFiles(
        name: "Parakeet", repository: "FluidInference/parakeet-ultra-coreml",
        commit: "95eaa59a39d4394f047a4dc5cce480388a60d1b6",
        files: [
            ("Decoder.mlmodelc/analytics/coremldata.bin", 243), ("Decoder.mlmodelc/coremldata.bin", 560),
            ("Decoder.mlmodelc/model.mil", 13110), ("Decoder.mlmodelc/weights/weight.bin", 23_604_992),
            ("Encoder.mlmodelc/analytics/coremldata.bin", 243), ("Encoder.mlmodelc/coremldata.bin", 514),
            ("Encoder.mlmodelc/model.mil", 1_002_653), ("Encoder.mlmodelc/weights/weight.bin", 594_211_328),
            ("JointDecisionv3.mlmodelc/analytics/coremldata.bin", 243), ("JointDecisionv3.mlmodelc/coremldata.bin", 592),
            ("JointDecisionv3.mlmodelc/model.mil", 11777), ("JointDecisionv3.mlmodelc/weights/weight.bin", 12_642_764),
            ("Preprocessor.mlmodelc/analytics/coremldata.bin", 243), ("Preprocessor.mlmodelc/coremldata.bin", 486),
            ("Preprocessor.mlmodelc/metadata.json", 2841), ("Preprocessor.mlmodelc/model.mil", 28181),
            ("Preprocessor.mlmodelc/weights/weight.bin", 491_072), ("parakeet_vocab.json", 151_122),
        ])

    /// Cohere Transcribe 2, the speech model for the 14 languages it knows (`Engine`): our Core ML conversion of its
    /// encoder with the word timestamp heads (`tools/cohere-coreml`), the decoder's weights, the configuration and the
    /// tokenizer, from Cohere's model (Apache 2.0). The 2B with more than 8 GB of memory, Nano with less; each is a
    /// folder of the files.
    static let cohere2 = ModelFiles(
        name: "Cohere Transcribe 2", repository: cohere2Repository, commit: cohere2Commit, files: cohere2Files("2b"))
    static let cohere2Nano = ModelFiles(
        name: "Cohere Transcribe 2 Nano", repository: cohere2Repository, commit: cohere2Commit,
        files: cohere2Files("nano"))
    static var speech: (files: ModelFiles, folder: String) {
        ProcessInfo.processInfo.physicalMemory > 8 << 30 ? (cohere2, "2b") : (cohere2Nano, "nano")
    }

    /// Whisper base's spoken language detection (`SpokenLanguage`), from OpenAI's model (MIT): our Core ML conversion
    /// (`tools/whisper-lid-coreml`, `--compress`), its features in fp32 and the rest in 8-bit palettes.
    static let language = ModelFiles(
        name: "Language", repository: "j-m-h/whisper-base-language-coreml",
        commit: "530714bfca146ceda303c47b01b22431fedc5c47",
        files: [
            ("whisper-base-features.mlmodelc/analytics/coremldata.bin", 243),
            ("whisper-base-features.mlmodelc/coremldata.bin", 151),
            ("whisper-base-features.mlmodelc/model.mil", 6_801),
            ("whisper-base-features.mlmodelc/weights/weight.bin", 707_712),
            ("whisper-base-language.mlmodelc/analytics/coremldata.bin", 243),
            ("whisper-base-language.mlmodelc/coremldata.bin", 477),
            ("whisper-base-language.mlmodelc/model.mil", 156_432),
            ("whisper-base-language.mlmodelc/weights/weight.bin", 42_072_326),
        ])

    /// mmBERT-small for the cleanup (`Tagger`): the weights the tagger was trained from, as the Hub's safetensors
    /// conversion stores them (a pull request's commit; the repository's own file is a PyTorch pickle).
    static let cleanup = ModelFiles(
        name: "Cleanup", repository: "jhu-clsp/mmBERT-small", commit: "49ff50dae52fc168e356bbad2c3e1e17f48d2471",
        files: [("tokenizer.json", 17_525_329), ("model.safetensors", 563_604_304)])

    /// Gemma 4 E4B for the smoothing (`Gemma`): Google's instruction-tuned model (Apache 2.0), in mlx-community's
    /// 4-bit MLX conversion.
    static let gemma = ModelFiles(
        name: "Smoothing", repository: "mlx-community/gemma-4-e4b-it-4bit",
        commit: "475b9088d29754a3379866cf5aeb6b41acd313c2",
        files: [("config.json", 6628), ("tokenizer.json", 32_169_626), ("model.safetensors", 5_146_800_534)])

    var areDownloaded: Bool {
        files.allSatisfy { isComplete(directory.appending(path: $0.0), size: $0.1) }
    }

    /// Whether a file is there with its size; one cut short on the disk since is downloaded again.
    private func isComplete(_ file: URL, size: Int) -> Bool {
        (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) == size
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
            if !isComplete(file, size: size) {
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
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
