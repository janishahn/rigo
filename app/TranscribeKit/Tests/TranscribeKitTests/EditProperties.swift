import Foundation
import Testing
import TranscribeKit

/// Random sequences of what the window and agents do to an interview: corrections, marks, speaker changes, laughs,
/// dictionary terms, passages, summaries and facts, changes of the project's codes, facts and guide, undo, redo,
/// saving and reopening, and on odd seeds changes outside the history, as the dictionary check and listening for
/// laughter make them. Each seed is one sequence; a failure names the seed and the step.
@Suite struct EditProperties {
    static let seeds = 0..<100
    static let steps = 60

    @Test(arguments: [Fixture.interview, .cleaned, .smoothed, .beforeCoding, .old, .first, .edited], seeds)
    func randomEditing(_ fixture: Fixture, seed: Int) throws {
        var session = try Session(fixture)
        defer { session.removeSaved() }
        var r = Seeded(state: UInt64(seed) &* 0x2545_F491_4F6C_DD1D &+ UInt64(fixture.rawValue.count))
        let mixed = seed % 2 == 1
        var seen = Seen()
        var log: [String] = []
        var heard: [Transcript.Laugh] = []
        var smoothed = false
        for step in 0..<Self.steps {
            let previous = session.state
            var target: InterviewState?
            let roll = Double.random(in: 0..<1, using: &r)
            var did: String
            if roll < 0.07 {
                did = makeProjectChange(&session, step: "seed \(seed) step \(step)", using: &r)
            } else if roll < 0.62 {
                let (change, typing, mustRefuse) = r.chance(0.2)
                    ? randomCoding(session.state, project: session.project, using: &r)
                    : randomChange(session.state, seen: &seen, using: &r)
                let before = session.state
                let outcome = session.make(change, typing: typing)
                did = "\(change) → \(outcome)"
                if mustRefuse, case .refused = outcome {} else if mustRefuse {
                    Issue.record("seed \(seed) step \(step): \(change) should be refused; it was \(outcome)")
                }
                let alwaysValid: Bool
                switch change {
                case .title, .dictionary: alwaysValid = !mustRefuse
                default: alwaysValid = false
                }
                if alwaysValid, case .refused = outcome {
                    Issue.record("seed \(seed) step \(step): \(change) was refused")
                }
                if outcome == .changed || outcome == .unchanged { checkEffect(of: change, from: before, to: session.state, step: "seed \(seed) step \(step)") }
                if outcome == .changed, case .words(_, let text) = change, !text.contains(" ") {
                    // The window carries a single word's correction further on once the caret leaves.
                    let later = laterCorrections(from: before, to: session.state)
                    if !later.isEmpty {
                        let carried = session.make(.laterCorrections(later))
                        #expect(carried == .changed, "seed \(seed) step \(step): fix-once \(later) → \(carried)")
                    }
                }
            } else if roll < 0.77 {
                let undone = session.undo()
                did = "undo"
                target = undone?.before.state
                if let undone {
                    checkGivesBack(session, undone.before, "seed \(seed) step \(step): undo", after: log.suffix(6))
                }
            } else if roll < 0.87 {
                let redone = session.redo()
                did = "redo"
                target = redone?.after.state
                if let redone {
                    checkGivesBack(session, redone.after, "seed \(seed) step \(step): redo", after: log.suffix(6))
                }
            } else if roll < 0.93 {
                try session.saveAndReload(failing: r.chance(0.1), at: "seed \(seed) step \(step)")
                did = "save"
            } else if mixed {
                did = "outside" + changeOutside(&session, heard: &heard, smoothed: &smoothed, using: &r)
            } else {
                did = "none"
            }
            log.append("\(step): \(did)")
            checkInvariants(session.state, original: session.original, step: "seed \(seed) step \(step) (\(did))")
            checkCoding(session.state, in: session.project, step: "seed \(seed) step \(step) (\(did))")
            checkSmoothingFollows(from: previous, to: session.state, target: target, step: "seed \(seed) step \(step) (\(did)) after \(log.suffix(6))")
        }
        // A term the dictionary check accepts now, after the last change, is kept when the history is taken back.
        let accepted = mixed ? acceptOutside(&session, term: "Steiger", using: &r) : []
        let count = { (t: Transcript) in t.paragraphs.map { t.text(of: $0).components(separatedBy: "Steiger").count - 1 }.reduce(0, +) }
        let steiger = session.state.transcript.map(count) ?? 0
        while session.undo() != nil {}
        checkInvariants(session.state, original: session.original, step: "seed \(seed) after undoing all")
        // Passages and the codes come back as they were, whatever changed outside the history.
        #expect(session.state.transcript?.passages == session.original.transcript?.passages && session.project.codes.isEmpty
            && session.project.facts.isEmpty && session.project.guide.isEmpty, "seed \(seed): undoing all left coding after \(log)")
        if !session.outside {
            #expect(normalized(session.state) == normalized(session.original), "seed \(seed): undoing all: \(differences(session.state, session.original)) after \(log)")
            return
        }
        let t = try #require(session.state.transcript)
        #expect(count(t) == steiger, "seed \(seed): the accepted term went: \(t.readings()) after \(log)")
        for match in accepted {
            #expect(t.matches.contains { $0.words == match.words && $0.term == match.term && $0.state == .accepted }, "seed \(seed): \(match.text) no longer accepted")
        }
        #expect(!smoothed || t.smoothing != nil, "seed \(seed): the smoothing went")
        for laugh in heard {
            #expect(t.laughs?.contains(laugh) == true, "seed \(seed): a laugh heard since went")
        }
    }
}

