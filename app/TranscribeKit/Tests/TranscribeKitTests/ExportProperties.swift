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
