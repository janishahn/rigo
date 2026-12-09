import Foundation
import MLX
import MLXNN

/// The transformer decoder in MLX, greedy over a batch of windows at once, in the checkpoint's bfloat16 as mlx-audio
/// runs it. Its cross-attention reads the encoder's output, which our Core ML encoder already projects to its width.
final class Decoder {
    private struct Linear {
        let weight: MLXArray
        let scales: MLXArray?
        let biases: MLXArray?
        let bits: Int

        func callAsFunction(_ x: MLXArray) -> MLXArray {
            // As one (rows × positions, width) matrix: MLX multiplies (rows, 1, width) per row.
            let rows = x.reshaped(-1, x.dim(-1))
            let y =
                if let scales {
                    quantizedMM(
                        rows, weight, scales: scales, biases: biases, transpose: true, groupSize: 64, bits: bits)
                } else {
                    matmul(rows, weight.T)
                }
            return y.reshaped(x.shape.dropLast() + [-1])
        }
    }

    private struct Layer {
        /// The self-attention's query, key and value projections as one, as the MLP's gate and up.
        let selfNorm: MLXArray, queryKeyValue: Linear, out: Linear, queryNorm: MLXArray, keyNorm: MLXArray
        let crossNorm: MLXArray, crossQuery: Linear, crossKey: Linear, crossValue: Linear, crossOut: Linear,
            crossQueryNorm: MLXArray, crossKeyNorm: MLXArray
        let mlpNorm: MLXArray, gateUp: Linear, down: Linear
    }

    private let embedding: MLXArray
    private let finalNorm: MLXArray
    private let layers: [Layer]
    private let heads: Int, keyValueHeads: Int, headWidth: Int
    private let epsilon: Float, ropeBase: Float

    struct Configuration: Decodable {
        struct Decoder: Decodable {
            let numHiddenLayers: Int, numAttentionHeads: Int, numKeyValueHeads: Int, headDim: Int, rmsNormEps: Float
            let ropeParameters: [String: RopeValue]
        }
        enum RopeValue: Decodable {
            case number(Float), text(String)
            init(from decoder: any Swift.Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let number = try? container.decode(Float.self) { self = .number(number) } else {
                    self = .text(try container.decode(String.self))
                }
            }
        }
        let decoderConfig: Decoder
        let eosTokenId: Int
        let decoderStartTokenId: Int
    }

    /// `bits` quantizes the decoder's matrices (not the embedding) to 8 or 4 bits in groups of 64; nil keeps bfloat16.
    init(checkpoint: URL, configuration: Configuration, bits: Int?) throws {
        let config = configuration.decoderConfig
        let weights = try loadArrays(url: checkpoint.appendingPathComponent("decoder.safetensors"))
        func weight(_ name: String) throws -> MLXArray {
            guard let value = weights["transf_decoder._decoder." + name] else {
                throw CohereTranscribe2Error.missingWeight(name)
            }
            return value
        }
        func linear(_ names: String...) throws -> Linear {
            let value = concatenated(try names.map { try weight($0 + ".weight") }, axis: 0)
            guard let bits else { return Linear(weight: value, scales: nil, biases: nil, bits: 16) }
            let (quantized, scales, biases) = MLX.quantized(value, groupSize: 64, bits: bits)
            return Linear(weight: quantized, scales: scales, biases: biases, bits: bits)
        }
        embedding = try weight("embedding.token_embedding.weight")
        finalNorm = try weight("final_norm.weight")
        layers = try (0..<config.numHiddenLayers).map { index in
            let p = "layers.\(index)."
            return Layer(
                selfNorm: try weight(p + "self_norm.weight"),
                queryKeyValue: try linear(
                    p + "self_attention.q_proj", p + "self_attention.k_proj", p + "self_attention.v_proj"),
                out: try linear(p + "self_attention.o_proj"), queryNorm: try weight(p + "self_attention.q_norm.weight"),
                keyNorm: try weight(p + "self_attention.k_norm.weight"), crossNorm: try weight(p + "cross_norm.weight"),
                crossQuery: try linear(p + "cross_attention.q_proj"),
                crossKey: try linear(p + "cross_attention.k_proj"),
                crossValue: try linear(p + "cross_attention.v_proj"),
                crossOut: try linear(p + "cross_attention.o_proj"),
                crossQueryNorm: try weight(p + "cross_attention.q_norm.weight"),
                crossKeyNorm: try weight(p + "cross_attention.k_norm.weight"),
                mlpNorm: try weight(p + "ffn_norm.weight"),
                gateUp: try linear(p + "ffn.gate_proj", p + "ffn.up_proj"), down: try linear(p + "ffn.down_proj"))
        }
        heads = config.numAttentionHeads
        keyValueHeads = config.numKeyValueHeads
        headWidth = config.headDim
        epsilon = config.rmsNormEps
        guard case .number(let theta) = config.ropeParameters["rope_theta"] else {
            throw CohereTranscribe2Error.badConfig("rope_theta")
        }
        ropeBase = theta
        var arrays = [embedding, finalNorm]
        for layer in layers {
            arrays += [layer.selfNorm, layer.queryNorm, layer.keyNorm, layer.crossNorm, layer.crossQueryNorm]
            arrays += [layer.crossKeyNorm, layer.mlpNorm]
            for linear in [
                layer.queryKeyValue, layer.out, layer.crossQuery, layer.crossKey, layer.crossValue, layer.crossOut,
                layer.gateUp, layer.down,
            ] {
                arrays += [linear.weight] + [linear.scales, linear.biases].compactMap { $0 }
            }
        }
        eval(arrays)
    }

