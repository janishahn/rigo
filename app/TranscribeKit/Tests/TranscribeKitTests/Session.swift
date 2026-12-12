import Foundation
import Testing
import TranscribeKit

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

enum Fixture: String, CaseIterable, CustomTestStringConvertible {
    case interview = "Interview.transcribe"
    case old = "Old.transcribe"
    case beforeRoles = "BeforeRoles.transcribe"
    case cleaned = "Cleaned.transcribe"
    case smoothed = "Smoothed.transcribe"
    case withoutOpinion = "WithoutOpinion.transcribe"
    case first = "First.transcript", edited = "Edited.transcript", laughter = "Laughter.transcript"

    var testDescription: String { rawValue }

    static let folder = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

    var url: URL { Self.folder.appending(path: rawValue) }

    func project() throws -> Project {
        try Project(file: FileWrapper(url: url, options: .immediate), isTranscript: url.pathExtension == "transcript")
    }

    func state() throws -> InterviewState { try Self.state(in: project()) }

    static func state(in project: Project) -> InterviewState {
        let interview = project.interviews.first { project.transcripts[$0.id] != nil }!
        return InterviewState(interview: interview, transcript: project.transcripts[interview.id])
    }
}

let knownWords: Set<String> = [
    "erzählen", "sie", "mal", "wie", "zur", "gekommen", "sind", "ja", "also", "das", "war", "mein", "vater", "schon",
    "bei", "der", "die", "hat", "uns", "geholfen", "und", "dann", "kam", "weg", "haben", "erlebt", "schwer", "zu",
    "sagen", "wir", "viel", "gelacht", "sehr", "gut", "so", "tell", "me", "about", "the", "mine", "it", "hard", "work",
    "we", "laughed", "a", "lot", "very", "left",
]

func rejected(_ word: String, _ language: String) -> Bool { !knownWords.contains(word.lowercased()) }

struct Session {
    struct Entry {
        var before: InterviewState
        var after: InterviewState
        var typing: Int?
    }

    enum Outcome: Equatable {
        case changed, unchanged, refused(String)
    }

    let original: InterviewState
    var state: InterviewState
    var done: [Entry] = []
    var undone: [Entry] = []
    var outside = false
    var project: Project
    var saved: (folder: URL, written: Project.Written)?

    init(_ fixture: Fixture) throws {
        project = try fixture.project()
        original = Fixture.state(in: project)
        state = original
    }

    @discardableResult
    mutating func make(_ change: Change, typing: Int? = nil) -> Outcome {
        var after = state
        do {
            try after.apply(change)
        } catch let refusal as Refusal {
            return .refused(refusal.message)
        } catch {
            Issue.record("\(change) threw \(error), not a refusal")
            return .refused("")
        }
        guard after != state else { return .unchanged }
        undone = []
        if let typing, done.last?.typing == typing {
            done[done.count - 1].after = after
        } else {
            if !done.isEmpty { done[done.count - 1].typing = nil }
            done.append(Entry(before: state, after: after, typing: typing))
        }
        store(after)
        return .changed
    }

    @discardableResult
    mutating func undo() -> Entry? {
        guard var entry = done.popLast() else { return nil }
        store(state.undoing(entry.before, entry.after))
        entry.typing = nil
        undone.append(entry)
        return entry
    }

    @discardableResult
    mutating func redo() -> Entry? {
        guard let entry = undone.popLast() else { return nil }
        store(state.undoing(entry.after, entry.before))
        done.append(entry)
        return entry
    }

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
        state = InterviewState(interview: read.interviews.first { $0.id == id }!, transcript: read.transcripts[id])
    }

    func removeSaved() {
        if let folder = saved?.folder { try? FileManager.default.removeItem(at: folder) }
    }
}

