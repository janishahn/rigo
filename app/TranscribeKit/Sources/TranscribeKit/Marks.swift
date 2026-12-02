import Foundation

extension Transcript {
    /// Without a second opinion, words recognized with less confidence than this may be wrong. On the interview test
    /// set (48 minutes, corrected by hand), 0.5 marks about 45 words per 45 minutes, 56 % of which are wrong: a ninth of
    /// all wrong words (at 0.6: 200, seven in ten of them right).
    public static let uncertainBelow: Float = 0.5

    /// Whether a recognized word may be wrong: not confirmed, and below the cut-off, or, with a second opinion, in an
    /// open difference it heard that needs a check.
    public func isUncertain(_ word: Int) -> Bool {
        guard !confirmed.contains(word) else { return false }
        guard let alternatives else { return words[word].confidence < Self.uncertainBelow }
        return alternatives.contains { $0.words.contains(word) && $0.state == .pending && needsCheck($0) }
    }

    /// Whether the words of a difference the second opinion heard are worth a check, by a score fit on the benchmark's
    /// public interview sample: they are likelier wrong the lower their lowest confidence, the likelier the judge finds
    /// what was heard instead, the more words differ, and when the spell checker rejects one of them; less so where
    /// nothing was heard. Its cut-off favours marks worth checking over covering more wrong words: with Cohere on or
    /// off, about nine in ten marks are on wrong words on the public sample and the phone sets, 60 to 66 marks per 45
    /// minutes on the public sample. Without the judge's margin, whether a word is below 0.6 confidence.
    public func needsCheck(_ alternative: Alternative) -> Bool {
        let confidence = Double(words[alternative.words].map(\.confidence).min()!)
        guard let margin = alternative.margin else { return confidence < 0.6 }
        let p = min(max(confidence, 0.001), 0.999)
        let score =
            1.478 - 0.378 * log(p / (1 - p)) + 0.080 * min(max(margin, -15), 5)
            - (alternative.text.isEmpty ? 0.615 : 0) + 1.118 * log(Double(alternative.words.count))
            + (alternative.misspelled ? 1.212 : 0)
        return score >= 2.2
    }
}

/// Something in a paragraph worth a look: an uncertain word, a suggestion from the dictionary or of a name from the
/// interview, words the second opinion heard differently, or a correction.
public struct Mark: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// Recognized words that may be wrong: one word, or the words of a difference the second opinion heard where
        /// it heard nothing, the judge rejects what it heard, or Cohere wrote the words, with the lowest confidence
        /// among them.
        case uncertain(words: Range<Int>, confidence: Float)
        /// A pending match: of a dictionary term, or of a name from the interview.
        case suggestion(match: Int)
        /// Uncertain words the second opinion heard differently: a pending alternative that is a proposal, on words
        /// Parakeet wrote.
        case heard(alternative: Int)
        /// Changed words, with the recognized text they replaced (empty when words were added), and the term whose
        /// accepted dictionary match made the change.
        case correction(original: String, term: String?)
        /// An applied smoothing change: the words that read from it, or none where it left words out.
        case smoothed(change: Int)
    }

    public let kind: Kind
    /// The marked words, as indices into the paragraph's tokens.
    public let tokens: Range<Int>

    public init(kind: Kind, tokens: Range<Int>) {
        self.kind = kind
        self.tokens = tokens
    }

    public var needsCheck: Bool {
        switch kind {
        case .correction, .smoothed: false
        case .uncertain, .suggestion, .heard: true
        }
    }

    /// Whether it offers other words to put in.
    public var proposes: Bool {
        switch kind {
        case .suggestion, .heard: true
        case .uncertain, .correction, .smoothed: false
        }
    }
}

