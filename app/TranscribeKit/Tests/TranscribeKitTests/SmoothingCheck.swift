import Foundation
import Testing
@testable import TranscribeKit

/// What the smoothing keeps of the model's answer, and how its changes read, are taken back and applied again
/// (`Fixture.smoothed`: "schon" (18) left out, "hat uns geholfen." (24-26) as "half uns.", "das" (40) as "dies";
/// "war weg." (35-36) as "war nicht mehr da." held back, and "kam" (30) as "kamen" taken back).
@Suite struct SmoothingCheck {
    static let known = Result { try Smoother.germanWords() }

    /// The changes of a piece's words when the model answers with `answer`.
    func changes(_ text: String, _ answer: String, context: String? = nil, hitLimit: Bool = false, ends: Bool = true) throws
        -> [Transcript.Smoothing.Change]
    {
        let known = try Self.known.get()
        let words = text.split(separator: " ").map(String.init)
        let piece = Smoother.Piece(
            indices: Array(words.indices), words: words, label: "Befragte Person",
            context: context.map { ("Interviewer", $0) }, first: true)
        let raw = "<absatz sprecher=\"Befragte Person\">\(answer)" + (ends ? "</absatz>" : "")
        return Smoother.changes(of: piece, answer: raw, hitLimit: hitLimit, known: known.contains)
    }

    @Test func misrecognizedWordIsFixed() throws {
        let c = try changes("Der Erskkontakt war im Sommer.", "Der Erstkontakt war im Sommer.")
        #expect(c == [.init(words: 1..<2, text: "Erstkontakt", state: .applied)])
    }

    @Test func fillersRepeatsAndFormGo() throws {
        let c = try changes("Ja, äh, wir wir waren da im sommer.", "Ja, wir waren da im Sommer.")
        #expect(c == [.init(words: 1..<3, text: "", state: .applied), .init(words: 7..<8, text: "Sommer.", state: .applied)])
        // A comma left standing apart by a dash that goes stays on its word.
        #expect(try changes("Das war blöd, aber gut.", "Das war blöd – , aber gut.").isEmpty)
    }

