import Foundation

/// The model's tokenizer as Hugging Face's `tokenizers` runs its `tokenizer.json`: added tokens split out of the text,
/// SentencePiece's normalization (a precompiled character map, "▁" before the text and for spaces), BPE over the whole
/// text with byte fallback; decoding replaces "▁" with spaces, joins byte pieces and strips one leading space.
/// Pieces are compared by code points, as Python and Rust do, never by Swift's canonical equivalence.
public struct Tokenizer: Sendable {
    let pieces: [String]
    let special: [Bool]
    /// Whether a piece starts with "▁", which starts a word.
    let startsWord: [Bool]
    /// The label of a piece in the word timestamp head's CTC vocabulary; `noLabel` if nothing of it is left there,
    /// `outsideLabels` if its normalized form isn't in it.
    let ctcLabel: [Int]
    /// The CTC vocabulary's size; its blank is this label.
    let ctcCount: Int
    private let ids: [[UInt8]: Int]
    private let scalarIds: [UInt32: Int]
    private let byteIds: [Int]
    /// Byte of a byte fallback piece ("<0x41>"), else -1.
    private let byteValue: [Int]
    /// Rank and merged id of a pair of ids, keyed by `left << 32 | right`.
    private let merges: [Int: (rank: Int, merged: Int)]
    /// The added tokens' UTF-8, longest first.
    private let added: [(bytes: [UInt8], id: Int)]
    private let charsmap: Charsmap

    static let noLabel = -1
    static let outsideLabels = -2

    public init(file: URL) throws {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        guard let model = json?["model"] as? [String: Any], model["type"] as? String == "BPE",
            model["byte_fallback"] as? Bool == true, let vocab = model["vocab"] as? [String: Int],
            let mergeList = model["merges"] as? [[String]], let addedList = json?["added_tokens"] as? [[String: Any]],
            let normalizer = json?["normalizer"] as? [String: Any],
            let steps = normalizer["normalizers"] as? [[String: Any]], steps.count == 3,
            let map = steps[0]["precompiled_charsmap"] as? String, let mapData = Data(base64Encoded: map)
        else { throw CohereTranscribe2Error.badTokenizer(file) }
        var pieces = [String](repeating: "", count: vocab.count)
        var ids: [[UInt8]: Int] = [:]
        for (piece, id) in vocab {
            guard id >= 0, id < vocab.count, ids.updateValue(id, forKey: Array(piece.utf8)) == nil else {
                throw CohereTranscribe2Error.badTokenizer(file)
            }
            pieces[id] = piece
        }
        var special = [Bool](repeating: false, count: pieces.count)
        var added: [(bytes: [UInt8], id: Int)] = []
        for token in addedList {
            guard let id = token["id"] as? Int, let content = token["content"] as? String,
                ids[Array(content.utf8)] == id, token["normalized"] as? Bool == false, content.hasPrefix("<")
            else { throw CohereTranscribe2Error.badTokenizer(file) }
            special[id] = token["special"] as? Bool == true
            added.append((Array(content.utf8), id))
        }
        added.sort { $0.bytes.count > $1.bytes.count }
        var scalarIds: [UInt32: Int] = [:]
        var byteValue = [Int](repeating: -1, count: pieces.count)
        var startsWord = [Bool](repeating: false, count: pieces.count)
        for (id, piece) in pieces.enumerated() {
            let scalars = piece.unicodeScalars
            if scalars.count == 1, let scalar = scalars.first { scalarIds[scalar.value] = id }
            startsWord[id] = scalars.first == "▁"
            let utf8 = Array(piece.utf8)
            if utf8.count == 6, utf8.starts(with: Array("<0x".utf8)), utf8[5] == UInt8(ascii: ">"),
                let byte = UInt8(String(decoding: utf8[3..<5], as: UTF8.self), radix: 16)
            {
                byteValue[id] = Int(byte)
            }
        }
        // Every byte has its piece, so no character is unknown.
        let byteIds = (0..<256).compactMap { ids[Array(String(format: "<0x%02X>", $0).utf8)] }
        guard byteIds.count == 256 else { throw CohereTranscribe2Error.badTokenizer(file) }
        var merges: [Int: (rank: Int, merged: Int)] = [:]
        for (rank, merge) in mergeList.enumerated() {
            guard merge.count == 2, let left = ids[Array(merge[0].utf8)], let right = ids[Array(merge[1].utf8)],
                let merged = ids[Array((merge[0] + merge[1]).utf8)]
            else { throw CohereTranscribe2Error.badTokenizer(file) }
            merges[left << 32 | right] = (rank, merged)  // a later duplicate wins, as in `tokenizers`
        }
        // mlx-audio's WordAligner: "<unk>" is label 0, then each new normalized piece of the non-special pieces in order.
        var labels: [[UInt8]: Int] = [Array("<unk>".utf8): 0]
        var normalizedPieces: [[UInt8]] = []
        for (id, piece) in pieces.enumerated() {
            let normalized = Array(Alignment.normalize(piece: piece).utf8)
            normalizedPieces.append(normalized)
            if !special[id], !normalized.isEmpty, labels[normalized] == nil { labels[normalized] = labels.count }
        }
        var ctcLabel = [Int](repeating: Self.noLabel, count: pieces.count)
        for id in pieces.indices where !normalizedPieces[id].isEmpty {
            ctcLabel[id] = labels[normalizedPieces[id]] ?? Self.outsideLabels
        }
        if let unknown = ids[Array("<unk>".utf8)] { ctcLabel[unknown] = 0 }
        self.pieces = pieces
        self.special = special
        self.startsWord = startsWord
        self.ctcLabel = ctcLabel
        ctcCount = labels.count
        self.ids = ids
        self.scalarIds = scalarIds
        self.byteIds = byteIds
        self.byteValue = byteValue
        self.merges = merges
        self.added = added
        charsmap = try Charsmap(mapData, file: file)
    }

