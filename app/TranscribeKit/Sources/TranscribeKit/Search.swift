import Foundation

public struct Found: Identifiable, Sendable {
    public let interview: UUID
    public let text: String
    public let range: Range<String.Index>
    public let words: Range<Int>
    public let address: String
    public let time: TimeInterval
    public let speaker: String

    public init(
        interview: UUID, text: String, range: Range<String.Index>, words: Range<Int>, address: String,
        time: TimeInterval, speaker: String
    ) {
        self.interview = interview
        self.text = text
        self.range = range
        self.words = words
        self.address = address
        self.time = time
        self.speaker = speaker
    }

    public var id: String { "\(interview)/\(words.lowerBound)/\(text.distance(from: text.startIndex, to: range.lowerBound))" }

    public var before: String {
        let words = text[..<range.lowerBound].split(separator: " ", omittingEmptySubsequences: false)
        return (words.count > 5 ? "…" : "") + words.suffix(5).joined(separator: " ")
    }

    public var after: String {
        let words = text[range.upperBound...].split(separator: " ", omittingEmptySubsequences: false)
        return words.prefix(5).joined(separator: " ") + (words.count > 5 ? "…" : "")
    }
}

public extension Transcript {
    static let shortestSearch = 2

    func find(_ query: String, in interview: UUID) -> [Found] {
        guard query.count >= Self.shortestSearch else { return [] }
        var found: [Found] = []
        for paragraph in paragraphs {
            let text = text(of: paragraph)
            var next = text.range(of: query, options: .caseInsensitive)
            guard next != nil else { continue }
            let tokens = zip(text.split(whereSeparator: \.isWhitespace), tokens(of: paragraph))
            while let range = next {
                let touched = tokens.filter { $0.0.startIndex < range.upperBound && range.lowerBound < $0.0.endIndex }.map(\.1)
                let recognized = touched.map(\.recognized).filter { !$0.isEmpty }
                let words = recognized.first.flatMap { first in recognized.last.map { first.lowerBound..<$0.upperBound } }
                found.append(Found(
                    interview: interview, text: text, range: range, words: words ?? paragraph.words,
                    address: words.map { $0.count == 1 ? "w\($0.lowerBound)" : "w\($0.lowerBound)-\($0.upperBound - 1)" }
                        ?? Self.address(of: paragraph),
                    time: touched.first?.word.start ?? self.words[paragraph.words.lowerBound].start,
                    speaker: speakerName(paragraph.speaker)))
                next = text.range(of: query, options: .caseInsensitive, range: range.upperBound..<text.endIndex)
            }
        }
        return found
    }
}
