import Foundation

/// A transcript, as it reads with its corrections, as plain text and subtitles. The app makes Word files from the
/// same `paragraphs`.
public enum Export {
    public enum Format: String, CaseIterable, Sendable {
        case word, text, subtitles
    }

    /// Which paragraphs get their time: each, the first of each speaker's turn, or none.
    public enum Timestamps: String, CaseIterable, Sendable {
        case paragraph, turn, none
    }

    /// Transcription rules for interviews, for the layout: each turn one paragraph, opened by its speaker's role in
    /// short, "I:" for the interviewer and "B:" for who is interviewed, "B1:", "B2:" for several ("P:" in English).
    /// A speaker without a role keeps their name. The text stays as it reads: pauses, stress and (unv.) are the user's.
    public enum Rules: Sendable, Equatable {
        /// Dresing & Pehl's content-semantic rules (2023), with each turn's number to cite it by, or without.
        case dresingPehl(numbers: Bool)
        /// Kuckartz & Rädiker's (2024), with the time at the end of each turn, or without.
        case kuckartz(times: Bool)
    }

    /// A turn as transcription rules write it: one paragraph.
    public struct Turn: Sendable {
        /// Its number, where turns are numbered.
        public var number: Int?
        /// "I:"
        public var label: String
        /// Its text, with the time at its end where turns are timed.
        public var text: String
    }

    public struct Paragraph: Sendable {
        public var speaker: String
        /// Whether a new speaker starts talking here.
        public var startsTurn: Bool
        public var start: TimeInterval
        public var text: String
        /// Its words with their times, for subtitles, and its laughter tags among them.
        public var words: [Transcript.Word]
    }

    /// The transcript's paragraphs as they read now, with their laughter tags; paragraphs left empty by corrections
    /// are left out. Speakers are named as the rules label them, or by their names.
    public static func paragraphs(of transcript: Transcript, rules: Rules?) -> [Paragraph] {
        var out: [Paragraph] = []
        var previous: Int?
        let paragraphs = transcript.paragraphs
        let tokens = paragraphs.map(transcript.tokens(of:))
        let laughs = transcript.laughs(in: paragraphs) { tokens[$0] }
        let language = transcript.tagLanguage
        let name = { rules == nil ? transcript.speakerName($0) : role(of: $0, in: transcript) }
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
            guard !text.isEmpty, let first = words.first else { continue }
            out.append(Paragraph(
                speaker: name(paragraph.speaker), startsTurn: paragraph.speaker != previous, start: first.start, text: text,
                words: words))
            previous = paragraph.speaker
        }
        return out
    }

    /// The file's text. For Word it is the plain text's; the app lays it out. Timestamps are for text without rules,
    /// which place their own, and subtitles follow none.
    public static func text(of transcript: Transcript, as format: Format, timestamps: Timestamps, rules: Rules?) -> String {
        if let rules, format != .subtitles {
            return turns(of: transcript, rules: rules)
                .map { turn in (turn.number.map { "\($0)\t" } ?? "") + "\(turn.label) \(turn.text)" }
                .joined(separator: "\n\n")
        }
        let paragraphs = paragraphs(of: transcript, rules: nil)
        switch format {
        case .word, .text:
            return paragraphs.map { paragraph in
                guard let heading = heading(of: paragraph, timestamps: timestamps) else { return paragraph.text }
                return "\(heading)\n\(paragraph.text)"
            }.joined(separator: "\n\n")
        case .subtitles:
            return cues(paragraphs).enumerated().map { n, cue in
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

    /// Subtitles of at most about 70 characters and 5.5 seconds, ending at a sentence's end where one is. A
    /// paragraph's first subtitle starts with its speaker's name.
    static func cues(_ paragraphs: [Paragraph]) -> [(start: TimeInterval, end: TimeInterval, text: String)] {
        var cues: [(start: TimeInterval, end: TimeInterval, text: String)] = []
        for paragraph in paragraphs {
            var current: (start: TimeInterval, end: TimeInterval, words: [String])?
            var first = true
            func flush() {
                guard let cue = current else { return }
                let text = cue.words.joined(separator: " ")
                cues.append((cue.start, cue.end, first ? "\(paragraph.speaker): \(text)" : text))
                first = false
                current = nil
            }
            for word in paragraph.words {
                var cue = current ?? (word.start, word.end, [])
                cue.words.append(word.text)
                cue.end = max(cue.end, word.end)
                current = cue
                if cue.words.joined(separator: " ").count > 70 || cue.end - cue.start > 5.5
                    || word.text.last.map(".?!".contains) == true
                {
                    flush()
                }
            }
            flush()
        }
        return cues
    }

    /// The turns: a speaker's paragraphs joined into one, as the rules write them.
    public static func turns(of transcript: Transcript, rules: Rules) -> [Turn] {
        var turns: [[Paragraph]] = []
        for paragraph in paragraphs(of: transcript, rules: rules) {
            if paragraph.startsTurn { turns.append([paragraph]) } else { turns[turns.count - 1].append(paragraph) }
        }
        return turns.enumerated().map { n, paragraphs in
            var turn = Turn(label: paragraphs[0].speaker + ":", text: paragraphs.map(\.text).joined(separator: " "))
            switch rules {
            case .dresingPehl(let numbers): if numbers { turn.number = n + 1 }
            case .kuckartz(let times):
                if times, let end = paragraphs.flatMap(\.words).map(\.end).max() {
                    turn.text += " " + tenths(end)
                }
            }
            return turn
        }
    }

    /// A speaker as the rules label them: "I" for the interviewer, "B" for who is interviewed, "B1", "B2" for several,
    /// "P" in English transcripts, as the laughter tags follow the transcript's language; the name for a speaker
    /// without a role.
    static func role(of speaker: Int, in transcript: Transcript) -> String {
        let roles = transcript.roles
        switch speaker < roles.count ? roles[speaker] : nil {
        case .interviewer: return "I"
        case .participant:
            let letter = transcript.tagLanguage == .german ? "B" : "P"
            let participants = roles.indices.filter { roles[$0] == .participant }
            if participants.count > 1, let index = participants.firstIndex(of: speaker) {
                return "\(letter)\(index + 1)"
            }
            return letter
        case nil: return transcript.speakerName(speaker)
        }
    }

    /// Whether the rules keep a name in the file: someone speaks or laughs who has no role, as everybody does without
    /// an interviewer, and a speaker with few words does beside one.
    public static func keepsNames(_ transcript: Transcript) -> Bool {
        let roles = transcript.roles
        return Set(transcript.speakers + (transcript.laughs ?? []).flatMap(\.speakers))
            .contains { $0 >= roles.count || roles[$0] == nil }
    }

    /// [0:09:46-6], with tenths, as Kuckartz & Rädiker's example writes the time.
    static func tenths(_ seconds: TimeInterval) -> String {
        let t = Int((seconds * 10).rounded())
        return String(format: "[%d:%02d:%02d-%d]", t / 36000, t / 600 % 60, t / 10 % 60, t % 10)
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
