import Foundation

/// An interview as changes see it: its own data, and its transcript once there is one.
public struct InterviewState: Equatable, Sendable {
    public var interview: Interview
    public var transcript: Transcript?

    public init(interview: Interview, transcript: Transcript?) {
        self.interview = interview
        self.transcript = transcript
    }
}

/// A change of an interview, made in the window or by the command line, which undo takes back as one step. Words
/// are the recognized words, whose numbers stay the same while the text changes; marks are addressed as
/// `rigo review list` lists them (`Transcript.address(of:in:tokens:)`).
public enum Change: Codable, Sendable {
    /// Paragraphs' text without their laughter tags, with the laughs whose tags went or came with the text: typing in
    /// the window, or a paragraph an agent writes anew.
    case text([ParagraphText])
    /// The words that stand for recognized words, written anew; empty text removes them.
    case words(Range<Int>, String)
    /// What a mark offers, by its address.
    case mark(String, MarkAction)
    /// The recognized text everywhere again; what accepted suggestions and differences put in counts as dismissed.
    /// The smoothing's changes stay.
    case revertAll
    /// Every applied smoothing change taken back.
    case revertSmoothing
    /// A speaker's name, empty for the default, colour, or whether they interview, which gives the others with a
    /// share of the words the participant's role, or takes everybody's role away; nil leaves it as it is.
    case speaker(Int, name: String?, color: Int?, interviewer: Bool? = nil)
    /// Recognized words given to a speaker, or to a new one (nil); with `paragraph`, a paragraph's words, which must
    /// still be one paragraph.
    case assign(Range<Int>, to: Int?, paragraph: Bool)
    /// A laugh added, changed or removed.
    case laugh(old: Transcript.Laugh?, new: Transcript.Laugh?)
    /// Terms added to the dictionary and taken out of it.
    case dictionary(add: [String], remove: [String])
    case title(String)
    /// A correction carried to later words where the same was recognized (fix once).
    case laterCorrections([Correction])
    /// The recording, found again elsewhere: its file name, and a bookmark to it.
    case recording(String, Data)
    /// A passage added, changed (its words, codes or note) or removed. One left without codes and note goes.
    case passage(old: Transcript.Passage?, new: Transcript.Passage?)
    /// The summary of the interview under a main code, by the code's id; empty removes it.
    case summary(UUID, String)
    /// The interview's value of a fact, by the fact's id; empty removes it.
    case fact(UUID, String)
    case caseSummary(String)

    public struct ParagraphText: Codable, Sendable {
        /// The paragraph's recognized words.
        public var words: Range<Int>
        public var text: String
        public var removed: [Transcript.Laugh] = []
        public var added: [Transcript.Laugh] = []

        public init(words: Range<Int>, text: String, removed: [Transcript.Laugh] = [], added: [Transcript.Laugh] = []) {
            self.words = words
            self.text = text
            self.removed = removed
            self.added = added
        }
    }

    public struct Correction: Codable, Sendable, Equatable {
        public var words: Range<Int>
        public var text: String

        public init(words: Range<Int>, text: String) {
            self.words = words
            self.text = text
        }
    }

    public enum MarkAction: String, Codable, Sendable {
        case confirm, accept, dismiss, revert
    }
}

/// Why a change cannot be made, for the command line and the window's beep.
public struct Refusal: Error {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

// MARK: Making changes

extension InterviewState {
    public mutating func apply(_ change: Change) throws {
        switch change {
        case .title(let title):
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Refusal(message: "An interview's name cannot be empty.")
            }
            interview.title = title
        case .dictionary(let add, let remove):
            let same = { (a: String, b: String) in a.caseInsensitiveCompare(b) == .orderedSame }
            var terms = interview.dictionary.filter { term in !remove.contains { same($0, term) } }
            for term in add where !terms.contains(where: { same($0, term) }) { terms.append(term) }
            let removed = Set(interview.dictionary).subtracting(terms)
            interview.dictionary = terms
            transcript?.forget(removed)
        case .summary(let code, let text):
            interview.summaries[code] = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        case .fact(let fact, let value):
            // On one line, as it stands in a column of the table.
            let value = value.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            interview.facts[fact] = value.isEmpty ? nil : value
        case .caseSummary(let text):
            interview.caseSummary = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
        default:
            guard transcript != nil else {
                throw Refusal(message: "“\(interview.title)” has no transcript yet: it is waiting to be transcribed.")
            }
            try transcript!.apply(change)
        }
    }