extension EditProperties {
    /// Fix-once carries a single word's correction to the later words recognized the same, as the window does.
    @Test func fixOnceCarriesACorrectionFurther() throws {
        var state = try Fixture.interview.state()
        let before = state
        try state.apply(.words(21..<22, "Forschung."))
        let later = laterCorrections(from: before, to: state)
        #expect(later == [.init(words: 23..<24, text: "Forschung"), .init(words: 34..<35, text: "Forschung")])
        #expect(state.transcript!.readings().joined(separator: " ").contains("Forschunk"))
        try state.apply(.laterCorrections(later))
        #expect(!state.transcript!.readings().joined(separator: " ").contains("Forschunk"))
    }

    /// A paragraph given to a new speaker makes the speaker.
    @Test func newSpeakerTakesAParagraph() throws {
        var state = try Fixture.interview.state()
        let count = state.transcript!.speakerCount
        let words = state.transcript!.paragraphs[0].words
        try state.apply(.assign(words, to: nil, paragraph: true))
        #expect(state.transcript!.speakerCount == count + 1)
        #expect(state.transcript!.speakers[words].allSatisfy { $0 == count })
    }

    /// Deleting a code takes it and its subcodes off the passages of every interview, and the summaries under them;
    /// undo gives every passage back, and redo takes them again.
    @Test func deletingACodeAndUndoingIt() throws {
        var project = try Fixture.beforeCoding.project()
        let (a, b) = (project.interviews[0].id, project.interviews[1].id)
        let work = Code(name: "Arbeit"), strain = Code(name: "Belastung"), family = Code(name: "Familie")
        try project.apply(.newCode(work))
        try project.apply(.newCode(Code(id: strain.id, name: "Belastung", parent: work.id)))
        try project.apply(.newCode(family))
        let fact = Fact(name: "Gruppe")
        try project.apply(.newFact(fact))
        func change(_ change: Change, in id: UUID) throws {
            try project.check(change)
            var state = project.state(of: id)!
            try state.apply(change)
            project.interviews[project.interviews.firstIndex { $0.id == id }!] = state.interview
            project.transcripts[id] = state.transcript
        }
        try change(.passage(old: nil, new: .init(words: 0..<10, codes: [work.id, family.id], note: "Einstieg")), in: a)
        try change(.passage(old: nil, new: .init(words: 15..<27, codes: [strain.id])), in: a)
        try change(.passage(old: nil, new: .init(words: 28..<37, codes: [work.id])), in: a)
        try change(.passage(old: nil, new: .init(words: 42..<45, codes: [strain.id], note: "Kurz")), in: b)
        try change(.summary(work.id, "Belastet"), in: a)
        try change(.summary(family.id, "Eng"), in: a)
        try change(.fact(fact.id, "A"), in: b)
        try project.apply(.example(strain.id, PassageRef(interview: b, passage: project.transcripts[b]!.passages[0].id)))
        let before = project
        try project.apply(.deleteCode(work.id))
        let after = project
        #expect(project.codes == [family])
        #expect(project.transcripts[a]!.passages.map(\.codes) == [[family.id]])
        #expect(project.transcripts[b]!.passages.map(\.codes) == [[]] && project.transcripts[b]!.passages[0].note == "Kurz")
        #expect(project.interviews[0].summaries == [family.id: "Eng"] && project.interviews[1].facts == [fact.id: "A"])
        project = project.undoing(before, after)
        #expect(project.codes == before.codes && project.interviews == before.interviews && project.transcripts == before.transcripts)
        #expect(project.example(of: strain.id)?.interview == b)
        project = project.undoing(after, before)
        #expect(project.codes == after.codes && project.interviews == after.interviews && project.transcripts == after.transcripts)
        // A fact deleted takes its values along, and comes back with them.
        let kept = project
        try project.apply(.deleteFact(fact.id))
        #expect(project.interviews[1].facts.isEmpty)
        #expect(project.undoing(kept, project).interviews == kept.interviews)
    }

    /// Undoing a new code out of turn, as the Edit menu of another interview does, takes it off passages coded with it
    /// since; redoing it, as the document keeps the step, gives them back.
    @Test func undoingANewCodeTakesItOffPassagesCodedSince() throws {
        var project = try Fixture.beforeCoding.project()
        let a = project.interviews[0].id
        let code = Code(name: "Arbeit")
        let empty = project
        try project.apply(.newCode(code))
        let made = project
        var state = project.state(of: a)!
        try state.apply(.passage(old: nil, new: .init(words: 0..<10, codes: [code.id])))
        project.transcripts[a] = state.transcript
        let now = project
        let then = now.undoing(empty, made)
        #expect(then.codes.isEmpty && then.transcripts[a]!.passages.isEmpty)
        #expect(then.undoing(now, then).transcripts[a] == now.transcripts[a])
    }
}

