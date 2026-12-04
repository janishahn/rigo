import Foundation

/// A label the user gives passages (`Transcript.Passage`). A code under another is its subcode; a code under none is a
/// main code, a column of the table.
public struct Code: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    /// The code it is a subcode of; nil for a main code.
    public var parent: UUID?
    /// What the code means; empty until the user says.
    public var definition: String
    /// A passage chosen to show the code; nil for none, and read as none once the passage is gone.
    public var example: PassageRef?

    public init(id: UUID = UUID(), name: String, parent: UUID? = nil, definition: String = "", example: PassageRef? = nil) {
        self.id = id
        self.name = name
        self.parent = parent
        self.definition = definition
        self.example = example
    }
}

/// A passage of an interview, by the ids of both.
public struct PassageRef: Codable, Sendable, Equatable, Hashable {
    public var interview: UUID
    public var passage: UUID

    public init(interview: UUID, passage: UUID) {
        self.interview = interview
        self.passage = passage
    }
}

/// Something each interview has a value of, such as Group or Age; the project says which facts there are.
public struct Fact: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}

/// A question of the project's interview guide.
public struct GuideQuestion: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    /// As the guide numbers it, such as "3.1"; empty for a question without a number.
    public var number: String
    public var text: String

    public init(id: UUID = UUID(), number: String, text: String) {
        self.id = id
        self.number = number
        self.text = text
    }

    /// An interview guide's questions as pasted: one a line, with its number where the line starts with one ("3",
    /// "3.1", "3.1." or "3.1)"). Empty lines are left out, and spaces and tabs within a line, as a table pasted from
    /// Word has, read as one space.
    public static func questions(in text: String) -> [GuideQuestion] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let line = line.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !line.isEmpty else { return nil }
            if let numbered = line.wholeMatch(of: /(\d+(?:\.\d+)*)[.)]?\s+(.+)/) {
                return GuideQuestion(number: String(numbered.1), text: String(numbered.2))
            }
            return GuideQuestion(number: "", text: line)
        }
    }

    /// The questions in a text, keeping the ids of those a guide has already, so a guide set again changes only what
    /// changed.
    public static func questions(in text: String, keeping existing: [GuideQuestion]) -> [GuideQuestion] {
        var old = existing
        return questions(in: text).map { question in
            guard let i = old.firstIndex(where: { $0.number == question.number && $0.text == question.text }) else { return question }
            return old.remove(at: i)
        }
    }
}

// MARK: Passages

extension Transcript {
    /// Recognized words the user coded or wrote a note on. Its text is the text over the words as it reads, so
    /// corrections, the smoothing and changes of speakers never move it.
    public struct Passage: Codable, Sendable, Equatable, Identifiable {
        public var id: UUID
        public var words: Range<Int>
        /// The ids of its codes, in the order they were given; none for a note in the margin.
        public var codes: [UUID]
        public var note: String?

        public init(id: UUID = UUID(), words: Range<Int>, codes: [UUID], note: String? = nil) {
            self.id = id
            self.words = words
            self.codes = codes
            self.note = note
        }
    }

    /// The passage on exactly these recognized words.
    public func passage(at words: Range<Int>) -> Passage? {
        passages.first { $0.words == words }
    }

    /// The change that gives recognized words codes, and a note if one is given: the passage on exactly these words
    /// gets them, or a new one.
    public func coding(_ words: Range<Int>, with codes: [UUID], note: String? = nil) -> Change {
        guard let old = passage(at: words) else { return .passage(old: nil, new: Passage(words: words, codes: codes, note: note)) }
        var new = old
        new.codes += codes.filter { !old.codes.contains($0) }
        if let note { new.note = note }
        return .passage(old: old, new: new)
    }

    /// Adds, changes or removes a passage. A passage without codes and without a note goes; one passage has any words.
    mutating func change(passage old: Passage?, to new: Passage?) throws {
        var passages = passages
        if let old {
            guard let i = passages.firstIndex(of: old) else {
                throw Refusal(message: """
                    The passage w\(Self.span(old.words)) is not as it was any more; `rigo passage list` lists the passages now.
                    """)
            }
            passages.remove(at: i)
        }
        if var new {
            guard !new.words.isEmpty, new.words.lowerBound >= 0, new.words.upperBound <= words.count else {
                throw Refusal(message: "There are no words w\(new.words.lowerBound)-\(new.words.upperBound - 1).")
            }
            guard !passages.contains(where: { $0.id == new.id || $0.words == new.words }) else {
                throw Refusal(message: "w\(Self.span(new.words)) is a passage already; change that one.")
            }
            var codes: [UUID] = []
            for code in new.codes where !codes.contains(code) { codes.append(code) }
            new.codes = codes
            if new.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { new.note = nil }
            if !new.codes.isEmpty || new.note != nil { passages.append(new) }
        }
        self.passages = passages.sorted(by: Self.inOrder)
    }

