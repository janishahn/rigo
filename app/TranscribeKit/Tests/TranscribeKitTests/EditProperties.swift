import Foundation
import Testing
import TranscribeKit

/// Random sequences of what the window and agents do to an interview: corrections, marks, speaker changes, laughs,
/// dictionary terms, undo, redo, saving and reopening, and on odd seeds changes outside the history, as the dictionary
/// check and listening for laughter make them. Each seed is one sequence; a failure names the seed and the step.
@Suite struct EditProperties {
    static let seeds = 0..<100
    static let steps = 60

    @Test(arguments: [Fixture.interview, .cleaned, .smoothed, .old, .first, .edited], seeds)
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
            if roll < 0.62 {
                let (change, typing, mustRefuse) = randomChange(session.state, seen: &seen, using: &r)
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
                let entry = session.undo()
                did = "undo"
                target = entry?.before
                if let entry, !session.outside {
                    #expect(normalized(session.state) == normalized(entry.before), "seed \(seed) step \(step): undo: \(differences(session.state, entry.before)) after \(log.suffix(6))")
                }
            } else if roll < 0.87 {
                let entry = session.redo()
                did = "redo"
                target = entry?.after
                if let entry, !session.outside {
                    #expect(normalized(session.state) == normalized(entry.after), "seed \(seed) step \(step): redo: \(differences(session.state, entry.after)) after \(log.suffix(6))")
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
            checkSmoothingFollows(from: previous, to: session.state, target: target, step: "seed \(seed) step \(step) (\(did)) after \(log.suffix(6))")
        }
        // A term the dictionary check accepts now, after the last change, is kept when the history is taken back.
        let accepted = mixed ? acceptOutside(&session, term: "Steiger", using: &r) : []
        let count = { (t: Transcript) in t.paragraphs.map { t.text(of: $0).components(separatedBy: "Steiger").count - 1 }.reduce(0, +) }
        let steiger = session.state.transcript.map(count) ?? 0
        while session.undo() != nil {}
        checkInvariants(session.state, original: session.original, step: "seed \(seed) after undoing all")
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
    switch change {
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