    /// The KV cache of the self-attention, grown 256 positions at a time.
    private struct Cache {
        var keys: [MLXArray?]
        var values: [MLXArray?]
        var offset = 0

        mutating func update(_ layer: Int, _ key: MLXArray, _ value: MLXArray) -> (MLXArray, MLXArray) {
            let (rows, heads, count, width) = (key.dim(0), key.dim(1), key.dim(2), key.dim(3))
            let end = offset + count
            if keys[layer] == nil || end > (keys[layer]?.dim(2) ?? 0) {
                let grown = (end + 255) / 256 * 256
                // Separate arrays: the writes below update an MLXArray in place.
                func zeros() -> MLXArray { MLXArray.zeros([rows, heads, grown - offset, width], dtype: key.dtype) }
                if let old = keys[layer], let oldValues = values[layer] {
                    keys[layer] = concatenated([old[0..., 0..., ..<offset], zeros()], axis: 2)
                    values[layer] = concatenated([oldValues[0..., 0..., ..<offset], zeros()], axis: 2)
                } else {
                    keys[layer] = zeros()
                    values[layer] = zeros()
                }
            }
            keys[layer]![0..., 0..., offset..<end] = key
            values[layer]![0..., 0..., offset..<end] = value
            return (keys[layer]![0..., 0..., ..<end], values[layer]![0..., 0..., ..<end])
        }
    }

    /// RoPE of (rows, heads, positions, width) with the rows folded into the heads: MLX 0.31's kernel for a single
    /// position rotates rows after the first wrongly.
    private func rope(_ x: MLXArray, offset: Int) -> MLXArray {
        let shape = x.shape
        return MLXFast.RoPE(
            x.reshaped(1, shape[0] * shape[1], shape[2], shape[3]), dimensions: headWidth, traditional: false,
            base: ropeBase, scale: 1, offset: offset
        ).reshaped(shape)
    }

    /// The cross-attention's keys and values of each layer and its mask, (rows, heads, frames, width) and
    /// (rows, 1, 1, frames), computed once for the decoding of a window.
    private struct Cross {
        var keys: [MLXArray]
        var values: [MLXArray]
        var mask: MLXArray

        func rows(_ index: MLXArray) -> Cross {
            Cross(keys: keys.map { $0[index] }, values: values.map { $0[index] }, mask: mask[index])
        }
    }

    private func cross(memory: MLXArray, lengths: [Int]) -> Cross {
        let (rows, frames) = (memory.dim(0), memory.dim(1))
        let mask = (MLXArray(0..<Int32(frames)).expandedDimensions(axis: 0)
            .< MLXArray(lengths.map(Int32.init)).expandedDimensions(axis: 1)).reshaped(rows, 1, 1, frames)
        // Contiguous once, or the attention copies the transposed views at every step.
        return Cross(
            keys: layers.map {
                contiguous(
                    MLXFast.rmsNorm(
                        $0.crossKey(memory).reshaped(rows, frames, heads, headWidth), weight: $0.crossKeyNorm,
                        eps: epsilon
                    ).transposed(0, 2, 1, 3))
            },
            values: layers.map {
                contiguous($0.crossValue(memory).reshaped(rows, frames, heads, headWidth).transposed(0, 2, 1, 3))
            },
            mask: mask)
    }