    /// The snapshot with what a change did taken back: each part it changed goes back to how it was before it, and
    /// the rest stays as it is now, such as what a dictionary check found since.
    public func undoing(_ before: InterviewState, _ after: InterviewState) -> InterviewState {
        var out = self
        if before.interview.title != after.interview.title { out.interview.title = before.interview.title }
        if before.interview.dictionary != after.interview.dictionary { out.interview.dictionary = before.interview.dictionary }
        out.interview = Self.reverting(coding: out.interview, from: after.interview, to: before.interview)
        // Terms the dictionary loses again lose what was found for them since, also when the interview was waiting
        // to be transcribed then.
        let lost = Set(interview.dictionary).subtracting(out.interview.dictionary)
        guard var now = transcript, let old = before.transcript, let new = after.transcript else {
            out.transcript?.forget(lost)
            return out
        }
        // The smoothing's changes the step applied or took back, first, so corrections compare with the text they
        // were written over. A paragraph corrected since, as an accepted dictionary term corrects it, reads the
        // change as it is again where it still reads as the step left it.
        if let o = old.smoothing?.changes, let n = new.smoothing?.changes, now.smoothing?.changes.count == o.count,
            n.count == o.count
        {
            for i in o.indices where o[i].state != n[i].state {
                let since = now.edits.filter { $0.words.overlaps(o[i].words) } != new.edits.filter { $0.words.overlaps(o[i].words) }
                if !since || (try? now.set(smoothing: i, to: o[i].state)) == nil { now.smoothing!.changes[i].state = o[i].state }
            }
        }
        // A change of speakers only moved text between paragraphs. When something changed that text since, as an
        // accepted dictionary term does, the text as it reads now goes into the paragraphs as they were.
        let moved = Set(old.paragraphs.map(\.words)).symmetricDifference(new.paragraphs.map(\.words))
        let inMoved = { (t: Transcript) in
            t.edits.filter { edit in moved.contains { $0.overlaps(edit.words) } }.sorted { $0.words.lowerBound < $1.words.lowerBound }
        }
        if old.speakerChanges != new.speakerChanges, inMoved(now) != inMoved(new) {
            let shown = now.paragraphs
            now.speakerChanges = old.speakerChanges
            now.regroup(from: shown)
        } else {
            if old.speakerChanges != new.speakerChanges { now.speakerChanges = old.speakerChanges }
            // Corrections, as a paragraph's text: those the change made go, and those it replaced come back, in place
            // of any of the same paragraph. A paragraph that changed since, as an accepted dictionary term changes it,
            // gets back only the words the change wrote over, and keeps the later change's.
            let gone = Self.difference(new.edits, old.edits), back = Self.difference(old.edits, new.edits)
            var merged: Set<Range<Int>> = []
            for range in Set((gone + back).map(\.words)) {
                guard let i = now.edits.firstIndex(where: { $0.words == range }), !gone.contains(now.edits[i]),
                    // A paragraph the change split or joined goes back whole.
                    !(gone + back).contains(where: { $0.words != range && $0.words.overlaps(range) })
                else { continue }
                let recognized = now.baseText(range)
                let text = Self.merge(
                    gone.first { $0.words == range }?.text ?? recognized, now: now.edits[i].text,
                    back: back.first { $0.words == range }?.text ?? recognized)
                if text == recognized { now.edits.remove(at: i) } else { now.edits[i].text = text }
                merged.insert(range)
            }
            for edit in gone where !merged.contains(edit.words) {
                if let i = now.edits.firstIndex(of: edit) { now.edits.remove(at: i) }
            }
            // One the smoothing reads as since, leaving out the same words, is not a correction any more.
            for edit in back where !merged.contains(edit.words) {
                now.edits.removeAll { $0.words.overlaps(edit.words) }
                if edit.text != now.baseText(edit.words) { now.edits.append(edit) }
            }
        }
        now.confirmed.subtract(new.confirmed.subtracting(old.confirmed))
        now.confirmed.formUnion(old.confirmed.subtracting(new.confirmed))
        if old.laughs != new.laughs {
            let laughs = Self.reverting(now.laughs ?? [], from: new.laughs ?? [], to: old.laughs ?? [])
            // Laughs that start at the same moment keep the order they had, and with it their addresses: the second of
            // two equal laughs takes the second one's place.
            let before = old.laughs ?? []
            let place = laughs.indices.map { i in
                let k = laughs[..<i].filter { $0 == laughs[i] }.count
                return before.indices.filter { before[$0] == laughs[i] }.dropFirst(k).first ?? Int.max
            }
            let order = laughs.indices.sorted { (laughs[$0].start, place[$0], $0) < (laughs[$1].start, place[$1], $1) }
            now.laughs = old.laughs == nil && laughs.isEmpty ? nil : order.map { laughs[$0] }
        }
        let key = { (m: Transcript.Match) in "\(m.words) \(m.term) \(m.source)" }
        for i in now.matches.indices {
            if let o = old.matches.first(where: { key($0) == key(now.matches[i]) }),
                let n = new.matches.first(where: { key($0) == key(now.matches[i]) }), o.state != n.state
            {
                now.matches[i].state = o.state
            }
        }
        now.matches.removeAll { m in new.matches.contains { key($0) == key(m) } && !old.matches.contains { key($0) == key(m) } }
        now.matches += old.matches.filter { m in
            !new.matches.contains { key($0) == key(m) } && !now.matches.contains { key($0) == key(m) }
        }
        if let o = old.alternatives, let n = new.alternatives, now.alternatives?.count == o.count, n.count == o.count {
            for i in o.indices where o[i].state != n[i].state { now.alternatives![i].state = o[i].state }
        }
        now.judgedTerms = Self.reverting(now.judgedTerms, from: new.judgedTerms, to: old.judgedTerms)
        now.forget(lost)
        func restore<T: Equatable>(_ part: WritableKeyPath<Transcript, T>) {
            if old[keyPath: part] != new[keyPath: part] { now[keyPath: part] = old[keyPath: part] }
        }
        restore(\.speakerNames)
        restore(\.roles)
        restore(\.speakerColors)
        restore(\.recording)
        restore(\.recordingBookmark)
        restore(\.cleanup)
        now.passages = Transcript.reverting(now.passages, from: new.passages, to: old.passages)
        out.transcript = now
        return out
    }

    /// `now` with the facts, summaries and case summary that came between `new` and `old` taken back, each value on its
    /// own, so one written since stays.
    private static func reverting(coding now: Interview, from new: Interview, to old: Interview) -> Interview {
        var out = now
        for part in [\Interview.facts, \.summaries] {
            let (old, new) = (old[keyPath: part], new[keyPath: part])
            for key in Set(old.keys).union(new.keys) where old[key] != new[key] { out[keyPath: part][key] = old[key] }
        }
        if old.caseSummary != new.caseSummary { out.caseSummary = old.caseSummary }
        return out
    }

