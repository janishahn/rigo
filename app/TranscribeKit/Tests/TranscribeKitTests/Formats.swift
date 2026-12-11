import Foundation
import Testing
@testable import TranscribeKit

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
        #expect(t.words.count == 14)
        #expect(t.readings().joined(separator: " ").hasPrefix("So tell me about the mine."))
    }

    /// Each file's interview has an id of its own, so that each keeps its own place (b72d38a).
    @Test func eachOldTranscriptHasItsOwnId() throws {
        let ids = try [Fixture.first, .edited, .laughter].map { try #require($0.project().interviews.first).id }
        #expect(Set(ids).count == 3)
    }

    @Test func firstHasOnlyWordsAndTurns() throws {
        let t = try Fixture.first.state().transcript!
        #expect(t.edits == [] && t.speakerNames == [] && t.matches == [] && t.laughs == nil)
        #expect(t.paragraphs.map(\.words) == [0..<6, 6..<10, 10..<14])
    }

    @Test func editedKeepsNamesAndCorrections() throws {
        let t = try Fixture.edited.state().transcript!
        #expect(t.speakerName(1) == "Tom")
        #expect(t.readings()[1] == "It was very hard work.")
    }

    @Test func laughterKeepsMatchesAndLaughs() throws {
        let t = try Fixture.laughter.state().transcript!
        #expect(t.matches.map(\.source) == [.dictionary])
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
        #expect(t.words(of: p).first?.start == 17.0 && t.marks(in: p, tokens: t.tokens(of: p)).count == 1)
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
    /// as a fixture, so that one keeps opening.
    @Test func currentFormatIsWrittenAsTheFixture() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func rewritten<T: Codable>(_ type: T.Type, _ path: String) throws -> (read: NSDictionary, written: NSDictionary) {
            let data = try Data(contentsOf: Fixture.withoutOpinion.url.appending(path: path))
            let written = try encoder.encode(JSONDecoder().decode(type, from: data))
            return try (JSONSerialization.jsonObject(with: data) as! NSDictionary, JSONSerialization.jsonObject(with: written) as! NSDictionary)
        }
        let index = try rewritten(Project.Index.self, "Project.json")
        #expect(index.read == index.written)
        let transcript = try rewritten(Transcript.self, "Transcripts/6F1C2B0E-3D4A-4C5B-9E8F-0A1B2C3D4E5F.transcript")
        #expect(transcript.read == transcript.written)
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
        let model = "Cleanup/0123/model.safetensors"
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

    /// Rigo deletes the models' files of other commits, as Judge's of Parakeet v3, the models it no longer uses, and
    /// the cleanup's when it is off, unlike the smoothing's; only in its models' folders, not FluidAudio's, which other
    /// apps share, nor its socket.
    @Test func unusedModelsAreDeletedOnlyInTheModelsFolders() throws {
        let support = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: support) }
        let kept = [
            "Rigo/Judge/\(JudgeFiles.commit)/judge.safetensors",
            "Rigo/Parakeet/\(ModelFiles.parakeet.directory.lastPathComponent)/parakeet_vocab.json",
            "Rigo/Smoothing/\(ModelFiles.gemma.directory.lastPathComponent)/model.safetensors",
            "Rigo/agent.sock", "Rigo/Other/0123/file",
            "FluidAudio/Models/parakeet-tdt-0.6b-v3/Encoder.mlmodelc/model.mil",
        ]
        let deleted = [
            "Rigo/Judge/ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15/judge.safetensors",
            "Rigo/Parakeet/0123/parakeet_vocab.json",
            "Rigo/Cohere/924ad09b5bc13619c16248d2c6b625b430e9e192/model.safetensors",
            "Rigo/Cleanup/\(ModelFiles.cleanup.directory.lastPathComponent)/model.safetensors",
        ]
        for path in kept + deleted {
            let file = support.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1]).write(to: file)
        }
        Pipeline.removeOtherModelVersions(in: support)
        Pipeline.removeSwitchedOffModels(in: support, cleanup: false)
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: support.appending(path: path).path(percentEncoded: false)) }
        #expect(kept.allSatisfy(exists) && !deleted.contains(where: exists))
        #expect(!exists("Rigo/Cohere") && !exists("Rigo/Cleanup") && !exists("Rigo/Judge/ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15"))
    }

    @Test func malformedFilesThrowCleanly() throws {
        let truncated = FileWrapper(regularFileWithContents: Data("{".utf8))
        #expect(throws: (any Error).self) { _ = try Project(file: truncated, isTranscript: true) }

        let empty = FileWrapper(regularFileWithContents: Data())
        #expect(throws: (any Error).self) { _ = try Project(file: empty, isTranscript: true) }

        let directory = FileWrapper(directoryWithFileWrappers: [:])
        #expect(throws: (any Error).self) { _ = try Project(file: directory, isTranscript: true) }
        #expect(throws: (any Error).self) { _ = try Project(file: directory, isTranscript: false) }

        let badIndex = FileWrapper(directoryWithFileWrappers: [
            "Project.json": FileWrapper(regularFileWithContents: Data("not json".utf8)),
        ])
        #expect(throws: (any Error).self) { _ = try Project(file: badIndex, isTranscript: false) }

        let dirAsIndex = FileWrapper(directoryWithFileWrappers: [
            "Project.json": FileWrapper(directoryWithFileWrappers: [:]),
        ])
        #expect(throws: (any Error).self) { _ = try Project(file: dirAsIndex, isTranscript: false) }

        let id = UUID()
        let indexData = try JSONEncoder().encode(Project.Index(interviews: [Interview(id: id, title: "A", added: .now)]))
        let missingTranscript = FileWrapper(directoryWithFileWrappers: [
            "Project.json": FileWrapper(regularFileWithContents: indexData),
            "Transcripts": FileWrapper(directoryWithFileWrappers: [:]),
        ])
        #expect(throws: (any Error).self) { _ = try Project(file: missingTranscript, isTranscript: false) }

        let corruptTranscript = FileWrapper(directoryWithFileWrappers: [
            "Project.json": FileWrapper(regularFileWithContents: indexData),
            "Transcripts": FileWrapper(directoryWithFileWrappers: [
                "\(id.uuidString).transcript": FileWrapper(regularFileWithContents: Data("{".utf8)),
            ]),
        ])
        #expect(throws: (any Error).self) { _ = try Project(file: corruptTranscript, isTranscript: false) }

        var badSpeaker = try Fixture.first.state().transcript!
        badSpeaker.words[0].speaker = -1
        let badSpeakerFile = FileWrapper(regularFileWithContents: try JSONEncoder().encode(badSpeaker))
        #expect(throws: (any Error).self) { _ = try Project(file: badSpeakerFile, isTranscript: true) }

        var badEdit = try Fixture.first.state().transcript!
        badEdit.edits.append(Transcript.Edit(words: 0..<999, text: "x"))
        let badEditFile = FileWrapper(regularFileWithContents: try JSONEncoder().encode(badEdit))
        #expect(throws: (any Error).self) { _ = try Project(file: badEditFile, isTranscript: true) }

        var badCleanup = try Fixture.first.state().transcript!
        badCleanup.cleanup = [999: ""]
        let badCleanupFile = FileWrapper(regularFileWithContents: try JSONEncoder().encode(badCleanup))
        #expect(throws: (any Error).self) { _ = try Project(file: badCleanupFile, isTranscript: true) }

        let legacyNegativeSpeaker = Data("""
            {"recording":"a.wav","duration":1,"words":[{"text":"Hi","start":0,"end":1,"confidence":1,"speaker":-1}],"turns":[]}
            """.utf8)
        let legacyFile = FileWrapper(regularFileWithContents: legacyNegativeSpeaker)
        #expect(throws: (any Error).self) { _ = try Project(file: legacyFile, isTranscript: true) }

        let legacyHugeSpeaker = Data("""
            {"recording":"a.wav","duration":1,"words":[{"text":"Hi","start":0,"end":1,"confidence":1,"speaker":999999999}],"turns":[]}
            """.utf8)
        let legacyHugeFile = FileWrapper(regularFileWithContents: legacyHugeSpeaker)
        #expect(throws: (any Error).self) { _ = try Project(file: legacyHugeFile, isTranscript: true) }

        var emptyMatch = try Fixture.first.state().transcript!
        emptyMatch.matches = [Transcript.Match(words: 0..<0, text: "", term: "Hi", margin: nil, clear: false, source: .dictionary)]
        let emptyMatchFile = FileWrapper(regularFileWithContents: try JSONEncoder().encode(emptyMatch))
        #expect(throws: (any Error).self) { _ = try Project(file: emptyMatchFile, isTranscript: true) }

        var badSpeakerChange = try Fixture.first.state().transcript!
        badSpeakerChange.speakerChanges = [Transcript.SpeakerChange(words: 0..<999, speaker: 0)]
        let badSpeakerChangeFile = FileWrapper(regularFileWithContents: try JSONEncoder().encode(badSpeakerChange))
        #expect(throws: (any Error).self) { _ = try Project(file: badSpeakerChangeFile, isTranscript: true) }

        var badColor = try Fixture.first.state().transcript!
        badColor.speakerColors = [6]
        let badColorFile = FileWrapper(regularFileWithContents: try JSONEncoder().encode(badColor))
        #expect(throws: (any Error).self) { _ = try Project(file: badColorFile, isTranscript: true) }

        let queuedIndex = try JSONEncoder().encode(Project.Index(interviews: [
            Interview(id: id, title: "Q", added: .now, queued: Recording(name: "a.wav", bookmark: nil, duration: 1)),
        ]))
        let fileAsTranscriptsDir = FileWrapper(directoryWithFileWrappers: [
            "Project.json": FileWrapper(regularFileWithContents: queuedIndex),
            "Transcripts": FileWrapper(regularFileWithContents: Data()),
        ])
        #expect(throws: (any Error).self) { _ = try Project(file: fileAsTranscriptsDir, isTranscript: false) }
    }
}
