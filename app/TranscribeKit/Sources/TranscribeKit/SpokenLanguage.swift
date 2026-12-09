import CoreML
import Foundation

/// The language spoken in a recording, by Whisper base's language detection (`ModelFiles.language`): its features on
/// the CPU in fp32, then its encoder and the decoder's first step on the Neural Engine, over eight 10 s windows spread
/// evenly over the recording, each padded to Whisper's 30 s, their probabilities averaged. On 79 recordings of the
/// benchmark it named none wrong; on FLEURS clips one at a time, 99.3 % of the 14 languages Cohere Transcribe 2 knows
/// and all 200 German ones.
enum SpokenLanguage {
    static let window = 160_000
    static let input = 480_000
    static let windows = 8

    struct Unreadable: Error {}

    /// Whisper's code of the most likely language ("de") of the 16 kHz `samples`.
    static func language(of samples: [Float]) async throws -> String {
        let directory = ModelFiles.language.directory
        let cpu = MLModelConfiguration()
        cpu.computeUnits = .cpuOnly
        let neuralEngine = MLModelConfiguration()
        neuralEngine.computeUnits = .cpuAndNeuralEngine
        let features = try await MLModel.load(
            contentsOf: directory.appending(path: "whisper-base-features.mlmodelc"), configuration: cpu)
        let detector = try await MLModel.load(
            contentsOf: directory.appending(path: "whisper-base-language.mlmodelc"), configuration: neuralEngine)
        let metadata = detector.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
        guard let codes = metadata?["languages"]?.split(separator: " ").map(String.init) else { throw Unreadable() }
        let starts =
            samples.count <= window ? [0] : (0..<windows).map { (samples.count - window) * (2 * $0 + 1) / (2 * windows) }
        var probabilities = [Double](repeating: 0, count: codes.count)
        for start in starts {
            try Task.checkCancellation()
            let audio = try MLMultiArray(shape: [1, NSNumber(value: input)], dataType: .float32)
            let piece = samples[start..<min(start + window, samples.count)]
            audio.withUnsafeMutableBufferPointer(ofType: Float.self) { buffer, _ in
                buffer.initialize(repeating: 0)
                _ = buffer.update(fromContentsOf: piece)
            }
            let spectrum = try await features.prediction(from: MLDictionaryFeatureProvider(dictionary: ["audio": audio]))
            let output = try await detector.prediction(from: spectrum)
            guard let logProbabilities = output.featureValue(for: "language_logprobs")?.multiArrayValue,
                logProbabilities.count == codes.count
            else { throw Unreadable() }
            for i in codes.indices { probabilities[i] += exp(logProbabilities[i].doubleValue) }
        }
        return codes[probabilities.indices.max { probabilities[$0] < probabilities[$1] }!]
    }
}