    /// `now` with the words that `back` has in place of `base`'s, except where `now` changed the same words: there
    /// the later change stays. The white space between words stays as each text has it.
    private static func merge(_ base: String, now: String, back: String) -> String {
        let a = spacedWords(base).map(\.word), b = spacedWords(back)
        var c = spacedWords(now)
        let later = hunks(a, c.map(\.word))
        // Changes clash where they change the same words, or add words at the same place; words added next to
        // changed ones do not.
        let clash = { (x: Range<Int>, y: Range<Int>) in
            x.isEmpty && y.isEmpty ? x == y : x.lowerBound < y.upperBound && y.lowerBound < x.upperBound
        }
        // From the end, so the places of the words before stay as they are.
        for undo in hunks(a, b.map(\.word)).reversed() where !later.contains(where: { clash($0.x, undo.x) }) {
            let shift = later.filter { $0.x.upperBound <= undo.x.lowerBound }.reduce(0) { $0 + $1.y.count - $1.x.count }
            c.replaceSubrange(undo.x.lowerBound + shift..<undo.x.upperBound + shift, with: b[undo.y])
        }
        return joined(c)
    }

    /// Where `y` differs from `x`: the words of `x` and those of `y` in their place, between the words they share.
    private static func hunks(_ x: [Substring], _ y: [Substring]) -> [(x: Range<Int>, y: Range<Int>)] {
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in y.difference(from: x) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var out: [(x: Range<Int>, y: Range<Int>)] = [], i = 0, j = 0
        while i < x.count || j < y.count {
            let (i0, j0) = (i, j)
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            if i > i0 || j > j0 { out.append((i0..<i, j0..<j)) } else { (i, j) = (i + 1, j + 1) }
        }
        return out
    }

    /// The elements of `a` that `b` lacks, counting repeats.
    private static func difference<T: Equatable>(_ a: [T], _ b: [T]) -> [T] {
        var out = a
        for x in b {
            if let i = out.firstIndex(of: x) { out.remove(at: i) }
        }
        return out
    }

    /// `current` without what came between `old` and `new`, and with what went: in the place of what came, while
    /// there is, so the order of the rest stays.
    private static func reverting<T: Equatable>(_ current: [T], from new: [T], to old: [T]) -> [T] {
        var out = current, went = difference(old, new)
        for x in difference(new, old) {
            guard let i = out.firstIndex(of: x) else { continue }
            if went.isEmpty { out.remove(at: i) } else { out[i] = went.removeFirst() }
        }
        return out + went
    }
}

/// A text's words, split at white space as `Transcript.tokens(of:)` splits it, each with the white space before it.
private func spacedWords(_ text: String) -> [(space: Substring, word: Substring)] {
    var out: [(space: Substring, word: Substring)] = [], i = text.startIndex
    while i < text.endIndex {
        let start = i
        while i < text.endIndex, text[i].isWhitespace { i = text.index(after: i) }
        let word = i
        while i < text.endIndex, !text[i].isWhitespace { i = text.index(after: i) }
        if word < i { out.append((text[start..<word], text[word..<i])) }
    }
    return out
}

/// Words with the white space before each: none before the first, and a space between words that have none.
private func joined(_ words: [(space: Substring, word: Substring)]) -> String {
    words.enumerated().map { n, w in (n == 0 ? "" : w.space.isEmpty ? " " : String(w.space)) + w.word }.joined()
}

extension Transcript {
    public mutating func apply(_ change: Change) throws {
        switch change {
        case .text(let paragraphs):
            for paragraph in paragraphs { try setText(paragraph) }
        case .words(let range, let text):
            try replace(range, with: text)
        case .mark(let address, let action):
            try act(on: address, action)
        case .revertAll:
            edits = []
            for i in matches.indices where matches[i].state == .accepted { matches[i].state = .dismissed }
            for i in alternatives?.indices ?? 0..<0 where alternatives![i].state == .accepted { alternatives![i].state = .dismissed }
        case .revertSmoothing:
            for c in smoothing?.changes.indices ?? 0..<0 where smoothing!.changes[c].state == .applied {
                try set(smoothing: c, to: .reverted)
            }
        case .speaker(let speaker, let name, let color, let interviewer):
            guard speaker >= 0, speaker < speakerCount else { throw Refusal(message: "There is no speaker \(speaker + 1).") }
            while speakerNames.count <= speaker { speakerNames.append(nil) }
            while speakerColors.count <= speaker { speakerColors.append(nil) }
            if let name {
                // On one line: the name stands in laughter tags in the text.
                let name = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                speakerNames[speaker] = name.isEmpty || name == label(of: speaker) ? nil : name
            }
            if let interviewer, interviewer != (speaker < roles.count && roles[speaker] == .interviewer) {
                roles = interviewer ? roles(interviewer: speaker) : []
            }
            if let color {
                guard (0..<Self.colorCount).contains(color) else { throw Refusal(message: "There is no colour \(color).") }
                // Two speakers never share a colour: the one that had it takes this speaker's old colour.
                let old = colorIndex(of: speaker)
                for other in 0..<speakerCount where other != speaker && colorIndex(of: other) == color {
                    while speakerColors.count <= other { speakerColors.append(nil) }
                    speakerColors[other] = old
                }
                speakerColors[speaker] = color
            }
        case .assign(let range, let speaker, let paragraph):
            if paragraph, !paragraphs.contains(where: { $0.words == range }) { throw Self.notAsItWas(range) }
            try assign(range, to: speaker ?? speakerCount)
        case .laugh(let old, let new):
            if let new, new.speakers.contains(where: { !(0..<speakerCount).contains($0) }) {
                throw Refusal(message: "Only speakers 1 to \(speakerCount) can laugh.")
            }
            var laughs = laughs ?? []
            if let old {
                guard let i = laughs.firstIndex(of: old) else { throw Refusal(message: "That laugh is not there any more.") }
                // In its place, so laughs that start at the same moment keep their order, and their addresses.
                if let new { laughs[i] = new } else { laughs.remove(at: i) }
            } else if let new {
                laughs.append(new)
            }
            self.laughs = laughs.sorted { $0.start < $1.start }
        case .laterCorrections(let corrections):
            for correction in corrections { try replace(correction.words, with: correction.text) }
        case .recording(let name, let bookmark):
            recording = name
            recordingBookmark = bookmark
        case .passage(let old, let new):
            try self.change(passage: old, to: new)
        case .title, .dictionary, .summary, .fact, .caseSummary:
            break
        }
    }

