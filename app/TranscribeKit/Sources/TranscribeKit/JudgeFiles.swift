import CryptoKit
import Foundation
import Synchronization

enum JudgeFiles {
    static let commit = "73175eb7aeb0d82f1e2a6b53b3aabc10a90bcd0b"
    static let source = URL(string: "https://huggingface.co/moondream/parakeet-ultra/resolve/\(commit)/model.safetensors")!
    static let tokenizerSource = URL(
        string: "https://huggingface.co/mlx-community/parakeet-tdt-0.6b-v3/resolve/ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15/tokenizer.model")!
    static let directory = URL.applicationSupportDirectory.appending(path: "Rigo/Judge/\(commit)/")
    static let weights = directory.appending(path: "judge.safetensors")
    static let tokenizer = directory.appending(path: "tokenizer.model")
    static let tokenizerSHA256 = "eacec2b0a77f336d4a2ca4a25a7047575d3c2b74de47e997f4c205126ed3135e"
    static let sources: [String: [String]] = {
        let lstm = "decoder.prediction.dec_rnn.lstm."
        return [
            "decoder.prediction.embed.weight": ["decoder.embedding.weight"],
            lstm + "0.Wx": ["decoder.lstm.weight_ih_l0"], lstm + "0.Wh": ["decoder.lstm.weight_hh_l0"],
            lstm + "0.bias": ["decoder.lstm.bias_ih_l0", "decoder.lstm.bias_hh_l0"],
            lstm + "1.Wx": ["decoder.lstm.weight_ih_l1"], lstm + "1.Wh": ["decoder.lstm.weight_hh_l1"],
            lstm + "1.bias": ["decoder.lstm.bias_ih_l1", "decoder.lstm.bias_hh_l1"],
            "joint.enc.weight": ["encoder_projector.weight"], "joint.enc.bias": ["encoder_projector.bias"],
            "joint.pred.weight": ["decoder.decoder_projector.weight"],
            "joint.pred.bias": ["decoder.decoder_projector.bias"],
            "joint.joint_net.2.weight": ["joint.head.weight"], "joint.joint_net.2.bias": ["joint.head.bias"],
        ]
    }()

