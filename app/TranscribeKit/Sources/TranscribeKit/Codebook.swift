import Foundation

// What the Codes view works out from the project: where a dragged code goes, the codes a guide gives, and the numbers
// passages are cited by.

extension Project {
    /// How many passages each code has, itself or through one of its subcodes, as Codes counts them; a passage with
    /// several codes under one code counts once there. Codes without passages are left out.
    public func counts() -> [UUID: Int] {
        let parents = Dictionary(codes.map { ($0.id, $0.parent) }, uniquingKeysWith: { first, _ in first })
        var out: [UUID: Int] = [:]
        for transcript in transcripts.values {
            for passage in transcript.passages {
                var counted: Set<UUID> = []
                for code in passage.codes {
                    var next: UUID? = code
                    while let id = next, let parent = parents[id], counted.insert(id).inserted { next = parent }
                }
                for id in counted { out[id, default: 0] += 1 }
            }
        }
        return out
    }

    /// The move that puts a code where it was dropped in the outline: among the subcodes of `parent` (nil: the main
    /// codes) at `index` as the outline shows them, with the code still in its old place, or last when dropped on the
    /// parent itself (nil).
    public func move(_ id: UUID, under parent: UUID?, at index: Int?) -> ProjectChange {
        let siblings = subcodes(of: parent).map(\.id)
        let before = index.flatMap { index in siblings.dropFirst(index).first { $0 != id } }
        return .moveCode(id, parent: parent, before: before)
    }

    /// Main codes for the guide's top-level questions: those numbered without a point ("3", not "3.1"), or every
    /// question when none has a number. Each is named and defined by its question, for the user to rename; a question
    /// that a main code has as its name or definition already gives none, so making them twice adds nothing.
    public func codesFromGuide() -> [Code] {
        let numbered = guide.contains { !$0.number.isEmpty }
        var taken = Set(subcodes(of: nil).flatMap { [$0.name.lowercased(), $0.definition.lowercased()] })
        return guide.compactMap { question in
            guard !numbered || !question.number.isEmpty && !question.number.contains(".") else { return nil }
            let text = question.text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard taken.insert(text.lowercased()).inserted else { return nil }
            return Code(name: text, definition: text)
        }
    }
}

extension Transcript {
    /// The number each paragraph is cited by, as the export numbered for citation gives it: the number of its turn,
    /// counting the paragraphs that read as text, by `paragraphs`' indices; nil for a paragraph that reads as nothing.
    public func citationNumbers() -> [Int?] {
        let paragraphs = paragraphs
        var tokens: [Int: [Token]] = [:]
        let laughs = laughs(in: paragraphs) { p in
            let read = tokens[p] ?? self.tokens(of: paragraphs[p])
            tokens[p] = read
            return read
        }
        var number = 0, previous: Int?
        return paragraphs.indices.map { p in
            let text = reading(of: paragraphs[p], laughs: laughs[p]) { _ in "(laughter)" }.map(\.text).joined()
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            if paragraphs[p].speaker != previous { number += 1 }
            previous = paragraphs[p].speaker
            return number
        }
    }
}