    /// Stores a paragraph's text, as a correction unless it is the recognized text, and the laughs whose tags went or
    /// came with it.
    private mutating func setText(_ new: Change.ParagraphText) throws {
        guard let paragraph = paragraphs.first(where: { $0.words == new.words }) else { throw Self.notAsItWas(new.words) }
        // One line, as pasting makes it: a line break starts a paragraph in the window.
        let text = new.text.contains(where: \.isNewline) ? new.text.split(whereSeparator: \.isNewline).joined(separator: " ") : new.text
        store(text, in: paragraph.words)
        guard !new.removed.isEmpty || !new.added.isEmpty else { return }
        var laughs = laughs ?? []
        for laugh in new.removed {
            if let i = laughs.firstIndex(of: laugh) { laughs.remove(at: i) }
        }
        self.laughs = (laughs + new.added).sorted { $0.start < $1.start }
    }

    /// Stores the text of the paragraph of recognized words `paragraph`, as a correction unless it is the recognized
    /// text as cleaned up.
    private mutating func store(_ text: String, in paragraph: Range<Int>) {
        // Corrections of paragraphs the words were in before a change of speakers go too.
        edits.removeAll { $0.words.overlaps(paragraph) }
        if text != baseText(paragraph) { edits.append(Edit(words: paragraph, text: text)) }
    }

    private static func notAsItWas(_ paragraph: Range<Int>) -> Refusal {
        Refusal(message: """
            The paragraph p\(paragraph.lowerBound)-\(paragraph.upperBound - 1) is not as it was: words were given to another speaker. Read the \
            transcript again.
            """)
    }

    /// Writes anew the words of a paragraph at `tokens` (`tokens(of:)`: the recognized words, or the corrected text
    /// split at white space), and leaves the rest of its text as it is.
    private mutating func replace(tokens range: Range<Int>, of paragraph: Paragraph, with text: String) throws {
        var current = self.text(of: paragraph), runs: [Range<String.Index>] = []
        var i = current.startIndex
        if !edits.contains(where: { $0.words == paragraph.words }) {
            // A recognized word may hold a space.
            for word in base(paragraph.words).map(\.word) {
                let end = current.index(i, offsetBy: word.text.count)
                runs.append(i..<end)
                i = end < current.endIndex ? current.index(after: end) : end
            }
        }
        while i < current.endIndex {
            guard !current[i].isWhitespace else {
                i = current.index(after: i)
                continue
            }
            let start = i
            while i < current.endIndex, !current[i].isWhitespace { i = current.index(after: i) }
            runs.append(start..<i)
        }
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var span = runs[range.lowerBound].lowerBound..<runs[range.upperBound - 1].upperBound
        if words.isEmpty {
            // With the space after the words, or before them at the end.
            if range.upperBound < runs.count {
                span = span.lowerBound..<runs[range.upperBound].lowerBound
            } else if range.lowerBound > 0 {
                span = runs[range.lowerBound - 1].upperBound..<span.upperBound
            }
        }
        current.replaceSubrange(span, with: words)
        try setText(Change.ParagraphText(words: paragraph.words, text: current))
    }

    /// Writes anew the words that stand for recognized words: those recognized, those corrected in their place, and
    /// those added between them.
    private mutating func replace(_ range: Range<Int>, with text: String) throws {
        let name = range.count == 1 ? "w\(range.lowerBound)" : "w\(range.lowerBound)-\(range.upperBound - 1)"
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= words.count,
            let paragraph = paragraphs.first(where: { $0.words.contains(range.lowerBound) })
        else { throw Refusal(message: "There are no words \(name).") }
        guard paragraph.words.contains(range.upperBound - 1) else {
            throw Refusal(message: "\(name) is in two paragraphs; change each paragraph's words on their own.")
        }
        let tokens = tokens(of: paragraph)
        let touching = tokens.indices.filter { !tokens[$0].recognized.isEmpty && tokens[$0].recognized.overlaps(range) }
        let covered = touching.map { tokens[$0].recognized }.reduce(range) {
            min($0.lowerBound, $1.lowerBound)..<max($0.upperBound, $1.upperBound)
        }
        guard let first = touching.first, let last = touching.last, covered == range else {
            throw Refusal(message: """
                \(name) is part of a correction of the words w\(covered.lowerBound)-\(covered.upperBound - 1); change \
                those together, or the paragraph \(Self.address(of: paragraph)).
                """)
        }
        try replace(tokens: first..<last + 1, of: paragraph, with: text)
    }

