import Foundation
import Testing
import TranscribeKit

/// SplitMix64, so a seed always makes the same sequence.
struct Seeded: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &self) < p }
    mutating func pick<T>(_ items: [T]) -> T? { items.randomElement(using: &self) }
}

/// The checked-in fixtures: the project the properties run on, and the formats of earlier versions.
enum Fixture: String, CaseIterable, CustomTestStringConvertible {
    /// A current project: a transcribed interview with every kind of mark, and one waiting to be transcribed.
    case interview = "Interview.transcribe"
    /// A project from before the switch for clear matches went, with an interview from before dictionaries.
    case old = "Old.transcribe"
    /// The current project as versions before speakers' roles wrote it.
    case beforeRoles = "BeforeRoles.transcribe"
    /// The current project with the transcript cleaned up: words left out, one in a paragraph of its own, and one
    /// capitalized.
    case cleaned = "Cleaned.transcribe"
    /// `cleaned` smoothed: a word left out, three words read as two, a change held back, one taken back and one word
    /// for another.
    case smoothed = "Smoothed.transcribe"
    /// A project as versions before coding wrote it: `smoothed`'s interview, and `interview`'s transcript as a second.
    case beforeCoding = "BeforeCoding.transcribe"
    /// Transcripts as the first versions wrote them: only the words and turns; with names and corrections; with
    /// dictionary matches, the second opinion and laughter.
    case first = "First.transcript", edited = "Edited.transcript", laughter = "Laughter.transcript"

    var testDescription: String { rawValue }

    static let folder = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

    var url: URL { Self.folder.appending(path: rawValue) }

    func project() throws -> Project {
        try Project(file: FileWrapper(url: url, options: .immediate), isTranscript: url.pathExtension == "transcript")
    }

    /// The fixture's first transcribed interview.
    func state() throws -> InterviewState { try Self.state(in: project()) }

    static func state(in project: Project) -> InterviewState {
        let interview = project.interviews.first { project.transcripts[$0.id] != nil }!
        return InterviewState(interview: interview, transcript: project.transcripts[interview.id])
    }
}

/// Words the spell checker knows in the fixtures' languages; the made-up ones (Forschunk, Zwiggau) are not among them.
let knownWords: Set<String> = [
    "erzählen", "sie", "mal", "wie", "zur", "gekommen", "sind", "ja", "also", "das", "war", "mein", "vater", "schon",
    "bei", "der", "die", "hat", "uns", "geholfen", "und", "dann", "kam", "weg", "haben", "erlebt", "schwer", "zu",
    "sagen", "wir", "viel", "gelacht", "sehr", "gut", "so", "tell", "me", "about", "the", "mine", "it", "hard", "work",
    "we", "laughed", "a", "lot", "very", "left",
]

/// The system spell checker as fix-once asks it: whether it rejects a word.
func rejected(_ word: String, _ language: String) -> Bool { !knownWords.contains(word.lowercased()) }

/// An interview being edited as the app edits it (`ProjectDocument`): changes are made on a copy and kept as a step of
/// the history when they change something; undo and redo go by `InterviewState.undoing`; typing in one paragraph adds
/// to one step; saving writes the project's files and reading them gives the interview back. Changes of the project's
/// codes, facts and guide are steps of the project's history, and undo and redo take the newest step of either, as
/// the Edit menu does.
struct Session {
    struct Entry {
        var before: InterviewState
        var after: InterviewState
        var typing: Int?
        /// When it was made, among the steps of both histories.
        var order: Int
    }

    /// A step of the project's history, with the whole project before and after it.
    struct ProjectEntry {
        var before: Project
        var after: Project
        var order: Int
    }

    /// What a step gives back: the interview, and the project's codes, facts and guide.
    struct Coded: Equatable {
        var state: InterviewState
        var codes: [Code]
        var facts: [Fact]
        var guide: [GuideQuestion]
    }

    enum Outcome: Equatable {
        case changed, unchanged, refused(String)
    }

    let original: InterviewState
    var state: InterviewState
    var done: [Entry] = []
    var undone: [Entry] = []
    var projectDone: [ProjectEntry] = []
    var projectUndone: [ProjectEntry] = []
    private var made = 0
    /// Whether something changed the interview outside its history, as the dictionary check does.
    var outside = false
    /// What saving needs: the rest of the project, the files saved last, and each transcript's revision.
    var project: Project
    var saved: (folder: URL, written: Project.Written)?