    static var areDownloaded: Bool {
        [weights, tokenizer].allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        progress(0)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: tokenizer.path) {
            let url = tokenizerSource
            let (data, response) = try await URLSession.shared.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw JudgeError.download(url, status: status) }
            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == tokenizerSHA256 else {
                throw JudgeError.badFile(url)
            }
            try data.write(to: tokenizer, options: .atomic)
        }
        if !FileManager.default.fileExists(atPath: weights.path) {
            try await downloadWeights(progress: progress)
        }
    }

    private static func downloadWeights(progress: @escaping @Sendable (Double) -> Void) async throws {
        let length = try await bytes(0..<8, of: source)
        let headerLength = Int(length.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) })
        let header = try await SafeTensors(length + bytes(8..<8 + headerLength, of: source), url: source)
        let shapes = Dictionary(uniqueKeysWithValues: sources.flatMap { name, parts in
            parts.map { ($0, JudgeModel.tensors[name]!) }
        })
        try header.check(shapes, dtypes: ["F16": 2, "F32": 4])
        var runs: [(bytes: Range<Int>, names: [String])] = []
        for name in shapes.keys.sorted(by: { header.range(of: $0).lowerBound < header.range(of: $1).lowerBound }) {
            let range = header.range(of: name)
            if let last = runs.last, last.bytes.upperBound == range.lowerBound {
                runs[runs.count - 1] = (last.bytes.lowerBound..<range.upperBound, last.names + [name])
            } else {
                runs.append((range, [name]))
            }
        }
        let total = runs.map(\.bytes.count).reduce(0, +)
        var done = 0
        var values: [String: [Float]] = [:]
        for run in runs {
            let base = done
            let data = try await bytes(run.bytes, of: source) { progress(Double(base + $0) / Double(total)) }
            for name in run.names {
                let range = header.range(of: name)
                let tensor = data[range.lowerBound - run.bytes.lowerBound + data.startIndex..<range.upperBound
                    - run.bytes.lowerBound + data.startIndex]
                values[name] = header.tensors[name]!.dtype == "F16"
                    ? halves(tensor) : copied(tensor, as: Float.self)
            }
            done += run.bytes.count
        }
        var data = Data()
        var tensors: [String: SafeTensors.Tensor] = [:]
        for (name, shape) in JudgeModel.tensors.sorted(by: { $0.key < $1.key }) {
            let parts = sources[name]!.map { values[$0]! }
            let sum = parts.dropFirst().reduce(parts[0]) { zip($0, $1).map(+) }
            tensors[name] = SafeTensors.Tensor(dtype: "F32", shape: shape, offsets: [data.count, data.count + 4 * sum.count])
            data += sum.withUnsafeBytes { Data($0) }
        }
        try SafeTensors.file(tensors, data: data).write(to: weights, options: .atomic)
    }

    private static func halves(_ bytes: Data) -> [Float] {
        #if arch(arm64)
        copied(bytes, as: Float16.self).map { Float($0) }
        #else
        fatalError("Float16 needs Apple Silicon")
        #endif
    }

    private static func copied<T>(_ bytes: Data, as type: T.Type) -> [T] {
        let count = bytes.count / MemoryLayout<T>.size
        return [T](unsafeUninitializedCapacity: count) { buffer, initialized in
            _ = bytes.copyBytes(to: buffer)
            initialized = count
        }
    }

    static func bytes(_ range: Range<Int>, of url: URL, received: @escaping @Sendable (Int) -> Void = { _ in })
        async throws -> Data
    {
        var request = URLRequest(url: url)
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        let task = URLSession.shared.dataTask(with: request)
        let receiver = Receiver(received: received)
        task.delegate = receiver
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { receiver.start(task, continuation: $0) }
        } onCancel: {
            task.cancel()
        }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 206, data.count == range.count else { throw JudgeError.download(url, status: status) }
        return data
    }

    private final class Receiver: NSObject, URLSessionDataDelegate, Sendable {
        private let received: @Sendable (Int) -> Void
        private let state = Mutex<
            (data: Data, waiting: CheckedContinuation<Data, any Error>?, result: Result<Data, any Error>?)
        >((Data(), nil, nil))

        init(received: @escaping @Sendable (Int) -> Void) {
            self.received = received
        }

        func start(_ task: URLSessionTask, continuation: CheckedContinuation<Data, any Error>) {
            let result = state.withLock { state in
                if state.result == nil { state.waiting = continuation }
                return state.result
            }
            if let result { continuation.resume(with: result) } else { task.resume() }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            received(state.withLock { state in
                state.data.append(data)
                return state.data.count
            })
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (waiting, result) = state.withLock { state in
                let result: Result<Data, any Error> = error.map { .failure($0) } ?? .success(state.data)
                if state.waiting == nil { state.result = result }
                return (state.waiting, result)
            }
            waiting?.resume(with: result)
        }
    }

    static func load() throws -> (model: JudgeModel, tokenizer: SentencePiece) {
        let loaded = (try JudgeModel(weights: weights), try SentencePiece(model: tokenizer))
        try Task.checkCancellation()
        return loaded
    }
}

struct SafeTensors {
    struct Tensor: Codable {
        let dtype: String
        let shape: [Int]
        let offsets: [Int]

        enum CodingKeys: String, CodingKey {
            case dtype, shape
            case offsets = "data_offsets"
        }
    }

    let tensors: [String: Tensor]
    let dataStart: Int
    private let url: URL

    init(_ start: Data, url: URL) throws {
        self.url = url
        guard start.count >= 8 else { throw JudgeError.badFile(url) }
        let length = Int(start.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) })
        guard start.count >= 8 + length else { throw JudgeError.badFile(url) }
        tensors = try JSONDecoder().decode([String: Tensor].self, from: start[8..<8 + length])
        dataStart = 8 + length
    }

    func check(_ shapes: [String: [Int]], dtypes: [String: Int] = ["F32": 4]) throws {
        for (name, shape) in shapes {
            guard let tensor = tensors[name], let size = dtypes[tensor.dtype], tensor.shape == shape,
                tensor.offsets.count == 2, tensor.offsets[0] >= 0,
                tensor.offsets[1] - tensor.offsets[0] == size * shape.reduce(1, *)
            else { throw JudgeError.badFile(url) }
        }
    }

    func range(of name: String) -> Range<Int> {
        let offsets = tensors[name]!.offsets
        return dataStart + offsets[0]..<dataStart + offsets[1]
    }

    static func file(_ tensors: [String: Tensor], data: Data) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var header = try encoder.encode(tensors)
        header += Data(repeating: UInt8(ascii: " "), count: (8 - header.count % 8) % 8)
        var length = UInt64(header.count).littleEndian
        return Data(bytes: &length, count: 8) + header + data
    }
}