// MARK: Generating changes

/// Places read earlier, which an agent may still use after they changed.
struct Seen {
    var paragraphs: [Range<Int>] = []
    var marks: [String] = []
}

let replacements = ["Forschung", "Wismut", "Zwickau", "ja", "und", "", "Kombinat", "sehr  gut", " gut ", "Wis-mut", "Forschung."]

/// A change as the window or an agent makes it, sometimes at a place that is no longer there; and whether it must be
/// refused.
func randomChange(_ state: InterviewState, seen: inout Seen, using r: inout Seeded) -> (Change, typing: Int?, mustRefuse: Bool) {
    guard let t = state.transcript else {
        return (.dictionary(add: [r.pick(["Kombinat", "Wismut"])!], remove: []), nil, false)
    }
    let paragraphs = t.paragraphs
    let current = Set(paragraphs.map(\.words))
    let p = r.pick(paragraphs)!
    // The smoothing's changes that are not applied, or that were typed over, have no mark, but an address.
    let marks = paragraphs.flatMap { paragraph in
        let tokens = t.tokens(of: paragraph)
        return t.marks(in: paragraph, tokens: tokens).map { t.address(of: $0, in: paragraph, tokens: tokens) }
    } + (t.smoothing?.changes ?? []).map {
        $0.words.count == 1 ? "r\($0.words.lowerBound)" : "r\($0.words.lowerBound)-\($0.words.upperBound - 1)"
    }
    defer {
        seen.paragraphs = Array((seen.paragraphs + paragraphs.map(\.words)).suffix(40))
        seen.marks = Array((seen.marks + marks).suffix(40))
    }
    let count = t.words.count, speakers = t.speakerCount
    let stale = seen.paragraphs
    let anyParagraph = { (r: inout Seeded) in r.chance(0.2) ? r.pick(stale) ?? p.words : p.words }
    switch Int.random(in: 0..<100, using: &r) {
    case 0..<22:
        let lower = r.chance(0.05) ? Int.random(in: -2...count + 1, using: &r) : Int.random(in: p.words, using: &r)
        let range = lower..<lower + Int.random(in: 1...3, using: &r)
        let inOne = paragraphs.contains { $0.words.contains(range.lowerBound) && $0.words.contains(range.upperBound - 1) }
        return (.words(range, r.pick(replacements)!), nil, !inOne)
    case 22..<40:
        let range = anyParagraph(&r)
        var words = (paragraphs.first { $0.words == range }.map(t.text(of:)) ?? t.text(of: p)).split(separator: " ").map(String.init)
        switch Int.random(in: 0..<4, using: &r) {
        case 0 where !words.isEmpty: words[Int.random(in: words.indices, using: &r)] = r.pick(replacements)!
        case 1 where words.count > 1: words.remove(at: Int.random(in: words.indices, using: &r))
        case 2: words.insert(r.pick(["also", "Kombinat", "\n", "na ja"])!, at: Int.random(in: 0...words.count, using: &r))
        default: words = t.words[range].map(\.text)
        }
        var text = Change.ParagraphText(words: range, text: words.joined(separator: r.chance(0.2) ? "  " : " "))
        if r.chance(0.15), let laugh = r.pick(t.laughs ?? []) { text.removed = [laugh] }
        if r.chance(0.1) {
            let start = t.words[range.lowerBound].start
            text.added = [Transcript.Laugh(start: start, end: start + 0.5)]
        }
        return (.text([text]), r.chance(0.5) ? range.lowerBound : nil, !current.contains(range))
    case 40..<55:
        let address = r.chance(0.15) ? r.pick(seen.marks) ?? "u0" : r.chance(0.05) ? r.pick(["u", "x12", "c+0", "s-1"])! : r.pick(marks) ?? "u0"
        let action = r.pick([Change.MarkAction.confirm, .accept, .dismiss, .revert])!
        return (.mark(address, action), nil, !marks.contains(address))
    case 55..<58:
        return (t.smoothing != nil && r.chance(0.5) ? .revertSmoothing : .revertAll, nil, false)
    case 58..<65:
        let speaker = Int.random(in: -1...speakers, using: &r)
        let name = r.chance(0.7) ? r.pick(["", "Anna", "Bernd\nMüller", "Speaker 2", " Clara "]) : nil
        let color = name == nil || r.chance(0.3) ? Int.random(in: -1...6, using: &r) : nil
        let interviewer = r.chance(0.3) ? r.chance(0.7) : nil
        return (.speaker(speaker, name: name, color: color, interviewer: interviewer), nil, !(0..<speakers).contains(speaker) || color.map { !(0..<6).contains($0) } ?? false)
    case 65..<80:
        let to = speakers < 4 && r.chance(0.15) ? nil : Int.random(in: 0..<speakers, using: &r)
        if r.chance(0.5) {
            let range = anyParagraph(&r)
            return (.assign(range, to: to, paragraph: true), nil, !current.contains(range))
        }
        let lower = Int.random(in: p.words, using: &r)
        let range = lower..<min(count, lower + Int.random(in: 1...4, using: &r))
        return (.assign(range, to: to, paragraph: false), nil, false)
    case 80..<90:
        let laughs = t.laughs ?? []
        let who = (0..<speakers).filter { _ in r.chance(0.4) } + (r.chance(0.05) ? [speakers] : [])
        let unknown = who.contains(speakers)
        if laughs.isEmpty || r.chance(0.4) {
            let w = Int.random(in: 0..<count, using: &r)
            return (.laugh(old: nil, new: Transcript.Laugh(start: t.words[w].end, end: t.words[w].end, speakers: who)), nil, unknown)
        }
        let old = r.chance(0.1) ? Transcript.Laugh(start: 999, end: 1000) : r.pick(laughs)!
        var new = old
        new.speakers = who
        let removes = r.chance(0.3)
        return (.laugh(old: old, new: removes ? nil : new), nil, !removes && unknown || !laughs.contains(old))
    case 90..<95:
        let terms = ["Kombinat", "Wismut", "Zwickau"]
        return (.dictionary(add: terms.filter { _ in r.chance(0.4) }, remove: terms.filter { _ in r.chance(0.3) }), nil, false)
    case 95..<98:
        let title = r.pick(["Neu", "  ", "", "Zeitzeugin 2"])!
        return (.title(title), nil, title.trimmingCharacters(in: .whitespaces).isEmpty)
    default:
        return (.recording("Moved.m4a", Data([1, 2, 3])), nil, false)
    }
}