    init(_ fixture: Fixture) throws {
        project = try fixture.project()
        original = Fixture.state(in: project)
        state = original
    }

    var coded: Coded { Coded(state: state, codes: project.codes, facts: project.facts, guide: project.guide) }

    @discardableResult
    mutating func make(_ change: Change, typing: Int? = nil) -> Outcome {
        var after = state
        do {
            try project.check(change)
            try after.apply(change)
        } catch let refusal as Refusal {
            return .refused(refusal.message)
        } catch {
            Issue.record("\(change) threw \(error), not a refusal")
            return .refused("")
        }
        guard after != state else { return .unchanged }
        undone = []
        projectUndone = []
        if let typing, done.last?.typing == typing {
            done[done.count - 1].after = after
        } else {
            if !done.isEmpty { done[done.count - 1].typing = nil }
            made += 1
            done.append(Entry(before: state, after: after, typing: typing, order: made))
        }
        store(after)
        return .changed
    }

    /// A change of the project's codes, facts or guide, as `ProjectDocument.apply(_:by:dryRun:undoManager:)` makes it.
    @discardableResult
    mutating func make(_ change: ProjectChange) -> Outcome {
        var after = project
        do {
            try after.apply(change)
        } catch let refusal as Refusal {
            return .refused(refusal.message)
        } catch {
            Issue.record("\(change) threw \(error), not a refusal")
            return .refused("")
        }
        guard after.codes != project.codes || after.facts != project.facts || after.guide != project.guide
            || after.interviews != project.interviews || after.transcripts != project.transcripts
        else { return .unchanged }
        undone = []
        projectUndone = []
        if !done.isEmpty { done[done.count - 1].typing = nil }
        made += 1
        projectDone.append(ProjectEntry(before: project, after: after, order: made))
        set(after)
        return .changed
    }

    /// Takes back the newest step of the interview's history and the project's, as the Edit menu does, and says what
    /// it should give back.
    @discardableResult
    mutating func undo() -> (before: Coded, after: Coded)? {
        if let entry = projectDone.last, entry.order > done.last?.order ?? 0 {
            projectDone.removeLast()
            let now = project, then = project.undoing(entry.before, entry.after)
            set(then)
            // As the document keeps it: redoing gives back what undoing took, also from passages coded since.
            projectUndone.append(ProjectEntry(before: then, after: now, order: entry.order))
            return (coded(entry.before), coded(entry.after))
        }
        guard var entry = done.popLast() else { return nil }
        let expected = (Coded(state: entry.before, codes: project.codes, facts: project.facts, guide: project.guide),
            Coded(state: entry.after, codes: project.codes, facts: project.facts, guide: project.guide))
        store(project.keepingKnown(state.undoing(entry.before, entry.after)))
        entry.typing = nil
        undone.append(entry)
        return expected
    }

    /// Makes again the step undone last, of either history.
    @discardableResult
    mutating func redo() -> (before: Coded, after: Coded)? {
        if let entry = projectUndone.last, entry.order < undone.last?.order ?? .max {
            projectUndone.removeLast()
            let now = project, then = project.undoing(entry.after, entry.before)
            set(then)
            projectDone.append(ProjectEntry(before: now, after: then, order: entry.order))
            return (coded(entry.before), coded(entry.after))
        }
        guard let entry = undone.popLast() else { return nil }
        let expected = (Coded(state: entry.before, codes: project.codes, facts: project.facts, guide: project.guide),
            Coded(state: entry.after, codes: project.codes, facts: project.facts, guide: project.guide))
        store(project.keepingKnown(state.undoing(entry.after, entry.before)))
        done.append(entry)
        return expected
    }

    private func coded(_ project: Project) -> Coded {
        Coded(state: project.state(of: state.interview.id)!, codes: project.codes, facts: project.facts, guide: project.guide)
    }

    private mutating func set(_ new: Project) {
        project = new
        state = new.state(of: state.interview.id)!
    }