    /// Does what a mark offers: says uncertain words are right, accepts or dismisses a suggestion or what the second
    /// opinion heard, or puts back the recognized words of a correction.
    private mutating func act(on address: String, _ action: Change.MarkAction) throws {
        if address.hasPrefix("r"), let c = smoothing?.changes.indices.first(where: { "r" + Self.span(smoothing!.changes[$0].words) == address }) {
            switch (action, smoothing!.changes[c].state) {
            case (.revert, .applied): try set(smoothing: c, to: .reverted)
            case (.accept, .held), (.accept, .reverted): try set(smoothing: c, to: .applied)
            default:
                throw Refusal(message: """
                    \(action.rawValue.capitalized) is not for \(address), which is \(smoothing!.changes[c].state.rawValue): revert takes \
                    back an applied change, accept applies one that was held or taken back.
                    """)
            }
            return
        }
        guard let (paragraph, mark, tokens) = mark(at: address) else {
            let numbered = paragraphs.flatMap { paragraph in
                let tokens = tokens(of: paragraph)
                return marks(in: paragraph, tokens: tokens).map { self.address(of: $0, in: paragraph, tokens: tokens) }
            }.filter { $0.hasPrefix(address + ".") }
            throw Refusal(message: numbered.isEmpty
                ? "There is no mark \(address) any more; `rigo review list` lists the marks now."
                : "\(numbered.count) corrections are on \(address) now: \(numbered.joined(separator: ", ")). Give one of these.")
        }
        switch (action, mark.kind) {
        case (.confirm, .uncertain(let words, _)):
            confirmed.formUnion(words)
        case (.accept, .suggestion(let m)):
            try replace(tokens: mark.tokens, of: paragraph, with: matches[m].text)
            matches[m].state = .accepted
        case (.accept, .heard(let a)):
            try replace(tokens: mark.tokens, of: paragraph, with: alternatives![a].text)
            alternatives![a].state = .accepted
        case (.dismiss, .suggestion(let m)):
            matches[m].state = .dismissed
        case (.dismiss, .heard(let a)):
            alternatives![a].state = .dismissed
        case (.revert, .correction(let original, _)):
            let recognized = tokens[mark.tokens.lowerBound].recognized
            let text = tokens[mark.tokens].map(\.word.text).joined(separator: " ")
            try replace(tokens: mark.tokens, of: paragraph, with: original)
            // A dictionary match or a second opinion that made the change is set aside.
            for i in matches.indices where matches[i].words == recognized && matches[i].text == text {
                matches[i].state = .dismissed
            }
            for i in alternatives?.indices ?? 0..<0
            where alternatives![i].words == recognized && alternatives![i].text == text {
                alternatives![i].state = .dismissed
            }
        default:
            let marks: [Change.MarkAction: String] = [
                .confirm: "uncertain words (u)", .accept: "suggestions (s) and words heard differently (h)",
                .dismiss: "suggestions (s) and words heard differently (h)",
                .revert: "corrections (c) and smoothing changes (r)",
            ]
            throw Refusal(message: "\(action.rawValue.capitalized) is for \(marks[action]!), not for \(address).")
        }
    }

    /// Applies a smoothing change or takes it back. In a corrected paragraph, the words that read from it, or that it
    /// replaces, are written anew too, so the correction keeps only what was typed; where someone typed over them,
    /// only the change's state changes. A change in two paragraphs, after a change of speakers, reads in neither, so
    /// it can be taken back but not applied.
    mutating func set(smoothing c: Int, to state: Smoothing.State) throws {
        let change = smoothing!.changes[c]
        guard let paragraph = paragraphs.first(where: { $0.words.contains(change.words.lowerBound) }),
            paragraph.words.contains(change.words.upperBound - 1)
        else {
            guard state != .applied else {
                throw Refusal(message: "r\(Self.span(change.words)) is in two paragraphs now that words were given to another speaker.")
            }
            smoothing!.changes[c].state = state
            return
        }
        guard edits.contains(where: { $0.words == paragraph.words }) else {
            smoothing!.changes[c].state = state
            return
        }
        let tokens = tokens(of: paragraph)
        let apply = state == .applied
        let at = tokens.indices.filter {
            apply
                ? !tokens[$0].changed && tokens[$0].smoothed == nil && tokens[$0].recognized.count == 1
                    && change.words.contains(tokens[$0].recognized.lowerBound)
                : tokens[$0].smoothed == c
        }
        let old = apply ? kept(change.words).map(\.text) : change.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let new = apply ? change.text : kept(change.words).map(\.text).joined(separator: " ")
        var texts = tokens.map(\.word.text)
        // Every word of what reads now must still be there as it was.
        if let first = at.first, let last = at.last, at.count == old.count, last - first + 1 == at.count {
            texts.replaceSubrange(first...last, with: new.isEmpty ? [] : [new])
        } else if old.isEmpty, !new.isEmpty, !tokens.contains(where: { $0.recognized.overlaps(change.words) }) {
            let place = tokens.firstIndex { !$0.recognized.isEmpty && $0.recognized.lowerBound >= change.words.upperBound } ?? tokens.count
            texts.insert(new, at: place)
        } else {
            // Typed over: the correction stays as it is, unless it now reads as the text without it.
            smoothing!.changes[c].state = state
            store(edits.first { $0.words == paragraph.words }!.text, in: paragraph.words)
            return
        }
        smoothing!.changes[c].state = state
        store(texts.joined(separator: " "), in: paragraph.words)
    }

