import Foundation

public struct Mark: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case suggestion(match: Int)
        case correction(original: String, term: String?)
        case smoothed(change: Int)
    }

    public let kind: Kind
    public let tokens: Range<Int>
    public let recognized: Range<Int>
    public internal(set) var address: String

    public var needsCheck: Bool {
        switch kind {
        case .correction, .smoothed: false
        case .suggestion: true
        }
    }
}

extension Transcript {
    public func marked(_ paragraph: Paragraph) -> (tokens: [Token], marks: [Mark]) {
        let (tokens, corrections) = edited(paragraph)
        var marks = corrections
        if corrections.count > 1 {
            let grouped = Dictionary(grouping: corrections.indices) { corrections[$0].address }
            for indices in grouped.values where indices.count > 1 {
                for (n, i) in indices.enumerated() { marks[i].address += ".\(n + 1)" }
            }
        }
        var j = 0
        while j < tokens.count {
            let token = tokens[j]
            if let c = token.smoothed {
                var end = j + 1
                while end < tokens.count, tokens[end].smoothed == c { end += 1 }
                if !tokens[..<j].contains(where: { $0.smoothed == c }) {
                    let words = smoothing!.changes[c].words
                    marks.append(Mark(kind: .smoothed(change: c), tokens: j..<end, recognized: words, address: "r" + Self.span(words)))
                }
                j = end
                continue
            }
            if let m = matches.firstIndex(where: { $0.state == .pending && $0.words.lowerBound == token.recognized.lowerBound }),
                j + matches[m].words.count <= tokens.count,
                tokens[j..<j + matches[m].words.count].enumerated().allSatisfy({
                    !$1.changed && $1.smoothed == nil && $1.recognized.lowerBound == token.recognized.lowerBound + $0
                })
            {
                let words = matches[m].words
                marks.append(Mark(kind: .suggestion(match: m), tokens: j..<j + words.count, recognized: words, address: "s" + Self.span(words)))
                j += matches[m].words.count
                continue
            }
            j += 1
        }
        for (c, change) in smoothing?.changes.enumerated() ?? [].enumerated()
        where change.state == .applied && change.text.isEmpty && paragraph.words.contains(change.words.lowerBound)
            && paragraph.words.contains(change.words.upperBound - 1) && !tokens.contains(where: { $0.recognized.overlaps(change.words) })
        {
            let at = tokens.firstIndex { !$0.recognized.isEmpty && $0.recognized.lowerBound >= change.words.upperBound } ?? tokens.count
            marks.append(Mark(kind: .smoothed(change: c), tokens: at..<at, recognized: change.words, address: "r" + Self.span(change.words)))
        }
        marks.sort { ($0.tokens.lowerBound, $0.recognized.lowerBound) < ($1.tokens.lowerBound, $1.recognized.lowerBound) }
        return (tokens, marks)
    }

    public func times(of mark: Mark, tokens: [Token]) -> (start: TimeInterval, end: TimeInterval) {
        if case .correction = mark.kind, let first = mark.tokens.first, let last = mark.tokens.last {
            return (tokens[first].word.start, tokens[last].word.end)
        }
        return (words[mark.recognized.lowerBound].start, words[mark.recognized.upperBound - 1].end)
    }

    public func smoothing(_ c: Int) -> (before: String, kind: Smoother.Kind) {
        let change = smoothing!.changes[c]
        let kept = kept(change.words).map(\.text)
        let before = kept.isEmpty ? words[change.words].map(\.text) : kept
        return (before.joined(separator: " "), Smoother.kind(before, change.text.split(whereSeparator: \.isWhitespace).map(String.init)))
    }

    public static let colorCount = 6

    public func colorIndex(of speaker: Int) -> Int {
        (speaker < speakerColors.count ? speakerColors[speaker] : nil) ?? speaker % Self.colorCount
    }
}