func checkInvariants(_ state: InterviewState, original: InterviewState, step: String) {
    guard let t = state.transcript, let o = original.transcript else { return }
    #expect(t.words == o.words && t.turns == o.turns && t.duration == o.duration, "\(step): recognized words changed")
    let speakers = t.speakers, paragraphs = t.paragraphs
    #expect(speakers.count == t.words.count && speakers.allSatisfy { (0..<t.speakerCount).contains($0) }, "\(step): speakers")
    #expect(paragraphs.first?.words.lowerBound == 0 && paragraphs.last?.words.upperBound == t.words.count, "\(step): paragraphs")
    for (a, b) in zip(paragraphs, paragraphs.dropFirst()) {
        #expect(a.words.upperBound == b.words.lowerBound, "\(step): paragraphs \(a.words) and \(b.words)")
    }
    for p in paragraphs {
        #expect(!p.words.isEmpty && speakers[p.words].allSatisfy { $0 == p.speaker }, "\(step): paragraph \(p.words)")
    }
    let ranges = Set(paragraphs.map(\.words))
    #expect(t.edits.allSatisfy { ranges.contains($0.words) }, "\(step): a correction is not a paragraph's: \(t.edits.map(\.words))")
    #expect(Set(t.edits.map(\.words)).count == t.edits.count, "\(step): two corrections of one paragraph")
    var uncorrected = t
    uncorrected.edits = []
    #expect(!t.edits.contains { edit in edit.text == uncorrected.text(of: paragraphs.first { $0.words == edit.words }!) }, "\(step): a correction that changes nothing")
    for p in paragraphs {
        #expect((try? t.words(at: Transcript.address(of: p)))?.words == p.words, "\(step): \(Transcript.address(of: p))")
        #expect((try? t.words(at: "p\(p.words.lowerBound)"))?.words == p.words, "\(step): p\(p.words.lowerBound)")
        let (tokens, marks) = t.marked(p)
        for c in t.smoothing?.changes.indices ?? 0..<0 where p.words.contains(t.smoothing!.changes[c].words.lowerBound) {
            if let now = reading(of: c, in: t), !now.corrected {
                #expect(now.text == expected(c, in: t), "\(step): r\(t.smoothing!.changes[c].words) is \(t.smoothing!.changes[c].state) but reads “\(now.text)”")
            }
        }
        let smoothed = Set(marks.compactMap { if case .smoothed(let c) = $0.kind { c } else { nil } })
        #expect(Set(tokens.compactMap(\.smoothed)).isSubset(of: smoothed), "\(step): a smoothing change without a mark in \(p.words)")
        var restored = tokens.map(\.word.text)
        for mark in marks.reversed() {
            let address = mark.address
            let found = t.mark(at: address)
            #expect(found?.paragraph == p && found?.mark == mark, "\(step): \(address) names another mark")
            if mark.tokens.isEmpty {
                let times = t.times(of: mark, tokens: tokens)
                #expect(times.start == t.words[mark.recognized.lowerBound].start && times.end == t.words[mark.recognized.upperBound - 1].end)
            }
            if case .correction(let original, _) = mark.kind {
                restored.replaceSubrange(mark.tokens, with: original.split(whereSeparator: \.isWhitespace).map(String.init))
            }
        }
        #expect(restored == uncorrected.words(of: p).map(\.text), "\(step): corrections miss a change in \(p.words)")
    }
    let laughAddresses = t.laughAddresses()
    #expect(Set(laughAddresses).count == laughAddresses.count, "\(step): two laughs share an address: \(laughAddresses)")
    for (address, laugh) in zip(laughAddresses, t.laughs ?? []) {
        #expect((try? t.laugh(at: address)) == laugh, "\(step): \(address)")
    }
    #expect(Set((0..<t.speakerCount).map(t.colorIndex)).count == t.speakerCount, "\(step): two speakers share a colour")
}

func normalized(_ state: InterviewState) -> InterviewState {
    var state = state
    state.transcript?.edits.sort { $0.words.lowerBound < $1.words.lowerBound }
    state.transcript?.matches.sort { ($0.words.lowerBound, $0.term, $0.source.rawValue) < ($1.words.lowerBound, $1.term, $1.source.rawValue) }
    state.transcript?.judgedTerms.sort()
    return state
}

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