/// What a change that was not refused must have done, beyond what holds after every step.
func checkEffect(of change: Change, from before: InterviewState, to after: InterviewState, step: String) {
    switch change {
    case .summary(let code, let text):
        #expect(after.interview.summaries[code] == (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text), "\(step): summary")
    case .fact(let fact, let value):
        let value = value.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        #expect(after.interview.facts[fact] == (value.isEmpty ? nil : value), "\(step): fact")
    case .caseSummary(let text):
        #expect(after.interview.caseSummary == (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text), "\(step): case summary")
    case .title(let title):
        #expect(after.interview.title == title, "\(step): not named \(title)")
    case .dictionary(let add, let remove):
        let same = { (a: String, b: String) in a.caseInsensitiveCompare(b) == .orderedSame }
        let has = { (term: String) in after.interview.dictionary.contains { same($0, term) } }
        // A term both added and taken out is added.
        let gone = remove.filter { term in !add.contains { same($0, term) } }
        #expect(add.allSatisfy(has) && !gone.contains(where: has), "\(step): dictionary \(after.interview.dictionary)")
    default:
        break
    }
    guard let old = before.transcript, let new = after.transcript else { return }
    // Corrections, the smoothing and changes of speakers never move a passage.
    if case .passage = change {} else {
        #expect(new.passages == old.passages, "\(step): \(change) changed the passages")
    }
    switch change {
    case .passage(let gone, let came):
        if let gone, gone.id != came?.id { #expect(!new.passages.contains { $0.id == gone.id }, "\(step): passage not removed") }
        if let came, !came.codes.isEmpty || came.note?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            #expect(new.passages.contains { $0.id == came.id && $0.words == came.words && Set($0.codes) == Set(came.codes) }, "\(step): passage not there")
        } else if let came {
            #expect(!new.passages.contains { $0.id == came.id }, "\(step): a passage without codes and note")
        }
    case .revertSmoothing:
        #expect(!new.smoothing!.changes.contains { $0.state == .applied }, "\(step): smoothing left after reverting it")
    case .revertAll:
        #expect(new.edits.isEmpty, "\(step): corrections left after reverting all")
        #expect(!new.matches.contains { $0.state == .accepted } && !(new.alternatives ?? []).contains { $0.state == .accepted },
            "\(step): accepted marks left after reverting all")
    case .mark(let address, .accept) where address.hasPrefix("r"):
        let change = old.smoothing?.changes.firstIndex { address == ($0.words.count == 1 ? "r\($0.words.lowerBound)" : "r\($0.words.lowerBound)-\($0.words.upperBound - 1)") }
        #expect(change.map { new.smoothing!.changes[$0].state == .applied } ?? true, "\(step): \(address) not applied")
    case .mark(let address, let action):
        guard let found = old.mark(at: address) else { return }
        switch (action, found.mark.kind) {
        case (.confirm, .uncertain(let words, _)): #expect(new.confirmed.isSuperset(of: words), "\(step): \(address) not confirmed")
        case (.accept, .suggestion(let m)): #expect(new.matches[m].state == .accepted, "\(step): \(address) not accepted")
        case (.dismiss, .suggestion(let m)): #expect(new.matches[m].state == .dismissed, "\(step): \(address) not dismissed")
        case (.accept, .heard(let a)): #expect(new.alternatives![a].state == .accepted, "\(step): \(address) not accepted")
        case (.dismiss, .heard(let a)): #expect(new.alternatives![a].state == .dismissed, "\(step): \(address) not dismissed")
        case (.revert, .smoothed(let c)): #expect(new.smoothing!.changes[c].state == .reverted, "\(step): \(address) not reverted")
        default: break
        }
    case .laugh(let gone, let came):
        let count = { (t: Transcript, laugh: Transcript.Laugh?) in laugh.map { l in (t.laughs ?? []).filter { $0 == l }.count } ?? 0 }
        let expected = gone == came ? 0 : (came == nil ? 0 : 1) + (gone == nil ? 0 : 1)
        #expect(count(new, came) - count(old, came) - count(new, gone) + count(old, gone) == expected,
            "\(step): laughs \(old.laughs ?? []) → \(new.laughs ?? [])")
        // A laugh given what it had stays.
        if gone == came { #expect(count(new, gone) == count(old, gone), "\(step): laughs \(old.laughs ?? []) → \(new.laughs ?? [])") }
    case .assign(let range, let to, _):
        let speaker = to ?? old.speakerCount
        #expect(new.speakers[range].allSatisfy { $0 == speaker }, "\(step): \(range) not given to \(speaker + 1)")
        // A change of speakers only moves text between paragraphs: each word stays at the recognized word it was
        // written at.
        let words = new.paragraphs.map { new.text(of: $0).split(whereSeparator: \.isWhitespace).map(String.init) }
        #expect(words == moved(old, into: new), "\(step): the text moved: \(old.readings()) → \(new.readings())")
    case .words(let range, let text):
        // The words written stand in the paragraph.
        let written = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let p = new.paragraphs.first(where: { $0.words.contains(range.lowerBound) }), !written.isEmpty {
            #expect(new.text(of: p).split(whereSeparator: \.isWhitespace).joined(separator: " ").contains(written), "\(step): \(written) not written")
        }
    case .text(let paragraphs):
        // Each paragraph's text written stands where its words were.
        for paragraph in paragraphs {
            let written = paragraph.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let now = new.paragraphs.filter { $0.words.overlaps(paragraph.words) }
                .map { new.text(of: $0) }.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            #expect(written.isEmpty || now.contains(written), "\(step): \(written) not written")
        }
    case .recording(let name, let bookmark):
        #expect(new.recording == name && new.recordingBookmark == bookmark, "\(step): recording not \(name)")
    case .speaker(let speaker, let name, let color, let interviewer):
        if let name {
            // On one line, without spaces around it; an empty name, or the label shown before, as the popover fills
            // in, gives back the role or the default name.
            let given = name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            #expect(new.speakerName(speaker) == (given.isEmpty || given == old.label(of: speaker) ? new.label(of: speaker) : given),
                "\(step): speaker \(speaker + 1) not named \(given)")
        }
        if let interviewer {
            #expect((speaker < new.roles.count && new.roles[speaker] == .interviewer) == interviewer,
                "\(step): speaker \(speaker + 1) not \(interviewer ? "" : "no longer ")the interviewer")
        }
        if let color { #expect(new.colorIndex(of: speaker) == color, "\(step): speaker \(speaker + 1) not coloured \(color)") }
    default:
        break
    }
}

