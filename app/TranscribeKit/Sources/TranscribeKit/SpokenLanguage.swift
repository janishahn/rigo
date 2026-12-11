import CoreML
import Foundation

enum SpokenLanguage {
    static let window = 160_000
    static let input = 480_000
    static let windows = 8

    struct Unreadable: Error {}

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
