import Foundation
import NaturalLanguage

/// A transcribed recording: the recognized words, each with a speaker, the speaker turns the speakers came from, and
/// the user's corrections on top. Speakers are numbered from 0 in the order they first speak.
public struct Transcript: Codable, Sendable, Equatable {
    /// The recording's file name.
    public var recording: String
    /// A bookmark to the recording, made by the app; nil for transcripts made elsewhere.
    public var recordingBookmark: Data?
    public var duration: TimeInterval
    /// The words as recognized. Corrections never change them; they are in `edits`.
    public internal(set) var words: [Word]
    public var turns: [Turn]
    /// Names given to the speakers, by speaker number; nil for a speaker without a name.
    public var speakerNames: [String?]
    /// Who interviews and who is interviewed, by speaker number, which names the speakers until they have names; nil
    /// for a speaker with neither role, and empty when nobody has one (`roles(in:)`).
    public var roles: [Role?]
    /// Corrected paragraphs.
    public var edits: [Edit]
    /// Recognized words the user marked as right although they were recognized with little confidence.
    public var confirmed: Set<Int>
    /// Each speaker's colour, an index into the app's palette, by speaker number; nil for the default.
    public var speakerColors: [Int?]
    /// Dictionary terms and the interview's own names the judge heard in place of recognized words.
    public var matches: [Match]
    /// The dictionary terms this recording was checked for, so terms added later are checked once.
    public var judgedTerms: [String]
    /// Where a second recognizer heard the recording differently; nil until it has listened, or where it does not
    /// know the language.
    public var alternatives: [Alternative]?
    /// Laughter heard in the recording (`Laughter`) and laughter the user added; nil until it has been listened for.
    public var laughs: [Laugh]?
    /// The words the user gave to another speaker, in the order they did; the recognized words keep the speakers
    /// the speaker model found.
    public var speakerChanges: [SpeakerChange]
    /// The recognized words the cleanup (`Cleanup`) wrote otherwise, by index: in another case or with other
    /// punctuation, or empty where it left a word out; nil for a transcript it did not clean up. Corrections are of
    /// this text.
    public var cleanup: [Int: String]?
    /// What the smoothing (`Smoother`) changed in the text as cleaned up, change by change; nil for a transcript it
    /// did not smooth. Corrections are of the text with the applied changes.
    public var smoothing: Smoothing?
    /// The stretches of words the user coded or wrote a note on, in the order of their words; no two have the same
    /// words.
    public var passages: [Passage]

    public struct Word: Codable, Sendable, Equatable {
        public var text: String
        public var start: TimeInterval
        public var end: TimeInterval
        /// The lowest confidence of the word's tokens, from 0 to 1; 1 for a word the user typed.
        public var confidence: Float
        public var speaker: Int
        /// Whether Cohere Transcribe wrote the word where Parakeet heard other words or none (`Cohere.merge`).
        public var retranscribed = false
    }

    public struct Turn: Codable, Sendable, Equatable {
        public var speaker: Int
        public var start: TimeInterval
        public var end: TimeInterval
    }

    public enum Role: String, Codable, Sendable {
        case interviewer, participant
    }

    /// Recognized words the user said `speaker` said.
    public struct SpeakerChange: Codable, Sendable, Equatable {
        public var words: Range<Int>
        public var speaker: Int

        public init(words: Range<Int>, speaker: Int) {
            self.words = words
            self.speaker = speaker
        }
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

    /// A term the judge heard in place of recognized words.
    public struct Match: Codable, Sendable, Equatable {
        /// The recognized words the term replaces.
        public var words: Range<Int>
        /// Their replacement: the term with the words' punctuation, e.g. "Wieczorek," for "Wig zurück,".
        public var text: String
        public var term: String
        /// How much more likely the audio is with the term than with the recognized words, as a difference of log
        /// likelihoods; nil for a respelling (the same letters with other spaces or hyphens), which is always right.
        public var margin: Double?
        public var state: State
        public var source: Source

