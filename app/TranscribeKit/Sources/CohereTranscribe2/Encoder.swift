import Accelerate
import CoreML
import Foundation

/// The encoder of one 35 s window on the Neural Engine: our Core ML conversion, one model or several chunks of blocks
/// run in order (each chunk gets `features`, `mel_mask` and the previous chunk's `x_out` as `x`, as its inputs name).
/// Core ML predicts from any thread; `encode` runs one window at a time.
final class Encoder: @unchecked Sendable {
    static let frames = 3500
    static let melBins = 128

    private let chunks: [MLModel]
    private let ctcScale: Float

    struct Output: Sendable {
        /// (frames / 8 rounded up, decoder width), already projected for the decoder.
        let memory: [Float16]
        let memoryFrames: Int
        /// The word timestamp head's logits, (1, memoryFrames, labels) fp16, divided by `ctcScale`; kept as Core ML
        /// returned it, as a copy would cost more than the alignment.
        let ctc: Logits
        let labels: Int
        let ctcScale: Float
        /// The word boundary head's logits, (frames, 2).
        let boundary: [Float16]

        /// Core ML's output array, which nothing writes to after the prediction.
        final class Logits: @unchecked Sendable {
            let array: MLMultiArray
            init(_ array: MLMultiArray) { self.array = array }
        }