/// The words of `old` in the paragraphs of `new`, each with the recognized word it was written at: its own, the one
/// before for words added after it, or its paragraph's first for words added at the start. A new paragraph of only
/// words the cleanup left out reads as recognized.
func moved(_ old: Transcript, into new: Transcript) -> [[String]] {
    let paragraphs = new.paragraphs
    var out = Array(repeating: [String](), count: paragraphs.count)
    for p in old.paragraphs {
        var anchor = p.words.lowerBound
        for token in old.tokens(of: p) {
            if !token.recognized.isEmpty { anchor = token.recognized.lowerBound }
            out[paragraphs.firstIndex { $0.words.contains(anchor) }!] += token.word.text.split(whereSeparator: \.isWhitespace).map(String.init)
        }
    }
    for (q, p) in paragraphs.enumerated()
    where out[q].isEmpty && !old.paragraphs.contains(p) && p.words.allSatisfy({ new.cleanup?[$0] == "" }) {
        out[q] = new.words[p.words].map(\.text)
    }
    return out
}

/// A change outside the history, as the dictionary check, listening for laughter and Smooth make them; says which.
func changeOutside(
    _ session: inout Session, heard: inout [Transcript.Laugh], smoothed: inout Bool, using r: inout Seeded
) -> String {
    if r.chance(0.6) {
        return " accepted \(acceptOutside(&session, term: "Bergbau", using: &r).map(\.text))"
    } else if session.state.transcript?.smoothing == nil, r.chance(0.3), let t = session.state.transcript {
        let smoothing = randomSmoothing(t, using: &r)
        session.changeOutside { $0.add(smoothing: smoothing) }
        smoothed = true
        return " smoothed \(smoothing.changes.map(\.words))"
    } else if let t = session.state.transcript, let w = r.pick(Array(t.words.indices)) {
        let laugh = Transcript.Laugh(start: t.words[w].end + 0.05, end: t.words[w].end + 0.6)
        session.changeOutside { $0.laughs = (($0.laughs ?? []) + [laugh]).sorted { $0.start < $1.start } }
        heard.append(laugh)
        return " laugh"
    }
    return ""
}

