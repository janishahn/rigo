import Foundation
import Testing
import TranscribeKit

/// How the command line reads the places agents give it (`transcribe transcript edit`, `speaker`, `laugh`), on the
/// current fixture; the command line turns usage errors into exit code 2 and places not found into 3.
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
}