    public func piece(_ id: Int) -> String { pieces[id] }

    public func id(_ piece: String) -> Int? { ids[Array(piece.utf8)] }

    /// The text of tokens without the special ones (`decode(ids, skip_special_tokens=True)`).
    public func decode(_ ids: [Int]) -> String { decode(ids, skipSpecial: true) }

    func decode(_ ids: [Int], skipSpecial: Bool) -> String {
        var text = ""
        var bytes: [UInt8] = []
        for id in ids where !(skipSpecial && special[id]) {
            if byteValue[id] >= 0 {
                bytes.append(UInt8(byteValue[id]))
                continue
            }
            if !bytes.isEmpty {
                text += String(validating: bytes, as: UTF8.self) ?? String(repeating: "\u{FFFD}", count: bytes.count)
                bytes.removeAll(keepingCapacity: true)
            }
            var piece = String.UnicodeScalarView()
            for scalar in pieces[id].unicodeScalars { piece.append(scalar == "▁" ? " " : scalar) }
            text.unicodeScalars += piece
        }
        if !bytes.isEmpty {
            text += String(validating: bytes, as: UTF8.self) ?? String(repeating: "\u{FFFD}", count: bytes.count)
        }
        if text.unicodeScalars.first == " " { text.unicodeScalars.removeFirst() }
        return text
    }

