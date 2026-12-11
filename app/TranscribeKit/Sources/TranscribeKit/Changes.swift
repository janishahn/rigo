import Foundation

public struct InterviewState: Equatable, Sendable {
    public var interview: Interview
    public var transcript: Transcript?

    public init(interview: Interview, transcript: Transcript?) {
        self.interview = interview
        self.transcript = transcript
    }
}

public enum Change: Codable, Sendable {
    case text([ParagraphText])
    case words(Range<Int>, String)
    case mark(String, MarkAction)
    case revertAll
    case revertSmoothing
    case speaker(Int, name: String?, color: Int?, interviewer: Bool? = nil)
    case assign(Range<Int>, to: Int?, paragraph: Bool)
    case laugh(old: Transcript.Laugh?, new: Transcript.Laugh?)
    case dictionary(add: [String], remove: [String])
    case title(String)
    case laterCorrections([Correction])
    case recording(String, Data)

    public struct ParagraphText: Codable, Sendable {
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
        case accept, dismiss, revert
    }
}

public struct Refusal: Error {
    public let message: String

    public init(message: String) {
        self.message = message
    }
}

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
        default:
            guard transcript != nil else {
                throw Refusal(message: "“\(interview.title)” has no transcript yet: it is waiting to be transcribed.")
            }
            try transcript!.apply(change)
        }
    }

    public func undoing(_ before: InterviewState, _ after: InterviewState) -> InterviewState {
        var out = self
        if before.interview.title != after.interview.title { out.interview.title = before.interview.title }
        if before.interview.dictionary != after.interview.dictionary { out.interview.dictionary = before.interview.dictionary }
        let lost = Set(interview.dictionary).subtracting(out.interview.dictionary)
        guard var now = transcript, let old = before.transcript, let new = after.transcript else {
            out.transcript?.forget(lost)
            return out
        }
        if let o = old.smoothing?.changes, let n = new.smoothing?.changes, now.smoothing?.changes.count == o.count,
            n.count == o.count
        {
            for i in o.indices where o[i].state != n[i].state {
                let since = now.edits.filter { $0.words.overlaps(o[i].words) } != new.edits.filter { $0.words.overlaps(o[i].words) }
                if !since || (try? now.set(smoothing: i, to: o[i].state)) == nil { now.smoothing!.changes[i].state = o[i].state }
            }
        }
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
            let gone = Self.difference(new.edits, old.edits), back = Self.difference(old.edits, new.edits)
            var merged: Set<Range<Int>> = []
            for range in Set((gone + back).map(\.words)) {
                guard let i = now.edits.firstIndex(where: { $0.words == range }), !gone.contains(now.edits[i]),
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
            for edit in back where !merged.contains(edit.words) {
                now.edits.removeAll { $0.words.overlaps(edit.words) }
                if edit.text != now.baseText(edit.words) { now.edits.append(edit) }
            }
        }
        if old.laughs != new.laughs {
            let laughs = Self.reverting(now.laughs ?? [], from: new.laughs ?? [], to: old.laughs ?? [])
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
        out.transcript = now
        return out
    }

    private static func merge(_ base: String, now: String, back: String) -> String {
        let a = spacedWords(base).map(\.word), b = spacedWords(back)
        var c = spacedWords(now)
        let later = hunks(a, c.map(\.word))
        let clash = { (x: Range<Int>, y: Range<Int>) in
            x.isEmpty && y.isEmpty ? x == y : x.lowerBound < y.upperBound && y.lowerBound < x.upperBound
        }
        for undo in hunks(a, b.map(\.word)).reversed() where !later.contains(where: { clash($0.x, undo.x) }) {
            let shift = later.filter { $0.x.upperBound <= undo.x.lowerBound }.reduce(0) { $0 + $1.y.count - $1.x.count }
            c.replaceSubrange(undo.x.lowerBound + shift..<undo.x.upperBound + shift, with: b[undo.y])
        }
        return joined(c)
    }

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

    private static func difference<T: Equatable>(_ a: [T], _ b: [T]) -> [T] {
        var out = a
        for x in b {
            if let i = out.firstIndex(of: x) { out.remove(at: i) }
        }
        return out
    }

    private static func reverting<T: Equatable>(_ current: [T], from new: [T], to old: [T]) -> [T] {
        var out = current, went = difference(old, new)
        for x in difference(new, old) {
            guard let i = out.firstIndex(of: x) else { continue }
            if went.isEmpty { out.remove(at: i) } else { out[i] = went.removeFirst() }
        }
        return out + went
    }
}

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
        case .revertSmoothing:
            for c in smoothing?.changes.indices ?? 0..<0 where smoothing!.changes[c].state == .applied {
                try set(smoothing: c, to: .reverted)
            }
        case .speaker(let speaker, let name, let color, let interviewer):
            guard speaker >= 0, speaker < speakerCount else { throw Refusal(message: "There is no speaker \(speaker + 1).") }
            while speakerNames.count <= speaker { speakerNames.append(nil) }
            while speakerColors.count <= speaker { speakerColors.append(nil) }
            if let name {
                let name = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                speakerNames[speaker] = name.isEmpty || name == label(of: speaker) ? nil : name
            }
            if let interviewer, interviewer != (speaker < roles.count && roles[speaker] == .interviewer) {
                roles = interviewer ? roles(interviewer: speaker) : []
            }
            if let color {
                guard (0..<Self.colorCount).contains(color) else { throw Refusal(message: "There is no colour \(color).") }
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

    private mutating func setText(_ new: Change.ParagraphText) throws {
        guard let paragraph = paragraphs.first(where: { $0.words == new.words }) else { throw Self.notAsItWas(new.words) }
        let text = new.text.contains(where: \.isNewline) ? new.text.split(whereSeparator: \.isNewline).joined(separator: " ") : new.text
        store(text, in: paragraph.words)
        guard !new.removed.isEmpty || !new.added.isEmpty else { return }
        var laughs = laughs ?? []
        for laugh in new.removed {
            if let i = laughs.firstIndex(of: laugh) { laughs.remove(at: i) }
        }
        self.laughs = (laughs + new.added).sorted { $0.start < $1.start }
    }

    private mutating func store(_ text: String, in paragraph: Range<Int>) {
        edits.removeAll { $0.words.overlaps(paragraph) }
        if text != baseText(paragraph) { edits.append(Edit(words: paragraph, text: text)) }
    }

    private static func notAsItWas(_ paragraph: Range<Int>) -> Refusal {
        Refusal(message: """
            The paragraph p\(paragraph.lowerBound)-\(paragraph.upperBound - 1) is not as it was: words were given to another speaker. Read the \
            transcript again.
            """)
    }

    private mutating func replace(tokens range: Range<Int>, of paragraph: Paragraph, with text: String) throws {
        var current = self.text(of: paragraph), runs: [Range<String.Index>] = []
        var i = current.startIndex
        if !edits.contains(where: { $0.words == paragraph.words }) {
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
            if range.upperBound < runs.count {
                span = span.lowerBound..<runs[range.upperBound].lowerBound
            } else if range.lowerBound > 0 {
                span = runs[range.lowerBound - 1].upperBound..<span.upperBound
            }
        }
        current.replaceSubrange(span, with: words)
        try setText(Change.ParagraphText(words: paragraph.words, text: current))
    }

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
        case (.accept, .suggestion(let m)):
            try replace(tokens: mark.tokens, of: paragraph, with: matches[m].text)
            matches[m].state = .accepted
        case (.dismiss, .suggestion(let m)):
            matches[m].state = .dismissed
        case (.revert, .correction(let original, _)):
            let recognized = tokens[mark.tokens.lowerBound].recognized
            let text = tokens[mark.tokens].map(\.word.text).joined(separator: " ")
            try replace(tokens: mark.tokens, of: paragraph, with: original)
            for i in matches.indices where matches[i].words == recognized && matches[i].text == text {
                matches[i].state = .dismissed
            }
        default:
            let marks: [Change.MarkAction: String] = [
                .accept: "suggestions (s)", .dismiss: "suggestions (s)", .revert: "corrections (c) and smoothing changes (r)",
            ]
            throw Refusal(message: "\(action.rawValue.capitalized) is for \(marks[action]!), not for \(address).")
        }
    }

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
        if let first = at.first, let last = at.last, at.count == old.count, last - first + 1 == at.count {
            texts.replaceSubrange(first...last, with: new.isEmpty ? [] : [new])
        } else if old.isEmpty, !new.isEmpty, !tokens.contains(where: { $0.recognized.overlaps(change.words) }) {
            let place = tokens.firstIndex { !$0.recognized.isEmpty && $0.recognized.lowerBound >= change.words.upperBound } ?? tokens.count
            texts.insert(new, at: place)
        } else {
            smoothing!.changes[c].state = state
            store(edits.first { $0.words == paragraph.words }!.text, in: paragraph.words)
            return
        }
        smoothing!.changes[c].state = state
        store(texts.joined(separator: " "), in: paragraph.words)
    }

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
        if speaker == speakerCount {
            let used = Set((0..<speaker).map { colorIndex(of: $0) })
            while speakerColors.count <= speaker { speakerColors.append(nil) }
            speakerColors[speaker] = (0..<Self.colorCount).first { !used.contains($0) }
        }
        speakerChanges.append(SpeakerChange(words: range, speaker: speaker))
        regroup(from: old)
    }

    mutating func regroup(from old: [Paragraph]) {
        var reading: [(space: Substring, word: Substring, recognized: Int?)] = []
        for paragraph in old {
            var first: Int? = paragraph.words.lowerBound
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
                edits.removeAll { $0.words.overlaps(paragraph.words) }
            } else {
                store(joined(texts[q]), in: paragraph.words)
            }
        }
    }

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
    mutating func forget(_ terms: Set<String>) {
        guard !terms.isEmpty else { return }
        matches.removeAll { $0.source == .dictionary && $0.state == .pending && terms.contains($0.term) }
        judgedTerms.removeAll { terms.contains($0) }
    }
}