extension Transcript {
    /// The marks of a paragraph, in reading order.
    public func marks(in paragraph: Paragraph, tokens: [Transcript.Token]) -> [Mark] {
        var marks: [Mark] = []
        // The second opinion's open differences in the paragraph that need a check, and whether a word is uncertain.
        let open = alternatives.map { all in
            all.indices.filter {
                all[$0].state == .pending && all[$0].words.overlaps(paragraph.words) && needsCheck(all[$0])
            }
        }
        let uncertain = { (word: Int) in
            !self.confirmed.contains(word)
                && open.map { $0.contains { self.alternatives![$0].words.contains(word) } }
                    ?? (self.words[word].confidence < Self.uncertainBelow)
        }
        var j = 0
        while j < tokens.count {
            let token = tokens[j]
            if let c = token.smoothed {
                var end = j + 1
                while end < tokens.count, tokens[end].smoothed == c { end += 1 }
                // Where words typed between split a change's words, its first words carry its mark.
                if !tokens[..<j].contains(where: { $0.smoothed == c }) {
                    marks.append(Mark(kind: .smoothed(change: c), tokens: j..<end))
                }
                j = end
                continue
            }
            if token.changed {
                var end = j + 1
                while end < tokens.count, tokens[end].changed, tokens[end].recognized == token.recognized { end += 1 }
                let text = tokens[j..<end].map(\.word.text).joined(separator: " ")
                let term = matches.first {
                    $0.source == .dictionary && $0.state == .accepted && $0.words == token.recognized && $0.text == text
                }?.term
                let original = base(paragraph.words).filter {
                    !$0.recognized.isEmpty && token.recognized.contains($0.recognized.lowerBound)
                }.map(\.word.text).joined(separator: " ")
                marks.append(Mark(kind: .correction(original: original, term: term), tokens: j..<end))
                j = end
                continue
            }
            if let m = matches.firstIndex(where: { $0.state == .pending && $0.words.lowerBound == token.recognized.lowerBound }),
                j + matches[m].words.count <= tokens.count,
                tokens[j..<j + matches[m].words.count].enumerated().allSatisfy({
                    !$1.changed && $1.smoothed == nil && $1.recognized.lowerBound == token.recognized.lowerBound + $0
                })
            {
                marks.append(Mark(kind: .suggestion(match: m), tokens: j..<j + matches[m].words.count))
                j += matches[m].words.count
                continue
            }
            // What the second opinion heard differently, where that needs a check: a proposal, or, where it heard
            // nothing, the judge rejects what it heard, or Cohere wrote the words (there Apple's words are seldom
            // right), the words marked together.
            let word = token.recognized.lowerBound
            if let a = open?.first(where: { alternatives![$0].words.lowerBound == word }),
                let alternative = alternatives?[a], j + alternative.words.count <= tokens.count,
                tokens[j..<j + alternative.words.count].enumerated().allSatisfy({
                    !$1.changed && $1.smoothed == nil && $1.recognized.lowerBound == word + $0
                }),
                !alternative.words.contains(where: confirmed.contains),
                !matches.contains(where: { $0.state == .pending && $0.words.overlaps(alternative.words) })
            {
                let kind =
                    alternative.isProposal && !words[alternative.words].contains(where: \.retranscribed)
                    ? Mark.Kind.heard(alternative: a)
                    : .uncertain(words: alternative.words, confidence: words[alternative.words].map(\.confidence).min()!)
                marks.append(Mark(kind: kind, tokens: j..<j + alternative.words.count))
                j += alternative.words.count
                continue
            }
            if uncertain(word) {
                // A difference that does not fit as a whole (it goes on in the next paragraph, or some of its words
                // were changed, confirmed, left out or suggested otherwise): its uncertain words in a row, marked
                // together.
                let suggested = { (word: Int) in
                    self.matches.contains { $0.state == .pending && $0.words.contains(word) }
                }
                var end = j + 1
                if let a = open?.first(where: { alternatives![$0].words.contains(word) }), !suggested(word) {
                    while end < tokens.count, !tokens[end].changed, tokens[end].smoothed == nil,
                        tokens[end].recognized.lowerBound == word + end - j,
                        alternatives![a].words.contains(word + end - j), uncertain(word + end - j),
                        !suggested(word + end - j)
                    {
                        end += 1
                    }
                }
                let marked = word..<word + end - j
                marks.append(Mark(
                    kind: .uncertain(words: marked, confidence: words[marked].map(\.confidence).min()!),
                    tokens: j..<end))
                j = end
                continue
            }
            j += 1
        }
        // Words the smoothing left out are marked where they were, between the words around them, unless they were
        // typed back.
        for (c, change) in smoothing?.changes.enumerated() ?? [].enumerated()
        where change.state == .applied && change.text.isEmpty && paragraph.words.contains(change.words.lowerBound)
            && paragraph.words.contains(change.words.upperBound - 1) && !tokens.contains(where: { $0.recognized.overlaps(change.words) })
        {
            let at = tokens.firstIndex { !$0.recognized.isEmpty && $0.recognized.lowerBound >= change.words.upperBound } ?? tokens.count
            marks.insert(Mark(kind: .smoothed(change: c), tokens: at..<at), at: marks.firstIndex { $0.tokens.lowerBound >= at } ?? marks.count)
        }
        return marks
    }

    /// What a smoothing change does: the text without corrections it replaced (`cleaned(_:)`), and its kind.
    public func smoothing(_ c: Int) -> (before: String, kind: Smoother.Kind) {
        let change = smoothing!.changes[c]
        let kept = kept(change.words).map(\.text)
        let before = kept.isEmpty ? words[change.words].map(\.text) : kept
        return (before.joined(separator: " "), Smoother.kind(before, change.text.split(whereSeparator: \.isWhitespace).map(String.init)))
    }

    /// How many colours speakers can have: `Palette.speakers` in the app.
    public static let colorCount = 6

    /// The colour of a speaker, as an index into `Palette.speakers`.
    public func colorIndex(of speaker: Int) -> Int {
        (speaker < speakerColors.count ? speakerColors[speaker] : nil) ?? speaker % Self.colorCount
    }
}