        public enum State: String, Codable, Sendable { case pending, accepted, dismissed }

        /// Where the term comes from: the interview's dictionary, or a name recognized elsewhere in the transcript
        /// (`Pipeline.recurringNames`), which is only ever suggested.
        public enum Source: String, Codable, Sendable { case dictionary, name }

        public init(
            words: Range<Int>, text: String, term: String, margin: Double?, state: State = .pending,
            source: Source = .dictionary
        ) {
            self.words = words
            self.text = text
            self.term = term
            self.margin = margin
            self.state = state
            self.source = source
        }

        // Matches written before names were judged are the dictionary's.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            words = try c.decode(Range<Int>.self, forKey: .words)
            text = try c.decode(String.self, forKey: .text)
            term = try c.decode(String.self, forKey: .term)
            margin = try c.decodeIfPresent(Double.self, forKey: .margin)
            state = try c.decode(State.self, forKey: .state)
            source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .dictionary
        }
    }

    /// Recognized words a second recognizer (`SecondOpinion`) heard differently.
    public struct Alternative: Codable, Sendable, Equatable {
        public var words: Range<Int>
        /// What it heard instead, with its punctuation; empty where it heard nothing.
        public var text: String
        public var state: Match.State
        /// The recognizer's confidence in the text from 0 to 1, the lowest of its words; nil where it heard nothing.
        public var confidence: Float?
        /// How much likelier the judge finds the text than the words (`Judge.margins`); nil when it did not judge, in
        /// transcripts from before or without its model.
        public var margin: Double?
        /// Whether the spell checker of the transcript's language rejects one of the words
        /// (`SecondOpinion.checkingSpelling`).
        public var misspelled: Bool

        /// Where the judge finds the text this much less likely than the words, the text is not offered: on the
        /// benchmark's conversations and interviews Apple is right in 1–5 % of those, though the words are wrong in
        /// most of them, so they stay marked.
        public static let rejectedBelow = -10.0

        /// Whether the text is offered in place of the words: Apple heard something, and the judge did not reject it.
        public var isProposal: Bool { !text.isEmpty && (margin ?? 0) >= Self.rejectedBelow }

        public init(
            words: Range<Int>, text: String, state: Match.State = .pending, confidence: Float? = nil,
            margin: Double? = nil, misspelled: Bool = false
        ) {
            self.words = words
            self.text = text
            self.state = state
            self.confidence = confidence
            self.margin = margin
            self.misspelled = misspelled
        }