extension Transcript {
    public static func address(of paragraph: Paragraph) -> String {
        "p\(paragraph.words.lowerBound)-\(paragraph.words.upperBound - 1)"
    }

    public func address(of mark: Mark, in paragraph: Paragraph, tokens: [Token]) -> String {
        let span = Self.span
        switch mark.kind {
        case .smoothed(let change): return "r" + span(smoothing!.changes[change].words)
        case .suggestion(let match): return "s" + span(matches[match].words)
        case .correction:
            let name = { (replaced: Range<Int>) in
                if !replaced.isEmpty { return "c" + span(replaced) }
                return replaced.lowerBound > paragraph.words.lowerBound ? "c\(replaced.lowerBound - 1)+" : "c+\(replaced.lowerBound)"
            }
            let named = name(tokens[mark.tokens.lowerBound].recognized)
            let same = tokens.indices.filter { j in
                tokens[j].changed && (j == 0 || !tokens[j - 1].changed || tokens[j - 1].recognized != tokens[j].recognized)
                    && name(tokens[j].recognized) == named
            }
            guard same.count > 1, let n = same.firstIndex(of: mark.tokens.lowerBound) else { return named }
            return named + ".\(n + 1)"
        }
    }

    static func span(_ words: Range<Int>) -> String {
        words.count == 1 ? "\(words.lowerBound)" : "\(words.lowerBound)-\(words.upperBound - 1)"
    }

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

extension Transcript {
    public func wordCorrections(in paragraph: Paragraph) -> [Int: String] {
        let tokens = tokens(of: paragraph)
        var out: [Int: String] = [:]
        for (j, token) in tokens.enumerated()
        where token.changed && token.recognized.count == 1 && tokens.count(where: { $0.recognized == token.recognized }) == 1 {
            if (j == 0 || !tokens[j - 1].changed) && (j + 1 == tokens.count || !tokens[j + 1].changed) {
                out[token.recognized.lowerBound] = token.word.text
            }
        }
        return out
    }

