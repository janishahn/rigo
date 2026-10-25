// Adapted from speech-swift's CohereTranscribeTokenizer.swift (Apache License 2.0): it reads tokenizer.model itself
// instead of with speech-swift's AudioCommon, and decodes into words.

import Foundation

public struct CohereTranscribeTokenizer: Sendable {
    /// Each token's bytes, with "▁" for a space; nil for control, unknown and special tokens, which decode to nothing.
    private let pieces: [[UInt8]?]
    private let specialTokenToID: [String: Int]

    public init(modelDirectory: URL) throws {
        let specialTokenToID = try JSONDecoder().decode(
            CohereTokenizerConfig.self,
            from: Data(contentsOf: modelDirectory.appendingPathComponent("tokenizer_config.json"))
        ).addedTokensDecoder.reduce(into: [String: Int]()) { result, entry in
            if let id = Int(entry.key) { result[entry.value.content] = id }
        }
        let special = Set(specialTokenToID.values)
        self.specialTokenToID = specialTokenToID
        pieces = try Self.pieces(of: modelDirectory.appendingPathComponent("tokenizer.model")).enumerated().map {
            id, piece in
            guard !special.contains(id) else { return nil }
            switch piece.type {
            case 1, 4: return Array(piece.text.utf8)
            // Byte pieces, "<0x0A>", stand for one byte.
            case 6: return UInt8(piece.text.dropFirst(3).dropLast(), radix: 16).map { [$0] }
            default: return nil
            }
        }
    }

    public var eosTokenID: Int {
        specialTokenToID["<|endoftext|>"] ?? 0
    }

    /// The words of tokens, each with the tokens it is made of: a token that starts with "▁" starts a word.
    public func words(_ tokens: [Int]) -> [(text: String, tokens: Range<Int>)] {
        let space = Array("▁".utf8)
        var words: [(bytes: [UInt8], tokens: Range<Int>)] = []
        for (k, id) in tokens.enumerated() {
            guard id >= 0, id < pieces.count, let bytes = pieces[id] else { continue }
            if bytes.starts(with: space) || words.isEmpty {
                words.append((bytes, k..<k + 1))
            } else {
                words[words.count - 1].bytes += bytes
                words[words.count - 1].tokens = words[words.count - 1].tokens.lowerBound..<k + 1
            }
        }
        return words.compactMap { word in
            let text = String(decoding: word.bytes, as: UTF8.self).replacingOccurrences(of: "▁", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : (text, word.tokens)
        }
    }

    public func buildPromptTokens(
        language: String,
        usePunctuation: Bool = true,
        useTimestamps: Bool = false
    ) -> [Int] {
        let languageToken = Self.languageToken(for: language)
        return [
            "<|startofcontext|>",
            "<|startoftranscript|>",
            "<|emo:undefined|>",
            languageToken,
            languageToken,
            usePunctuation ? "<|pnc|>" : "<|nopnc|>",
            "<|noitn|>",
            useTimestamps ? "<|timestamp|>" : "<|notimestamp|>",
            "<|nodiarize|>",
        ].compactMap { specialTokenToID[$0] }
    }

    public static func languageToken(for language: String) -> String {
        let code = language.lowercased().split(separator: "-").first.map(String.init) ?? "en"
        let aliases: [String: String] = [
            "english": "en", "french": "fr", "german": "de", "spanish": "es",
            "italian": "it", "portuguese": "pt", "dutch": "nl", "polish": "pl",
            "greek": "el", "arabic": "ar", "japanese": "ja", "chinese": "zh",
            "vietnamese": "vi", "korean": "ko",
        ]
        let resolved = aliases[code] ?? (supportedLanguages.contains(code) ? code : "en")
        return "<|\(resolved)|>"
    }

    public static let supportedLanguages: Set<String> = [
        "en", "fr", "de", "es", "it", "pt", "nl", "pl", "el", "ar", "ja", "zh", "vi", "ko",
    ]

    /// The pieces of a SentencePiece model in the order of their ids: ModelProto field 1, repeated
    /// SentencePiece { 1: piece, 2: score, 3: type }.
    private static func pieces(of model: URL) throws -> [(text: String, type: Int)] {
        let bytes = [UInt8](try Data(contentsOf: model))
        var position = 0
        func varint() throws -> Int {
            var value = 0, shift = 0
            while position < bytes.count {
                let byte = bytes[position]
                position += 1
                value |= Int(byte & 0x7f) << shift
                if byte < 0x80 { return value }
                shift += 7
            }
            throw CohereTranscribeError.badTokenizer(model)
        }
        var pieces: [(text: String, type: Int)] = []
        while position < bytes.count {
            let key = try varint()
            switch key & 7 {
            case 0: _ = try varint()
            case 1: position += 8
            case 5: position += 4
            case 2:
                let end = try varint() + position
                guard end <= bytes.count else { throw CohereTranscribeError.badTokenizer(model) }
                if key >> 3 == 1 {
                    var text = "", type = 1
                    while position < end {
                        switch try varint() {
                        case 1 << 3 | 2:
                            let length = try varint()
                            text = String(decoding: bytes[position..<position + length], as: UTF8.self)
                            position += length
                        case 2 << 3 | 5: position += 4
                        case 3 << 3 | 0: type = try varint()
                        default: throw CohereTranscribeError.badTokenizer(model)
                        }
                    }
                    pieces.append((text, type))
                }
                position = end
            default: throw CohereTranscribeError.badTokenizer(model)
            }
        }
        return pieces
    }
}

private struct CohereTokenizerConfig: Decodable {
    struct AddedToken: Decodable { let content: String }
    let addedTokensDecoder: [String: AddedToken]

    enum CodingKeys: String, CodingKey {
        case addedTokensDecoder = "added_tokens_decoder"
    }
}