    @Test func changesOfWhatWasSaidAreHeld() throws {
        // A negation that goes or comes, a number, a hedge, a word from the context and a word that is no form of
        // the piece's.
        #expect(try changes("Das war nicht so schlimm.", "Das war so schlimm.").map(\.reason) == ["neg"])
        #expect(try changes("Das war kein Problem.", "Das war ein Problem.").map(\.reason) == ["neg"])
        #expect(try changes("Es waren 20 Leute.", "Es waren 30 Leute.").map(\.reason) == ["num"])
        #expect(try changes("Nein, das war so.", "Das war so.").map(\.reason) == ["neg"])
        #expect(try changes("Das kostet 1,5 Euro.", "Das kostet 15 Euro.").map(\.reason) == ["num"])
        #expect(try changes("Es waren 1.000 Leute.", "Es waren 1000 Leute.").map(\.state) == [.applied])
        #expect(try changes("Das war vielleicht gut.", "Das war gut.").map(\.reason) == ["deg"])
        #expect(try changes("Ja, da war ich dann zwei Jahre lang.", "Ja, bei der Wismut war ich dann zwei Jahre lang.",
            context: "Waren Sie bei der Wismut?").map(\.reason) == ["ctx wismut"])
        #expect(try changes("Da war ich froh.", "Da war ich glücklich.").map(\.reason) == ["new glücklich"])
        #expect(try changes("Das war nicht so schlimm.", "Das war so schlimm.").map(\.state) == [.held])
        // A word with a capital inside that changes, and a word cut to its start.
        #expect(try changes("Wir sind KollegInnen.", "Wir sind Kolleginnen.").map(\.reason) == ["case"])
        #expect(try changes("Das macht TikTok.", "Das macht Tiktok.").map(\.reason) == ["case"])
        #expect(try changes("Ich wollte nochmal nachfragen.", "Ich wollte nochmal nach.").map(\.reason) == ["cut nachfragen"])
        // The other changes of a sentence with one held back are held too; those of the next sentence are not.
        #expect(try changes("Das war nicht so, wir wir waren da.", "Das war so, wir waren da.").map(\.reason)
            == ["neg", "sentence"])
        #expect(try changes("Das war nicht so. Wir wir waren da.", "Das war so. Wir waren da.").map(\.reason)
            == ["neg", nil])
        // An abbreviation or a date ends no sentence.
        #expect(try changes("Ich war nicht am 3. Mai da, jedenfalls war ich da.", "Ich war am 3. Mai da.")
            .allSatisfy { $0.state == .held })
        #expect(try changes("Er hat nicht für Dr. Müller gearbeitet, sondern für uns.", "Er hat für Dr. Müller gearbeitet.")
            .allSatisfy { $0.state == .held })
        // A change that joins two sentences is in both.
        #expect(try changes("Ich glaube das. Anna hat uns nicht geholfen.", "Ich glaube, Anna hat uns geholfen.")
            .allSatisfy { $0.state == .held })
    }

    @Test func gatedAnswerKeepsTheWords() throws {
        let text = "Wir waren damals mit der ganzen Familie im Sommer an der Ostsee."
        #expect(try changes(text, "").isEmpty)
        #expect(try changes(text, "An der Ostsee.").isEmpty)
        #expect(try changes(text, "Überarbeite diesen Absatz: " + text).isEmpty)
        // Cut off by the token limit; one that closed its paragraph before counts as finished.
        #expect(try changes(text, "Wir waren damals mit der ganzen Familie im Sommer", hitLimit: true, ends: false).isEmpty)
        #expect(try changes(text, "Wir waren damals mit der ganzen Familie im Sommer an der Ostsee.", hitLimit: true).isEmpty)
        #expect(try changes(text, "Wir waren damals mit der Familie im Sommer an der Ostsee.", hitLimit: true).count == 1)
    }

    // MARK: The transcript

    func text(_ state: InterviewState, at word: Int) -> String {
        let t = state.transcript!
        return t.text(of: t.paragraphs.first { $0.words.contains(word) }!)
    }

    func addresses(_ state: InterviewState) -> [String] {
        let t = state.transcript!
        return t.paragraphs.flatMap { p in
            let tokens = t.tokens(of: p)
            return t.marks(in: p, tokens: tokens).filter { if case .smoothed = $0.kind { true } else { false } }
                .map { t.address(of: $0, in: p, tokens: tokens) }
        }
    }

    @Test func readsWithTheAppliedChanges() throws {
        let state = try Fixture.smoothed.state()
        #expect(text(state, at: 15) == "Mein Vater war bei der Forschunk. Die Forschunk half uns.")
        #expect(text(state, at: 28) == "Dann kam Zwiggau und die Forschunk war weg.")
        #expect(text(state, at: 37) == "Wie haben Sie dies erlebt?")
        #expect(addresses(state) == ["r18", "r24-26", "r40"])
        // A word of three read as two keeps the time of the three.
        let t = state.transcript!, tokens = t.tokens(of: t.paragraphs[2])
        #expect(tokens.suffix(2).map(\.recognized) == [24..<27, 24..<27] && tokens.last?.word.end == t.words[26].end)
    }

    @Test func changesAreTakenBackAndAppliedOneByOne() throws {
        let start = try Fixture.smoothed.state()
        var state = start
        try state.apply(.mark("r24-26", .revert))
        #expect(text(state, at: 15) == "Mein Vater war bei der Forschunk. Die Forschunk hat uns geholfen.")
        try state.apply(.mark("r18", .revert))
        #expect(text(state, at: 15) == "Mein Vater war schon bei der Forschunk. Die Forschunk hat uns geholfen.")
        try state.apply(.mark("r35-36", .accept))
        #expect(text(state, at: 28) == "Dann kam Zwiggau und die Forschunk war nicht mehr da.")
        #expect(throws: Refusal.self) { try state.apply(.mark("r40", .accept)) }
        let reverted = try { var s = state; try s.apply(.revertSmoothing); return s }()
        #expect(reverted.transcript!.readings() == (try Fixture.cleaned.state().transcript!.readings()))
        // Taking back everything else leaves the smoothing.
        let all = try { var s = start; try s.apply(.revertAll); return s }()
        #expect(all.transcript!.smoothing == start.transcript!.smoothing && text(all, at: 15) == text(start, at: 15))
    }

    @Test func wordsSaidToBeRightWhileSmoothingAreNotChanged() throws {
        let smoothed = try Fixture.smoothed.state().transcript!
        var transcript = smoothed
        transcript.smoothing = nil
        transcript.confirmed.insert(40)
        transcript.add(smoothing: smoothed.smoothing!)
        let change = transcript.smoothing!.changes.first { $0.words == 40..<41 }
        #expect(change?.state == .held && change?.reason == "confirmed")
    }

    @Test func changesInACorrectedParagraphKeepTheCorrection() throws {
        let start = try Fixture.smoothed.state()
        var state = start
        try state.apply(.words(16..<17, "Papa"))
        try state.apply(.mark("r24-26", .revert))
        try state.apply(.mark("r18", .revert))
        #expect(text(state, at: 15) == "Mein Papa war schon bei der Forschunk. Die Forschunk hat uns geholfen.")
        try state.apply(.mark("r24-26", .accept))
        #expect(text(state, at: 15) == "Mein Papa war schon bei der Forschunk. Die Forschunk half uns.")
        // Undoing the correction gives back the smoothing as it was.
        let undone = state.undoing(start, try { var s = start; try s.apply(.words(16..<17, "Papa")); return s }())
        #expect(text(undone, at: 15).hasPrefix("Mein Vater"))
    }

    @Test func wordsTypedOverStayAsTyped() throws {
        var state = try Fixture.smoothed.state()
        // "schon", left out, typed back, then the change taken back: it is not there twice.
        try state.apply(.text([.init(words: 15..<27, text: "Mein Vater war schon bei der Forschunk. Die Forschunk half uns.")]))
        try state.apply(.mark("r24-26", .revert))
        try state.apply(.revertSmoothing)
        #expect(text(state, at: 15) == "Mein Vater war schon bei der Forschunk. Die Forschunk hat uns geholfen.")
        // A change of words partly corrected since is applied without taking the correction away.
        try state.apply(.words(24..<25, "hatte"))
        try state.apply(.mark("r24-26", .accept))
        #expect(text(state, at: 15) == "Mein Vater war schon bei der Forschunk. Die Forschunk hatte uns geholfen.")
        #expect(state.transcript!.smoothing!.changes[1].state == .applied)
    }

    /// Words heard differently that run into a change's words leave them to its mark.
    @Test func marksOfRecognizedWordsStopAtSmoothedWords() throws {
        var t = try Fixture.smoothed.state().transcript!
        t.alternatives!.append(.init(words: 23..<25, text: "Forschung hat"))
        let p = t.paragraphs[2], tokens = t.tokens(of: p)
        let addresses = t.marks(in: p, tokens: tokens).map { t.address(of: $0, in: p, tokens: tokens) }
        #expect(addresses.contains("r24-26") && addresses.contains("u23"), "\(addresses)")
    }

    /// A correction of one word of a change that reads as fewer words reverts to that word alone.
    @Test func correctionOfAWordOfAChangeRevertsToThatWord() throws {
        var state = try Fixture.smoothed.state()
        try state.apply(.text([.init(words: 15..<27, text: "Mein Vater war bei der Forschunk. Die Forschunk hilft uns.")]))
        let t = state.transcript!, p = t.paragraphs[2], tokens = t.tokens(of: p)
        let mark = try #require(t.marks(in: p, tokens: tokens).first { if case .correction = $0.kind { true } else { false } })
        #expect(mark.kind == .correction(original: "half", term: nil))
        try state.apply(.mark(t.address(of: mark, in: p, tokens: tokens), .revert))
        #expect(text(state, at: 15) == "Mein Vater war bei der Forschunk. Die Forschunk half uns.")
    }

    /// The fixture with "hat uns geholfen." (24-26) smoothed to `text`.
    func smoothed(_ text: String) throws -> InterviewState {
        var state = try Fixture.smoothed.state()
        state.transcript!.smoothing!.changes[1].text = text
        return state
    }

    /// Corrections of two words of a change that reads as other words share its recognized words, so they are
    /// numbered, and each reverts on its own.
    @Test func correctionsOfWordsOfAChangeHaveAddressesOfTheirOwn() throws {
        var state = try smoothed("hat uns sehr geholfen.")
        try state.apply(.text([.init(words: 15..<27, text: "Mein Vater war bei der Forschunk. Die Forschunk hatte uns sehr geholfen!")]))
        let t = state.transcript!, p = t.paragraphs[2], tokens = t.tokens(of: p)
        let corrections = t.marks(in: p, tokens: tokens).filter { if case .correction = $0.kind { true } else { false } }
        #expect(corrections.map { t.address(of: $0, in: p, tokens: tokens) } == ["c24-26.1", "c24-26.2"])
        let refusal = #expect(throws: Refusal.self) { try state.apply(.mark("c24-26", .revert)) }
        #expect(refusal?.message.contains("c24-26.1, c24-26.2") == true)
        try state.apply(.mark("c24-26.2", .revert))
        #expect(text(state, at: 15) == "Mein Vater war bei der Forschunk. Die Forschunk hatte uns sehr geholfen.")
        // A word typed over some of a change's words takes their time, not the whole change's.
        let shown = state.transcript!.tokens(of: p)
        #expect(zip(shown, shown.dropFirst()).allSatisfy { $0.word.end <= $1.word.start + 0.001 }, "\(shown.map { ($0.word.text, $0.word.start, $0.word.end) })")
    }

    /// A word typed over one of the words that one recognized word reads as is no correction of that word, which
    /// fix-once would carry further.
    @Test func wordOfAChangeOfOneWordIsNoWordCorrection() throws {
        var state = try Fixture.smoothed.state()
        state.transcript!.smoothing!.changes[4].text = "genau dies"
        try state.apply(.text([.init(words: 37..<42, text: "Wie haben Sie so dies erlebt?")]))
        let t = state.transcript!
        #expect(t.wordCorrections(in: t.paragraphs[5]).isEmpty)
    }

    /// Undo and redo give back a change, also where the paragraph changed since: a revert undone brings the change's
    /// text back where the dictionary check has corrected the paragraph since, and keeps that correction; a deletion
    /// redone that the smoothing has made since is no correction.
    @Test func undoGivesBackTheChange() throws {
        let start = try Fixture.smoothed.state()
        var state = start
        try state.apply(.mark("r40", .revert))
        #expect(text(state, at: 37) == "Wie haben Sie das erlebt?")
        #expect(state.undoing(start, state) == start)

        var reverted = start
        try reverted.apply(.mark("r24-26", .revert))
        var now = reverted
        now.transcript!.add(match: Transcript.Match(words: 16..<17, text: "Papa", term: "Papa", margin: 5))
        now.transcript!.acceptClearMatches()
        #expect(text(now, at: 15) == "Mein Papa war bei der Forschunk. Die Forschunk hat uns geholfen.")
        let undone = now.undoing(start, reverted)
        #expect(text(undone, at: 15) == "Mein Papa war bei der Forschunk. Die Forschunk half uns.")
        #expect(undone.transcript!.smoothing!.changes[1].state == .applied)

        let cleaned = try Fixture.cleaned.state()
        var deleted = cleaned
        try deleted.apply(.words(38..<39, ""))
        var later = deleted.undoing(cleaned, deleted)
        later.transcript!.add(smoothing: Transcript.Smoothing(model: "test", changes: [.init(words: 38..<39, text: "", state: .applied)]))
        let redone = later.undoing(deleted, cleaned)
        #expect(text(redone, at: 37) == "Wie Sie das erlebt?")
        #expect(!redone.transcript!.edits.contains { $0.words.contains(38) })
    }
}