    static func inOrder(_ a: Passage, _ b: Passage) -> Bool {
        (a.words.lowerBound, a.words.upperBound) < (b.words.lowerBound, b.words.upperBound)
    }

    /// `now` with what came between `new` and `old` taken back, passage by passage: those the step added or changed
    /// go, and those it removed or changed come back as they were, unless a passage on their words came since.
    static func reverting(_ now: [Passage], from new: [Passage], to old: [Passage]) -> [Passage] {
        let came = new.filter { !old.contains($0) }, went = old.filter { !new.contains($0) }
        var out = now.filter { passage in !came.contains { $0.id == passage.id } }
        for passage in went where !out.contains(where: { $0.id == passage.id || $0.words == passage.words }) { out.append(passage) }
        return out.sorted(by: inOrder)
    }

    /// A passage as it reads (`quotes(of:)`).
    public struct Quote: Sendable {
        public var passage: Passage
        /// Each paragraph the passage is in, by its index in `paragraphs`, and its text there.
        public var parts: [(paragraph: Int, text: String)]
        /// When its first word starts and its last ends in the recording.
        public var start: TimeInterval
        public var end: TimeInterval

        /// Its text, its paragraphs' parts joined with a space.
        public var text: String { parts.map(\.text).joined(separator: " ") }
    }

    /// Passages as they read: in each paragraph the words that stand for their recognized words, the words added
    /// between those, and the laughter tags between and right after them. Worked out together, as each needs the paragraphs and the
    /// laughter of the whole transcript.
    public func quotes(of passages: [Passage]) -> [Quote] {
        let paragraphs = paragraphs
        var tokens: [Int: [Token]] = [:]
        func read(_ p: Int) -> [Token] {
            if let read = tokens[p] { return read }
            let read = self.tokens(of: paragraphs[p])
            tokens[p] = read
            return read
        }
        let laughs = laughs(in: paragraphs, tokens: read)
        let language = tagLanguage
        return passages.map { passage in
            var parts: [(paragraph: Int, text: String)] = []
            var start: TimeInterval?, end = words[passage.words.upperBound - 1].end
            for p in paragraphs.indices where paragraphs[p].words.overlaps(passage.words) {
                let tokens = read(p)
                let inside = tokens.indices.filter { !tokens[$0].recognized.isEmpty && tokens[$0].recognized.overlaps(passage.words) }
                guard let first = inside.first, let last = inside.last else { continue }
                var texts = tokens[first...last].map(\.word.text)
                // From the last, so the places of those before stay; a laugh has its place after the token before it,
                // so one right after the passage's last word is the passage's.
                for (laugh, after) in laughs[p].reversed() where after > first && after <= last + 1 {
                    texts.insert(tag(of: laugh, speaker: paragraphs[p].speaker, language: language, name: speakerName), at: after - first)
                }
                parts.append((p, texts.joined(separator: " ")))
                start = start ?? tokens[first].word.start
                end = tokens[last].word.end
            }
            return Quote(passage: passage, parts: parts, start: start ?? words[passage.words.lowerBound].start, end: end)
        }
    }
}

// MARK: The guide

extension Transcript {
    /// Where each question of an interview guide is asked: the first paragraph of the interviewer with a question (a
    /// sentence that ends in "?") that has at least half of the guide question's words, and two of them where the
    /// guide question has two or more. Words count from three letters, without the most common German and English
    /// ones, and by their first five letters, so "Erfahrung" finds "Erfahrungen". Nil for a question not asked, and for
    /// every question while nobody is the interviewer (`roles`): Rigo never files answers under questions by itself.
    public func asked(_ guide: [GuideQuestion]) -> [(words: Range<Int>, time: TimeInterval)?] {
        let paragraphs = paragraphs.filter { $0.speaker < roles.count && roles[$0.speaker] == .interviewer }
        let questions = paragraphs.map { paragraph in Self.questions(in: text(of: paragraph)).map(Self.keywords) }
        return guide.map { question in
            let wanted = Self.keywords(question.text)
            guard !wanted.isEmpty,
                let p = questions.indices.first(where: { questions[$0].contains { asked in
                    let found = wanted.intersection(asked).count
                    return found * 2 >= wanted.count && found >= min(2, wanted.count)
                } })
            else { return nil }
            let words = paragraphs[p].words
            return (words, tokens(of: paragraphs[p]).first?.word.start ?? self.words[words.lowerBound].start)
        }
    }

