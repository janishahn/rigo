import Foundation
import NaturalLanguage

public struct Transcript: Codable, Sendable, Equatable {
    public var recording: String
    public var recordingBookmark: Data?
    public var duration: TimeInterval
    public internal(set) var words: [Word]
    public var turns: [Turn]
    public var speakerNames: [String?]
    public var roles: [Role?]
    public var edits: [Edit]
    public var speakerColors: [Int?]
    public var matches: [Match]
    public var judgedTerms: [String]
    public var laughs: [Laugh]?
    public var speakerChanges: [SpeakerChange]
    public var cleanup: [Int: String]?
    public var smoothing: Smoothing?

    public struct Word: Codable, Sendable, Equatable {
        public var text: String
        public var start: TimeInterval
        public var end: TimeInterval
        public var confidence: Float
        public var speaker: Int
    }

    public struct Turn: Codable, Sendable, Equatable {
        public var speaker: Int
        public var start: TimeInterval
        public var end: TimeInterval
    }

    public enum Role: String, Codable, Sendable {
        case interviewer, participant
    }

    public struct SpeakerChange: Codable, Sendable, Equatable {
        public var words: Range<Int>
        public var speaker: Int

        public init(words: Range<Int>, speaker: Int) {
            self.words = words
            self.speaker = speaker
        }
    }

    public struct Edit: Codable, Sendable, Equatable {
        public var words: Range<Int>
        public var text: String

        public init(words: Range<Int>, text: String) {
            self.words = words
            self.text = text
        }
    }

    public struct Match: Codable, Sendable, Equatable {
        public var words: Range<Int>
        public var text: String
        public var term: String
        public var margin: Double?
        public var clear: Bool
        public var state: State
        public var source: Source

        public enum State: String, Codable, Sendable { case pending, accepted, dismissed }

        public enum Source: String, Codable, Sendable { case dictionary, name }

        public init(
            words: Range<Int>, text: String, term: String, margin: Double?, clear: Bool, state: State = .pending,
            source: Source = .dictionary
        ) {
            self.words = words
            self.text = text
            self.term = term
            self.margin = margin
            self.clear = clear
            self.state = state
            self.source = source
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            words = try c.decode(Range<Int>.self, forKey: .words)
            text = try c.decode(String.self, forKey: .text)
            term = try c.decode(String.self, forKey: .term)
            margin = try c.decodeIfPresent(Double.self, forKey: .margin)
            state = try c.decode(State.self, forKey: .state)
            source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .dictionary
            clear = try c.decodeIfPresent(Bool.self, forKey: .clear) ?? (source == .dictionary && (margin ?? .infinity) > 2)
        }
    }

    public struct Smoothing: Codable, Sendable, Equatable {
        public var model: String
        public var changes: [Change]

        public init(model: String, changes: [Change]) {
            self.model = model
            self.changes = changes
        }

        public struct Change: Codable, Sendable, Equatable {
            public var words: Range<Int>
            public var text: String
            public var state: State
            public var reason: String?

            public init(words: Range<Int>, text: String, state: State, reason: String? = nil) {
                self.words = words
                self.text = text
                self.state = state
                self.reason = reason
            }
        }

        public enum State: String, Codable, Sendable {
            case applied
            case held
            case reverted
        }
    }

    public struct Laugh: Codable, Sendable, Equatable {
        public var start: TimeInterval
        public var end: TimeInterval
        public var speakers: [Int]

        public init(start: TimeInterval, end: TimeInterval, speakers: [Int] = []) {
            self.start = start
            self.end = end
            self.speakers = speakers
        }
    }

    public enum TagLanguage: Sendable {
        case german, english
    }

