import Foundation
import TranscribeKit

extension Transcript {
    /// Words recognized with less confidence than this may be wrong. Alone, on the interview test set (48 minutes,
    /// corrected by hand), 0.5 marks about 120 words per 45 minutes, 40 % of which are wrong: a fifth of all wrong
    /// words (at 0.6: 320, three quarters of them right). With the second opinion only the words Apple heard
    /// differently are marked, and 0.6 marks about as many, half of them wrong.
    var uncertainBelow: Float { alternatives == nil ? 0.5 : 0.6 }

    /// Whether a recognized word may be wrong: below the cut-off and not confirmed, and, with a second opinion, where
    /// it heard differently or nothing and that is still open.
    func isUncertain(_ word: Int) -> Bool {
        guard words[word].confidence < uncertainBelow, !confirmed.contains(word) else { return false }
        guard let alternatives else { return true }
        return alternatives.contains { $0.words.contains(word) && $0.state == .pending }
    }
}

/// Something in a paragraph worth a look: an uncertain word, a suggestion from the dictionary or of a name from the
/// interview, words the second opinion heard differently, or a correction.
struct Mark: Hashable {
    enum Kind: Hashable {
        /// Recognized words with little confidence: one word, or the words of a difference the second opinion heard
        /// where the judge rejects what it heard, with the lowest confidence among them.
        case uncertain(words: Range<Int>, confidence: Float)
        /// A pending match: of a dictionary term, or of a name from the interview.
        case suggestion(match: Int)
        /// Uncertain words the second opinion heard differently: a pending alternative that is a proposal.
        case heard(alternative: Int)
        /// Changed words, with the recognized text they replaced (empty when words were added), and the term whose
        /// accepted dictionary match made the change.
        case correction(original: String, term: String?)
    }

    let kind: Kind
    /// The marked words, as indices into the paragraph's tokens.
    let tokens: Range<Int>

    var needsCheck: Bool {
        if case .correction = kind { false } else { true }
    }

    /// Whether it offers other words to put in.
    var proposes: Bool {
        switch kind {
        case .suggestion, .heard: true
        case .uncertain, .correction: false
        }
    }
}

extension Transcript {
    /// The marks of a paragraph, in reading order.
    func marks(in paragraph: Paragraph, tokens: [Transcript.Token]) -> [Mark] {
        var marks: [Mark] = []
        // The second opinion's open differences in the paragraph, and whether a word is uncertain with them.
        let open = alternatives.map { all in all.indices.filter { all[$0].state == .pending && all[$0].words.overlaps(paragraph.words) } }
        let uncertain = { (word: Int) in
            self.words[word].confidence < self.uncertainBelow && !self.confirmed.contains(word)
                && open.map { $0.contains { self.alternatives![$0].words.contains(word) } } ?? true
        }
        var j = 0
        while j < tokens.count {
            let token = tokens[j]
            if token.changed {
                var end = j + 1
                while end < tokens.count, tokens[end].changed, tokens[end].recognized == token.recognized { end += 1 }
                let text = tokens[j..<end].map(\.word.text).joined(separator: " ")
                let term = matches.first {
                    $0.source == .dictionary && $0.state == .accepted && $0.words == token.recognized && $0.text == text
                }?.term
                let original = words[token.recognized].map(\.text).joined(separator: " ")
                marks.append(Mark(kind: .correction(original: original, term: term), tokens: j..<end))
                j = end
                continue
            }
            if let m = matches.firstIndex(where: { $0.state == .pending && $0.words.lowerBound == token.recognized.lowerBound }),
                j + matches[m].words.count <= tokens.count,
                tokens[j..<j + matches[m].words.count].enumerated().allSatisfy({
                    !$1.changed && $1.recognized.lowerBound == token.recognized.lowerBound + $0
                })
            {
                marks.append(Mark(kind: .suggestion(match: m), tokens: j..<j + matches[m].words.count))
                j += matches[m].words.count
                continue
            }
            // What the second opinion heard differently, over words that include an uncertain one: a proposal, or,
            // where the judge rejects it, the words marked together.
            let word = token.recognized.lowerBound
            if let a = open?.first(where: { !alternatives![$0].text.isEmpty && alternatives![$0].words.lowerBound == word }),
                let alternative = alternatives?[a], j + alternative.words.count <= tokens.count,
                tokens[j..<j + alternative.words.count].enumerated().allSatisfy({
                    !$1.changed && $1.recognized.lowerBound == word + $0
                }),
                alternative.words.contains(where: uncertain),
                !matches.contains(where: { $0.state == .pending && $0.words.overlaps(alternative.words) })
            {
                let kind =
                    alternative.isProposal
                    ? Mark.Kind.heard(alternative: a)
                    : .uncertain(words: alternative.words, confidence: words[alternative.words].map(\.confidence).min()!)
                marks.append(Mark(kind: kind, tokens: j..<j + alternative.words.count))
                j += alternative.words.count
                continue
            }
            if uncertain(word) {
                marks.append(Mark(
                    kind: .uncertain(words: word..<word + 1, confidence: token.word.confidence),
                    tokens: j..<j + 1))
            }
            j += 1
        }
        return marks
    }

    /// Every mark of the transcript with where it is, in reading order.
    var review: [ReviewItem] {
        paragraphs.enumerated().flatMap { p, paragraph in
            let tokens = tokens(of: paragraph)
            return marks(in: paragraph, tokens: tokens).map { mark in
                let text = { (range: Range<Int>) in tokens[range].map(\.word.text).joined(separator: " ") }
                return ReviewItem(
                    mark: mark, paragraph: p, time: tokens[mark.tokens.lowerBound].word.start,
                    before: text(max(0, mark.tokens.lowerBound - 4)..<mark.tokens.lowerBound),
                    text: text(mark.tokens), after: text(mark.tokens.upperBound..<min(tokens.count, mark.tokens.upperBound + 4)),
                    startsParagraph: mark.tokens.lowerBound <= 4, endsParagraph: mark.tokens.upperBound + 4 >= tokens.count)
            }
        }
    }

    /// The colour of a speaker, as an index into `Palette.speakers`.
    func colorIndex(of speaker: Int) -> Int {
        (speaker < speakerColors.count ? speakerColors[speaker] : nil) ?? speaker % Palette.speakers.count
    }
}

/// Which marks Review lists, and ⌘U steps through while Review is on screen.
enum ReviewFilter: Hashable {
    case everything, uncertain, heard, suggestions, names, corrections
    /// A dictionary term's suggestions and the corrections it made.
    case term(String)

    func shows(_ mark: Mark, in transcript: Transcript) -> Bool {
        switch (self, mark.kind) {
        case (.everything, _), (.uncertain, .uncertain), (.heard, .heard), (.corrections, .correction): true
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
