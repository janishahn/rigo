import Foundation
import Testing
import TranscribeKit

/// How the command line reads the places agents give it (`rigo edit`, `speaker`, `laugh`, `code`, `fact`), on the
/// current fixture, and what it reports of passages and the guide (`rigo passage list`, `guide show`); the command
/// line turns usage errors into exit code 2 and places not found into 3.
@Suite struct CommandLinePlaces {
    let t: Transcript

    init() throws { t = try Fixture.interview.state().transcript! }

    func failure(_ body: () throws -> Void) -> Transcript.PlaceError? {
        do { try body() } catch { return error as? Transcript.PlaceError }
        return nil
    }

    @Test func wordsAndParagraphs() throws {
        #expect(try t.words(at: "p0-9") == (0..<10, true))
        #expect(try t.words(at: "p15") == (15..<27, true))
        #expect(try t.words(at: "p27-27") == (27..<28, true))
        #expect(try t.words(at: "w24") == (24..<25, false))
        #expect(try t.words(at: "w24-26") == (24..<27, false))
        #expect(try t.words(at: "w48") == (48..<49, false))
        #expect(try t.words(at: "w20-30") == (20..<31, false))
    }

    @Test(arguments: ["p1", "p1-9", "p0-8", "p0-12", "w49", "w40-49"])
    func placeNotThere(_ place: String) {
        #expect(failure { _ = try t.words(at: place) }?.kind == .notFound)
    }

    @Test(arguments: ["", "p", "w", "x3", "p0-9-3", "w26-24", "w-1", "p-1", "w2.5", "P0", "w 2", "l15.9"])
    func notAPlace(_ place: String) {
        #expect(failure { _ = try t.words(at: place) }?.kind == .usage)
    }

    @Test func messagesSayWhatThereIs() {
        #expect(failure { _ = try t.words(at: "w49") }?.message == "There are no words w49: the transcript has w0 to w48.")
        #expect(failure { _ = try t.words(at: "p0-8") }?.message.contains("is p0-9 now") == true)
    }

    @Test func speakers() throws {
        #expect(try t.speaker(named: "1") == 0)
        #expect(try t.speaker(named: "anna") == 0)
        #expect(try t.speaker(named: Transcript.defaultName(of: 1)) == 1)
        #expect(try t.speaker(named: "new", new: true) == 2)
        for name in ["0", "3", "new", "Bernd", ""] {
            #expect(failure { _ = try t.speaker(named: name) }?.kind == .usage, "\(name)")
        }
        #expect(failure { _ = try t.speaker(named: "Bernd") }?.message.contains("1 (Anna)") == true)
    }

    @Test func laughs() throws {
        #expect(try t.laugh(at: "l26.9") == t.laughs![2])
        #expect(try t.laugh(at: "l15.9-1") == t.laughs![0])
        for address in ["l15.9", "l15.9-3", "l1.0", "l26.90", "26.9", ""] {
            #expect(failure { _ = try t.laugh(at: address) }?.kind == .notFound, "\(address)")
        }
    }

    /// Text copied from a paragraph as it reads holds its laughter tags; written back, each would stand twice.
    @Test func laughterTagsInWrittenText() throws {
        #expect(t.laughterTag(in: "die Forschung (lacht)", at: 21..<23) == "(lacht)")
        #expect(t.laughterTag(in: "die Forschung", at: 21..<23) == nil)
        #expect(t.laughterTag(in: "(Lachen)", at: 0..<1) == nil)
        // A paragraph whose text has the words itself keeps them.
        var state = try Fixture.interview.state()
        try state.apply(.text([.init(words: 15..<27, text: "Mein Vater (lacht) war schon bei der Forschung.")]))
        #expect(state.transcript!.laughterTag(in: "(lacht)", at: 15..<27) == nil)
    }

    @Test func codesAndFacts() throws {
        var project = try Fixture.beforeCoding.project()
        let work = Code(name: "Arbeit"), place = Code(name: "Ort", parent: work.id), home = Code(name: "Ort")
        for code in [work, place, home] { try project.apply(.newCode(code)) }
        try project.apply(.newFact(Fact(name: "Gruppe")))
        #expect(try project.code(named: "arbeit").id == work.id)
        #expect(try project.code(named: "Arbeit > Ort").id == place.id)
        #expect(try project.code(named: "arbeit>ort").id == place.id)
        #expect(try project.code(named: String(home.id.uuidString.prefix(8))).id == home.id)
        #expect(failure { _ = try project.code(named: "Ort") }?.kind == .usage)
        #expect(failure { _ = try project.code(named: "Familie") }?.kind == .notFound)
        #expect(failure { _ = try project.code(named: "Arbeit > Familie") }?.kind == .notFound)
        #expect(try project.fact(named: "gruppe").name == "Gruppe")
        #expect(failure { _ = try project.fact(named: "Alter") }?.kind == .notFound)
        // The margin tells codes with the same name apart by their parent.
        #expect(project.label(of: place.id) == "Ort · Arbeit" && project.label(of: home.id) == "Ort" && project.label(of: work.id) == "Arbeit")
    }

    /// A passage reads as the transcript does: a paragraph's words read as the paragraph, with its laughter.
    @Test func passagesReadAsTheTranscript() throws {
        let paragraphs = t.paragraphs, readings = t.readings()
        let quotes = t.quotes(of: paragraphs.map { Transcript.Passage(words: $0.words, codes: []) })
        for (p, quote) in quotes.enumerated() where !readings[p].hasPrefix("(") {
            #expect(quote.text == readings[p] && quote.parts.map(\.paragraph) == [p])
        }
        let part = try #require(t.quotes(of: [Transcript.Passage(words: 15..<18, codes: [])]).first)
        #expect(part.text == "Mein Vater war" && part.start == t.words[15].start && part.end == t.words[17].end)
        // Over two paragraphs, a part of each.
        #expect(t.quotes(of: [Transcript.Passage(words: 8..<12, codes: [])]).first?.parts.map(\.paragraph) == [0, 1])
    }

    /// Where `rigo guide show` and the Questions pop-up say each question of the guide is asked.
    @Test func guideQuestionsAsked() throws {
        let guide = GuideQuestion.questions(in: """
            1 Wie sind Sie zur Wismut gekommen?

            2. Wie haben Sie das erlebt?
            2.1) Was haben Sie nach der Wende gemacht?
              Wie alt sind Sie?
            """)
        #expect(guide.map(\.number) == ["1", "2", "2.1", ""])
        #expect(guide.map(\.text) == [
            "Wie sind Sie zur Wismut gekommen?", "Wie haben Sie das erlebt?", "Was haben Sie nach der Wende gemacht?", "Wie alt sind Sie?",
        ])
        var state = try Fixture.interview.state()
        // While nobody interviews, no question is found.
        #expect(state.transcript!.asked(guide).allSatisfy { $0 == nil })
        try state.apply(.speaker(0, name: nil, color: nil, interviewer: true))
        let asked = state.transcript!.asked(guide)
        // "Wis mut" is one of the question's two words.
        #expect(asked.map { $0?.words } == [nil, 37..<42, nil, nil])
        #expect(asked[1]?.time == state.transcript!.words[37].start)
        try state.apply(.mark("s6-7", .accept))
        #expect(state.transcript!.asked(guide).map { $0?.words } == [0..<10, 37..<42, nil, nil])
    }
}