    /// A change the history does not hold, as `ProjectDocument.addMatches` makes when a dictionary term is checked.
    mutating func changeOutside(_ body: (inout Transcript) -> Void) {
        guard var transcript = state.transcript else { return }
        body(&transcript)
        if !done.isEmpty { done[done.count - 1].typing = nil }
        outside = true
        store(InterviewState(interview: state.interview, transcript: transcript))
    }

    private mutating func store(_ new: InterviewState) {
        state = new
        let id = new.interview.id
        project.interviews[project.interviews.firstIndex { $0.id == id }!] = new.interview
        project.transcripts[id] = new.transcript
        project.revisions[id, default: 0] += 1
    }

    /// Saves the project as the document does, to a new folder, then reads it back. With `failing`, the files are made
    /// but not written, as when a save fails.
    mutating func saveAndReload(failing: Bool = false, at step: String = "") throws {
        let existing: [String: FileWrapper]
        if let folder = saved?.folder {
            existing = try FileWrapper(url: folder, options: .immediate).fileWrappers?["Transcripts"]?.fileWrappers ?? [:]
        } else {
            existing = [:]
        }
        let (files, written) = try Project.transcriptFiles(of: project, existing: existing, written: saved?.written ?? [:], made: .now)
        let package = try Project.package(of: project, transcripts: files)
        let folder = FileManager.default.temporaryDirectory.appending(path: "TranscribeKitTests-\(UUID().uuidString).transcribe")
        guard !failing else {
            saved?.written = written
            return
        }
        try package.write(to: folder, options: .atomic, originalContentsURL: nil)
        if let old = saved?.folder { try? FileManager.default.removeItem(at: old) }
        saved = (folder, written)
        let read = try Project(file: FileWrapper(url: folder, options: .immediate), isTranscript: false)
        let id = state.interview.id
        #expect(read.interviews == project.interviews, "\(step): the interviews read back are not the ones saved")
        #expect(read.transcripts == project.transcripts, "\(step): the transcripts read back are not the ones saved")
        #expect(read.codes == project.codes && read.facts == project.facts && read.guide == project.guide,
            "\(step): the codes, facts or guide read back are not the ones saved")
        // Go on with what was read, as after reopening the project.
        state = InterviewState(interview: read.interviews.first { $0.id == id }!, transcript: read.transcripts[id])
        project.codes = read.codes
        project.facts = read.facts
        project.guide = read.guide
    }

    func removeSaved() {
        if let folder = saved?.folder { try? FileManager.default.removeItem(at: folder) }
    }
}

// MARK: Invariants

