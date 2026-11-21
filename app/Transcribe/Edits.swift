import AppKit
import TranscribeKit

/// Who made a change. Undo names an agent's changes as theirs; the transcript does not record it.
enum Actor: String, Codable, Sendable {
    case user, agent
}

/// An interview as changes see it: its own data, and its transcript once there is one.
struct InterviewState: Equatable, Sendable {
    var interview: Interview
    var transcript: Transcript?
}

/// A change of an interview, made in the window or by the command line, which undo takes back as one step. Words
/// are the recognized words, whose numbers stay the same while the text changes; marks are addressed as
/// `transcribe review list` lists them (`Transcript.address(of:in:tokens:)`).
enum Change: Codable, Sendable {
    /// Paragraphs' text without their laughter tags, with the laughs whose tags went or came with the text: typing in
    /// the window, or a paragraph an agent writes anew.
    case text([ParagraphText])
    /// The words that stand for recognized words, written anew; empty text removes them.
    case words(Range<Int>, String)
    /// What a mark offers, by its address.
    case mark(String, MarkAction)
    /// The recognized text everywhere again; what accepted suggestions and differences put in counts as dismissed.
    case revertAll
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

    struct ParagraphText: Codable, Sendable {
        /// The paragraph's recognized words.
        var words: Range<Int>
        var text: String
        var removed: [Transcript.Laugh] = []
        var added: [Transcript.Laugh] = []
    }

    struct Correction: Codable, Sendable, Equatable {
        var words: Range<Int>
        var text: String
    }

    enum MarkAction: String, Codable, Sendable {
        case confirm, accept, dismiss, revert
    }

    /// What the change is called in the Edit menu.
    func name(by actor: Actor) -> String {
        switch self {
        case .text: actor == .user ? String(localized: "Typing") : String(localized: "Edit Text")
        case .words: String(localized: "Edit Text")
        case .mark(let address, let action):
            switch (action, address.first) {
            case (.confirm, _): String(localized: "Looks Right")
            case (.accept, "h"): String(localized: "Replace")
            case (.accept, _): String(localized: "Accept Suggestion")
            case (.dismiss, "h"): String(localized: "Keep Words")
            case (.dismiss, _): String(localized: "Dismiss Suggestion")
            case (.revert, _): String(localized: "Revert to Original")
            }
        case .revertAll: String(localized: "Revert All Corrections")
        case .speaker(_, nil, nil, _?): String(localized: "Change Roles")
        case .speaker: String(localized: "Rename Speaker")
        case .assign: String(localized: "Change Speaker")
        case .laugh(nil, _): String(localized: "Add Laughter")
        case .laugh(_, nil): String(localized: "Remove Laughter")
        case .laugh: String(localized: "Change Laughter")
        case .dictionary: String(localized: "Change Dictionary")
        case .title: String(localized: "Rename Interview")
        case .laterCorrections: String(localized: "Correct Later Occurrences")
        case .recording: String(localized: "Locate Recording")
        }
    }
}

/// Why a change cannot be made, for the command line and the window's beep.
struct Refusal: Error {
    let message: String
}

// MARK: Making changes