    /// The logits (rows, positions, vocabulary) after `ids` (rows, positions), which follow the cache's positions.
    private func logits(_ ids: MLXArray, cache: inout Cache, cross: Cross) -> MLXArray {
        let (rows, count) = (ids.dim(0), ids.dim(1))
        let scale = 1 / Float(headWidth).squareRoot()
        var x = embedding[ids]
        for (index, layer) in layers.enumerated() {
            var h = MLXFast.rmsNorm(x, weight: layer.selfNorm, eps: epsilon)
            let projected = layer.queryKeyValue(h)
            let (queryWidth, keyWidth) = (heads * headWidth, keyValueHeads * headWidth)
            var query = MLXFast.rmsNorm(
                projected[.ellipsis, ..<queryWidth].reshaped(rows, count, heads, headWidth), weight: layer.queryNorm,
                eps: epsilon
            ).transposed(0, 2, 1, 3)
            var key = MLXFast.rmsNorm(
                projected[.ellipsis, queryWidth..<(queryWidth + keyWidth)]
                    .reshaped(rows, count, keyValueHeads, headWidth),
                weight: layer.keyNorm, eps: epsilon
            ).transposed(0, 2, 1, 3)
            let value = projected[.ellipsis, (queryWidth + keyWidth)...].reshaped(rows, count, keyValueHeads, headWidth)
                .transposed(0, 2, 1, 3)
            query = rope(query, offset: cache.offset)
            key = rope(key, offset: cache.offset)
            let (keys, values) = cache.update(index, key, value)
            var attended = MLXFast.scaledDotProductAttention(
                queries: query, keys: keys, values: values, scale: scale, mask: count > 1 ? .causal : .none)
            x = x + layer.out(attended.transposed(0, 2, 1, 3).reshaped(rows, count, -1))
            h = MLXFast.rmsNorm(x, weight: layer.crossNorm, eps: epsilon)
            query = MLXFast.rmsNorm(
                layer.crossQuery(h).reshaped(rows, count, heads, headWidth), weight: layer.crossQueryNorm, eps: epsilon
            ).transposed(0, 2, 1, 3)
            attended = MLXFast.scaledDotProductAttention(
                queries: query, keys: cross.keys[index], values: cross.values[index], scale: scale,
                mask: .array(cross.mask))
            x = x + layer.crossOut(attended.transposed(0, 2, 1, 3).reshaped(rows, count, -1))
            h = MLXFast.rmsNorm(x, weight: layer.mlpNorm, eps: epsilon)
            let gateUp = layer.gateUp(h)
            let half = gateUp.dim(-1) / 2
            x = x + layer.down(silu(gateUp[.ellipsis, ..<half]) * gateUp[.ellipsis, half...])
        }
        cache.offset += count
        return matmul(MLXFast.rmsNorm(x, weight: finalNorm, eps: epsilon), embedding.T)
    }

    private func emptyCache() -> Cache {
        Cache(keys: Array(repeating: nil, count: layers.count), values: Array(repeating: nil, count: layers.count))
    }

    struct Sequence {
        var tokens: [Int] = []
        var probabilities: [Float] = []
    }

