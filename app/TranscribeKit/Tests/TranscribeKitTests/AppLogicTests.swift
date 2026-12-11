import Foundation
import Testing
import TranscribeKit

@Suite struct AppLogicTests {
    @Test func searchFindsMatchesAndFormatsAddresses() throws {
        let transcript = try Fixture.interview.state().transcript!
        let interviewID = UUID()
        #expect(transcript.find("a", in: interviewID).isEmpty)

        let hits = transcript.find("forschunk", in: interviewID)
        #expect(!hits.isEmpty)
        for hit in hits {
            #expect(hit.interview == interviewID)
            #expect(hit.text[hit.range].lowercased() == "forschunk")
            #expect(hit.address.hasPrefix("w") || hit.address.hasPrefix("p"))
        }

        var edited = try Fixture.interview.state()
        try edited.apply(.text([.init(words: 0..<10, text: "alpha beta gamma delta epsilon zeta eta theta iota kappa")]))
        let longHits = edited.transcript!.find("theta", in: interviewID)
        #expect(longHits.count == 1)
        #expect(longHits[0].before.hasPrefix("…"))
    }

    @Test func editHistoryCoalescesTypingAndTracksUndoRedo() throws {
        var history = EditHistory()
        let id = UUID()
        let initial = try Fixture.first.state()
        var after1 = initial
        try after1.apply(.speaker(0, name: "First", color: nil))
        var after2 = after1
        try after2.apply(.speaker(0, name: "Second", color: nil))

        history.record(
            .init(name: "Typing", actor: .user, date: .now, before: initial, after: after1, typing: 0),
            of: id, from: .window)
        history.record(
            .init(name: "Typing", actor: .user, date: .now, before: after1, after: after2, typing: 0),
            of: id, from: .window)
        #expect(history.histories[id]?.done.count == 1)
        #expect(history.histories[id]?.done.first?.before == initial)
        #expect(history.histories[id]?.done.first?.after == after2)
        #expect(history.last == nil)

        history.closeTyping(id)
        history.record(
            .init(name: "Typing", actor: .user, date: .now, before: after2, after: initial, typing: 0),
            of: id, from: .window)
        #expect(history.histories[id]?.done.count == 2)

        let undo = history.takeUndo(id)
        let popped = try #require(undo)
        history.undid(popped, of: id)
        #expect(history.histories[id]?.done.count == 1)
        #expect(history.histories[id]?.undone.count == 1)
        #expect(history.last?.origin == .undo)

        let redo = history.takeRedo(id)
        let redone = try #require(redo)
        history.redid(redone, of: id)
        #expect(history.histories[id]?.done.count == 2)
        #expect(history.histories[id]?.undone.isEmpty == true)
        #expect(history.last?.origin == .redo)

        history.record(
            .init(name: "Agent Edit", actor: .agent, date: .now, before: initial, after: after1),
            of: id, from: .agent)
        #expect(history.last?.origin == .agent)

        history.forget(id)
        #expect(history.histories[id] == nil)
    }

    @Test func editHistoryEnforcesLimit() throws {
        var history = EditHistory()
        let id = UUID()
        let state = try Fixture.first.state()
        for i in 0..<(EditHistory.limit + 5) {
            history.record(.init(name: "Edit \(i)", actor: .user, date: .now, before: state, after: state), of: id, from: .window)
        }
        #expect(history.histories[id]?.done.count == EditHistory.limit)
        #expect(history.histories[id]?.done.first?.name == "Edit 5")
    }

    @Test func agentProtocolRoundTripsJSON() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for kind in Agent.Request.Kind.allCases {
            let request = Agent.Request(kind: kind, path: "/tmp/test.rigo", dryRun: true, fixLater: false)
            let decoded = try decoder.decode(Agent.Request.self, from: encoder.encode(request))
            #expect(decoded.protocol == Agent.protocolVersion)
            #expect(decoded.kind == kind)
            #expect(decoded.path == "/tmp/test.rigo")
            #expect(decoded.dryRun == true)
        }