    /// Gives recognized words to a speaker. The paragraphs whose words change keep their text as it reads, with
    /// its corrections. Words the cleanup left out between the words and their paragraph's start or end go with them.
    private mutating func assign(_ range: Range<Int>, to speaker: Int) throws {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= words.count else {
            throw Refusal(message: "There are no words \(range.lowerBound)-\(range.upperBound - 1).")
        }
        var range = range
        for paragraph in paragraphs where paragraph.words.overlaps(range) {
            let shown = tokens(of: paragraph).map(\.recognized).filter { !$0.isEmpty }
            let cleanup = self.cleanup
            let hidden = { (words: Range<Int>) in words.allSatisfy { cleanup?[$0] == "" } }
            if paragraph.words.contains(range.lowerBound), !shown.contains(where: { $0.lowerBound < range.lowerBound }),
                hidden(paragraph.words.lowerBound..<range.lowerBound)
            {
                range = paragraph.words.lowerBound..<range.upperBound
            }
            if paragraph.words.contains(range.upperBound - 1), !shown.contains(where: { $0.upperBound > range.upperBound }),
                hidden(range.upperBound..<paragraph.words.upperBound)
            {
                range = range.lowerBound..<paragraph.words.upperBound
            }
        }
        guard speaker >= 0, speaker <= speakerCount else { throw Refusal(message: "There is no speaker \(speaker + 1).") }
        guard speakers[range].contains(where: { $0 != speaker }) else { return }
        // Words corrected or smoothed together stay together, as words can only be changed together.
        let smoothed = smoothing?.changes.filter { $0.state == .applied }.map(\.words) ?? []
        for paragraph in paragraphs where paragraph.words.overlaps(range) {
            let covered = (tokens(of: paragraph).map(\.recognized) + smoothed).filter { $0.overlaps(range) }.reduce(range) {
                min($0.lowerBound, $1.lowerBound)..<max($0.upperBound, $1.upperBound)
            }
            guard covered == range else {
                let name = range.count == 1 ? "w\(range.lowerBound)" : "w\(range.lowerBound)-\(range.upperBound - 1)"
                throw Refusal(message: """
                    \(name) cuts through words corrected or smoothed together; give w\(covered.lowerBound)-\(covered.upperBound - 1) to \
                    the speaker, or the paragraph \(Self.address(of: paragraph)).
                    """)
            }
        }
        let old = paragraphs
        // A new speaker gets a colour nobody has.
        if speaker == speakerCount {
            let used = Set((0..<speaker).map { colorIndex(of: $0) })
            while speakerColors.count <= speaker { speakerColors.append(nil) }
            speakerColors[speaker] = (0..<Self.colorCount).first { !used.contains($0) }
        }
        speakerChanges.append(SpeakerChange(words: range, speaker: speaker))
        regroup(from: old)
    }

    /// Puts the text of `old`, the paragraphs before their speakers changed, into the paragraphs as they are now:
    /// each word with the recognized word it starts at, and with the white space before it. Added words go with the
    /// word before, or at the start of a paragraph with its first.
    mutating func regroup(from old: [Paragraph]) {
        var reading: [(space: Substring, word: Substring, recognized: Int?)] = []
        for paragraph in old {
            var first: Int? = paragraph.words.lowerBound
            // A corrected paragraph's tokens are its words split at white space.
            let spaces = edits.contains { $0.words == paragraph.words } ? spacedWords(text(of: paragraph)).map(\.space) : nil
            for (n, token) in tokens(of: paragraph).enumerated() {
                reading.append((spaces?[n] ?? " ", Substring(token.word.text), token.recognized.isEmpty ? first : token.recognized.lowerBound))
                if !token.recognized.isEmpty { first = nil }
            }
        }
        let new = paragraphs, kept = Set(old.map(\.words))
        var texts = Array(repeating: [(space: Substring, word: Substring)](), count: new.count)
        var q = 0
        for (space, word, recognized) in reading {
            if let recognized { q = new.firstIndex { $0.words.contains(recognized) } ?? q }
            texts[q].append((space, word))
        }
        for (q, paragraph) in new.enumerated() where !kept.contains(paragraph.words) {
            if texts[q].isEmpty, self.kept(paragraph.words).isEmpty {
                // A paragraph of only words the cleanup left out reads as recognized, without the correction of the
                // paragraph they were in.
                edits.removeAll { $0.words.overlaps(paragraph.words) }
            } else {
                store(joined(texts[q]), in: paragraph.words)
            }
        }
    }

    /// The mark at an address, with its paragraph and the paragraph's tokens.
    public func mark(at address: String) -> (paragraph: Paragraph, mark: Mark, tokens: [Token])? {
        guard let word = Int(address.drop { !$0.isNumber }.prefix { $0.isNumber }) else { return nil }
        for paragraph in paragraphs where paragraph.words.contains(word) {
            let tokens = tokens(of: paragraph)
            if let mark = marks(in: paragraph, tokens: tokens).first(where: { self.address(of: $0, in: paragraph, tokens: tokens) == address }) {
                return (paragraph, mark, tokens)
            }
        }
        return nil
    }
}

extension Transcript {
    /// Takes out what was found for dictionary terms the dictionary lost: their pending suggestions go, and they
    /// count as not checked, so adding them again checks again.
    mutating func forget(_ terms: Set<String>) {
        guard !terms.isEmpty else { return }
        matches.removeAll { $0.source == .dictionary && $0.state == .pending && terms.contains($0.term) }
        judgedTerms.removeAll { terms.contains($0) }
    }
}

// MARK: Addresses

extension Transcript {
    /// A paragraph's address: `p` and the numbers of its first and last recognized words, so a paragraph that other
    /// words joined, or that lost some, does not pass for the one that was read.
    public static func address(of paragraph: Paragraph) -> String {
        "p\(paragraph.words.lowerBound)-\(paragraph.words.upperBound - 1)"
    }

