import Foundation

struct TaggerTokenizer {
    static let start: Int32 = 2, end: Int32 = 1

    private let ids: [[UInt8]: Int32]
    private let merges: [Pair: (rank: Int32, id: Int32)]

    private struct Pair: Hashable {
        let a: Int32, b: Int32
    }

    init(directory: URL) throws {
        let data = try Data(contentsOf: directory.appending(path: "tokenizer.json"))
        guard let json = try JSONSerialization.jsonObject(with: data) as? NSDictionary,
            let model = json["model"] as? NSDictionary, let vocab = model["vocab"] as? NSDictionary,
            let list = model["merges"] as? [String]
        else { throw TaggerError.tokenizer }
        var ids: [[UInt8]: Int32] = [:]
        ids.reserveCapacity(vocab.count)
        vocab.enumerateKeysAndObjects { key, value, _ in
            if let key = key as? String, let id = value as? Int { ids[Array(key.utf8)] = Int32(id) }
        }
        var merges: [Pair: (rank: Int32, id: Int32)] = [:]
        merges.reserveCapacity(list.count)
        for (rank, merge) in list.enumerated() {
            let bytes = Array(merge.utf8)
            guard let space = bytes.firstIndex(of: 32), let a = ids[Array(bytes[..<space])],
                let b = ids[Array(bytes[(space + 1)...])], let id = ids[Array(bytes[..<space] + bytes[(space + 1)...])]
            else { throw TaggerError.tokenizer }
            merges[Pair(a: a, b: b)] = (Int32(rank), id)
        }
        self.ids = ids
        self.merges = merges
    }

    func encode(word: String) -> [Int32] {
        let text = "▁" + word.replacingOccurrences(of: " ", with: "▁")
        var pieces: [[Unicode.Scalar]] = []
        for scalar in text.unicodeScalars {
            if scalar == "▁" || pieces.isEmpty { pieces.append([]) }
            pieces[pieces.count - 1].append(scalar)
        }
        return pieces.flatMap(merged)
    }

    private func merged(_ piece: [Unicode.Scalar]) -> [Int32] {
        var tokens: [Int32] = []
        for scalar in piece {
            let bytes = Array(String(scalar).utf8)
            if let id = ids[bytes] {
                tokens.append(id)
            } else {
                tokens += bytes.compactMap { ids[Array(String(format: "<0x%02X>", $0).utf8)] }
            }
        }
        while tokens.count > 1 {
            var best: (rank: Int32, id: Int32, at: Int)?
            for i in 0..<tokens.count - 1 {
                if let merge = merges[Pair(a: tokens[i], b: tokens[i + 1])], merge.rank < best?.rank ?? .max {
                    best = (merge.rank, merge.id, i)
                }
            }
            guard let best else { break }
            tokens[best.at] = best.id
            tokens.remove(at: best.at + 1)
        }
        return tokens
    }
}
