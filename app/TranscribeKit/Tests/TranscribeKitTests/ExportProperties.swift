import Foundation
import Testing
import TranscribeKit

/// Subtitles of randomly edited transcripts: each within about 70 characters and 5.5 seconds, the last word
/// excepted, which may cross either; a sentence's end ends one; and the times run forward.
@Suite struct ExportProperties {
    static let filler = ["und", "dann", "haben", "wir", "im", "Schacht", "gearbeitet", "Kombinat", "ja", "so"]

    @Test(arguments: [Fixture.interview, .old, .smoothed], 0..<40)
    func subtitles(_ fixture: Fixture, seed: Int) throws {
        var state = try fixture.state()
        var r = Seeded(state: UInt64(seed) &* 0x9E37_79B9 &+ 7)
        var seen = Seen()
        for _ in 0..<20 {
            if r.chance(0.3), let t = state.transcript, let p = r.pick(t.paragraphs) {
                // A long stretch without a sentence's end, so the length and time limits split it.
                let words = (0..<Int.random(in: 5...40, using: &r)).map { _ in r.pick(Self.filler)! }
                try? state.apply(.text([.init(words: p.words, text: words.joined(separator: " "))]))
            } else {
                try? state.apply(randomChange(state, seen: &seen, using: &r).0)
            }
        }
        let t = try #require(state.transcript)
        let srt = Export.text(of: t, as: .subtitles, timestamps: .none, rules: nil)
        // The words in order, as the cues are made of them; a paragraph's first cue starts with its speaker's name.
        let paragraphs = Export.paragraphs(of: t, rules: nil)
        var words = paragraphs.flatMap(\.words)[...]
        var speakers: [Int: String] = [:]
        var start = 0
        for p in paragraphs {
            speakers[start] = p.speaker
            start += p.words.count
        }
        var texts: [String] = []
        var lastStart = -Double.infinity
        for (n, block) in srt.trimmingCharacters(in: .newlines).components(separatedBy: "\n\n").enumerated() {
            let lines = block.components(separatedBy: "\n")
            try #require(lines.count == 3 && lines[0] == "\(n + 1)", "seed \(seed): \(block)")
            let times = try lines[1].components(separatedBy: " --> ").map {
                try #require(Self.seconds($0), "seed \(seed): not an SRT time: \(lines[1])")
            }
            try #require(times.count == 2, "seed \(seed): \(lines[1])")
            #expect(times[0] <= times[1] && times[0] >= lastStart, "seed \(seed): times of \(block)")
            lastStart = times[0]
            var text = lines[2]
            if let speaker = speakers[words.startIndex] {
                try #require(text.hasPrefix("\(speaker): "), "seed \(seed): no speaker before \(block)")
                text.removeFirst(speaker.count + 2)
            }
            texts.append(text)
            var cue: [Transcript.Word] = []
            while cue.map(\.text).joined(separator: " ") != text {
                try #require(!words.isEmpty && cue.map(\.text).joined(separator: " ").count < text.count, "seed \(seed): \(block)")
                cue.append(words.removeFirst())
            }
            // The times written are the words' own: from the first word's start to the last end, at least 0.8 s.
            #expect(abs(times[0] - cue[0].start) < 0.001, "seed \(seed): start of \(block)")
            #expect(abs(times[1] - max(cue.map(\.end).max()!, cue[0].start + 0.8)) < 0.001, "seed \(seed): end of \(block)")
            let first = cue.dropLast()
            #expect(first.map(\.text).joined(separator: " ").count <= 70, "seed \(seed): too long: \(block)")
            #expect(first.isEmpty || first.map(\.end).max()! - cue[0].start <= 5.5, "seed \(seed): too long in time: \(block)")
            #expect(!first.contains { $0.text.last.map(".?!".contains) == true }, "seed \(seed): a sentence ends inside \(block)")
        }
        #expect(words.isEmpty, "seed \(seed): words left out of the subtitles")
        // And they read as the paragraphs' text does, laughter tags with who laughed included. That text is made apart
        // from the words the cues are cut from.
        let cues = texts
        let text = paragraphs.map(\.text).joined(separator: " ")
        #expect(cues.joined(separator: " ").split(separator: " ") == text.split(separator: " "),
            "seed \(seed): the subtitles do not read as their paragraphs: \(cues)")
        // And, without the tags, which name speakers by number here, as the transcript reads in the window.
        let untagged = { (text: String) in text.replacing(/\([^()]*\)/, with: "").split(separator: " ") }
        #expect(untagged(cues.joined(separator: " ")) == untagged(t.readings().joined(separator: " ")),
            "seed \(seed): the subtitles do not read as the window: \(cues)")
    }

    /// The number Codes cites a paragraph by is its turn's in the export numbered for citation, whose text has the
    /// paragraph's; a paragraph that reads as nothing has none.
    @Test(arguments: [Fixture.interview, .old, .smoothed], 0..<20)
    func citationNumbers(_ fixture: Fixture, seed: Int) throws {
        var state = try fixture.state()
        var r = Seeded(state: UInt64(seed) &* 0x9E37_79B9 &+ 11)
        var seen = Seen()
        for _ in 0..<20 { try? state.apply(randomChange(state, seen: &seen, using: &r).0) }
        let t = try #require(state.transcript)
        let turns = Export.turns(of: t, rules: .dresingPehl(numbers: true))
        let numbers = t.citationNumbers()
        #expect(numbers.compactMap { $0 }.last == turns.last?.number, "seed \(seed): \(numbers) for \(turns.count) turns")
        // Without the laughter tags, which the paragraph's own text does not have.
        let untagged = { (text: String) in text.replacing(/\([^()]*\)/, with: "").split(separator: " ").joined(separator: " ") }
        for (p, paragraph) in t.paragraphs.enumerated() {
            let text = untagged(t.text(of: paragraph))
            guard let n = numbers[p] else {
                #expect(text.isEmpty, "seed \(seed): paragraph \(p) has no number")
                continue
            }
            #expect(text.isEmpty || untagged(turns[n - 1].text).contains(text), "seed \(seed): paragraph \(p) is not in turn \(n)")
        }
    }

    /// 01:02:03,456 in seconds; nil if it is not written so.
    static func seconds(_ time: String) -> Double? {
        guard let m = time.wholeMatch(of: /(\d{2}):(\d{2}):(\d{2}),(\d{3})/) else { return nil }
        return Double(m.1)! * 3600 + Double(m.2)! * 60 + Double(m.3)! + Double(m.4)! / 1000
    }
}