    /// A mark's address: its kind's letter and the recognized words it is on, which stay the same while the text
    /// around them changes. Words added between others are `c41+` after word 41, or `c+42` at the start of the
    /// paragraph that begins with word 42. Corrections with the same recognized words, as words typed over some of
    /// what a smoothing change reads as, are numbered in reading order: `c24-26.1`, `c24-26.2`.
    public func address(of mark: Mark, in paragraph: Paragraph, tokens: [Token]) -> String {
        let span = Self.span
        switch mark.kind {
        case .smoothed(let change): return "r" + span(smoothing!.changes[change].words)
        case .uncertain(let words, _): return "u" + span(words)
        case .suggestion(let match): return "s" + span(matches[match].words)
        case .heard(let alternative): return "h" + span(alternatives![alternative].words)
        case .correction:
            let name = { (replaced: Range<Int>) in
                if !replaced.isEmpty { return "c" + span(replaced) }
                return replaced.lowerBound > paragraph.words.lowerBound ? "c\(replaced.lowerBound - 1)+" : "c+\(replaced.lowerBound)"
            }
            let named = name(tokens[mark.tokens.lowerBound].recognized)
            // Each correction starts where changed words start, or change their recognized words.
            let same = tokens.indices.filter { j in
                tokens[j].changed && (j == 0 || !tokens[j - 1].changed || tokens[j - 1].recognized != tokens[j].recognized)
                    && name(tokens[j].recognized) == named
            }
            guard same.count > 1, let n = same.firstIndex(of: mark.tokens.lowerBound) else { return named }
            return named + ".\(n + 1)"
        }
    }

    /// Recognized words as an address names them: "41", or "40-42".
    static func span(_ words: Range<Int>) -> String {
        words.count == 1 ? "\(words.lowerBound)" : "\(words.lowerBound)-\(words.upperBound - 1)"
    }

    /// Each paragraph's text as it reads in the window, with its laughter tags.
    public func readings() -> [String] {
        let paragraphs = paragraphs
        let tokens = paragraphs.map(tokens(of:))
        let laughs = laughs(in: paragraphs) { tokens[$0] }
        let language = tagLanguage
        return paragraphs.indices.map { p in
            reading(of: paragraphs[p], laughs: laughs[p]) { tag(of: $0, speaker: paragraphs[p].speaker, language: language, name: speakerName) }
                .map(\.text).joined().trimmingCharacters(in: .whitespaces)
        }
    }

    /// The laughs' addresses, in their order: `l` and the second each starts at, to a tenth. Laughs that start at the
    /// same get `-1`, `-2` and so on; the address without a number then names none of them, so one read before a
    /// second laugh came there cannot change the wrong one.
    public func laughAddresses() -> [String] {
        let starts = (laughs ?? []).map { "l" + String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), $0.start) }
        var count: [String: Int] = [:], seen: [String: Int] = [:]
        for start in starts { count[start, default: 0] += 1 }
        return starts.map { start in
            guard count[start]! > 1 else { return start }
            seen[start, default: 0] += 1
            return "\(start)-\(seen[start]!)"
        }
    }
}

// MARK: Fix once

extension Transcript {
    /// A paragraph's corrections that replace one recognized word with one word: the word now, by recognized word.
    public func wordCorrections(in paragraph: Paragraph) -> [Int: String] {
        let tokens = tokens(of: paragraph)
        var out: [Int: String] = [:]
        // Not a word one recognized word reads as among others, after a smoothing change.
        for (j, token) in tokens.enumerated()
        where token.changed && token.recognized.count == 1 && tokens.count(where: { $0.recognized == token.recognized }) == 1 {
            // Changed words next to each other replace their recognized words together.
            if (j == 0 || !tokens[j - 1].changed) && (j + 1 == tokens.count || !tokens[j + 1].changed) {
                out[token.recognized.lowerBound] = token.word.text
            }
        }
        return out
    }

    /// The word corrections (`wordCorrections(in:)`) of recognized words, in whichever paragraphs they are now.
    public func wordCorrections(of words: Range<Int>) -> [Int: String] {
        var out: [Int: String] = [:]
        for paragraph in paragraphs where paragraph.words.overlaps(words) {
            for (i, text) in wordCorrections(in: paragraph) where words.contains(i) { out[i] = text }
        }
        return out
    }

