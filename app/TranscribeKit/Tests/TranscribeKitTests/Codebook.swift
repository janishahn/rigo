import Foundation
import Testing
import TranscribeKit

/// What the Codes view works out: where a code dropped in the outline goes, which passages can be a code's example,
/// and the questions and main codes a guide gives.
@Suite struct Codebook {
    /// Main codes A, B, C; B has B1 and B2.
    func project() throws -> Project {
        var project = try Fixture.interview.project()
        for (name, parent) in [("A", nil), ("B", nil), ("C", nil), ("B1", "B"), ("B2", "B")] as [(String, String?)] {
            try project.apply(.newCode(Code(name: name, parent: parent.map { p in project.codes.first { $0.name == p }!.id })))
        }
        return project
    }

    func names(_ project: Project, under parent: String?) -> [String] {
        project.subcodes(of: parent.flatMap { p in project.codes.first { $0.name == p }?.id }).map(\.name)
    }

    @Test(arguments: [
        // Dragged, onto (nil: the main codes), at (nil: onto the code itself), the codes there after it.
        ("A", nil, 3, ["B", "C", "A"]), ("C", nil, 0, ["C", "A", "B"]), ("A", nil, 1, ["A", "B", "C"]),
        ("A", nil, 0, ["A", "B", "C"]), ("A", nil, 2, ["B", "A", "C"]), ("C", "B", nil, ["B1", "B2", "C"]),
        ("C", "B", 1, ["B1", "C", "B2"]), ("B1", nil, 1, ["A", "B1", "B", "C"]), ("B2", "B", 0, ["B2", "B1"]),
    ] as [(String, String?, Int?, [String])])
    func drop(_ dragged: String, onto parent: String?, at index: Int?, gives order: [String]) throws {
        var project = try project()
        let id = project.codes.first { $0.name == dragged }!.id
        try project.apply(project.move(id, under: parent.flatMap { p in project.codes.first { $0.name == p }?.id }, at: index))
        #expect(names(project, under: parent) == order)
    }

    @Test func dropUnderItselfIsRefused() throws {
        var project = try project()
        let b = project.codes.first { $0.name == "B" }!.id, b1 = project.codes.first { $0.name == "B1" }!.id
        #expect(throws: Refusal.self) { try project.apply(project.move(b, under: b1, at: 0)) }
    }

    /// A code counts the passages Codes lists under it: its own and its subcodes', each once.
    @Test func counts() throws {
        var project = try project()
        let codes = project.codes
        let code = { (name: String) in codes.first { $0.name == name }!.id }
        let id = Fixture.state(in: project).interview.id
        project.transcripts[id]!.passages = [
            Transcript.Passage(words: 0..<3, codes: [code("B"), code("B1")]), Transcript.Passage(words: 2..<5, codes: [code("B2")]),
            Transcript.Passage(words: 5..<6, codes: [code("A"), code("B1"), code("B2")]), Transcript.Passage(words: 6..<7, codes: [], note: "x"),
        ]
        let counts = project.counts()
        for code in project.codes {
            #expect(counts[code.id, default: 0] == project.passages(coded: code.id).count, "\(code.name)")
        }
        #expect(counts[code("B")] == 3 && counts[code("C")] == nil)
    }

    @Test func codesFromGuide() throws {
        var project = try Fixture.interview.project()
        try project.apply(.guide(GuideQuestion.questions(in: """
            1. Wie sind Sie zur Wismut gekommen?
            1.1 Wer hat Ihnen davon erzählt?
            Und Ihre Familie?
            2) Wie haben Sie das erlebt?
            """)))
        let codes = project.codesFromGuide()
        #expect(codes.map(\.name) == ["Wie sind Sie zur Wismut gekommen?", "Wie haben Sie das erlebt?"])
        #expect(codes.allSatisfy { $0.definition == $0.name && $0.parent == nil })
        try project.apply(.newCode(codes[0]))
        try project.apply(.renameCode(codes[0].id, "Einstieg"))
        // Renamed, it keeps its question as its definition: only the other question gives a code.
        #expect(project.codesFromGuide().map(\.name) == ["Wie haben Sie das erlebt?"])

        // Without numbers, every question is a main one.
        try project.apply(.guide(GuideQuestion.questions(in: "Wie war es?\nUnd danach?\n\nUnd danach?")))
        #expect(project.codesFromGuide().map(\.name) == ["Wie war es?", "Und danach?"])
    }

    /// A guide pasted again keeps its questions' ids, so it changes nothing; tabs from a table read as spaces.
    @Test func guideKeepsItsQuestions() throws {
        let guide = GuideQuestion.questions(in: "1.\tWie sind Sie\t zur Wismut gekommen?\n2) Wie haben Sie das erlebt?")
        #expect(guide.map(\.number) == ["1", "2"])
        #expect(guide.map(\.text) == ["Wie sind Sie zur Wismut gekommen?", "Wie haben Sie das erlebt?"])
        #expect(GuideQuestion.questions(in: "1 Wie sind Sie zur Wismut gekommen?\n2. Wie haben Sie das erlebt?", keeping: guide) == guide)
        let changed = GuideQuestion.questions(in: "1 Wie sind Sie zur Wismut gekommen?\n2 Und danach?", keeping: guide)
        #expect(changed[0] == guide[0] && changed[1].id != guide[1].id)
    }

    /// A passage of a subcode can be its main code's example, and stays it when it moves from the code to a subcode.
    @Test func exampleOfASubcode() throws {
        var project = try project()
        let b = project.codes.first { $0.name == "B" }!.id, b1 = project.codes.first { $0.name == "B1" }!.id
        let a = project.codes.first { $0.name == "A" }!.id
        let id = Fixture.state(in: project).interview.id
        let passage = Transcript.Passage(words: 0..<3, codes: [b])
        project.transcripts[id]!.passages = [passage, Transcript.Passage(words: 5..<6, codes: [b1])]
        try project.apply(.example(b, PassageRef(interview: id, passage: passage.id)))
        project.transcripts[id]!.passages[0].codes = [b1]
        #expect(project.example(of: b)?.passage.id == passage.id)
        let other = project.transcripts[id]!.passages[1].id
        try project.apply(.example(b, PassageRef(interview: id, passage: other)))
        #expect(project.example(of: b)?.passage.id == other)
        #expect(throws: Refusal.self) { try project.apply(.example(a, PassageRef(interview: id, passage: other))) }
    }
}