        // Alternatives written before spelling was checked count as spelled right.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            words = try c.decode(Range<Int>.self, forKey: .words)
            text = try c.decode(String.self, forKey: .text)
            state = try c.decode(Match.State.self, forKey: .state)
            confidence = try c.decodeIfPresent(Float.self, forKey: .confidence)
            margin = try c.decodeIfPresent(Double.self, forKey: .margin)
            misspelled = try c.decodeIfPresent(Bool.self, forKey: .misspelled) ?? false
        }
    }

    /// The changes a language model (`Smoother`) made to the text as cleaned up, so each can be taken back.
    public struct Smoothing: Codable, Sendable, Equatable {
        /// The model that wrote the changes.
        public var model: String
        /// In the order of the words; no two overlap.
        public var changes: [Change]

        public init(model: String, changes: [Change]) {
            self.model = model
            self.changes = changes
        }

        /// The recognized words `words` read as `text` in place of their cleaned-up text; empty where they are left
        /// out.
        public struct Change: Codable, Sendable, Equatable {
            public var words: Range<Int>
            public var text: String
            public var state: State
            /// Why the guard held it back.
            public var reason: String?

            public init(words: Range<Int>, text: String, state: State, reason: String? = nil) {
                self.words = words
                self.text = text
                self.state = state
                self.reason = reason
            }
        }

        public enum State: String, Codable, Sendable {
            /// The text reads with it.
            case applied
            /// The guard found it may change what was said, so it was not applied.
            case held
            /// Taken back.
            case reverted
        }
    }

    /// Someone laughing, read as a tag such as "(laughs)" where it happens in the text.
    public struct Laugh: Codable, Sendable, Equatable {
        public var start: TimeInterval
        public var end: TimeInterval
        /// Who laughed, by speaker number; empty while nobody has said. The classifier hears laughter, not whose.
        public var speakers: [Int]

        public init(start: TimeInterval, end: TimeInterval, speakers: [Int] = []) {
            self.start = start
            self.end = end
            self.speakers = speakers
        }
    }

    /// The language of the laughter tags: German in a German transcript, else English.
    public enum TagLanguage: Sendable {
        case german, english
    }

    /// A word of a paragraph as it reads now.
    public struct Token: Sendable, Equatable {
        public var word: Word
        /// The recognized word it is; for a changed word, the recognized words its run of changed words replaced,
        /// empty for words added between unchanged ones.
        public var recognized: Range<Int>
        public var changed: Bool
        /// The applied smoothing change (`smoothing`) the word reads from, unless someone changed it.
        public var smoothed: Int?
        /// For a changed word, the words without corrections that it and the words typed with it replace: of a
        /// smoothing change that reads as other words, only those, though all share its recognized words.
        var replaced = ""

        public init(word: Word, recognized: Range<Int>, changed: Bool, smoothed: Int? = nil) {
            self.word = word
            self.recognized = recognized
            self.changed = changed
            self.smoothed = smoothed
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
        roles = Self.roles(in: words)
        edits = []
        confirmed = []
        speakerColors = []
        matches = []
        judgedTerms = []
        speakerChanges = []
        passages = []
    }

    // Transcripts written before names, edits, bookmarks, the dictionary, the second opinion, laughter, speaker
    // changes and passages existed have none; roles are told from their words, which the user's corrections never
    // change.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recording = try c.decode(String.self, forKey: .recording)
        recordingBookmark = try c.decodeIfPresent(Data.self, forKey: .recordingBookmark)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        words = try c.decode([Word].self, forKey: .words)
        turns = try c.decode([Turn].self, forKey: .turns)
        speakerNames = try c.decodeIfPresent([String?].self, forKey: .speakerNames) ?? []
        roles = try c.decodeIfPresent([Role?].self, forKey: .roles) ?? Self.roles(in: words)
        edits = try c.decodeIfPresent([Edit].self, forKey: .edits) ?? []
        confirmed = try c.decodeIfPresent(Set<Int>.self, forKey: .confirmed) ?? []
        speakerColors = try c.decodeIfPresent([Int?].self, forKey: .speakerColors) ?? []
        matches = try c.decodeIfPresent([Match].self, forKey: .matches) ?? []
        judgedTerms = try c.decodeIfPresent([String].self, forKey: .judgedTerms) ?? []
        alternatives = try c.decodeIfPresent([Alternative].self, forKey: .alternatives)
        laughs = try c.decodeIfPresent([Laugh].self, forKey: .laughs)
        speakerChanges = try c.decodeIfPresent([SpeakerChange].self, forKey: .speakerChanges) ?? []
        cleanup = try c.decodeIfPresent([Int: String].self, forKey: .cleanup)
        smoothing = try c.decodeIfPresent(Smoothing.self, forKey: .smoothing)
        passages = try c.decodeIfPresent([Passage].self, forKey: .passages) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case recording, recordingBookmark, duration, words, turns, speakerNames, roles, edits, confirmed, speakerColors,
            matches, judgedTerms, alternatives, laughs, speakerChanges, cleanup, smoothing, passages
    }

    // Passages are written only where there are some, so a transcript without them is written as before.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(recording, forKey: .recording)
        try c.encodeIfPresent(recordingBookmark, forKey: .recordingBookmark)
        try c.encode(duration, forKey: .duration)
        try c.encode(words, forKey: .words)
        try c.encode(turns, forKey: .turns)
        try c.encode(speakerNames, forKey: .speakerNames)
        try c.encode(roles, forKey: .roles)
        try c.encode(edits, forKey: .edits)
        try c.encode(confirmed, forKey: .confirmed)
        try c.encode(speakerColors, forKey: .speakerColors)
        try c.encode(matches, forKey: .matches)
        try c.encode(judgedTerms, forKey: .judgedTerms)
        try c.encodeIfPresent(alternatives, forKey: .alternatives)
        try c.encodeIfPresent(laughs, forKey: .laughs)
        try c.encode(speakerChanges, forKey: .speakerChanges)
        try c.encodeIfPresent(cleanup, forKey: .cleanup)
        try c.encodeIfPresent(smoothing, forKey: .smoothing)
        if !passages.isEmpty { try c.encode(passages, forKey: .passages) }
    }

    /// Each recognized word's speaker, with the user's changes.
    public var speakers: [Int] {
        var speakers = words.map(\.speaker)
        for change in speakerChanges {
            for i in change.words { speakers[i] = change.speaker }
        }
        return speakers
    }

    public var speakerCount: Int { (speakers.max() ?? -1) + 1 }

    public func speakerName(_ speaker: Int) -> String {
        (speaker < speakerNames.count ? speakerNames[speaker] : nil) ?? label(of: speaker)
    }

    /// The name of a speaker without one: their role, or "Speaker 1".
    public func label(of speaker: Int) -> String {
        switch speaker < roles.count ? roles[speaker] : nil {
        case .interviewer: return String(localized: "Interviewer", bundle: .module)
        case .participant:
            let participants = roles.indices.filter { roles[$0] == .participant }
            guard participants.count > 1 else { return String(localized: "Participant", bundle: .module) }
            return String(localized: "Participant \(participants.firstIndex(of: speaker)! + 1)", bundle: .module)
        case nil: return Self.defaultName(of: speaker)
        }
    }

    /// The interviewer and the participant of an interview of one person, told from the questions in the recognized
    /// words: of the two speakers with 5 % of the words or more, the interviewer asks 5 questions or more and at
    /// least twice as many per word. Nobody has a role in a conversation, with more people, or when it is close.
    public static func roles(in words: [Word]) -> [Role?] {
        var counts = [(words: Int, questions: Int)](repeating: (0, 0), count: (words.map(\.speaker).max() ?? -1) + 1)
        for word in words {
            counts[word.speaker].words += 1
            if word.text.hasSuffix("?") { counts[word.speaker].questions += 1 }
        }
        let speaking = counts.indices.filter { counts[$0].words * 20 >= words.count }
        guard speaking.count == 2 else { return [] }
        // Questions per word, compared without dividing.
        let (a, b) = (speaking[0], speaking[1])
        let (asks, answers) = counts[a].questions * counts[b].words >= counts[b].questions * counts[a].words ? (a, b) : (b, a)
        guard counts[asks].questions >= 5,
            counts[asks].questions * counts[answers].words >= 2 * counts[answers].questions * counts[asks].words
        else { return [] }
        var roles = [Role?](repeating: nil, count: counts.count)
        roles[asks] = .interviewer
        roles[answers] = .participant
        return roles
    }

    /// Roles the user gave: `speaker` interviews, and each other speaker with 5 % of the words or more takes part.
    public func roles(interviewer speaker: Int) -> [Role?] {
        let speakers = speakers
        var roles = [Role?](repeating: nil, count: max(speakerCount, speaker + 1))
        for other in 0..<speakerCount where speakers.filter({ $0 == other }).count * 20 >= speakers.count {
            roles[other] = .participant
        }
        roles[speaker] = .interviewer
        return roles
    }

    /// "Speaker 1", in the app's language: the name of a speaker without one.
    public static func defaultName(of speaker: Int) -> String {
        String(localized: "Speaker \(speaker + 1)", bundle: .module)
    }

    /// Paragraphs for reading: a new one at each change of speaker, and after a sentence that ends with a pause of
    /// 2 s or more, so long answers do not become one block.
    public var paragraphs: [Paragraph] {
        var paragraphs: [Paragraph] = []
        let speakers = speakers
        for (i, word) in words.enumerated() {
            if let last = paragraphs.last, last.speaker == speakers[i],
                !(word.start - words[i - 1].end >= 2 && words[i - 1].text.last.map(".?!".contains) == true)
            {
                paragraphs[paragraphs.count - 1].words = last.words.lowerBound..<i + 1
            } else {
                paragraphs.append(Paragraph(speaker: speakers[i], words: i..<i + 1))
            }
        }
        return paragraphs
    }

    /// The paragraph's text: the correction if there is one, else the recognized words as cleaned up and smoothed.
    public func text(of paragraph: Paragraph) -> String {
        edits.first { $0.words == paragraph.words }?.text ?? baseText(paragraph.words)
    }

    /// The text of a paragraph's recognized words without corrections (`base(_:)`).
    func baseText(_ paragraph: Range<Int>) -> String {
        base(paragraph).map(\.word.text).joined(separator: " ")
    }

    /// A paragraph's words as they read without corrections: the words the cleanup kept, with the applied smoothing
    /// changes in their place. A change that has as many words as it replaces keeps each word's time; the words of
    /// another share the time of the words it replaces.
    func base(_ paragraph: Range<Int>) -> [Token] {
        let cleaned = cleaned(paragraph)
        let unchanged = { (i: Int, text: String) in
            var word = self.words[i]
            word.text = text
            return Token(word: word, recognized: i..<i + 1, changed: false)
        }
        let changes = smoothing.map { smoothing in
            smoothing.changes.indices.filter {
                smoothing.changes[$0].state == .applied && paragraph.contains(smoothing.changes[$0].words.lowerBound)
                    && paragraph.contains(smoothing.changes[$0].words.upperBound - 1)
            }
        } ?? []
        guard !changes.isEmpty else { return cleaned.map(unchanged) }
        var out: [Token] = [], k = 0
        for c in changes {
            let change = smoothing!.changes[c]
            while k < cleaned.count, cleaned[k].index < change.words.lowerBound {
                out.append(unchanged(cleaned[k].index, cleaned[k].text))
                k += 1
            }
            let covered = cleaned[k...].prefix { $0.index < change.words.upperBound }
            k += covered.count
            let text = change.text.split(whereSeparator: \.isWhitespace).map(String.init)
            if text.count == covered.count {
                for (word, kept) in zip(text, covered) {
                    var token = unchanged(kept.index, word)
                    token.smoothed = c
                    out.append(token)
                }
            } else {
                let from = words[change.words.lowerBound].start, to = words[change.words.upperBound - 1].end
                let step = max(0, to - from) / Double(text.count)
                for (n, word) in text.enumerated() {
                    let word = Word(
                        text: word, start: from + Double(n) * step, end: from + Double(n + 1) * step, confidence: 1,
                        speaker: words[change.words.lowerBound].speaker)
                    out.append(Token(word: word, recognized: change.words, changed: false, smoothed: c))
                }
            }
        }
        out += cleaned[k...].map(unchanged)
        return out.isEmpty ? cleaned.map(unchanged) : out
    }

    /// The recognized words the cleanup kept, as it wrote them; in a paragraph it left none of, after a change of
    /// speakers, all of them.
    func cleaned(_ paragraph: Range<Int>) -> [(index: Int, text: String)] {
        let out = kept(paragraph)
        return out.isEmpty ? paragraph.map { ($0, words[$0].text) } : out
    }

    /// The recognized words the cleanup kept, as it wrote them.
    func kept(_ range: Range<Int>) -> [(index: Int, text: String)] {
        range.map { ($0, cleanup?[$0] ?? words[$0].text) }.filter { !$0.text.isEmpty }
    }

    /// The paragraph's words with their times. In a corrected paragraph, words the user left unchanged keep their
    /// recognized times and confidence; new words share the time between their unchanged neighbours and count as
    /// certain.
    public func words(of paragraph: Paragraph) -> [Word] {
        tokens(of: paragraph).map(\.word)
    }

    /// The paragraph's words as they read now, each with the recognized words it stands for.
    public func tokens(of paragraph: Paragraph) -> [Token] {
        let recognized = words[paragraph.words], base = base(paragraph.words)
        guard let edit = edits.first(where: { $0.words == paragraph.words }) else { return base }
        let typed = edit.text.split(whereSeparator: \.isWhitespace).map(String.init)
        // The shown word each typed word keeps, found by a diff of the two texts.
        var kept = [Int?](repeating: nil, count: typed.count)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in typed.difference(from: base.map(\.word.text)) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var old = 0
        for new in typed.indices where !inserted.contains(new) {
            while removed.contains(old) { old += 1 }
            kept[new] = old
            old += 1
        }
        var out: [Token] = []
        var new = 0, last = -1
        while new < typed.count {
            if let k = kept[new] {
                var token = base[k]
                token.word.text = typed[new]
                out.append(token)
                last = k
                new += 1
                continue
            }
            // A run of typed words replaces the shown words between the kept word before and the one after, and
            // spans their time. Words the cleanup left out around them are not theirs; added words stand for those
            // between their neighbours, and are them again if typed as recognized, or else span the gap.
            let run = new..<(typed[new...].indices.first { kept[$0] != nil } ?? typed.count)
            let next = run.upperBound < typed.count ? kept[run.upperBound]! : base.count
            let replaced = last + 1..<next
            // Between two words of one smoothing change, which stand for the same recognized words, there are none.
            let lower = last >= 0 ? base[last].recognized.upperBound : paragraph.words.lowerBound
            let gap = lower..<max(lower, next < base.count ? base[next].recognized.lowerBound : paragraph.words.upperBound)
            if replaced.isEmpty, gap.count == run.count, zip(run, gap).allSatisfy({ Cleanup.key(typed[$0]) == Cleanup.key(words[$1].text) }) {
                for (i, w) in zip(run, gap) {
                    var word = words[w]
                    word.text = typed[i]
                    out.append(Token(word: word, recognized: w..<w + 1, changed: false))
                }
                new = run.upperBound
                continue
            }
            let before = replaced.isEmpty ? gap.lowerBound : base[replaced.lowerBound].recognized.lowerBound
            let after = replaced.isEmpty ? gap.upperBound : base[replaced.upperBound - 1].recognized.upperBound
            // The time of the words replaced, which may be a part of a smoothing change's words.
            let from = !replaced.isEmpty ? base[replaced.lowerBound].word.start
                : before < after ? words[before].start : out.last?.word.end ?? recognized.first!.start
            let to = !replaced.isEmpty ? base[replaced.upperBound - 1].word.end
                : before < after ? words[after - 1].end
                : next < base.count ? base[next].word.start : recognized.last!.end
            let step = max(0, to - from) / Double(run.count)
            for (n, i) in run.enumerated() {
                let word = Word(
                    text: typed[i], start: from + Double(n) * step, end: from + Double(n + 1) * step, confidence: 1,
                    speaker: paragraph.speaker)
                var token = Token(word: word, recognized: before..<after, changed: true)
                token.replaced = base[replaced].map(\.word.text).joined(separator: " ")
                out.append(token)
            }
            new = run.upperBound
        }
        return out
    }

    // MARK: Laughter

    /// Where the laughs read: in the paragraph they start in, after its tokens that start before them, in order. One
    /// at the end of a paragraph that only the next speaker laughs opens the next paragraph instead. `tokens` gives a
    /// paragraph's tokens; it is asked only for paragraphs with laughs.
    public func laughs(in paragraphs: [Paragraph], tokens: (Int) -> [Token]) -> [[(laugh: Laugh, after: Int)]] {
        var out = Array(repeating: [(laugh: Laugh, after: Int)](), count: paragraphs.count)
        guard !paragraphs.isEmpty else { return out }
        for laugh in laughs ?? [] {
            var p = paragraphs.lastIndex { words[$0.words.lowerBound].start <= laugh.start } ?? 0
            let read = tokens(p)
            var after = read.count { $0.word.start < laugh.start }
            if after == read.count, p + 1 < paragraphs.count, laugh.speakers == [paragraphs[p + 1].speaker],
                paragraphs[p].speaker != paragraphs[p + 1].speaker
            {
                p += 1
                after = 0
            }
            out[p].append((laugh, after))
        }
        for p in out.indices { out[p].sort { ($0.after, $0.laugh.start) < ($1.after, $1.laugh.start) } }
        return out
    }

    /// A paragraph's text as it reads, in runs: its own text, and the tag of each of its laughs (`laughs(in:tokens:)`)
    /// after the words it follows, with the space that separates it.
    public func reading(of paragraph: Paragraph, laughs: [(laugh: Laugh, after: Int)], tag: (Laugh) -> String)
        -> [(text: String, laugh: Laugh?)]
    {
        let text = text(of: paragraph)
        // Where each word ends, as `tokens(of:)` splits the text.
        var ends: [String.Index] = []
        var i = text.startIndex
        while i < text.endIndex {
            if text[i].isWhitespace {
                i = text.index(after: i)
                continue
            }
            while i < text.endIndex, !text[i].isWhitespace { i = text.index(after: i) }
            ends.append(i)
        }
        var runs: [(text: String, laugh: Laugh?)] = []
        var from = text.startIndex
        for (laugh, after) in laughs {
            let at = after == 0 || ends.isEmpty ? text.startIndex : ends[min(after, ends.count) - 1]
            if at > from { runs.append((String(text[from..<at]), nil)) }
            runs.append((after == 0 ? "\(tag(laugh)) " : " \(tag(laugh))", laugh))
            from = max(from, at)
        }
        if from < text.endIndex || runs.isEmpty { runs.append((String(text[from...]), nil)) }
        return runs
    }

    /// The language of the words.
    public var language: NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words.prefix(2000).map(\.text).joined(separator: " "))
        return recognizer.dominantLanguage
    }

    /// The language the laughter tags are written in, from the words.
    public var tagLanguage: TagLanguage { language == .german ? .german : .english }

    /// A laugh's tag in a paragraph of `speaker`: "(laughter)" while nobody has said who laughed, "(laughs)" for the
    /// speaker, "(Anna laughs)" for someone else, "(both laugh)"; in German, "(Lachen)", "(lacht)", "(Anna lacht)",
    /// "(beide lachen)", as German transcription rules write them.
    public func tag(of laugh: Laugh, speaker: Int, language: TagLanguage, name: (Int) -> String) -> String {
        let german = language == .german
        switch laugh.speakers {
        case []: return german ? "(Lachen)" : "(laughter)"
        case [speaker]: return german ? "(lacht)" : "(laughs)"
        case let one where one.count == 1: return german ? "(\(name(one[0])) lacht)" : "(\(name(one[0])) laughs)"
        case let all where all.count == speakerCount:
            return speakerCount == 2 ? (german ? "(beide lachen)" : "(both laugh)") : (german ? "(alle lachen)" : "(all laugh)")
        case let some:
            let names = some.map(name)
            let list = names.dropLast().joined(separator: ", ") + (german ? " und " : " and ") + names.last!
            return german ? "(\(list) lachen)" : "(\(list) laugh)"
        }
    }
}

extension Transcript.Word {
    private enum CodingKeys: String, CodingKey { case text, start, end, confidence, speaker, retranscribed }

    // Words written before Cohere are Parakeet's, and only Cohere's words carry the key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        start = try c.decode(TimeInterval.self, forKey: .start)
        end = try c.decode(TimeInterval.self, forKey: .end)
        confidence = try c.decode(Float.self, forKey: .confidence)
        speaker = try c.decode(Int.self, forKey: .speaker)
        retranscribed = try c.decodeIfPresent(Bool.self, forKey: .retranscribed) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(confidence, forKey: .confidence)
        try c.encode(speaker, forKey: .speaker)
        if retranscribed { try c.encode(true, forKey: .retranscribed) }
    }
}
