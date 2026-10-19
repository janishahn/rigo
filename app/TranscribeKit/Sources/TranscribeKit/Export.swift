import Foundation

/// A transcript, as it reads with its corrections, as text for other programs: MAXQDA, f4 and ATLAS.ti, plain text
/// and subtitles. The app makes Word files, for Word and MAXQDA, from the same `paragraphs` and `lines`.
public enum Export {
    public enum Format: String, CaseIterable, Sendable {
        case maxqda, f4, word, text, subtitles
    }

    /// Which paragraphs get their time: each, the first of each speaker's turn, or none.
    public enum Timestamps: String, CaseIterable, Sendable {
        case paragraph, turn, none
    }

    /// Speakers by the names they were given, or as "Speaker 1", "Speaker 2".
    public enum Labels: String, CaseIterable, Sendable {
        case named, numbered
    }

    public struct Paragraph: Sendable {
        public var speaker: String
        /// Whether a new speaker starts talking here, and whether they stop at its end.
        public var startsTurn: Bool
        public var endsTurn: Bool
        public var start: TimeInterval
        public var end: TimeInterval
        public var text: String
        /// Its words with their times, for subtitles, and its laughter tags among them.
        public var words: [Transcript.Word]
    }

    /// The transcript's paragraphs as they read now, with their laughter tags; paragraphs left empty by corrections
    /// are left out.
    public static func paragraphs(of transcript: Transcript, labels: Labels) -> [Paragraph] {
        var out: [Paragraph] = []
        var previous: Int?
        let paragraphs = transcript.paragraphs
        let tokens = paragraphs.map(transcript.tokens(of:))
        let laughs = transcript.laughs(in: paragraphs) { tokens[$0] }
        let language = transcript.tagLanguage
        let name = { labels == .named ? transcript.speakerName($0) : Transcript.defaultName(of: $0) }
        for (p, paragraph) in paragraphs.enumerated() {
            let tag = { transcript.tag(of: $0, speaker: paragraph.speaker, language: language, name: name) }
            var words = tokens[p].map(\.word)
            for (laugh, after) in laughs[p].reversed() {
                words.insert(
                    Transcript.Word(text: tag(laugh), start: laugh.start, end: laugh.end, confidence: 1, speaker: paragraph.speaker),
                    at: min(after, words.count))
            }
            let text = transcript.reading(of: paragraph, laughs: laughs[p], tag: tag).map(\.text).joined()
                .trimmingCharacters(in: .whitespaces)
            let startsTurn = paragraph.speaker != previous
            previous = paragraph.speaker
            guard !text.isEmpty, let first = words.first, let last = words.last else { continue }
            if !out.isEmpty, startsTurn { out[out.count - 1].endsTurn = true }
            out.append(Paragraph(
                speaker: name(paragraph.speaker), startsTurn: startsTurn, endsTurn: false, start: first.start,
                end: last.end, text: text, words: words))
        }
        if !out.isEmpty { out[out.count - 1].endsTurn = true }
        return out
    }

    /// MAXQDA's and f4's paragraphs: "Name: text #00:01:27-4#". Both, and ATLAS.ti, read f4's time where a
    /// paragraph ends, in tenths of a second; with `.turn`, where a speaker's turn ends.
    public static func lines(of paragraphs: [Paragraph], timestamps: Timestamps) -> [String] {
        paragraphs.map { paragraph in
            let stamped = timestamps == .paragraph || (timestamps == .turn && paragraph.endsTurn)
            let tenths = Int((paragraph.end * 10).rounded())
            return "\(paragraph.speaker): \(paragraph.text)" + (stamped ? " #\(hms(Double(tenths / 10)))-\(tenths % 10)#" : "")
        }
    }

    /// The file's text. For Word it is the plain text's; the app lays it out.
    public static func text(of transcript: Transcript, as format: Format, timestamps: Timestamps, labels: Labels) -> String {
        let paragraphs = paragraphs(of: transcript, labels: labels)
        switch format {
        case .maxqda, .f4:
            return lines(of: paragraphs, timestamps: timestamps).joined(separator: "\n\n")
        case .word, .text:
            return paragraphs.map { paragraph in
                guard let heading = heading(of: paragraph, timestamps: timestamps) else { return paragraph.text }
                return "\(heading)\n\(paragraph.text)"
            }.joined(separator: "\n\n")
        case .subtitles:
            return cues(paragraphs, labels: labels).enumerated().map { n, cue in
                "\(n + 1)\n\(srt(cue.start)) --> \(srt(max(cue.end, cue.start + 0.8)))\n\(cue.text)"
            }.joined(separator: "\n\n") + "\n"
        }
    }

    /// The line above a paragraph in plain text and Word: the speaker, with the time the paragraph starts when times
    /// are exported for it. Only where a turn starts, unless every paragraph has its time.
    public static func heading(of paragraph: Paragraph, timestamps: Timestamps) -> String? {
        guard paragraph.startsTurn || timestamps == .paragraph else { return nil }
        let stamped = timestamps == .paragraph || (timestamps == .turn && paragraph.startsTurn)
        return paragraph.speaker + (stamped ? " (\(clock(paragraph.start)))" : "")
    }

    /// Subtitles of at most about 70 characters and 5.5 seconds, ending at a sentence's end where one is. With names,
    /// a paragraph's first subtitle starts with its speaker's.
    static func cues(_ paragraphs: [Paragraph], labels: Labels) -> [(start: TimeInterval, end: TimeInterval, text: String)] {
        var cues: [(start: TimeInterval, end: TimeInterval, text: String)] = []
        for paragraph in paragraphs {
            var current: (start: TimeInterval, end: TimeInterval, words: [String])?
            var first = true
            func flush() {
                guard let cue = current else { return }
                let text = cue.words.joined(separator: " ")
                cues.append((cue.start, cue.end, first && labels == .named ? "\(paragraph.speaker): \(text)" : text))
                first = false
                current = nil
            }
            for word in paragraph.words {
                if current == nil { current = (word.start, word.end, []) }
                current!.words.append(word.text)
                current!.end = max(current!.end, word.end)
                if current!.words.joined(separator: " ").count > 70 || current!.end - current!.start > 5.5
                    || word.text.last.map(".?!".contains) == true
                {
                    flush()
                }
            }
            flush()
        }
        return cues
    }

    /// 01:02:03
    static func hms(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return String(format: "%02d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    /// 01:02:03,456
    static func srt(_ seconds: TimeInterval) -> String {
        let milliseconds = Int((seconds * 1000).rounded())
        return hms(Double(milliseconds / 1000)) + String(format: ",%03d", milliseconds % 1000)
    }

    /// 2:03, or 1:02:03 from an hour on.
    static func clock(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}
