import Foundation

/// A transcribed recording: the recognized words, each with a speaker, the speaker turns the speakers came from, and
/// the user's corrections on top. Speakers are numbered from 0 in the order they first speak.
public struct Transcript: Codable, Sendable, Equatable {
    /// The recording's file name.
    public var recording: String
    /// A security-scoped bookmark to the recording, made by the app; nil for transcripts made elsewhere.
    public var recordingBookmark: Data?
    public var duration: TimeInterval
    /// The words as recognized. Corrections never change them; they are in `edits`.
    public var words: [Word]
    public var turns: [Turn]
    /// Names given to the speakers, by speaker number; nil for a speaker without a name.
    public var speakerNames: [String?]
    /// Corrected paragraphs.
    public var edits: [Edit]

    public struct Word: Codable, Sendable, Equatable {
        public var text: String
        public var start: TimeInterval
        public var end: TimeInterval
        /// The lowest confidence of the word's tokens, from 0 to 1; 1 for a word the user typed.
        public var confidence: Float
        public var speaker: Int
    }

    public struct Turn: Codable, Sendable, Equatable {
        public var speaker: Int
        public var start: TimeInterval
        public var end: TimeInterval
    }

    /// The corrected text of the paragraph made of the recognized words `words`.
    public struct Edit: Codable, Sendable, Equatable {
        public var words: Range<Int>
        public var text: String

        public init(words: Range<Int>, text: String) {
            self.words = words
            self.text = text
        }
    }

    public struct Paragraph: Sendable, Equatable {
        public var speaker: Int
        /// The recognized words of the paragraph.
        public var words: Range<Int>
    }

    public init(recording: String, duration: TimeInterval, words: [Word], turns: [Turn]) {
        self.recording = recording
        self.duration = duration
        self.words = words
        self.turns = turns
        speakerNames = []
        edits = []
    }

    // Transcripts written before names, edits and bookmarks existed have none.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recording = try c.decode(String.self, forKey: .recording)
        recordingBookmark = try c.decodeIfPresent(Data.self, forKey: .recordingBookmark)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        words = try c.decode([Word].self, forKey: .words)
        turns = try c.decode([Turn].self, forKey: .turns)
        speakerNames = try c.decodeIfPresent([String?].self, forKey: .speakerNames) ?? []
        edits = try c.decodeIfPresent([Edit].self, forKey: .edits) ?? []
    }

    public var speakerCount: Int { (words.map(\.speaker).max() ?? -1) + 1 }

    public func speakerName(_ speaker: Int) -> String {
        (speaker < speakerNames.count ? speakerNames[speaker] : nil) ?? "Speaker \(speaker + 1)"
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

    /// The paragraph's text: the correction if there is one, else the recognized words.
    public func text(of paragraph: Paragraph) -> String {
        edits.first { $0.words == paragraph.words }?.text
            ?? words[paragraph.words].map(\.text).joined(separator: " ")
    }

    /// The paragraph's words with their times. In a corrected paragraph, words the user left unchanged keep their
    /// recognized times and confidence; new words share the time between their unchanged neighbours and count as
    /// certain.
    public func words(of paragraph: Paragraph) -> [Word] {
        let recognized = words[paragraph.words]
        guard let edit = edits.first(where: { $0.words == paragraph.words }) else { return Array(recognized) }
        let typed = edit.text.split(whereSeparator: \.isWhitespace).map(String.init)
        // The recognized word each typed word keeps, found by a diff of the two texts.
        var kept = [Int?](repeating: nil, count: typed.count)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in typed.difference(from: recognized.map(\.text)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var old = 0
        for new in typed.indices where !inserted.contains(new) {
            while removed.contains(old) { old += 1 }
            kept[new] = recognized.startIndex + old
            old += 1
        }
        var out: [Word] = []
        var new = 0
        while new < typed.count {
            if let k = kept[new] {
                out.append(words[k])
                new += 1
                continue
            }
            // A run of typed words spans from the end of the kept word before to the start of the kept word after.
            let run = new..<(typed[new...].indices.first { kept[$0] != nil } ?? typed.count)
            let from = out.last?.end ?? recognized.first!.start
            let to = run.upperBound < typed.count ? words[kept[run.upperBound]!].start : recognized.last!.end
            let step = max(0, to - from) / Double(run.count)
            for (n, i) in run.enumerated() {
                out.append(Word(
                    text: typed[i], start: from + Double(n) * step, end: from + Double(n + 1) * step, confidence: 1,
                    speaker: paragraph.speaker))
            }
            new = run.upperBound
        }
        return out
    }
}