/// A smoothing of some paragraphs, as Smooth gives it: a word left out, three words read as two, or one word read
/// as another, applied or held back.
func randomSmoothing(_ t: Transcript, using r: inout Seeded) -> Transcript.Smoothing {
    var changes: [Transcript.Smoothing.Change] = []
    for p in t.paragraphs where p.words.count >= 4 && r.chance(0.5) {
        let w = p.words.lowerBound + 1
        let change: Transcript.Smoothing.Change = switch Int.random(in: 0..<3, using: &r) {
        case 0: .init(words: w..<w + 1, text: "", state: .applied)
        case 1: .init(words: w..<w + 3, text: "zwei Wörter", state: .applied)
        default: .init(words: w..<w + 1, text: "Wort", state: r.chance(0.3) ? .held : .applied)
        }
        // As the smoothing sends only the words the cleanup kept.
        if change.words.allSatisfy({ t.cleanup?[$0] != "" }) { changes.append(change) }
    }
    return Transcript.Smoothing(model: "test", changes: changes)
}

/// What a smoothing change's words read as now, in their paragraph, with words typed among them, and whether the
/// paragraph has a correction; nil where they are in two paragraphs, or where the change leaves out all the
/// paragraph would read, so that it reads the words as recognized.
func reading(of c: Int, in t: Transcript) -> (text: String, corrected: Bool)? {
    let change = t.smoothing!.changes[c]
    guard let p = t.paragraphs.first(where: { $0.words.contains(change.words.lowerBound) }),
        p.words.contains(change.words.upperBound - 1)
    else { return nil }
    var uncorrected = t
    uncorrected.edits = []
    let shown = uncorrected.tokens(of: p).filter { $0.recognized.overlaps(change.words) }
    if change.state == .applied, !shown.isEmpty, shown.allSatisfy({ $0.smoothed == nil }) { return nil }
    let tokens = t.tokens(of: p)
    let at = tokens.indices.filter { tokens[$0].recognized.overlaps(change.words) }
    let text = at.isEmpty ? "" : tokens[at.first!...at.last!].map(\.word.text).joined(separator: " ")
    return (text, t.edits.contains { $0.words == p.words })
}

/// What a smoothing change's words read as in its state: its text where it is applied, else the words as cleaned up.
func expected(_ c: Int, in t: Transcript) -> String {
    let change = t.smoothing!.changes[c]
    return change.state == .applied ? change.text.split(whereSeparator: \.isWhitespace).joined(separator: " ") : t.smoothing(c).before
}

/// A smoothing change whose state a step changed reads as its new state, where it read as its old one before, unless
/// the step put a dictionary term on its words, or it gave back a `target` state, of undo or redo, in which someone
/// had typed over them.
func checkSmoothingFollows(from before: InterviewState, to after: InterviewState, target: InterviewState?, step: String) {
    guard let old = before.transcript, let new = after.transcript, let o = old.smoothing?.changes,
        let n = new.smoothing?.changes, o.count == n.count
    else { return }
    for c in o.indices where o[c].state != n[c].state {
        let termed = new.matches.contains { m in
            m.state == .accepted && m.words.overlaps(n[c].words) && !old.matches.contains { $0.words == m.words && $0.state == .accepted }
        }
        let typed = target?.transcript.map { t in reading(of: c, in: t).map { $0.text != expected(c, in: t) } ?? true } ?? false
        guard !termed, !typed, let was = reading(of: c, in: old), was.text == expected(c, in: old), let now = reading(of: c, in: new)
        else { continue }
        #expect(now.text == expected(c, in: new), "\(step): r\(n[c].words) is \(n[c].state) but reads “\(now.text)”")
    }
}

/// The corrections the window carries further on after a change, as `Agent` asks for them with `--fix-later`.
func laterCorrections(from before: InterviewState, to after: InterviewState) -> [Change.Correction] {
    guard let old = before.transcript, let new = after.transcript else { return [] }
    var later: [Change.Correction] = []
    for paragraph in new.paragraphs where old.paragraphs.contains(paragraph) {
        let earlier = old.wordCorrections(in: paragraph)
        guard new.wordCorrections(in: paragraph) != earlier else { continue }
        later += new.laterCorrections(since: earlier, in: paragraph.words, language: "de", rejected: rejected)
    }
    return later
}

/// A dictionary term found since the transcription, accepted where the judge is sure, outside the history, as
/// `ProjectDocument.addMatches` does it. Returns the matches it accepted.
func acceptOutside(_ session: inout Session, term: String, using r: inout Seeded) -> [Transcript.Match] {
    guard let t = session.state.transcript, let p = r.pick(t.paragraphs),
        let token = r.pick(t.tokens(of: p).filter { !$0.changed })
    else { return [] }
    let i = token.recognized.lowerBound
    let match = Transcript.Match(words: i..<i + 1, text: term, term: term, margin: 5)
    var accepted: [Transcript.Match] = []
    session.changeOutside { transcript in
        let added = !transcript.matches.contains { $0.words.overlaps(match.words) }
        if added { transcript.matches.append(match) }
        if !transcript.judgedTerms.contains(term) { transcript.judgedTerms.append(term) }
        let pending = transcript.matches
        transcript.acceptClearMatches()
        accepted = zip(pending, transcript.matches).filter { $0.state == .pending && $1.state == .accepted }.map(\.1)
        // Its words are as recognized, and the judge is sure: it is accepted.
        #expect(!added || transcript.matches.last?.state == .accepted, "\(term) at \(match.words) not accepted")
    }
    return accepted
}

// MARK: Coding

