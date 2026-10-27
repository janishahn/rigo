// Adapted from speech-swift's CohereTranscribe.swift (Apache License 2.0): one clip at a time, the words with their
// probabilities, loading from a directory only.
// Portions adapted from mlx-audio-swift (MIT License).
// Copyright (c) 2025 Blaizzy and contributors.

import Foundation
import MLX
import MLXNN

private struct CoherePrefillContext {
    let encoderStates: MLXArray
    let promptLength: Int
    var logits: MLXArray
    var cache: CohereTranscribeDecoderKVCache
}

public enum CohereTranscribeError: Error, LocalizedError {
    case invalidQuantization(bits: Int, groupSize: Int)
    case noWeights(URL)
    case incompatibleCheckpoint(String)
    case badTokenizer(URL)

    public var errorDescription: String? {
        switch self {
        case .invalidQuantization(let bits, let groupSize):
            return "Unsupported Cohere MLX quantization: bits=\(bits), group_size=\(groupSize)."
        case .noWeights(let directory):
            return "No Cohere safetensors found in \(directory.path)."
        case .incompatibleCheckpoint(let reason):
            return "Incompatible Cohere checkpoint: \(reason)"
        case .badTokenizer(let url):
            return "Unreadable Cohere tokenizer at \(url.path)."
        }
    }
}

/// Cohere Transcribe 2B (`CohereLabs/cohere-transcribe-03-2026`) in MLX: a 48-layer Conformer encoder and an 8-layer
/// Transformer decoder, decoding greedily.
public final class CohereTranscribeModel: Module {
    static let supportedQuantizationBits = Set([2, 3, 4, 5, 6, 8])
    public let config: CohereTranscribeConfig

    @ModuleInfo(key: "encoder") var encoder: ConformerEncoder
    @ModuleInfo(key: "decoder") var decoder: TransformerDecoderWrapper
    @ModuleInfo(key: "bridge_proj") var bridgeProjection: Linear?
    @ModuleInfo(key: "lm_head") var languageModelHead: Linear

    private let tokenizer: CohereTranscribeTokenizer
    private let frontend: CohereAudioFrontend

    public init(config: CohereTranscribeConfig, tokenizer: CohereTranscribeTokenizer) throws {
        self.config = config
        self.tokenizer = tokenizer
        self.frontend = CohereAudioFrontend(
            sampleRate: config.sampleRate,
            melBins: config.encoder.featIn)
        self._encoder.wrappedValue = ConformerEncoder(config.encoder)
        self._decoder.wrappedValue = TransformerDecoderWrapper(config: config)
        self._bridgeProjection.wrappedValue = config.encoder.dModel == config.decoder.hiddenSize
            ? nil
            : Linear(config.encoder.dModel, config.decoder.hiddenSize)
        self._languageModelHead.wrappedValue = Linear(config.decoder.hiddenSize, config.vocabSize)
        super.init()
    }

    /// The words in a clip of 16 kHz samples, at most `config.maxAudioClipS` seconds, in a language of
    /// `CohereTranscribeTokenizer.supportedLanguages`, each with the lowest probability of its tokens.
    public func words(of audio: [Float], language: String) -> [(text: String, probability: Float)] {
        var context = prefill(audio: audio.isEmpty ? [0] : audio, language: language)
        let maximum = min(512, max(0, config.decoder.maxSequenceLength - context.promptLength))
        var generated: [Int] = []
        var probabilities: [Float] = []
        generated.reserveCapacity(maximum)

        // The next token and its probability stay on the GPU: each step is queued before the one before is read, so
        // the GPU does not wait for the CPU between tokens.
        func next(_ logits: MLXArray) -> (token: MLXArray, probability: MLXArray) {
            let logProbabilities = logits - logSumExp(logits, axis: -1)
            return (logProbabilities.argMax(axis: -1), exp(logProbabilities.max(axis: -1)))
        }
        var current = next(context.logits)
        asyncEval(current.token, current.probability)
        for position in context.promptLength..<(context.promptLength + maximum) {
            let step = decoder(
                inputIds: current.token.asType(.int32).reshaped(1, 1),
                positions: MLXArray([Int32(position)]).reshaped(1, 1),
                encoderHiddenStates: context.encoderStates,
                selfAttentionMask: nil,
                crossAttentionMask: nil,
                cache: context.cache)
            let following = next(languageModelHead(step.0[0, -1]))
            asyncEval(following.token, following.probability)
            let token = current.token.item(Int.self)
            if token == tokenizer.eosTokenID { break }
            generated.append(token)
            probabilities.append(current.probability.item(Float.self))
            context.cache = step.1
            current = following
        }
        Memory.clearCache()
        return tokenizer.words(generated).map { ($0.text, probabilities[$0.tokens].min()!) }
    }