    /// The corrections made in a paragraph since `earlier` of its word corrections, applied to the same recognized word
    /// further on, where nobody has changed it or said it is right. A correction counts when it replaces a word of at
    /// least 4 letters that the spell checker knows neither in the transcript's language nor in English, whatever the
    /// case of its first letter, with a name or a word the spell checker does not know: a word the recognizer made
    /// up, which it makes up again where the same is said. Words are compared with their case, apart from the first
    /// letter, and without their punctuation, which each keeps. On the benchmark's oral history (26 hours) that
    /// replaces 11 words an hour, 85 % of them rightly and none that was right; the others get the name in another
    /// form ("Zwickau" where "Zwickauer" was said). The paragraph is its recognized words `visited`, which may be in two
    /// paragraphs now that their speakers changed. `rejected` says whether the spell checker rejects a word in a
    /// language; the app asks the system's.
    public func laterCorrections(
        since earlier: [Int: String], in visited: Range<Int>, language: String,
        rejected: (_ word: String, _ language: String) -> Bool
    ) -> [Change.Correction] {
        let paragraphs = paragraphs
        let here = paragraphs.indices.filter { paragraphs[$0].words.overlaps(visited) }
        guard let p = here.first else { return [] }
        // The words each recognized form was corrected to, with the first recognized word corrected.
        var learned: [String: [(word: String, after: Int)]] = [:]
        for q in here {
            let tokens = tokens(of: paragraphs[q])
            for (i, text) in wordCorrections(in: paragraphs[q]).sorted(by: { $0.key < $1.key })
            where visited.contains(i) && earlier[i] != text {
                let old = Self.parts(of: words[i].text).core, word = Self.parts(of: text).core
                let j = tokens.firstIndex { $0.changed && $0.recognized == i..<i + 1 }!
                let sentenceStart = j == 0 || tokens[j - 1].word.text.last.map(".?!:".contains) == true
                guard old.count >= 4, let first = word.first, Self.key(old) != Self.key(word),
                    !word.contains(where: \.isNumber), rejected(word, language) || first.isUppercase && !sentenceStart,
                    [old, old.prefix(1).uppercased() + old.dropFirst(), old.prefix(1).lowercased() + old.dropFirst()]
                        .allSatisfy({ rejected($0, language) && rejected($0, "en") })
                else { continue }
                learned[Self.key(old), default: []].append((word, i))
            }
        }
        // A form corrected to two different words is left alone.
        let rules = learned.compactMapValues { Set($0.map(\.word)).count == 1 ? $0[0] : nil }
        guard !rules.isEmpty else { return [] }
        var out: [Change.Correction] = []
        for q in p..<paragraphs.count {
            for token in self.tokens(of: paragraphs[q]) where !token.changed && token.smoothed == nil {
                let i = token.recognized.lowerBound, parts = Self.parts(of: token.word.text)
                guard let rule = rules[Self.key(parts.core)], i > rule.after, !confirmed.contains(i) else { continue }
                out.append(Change.Correction(words: i..<i + 1, text: parts.prefix + rule.word + parts.suffix))
            }
        }
        return out
    }

    /// A word without the punctuation around it, and that punctuation.
    private static func parts(of word: String) -> (prefix: String, core: String, suffix: String) {
        let isLetter = { (c: Character) in c.isLetter || c.isNumber }
        let start = word.firstIndex(where: isLetter) ?? word.endIndex
        let end = word[start...].lastIndex(where: isLetter).map(word.index(after:)) ?? start
        return (String(word[..<start]), String(word[start..<end]), String(word[end...]))
    }

    /// A word as corrections compare it, with its first letter in lower case.
    private static func key(_ word: String) -> String {
        word.prefix(1).lowercased() + word.dropFirst()
    }
}

extension Transcript {
    /// Accepts pending dictionary matches the judge is sure of: respellings and margins above `Judge.auto`, where the
    /// recognized words are still as recognized. Names are only suggested.
    public mutating func acceptClearMatches() {
        for i in matches.indices
        where matches[i].source == .dictionary && matches[i].state == .pending
            && (matches[i].margin ?? .infinity) > Judge.auto
        {
            if accept(match: i) { matches[i].state = .accepted }
        }
    }

    /// Adds a match found since the transcription. Words of it the cleanup left out come back, and the smoothing's
    /// changes of them are taken back, so it can be seen and accepted.
    public mutating func add(match: Match) {
        matches.append(match)
        for i in match.words where cleanup?[i] == "" { cleanup![i] = nil }
        for c in smoothing?.changes.indices ?? 0..<0
        where smoothing!.changes[c].state == .applied && smoothing!.changes[c].words.overlaps(match.words) {
            try? set(smoothing: c, to: .reverted)
        }
    }

    /// Takes a smoothing made since the transcript was read, as Smooth gives it, outside the history: its changes in
    /// paragraphs corrected since, or in two paragraphs now, are left out, and those on words said to be right since
    /// are held back, with the others in their sentences. A smoothed transcript keeps its smoothing.
    public mutating func add(smoothing new: Smoothing) {
        guard smoothing == nil else { return }
        let paragraphs = paragraphs
        var new = new
        new.changes.removeAll { change in
            guard let paragraph = paragraphs.first(where: { $0.words.contains(change.words.lowerBound) }) else { return true }
            return !paragraph.words.contains(change.words.upperBound - 1) || edits.contains { $0.words.overlaps(paragraph.words) }
        }
        for c in new.changes.indices where new.changes[c].state == .applied && new.changes[c].words.contains(where: confirmed.contains) {
            (new.changes[c].state, new.changes[c].reason) = (.held, "confirmed")
        }
        new.changes = Smoother.holdingSentences(new.changes, in: paragraphs.map { kept($0.words) })
        smoothing = new
    }

    /// Replaces the recognized words of a match with its text in their paragraph, if they are unchanged there.
    /// Returns whether it did.
    @discardableResult
    public mutating func accept(match i: Int) -> Bool {
        let match = matches[i]
        guard let paragraph = paragraphs.first(where: { $0.words.contains(match.words.lowerBound) }),
            paragraph.words.contains(match.words.upperBound - 1)
        else { return false }
        let tokens = tokens(of: paragraph)
        guard let first = tokens.firstIndex(where: { !$0.changed && $0.recognized.lowerBound == match.words.lowerBound }),
            first + match.words.count <= tokens.count,
            tokens[first..<first + match.words.count].enumerated().allSatisfy({
                !$1.changed && $1.recognized.lowerBound == match.words.lowerBound + $0
            })
        else { return false }
        var words = tokens.map(\.word.text)
        words.replaceSubrange(first..<first + match.words.count, with: [match.text])
        store(words.joined(separator: " "), in: paragraph.words)
        return true
    }
}