/// A change of an interview's coding as the window or an agent makes it: a passage coded, given other codes or a note,
/// or removed, a summary, a fact's value or the case summary, sometimes of a code or fact the project does not have,
/// or of a passage that is not as it was; and whether it must be refused.
func randomCoding(_ state: InterviewState, project: Project, using r: inout Seeded) -> (Change, typing: Int?, mustRefuse: Bool) {
    let codes = project.codes.map(\.id), unknown = UUID()
    var known = true
    let pickCodes = { (r: inout Seeded) -> [UUID] in
        var picked = codes.filter { _ in r.chance(0.4) }
        if r.chance(0.05) {
            picked.append(unknown)
            known = false
        }
        return picked
    }
    let notes: [String?] = [nil, nil, "Wichtig", "  ", "Zwei\nZeilen"]
    switch Int.random(in: 0..<10, using: &r) {
    case 0..<4 where state.transcript != nil:
        let t = state.transcript!
        let lower = Int.random(in: 0..<t.words.count, using: &r)
        let outside = r.chance(0.05)
        let words = lower..<(outside ? t.words.count + 2 : min(t.words.count, lower + Int.random(in: 1...20, using: &r)))
        let picked = pickCodes(&r), note = r.pick(notes)!
        if r.chance(0.5) { return (t.coding(words, with: picked, note: note), nil, !known || outside) }
        let new = Transcript.Passage(words: words, codes: picked, note: note)
        return (.passage(old: nil, new: new), nil, !known || outside || t.passage(at: words) != nil)
    case 4..<7 where state.transcript?.passages.isEmpty == false:
        let t = state.transcript!
        var old = r.pick(t.passages)!
        let stale = r.chance(0.1)
        if stale { old.note = "nicht mehr" }
        guard !r.chance(0.3) else { return (.passage(old: old, new: nil), nil, stale) }
        var new = old
        switch Int.random(in: 0..<3, using: &r) {
        case 0: new.codes = pickCodes(&r)
        case 1: new.note = r.pick(notes)!
        default: new.words = new.words.lowerBound..<min(t.words.count, new.words.upperBound + 2)
        }
        return (.passage(old: old, new: new), nil, stale || !known)
    case 7:
        let code = r.chance(0.1) ? unknown : r.pick(codes) ?? unknown
        let main = project.code(code)?.parent == nil && project.code(code) != nil
        return (.summary(code, r.pick(["Belastet", "", "  ", "Zwei\nZeilen"])!), nil, !main)
    case 8:
        let fact = r.chance(0.1) ? unknown : r.pick(project.facts.map(\.id)) ?? unknown
        return (.fact(fact, r.pick(["A", "", " 34 ", "x\ny"])!), nil, fact == unknown)
    default:
        return (.caseSummary(r.pick(["Fall", "", " "])!), nil, false)
    }
}

/// Makes a random change of the project's codes, facts or guide, and checks it was refused where it must be and did
/// what it says otherwise; says what it did.
func makeProjectChange(_ session: inout Session, step: String, using r: inout Seeded) -> String {
    let (change, mustRefuse) = randomProjectChange(session.project, state: session.state, using: &r)
    let before = session.project
    let outcome = session.make(change)
    if mustRefuse, case .refused = outcome {} else if mustRefuse {
        Issue.record("\(step): \(change) should be refused; it was \(outcome)")
    }
    if outcome == .changed { checkEffect(of: change, from: before, to: session.project, step: step) }
    return "\(change) → \(outcome)"
}

/// A change of the project's codes, facts or guide, sometimes of a code or fact it does not have; and whether it must be
/// refused.
func randomProjectChange(_ project: Project, state: InterviewState, using r: inout Seeded) -> (ProjectChange, mustRefuse: Bool) {
    let unknown = UUID()
    let code = { (r: inout Seeded) in r.chance(0.05) ? unknown : r.pick(project.codes.map(\.id)) ?? unknown }
    let fact = { (r: inout Seeded) in r.chance(0.05) ? unknown : r.pick(project.facts.map(\.id)) ?? unknown }
    let names = ["Arbeit", "Familie", "Belastung", "Ort", "arbeit", "", " Wende\n"]
    switch Int.random(in: 0..<100, using: &r) {
    case 0..<30:
        let parent = r.chance(0.5) ? nil : code(&r)
        return (.newCode(Code(name: r.pick(names)!, parent: parent, definition: r.chance(0.3) ? "Was gemeint ist" : "")), parent == unknown)
    case 30..<40:
        let id = code(&r)
        return (.renameCode(id, r.pick(names)!), id == unknown)
    case 40..<46:
        let id = code(&r)
        return (.defineCode(id, r.pick(["Was gemeint ist", "", " Zwei\nZeilen "])!), id == unknown)
    case 46..<58:
        let id = code(&r), parent = r.chance(0.4) ? nil : code(&r), before = r.chance(0.5) ? nil : code(&r)
        return (.moveCode(id, parent: parent, before: before), [id, parent, before].contains(unknown))
    case 58..<73:
        let id = code(&r)
        return (.deleteCode(id), id == unknown)
    case 73..<80:
        let id = code(&r)
        let passage = r.pick(state.transcript?.passages ?? [])
        return (.example(id, passage.map { PassageRef(interview: state.interview.id, passage: $0.id) }), id == unknown)
    case 80..<88:
        return (.newFact(Fact(name: r.pick(["Gruppe", "Alter", "gruppe", ""])!)), false)
    case 88..<92:
        let id = fact(&r)
        return (.renameFact(id, r.pick(["Gruppe", "Ort", ""])!), id == unknown)
    case 92..<96:
        let id = fact(&r)
        return (.deleteFact(id), id == unknown)
    default:
        let guide = r.chance(0.3) ? [] : GuideQuestion.questions(in: "1. Wie sind Sie zur Wismut gekommen?\n2 Wie haben Sie das erlebt?")
        return (.guide(guide), false)
    }
}