/// The coding exports of randomly coded projects: every passage under each of its codes, cited by the number the
/// transcript's export gives its paragraph, and no separator left standing where a value is missing.
@Suite struct CodingExportProperties {
    static let codeNames = ["Arbeit", "Belastung", "Schicht", "Familie", "Wende"]

    @Test(arguments: 0..<20)
    func codingExports(seed: Int) throws {
        var r = Seeded(state: UInt64(seed) &* 0x9E37_79B9 &+ 11)
        let project = try Self.coded(using: &r)
        let passages = Export.blocks(of: project, .passages)
        try Self.checkNumbers(passages, in: project, seed: seed)
        Self.checkFiling(passages, in: project, seed: seed)
        for coding in Export.Coding.allCases {
            for block in Export.blocks(of: project, coding) {
                let text = block.text
                #expect(!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "seed \(seed): an empty \(block.kind) in \(coding)")
                // What the export puts together; passages and summaries are the user's text.
                guard block.kind != .text else { continue }
                #expect(
                    !text.contains(/^\s*[·,:]|[·,:]\s*$|[·,:]\s*[·,]|“\s*”|„\s*“|\(\s*\)/),
                    "seed \(seed): a separator without its value in \(coding): \(text)")
            }
        }
        // A text in the table for each summary and case summary written, none for those left empty.
        let main = project.subcodes(of: nil).map(\.id)
        let written = project.interviews.map { interview in
            main.count { !(interview.summaries[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                + (interview.caseSummary.isEmpty ? 0 : 1)
        }.reduce(0, +)
        #expect(Export.blocks(of: project, .table).count { $0.kind == .text } == written, "seed \(seed): summaries in the table")
    }

    /// The source of each passage names the turns of the transcript's export numbered for citation that hold its text;
    /// a paragraph left empty by a correction is not there, so the turns after it may move up.
    static func checkNumbers(_ blocks: [Export.Block], in project: Project, seed: Int) throws {
        for (i, block) in blocks.enumerated() where block.kind == .source {
            let m = try #require(block.text.wholeMatch(of: /(.+), (?:para\.|Abs\.) (\d+)(?:–(\d+))?/), "seed \(seed): \(block.text)")
            let interview = try #require(project.interviews.first { $0.title == String(m.1) })
            let paragraphs = Export.turns(
                of: try #require(project.transcripts[interview.id]), rules: .dresingPehl(numbers: true))
            let first = Int(m.2)!, last = m.3.map { Int($0)! } ?? first
            try #require(1 <= first && first <= last && last <= paragraphs.count, "seed \(seed): \(block.text)")
            let quote = try #require(i + 1 < blocks.count && blocks[i + 1].kind == .text ? blocks[i + 1].text : nil)
            let text = paragraphs[(first - 1)...(last - 1)].map(\.text).joined(separator: " ")
            #expect(text.contains(quote), "seed \(seed): “\(quote)” is not in \(block.text): \(text)")
            // Its first word is in the first paragraph named, its last in the last.
            #expect(paragraphs[first - 1].text.contains(quote.prefix { $0 != " " }), "seed \(seed): \(block.text) for “\(quote)”")
            #expect(paragraphs[last - 1].text.contains(quote.split(separator: " ").last ?? ""), "seed \(seed): \(block.text) for “\(quote)”")
        }
    }

    /// Under each code's heading, its passages, by interview and in their order, as `passages(coded:)` has them.
    static func checkFiling(_ blocks: [Export.Block], in project: Project, seed: Int) {
        var filed: [UUID: [String]] = [:]
        var code: UUID?
        for block in blocks {
            switch block.kind {
            case .heading:
                let name = block.text.split(separator: " ", maxSplits: 1).last.map(String.init)
                code = project.codes.first { $0.name == name }?.id
            case .text:
                if let code { filed[code, default: []].append(block.text) }
            default: break
            }
        }
        for c in project.codes {
            let expected = project.passages(coded: c.id, subcodes: false).flatMap { interview, passage in
                project.transcripts[interview]!.quotes(of: [passage]).map(\.text).filter { !$0.isEmpty }
            }
            #expect(filed[c.id, default: []] == expected, "seed \(seed): the passages under “\(c.name)”")
        }
    }

    /// The fixture's two interviews coded at random with nested codes, notes, facts, summaries and case summaries, some
    /// left empty, after a correction emptied a paragraph of the first.
    static func coded(using r: inout Seeded) throws -> Project {
        var project = try Fixture.beforeCoding.project()
        var parent: UUID?
        for name in codeNames {
            let code = Code(name: name, parent: r.chance(0.5) ? parent : nil, definition: r.pick(["", "Was gemeint ist", " "])!)
            try project.apply(.newCode(code))
            parent = r.chance(0.5) ? code.id : parent
        }
        for name in ["Gruppe", "Alter"] { try project.apply(.newFact(Fact(name: name))) }
        func change(_ change: Change, in id: UUID) throws {
            try project.check(change)
            var state = try #require(project.state(of: id))
            try state.apply(change)
            project.interviews[project.interviews.firstIndex { $0.id == id }!] = state.interview
            project.transcripts[id] = state.transcript
        }
        let first = project.interviews[0].id
        let emptied = try #require(project.transcripts[first]?.paragraphs[1])
        try change(.text([.init(words: emptied.words, text: "")]), in: first)
        try #require(Export.paragraphs(of: project.transcripts[first]!, rules: nil).count == project.transcripts[first]!.paragraphs.count - 1)
        for interview in project.interviews {
            let words = try #require(project.transcripts[interview.id]).words.count
            for _ in 0..<8 {
                let lower = Int.random(in: 0..<words, using: &r)
                let range = lower..<min(words, lower + Int.random(in: 1...40, using: &r))
                let codes = project.codes.map(\.id).filter { _ in r.chance(0.4) }
                guard !codes.isEmpty, project.transcripts[interview.id]?.passage(at: range) == nil else { continue }
                try change(.passage(old: nil, new: .init(words: range, codes: codes, note: r.pick([nil, "Wichtig", " "])!)), in: interview.id)
            }
            for fact in project.facts where r.chance(0.5) { try change(.fact(fact.id, r.pick(["A", "34", ""])!), in: interview.id) }
            for code in project.subcodes(of: nil) where r.chance(0.6) {
                try change(.summary(code.id, r.pick(["Belastet", "", "  ", "Zwei\nZeilen"])!), in: interview.id)
            }
            if r.chance(0.5) { try change(.caseSummary(r.pick(["Fall", " "])!), in: interview.id) }
        }
        try #require(project.interviews.contains { project.transcripts[$0.id]?.passages.isEmpty == false })
        if let passage = r.pick(project.transcripts[first]!.passages), let code = passage.codes.first {
            try project.apply(.example(code, PassageRef(interview: first, passage: passage.id)))
        }
        return project
    }
}