    public func wordCorrections(of words: Range<Int>) -> [Int: String] {
        var out: [Int: String] = [:]
        for paragraph in paragraphs where paragraph.words.overlaps(words) {
            for (i, text) in wordCorrections(in: paragraph) where words.contains(i) { out[i] = text }
        }
        return out
    }

    public func laterCorrections(
        since earlier: [Int: String], in visited: Range<Int>, language: String,
        rejected: (_ word: String, _ language: String) -> Bool
    ) -> [Change.Correction] {
        let paragraphs = paragraphs
        let here = paragraphs.indices.filter { paragraphs[$0].words.overlaps(visited) }
        guard let p = here.first else { return [] }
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
        let rules = learned.compactMapValues { Set($0.map(\.word)).count == 1 ? $0[0] : nil }
        guard !rules.isEmpty else { return [] }
        var out: [Change.Correction] = []
        for q in p..<paragraphs.count {
            for token in self.tokens(of: paragraphs[q]) where !token.changed && token.smoothed == nil {
                let i = token.recognized.lowerBound, parts = Self.parts(of: token.word.text)
                guard let rule = rules[Self.key(parts.core)], i > rule.after else { continue }
                out.append(Change.Correction(words: i..<i + 1, text: parts.prefix + rule.word + parts.suffix))
            }
        }
        return out
    }

    private static func parts(of word: String) -> (prefix: String, core: String, suffix: String) {
        let isLetter = { (c: Character) in c.isLetter || c.isNumber }
        let start = word.firstIndex(where: isLetter) ?? word.endIndex
        let end = word[start...].lastIndex(where: isLetter).map(word.index(after:)) ?? start
        return (String(word[..<start]), String(word[start..<end]), String(word[end...]))
    }

    private static func key(_ word: String) -> String {
        word.prefix(1).lowercased() + word.dropFirst()
    }
}

extension Transcript {
    public mutating func acceptClearMatches() {
        for i in matches.indices where matches[i].source == .dictionary && matches[i].state == .pending && matches[i].clear {
            if accept(match: i) { matches[i].state = .accepted }
        }
    }

    public mutating func add(match: Match) {
        matches.append(match)
        for i in match.words where cleanup?[i] == "" { cleanup![i] = nil }
        for c in smoothing?.changes.indices ?? 0..<0
        where smoothing!.changes[c].state == .applied && smoothing!.changes[c].words.overlaps(match.words) {
            try? set(smoothing: c, to: .reverted)
        }
    }

    public mutating func add(smoothing new: Smoothing) {
        guard smoothing == nil else { return }
        let paragraphs = paragraphs
        var new = new
        new.changes.removeAll { change in
            guard let paragraph = paragraphs.first(where: { $0.words.contains(change.words.lowerBound) }) else { return true }
            return !paragraph.words.contains(change.words.upperBound - 1) || edits.contains { $0.words.overlaps(paragraph.words) }
        }
        smoothing = new
    }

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
