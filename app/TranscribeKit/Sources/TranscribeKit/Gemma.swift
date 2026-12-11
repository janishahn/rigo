import Foundation
import MLX
import MLXLLM
import MLXLMCommon

final class Gemma {
    private let model: Gemma4Model
    private let tokenizer: GemmaTokenizer
    private let stops: Set<Int>

    init(directory: URL) throws {
        let config = try Data(contentsOf: directory.appending(path: "config.json"))
        let decoder = JSONDecoder()
        model = Gemma4Model(try decoder.decode(Gemma4Configuration.self, from: config))
        let base = try decoder.decode(BaseConfiguration.self, from: config)
        try loadWeights(modelDirectory: directory, model: model, perLayerQuantization: base.perLayerQuantization)
        tokenizer = try GemmaTokenizer(file: directory.appending(path: "tokenizer.json"))
        stops = Set(["<eos>", "<turn|>"].compactMap(tokenizer.id))
    }

    func count(_ text: String) -> Int {
        tokenizer.encode(text).count
    }

    func answer(system: String, user: String, limit: Int, stop: String) throws -> (text: String, hitLimit: Bool) {
        let prompt = MLXArray(tokenizer.prompt(system: system, user: user).map(Int32.init))
        var tokens = try TokenIterator(
            input: LMInput(tokens: prompt), model: model, parameters: GenerateParameters(maxTokens: limit, temperature: 0))
        var out: [Int] = []
        while let next = tokens.next(), !stops.contains(next) {
            out.append(next)
            if tokenizer.decode(out).contains(stop) { break }
        }
        return (tokenizer.decode(out), out.count >= limit)
    }
}

struct GemmaTokenizer {
    private let ids: [String: Int]
    private let pieces: [Int: String]
    private let ranks: [String: Int]

    init(file: URL) throws {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        guard let model = json?["model"] as? [String: Any], let vocabulary = model["vocab"] as? [String: Int],
            let merges = model["merges"] as? [[String]]
        else { throw GemmaError.tokenizer }
        var ids = vocabulary
        for added in json?["added_tokens"] as? [[String: Any]] ?? [] {
            if let content = added["content"] as? String, let id = added["id"] as? Int { ids[content] = id }
        }
        self.ids = ids
        pieces = Dictionary(ids.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        var ranks: [String: Int] = [:]
        ranks.reserveCapacity(merges.count)
        for (rank, merge) in merges.enumerated() where merge.count == 2 {
            ranks[merge[0] + "\u{1}" + merge[1]] = ranks[merge[0] + "\u{1}" + merge[1]] ?? rank
        }
        self.ranks = ranks
    }

    func id(_ piece: String) -> Int? { ids[piece] }

    func prompt(system: String, user: String) -> [Int] {
        let turn = { (role: String, text: String) in
            [ids["<|turn>"]!] + encode("\(role)\n\(text)") + [ids["<turn|>"]!] + encode("\n")
        }
        return [ids["<bos>"]!] + turn("system", system) + turn("user", user) + [ids["<|turn>"]!] + encode("model\n")
    }

    func encode(_ text: String) -> [Int] {
        var symbols: [String] = []
        for scalar in text.replacingOccurrences(of: " ", with: "▁").unicodeScalars {
            let piece = String(scalar)
            if ids[piece] != nil {
                symbols.append(piece)
            } else {
                symbols += piece.utf8.map { String(format: "<0x%02X>", $0) }
            }
        }
        var rank = symbols.indices.dropLast().map { ranks[symbols[$0] + "\u{1}" + symbols[$0 + 1]] ?? .max }
        while let best = rank.indices.min(by: { (rank[$0], $0) < (rank[$1], $1) }), rank[best] < .max {
            symbols[best] += symbols[best + 1]
            symbols.remove(at: best + 1)
            rank.remove(at: best)
            if best < rank.count { rank[best] = ranks[symbols[best] + "\u{1}" + symbols[best + 1]] ?? .max }
            if best > 0 { rank[best - 1] = ranks[symbols[best - 1] + "\u{1}" + symbols[best]] ?? .max }
        }
        return symbols.map { ids[$0] ?? ids["<unk>"] ?? 3 }
    }

    func decode(_ tokens: [Int]) -> String {
        var bytes: [UInt8] = []
        for token in tokens {
            guard let piece = pieces[token] else { continue }
            if piece.count == 6, piece.hasPrefix("<0x"), piece.hasSuffix(">"), let byte = UInt8(piece.dropFirst(3).prefix(2), radix: 16) {
                bytes.append(byte)
            } else {
                bytes += Array(piece.replacingOccurrences(of: "▁", with: " ").utf8)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

enum GemmaError: Error {
    case tokenizer
}