    /// The sentences of a text that end in a question mark.
    static func questions(in text: String) -> [Substring] {
        var out: [Substring] = [], start = text.startIndex
        for i in text.indices where ".!?".contains(text[i]) {
            if text[i] == "?" { out.append(text[start..<i]) }
            start = text.index(after: i)
        }
        return out
    }

    /// The words of a text that say what it is about, as `asked(_:)` compares them.
    static func keywords(_ text: some StringProtocol) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }
            .filter { $0.count >= 3 && !commonWords.contains(String($0)) }
            .map { String($0.prefix(5)) })
    }

    /// Words of three letters or more that questions share whatever they ask, and the openings of interview questions.
    static let commonWords: Set<String> = [
        "wie", "was", "wer", "wen", "wem", "wann", "warum", "wieso", "weshalb", "welche", "welcher", "welches",
        "welchen", "sie", "ihr", "ihre", "ihrer", "ihren", "ihrem", "ihnen", "ich", "mir", "mich", "wir", "uns", "euch",
        "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "und", "oder", "aber",
        "mit", "von", "vom", "zum", "zur", "auf", "aus", "bei", "für", "nach", "über", "unter", "durch", "gegen", "ist",
        "sind", "war", "waren", "sein", "hat", "haben", "hatte", "hatten", "wird", "werden", "wurde", "wurden", "kann",
        "können", "könnten", "würde", "würden", "möchten", "man", "mal", "denn", "dann", "auch", "noch", "schon",
        "sehr", "also", "etwas", "dass", "wenn", "weil", "diese", "dieser", "diesen", "dieses", "damals", "eigentlich",
        "vielleicht", "erzählen", "erzähl", "beschreiben", "sagen", "gibt", "the", "and", "you", "your", "how", "what",
        "who", "why", "when", "where", "which", "did", "does", "are", "were", "have", "has", "had", "can", "could",
        "would", "about", "with", "from", "for", "that", "this", "there", "tell", "describe",
    ]
}

// MARK: Project-wide changes

/// A change of the project's codes, facts or guide, made in the window or by the command line, which undo takes back
/// as one step together with what it changed in the interviews.
public enum ProjectChange: Codable, Sendable {
    /// A code, last among the codes of its parent.
    case newCode(Code)
    case renameCode(UUID, String)
    case defineCode(UUID, String)
    /// A code's example, a passage coded with it or one of its subcodes, or none.
    case example(UUID, PassageRef?)
    /// A code made a subcode of another, or a main code (nil), before one of its new siblings, or last (nil).
    case moveCode(UUID, parent: UUID?, before: UUID?)
    /// A code deleted with its subcodes: every passage loses them, one left without codes and note goes, and so do
    /// the summaries under them.
    case deleteCode(UUID)
    case newFact(Fact)
    case renameFact(UUID, String)
    /// A fact deleted, with every interview's value of it.
    case deleteFact(UUID)
    /// The interview guide's questions, all at once; none removes the guide.
    case guide([GuideQuestion])
}

