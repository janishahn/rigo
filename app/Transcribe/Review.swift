import Foundation
import TranscribeKit

extension Transcript {
    var review: [ReviewItem] {
        paragraphs.enumerated().flatMap { p, paragraph in
            let (tokens, marks) = marked(paragraph)
            return marks.map { mark in
                let text = { (range: Range<Int>) in tokens[range].map(\.word.text).joined(separator: " ") }
                return ReviewItem(
                    mark: mark, paragraph: p, time: times(of: mark, tokens: tokens).start,
                    before: text(max(0, mark.tokens.lowerBound - 4)..<mark.tokens.lowerBound),
                    text: text(mark.tokens), after: text(mark.tokens.upperBound..<min(tokens.count, mark.tokens.upperBound + 4)),
                    startsParagraph: mark.tokens.lowerBound <= 4, endsParagraph: mark.tokens.upperBound + 4 >= tokens.count)
            }
        }
    }
}

enum ReviewFilter: Hashable {
    case toCheck, changes
    case everything, suggestions, names, corrections
    case term(String)

    func shows(_ mark: Mark, in transcript: Transcript) -> Bool {
        switch (self, mark.kind) {
        case (.toCheck, _): mark.needsCheck
        case (.changes, _): !mark.needsCheck
        case (.everything, .smoothed): false
        case (.everything, _), (.corrections, .correction): true
        case (.suggestions, .suggestion(let m)): transcript.matches[m].source == .dictionary
        case (.names, .suggestion(let m)): transcript.matches[m].source == .name
        case (.term(let term), .suggestion(let m)):
            transcript.matches[m].source == .dictionary && transcript.matches[m].term == term
        case (.term(let term), .correction(_, let from)): from == term
        default: false
        }
    }
}

struct ReviewItem: Hashable {
    let mark: Mark
    let paragraph: Int
    let time: TimeInterval
    let before: String
    let text: String
    let after: String
    let startsParagraph: Bool
    let endsParagraph: Bool
}