    private func prefill(audio: [Float], language: String) -> CoherePrefillContext {
        let features = frontend.extract(audio)
        let encoded = encoder(features).0
        let encoderStates = bridgeProjection?(encoded) ?? encoded
        let prompt = tokenizer.buildPromptTokens(language: language)
        precondition(!prompt.isEmpty, "Cohere prompt tokens are missing")
        let length = prompt.count
        let inputIDs = MLXArray(prompt.map(Int32.init)).reshaped(1, length)
        let positions = MLXArray((0..<length).map(Int32.init)).reshaped(1, length)
        let mask = MultiHeadAttention.createAdditiveCausalMask(length).asType(encoderStates.dtype)
        let result = decoder(
            inputIds: inputIDs,
            positions: positions,
            encoderHiddenStates: encoderStates,
            selfAttentionMask: mask,
            crossAttentionMask: nil,
            cache: nil)
        let logits = languageModelHead(result.0[0, -1])
        var arrays = [logits]
        for layer in result.1.layers {
            arrays.append(contentsOf: [layer.selfKeys, layer.selfValues, layer.crossKeys, layer.crossValues].compactMap { $0 })
        }
        eval(arrays)
        return CoherePrefillContext(
            encoderStates: encoderStates,
            promptLength: length,
            logits: logits,
            cache: result.1)
    }
}

public extension CohereTranscribeModel {
    static func validateQuantization(_ quantization: CohereMLXQuantization?) throws {
        guard let quantization else { return }
        guard supportedQuantizationBits.contains(quantization.bits),
              quantization.groupSize > 0 else {
            throw CohereTranscribeError.invalidQuantization(
                bits: quantization.bits, groupSize: quantization.groupSize)
        }
    }

    /// The model in a directory with `config.json`, its `.safetensors`, `tokenizer.model` and `tokenizer_config.json`.
    /// MLX keeps at most 2 GB, or a quarter of the memory, of freed buffers for reuse, as speech-swift does.
    static func fromDirectory(_ directory: URL) throws -> CohereTranscribeModel {
        Memory.cacheLimit = min(2 << 30, Int(ProcessInfo.processInfo.physicalMemory) / 4)
        let config = try JSONDecoder().decode(
            CohereTranscribeConfig.self,
            from: Data(contentsOf: directory.appendingPathComponent("config.json")))
        try validateQuantization(config.quantization)
        let tokenizer = try CohereTranscribeTokenizer(modelDirectory: directory)
        let model = try CohereTranscribeModel(config: config, tokenizer: tokenizer)
        let files = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { throw CohereTranscribeError.noWeights(directory) }

        var weights: [String: MLXArray] = [:]
        for file in files {
            weights.merge(try MLX.loadArrays(url: file)) { _, new in new }
        }
        let normalized = normalizeCohereWeightKeys(weights)
        if let quantization = config.quantization {
            MLXNN.quantize(model: model) { path, _ in
                normalized["\(path).scales"] == nil
                    ? nil
                    : (quantization.groupSize, quantization.bits, .affine)
            }
        }
        do {
            try model.update(
                parameters: ModuleParameters.unflattened(normalized),
                verify: .all)
        } catch {
            throw CohereTranscribeError.incompatibleCheckpoint(error.localizedDescription)
        }
        model.train(false)
        eval(model)
        return model
    }
}