extension Project {
    public mutating func apply(_ change: ProjectChange) throws {
        switch change {
        case .newCode(var code):
            guard !codes.contains(where: { $0.id == code.id }) else { throw Refusal(message: "The project has that code already.") }
            if let parent = code.parent { _ = try index(ofCode: parent) }
            code.name = try codeName(code.name, under: code.parent, for: code.id)
            // Nothing is coded with it yet.
            code.example = nil
            codes.append(code)
        case .renameCode(let id, let name):
            let i = try index(ofCode: id)
            codes[i].name = try codeName(name, under: codes[i].parent, for: id)
        case .defineCode(let id, let definition):
            let i = try index(ofCode: id)
            codes[i].definition = definition.trimmingCharacters(in: .whitespacesAndNewlines)
        case .example(let id, let example):
            let i = try index(ofCode: id)
            let coded = subtree(of: id)
            if let example,
                transcripts[example.interview]?.passages.first(where: { $0.id == example.passage }).map({ !coded.isDisjoint(with: $0.codes) }) != true {
                throw Refusal(message: "An example of “\(codes[i].name)” is a passage coded with it or one of its subcodes.")
            }
            codes[i].example = example
        case .moveCode(let id, let parent, let before):
            let i = try index(ofCode: id)
            if let parent {
                _ = try index(ofCode: parent)
                guard !subtree(of: id).contains(parent) else { throw Refusal(message: "A code cannot go under itself or its subcodes.") }
            }
            if let before, try before == id || codes[index(ofCode: before)].parent != parent {
                throw Refusal(message: "A code goes before another code under the same code.")
            }
            var code = codes.remove(at: i)
            code.parent = parent
            code.name = try codeName(code.name, under: parent, for: id)
            codes.insert(code, at: before.flatMap { before in codes.firstIndex { $0.id == before } } ?? codes.count)
        case .deleteCode(let id):
            _ = try index(ofCode: id)
            let gone = subtree(of: id)
            codes.removeAll { gone.contains($0.id) }
            keepKnown()
        case .newFact(var fact):
            guard !facts.contains(where: { $0.id == fact.id }) else { throw Refusal(message: "The project has that fact already.") }
            fact.name = try factName(fact.name, for: fact.id)
            facts.append(fact)
        case .renameFact(let id, let name):
            let i = try index(ofFact: id)
            facts[i].name = try factName(name, for: id)
        case .deleteFact(let id):
            let i = try index(ofFact: id)
            facts.remove(at: i)
            keepKnown()
        case .guide(let questions):
            guard !questions.contains(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw Refusal(message: "A question of the guide has no text.")
            }
            guide = questions
        }
    }

    /// The project with what a project-wide step did taken back: the codes, facts and guide as before it, and in each
    /// interview the passages, summaries and fact values it changed, as `InterviewState.undoing` takes them back; what
    /// changed elsewhere since stays. Codes and facts it takes away leave every interview, also where they were given
    /// since.
    public func undoing(_ before: Project, _ after: Project) -> Project {
        var out = self
        if before.codes != after.codes { out.codes = before.codes }
        if before.facts != after.facts { out.facts = before.facts }
        if before.guide != after.guide { out.guide = before.guide }
        for interview in interviews {
            guard var state = state(of: interview.id) else { continue }
            if let old = before.state(of: interview.id), let new = after.state(of: interview.id), old != new {
                state = state.undoing(old, new)
            }
            out.store(out.keepingKnown(state))
        }
        return out
    }

    /// Refuses a change of an interview that names a code or fact the project does not have, as one read before the
    /// code or fact was deleted, or a summary of a subcode.
    public func check(_ change: Change) throws {
        switch change {
        case .passage(_, let new?):
            for code in new.codes where !codes.contains(where: { $0.id == code }) {
                throw Refusal(message: "The project has no code \(code.uuidString) any more; `rigo code list` lists its codes.")
            }
        case .summary(let code, _):
            guard codes.contains(where: { $0.id == code && $0.parent == nil }) else {
                throw Refusal(message: "Summaries are of main codes, and \(code.uuidString) is none; `rigo code list` lists the codes.")
            }
        case .fact(let fact, _):
            _ = try index(ofFact: fact)
        default:
            break
        }
    }

    /// An interview's state without the codes and facts the project does not have, which an undo can give back after
    /// they were deleted: passages lose them, and one left without codes and note goes.
    public func keepingKnown(_ state: InterviewState) -> InterviewState {
        let codes = Set(self.codes.map(\.id)), facts = Set(self.facts.map(\.id))
        var state = state
        state.interview.facts = state.interview.facts.filter { facts.contains($0.key) }
        state.interview.summaries = state.interview.summaries.filter { codes.contains($0.key) }
        if var transcript = state.transcript {
            transcript.passages = transcript.passages.compactMap { passage in
                var passage = passage
                passage.codes.removeAll { !codes.contains($0) }
                return passage.codes.isEmpty && passage.note == nil ? nil : passage
            }
            state.transcript = transcript
        }
        return state
    }

    /// An interview and its transcript.
    public func state(of id: UUID) -> InterviewState? {
        interviews.first { $0.id == id }.map { InterviewState(interview: $0, transcript: transcripts[id]) }
    }