    public struct Token: Sendable, Equatable {
        public var word: Word
        public var recognized: Range<Int>
        public var changed: Bool
        public var smoothed: Int?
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
        speakerColors = []
        matches = []
        judgedTerms = []
        speakerChanges = []
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        recording = try c.decode(String.self, forKey: .recording)
        recordingBookmark = try c.decodeIfPresent(Data.self, forKey: .recordingBookmark)
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        words = try c.decode([Word].self, forKey: .words)
        guard words.allSatisfy({ (0..<1024).contains($0.speaker) }) else {
            throw DecodingError.dataCorruptedError(forKey: .words, in: c, debugDescription: "invalid speaker index")
        }
        turns = try c.decode([Turn].self, forKey: .turns)
        speakerNames = try c.decodeIfPresent([String?].self, forKey: .speakerNames) ?? []
        roles = try c.decodeIfPresent([Role?].self, forKey: .roles) ?? Self.roles(in: words)
        edits = try c.decodeIfPresent([Edit].self, forKey: .edits) ?? []
        speakerColors = try c.decodeIfPresent([Int?].self, forKey: .speakerColors) ?? []
        matches = try c.decodeIfPresent([Match].self, forKey: .matches) ?? []
        judgedTerms = try c.decodeIfPresent([String].self, forKey: .judgedTerms) ?? []
        laughs = try c.decodeIfPresent([Laugh].self, forKey: .laughs)
        speakerChanges = try c.decodeIfPresent([SpeakerChange].self, forKey: .speakerChanges) ?? []
        cleanup = try c.decodeIfPresent([Int: String].self, forKey: .cleanup)
        smoothing = try c.decodeIfPresent(Smoothing.self, forKey: .smoothing)
        guard hasValidIndices else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "invalid transcript indices"))
        }
    }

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

    public func label(of speaker: Int) -> String {
        switch speaker < roles.count ? roles[speaker] : nil {
        case .interviewer: return String(localized: "Interviewer", bundle: .module)
        case .participant:
            let participants = roles.indices.filter { roles[$0] == .participant }
            guard participants.count > 1, let index = participants.firstIndex(of: speaker) else {
                return String(localized: "Participant", bundle: .module)
            }
            return String(localized: "Participant \(index + 1)", bundle: .module)
        case nil: return Self.defaultName(of: speaker)
        }
    }

    public static func roles(in words: [Word]) -> [Role?] {
        var counts = [(words: Int, questions: Int)](repeating: (0, 0), count: (words.map(\.speaker).max() ?? -1) + 1)
        for word in words {
            counts[word.speaker].words += 1
            if word.text.hasSuffix("?") { counts[word.speaker].questions += 1 }
        }
        let speaking = counts.indices.filter { counts[$0].words * 20 >= words.count }
        guard speaking.count == 2 else { return [] }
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

    public func roles(interviewer speaker: Int) -> [Role?] {
        let speakers = speakers
        var roles = [Role?](repeating: nil, count: max(speakerCount, speaker + 1))
        for other in 0..<speakerCount where speakers.filter({ $0 == other }).count * 20 >= speakers.count {
            roles[other] = .participant
        }
        roles[speaker] = .interviewer
        return roles
    }

    public static func defaultName(of speaker: Int) -> String {
        String(localized: "Speaker \(speaker + 1)", bundle: .module)
    }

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

    public func text(of paragraph: Paragraph) -> String {
        edits.first { $0.words == paragraph.words }?.text ?? baseText(paragraph.words)
    }

    func baseText(_ paragraph: Range<Int>) -> String {
        base(paragraph).map(\.word.text).joined(separator: " ")
    }

    func base(_ paragraph: Range<Int>) -> [Token] {
        let cleaned = cleaned(paragraph)
        let unchanged = { (i: Int, text: String) in
            var word = self.words[i]
            word.text = text
            return Token(word: word, recognized: i..<i + 1, changed: false)
        }
        guard let smoothing else { return cleaned.map(unchanged) }
        let changes = smoothing.changes.indices.filter {
            smoothing.changes[$0].state == .applied && paragraph.contains(smoothing.changes[$0].words.lowerBound)
                && paragraph.contains(smoothing.changes[$0].words.upperBound - 1)
        }
        guard !changes.isEmpty else { return cleaned.map(unchanged) }
        var out: [Token] = [], k = 0
        for c in changes {
            let change = smoothing.changes[c]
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

    func cleaned(_ paragraph: Range<Int>) -> [(index: Int, text: String)] {
        let out = kept(paragraph)
        return out.isEmpty ? paragraph.map { ($0, words[$0].text) } : out
    }

    func kept(_ range: Range<Int>) -> [(index: Int, text: String)] {
        range.map { ($0, cleanup?[$0] ?? words[$0].text) }.filter { !$0.text.isEmpty }
    }

    public func words(of paragraph: Paragraph) -> [Word] {
        tokens(of: paragraph).map(\.word)
    }

    public func tokens(of paragraph: Paragraph) -> [Token] {
        let recognized = words[paragraph.words], base = base(paragraph.words)
        guard let edit = edits.first(where: { $0.words == paragraph.words }) else { return base }
        let typed = edit.text.split(whereSeparator: \.isWhitespace).map(String.init)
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
            let run = new..<(typed[new...].indices.first { kept[$0] != nil } ?? typed.count)
            let next = run.upperBound < typed.count ? (kept[run.upperBound] ?? base.count) : base.count
            let replaced = last + 1..<next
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
            let from = !replaced.isEmpty ? base[replaced.lowerBound].word.start
                : before < after ? words[before].start : out.last?.word.end ?? recognized.first?.start ?? 0
            let to = !replaced.isEmpty ? base[replaced.upperBound - 1].word.end
                : before < after ? words[after - 1].end
                : next < base.count ? base[next].word.start : recognized.last?.end ?? from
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

    public func reading(of paragraph: Paragraph, laughs: [(laugh: Laugh, after: Int)], tag: (Laugh) -> String)
        -> [(text: String, laugh: Laugh?)]
    {
        let text = text(of: paragraph)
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

    public var language: NLLanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words.prefix(2000).map(\.text).joined(separator: " "))
        return recognizer.dominantLanguage
    }

    public var tagLanguage: TagLanguage { language == .german ? .german : .english }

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
            let list = names.dropLast().joined(separator: ", ") + (german ? " und " : " and ") + (names.last ?? "")
            return german ? "(\(list) lachen)" : "(\(list) laugh)"
        }
    }

    var hasValidIndices: Bool {
        let validSpeaker = 0..<1024
        return words.allSatisfy { validSpeaker.contains($0.speaker) }
            && turns.allSatisfy { validSpeaker.contains($0.speaker) }
            && edits.allSatisfy { $0.words.lowerBound >= 0 && $0.words.upperBound <= words.count }
            && matches.allSatisfy { !$0.words.isEmpty && $0.words.lowerBound >= 0 && $0.words.upperBound <= words.count }
            && speakerChanges.allSatisfy {
                validSpeaker.contains($0.speaker) && !$0.words.isEmpty && $0.words.lowerBound >= 0
                    && $0.words.upperBound <= words.count
            }
            && speakerColors.allSatisfy { $0.map { (0..<6).contains($0) } ?? true }
            && (smoothing?.changes.allSatisfy {
                !$0.words.isEmpty && $0.words.lowerBound >= 0 && $0.words.upperBound <= words.count
            } ?? true)
            && (cleanup?.keys.allSatisfy { $0 >= 0 && $0 < words.count } ?? true)
            && (laughs?.allSatisfy { $0.speakers.allSatisfy { validSpeaker.contains($0) } } ?? true)
    }
}
