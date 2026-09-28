import Foundation

/// A transcribed recording: its words, each with a speaker, and the speaker turns the speakers came from.
/// Speakers are numbered from 0 in the order they first speak.
public struct Transcript: Codable, Sendable, Equatable {
    /// The recording's file name.
    public var recording: String
    public var duration: TimeInterval
    public var words: [Word]
    public var turns: [Turn]

    public struct Word: Codable, Sendable, Equatable {
        public var text: String
        public var start: TimeInterval
        public var end: TimeInterval
        /// The lowest confidence of the word's tokens, from 0 to 1.
        public var confidence: Float
        public var speaker: Int
    }

    public struct Turn: Codable, Sendable, Equatable {
        public var speaker: Int
        public var start: TimeInterval
        public var end: TimeInterval
    }

    public struct Paragraph: Sendable, Equatable {
        public var speaker: Int
        public var words: Range<Int>
    }

    /// Paragraphs for reading: a new one at each change of speaker, and after a sentence that ends with a pause of
    /// 2 s or more, so long answers do not become one block.
    public var paragraphs: [Paragraph] {
        var paragraphs: [Paragraph] = []
        for (i, word) in words.enumerated() {
            if let last = paragraphs.last, last.speaker == word.speaker,
                !(word.start - words[i - 1].end >= 2 && words[i - 1].text.last.map(".?!".contains) == true)
            {
                paragraphs[paragraphs.count - 1].words = last.words.lowerBound..<i + 1
            } else {
                paragraphs.append(Paragraph(speaker: word.speaker, words: i..<i + 1))
            }
        }
        return paragraphs
    }
}
