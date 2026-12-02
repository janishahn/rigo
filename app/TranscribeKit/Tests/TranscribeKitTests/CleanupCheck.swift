import Testing
@testable import TranscribeKit

/// What the cleanup does with the tagger's probabilities: likely words go unless they change what is said, and the
/// words after them take a sentence's capital and end.
@Suite struct CleanupCheck {
    /// The paragraph as the cleanup leaves it when the tagger is sure about the words at `gone` and leaves the
    /// others.
    func cleaned(_ text: String, gone: Set<Int>, kept: Set<Int> = []) -> String {
        let words = text.split(separator: " ").map(String.init)
        let out = Cleanup.cleaned(words, probabilities: words.indices.map { gone.contains($0) ? 0.99 : 0.01 }) {
            kept.contains($0)
        }
        return words.indices.map { out[$0] ?? words[$0] }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    @Test func likelyWordsGo() {
        #expect(cleaned("Ja, äh, das war, das war 1970.", gone: [1, 2, 3]) == "Ja, das war 1970.")
        let words = ["Das", "war", "eigentlich", "gut."]
        #expect(Cleanup.cleaned(words, probabilities: [0, 0, Cleanup.threshold, 0]) { _ in false }.isEmpty)
    }

    @Test func negationsNumbersAndNounsStay() {
        #expect(cleaned("Das ist nicht gut.", gone: [2]) == "Das ist nicht gut.")
        #expect(cleaned("Das war keine gute Idee.", gone: [2]) == "Das war keine gute Idee.")
        #expect(cleaned("Es waren 20 Leute.", gone: [2]) == "Es waren 20 Leute.")
        #expect(cleaned("Wir waren in Gera.", gone: [3]) == "Wir waren in Gera.")
        // A capital at a sentence's start is no noun.
        #expect(cleaned("Ähm, wir waren da.", gone: [0]) == "Wir waren da.")
    }

    @Test func modalsGoOnlyNextToSagen() {
        #expect(cleaned("Wir müssen gehen.", gone: [1]) == "Wir müssen gehen.")
        #expect(cleaned("Das war gut, muss ich sagen.", gone: [3, 4, 5]) == "Das war gut.")
        #expect(cleaned("Ich muss das Haus heute sagen.", gone: [1]) == "Ich muss das Haus heute sagen.")
        // The modal stays where "sagen" does.
        #expect(cleaned("Ich muss das Haus sagen.", gone: [1]) == "Ich muss das Haus sagen.")
        #expect(cleaned("Weil man muss natürlich eins sagen, ein", gone: [2, 4]) == "Weil man muss natürlich sagen, ein")
    }

    @Test func pronounsGoOnlyWithTheWordAfter() {
        #expect(cleaned("Das war gut. Ich meine, es war viel.", gone: [3]) == "Das war gut. Ich meine, es war viel.")
        #expect(cleaned("Ja, ich ich meine, es war viel.", gone: [1]) == "Ja, ich meine, es war viel.")
        #expect(cleaned("Das war gut, ich muss sagen.", gone: [3, 4, 5]) == "Das war gut.")
        #expect(cleaned("Dann hat er es verstanden.", gone: [2, 3]) == "Dann hat er es verstanden.")
    }

    @Test func setPhrasesGoWholeOrNotAtAll() {
        #expect(cleaned("Das heißt, ich bin auch hier.", gone: [1]) == "Das heißt, ich bin auch hier.")
        #expect(cleaned("Mehr Geld oder was weiß ich was.", gone: [4, 5]) == "Mehr Geld oder was weiß ich was.")
        #expect(cleaned("Ja, wie gesagt, wir treffen uns.", gone: [1, 2]) == "Ja, wir treffen uns.")
    }

    @Test func commasBeforeSubordinateClausesMove() {
        #expect(cleaned("Das Problem ist einfach, dass es fehlt.", gone: [3]) == "Das Problem ist, dass es fehlt.")
        #expect(cleaned("Ich frage äh, ja wo sie wohnt.", gone: [2, 3]) == "Ich frage, wo sie wohnt.")
        // Not after the start of a clause, and not before a main clause.
        #expect(cleaned("Und ja, dass es fehlt.", gone: [1]) == "Und dass es fehlt.")
        #expect(cleaned("Oder was ist denn das, was hat sie", gone: [2, 3, 4]) == "Oder was was hat sie")
        #expect(cleaned("Das war einfach, es fehlt.", gone: [2]) == "Das war es fehlt.")
        // A sentence's end among the words that go stays, rather than a comma.
        #expect(cleaned("Das stimmt ja. Äh, wenn ich mich irre", gone: [2, 3]) == "Das stimmt. Wenn ich mich irre")
    }

    @Test func capitalsAndSentenceEndsMove() {
        #expect(cleaned("äh und dann kam er.", gone: [0]) == "Und dann kam er.")
        #expect(cleaned("Das war schön. Also, ich war da.", gone: [3]) == "Das war schön. Ich war da.")
        #expect(cleaned("Das war gut, sag ich mal. Und dann", gone: [3, 4, 5]) == "Das war gut. Und dann")
        // Words that stay keep their form where nothing went before them.
        #expect(cleaned("Das war gut. und dann", gone: []) == "Das war gut. und dann")
    }

    @Test func endsThatWouldMoveAsQuestionOrOntoUnfinishedWordStayOnTheirWords() {
        // A tag's "?" does not make the sentence before it a question.
        #expect(cleaned("Das war ein langer Tag, ne? Dann", gone: [5]) == "Das war ein langer Tag, ne? Dann")
        #expect(cleaned("Es hat nicht geklappt, weil halt. Und", gone: [5]) == "Es hat nicht geklappt, weil halt. Und")
        #expect(cleaned("Wir reden über Preise und so weiter.", gone: [5, 6]) == "Wir reden über Preise und so weiter.")
    }

    @Test func keptWordsAndParagraphsStay() {
        #expect(cleaned("Ähm.", gone: [0]) == "Ähm.")
        #expect(cleaned("Ja, äh, gut.", gone: [1], kept: [1]) == "Ja, äh, gut.")
    }

    @Test func uncertainWordsStayWithoutSecondOpinion() throws {
        var t = try Fixture.interview.state().transcript!
        t.alternatives = nil
        t.words[5].confidence = 0.1
        #expect(Cleanup.kept(in: t).contains(5))
    }

    @Test func longParagraphsAreCutBetweenSentences() {
        // Twelve sentences of five words of five tokens: 300 tokens.
        let words = (0..<60).map { $0 % 5 == 4 ? "Satz." : "Wort" }
        let tokens = words.map { _ in [Int32](repeating: 1, count: 5) }
        let stretches = Cleanup.stretches(words, tokens: tokens)
        #expect(stretches.map(\.lowerBound) == [0, 35])
        #expect(stretches.last?.upperBound == 60)
        // A sentence longer than the model reads is cut between words.
        let long = Cleanup.stretches(Array(repeating: "Wort", count: 60), tokens: tokens)
        #expect(long.map(\.count) == [39, 21])
        // Cut at a sentence's end, the rest may still be too long.
        let rest = ["Ja."] + Array(repeating: "und", count: 196) + ["Schifffahrt."]
        let restTokens = [[Int32](repeating: 1, count: 2)] + Array(repeating: [1], count: 196) + [[Int32](repeating: 1, count: 5)]
        #expect(Cleanup.stretches(rest, tokens: restTokens).map(\.count) == [1, 196, 1])
    }
}