    /// Takes codes and facts the project does not have out of every interview (`keepingKnown(_:)`).
    private mutating func keepKnown() {
        for interview in interviews {
            if let state = state(of: interview.id) { store(keepingKnown(state)) }
        }
    }

    /// Stores an interview's state; a transcript that changed counts a revision, so saving writes it.
    private mutating func store(_ state: InterviewState) {
        let id = state.interview.id
        guard let i = interviews.firstIndex(where: { $0.id == id }) else { return }
        interviews[i] = state.interview
        if transcripts[id] != state.transcript {
            transcripts[id] = state.transcript
            revisions[id, default: 0] += 1
        }
    }

    private func index(ofCode id: UUID) throws -> Int {
        guard let i = codes.firstIndex(where: { $0.id == id }) else {
            throw Refusal(message: "The project has no code \(id.uuidString) any more; `rigo code list` lists its codes.")
        }
        return i
    }

    private func index(ofFact id: UUID) throws -> Int {
        guard let i = facts.firstIndex(where: { $0.id == id }) else {
            throw Refusal(message: "The project has no fact \(id.uuidString) any more; `rigo table show` lists its facts.")
        }
        return i
    }

    /// A code's name on one line, unless it is empty or another code under the same code has it.
    private func codeName(_ name: String, under parent: UUID?, for id: UUID) throws -> String {
        let name = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw Refusal(message: "A code's name cannot be empty.") }
        if codes.contains(where: { $0.parent == parent && $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            throw Refusal(message: "There is a code “\(name)” " + (parent.flatMap(code).map { "under “\($0.name)”" } ?? "among the main codes") + " already.")
        }
        return name
    }

    /// A fact's name on one line, unless it is empty or another fact has it.
    private func factName(_ name: String, for id: UUID) throws -> String {
        let name = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw Refusal(message: "A fact's name cannot be empty.") }
        if facts.contains(where: { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
            throw Refusal(message: "There is a fact “\(name)” already.")
        }
        return name
    }
}

// MARK: Reading codes

extension Project {
    public func code(_ id: UUID) -> Code? {
        codes.first { $0.id == id }
    }

    /// The codes under a code, or the main codes (nil), in order.
    public func subcodes(of parent: UUID?) -> [Code] {
        codes.filter { $0.parent == parent }
    }

    /// A code's id and those of its subcodes, theirs, and so on.
    public func subtree(of id: UUID) -> Set<UUID> {
        var out: Set<UUID> = [id]
        while true {
            let more = codes.filter { code in !out.contains(code.id) && code.parent.map(out.contains) == true }
            guard !more.isEmpty else { return out }
            out.formUnion(more.map(\.id))
        }
    }

    /// A code and the codes above it, its main code first.
    public func path(of id: UUID) -> [Code] {
        var out: [Code] = [], next: UUID? = id
        while let id = next, let code = code(id), !out.contains(where: { $0.id == id }) {
            out.insert(code, at: 0)
            next = code.parent
        }
        return out
    }

    /// A code as the transcript's margin names it: its name, and where another code has the same name, its parent's
    /// after " · ".
    public func label(of id: UUID) -> String {
        guard let code = code(id) else { return "" }
        let shared = codes.contains { $0.id != id && $0.name.localizedCaseInsensitiveCompare(code.name) == .orderedSame }
        guard shared, let parent = code.parent.flatMap(self.code) else { return code.name }
        return "\(code.name) · \(parent.name)"
    }

    /// The passages coded with a code, or with one of its subcodes too, by interview in the project's order and by
    /// their words.
    public func passages(coded id: UUID, subcodes: Bool = true) -> [(interview: UUID, passage: Transcript.Passage)] {
        let codes = subcodes ? subtree(of: id) : [id]
        return interviews.flatMap { interview in
            (transcripts[interview.id]?.passages ?? []).filter { $0.codes.contains(where: codes.contains) }.map { (interview.id, $0) }
        }
    }

    /// The passage a code's example names, while it is there and coded with the code or one of its subcodes.
    public func example(of id: UUID) -> (interview: UUID, passage: Transcript.Passage)? {
        let coded = subtree(of: id)
        guard let example = code(id)?.example,
            let passage = transcripts[example.interview]?.passages.first(where: { $0.id == example.passage && !coded.isDisjoint(with: $0.codes) })
        else { return nil }
        return (example.interview, passage)
    }
}
