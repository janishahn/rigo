import Foundation

/// SentencePiece BPE encoding as in sentencepiece's bpe_model.cc, for Parakeet's tokenizer.model: NFKC, spaces
/// as "▁" with one in front, then the highest-scoring adjacent pair is merged until no pair is a piece.
/// User-defined pieces (the digits and tags) are matched first and never merged.
/// No piece has "▁" after its first character, so merges stay inside words and words are encoded once each.
struct SentencePiece: Sendable {
    private var ids: [String: Int] = [:]
    private var scores: [Float] = []
    private var userDefined: [String] = []
    private var unknown = 0
    private var cache: [String: [Int]] = [:]

    init(model: URL) throws {
        let bytes = [UInt8](try Data(contentsOf: model))
        var position = 0
        func varint() -> Int {
            var value = 0, shift = 0
            while true {
                let byte = bytes[position]
                position += 1
                value |= Int(byte & 0x7f) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
        }
        // ModelProto field 1: repeated SentencePiece { 1: piece, 2: score (float), 3: type }.
        while position < bytes.count {
            let key = varint()
            switch key & 7 {
            case 0: _ = varint()
            case 1: position += 8
            case 5: position += 4
            default:
                let end = varint() + position
                if key >> 3 == 1 {
                    var piece = "", score: Float = 0, type = 1
                    while position < end {
                        switch varint() {
                        case 1 << 3 | 2:
                            let length = varint()
                            piece = String(decoding: bytes[position..<position + length], as: UTF8.self)
                            position += length
                        case 2 << 3 | 5:
                            score = Float(
                                bitPattern: UInt32(bytes[position]) | UInt32(bytes[position + 1]) << 8
                                    | UInt32(bytes[position + 2]) << 16 | UInt32(bytes[position + 3]) << 24)
                            position += 4
                        case 3 << 3 | 0: type = varint()
                        default: throw JudgeError.badFile(model)
                        }
                    }
                    let id = scores.count
                    scores.append(score)
                    switch type {
                    case 1: ids[piece] = id
                    case 2: unknown = id
                    case 4:
                        ids[piece] = id
                        userDefined.append(piece)
                    default: break
                    }
                }
                position = end
            }
        }
        userDefined.sort { $0.unicodeScalars.count > $1.unicodeScalars.count }
    }

    mutating func encode(_ text: String) -> [Int] {
        guard !text.isEmpty else { return [] }
        // nmt_nfkc: NFKC, and whitespace such as tabs becomes a space.
        let normal = String(
            String.UnicodeScalarView(
                text.precomposedStringWithCompatibilityMapping.unicodeScalars.map {
                    $0.properties.isWhitespace ? " " : $0
                }))
        return normal.split(separator: " ", omittingEmptySubsequences: false).flatMap { word($0) }
    }

    private mutating func word(_ word: Substring) -> [Int] {
        if let hit = cache[String(word)] { return hit }
        let scalars = Array(("▁" + word).unicodeScalars)
        var pieces: [String] = [], frozen: [Bool] = []
        var k = 0
        while k < scalars.count {
            let rest = String(String.UnicodeScalarView(scalars[k...]))
            if let user = userDefined.first(where: { rest.unicodeScalars.starts(with: $0.unicodeScalars) }) {
                pieces.append(user)
                frozen.append(true)
                k += user.unicodeScalars.count
            } else {
                pieces.append(String(scalars[k]))
                frozen.append(false)
                k += 1
            }
        }
        // Merge the best pair until none is left; ties go to the leftmost pair.
        while true {
            var best = -1
            var bestScore = -Float.infinity
            for p in 0..<max(0, pieces.count - 1) where !frozen[p] && !frozen[p + 1] {
                if let id = ids[pieces[p] + pieces[p + 1]], scores[id] > bestScore {
                    best = p
                    bestScore = scores[id]
                }
            }
            if best < 0 { break }
            pieces[best] += pieces[best + 1]
            pieces.remove(at: best + 1)
            frozen.remove(at: best + 1)
        }
        // Unknown pieces next to each other become one.
        var out: [Int] = []
        for id in pieces.map({ ids[$0] ?? unknown }) where !(id == unknown && out.last == unknown) { out.append(id) }
        cache[String(word)] = out
        return out
    }
}
