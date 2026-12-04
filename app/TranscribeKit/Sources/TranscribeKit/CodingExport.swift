import Foundation

/// A project's coding as Word files: the passages by code, the codebook and the table. As for a transcript, this
/// makes the text, paragraph by paragraph; the app lays it out in Word.
extension Export {
    public enum Coding: String, CaseIterable, Sendable {
        /// Under each code, its passages with their sources and notes.
        case passages
        /// The codes with their definitions and examples.
        case codebook
        /// Each interview's facts, case summary, and passages and summary under each main code.
        case table
    }

    /// A paragraph of a coding export.
    public struct Block: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            /// The file's title.
            case title
            /// A code or an interview, by its level: 1 for a main code or an interview, 2 for a subcode or a main
            /// code under an interview, and so on.
            case heading(Int)
            /// Where a passage is: "B3, para. 42".
            case source
            /// A passage, a definition, a summary.
            case text
            /// A passage's note.
            case note
            /// A line about what comes before it: an interview's facts, a cell's passages, a code's example.
            case detail
        }

        public var kind: Kind
        public var text: String

        public init(_ kind: Kind, _ text: String) {
            self.kind = kind
            self.text = text
        }
    }

    /// The export's paragraphs, in the language most of the project's transcripts are in, as the transcript export
    /// writes its laughter tags in the transcript's.
    public static func blocks(of project: Project, _ coding: Coding) -> [Block] {
        let words = CodingWords(language(of: project))
        switch coding {
        case .passages: return passages(of: project, words)
        case .codebook: return codebook(of: project, words)
        case .table: return table(of: project, words)
        }
    }

    /// The export as plain text, for a preview: a blank line before each heading and each passage.
    public static func text(of project: Project, _ coding: Coding) -> String {
        var out = ""
        for block in blocks(of: project, coding) {
            if !out.isEmpty {
                switch block.kind {
                case .heading, .source: out += "\n\n"
                default: out += "\n"
                }
            }
            out += block.text
        }
        return out
    }

    /// The number each paragraph is cited by, by its index in `paragraphs`: its turn's number in the transcript's
    /// export numbered for citation (`Transcript.citationNumbers()`), as Codes shows it. Paragraphs left empty by
    /// corrections have none.
    public static func paragraphNumbers(of transcript: Transcript) -> [Int: Int] {
        Dictionary(uniqueKeysWithValues: transcript.citationNumbers().enumerated().compactMap { i, n in n.map { (i, $0) } })
    }

    /// German where at least half of the transcripts are, English otherwise.
    static func language(of project: Project) -> Transcript.TagLanguage {
        let languages = project.transcripts.values.map(\.tagLanguage)
        let german = languages.count { $0 == .german }
        return german > 0 && german * 2 >= languages.count ? .german : .english
    }

    /// The codes in the order Codes shows them, each with its level (1 for a main code) and its number ("1.2").
    static func outline(of project: Project) -> [(code: Code, level: Int, number: String)] {
        var out: [(code: Code, level: Int, number: String)] = []
        func add(under parent: UUID?, level: Int, prefix: String) {
            for (i, code) in project.subcodes(of: parent).enumerated() {
                let number = prefix + "\(i + 1)"
                out.append((code, level, number))
                add(under: code.id, level: level + 1, prefix: number + ".")
            }
        }
        add(under: nil, level: 1, prefix: "")
        return out
    }

    /// A passage as an export quotes it: its text, and where it is, "B3, para. 42", or "para. 42–43" over two.
    struct Cited {
        var text: String
        var source: String
        var note: String?
    }

    /// Passages of an interview as the export quotes them, in their order.
    static func cite(_ passages: [Transcript.Passage], of interview: Interview, in transcript: Transcript, _ words: CodingWords) -> [Cited] {
        let numbers = paragraphNumbers(of: transcript)
        return transcript.quotes(of: passages).map { quote in
            let paragraphs = quote.parts.compactMap { numbers[$0.paragraph] }
            var source = interview.title
            if let first = paragraphs.first, let last = paragraphs.last {
                source += ", \(words.paragraph) \(first)" + (last == first ? "" : "–\(last)")
            }
            let note = quote.passage.note?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Cited(text: quote.text, source: source, note: note?.isEmpty == false ? note : nil)
        }
    }

    static func passages(of project: Project, _ words: CodingWords) -> [Block] {
        // Each interview's passages quoted once, then filed under each of their codes.
        var cited: [UUID: [Cited]] = [:]
        for interview in project.interviews {
            guard let transcript = project.transcripts[interview.id] else { continue }
            let coded = transcript.passages.filter { !$0.codes.isEmpty }
            for (passage, quote) in zip(coded, cite(coded, of: interview, in: transcript, words)) {
                for code in passage.codes { cited[code, default: []].append(quote) }
            }
        }
        var out = [Block(.title, words.passagesTitle)]
        for (code, level, number) in outline(of: project) {
            out.append(Block(.heading(level), "\(number) \(code.name)"))
            // A passage whose words were all corrected away reads as nothing.
            for quote in cited[code.id] ?? [] where !quote.text.isEmpty {
                out.append(Block(.source, quote.source))
                out.append(Block(.text, quote.text))
                if let note = quote.note { out.append(Block(.note, "\(words.note): \(note)")) }
            }
        }
        return out
    }

    static func codebook(of project: Project, _ words: CodingWords) -> [Block] {
        var out = [Block(.title, words.codebookTitle)]
        for (code, level, number) in outline(of: project) {
            out.append(Block(.heading(level), "\(number) \(code.name)"))
            let definition = code.definition.trimmingCharacters(in: .whitespacesAndNewlines)
            if !definition.isEmpty { out.append(Block(.text, definition)) }
            if let (id, passage) = project.example(of: code.id), let interview = project.interviews.first(where: { $0.id == id }),
                let transcript = project.transcripts[id], let quote = cite([passage], of: interview, in: transcript, words).first,
                !quote.text.isEmpty
            {
                out.append(Block(.detail, "\(words.example): \(words.quoted(quote.text)) (\(quote.source))"))
            }
        }
        return out
    }

    static func table(of project: Project, _ words: CodingWords) -> [Block] {
        let main = project.subcodes(of: nil)
        var out = [Block(.title, words.tableTitle)]
        for interview in project.interviews {
            out.append(Block(.heading(1), interview.title))
            let facts = project.facts.compactMap { fact in interview.facts[fact.id].map { "\(fact.name): \($0)" } }
            if !facts.isEmpty { out.append(Block(.detail, facts.joined(separator: " · "))) }
            let caseSummary = interview.caseSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !caseSummary.isEmpty {
                out.append(Block(.heading(2), words.caseSummary))
                out.append(Block(.text, caseSummary))
            }
            let passages = project.transcripts[interview.id]?.passages ?? []
            for code in main {
                let codes = project.subtree(of: code.id)
                out.append(Block(.heading(2), code.name))
                out.append(Block(.detail, words.passages(passages.count { !codes.isDisjoint(with: $0.codes) })))
                let summary = interview.summaries[code.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !summary.isEmpty { out.append(Block(.text, summary)) }
            }
        }
        return out
    }
}

/// The words of the coding exports, in the language of the transcripts.
struct CodingWords {
    let german: Bool

    init(_ language: Transcript.TagLanguage) {
        german = language == .german
    }

    var passagesTitle: String { german ? "Textstellen nach Codes" : "Passages by Code" }
    var codebookTitle: String { german ? "Codebuch" : "Codebook" }
    var tableTitle: String { german ? "Tabelle" : "Table" }
    var caseSummary: String { german ? "Fallzusammenfassung" : "Case Summary" }
    var example: String { german ? "Ankerbeispiel" : "Example" }
    var note: String { german ? "Notiz" : "Note" }
    /// Before a paragraph's number.
    var paragraph: String { german ? "Abs." : "para." }

    func passages(_ count: Int) -> String {
        switch (german, count) {
        case (true, 0): "Keine Textstellen"
        case (true, 1): "1 Textstelle"
        case (true, _): "\(count) Textstellen"
        case (false, 0): "No passages"
        case (false, 1): "1 passage"
        case (false, _): "\(count) passages"
        }
    }

    func quoted(_ text: String) -> String {
        german ? "„\(text)“" : "“\(text)”"
    }
}