/// What must hold after every step, whatever was done; `step` says which, for a failure's message.
func checkInvariants(_ state: InterviewState, original: InterviewState, step: String) {
    guard let t = state.transcript, let o = original.transcript else { return }
    // The recognized words never change.
    #expect(t.words == o.words && t.turns == o.turns && t.duration == o.duration, "\(step): recognized words changed")
    // Each word has one speaker, and the paragraphs follow each other without a gap or an overlap.
    let speakers = t.speakers, paragraphs = t.paragraphs
    #expect(speakers.count == t.words.count && speakers.allSatisfy { (0..<t.speakerCount).contains($0) }, "\(step): speakers")
    #expect(paragraphs.first?.words.lowerBound == 0 && paragraphs.last?.words.upperBound == t.words.count, "\(step): paragraphs")
    for (a, b) in zip(paragraphs, paragraphs.dropFirst()) {
        #expect(a.words.upperBound == b.words.lowerBound, "\(step): paragraphs \(a.words) and \(b.words)")
    }
    for p in paragraphs {
        #expect(!p.words.isEmpty && speakers[p.words].allSatisfy { $0 == p.speaker }, "\(step): paragraph \(p.words)")
    }
    // Every correction is a paragraph's, one per paragraph: one that is not would be lost.
    let ranges = Set(paragraphs.map(\.words))
    #expect(t.edits.allSatisfy { ranges.contains($0.words) }, "\(step): a correction is not a paragraph's: \(t.edits.map(\.words))")
    #expect(Set(t.edits.map(\.words)).count == t.edits.count, "\(step): two corrections of one paragraph")
    var uncorrected = t
    uncorrected.edits = []
    #expect(!t.edits.contains { edit in edit.text == uncorrected.text(of: paragraphs.first { $0.words == edit.words }!) }, "\(step): a correction that changes nothing")
    // Every address the command line reports names what it was read from.
    for p in paragraphs {
        #expect((try? t.words(at: Transcript.address(of: p)))?.words == p.words, "\(step): \(Transcript.address(of: p))")
        #expect((try? t.words(at: "p\(p.words.lowerBound)"))?.words == p.words, "\(step): p\(p.words.lowerBound)")
        let tokens = t.tokens(of: p)
        // Each smoothing change in an uncorrected paragraph reads as its state says.
        for c in t.smoothing?.changes.indices ?? 0..<0 where p.words.contains(t.smoothing!.changes[c].words.lowerBound) {
            if let now = reading(of: c, in: t), !now.corrected {
                #expect(now.text == expected(c, in: t), "\(step): r\(t.smoothing!.changes[c].words) is \(t.smoothing!.changes[c].state) but reads “\(now.text)”")
            }
        }
        // Each applied smoothing change that reads in the paragraph has a mark, so it can be taken back.
        let smoothed = Set(t.marks(in: p, tokens: tokens).compactMap { if case .smoothed(let c) = $0.kind { c } else { nil } })
        #expect(Set(tokens.compactMap(\.smoothed)).isSubset(of: smoothed), "\(step): a smoothing change without a mark in \(p.words)")
        for mark in t.marks(in: p, tokens: tokens) {
            let address = t.address(of: mark, in: p, tokens: tokens)
            let found = t.mark(at: address)
            #expect(found?.paragraph == p && found?.mark == mark, "\(step): \(address) names another mark")
        }
    }
    let laughAddresses = t.laughAddresses()
    #expect(Set(laughAddresses).count == laughAddresses.count, "\(step): two laughs share an address: \(laughAddresses)")
    for (address, laugh) in zip(laughAddresses, t.laughs ?? []) {
        #expect((try? t.laugh(at: address)) == laugh, "\(step): \(address)")
    }
    // Two speakers never share a colour.
    #expect(Set((0..<t.speakerCount).map(t.colorIndex)).count == t.speakerCount, "\(step): two speakers share a colour")
}

/// The state with what order does not change: the order of corrections, matches and checked terms, which undo puts
/// back at the end.
func normalized(_ state: InterviewState) -> InterviewState {
    var state = state
    state.transcript?.edits.sort { $0.words.lowerBound < $1.words.lowerBound }
    state.transcript?.matches.sort { ($0.words.lowerBound, $0.term, $0.source.rawValue) < ($1.words.lowerBound, $1.term, $1.source.rawValue) }
    state.transcript?.judgedTerms.sort()
    return state
}

/// What differs between two states, after `normalized`, field by field: for a failure's message.
func differences(_ a: InterviewState, _ b: InterviewState) -> String {
    let a = normalized(a), b = normalized(b)
    var out: [String] = []
    if a.interview != b.interview { out.append("interview \(a.interview) ≠ \(b.interview)") }
    if let x = a.transcript, let y = b.transcript {
        for (l, r) in zip(Mirror(reflecting: x).children, Mirror(reflecting: y).children) where "\(l.value)" != "\(r.value)" {
            out.append("\(l.label ?? "?"): \(l.value) ≠ \(r.value)")
        }
    } else if (a.transcript == nil) != (b.transcript == nil) {
        out.append("one has no transcript")
    }
    return out.joined(separator: "; ")
}

/// `normalized(_:)` of the interview a step gives back.
func normalized(_ coded: Session.Coded) -> Session.Coded {
    var coded = coded
    coded.state = normalized(coded.state)
    return coded
}

/// What differs between what two steps give back, for a failure's message.
func differences(_ a: Session.Coded, _ b: Session.Coded) -> String {
    var out = [differences(a.state, b.state)]
    if a.codes != b.codes { out.append("codes \(a.codes.map(\.name)) ≠ \(b.codes.map(\.name))") }
    if a.facts != b.facts { out.append("facts \(a.facts.map(\.name)) ≠ \(b.facts.map(\.name))") }
    if a.guide != b.guide { out.append("guide \(a.guide.count) ≠ \(b.guide.count) questions") }
    return out.filter { !$0.isEmpty }.joined(separator: "; ")
}