        let reply = Agent.Reply(
            changed: Agent.Changed(
                name: "Correction", dryRun: true, place: "transcript", shown: true,
                paragraphs: [Agent.ParagraphChange(
                    address: "p0-5",
                    before: .init(speaker: "Anna", text: "old"),
                    after: .init(speaker: "Anna", text: "new"))],
                later: [Agent.WordChange(address: "w10", before: "a", after: "b")]))
        let decodedReply = try decoder.decode(Agent.Reply.self, from: encoder.encode(reply))
        #expect(decodedReply.protocol == Agent.protocolVersion)
        #expect(decodedReply.changed == reply.changed)
    }

    @Test func cliParserMatchesAndParsesCommands() throws {
        let specs = [
            CLIParser.CommandSpec(
                name: "review list", arguments: ["project", "interview"],
                options: [
                    .init(name: "--kind", value: "suggestions|names", summary: ""),
                    .init(name: "--json", value: nil, summary: ""),
                ], summary: ""),
            CLIParser.CommandSpec(
                name: "review", arguments: ["project"], options: [], summary: ""),
            CLIParser.CommandSpec(
                name: "add", arguments: ["project", "recording..."],
                options: [.init(name: "--wait", value: nil, summary: "")], summary: ""),
        ]

        let matched = try #require(CLIParser.match(["review", "list", "p.rigo", "i", "--json"], in: specs, name: \.name))
        #expect(matched.name == "review list")

        let invocation = try CLIParser.parse(["p.rigo", "i", "--kind", "names", "--json"], for: matched)
        #expect(invocation.arguments == ["p.rigo", "i"])
        #expect(invocation.values["--kind"] == "names")
        #expect(invocation.json == true)

        #expect(throws: CLIParser.Failure.self) {
            _ = try CLIParser.parse(["p.rigo", "i", "--unknown"], for: matched)
        }
        #expect(throws: CLIParser.Failure.self) {
            _ = try CLIParser.parse(["p.rigo", "i", "--kind"], for: matched)
        }
        #expect(throws: CLIParser.Failure.self) {
            _ = try CLIParser.parse(["p.rigo"], for: matched)
        }

        let addSpec = specs[2]
        let variadic = try CLIParser.parse(["p.rigo", "a.wav", "b.wav", "--wait"], for: addSpec)
        #expect(variadic.arguments == ["p.rigo", "a.wav", "b.wav"])
        #expect(variadic.flags.contains("--wait"))
    }

    @Test func cliParserFindsInterviewsAndReportsAmbiguity() throws {
        let id1 = UUID(uuidString: "AAAAAAAA-1111-4111-8111-111111111111")!
        let id2 = UUID(uuidString: "AAAA9999-2222-4222-8222-222222222222")!
        let i1 = Interview(id: id1, title: "Anna", added: .now)
        let i2 = Interview(id: id2, title: "Anna", added: .now)
        let project = Project(interviews: [i1, i2], transcripts: [id1: try Fixture.first.state().transcript!])

        #expect(try CLIParser.interview(id1.uuidString.lowercased(), in: project).id == id1)
        #expect(try CLIParser.interview("aaaa9999", in: project).id == id2)
        #expect(try CLIParser.transcript(of: i1, in: project).words.count == 14)

        do {
            _ = try CLIParser.interview("Anna", in: project)
            Issue.record("Expected ambiguity failure")
        } catch let failure as CLIParser.Failure {
            #expect(failure.code == 2)
        }

        do {
            _ = try CLIParser.interview("Missing", in: project)
            Issue.record("Expected not-found failure")
        } catch let failure as CLIParser.Failure {
            #expect(failure.code == 3)
        }

        do {
            _ = try CLIParser.transcript(of: i2, in: project)
            Issue.record("Expected missing-transcript failure")
        } catch let failure as CLIParser.Failure {
            #expect(failure.code == 3)
        }
    }
}
