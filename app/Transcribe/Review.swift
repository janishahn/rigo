import Foundation
import TranscribeKit

extension Transcript {
    /// Every mark of the transcript with where it is, in reading order.
    var review: [ReviewItem] {
        paragraphs.enumerated().flatMap { p, paragraph in
            let tokens = tokens(of: paragraph)
            return marks(in: paragraph, tokens: tokens).map { mark in
                let text = { (range: Range<Int>) in tokens[range].map(\.word.text).joined(separator: " ") }
                // Words the smoothing left out have no words of their own: their place is where the next word starts.
                let time = mark.tokens.lowerBound < tokens.count
                    ? tokens[mark.tokens.lowerBound].word.start : tokens.last?.word.end ?? words[paragraph.words.lowerBound].start
                return ReviewItem(
                    mark: mark, paragraph: p, time: time,
                    before: text(max(0, mark.tokens.lowerBound - 4)..<mark.tokens.lowerBound),
                    text: text(mark.tokens), after: text(mark.tokens.upperBound..<min(tokens.count, mark.tokens.upperBound + 4)),
                    startsParagraph: mark.tokens.lowerBound <= 4, endsParagraph: mark.tokens.upperBound + 4 >= tokens.count)
            }
        }
    }
}

/// Which marks Review lists, and ⌘U steps through while Review is on screen.
enum ReviewFilter: Hashable {
    /// The marks that wait for a decision: what Review lists first, and what ⌘U steps through without it.
    case toCheck
    /// Every mark but the smoothing's changes, which are many and need no check, as `rigo review list` lists them.
    case everything, uncertain, heard, suggestions, names, corrections
    /// The smoothing's applied changes.
    case smoothing
    /// Every suggestion, of a dictionary term or of a name, as Review's menu puts them.
    case allSuggestions
    /// A dictionary term's suggestions and the corrections it made.
    case term(String)

    func shows(_ mark: Mark, in transcript: Transcript) -> Bool {
        switch (self, mark.kind) {
        case (.toCheck, _): mark.needsCheck
        case (.everything, .smoothed): false
        case (.everything, _), (.uncertain, .uncertain), (.heard, .heard), (.corrections, .correction), (.smoothing, .smoothed): true
        case (.allSuggestions, .suggestion): true
        case (.suggestions, .suggestion(let m)): transcript.matches[m].source == .dictionary
        case (.names, .suggestion(let m)): transcript.matches[m].source == .name
        case (.term(let term), .suggestion(let m)):
            transcript.matches[m].source == .dictionary && transcript.matches[m].term == term
        case (.term(let term), .correction(_, let from)): from == term
        default: false
        }
    }
}

/// A mark with its place and the words around it, for the review list.
struct ReviewItem: Identifiable, Hashable {
    let mark: Mark
    let paragraph: Int
    let time: TimeInterval
    let before: String
    let text: String
    let after: String
    let startsParagraph: Bool
    let endsParagraph: Bool

    var id: String { "\(paragraph).\(mark.tokens.lowerBound)" }
}