extension InterviewState {
    mutating func apply(_ change: Change) throws {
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
        default:
            guard transcript != nil else {
                throw Refusal(message: "“\(interview.title)” has no transcript yet: it is waiting to be transcribed.")
            }
            try transcript!.apply(change)
        }
    }

    /// The snapshot with what a change did taken back: each part it changed goes back to how it was before it, and
    /// the rest stays as it is now, such as what a dictionary check found since.
    func undoing(_ before: InterviewState, _ after: InterviewState) -> InterviewState {
        var out = self
        if before.interview.title != after.interview.title { out.interview.title = before.interview.title }
        if before.interview.dictionary != after.interview.dictionary { out.interview.dictionary = before.interview.dictionary }
        // Terms the dictionary loses again lose what was found for them since, also when the interview was waiting
        // to be transcribed then.
        let lost = Set(interview.dictionary).subtracting(out.interview.dictionary)
        guard var now = transcript, let old = before.transcript, let new = after.transcript else {
            out.transcript?.forget(lost)
            return out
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
                let recognized = now.words[range].map(\.text).joined(separator: " ")
                let text = Self.merge(
                    gone.first { $0.words == range }?.text ?? recognized, now: now.edits[i].text,
                    back: back.first { $0.words == range }?.text ?? recognized)
                if text == recognized { now.edits.remove(at: i) } else { now.edits[i].text = text }
                merged.insert(range)
            }
            for edit in gone where !merged.contains(edit.words) {
                if let i = now.edits.firstIndex(of: edit) { now.edits.remove(at: i) }
            }
            for edit in back where !merged.contains(edit.words) {
                now.edits.removeAll { $0.words.overlaps(edit.words) }
                now.edits.append(edit)
            }
        }
        now.confirmed.subtract(new.confirmed.subtracting(old.confirmed))
        now.confirmed.formUnion(old.confirmed.subtracting(new.confirmed))
        if old.laughs != new.laughs {
            let laughs = Self.reverting(now.laughs ?? [], from: new.laughs ?? [], to: old.laughs ?? [])
            now.laughs = old.laughs == nil && laughs.isEmpty ? nil : laughs.sorted { $0.start < $1.start }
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
        if old.speakerNames != new.speakerNames { now.speakerNames = old.speakerNames }
        if old.roles != new.roles { now.roles = old.roles }
        if old.speakerColors != new.speakerColors { now.speakerColors = old.speakerColors }
        if old.recording != new.recording { now.recording = old.recording }
        if old.recordingBookmark != new.recordingBookmark { now.recordingBookmark = old.recordingBookmark }
        out.transcript = now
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
    mutating func apply(_ change: Change) throws {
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
                guard Palette.speakers.indices.contains(color) else { throw Refusal(message: "There is no colour \(color).") }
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
        case .title, .dictionary:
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
    /// text.
    private mutating func store(_ text: String, in paragraph: Range<Int>) {
        // Corrections of paragraphs the words were in before a change of speakers go too.
        edits.removeAll { $0.words.overlaps(paragraph) }
        if text != words[paragraph].map(\.text).joined(separator: " ") { edits.append(Edit(words: paragraph, text: text)) }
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
            for word in words[paragraph.words] {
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
        guard let (paragraph, mark, tokens) = mark(at: address) else {
            throw Refusal(message: "There is no mark \(address) any more; `transcribe review list` lists the marks now.")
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
                .dismiss: "suggestions (s) and words heard differently (h)", .revert: "corrections (c)",
            ]
            throw Refusal(message: "\(action.rawValue.capitalized) is for \(marks[action]!), not for \(address).")
        }
    }

    /// Gives recognized words to a speaker. The paragraphs whose words change keep their text as it reads, with
    /// its corrections.
    private mutating func assign(_ range: Range<Int>, to speaker: Int) throws {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= words.count else {
            throw Refusal(message: "There are no words \(range.lowerBound)-\(range.upperBound - 1).")
        }
        guard speaker >= 0, speaker <= speakerCount else { throw Refusal(message: "There is no speaker \(speaker + 1).") }
        guard speakers[range].contains(where: { $0 != speaker }) else { return }
        // Words corrected together stay together, as words can only be changed together.
        for paragraph in paragraphs where paragraph.words.overlaps(range) {
            let covered = tokens(of: paragraph).map(\.recognized).filter { $0.overlaps(range) }.reduce(range) {
                min($0.lowerBound, $1.lowerBound)..<max($0.upperBound, $1.upperBound)
            }
            guard covered == range else {
                let name = range.count == 1 ? "w\(range.lowerBound)" : "w\(range.lowerBound)-\(range.upperBound - 1)"
                throw Refusal(message: """
                    \(name) cuts through words corrected together; give w\(covered.lowerBound)-\(covered.upperBound - 1) to \
                    the speaker, or the paragraph \(Self.address(of: paragraph)).
                    """)
            }
        }
        let old = paragraphs
        // A new speaker gets a colour nobody has.
        if speaker == speakerCount {
            let used = Set((0..<speaker).map { colorIndex(of: $0) })
            while speakerColors.count <= speaker { speakerColors.append(nil) }
            speakerColors[speaker] = Palette.speakers.indices.first { !used.contains($0) }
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
        for (q, paragraph) in new.enumerated() where !kept.contains(paragraph.words) { store(joined(texts[q]), in: paragraph.words) }
    }

    /// The mark at an address, with its paragraph and the paragraph's tokens.
    func mark(at address: String) -> (paragraph: Paragraph, mark: Mark, tokens: [Token])? {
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
    static func address(of paragraph: Paragraph) -> String {
        "p\(paragraph.words.lowerBound)-\(paragraph.words.upperBound - 1)"
    }

    /// A mark's address: its kind's letter and the recognized words it is on, which stay the same while the text
    /// around them changes. Words added between others are `c41+` after word 41, or `c+42` at the start of the
    /// paragraph that begins with word 42.
    func address(of mark: Mark, in paragraph: Paragraph, tokens: [Token]) -> String {
        func span(_ words: Range<Int>) -> String {
            words.count == 1 ? "\(words.lowerBound)" : "\(words.lowerBound)-\(words.upperBound - 1)"
        }
        switch mark.kind {
        case .uncertain(let words, _): return "u" + span(words)
        case .suggestion(let match): return "s" + span(matches[match].words)
        case .heard(let alternative): return "h" + span(alternatives![alternative].words)
        case .correction:
            let replaced = tokens[mark.tokens.lowerBound].recognized
            if !replaced.isEmpty { return "c" + span(replaced) }
            return replaced.lowerBound > paragraph.words.lowerBound ? "c\(replaced.lowerBound - 1)+" : "c+\(replaced.lowerBound)"
        }
    }

    /// Each paragraph's text as it reads in the window, with its laughter tags.
    func readings() -> [String] {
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
    func laughAddresses() -> [String] {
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
    /// The spell checker's language for the transcript; without one, corrections are not carried further.
    @MainActor
    var spellLanguage: String? {
        language.map(\.rawValue).flatMap { NSSpellChecker.shared.availableLanguages.contains($0) ? $0 : nil }
    }

    /// A paragraph's corrections that replace one recognized word with one word: the word now, by recognized word.
    func wordCorrections(in paragraph: Paragraph) -> [Int: String] {
        let tokens = tokens(of: paragraph)
        var out: [Int: String] = [:]
        for (j, token) in tokens.enumerated() where token.changed && token.recognized.count == 1 {
            // Changed words next to each other replace their recognized words together.
            if (j == 0 || !tokens[j - 1].changed) && (j + 1 == tokens.count || !tokens[j + 1].changed) {
                out[token.recognized.lowerBound] = token.word.text
            }
        }
        return out
    }

    /// The word corrections (`wordCorrections(in:)`) of recognized words, in whichever paragraphs they are now.
    func wordCorrections(of words: Range<Int>) -> [Int: String] {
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
    /// paragraphs now that their speakers changed.
    @MainActor
    func laterCorrections(since earlier: [Int: String], in visited: Range<Int>, language: String) -> [Change.Correction] {
        let paragraphs = paragraphs
        let here = paragraphs.indices.filter { paragraphs[$0].words.overlaps(visited) }
        guard let p = here.first else { return [] }
        var loaded: Set<String> = []
        let rejected = { (word: String, language: String) in
            if loaded.insert(language).inserted { NSSpellChecker.shared.loadWords(of: language) }
            return NSSpellChecker.shared.checkSpelling(
                of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
            ).location != NSNotFound
        }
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
            for token in self.tokens(of: paragraphs[q]) where !token.changed {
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

// MARK: History

/// Each interview's changes, in order, for undo and redo: one history per interview, which the window's Edit menu and
/// `transcribe undo` take back from the newest, whoever made them.
@MainActor @Observable
final class Edits {
    struct Entry {
        let name: String
        let actor: Actor
        let date: Date
        let before: InterviewState
        var after: InterviewState
        /// The paragraph (its first word) the user is typing in, while typing there adds to this entry.
        var typing: Int?

        /// The name in the Edit menu.
        var title: String {
            actor == .agent ? String(localized: "\(name) (Agent)") : name
        }
    }

    struct History {
        var done: [Entry] = []
        var undone: [Entry] = []
    }

    /// Where the last change that did not come from typing came from, so its window shows it.
    enum Origin {
        case window, agent, undo, redo
    }

    private(set) var histories: [UUID: History] = [:]
    @ObservationIgnored private(set) var last: (id: UUID, origin: Origin, count: Int)?
    @ObservationIgnored private var count = 0
    /// Undo goes back this far.
    private static let limit = 500

    nonisolated init() {}

    func record(_ entry: Entry, of id: UUID, from origin: Origin) {
        var history = histories[id] ?? History()
        history.undone = []
        if let typing = entry.typing, let top = history.done.last, top.typing == typing {
            history.done[history.done.count - 1].after = entry.after
        } else {
            if !history.done.isEmpty { history.done[history.done.count - 1].typing = nil }
            history.done.append(entry)
            if history.done.count > Self.limit { history.done.removeFirst() }
        }
        histories[id] = history
        if entry.typing == nil { moved(id, origin) }
    }

    /// Ends the typing that adds to the newest entry: the caret moved, or something else changed the interview.
    func closeTyping(_ id: UUID) {
        guard let count = histories[id]?.done.count, count > 0, histories[id]!.done[count - 1].typing != nil else { return }
        histories[id]!.done[count - 1].typing = nil
    }

    func takeUndo(_ id: UUID) -> Entry? {
        histories[id]?.done.popLast()
    }

    func takeRedo(_ id: UUID) -> Entry? {
        histories[id]?.undone.popLast()
    }

    func undid(_ entry: Entry, of id: UUID) {
        var entry = entry
        entry.typing = nil
        histories[id, default: History()].undone.append(entry)
        moved(id, .undo)
    }

    func redid(_ entry: Entry, of id: UUID) {
        histories[id, default: History()].done.append(entry)
        moved(id, .redo)
    }

    func forget(_ id: UUID) {
        histories[id] = nil
    }

    private func moved(_ id: UUID, _ origin: Origin) {
        count += 1
        last = (id, origin, count)
    }
}