/// What a project-wide change that was not refused must have done.
func checkEffect(of change: ProjectChange, from before: Project, to after: Project, step: String) {
    switch change {
    case .newCode(let code):
        #expect(after.subcodes(of: code.parent).last?.id == code.id, "\(step): \(code.name) not last under its parent")
    case .renameCode(let id, let name):
        #expect(after.code(id)?.name == name.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces), "\(step): not renamed")
    case .moveCode(let id, let parent, let before):
        let siblings = after.subcodes(of: parent).map(\.id)
        #expect(after.code(id)?.parent == parent, "\(step): not moved")
        #expect(before.map { siblings.firstIndex(of: id)! + 1 == siblings.firstIndex(of: $0) } ?? (siblings.last == id), "\(step): not in its place")
    case .deleteCode(let id):
        let gone = before.subtree(of: id)
        #expect(!after.codes.contains { gone.contains($0.id) }, "\(step): subcodes left")
        #expect(!after.transcripts.values.contains { $0.passages.contains { !gone.isDisjoint(with: $0.codes) } }, "\(step): passages keep a deleted code")
    case .deleteFact(let id):
        #expect(!after.interviews.contains { $0.facts[id] != nil }, "\(step): values of a deleted fact left")
    case .guide(let guide):
        #expect(after.guide == guide, "\(step): guide")
    default:
        break
    }
    // Only deleting a code changes passages.
    if case .deleteCode = change {} else {
        #expect(after.transcripts.mapValues(\.passages) == before.transcripts.mapValues(\.passages), "\(step): \(change) changed passages")
    }
}

/// The interview and the codes after an undo or redo are what the step gave back. With changes outside the history,
/// what they changed stays, so then only the coding is compared, which they never change.
func checkGivesBack(_ session: Session, _ expected: Session.Coded, _ step: String, after log: ArraySlice<String>) {
    if !session.outside {
        #expect(normalized(session.coded) == normalized(expected), "\(step): \(differences(session.coded, expected)) after \(log)")
        return
    }
    #expect(session.state.transcript?.passages == expected.state.transcript?.passages && session.project.codes == expected.codes
        && session.project.facts == expected.facts && session.project.guide == expected.guide
        && session.state.interview.summaries == expected.state.interview.summaries
        && session.state.interview.facts == expected.state.interview.facts, "\(step): the coding is not as it was after \(log)")
}

/// What must hold of the coding after every step: the codes have parents the project has, without circles, and
/// names that differ among a code's subcodes; each passage is on words the transcript has, with codes the project has
/// or a note, in the order of their words, no two on the same words, and reads; summaries and facts are of codes and
/// facts the project has.
func checkCoding(_ state: InterviewState, in project: Project, step: String) {
    let codes = Set(project.codes.map(\.id)), facts = Set(project.facts.map(\.id))
    #expect(codes.count == project.codes.count && Set(project.facts.map(\.id)).count == project.facts.count, "\(step): two codes or facts share an id")
    for code in project.codes {
        #expect(project.path(of: code.id).first?.parent == nil, "\(step): \(code.name) is in a circle or under a code that is gone")
        #expect(project.subcodes(of: code.parent).count { $0.name.lowercased() == code.name.lowercased() } == 1, "\(step): two codes \(code.name)")
    }
    #expect(state.interview.summaries.keys.allSatisfy(codes.contains) && state.interview.facts.keys.allSatisfy(facts.contains),
        "\(step): a summary or value of a code or fact the project does not have")
    guard let t = state.transcript else { return }
    let passages = t.passages
    for passage in passages {
        #expect(!passage.words.isEmpty && passage.words.lowerBound >= 0 && passage.words.upperBound <= t.words.count, "\(step): passage on \(passage.words)")
        #expect((!passage.codes.isEmpty || passage.note != nil) && passage.codes.allSatisfy(codes.contains), "\(step): passage \(passage)")
    }
    #expect(zip(passages, passages.dropFirst()).allSatisfy { ($0.words.lowerBound, $0.words.upperBound) < ($1.words.lowerBound, $1.words.upperBound) },
        "\(step): passages not in order or two on the same words: \(passages.map(\.words))")
    #expect(Set(passages.map(\.id)).count == passages.count, "\(step): two passages share an id")
    // Each reads from the paragraphs its words are in.
    let paragraphs = t.paragraphs
    for quote in t.quotes(of: passages) {
        #expect(quote.parts.allSatisfy { paragraphs[$0.paragraph].words.overlaps(quote.passage.words) && !$0.text.isEmpty } && quote.start <= quote.end,
            "\(step): passage \(quote.passage.words) reads “\(quote.text)”")
    }
}
