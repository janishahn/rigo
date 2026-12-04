import Foundation
import Testing
import TranscribeKit

/// Files that earlier versions wrote keep opening, with what they hold, and saving gives back what was read.
@Suite struct Formats {
    @Test(arguments: [Fixture.first, .edited, .laughter])
    func transcriptOpensAsProject(_ fixture: Fixture) throws {
        let project = try fixture.project()
        let interview = try #require(project.interviews.first)
        #expect(project.interviews.count == 1)
        // The same id each time the file is read, so the command line and the window name the interview alike.
        #expect(try fixture.project().interviews.first?.id == interview.id)
        #expect(interview.title == (fixture.rawValue as NSString).deletingPathExtension)
        #expect(interview.dictionary == [] && interview.queued == nil)
        let t = try #require(project.transcripts[interview.id])
        #expect(t.words.count == 14 && t.words.allSatisfy { !$0.retranscribed })
        #expect(t.readings().joined(separator: " ").hasPrefix("So tell me about the mine."))
    }

    /// Each file's interview has an id of its own, so that each keeps its own place (b72d38a).
    @Test func eachOldTranscriptHasItsOwnId() throws {
        let ids = try [Fixture.first, .edited, .laughter].map { try #require($0.project().interviews.first).id }
        #expect(Set(ids).count == 3)
    }

    @Test func firstHasOnlyWordsAndTurns() throws {
        let t = try Fixture.first.state().transcript!
        #expect(t.edits == [] && t.speakerNames == [] && t.matches == [] && t.alternatives == nil && t.laughs == nil)
        #expect(t.paragraphs.map(\.words) == [0..<6, 6..<10, 10..<14])
    }

    @Test func editedKeepsNamesAndCorrections() throws {
        let t = try Fixture.edited.state().transcript!
        #expect(t.speakerName(1) == "Tom")
        #expect(t.readings()[1] == "It was very hard work.")
    }

    @Test func laughterKeepsMarksAndLaughs() throws {
        let t = try Fixture.laughter.state().transcript!
        #expect(t.confirmed == [7])
        #expect(t.matches.map(\.source) == [.dictionary])
        let alternative = try #require(t.alternatives?.first)
        #expect(t.alternatives?.count == 1 && alternative.text == "left" && alternative.words == 11..<12)
        #expect(!alternative.misspelled && alternative.margin == nil && alternative.confidence == nil)
        #expect(t.laughs?.isEmpty == false)
        #expect(t.readings().contains { $0.contains("(") })
    }

    @Test func beforeRolesTellsRolesFromTheWords() throws {
        let t = try Fixture.beforeRoles.state().transcript!
        #expect(t.roles == Transcript.roles(in: t.words))
        #expect(t.readings() == (try Fixture.interview.state().transcript!.readings()))
    }

    @Test func cleanedReadsAsCleanedUp() throws {
        let t = try Fixture.cleaned.state().transcript!
        #expect(t.readings()[1] == "Ja, das war 1970.")
        // A paragraph the cleanup left nothing of, after a change of speakers, reads as recognized.
        #expect(t.readings()[3] == "Ja.")
        #expect(t.readings()[4] == "Dann kam Zwiggau und die Forschunk war weg.")
        // The words keep their times and marks.
        let p = t.paragraphs[4]
        #expect(t.words(of: p).first?.start == 17.0 && t.marks(in: p, tokens: t.tokens(of: p)).count == 2)
    }

    @Test func oldProjectOpens() throws {
        let project = try Fixture.old.project()
        #expect(project.interviews.map(\.title) == ["Later", "Miner"])
        let queued = try #require(project.interviews.first { $0.queued != nil })
        #expect(queued.dictionary == [] && project.transcripts[queued.id] == nil)
        let t = try Fixture.old.state().transcript!
        #expect(t.readings() == ["So tell me about the mine.", "It was very hard work.", "We laughed a lot."])
    }

    /// The current format, field by field: a change that writes it differently must check in the format before it
    /// as a fixture, so that one keeps opening. A project without coding is written as before coding.
    @Test(arguments: [Fixture.cleaned, .beforeCoding])
    func currentFormatIsWrittenAsTheFixture(_ fixture: Fixture) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func rewritten<T: Codable>(_ type: T.Type, _ path: String) throws -> (read: NSDictionary, written: NSDictionary) {
            let data = try Data(contentsOf: fixture.url.appending(path: path))
            let written = try encoder.encode(JSONDecoder().decode(type, from: data))
            return try (JSONSerialization.jsonObject(with: data) as! NSDictionary, JSONSerialization.jsonObject(with: written) as! NSDictionary)
        }
        let index = try rewritten(Project.Index.self, "Project.json")
        #expect(index.read == index.written)
        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.url.appending(path: "Transcripts").path)
        #expect(!files.isEmpty)
        for file in files {
            let transcript = try rewritten(Transcript.self, "Transcripts/\(file)")
            #expect(transcript.read == transcript.written, "\(file)")
        }
    }

    @Test func beforeCodingOpensWithoutCoding() throws {
        let project = try Fixture.beforeCoding.project()
        #expect(project.codes.isEmpty && project.facts.isEmpty && project.guide.isEmpty)
        #expect(project.interviews.count == 2 && project.transcripts.count == 2)
        #expect(project.interviews.allSatisfy { $0.facts.isEmpty && $0.summaries.isEmpty && $0.caseSummary.isEmpty })
        #expect(project.transcripts.values.allSatisfy { $0.passages.isEmpty })
    }

    /// Codes, facts, the guide, passages, summaries and values are saved and read back, facts and summaries keyed by
    /// their ids as text.
    @Test func codingIsSavedAndReadBack() throws {
        var project = try Fixture.beforeCoding.project()
        let id = project.interviews[0].id
        let code = Code(name: "Arbeit", definition: "Was die Arbeit betrifft"), fact = Fact(name: "Gruppe")
        try project.apply(.newCode(code))
        try project.apply(.newFact(fact))
        try project.apply(.guide(GuideQuestion.questions(in: "1. Wie sind Sie zur Wismut gekommen?")))
        var state = project.state(of: id)!
        try state.apply(.passage(old: nil, new: .init(words: 0..<10, codes: [code.id], note: "Einstieg")))
        try state.apply(.summary(code.id, "Belastet"))
        try state.apply(.fact(fact.id, "A"))
        try state.apply(.caseSummary("Ein Fall"))
        project.interviews[0] = state.interview
        project.transcripts[id] = state.transcript
        try project.apply(.example(code.id, PassageRef(interview: id, passage: state.transcript!.passages[0].id)))
        let (files, _) = try Project.transcriptFiles(of: project, existing: [:], written: [:], made: .now)
        let package = try Project.package(of: project, transcripts: files)
        let index = try JSONSerialization.jsonObject(with: package.fileWrappers!["Project.json"]!.regularFileContents!) as! [String: Any]
        let interview = (index["interviews"] as! [[String: Any]])[0]
        #expect(interview["facts"] as? [String: String] == [fact.id.uuidString: "A"])
        #expect(interview["summaries"] as? [String: String] == [code.id.uuidString: "Belastet"])
        let read = try Project(file: package, isTranscript: false)
        #expect(read.codes == project.codes && read.facts == project.facts && read.guide == project.guide)
        #expect(read.interviews == project.interviews && read.transcripts == project.transcripts)
    }

    /// Every transcribed interview's file is written, not only the one changed.
    @Test func savingWritesEveryTranscript() throws {
        var session = try Session(.interview)
        defer { session.removeSaved() }
        let waiting = try #require(session.project.interviews.firstIndex { $0.queued != nil })
        session.project.interviews[waiting].queued = nil
        session.project.transcripts[session.project.interviews[waiting].id] = try Fixture.first.state().transcript
        try session.saveAndReload()
        // Then one changes, and the other is kept as it was written.
        #expect(session.make(.speaker(0, name: "Neu", color: nil)) == .changed)
        try session.saveAndReload()
        #expect(session.project.transcripts.count == 2)
    }

    @Test(arguments: Fixture.allCases)
    func savingAndReopeningGivesBackWhatWasRead(_ fixture: Fixture) throws {
        var session = try Session(fixture)
        defer { session.removeSaved() }
        try session.saveAndReload()
        try session.saveAndReload()
        #expect(session.state == session.original)
    }

    /// Rigo takes over the folder with the models that Transcribe, as it was called before, kept; not its socket, and
    /// not while Rigo has a folder of its own. (Copying the settings is left out: a test would leave its domains'
    /// files in ~/Library/Preferences.)
    @Test func rigoTakesOverTranscribesFolder() throws {
        let support = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let model = "Cohere/0123/model.safetensors"
        for path in ["Transcribe/\(model)", "Transcribe/agent.sock"] {
            let file = support.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
        }
        OldName.moveFolder(in: support)
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: support.appending(path: path).path(percentEncoded: false)) }
        #expect(exists("Rigo/\(model)") && !exists("Rigo/agent.sock") && !exists("Transcribe"))
        try FileManager.default.createDirectory(at: support.appending(path: "Transcribe"), withIntermediateDirectories: true)
        OldName.moveFolder(in: support)
        #expect(exists("Rigo/\(model)") && exists("Transcribe"))
    }
}