    /// Greedy decoding of each row of `memory` (rows, frames, width), `lengths` frames valid, after `prompt`, each
    /// until `eos` (not included) or `maxTokens`. The tokens of every `readEvery` steps are read from the GPU while it
    /// computes the next ones; rows that ended then leave the batch. Throws `CancellationError` when the task is
    /// cancelled.
    func generate(
        memory: MLXArray, lengths: [Int], prompt: [Int], eos: Int, maxTokens: Int, readEvery: Int
    ) throws -> [Sequence] {
        var cross = cross(memory: memory, lengths: lengths)
        var cache = emptyCache()
        var ids = MLXArray(Array(repeating: prompt.map(Int32.init), count: lengths.count).flatMap { $0 }, [
            lengths.count, prompt.count,
        ])
        var sequences = Array(repeating: Sequence(), count: lengths.count)
        var ended = Array(repeating: false, count: lengths.count)
        var active = Array(lengths.indices)
        var pendingTokens: [MLXArray] = [], pendingProbabilities: [MLXArray] = []
        var unread: (tokens: MLXArray, probabilities: MLXArray, rows: [Int])?
        func read(_ chunk: (tokens: MLXArray, probabilities: MLXArray, rows: [Int])) {
            let count = chunk.tokens.dim(1)
            let tokens = chunk.tokens.asArray(UInt32.self)
            let probabilities = chunk.probabilities.asArray(Float.self)
            for (row, sequence) in chunk.rows.enumerated() where !ended[sequence] {
                for k in 0..<count {
                    let token = Int(tokens[row * count + k])
                    if token == eos {
                        ended[sequence] = true
                        break
                    }
                    sequences[sequence].tokens.append(token)
                    sequences[sequence].probabilities.append(probabilities[row * count + k])
                }
            }
        }
        for step in 0..<maxTokens {
            let logits = logits(ids, cache: &cache, cross: cross)[0..., -1].asType(.float32)
            let token = argMax(logits, axis: -1)
            let probability = exp(
                takeAlong(logits, token.expandedDimensions(axis: -1), axis: -1).squeezed(axis: -1)
                    - logSumExp(logits, axis: -1))
            pendingTokens.append(token)
            pendingProbabilities.append(probability)
            ids = token.reshaped(active.count, 1)
            asyncEval(ids, probability)
            guard pendingTokens.count == readEvery || step == maxTokens - 1 else { continue }
            if Task.isCancelled { throw CancellationError() }
            let chunk = (stacked(pendingTokens, axis: 1), stacked(pendingProbabilities, axis: 1), active)
            asyncEval(chunk.0, chunk.1)
            pendingTokens = []
            pendingProbabilities = []
            guard let previous = unread else {
                unread = chunk
                continue
            }
            unread = chunk
            read(previous)
            let keep = active.indices.filter { !ended[active[$0]] }
            if keep.isEmpty {
                unread = nil
                break
            }
            if keep.count < active.count {
                let index = MLXArray(keep.map(Int32.init))
                for layer in layers.indices {
                    cache.keys[layer] = cache.keys[layer]?[index]
                    cache.values[layer] = cache.values[layer]?[index]
                }
                cross = cross.rows(index)
                ids = ids[index]
                active = keep.map { active[$0] }
            }
        }
        if let unread { read(unread) }
        return sequences
    }

    /// For each row of `memory`, the sum of the log-probabilities of `scored[row]` teacher-forced after
    /// `context[row]` (which ends in the prompt and any prefix).
    func logProbabilities(memory: MLXArray, lengths: [Int], context: [[Int]], scored: [[Int]]) -> [Double] {
        let sequences = zip(context, scored).map { $0 + $1 }
        let width = sequences.map(\.count).max() ?? 0
        // Padding at the end: the causal mask keeps it out of the positions scored.
        let ids = MLXArray(sequences.flatMap { $0.map(Int32.init) + Array(repeating: 0, count: width - $0.count) }, [
            sequences.count, width,
        ])
        var cache = emptyCache()
        let logits = logits(ids, cache: &cache, cross: cross(memory: memory, lengths: lengths)).asType(.float32)
        let logProbabilities = logits - logSumExp(logits, axis: -1, keepDims: true)
        // the logits at position p predict the token at p + 1
        var rows: [Int32] = [], positions: [Int32] = [], targets: [Int32] = []
        for (row, (context, scored)) in zip(context, scored).enumerated() {
            for (k, token) in scored.enumerated() {
                rows.append(Int32(row))
                positions.append(Int32(context.count + k - 1))
                targets.append(Int32(token))
            }
        }
        guard !rows.isEmpty else { return Array(repeating: 0, count: sequences.count) }
        let picked = logProbabilities[MLXArray(rows), MLXArray(positions), MLXArray(targets)].asArray(Float.self)
        var sums = [Double](repeating: 0, count: sequences.count)
        for (row, value) in zip(rows, picked) { sums[Int(row)] += Double(value) }
        return sums
    }
}
