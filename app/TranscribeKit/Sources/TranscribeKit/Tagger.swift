import Foundation
import MLX

/// mmBERT-small (ModernBERT) with a LoRA adapter and a head that give each word the probability that the cleanup
/// (`Cleanup`) leaves it out, from its first token. It reads all words at once, in both directions; there is nothing to
/// generate.
final class Tagger {
    private static let layers = 22, heads = 6, headDim = 64, eps: Float = 1e-5, ropeBase: Float = 160_000
    /// Every third layer, from the first, attends to all tokens; the others to the 64 on each side.
    private static let globalEvery = 3, window = 64

    let tokenizer: TaggerTokenizer
    private let weights: [String: MLXArray]

    /// The model in `directory` (`model.safetensors`, `tokenizer.json`) with `adapter`: LoRA factors of each layer's
    /// linears in half precision, the second scaled, and the head and classifier, all named as in ModernBERT. The
    /// factors are added into the weights, and everything is computed in half precision.
    init(directory: URL, adapter: URL) throws {
        tokenizer = try TaggerTokenizer(directory: directory)
        let base = try MLX.loadArrays(url: directory.appending(path: "model.safetensors"))
        let extra = try MLX.loadArrays(url: adapter)
        var weights: [String: MLXArray] = [:]
        // The embeddings are stored once, as the masked-word head's output layer.
        weights["embeddings"] = base["decoder.weight"]
        weights["embeddings.norm"] = base["model.embeddings.norm.weight"]
        weights["final_norm"] = base["model.final_norm.weight"]
        for name in ["head.dense.weight", "head.norm.weight", "classifier.weight", "classifier.bias"] {
            weights[name] = extra[name]
        }
        for l in 0..<Self.layers {
            let p = "layers.\(l)."
            for norm in ["attn_norm", "mlp_norm"] where l > 0 || norm == "mlp_norm" {
                weights[p + norm] = base["model." + p + norm + ".weight"]
            }
            for linear in ["attn.Wqkv", "attn.Wo", "mlp.Wi", "mlp.Wo"] {
                guard let w = base["model." + p + linear + ".weight"], let a = extra[p + linear + ".lora_a"],
                    let b = extra[p + linear + ".lora_b"]
                else { throw TaggerError.weights(p + linear) }
                weights[p + linear] = w + matmul(b.asType(.float32), a.asType(.float32))
            }
        }
        let needed = ["embeddings", "embeddings.norm", "final_norm", "head.dense.weight", "head.norm.weight", "classifier.weight", "classifier.bias"]
            + (0..<Self.layers).flatMap { l in (l > 0 ? ["attn_norm"] : []).map { "layers.\(l).\($0)" } + ["layers.\(l).mlp_norm"] }
        if let missing = needed.first(where: { weights[$0] == nil }) { throw TaggerError.weights(missing) }
        self.weights = weights.mapValues { $0.asType(.float16) }
        eval(Array(self.weights.values))
    }

    /// For each word, the probability that it goes, from the tokens of each word.
    func probabilities(_ words: [[Int32]]) -> [Float] {
        var first: [Int32] = [], next: Int32 = 1
        for word in words {
            first.append(next)
            next += Int32(word.count)
        }
        let tokens = [TaggerTokenizer.start] + words.flatMap(\.self) + [TaggerTokenizer.end]
        let t = tokens.count
        var h = layerNorm(weights["embeddings"]![MLXArray(tokens)].reshaped(1, t, -1), "embeddings.norm")
        let distance = abs(MLXArray(0..<Int32(t)).reshaped(t, 1) - MLXArray(0..<Int32(t)).reshaped(1, t))
        let local = MLX.where(distance .> Int32(Self.window), MLXArray(-Float.infinity), MLXArray(Float(0))).asType(.float16)
        for l in 0..<Self.layers {
            let p = "layers.\(l)."
            let x = l == 0 ? h : layerNorm(h, p + "attn_norm")
            let fused = matmul(x, weights[p + "attn.Wqkv"]!.T).reshaped(1, t, 3, Self.heads, Self.headDim)
            let qkv = (0..<3).map { fused[0..., 0..., $0].transposed(0, 2, 1, 3) }
            let rotated = qkv[..<2].map {
                MLXFast.RoPE($0, dimensions: Self.headDim, traditional: false, base: Self.ropeBase, scale: 1, offset: 0)
            }
            let attention = MLXFast.scaledDotProductAttention(
                queries: rotated[0], keys: rotated[1], values: qkv[2], scale: 1 / Float(Self.headDim).squareRoot(),
                mask: l % Self.globalEvery == 0 ? .none : .array(local)
            ).transposed(0, 2, 1, 3).reshaped(1, t, -1)
            h = h + matmul(attention, weights[p + "attn.Wo"]!.T)
            let (input, gate) = matmul(layerNorm(h, p + "mlp_norm"), weights[p + "mlp.Wi"]!.T).split(axis: -1)
            h = h + matmul(gelu(input) * gate, weights[p + "mlp.Wo"]!.T)
        }
        h = layerNorm(h, "final_norm")[0, MLXArray(first)]
        h = layerNorm(gelu(matmul(h, weights["head.dense.weight"]!.T)), "head.norm.weight")
        let logits = matmul(h, weights["classifier.weight"]!.T) + weights["classifier.bias"]!
        return sigmoid(logits.asType(.float32)).reshaped(-1).asArray(Float.self)
    }

    private func layerNorm(_ x: MLXArray, _ name: String) -> MLXArray {
        MLXFast.layerNorm(x, weight: weights[name]!, bias: nil, eps: Self.eps)
    }

    private func gelu(_ x: MLXArray) -> MLXArray {
        x * 0.5 * (1 + erf(x / Float(2).squareRoot()))
    }
}

enum TaggerError: LocalizedError {
    case tokenizer
    case weights(String)

    var errorDescription: String? {
        switch self {
        case .tokenizer: "The cleanup's tokenizer could not be read."
        case .weights(let name): "The cleanup's model has no \(name)."
        }
    }
}
