import AVFoundation
import CoreML
@testable import FluidAudio
import Foundation
import Testing
@testable import TranscribeKit

/// Bugs that were fixed, each as the example that showed it, on the current fixture (`Fixture.interview`): its
/// paragraphs are p0-9, p10-14, p15-26 (with two laughs at 15.9), p27-27, p28-36, p37-41 and p42-48.
@Suite struct FixedBugs {
    let start: InterviewState

    init() throws { start = try Fixture.interview.state() }

    func applying(_ changes: Change..., to state: InterviewState? = nil) throws -> InterviewState {
        var state = state ?? start
        for change in changes { try state.apply(change) }
        return state
    }

    func text(_ state: InterviewState, at word: Int) -> String {
        let t = state.transcript!
        return t.text(of: t.paragraphs.first { $0.words.contains(word) }!)
    }

    // MARK: 1aa639b

    @Test func predictionRecoversFromOneGenericFailure() async throws {
        var attempts = 0
        let value = try await MLModel.retryingGenericFailures(pauses: [.zero]) {
            attempts += 1
            if attempts == 1 { throw MLModelError(.generic) }
            return "prediction"
        }
        #expect(value == "prediction" && attempts == 2)
    }

    @Test(arguments: [NSError(domain: NSCocoaErrorDomain, code: MLModelError.Code.generic.rawValue),
                      MLModelError(.predictionCancelled) as NSError])
    func predictionStopsOnOtherErrors(_ failure: NSError) async {
        var attempts = 0
        await #expect(throws: failure) {
            try await MLModel.retryingGenericFailures(pauses: [.zero]) {
                attempts += 1
                throw failure
            }
        }
        #expect(attempts == 1)
    }

    @Test func predictionThrowsTheLastGenericFailure() async {
        var attempts = 0
        let last = MLModelError(.generic, userInfo: [NSLocalizedDescriptionKey: "Timed out again"])
        await #expect(throws: last) {
            try await MLModel.retryingGenericFailures(pauses: [.zero]) {
                attempts += 1
                throw attempts == 1 ? MLModelError(.generic) : last
            }
        }
        #expect(attempts == 2)
    }

    // MARK: Cleanup (`Fixture.cleaned`: "also" (11), "Ja." (27, a paragraph of its own) and "Und" (28) left out)

    @Test func correctionAfterWordsLeftOutIsOnlyOnTheWordItReplaces() throws {
        var state = try Fixture.cleaned.state()
        try state.apply(.text([.init(words: 10..<15, text: "Ja, dies war 1970.")]))
        let t = state.transcript!
        let changed = t.tokens(of: t.paragraphs[1]).filter(\.changed)
        #expect(changed.map(\.recognized) == [12..<13] && changed.first?.word.start == 6.0)
    }

    @Test func wordsLeftOutAtParagraphEdgeGoWithWordsGivenToSpeaker() throws {
        let state = try applying(.assign(29..<37, to: 0, paragraph: false), to: Fixture.cleaned.state())
        #expect(!state.transcript!.paragraphs.contains { $0.words == 28..<29 })
        #expect(text(state, at: 28) == "Ja. Dann kam Zwiggau und die Forschunk war weg. Wie haben Sie das erlebt?")
    }

    @Test func revertedCorrectionOfParagraphOfWordsLeftOutReadsAsBefore() throws {
        let corrected = try applying(.words(27..<28, "Jo."), to: Fixture.cleaned.state())
        let t = corrected.transcript!, p = t.paragraphs[3], tokens = t.tokens(of: p)
        let mark = try #require(t.marks(in: p, tokens: tokens).first)
        let reverted = try applying(.mark(t.address(of: mark, in: p, tokens: tokens), .revert), to: corrected)
        #expect(text(reverted, at: 27) == "Ja.")
    }

    @Test func wordLeftOutTypedBackIsItsRecognizedWord() throws {
        var state = try Fixture.cleaned.state()
        let t0 = state.transcript!
        var typed = t0.tokens(of: t0.paragraphs[1]).map(\.word.text)
        typed.insert(t0.words[11].text, at: 1)
        try state.apply(.text([.init(words: 10..<15, text: typed.joined(separator: " "))]))
        let t = state.transcript!, tokens = t.tokens(of: t.paragraphs[1])
        #expect(tokens.map(\.recognized) == (10..<15).map { $0..<$0 + 1 } && !tokens.contains(where: \.changed))
        #expect(tokens[1].word.start == t.words[11].start)
    }

    @Test func matchFoundLaterOnWordLeftOutCanBeAccepted() throws {
        var t = try Fixture.cleaned.state().transcript!
        t.add(match: Transcript.Match(words: 11..<12, text: "Alsdorf", term: "Alsdorf", margin: 10))
        t.acceptClearMatches()
        #expect(t.text(of: t.paragraphs[1]).contains("Alsdorf"))
    }

    @Test func paragraphOfWordsLeftOutDeletedByHandAndGivenToSpeakerLosesItsCorrection() throws {
        let state = try applying(
            .words(27..<28, ""), .assign(37..<42, to: 1, paragraph: true), .assign(27..<29, to: 0, paragraph: false),
            to: Fixture.cleaned.state())
        let t = state.transcript!
        #expect(t.edits.allSatisfy { edit in t.paragraphs.contains { $0.words == edit.words } })
        #expect(text(state, at: 27) == "Ja. Und")
    }

    @Test func wordDeletedByHandStaysWithItsSpeaker() throws {
        let deleted = try applying(.words(28..<29, ""))
        let assigned = try applying(.assign(29..<37, to: 0, paragraph: false), to: deleted)
        #expect(assigned.transcript!.speakers[28] == start.transcript!.speakers[28])
    }

    // MARK: f2cb0a2

    @Test func acceptedTermStaysWhenSpeakerChangeIsUndone() throws {
        let assigned = try applying(.assign(28..<31, to: 0, paragraph: false))
        let accepted = try applying(.mark("s31", .accept), to: assigned)
        let undone = accepted.undoing(start, assigned)
        #expect(undone.transcript!.paragraphs == start.transcript!.paragraphs)
        #expect(text(undone, at: 31) == "Und dann kam Zwickau und die Forschunk war weg.")
    }

    @Test func paragraphAddressThatNoLongerFitsIsRefused() throws {
        let t = try applying(.assign(21..<27, to: 0, paragraph: false)).transcript!
        let stale = #expect(throws: Transcript.PlaceError.self) { try t.words(at: "p15-26") }
        #expect(stale?.message == "The paragraph p15-26 is p15-20 now: words were given to another speaker. Read the transcript again.")
        #expect(try t.words(at: "p15").words == 15..<21)
        #expect(throws: Refusal.self) { try applying(.assign(21..<27, to: 0, paragraph: false), .text([.init(words: 15..<27, text: "x")])) }
    }

    @Test func deletedWordComesBackNextToAWordChangedSince() throws {
        let deleted = try applying(.words(29..<30, ""))
        #expect(text(deleted, at: 28) == "Und kam Zwiggau und die Forschunk war weg.")
        let changed = try applying(.words(30..<31, "ging"), to: deleted)
        #expect(text(changed.undoing(start, deleted), at: 28) == "Und dann ging Zwiggau und die Forschunk war weg.")
    }

    @Test func changedLaughKeepsItsPlace() throws {
        let laughs = start.transcript!.laughs!
        var changed = laughs[0]
        changed.speakers = [0]
        let t = try applying(.laugh(old: laughs[0], new: changed)).transcript!
        #expect(t.laughs! == [changed, laughs[1], laughs[2]])
        #expect(try t.laugh(at: "l15.9-1") == changed)
        #expect(try applying(.laugh(old: laughs[1], new: laughs[1])) == start)
    }

    @Test func nameTwoSpeakersShareIsRefused() throws {
        let t = try applying(.speaker(1, name: "anna", color: nil)).transcript!
        let shared = #expect(throws: Transcript.PlaceError.self) { try t.speaker(named: "Anna") }
        #expect(shared?.message == "Speakers 1 and 2 are both called “Anna”; give the number.")
        #expect(try t.speaker(named: "2") == 1)
    }

    @Test func speakerChangeCannotCutThroughWordsCorrectedTogether() throws {
        let joined = try applying(.words(6..<8, "Wismut"))
        #expect(throws: Refusal.self) { try applying(.assign(7..<9, to: 1, paragraph: false), to: joined) }
        #expect(try applying(.assign(6..<9, to: 1, paragraph: false), to: joined).transcript!.speakers[6..<9].allSatisfy { $0 == 1 })
    }

    @Test func undoingTermAddedWhileWaitingForgetsWhatWasFound() throws {
        let project = try Fixture.interview.project()
        let waiting = InterviewState(interview: project.interviews.first { project.transcripts[$0.id] == nil }!, transcript: nil)
        let added = try applying(.dictionary(add: ["Kombinat"], remove: []), to: waiting)
        // Transcribed since, with the term checked.
        var transcribed = added
        transcribed.transcript = start.transcript!
        transcribed.transcript!.matches.append(Transcript.Match(words: 30..<31, text: "Kombinat", term: "Kombinat", margin: -2))
        transcribed.transcript!.judgedTerms.append("Kombinat")
        let undone = transcribed.undoing(waiting, added)
        #expect(undone.interview.dictionary == waiting.interview.dictionary)
        #expect(undone.transcript! == start.transcript!)
    }

    // MARK: fd21f5f

    @Test func spacingStaysOnUndoAndSpeakerChange() throws {
        let typed = try applying(.text([.init(words: 28..<37, text: "Und  dann kam Zwiggau und die Forschunk war weg.")]))
        let changed = try applying(.words(32..<33, "oder"), to: typed)
        #expect(text(changed.undoing(typed, changed), at: 28) == "Und  dann kam Zwiggau und die Forschunk war weg.")
        let split = try applying(.assign(33..<37, to: 0, paragraph: false), to: typed)
        #expect(text(split, at: 28) == "Und  dann kam Zwiggau und")
    }

    @Test func paragraphSplitSinceItWasReadIsRefused() throws {
        let split = try applying(.assign(33..<37, to: 0, paragraph: false))
        #expect(throws: Refusal.self) { try applying(.assign(28..<37, to: 0, paragraph: true), to: split) }
    }

    @Test func laughsStartingTogetherGetNumberedAddresses() throws {
        let t = start.transcript!
        #expect(t.laughAddresses() == ["l15.9-1", "l15.9-2", "l26.9"])
        let bare = #expect(throws: Transcript.PlaceError.self) { try t.laugh(at: "l15.9") }
        #expect(bare?.message == "2 laughs start at l15.9 now: l15.9-1, l15.9-2. Give one of these.")
        #expect(try t.laugh(at: "l15.9-2") == t.laughs![1])
    }

    /// A save after one that failed writes the transcripts again, instead of keeping the files from before (fd21f5f);
    /// a file kept is not named again, which reads the folders that hold it (276a867).
    @Test func savingKeepsOnlyFilesOfTheLastSaveAndLeavesTheirNames() throws {
        final class Watched: FileWrapper {
            var named = false
            override var preferredFilename: String? {
                get { super.preferredFilename }
                set {
                    named = true
                    super.preferredFilename = newValue
                }
            }
        }
        let project = try Fixture.interview.project()
        let id = start.interview.id, name = "\(id.uuidString).transcript"
        let saved = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let file = Watched(regularFileWithContents: Data("{}".utf8))
        file.fileAttributes = [
            FileAttributeKey.modificationDate.rawValue: saved, FileAttributeKey.type.rawValue: FileAttributeType.typeRegular,
            FileAttributeKey.posixPermissions.rawValue: 0o644,
        ]
        file.named = false
        // Saved at `saved`, and not changed since: kept as it is.
        let kept = try Project.transcriptFiles(of: project, existing: [name: file], written: [id: (0, saved)], made: .now)
        #expect(kept.files[name] === file && !file.named)
        // A save after it made the file anew and failed: the file on disk is older than that one.
        let failed = try Project.transcriptFiles(of: project, existing: [name: file], written: [id: (0, saved + 1)], made: .now)
        #expect(failed.files[name] !== file)
        #expect(try JSONDecoder().decode(Transcript.self, from: failed.files[name]!.regularFileContents!) == start.transcript!)
    }

    // MARK: 4e66c98

    @Test func undoKeepsTheOrderOfLaughsStartingTogether() throws {
        let laughs = start.transcript!.laughs!
        let text = start.transcript!.text(of: start.transcript!.paragraphs[2])
        let added = Transcript.Laugh(start: 20, end: 20.5)
        let removed = try applying(.text([.init(words: 15..<27, text: text, removed: [laughs[0]], added: [added])]))
        let after = removed.transcript!.laughs!
        #expect(after.count == laughs.count && after.contains(added) && !after.contains(laughs[0]))
        #expect(removed.undoing(start, removed) == start)
        #expect(removed.undoing(start, removed).transcript!.laughAddresses() == ["l15.9-1", "l15.9-2", "l26.9"])
    }

    @Test func undoKeepsTheOrderOfEqualLaughsStartingTogether() throws {
        let laughs = start.transcript!.laughs!
        let three = try applying(.laugh(old: nil, new: laughs[0]))
        #expect(three.transcript!.laughs!.prefix(3) == [laughs[0], laughs[1], laughs[0]])
        let removed = try applying(.laugh(old: laughs[1], new: nil), to: three)
        #expect(removed.undoing(three, removed) == three)
    }

    // MARK: Differences across paragraphs

    @Test func differenceGoingOnInTheNextParagraphIsOneMarkInEach() throws {
        var state = start
        state.transcript!.alternatives!.append(.init(words: 14..<17, text: "1971. Meine Väter", margin: 5, misspelled: true))
        let t = state.transcript!
        let addresses = t.paragraphs.map { p in
            let tokens = t.tokens(of: p)
            return t.marks(in: p, tokens: tokens).map { t.address(of: $0, in: p, tokens: tokens) }
        }
        #expect(addresses[1].contains("u14") && addresses[2].contains("u15-16") && !addresses[2].contains("u15"))
        let confirmed = try applying(.mark("u15-16", .confirm), to: state)
        #expect(confirmed.transcript!.confirmed.isSuperset(of: 15..<17))
    }

    // MARK: Speakers by sentence

    @Test func sentenceKeepsItsSpeakerAndReplyAfterItsEndGetsItsOwn() {
        // Each word half a second, with the speaker model's probabilities of two speakers, 0.1 s behind the words.
        let said: [(String, Float)] = [
            ("Haben", 0.9), ("Sie", 0.9), ("das", 0.9), ("getragen?", 0.4), ("Ja.", 0.3), ("Und", 0.6), ("dann", 0.9),
        ]
        let words = said.enumerated().map {
            Transcript.Word(text: $1.0, start: Double($0) / 2, end: Double($0 + 1) / 2, confidence: 0.9, speaker: 0)
        }
        let probabilities = (0..<said.count * 50 + 10).flatMap { frame in
            let first = said[min(max((frame - 10) / 50, 0), said.count - 1)].1
            return [first, 1 - first]
        }
        #expect(Pipeline.speakers(of: words, probabilities: probabilities, speakers: 2) == [0, 0, 0, 0, 1, 0, 0])
        #expect(Pipeline.speakers(of: words, probabilities: [], speakers: 0) == Array(repeating: 0, count: said.count))
    }

    // MARK: Sentence ends at Parakeet's window ends

    @Test func sentenceEndWhereAWindowEndsGoesBeforeALowercaseWord() {
        var words = ["Ein", "Jahr", "Zeit.", "sich", "zu", "orientieren", "bzw.", "zu", "lernen."].enumerated().map {
            Transcript.Word(text: $1, start: Double($0), end: Double($0) + 0.8, confidence: 0.9, speaker: 0)
        }
        let text = { (ends: [Double], replaced: [Range<Double>]) in
            Pipeline.withoutWindowEnds(words, windowEnds: ends, outside: replaced).map(\.text).joined(separator: " ")
        }
        #expect(text([3, 7], []) == "Ein Jahr Zeit sich zu orientieren bzw. zu lernen.")
        words[2].text = "Zeit.)"
        #expect(text([3, 7], []).contains("Zeit) sich"))
        words[2].text = "Zeit."
        // Not where the window ends later, in a stretch Cohere replaced, or before another speaker.
        #expect(text([3.5], []).contains("Zeit."))
        #expect(text([3], [1.5..<3]).contains("Zeit."))
        words[3].speaker = 1
        #expect(text([3], []).contains("Zeit."))
    }

    // MARK: Cohere's loops

    @Test func cohereRunningInALoopKeepsOurWords() {
        let ours = ["Die", "Umschichtung", "der", "Betriebe."].enumerated().map {
            Transcript.Word(text: $1, start: Double($0), end: Double($0) + 1, confidence: 0.5, speaker: 0)
        }
        let heard = { (texts: [String]) in texts.map { (text: $0, probability: Float(0.9)) } }
        let loop = heard(["Die"] + Array(repeating: ["Umschichtung", "der"], count: 4).flatMap { $0 } + ["Betriebe."])
        #expect(Cohere.replacing(ours[...], with: loop, from: 0, to: 4) == ours)
        let other = Cohere.replacing(ours[...], with: heard(["Die", "Umschichtung", "des", "Betriebs."]), from: 0, to: 4)
        #expect(other.map(\.text) == ["Die", "Umschichtung", "des", "Betriebs."])
    }

    @Test func cohereWordBetweenOverlappingWordsStartsInOrder() {
        // Parakeet's words may overlap; a word Cohere adds between them started after the next one, which playback
        // then never reached.
        let ours = [("Das", 0.0, 1.2), ("war", 1.0, 2.0)].map {
            Transcript.Word(text: $0, start: $1, end: $2, confidence: 0.5, speaker: 0)
        }
        let merged = Cohere.merge(ours[...], [("Das", 0.9), ("also", 0.9), ("war", 0.9)], from: 0, to: 2)
        #expect(merged.map(\.text) == ["Das", "also", "war"] && merged[1].start <= merged[2].start)
    }

    // MARK: Cohere's stretch edges

    @Test func stretchCohereHeardAsASentenceKeepsOurFormAtItsEdges() {
        let texts = ["Ich", "glaube,", "das", "liegt", "vielleicht", "daran,", "dass", "wir", "warten."]
        let ours = texts.enumerated().map {
            Transcript.Word(text: $1, start: Double($0), end: Double($0) + 1, confidence: 0.5, speaker: 0)
        }
        let heard = { (texts: [String]) in texts.map { (text: $0, probability: Float(0.9)) } }
        let edged = { (theirs: [String]) in
            let merged = Cohere.merge(ours[2..<6], heard(theirs), from: 2, to: 6)
            let words = Array(ours[..<2]) + merged + ours[6...]
            let edged = Cohere.edges(words, replaced: [(2..<2 + merged.count, ours[2..<6])])
            return edged.map(\.text).joined(separator: " ")
        }
        #expect(edged(["Das", "liegt", "wohl", "daran."]) == "Ich glaube, das liegt wohl daran, dass wir warten.")
        // A last word only Cohere has loses its sentence's end before a lowercase word.
        #expect(edged(["Das", "liegt", "vielleicht", "daran", "halt."])
            == "Ich glaube, das liegt vielleicht daran halt dass wir warten.")
    }

    // MARK: Words Apple and Cohere leave out

    @Test func wordsAppleLeftOutDoNotSendAStretchToCohere() {
        let texts = "Ja, also das war damals schon so, dass wir uns jeden Tag getroffen haben.".split(separator: " ")
        let ours = texts.enumerated().map {
            Transcript.Word(text: String($1), start: Double($0), end: Double($0) + 1, confidence: 0.99, speaker: 0)
        }
        let heard = { (kept: [Int], texts: [String]) in
            zip(kept, texts).map { SecondOpinion.Word(text: $1, start: Double($0), end: Double($0) + 1, confidence: 0.9) }
        }
        let left = Array(3..<14)
        #expect(Cohere.unsure(ours, heard: heard(left, left.map { String(texts[$0]) })).isEmpty)
        let differently = ours.map(\.text).enumerated().map { $0 == 12 ? "betroffen" : $0 == 7 ? "das" : $1 }
        #expect(Cohere.unsure(ours, heard: heard(Array(0..<14), differently)) == [0..<14])
    }

    @Test func cohereLeavingOutATenthOfOurWordsKeepsThem() {
        let sentence = ["Haben", "Sie", "sich", "schon", "Gedanken", "gemacht?"]
        let ours = (sentence + sentence).enumerated().map {
            Transcript.Word(text: $1, start: Double($0), end: Double($0) + 1, confidence: 0.5, speaker: 0)
        }
        let heard = { (texts: [String]) in texts.map { (text: $0, probability: Float(0.9)) } }
        #expect(Cohere.replacing(ours[...], with: heard(sentence), from: 0, to: 12) == ours)
        let shorter = sentence.filter { $0 != "Sie" }
        #expect(Cohere.replacing(ours[...], with: heard(shorter + shorter), from: 0, to: 12) == ours)
        #expect(Cohere.replacing(ours[...], with: heard(sentence + shorter), from: 0, to: 12).map(\.text) == sentence + shorter)
    }

    // MARK: Models earlier versions left

    @Test func modelsEarlierVersionsDownloadedAreDeletedOnlyInTheAppsFolder() throws {
        let support = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let paths = [
            "Rigo/Judge/ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15/judge.safetensors",
            "Rigo/Judge/\(JudgeFiles.commit)/judge.safetensors",
            "FluidAudio/Models/parakeet-tdt-0.6b-v3/Encoder.mlmodelc/model.mil",
        ]
        for path in paths {
            let file = support.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }
        Pipeline.removeUnusedModels(in: support)
        #expect(paths.map { FileManager.default.fileExists(atPath: support.appending(path: $0).path(percentEncoded: false)) }
            == [false, true, true])
    }

    // MARK: Waveforms

    @Test func waveformShowsEachChannel() throws {
        // One second of a tone on the left, then one on the right, as a microphone per person records two speakers.
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32000)!
        buffer.frameLength = 32000
        for i in 0..<32000 { buffer.floatChannelData![i < 16000 ? 0 : 1][i] = 0.5 * sin(Float(i) * 0.3) }
        do { try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer) }
        let levels = try Levels.load(url)
        #expect(levels.count == 40 && levels.allSatisfy { $0 > 0.9 })
    }

    @Test func waveformOfARecordingWithoutSoundIsEmpty() throws {
        // A file with only its header, as a recorder leaves when it stops at once.
        let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        do { _ = try AVAudioFile(forWriting: url, settings: format.settings) }
        #expect(try Levels.load(url).isEmpty)
    }

    // MARK: Dictionary candidates

    /// The judge's candidates of `term` in `text`, as "span -> first variant".
    func candidates(of term: String, in text: String) -> [String] {
        let words = text.split(separator: " ").enumerated()
            .map { (text: String($1), start: Double($0), end: Double($0) + 1) }
        return Judge.candidates(words, terms: [term]).map { "\($0.span) -> \($0.variants[0])" }
    }

    @Test func termWithPunctuationIsNoRespellingOfItself() {
        #expect(candidates(of: "mobile.de", in: "auf mobile.de, da").isEmpty)
        #expect(candidates(of: "Yahoo!", in: "bei Yahoo! gearbeitet").isEmpty)
        #expect(candidates(of: "mobile.de", in: "auf mobile de da").contains("mobile de -> mobile.de"))
    }

    @Test func hyphenatedTermIsFoundInItsPartsSpokenApart() {
        #expect(candidates(of: "Mecklenburg-Vorpommern", in: "in Mecklenburg vor Pommern passiert")
            .contains("Mecklenburg vor Pommern -> Mecklenburg-Vorpommern"))
        #expect(candidates(of: "Mecklenburg-Vorpommern", in: "in Mecklenburg Vorpommern passiert")
            == ["Mecklenburg Vorpommern -> Mecklenburg-Vorpommern"])
        #expect(candidates(of: "Mecklenburg-Vorpommern", in: "also Mecklenburg-Vorpommern, Sachsen-Anhalt,").isEmpty)
        // A respelling is accepted without the judge, so it must not join two sentences.
        #expect(!candidates(of: "E-Mail-Adresse", in: "eine E Mail. Adresse steht")
            .contains("E Mail. Adresse -> E-Mail-Adresse"))
        // Hyphens standing alone make more words than parts, which stopped the search with an empty range.
        _ = candidates(of: "Müller - Schmidt - Weber - Partner", in: "bei Müller Schmidt Weber")
    }

    @Test func acceptingMatchOfTheWordsAsTheyAreStoresNoCorrection() throws {
        var t = start.transcript!
        t.add(match: Transcript.Match(words: 30..<31, text: t.words[30].text, term: t.words[30].text, margin: 10))
        t.acceptClearMatches()
        #expect(t.edits == start.transcript!.edits)
    }
}