        /// The word timestamp head's logits of the first `frames` frames, in float32 and unscaled.
        func ctcLogits(frames: Int) -> [Float] {
            var result = [Float](repeating: 0, count: frames * labels)
            let rowStride = ctc.array.strides[1].intValue
            ctc.array.withUnsafeBufferPointer(ofType: Float16.self) { source in
                result.withUnsafeMutableBufferPointer { destination in
                    var from = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: source.baseAddress), height: vImagePixelCount(frames),
                        width: vImagePixelCount(labels), rowBytes: rowStride * 2)
                    var to = vImage_Buffer(
                        data: destination.baseAddress, height: vImagePixelCount(frames),
                        width: vImagePixelCount(labels), rowBytes: labels * 4)
                    vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags))
                }
            }
            if ctcScale != 1 { vDSP.multiply(ctcScale, result, result: &result) }
            return result
        }
    }

    /// Loads the chunks in order. With `checkingPlacement`, checks that Core ML runs every operation of each on the
    /// Neural Engine: a chunk that is too large for it runs on the CPU, several times slower, without an error. The
    /// check builds a compute plan, which compiles a program of its own for the Neural Engine, as slow and as large on
    /// disk as the load's (12-15 s and 1 GB for a 2B chunk), so a chunk that passed is not checked again while its
    /// files, the OS build and the Mac model stay the same; the passes are kept in the user defaults.
    init(chunks urls: [URL], ctcScale: Float, checkingPlacement: Bool) async throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        var passed = UserDefaults.standard.dictionary(forKey: Self.placementKey) as? [String: String] ?? [:]
        var chunks: [MLModel] = []
        for url in urls {
            let identity = checkingPlacement ? try Self.identity(of: url) : ""
            if checkingPlacement, passed[url.path] != identity {
                let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration)
                guard case .program(let program) = plan.modelStructure, let main = program.functions["main"] else {
                    throw CohereTranscribe2Error.notAnMLProgram(url)
                }
                var elsewhere = 0
                for operation in main.block.operations {
                    guard let usage = plan.deviceUsage(for: operation) else { continue }
                    if case .neuralEngine = usage.preferred { continue }
                    elsewhere += 1
                }
                guard elsewhere == 0 else {
                    throw CohereTranscribe2Error.notOnNeuralEngine(url, operations: elsewhere)
                }
                passed[url.path] = identity
                UserDefaults.standard.set(passed, forKey: Self.placementKey)
            }
            chunks.append(try await MLModel.load(contentsOf: url, configuration: configuration))
        }
        self.chunks = chunks
        self.ctcScale = ctcScale
    }

    private static let placementKey = "CohereTranscribe2.placementPassed"

    /// The OS build, the Mac model and each file of the compiled model with its size and modification time.
    private static func identity(of url: URL) throws -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [UInt8](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        var lines = [
            ProcessInfo.processInfo.operatingSystemVersionString,
            String(decoding: model.prefix { $0 != 0 }, as: UTF8.self),
        ]
        for path in try FileManager.default.subpathsOfDirectory(atPath: url.path).sorted() {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(path).path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { continue }
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            lines.append("\(path) \(attributes[.size] as? Int ?? 0) \(modified)")
        }
        return lines.joined(separator: "\n")
    }

    /// `features` is (frames, melBins), the frames from `length` on zero.
    func encode(features: [Float], length: Int) async throws -> Output {
        let featureArray = try MLMultiArray(
            shape: [1, Self.frames as NSNumber, Self.melBins as NSNumber], dataType: .float16)
        featureArray.withUnsafeMutableBufferPointer(ofType: Float16.self) { pointer, _ in
            for index in features.indices { pointer[index] = Float16(features[index]) }
        }
        let mask = try MLMultiArray(shape: [1, Self.frames as NSNumber], dataType: .float16)
        mask.withUnsafeMutableBufferPointer(ofType: Float16.self) { pointer, _ in
            for frame in 0..<Self.frames { pointer[frame] = frame < length ? 1 : 0 }
        }
        var outputs: [String: MLMultiArray] = [:]
        for chunk in chunks {
            var inputs: [String: MLMultiArray] = [:]
            for name in chunk.modelDescription.inputDescriptionsByName.keys {
                switch name {
                case "features": inputs[name] = featureArray
                case "mel_mask": inputs[name] = mask
                case "x":
                    guard let x = outputs["x_out"] else { throw CohereTranscribe2Error.missingOutput("x_out") }
                    inputs[name] = x
                default: throw CohereTranscribe2Error.unexpectedInput(name)
                }
            }
            let result = try await chunk.prediction(from: MLDictionaryFeatureProvider(dictionary: inputs))
            for name in result.featureNames {
                if let array = result.featureValue(for: name)?.multiArrayValue { outputs[name] = array }
            }
        }
        guard let memory = outputs["encoder_out"] else { throw CohereTranscribe2Error.missingOutput("encoder_out") }
        guard let ctc = outputs["ctc_logits"] else { throw CohereTranscribe2Error.missingOutput("ctc_logits") }
        guard let boundary = outputs["boundary_logits"] else {
            throw CohereTranscribe2Error.missingOutput("boundary_logits")
        }
        return Output(
            memory: try Self.contiguous(memory), memoryFrames: memory.shape[1].intValue, ctc: try Self.logits(ctc),
            labels: ctc.shape[2].intValue, ctcScale: ctcScale, boundary: try Self.contiguous(boundary))
    }

    private static func logits(_ array: MLMultiArray) throws -> Output.Logits {
        guard array.dataType == .float16, array.shape.count == 3, array.strides[2].intValue == 1 else {
            throw CohereTranscribe2Error.unexpectedOutputType
        }
        return Output.Logits(array)
    }

    /// The values of a (1, rows, columns) fp16 output in row order; Core ML may pad its rows.
    private static func contiguous(_ array: MLMultiArray) throws -> [Float16] {
        guard array.dataType == .float16, array.shape.count == 3 else {
            throw CohereTranscribe2Error.unexpectedOutputType
        }
        let rows = array.shape[1].intValue, columns = array.shape[2].intValue
        let rowStride = array.strides[1].intValue, columnStride = array.strides[2].intValue
        return array.withUnsafeBufferPointer(ofType: Float16.self) { pointer in
            if rowStride == columns, columnStride == 1 { return Array(pointer.prefix(rows * columns)) }
            var values = [Float16](repeating: 0, count: rows * columns)
            for row in 0..<rows {
                for column in 0..<columns {
                    values[row * columns + column] = pointer[row * rowStride + column * columnStride]
                }
            }
            return values
        }
    }
}
