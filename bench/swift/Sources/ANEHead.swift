import CoreML
import CoreVideo

/// The joint's output layer as a Core ML model on the Neural Engine: logits = hidden · Wᵀ + b in fp16, for the
/// model's fixed batch of rows. Two slots of IOSurface-backed buffers, which the Neural Engine reads and writes
/// without copies, so the CPU can fill or read one slot while the other runs.
final class ANEHead {
    let batch: Int
    private let model: MLModel
    private let hidden: [MLMultiArray]
    private let logits: [MLMultiArray]
    private let inputs: [MLDictionaryFeatureProvider]
    private let options: [MLPredictionOptions]

    init(model url: URL) throws {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        model = try MLModel(contentsOf: url, configuration: config)
        let batch = model.modelDescription.inputDescriptionsByName["x"]!.multiArrayConstraint!.shape[0].intValue
        self.batch = batch
        func surface(rows: Int, columns: Int) -> MLMultiArray {
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                nil, columns, rows, kCVPixelFormatType_OneComponent16Half,
                [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
            precondition(status == kCVReturnSuccess, "CVPixelBufferCreate failed: \(status)")
            return MLMultiArray(pixelBuffer: buffer!, shape: [rows, columns] as [NSNumber])
        }
        hidden = (0..<2).map { _ in surface(rows: batch, columns: JudgeModel.hidden) }
        logits = (0..<2).map { _ in surface(rows: batch, columns: JudgeModel.outputs) }
        inputs = try hidden.map { try MLDictionaryFeatureProvider(dictionary: ["x": $0]) }
        options = logits.map {
            let o = MLPredictionOptions()
            o.outputBackings = ["logits": $0]
            return o
        }
    }

    /// Fills a slot's input rows [batch x 640].
    func withHidden(_ slot: Int, _ body: (UnsafeMutablePointer<Float16>) -> Void) {
        hidden[slot].withUnsafeMutableBytes { raw, strides in
            precondition(strides == [JudgeModel.hidden, 1], "unexpected input strides \(strides)")
            body(raw.bindMemory(to: Float16.self).baseAddress!)
        }
    }

    /// Reads a slot's logits: row r starts at r * rowStride.
    func withLogits(_ slot: Int, _ body: (_ logits: UnsafePointer<Float16>, _ rowStride: Int) -> Void) {
        let rowStride = logits[slot].strides[0].intValue
        logits[slot].withUnsafeBytes { body($0.bindMemory(to: Float16.self).baseAddress!, rowStride) }
    }

    /// Runs a slot's input rows into its logits.
    func run(_ slot: Int) throws {
        let result = try model.prediction(from: inputs[slot], options: options[slot])
        precondition(
            result.featureValue(for: "logits")?.multiArrayValue?.pixelBuffer === logits[slot].pixelBuffer,
            "the model did not write into the output backing")
    }
}