    /// The ids of a text (`encode(text, add_special_tokens=False)`): added tokens matched leftmost-longest in the raw
    /// text, the stretches between them encoded on their own.
    func encode(_ text: String) -> [Int] {
        let bytes = Array(text.utf8)
        var result: [Int] = []
        var stretch = 0
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "<"),
                let token = added.first(where: { bytes[index...].starts(with: $0.bytes) })
            {
                encode(stretch: bytes[stretch..<index], into: &result)
                result.append(token.id)
                index += token.bytes.count
                stretch = index
            } else {
                index += 1
            }
        }
        encode(stretch: bytes[stretch...], into: &result)
        return result
    }

    private func encode(stretch: ArraySlice<UInt8>, into result: inout [Int]) {
        guard !stretch.isEmpty else { return }
        let normalized = charsmap.normalize(String(decoding: stretch, as: UTF8.self))
        guard !normalized.isEmpty else { return }
        var symbols = [scalarIds[0x2581]!]
        for scalar in normalized.unicodeScalars {
            if let id = scalarIds[scalar == " " ? 0x2581 : scalar.value] {
                symbols.append(id)
            } else {
                for byte in String(scalar).utf8 { symbols.append(byteIds[Int(byte)]) }
            }
        }
        // Merge the pair of the lowest rank, the leftmost of equals, until no pair merges.
        var ranks = [Int](repeating: .max, count: symbols.count)
        for index in 0..<symbols.count - 1 {
            ranks[index] = merges[symbols[index] << 32 | symbols[index + 1]]?.rank ?? .max
        }
        while true {
            var best = -1, bestRank = Int.max
            for index in 0..<symbols.count - 1 where ranks[index] < bestRank {
                best = index
                bestRank = ranks[index]
            }
            guard best >= 0 else { break }
            symbols[best] = merges[symbols[best] << 32 | symbols[best + 1]]!.merged
            symbols.remove(at: best + 1)
            ranks.remove(at: best + 1)
            ranks[best] = best + 1 < symbols.count ? merges[symbols[best] << 32 | symbols[best + 1]]?.rank ?? .max : .max
            if best > 0 { ranks[best - 1] = merges[symbols[best - 1] << 32 | symbols[best]]?.rank ?? .max }
        }
        result += symbols
    }
}

/// SentencePiece's precompiled normalization map: a double-array trie from UTF-8 strings to offsets of replacements.
/// As `tokenizers` applies it, a grapheme shorter than 6 bytes with a match is replaced as a whole by the replacement of
/// its shortest matching prefix; otherwise each of its characters is.
private struct Charsmap: Sendable {
    let trie: [UInt32]
    let normalized: [UInt8]

    init(_ data: Data, file: URL) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { throw CohereTranscribe2Error.badTokenizer(file) }
        let size = Int(bytes[0]) | Int(bytes[1]) << 8 | Int(bytes[2]) << 16 | Int(bytes[3]) << 24
        guard size % 4 == 0, 4 + size <= bytes.count else { throw CohereTranscribe2Error.badTokenizer(file) }
        trie = stride(from: 4, to: 4 + size, by: 4).map {
            UInt32(bytes[$0]) | UInt32(bytes[$0 + 1]) << 8 | UInt32(bytes[$0 + 2]) << 16 | UInt32(bytes[$0 + 3]) << 24
        }
        normalized = Array(bytes[(4 + size)...])
    }

    func normalize(_ text: String) -> String {
        var result: [UInt8] = []
        result.reserveCapacity(text.utf8.count)
        for grapheme in text {
            if grapheme.utf8.count < 6, let replacement = transform(grapheme.utf8) {
                result += replacement
                continue
            }
            for scalar in grapheme.unicodeScalars {
                if let replacement = transform(String(scalar).utf8) {
                    result += replacement
                } else {
                    result += String(scalar).utf8
                }
            }
        }
        return String(decoding: result, as: UTF8.self)
    }

    /// The replacement of the shortest prefix of `chunk` in the trie (Darts' common prefix search).
    private func transform(_ chunk: some Sequence<UInt8>) -> ArraySlice<UInt8>? {
        var position = Self.offset(trie[0])
        for byte in chunk {
            guard byte != 0 else { break }
            position ^= Int(byte)
            guard position < trie.count else { return nil }
            let unit = trie[position]
            guard unit & (1 << 31 | 0xFF) == UInt32(byte) else { return nil }
            position ^= Self.offset(unit)
            if (unit >> 8) & 1 == 1 {
                let start = Int(trie[position] & ((1 << 31) - 1))
                var end = start
                while end < normalized.count, normalized[end] != 0 { end += 1 }
                return normalized[start..<end]
            }
        }
        return nil
    }

    private static func offset(_ unit: UInt32) -> Int {
        Int((unit >> 10) << ((unit & (1 << 9)) >> 6))
    }
}
