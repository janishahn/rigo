import Foundation

/// Something in a paragraph worth a look: a suggestion from the dictionary or of a name from the interview, a
/// correction, or a smoothing change.
public struct Mark: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// A pending match: of a dictionary term, or of a name from the interview.
        case suggestion(match: Int)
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
        case .suggestion: true
        }
    }
}

extension Transcript {
    /// The marks of a paragraph, in reading order.
    public func marks(in paragraph: Paragraph, tokens: [Transcript.Token]) -> [Mark] {
        var marks: [Mark] = []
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
                marks.append(Mark(kind: .correction(original: token.replaced, term: term), tokens: j..<end))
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
