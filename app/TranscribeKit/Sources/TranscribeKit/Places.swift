import Foundation

/// Places in a transcript as the command line names them: paragraphs, words, speakers and laughs.
extension Transcript {
    /// Why a place names nothing: it is not written as one, or nothing is there now.
    public struct PlaceError: Error, Equatable {
        public enum Kind: Sendable {
            case usage, notFound
        }

        public let kind: Kind
        public let message: String
    }

    /// Recognized words by a paragraph's address (p40-59, or p40 for the paragraph that starts there now), or their
    /// own (w24, w24-26).
    public func words(at place: String) throws(PlaceError) -> (words: Range<Int>, paragraph: Bool) {
        let numbers = place.dropFirst().split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        if place.first == "p", numbers.count <= 2, let first = numbers[0], let last = numbers[numbers.count - 1] {
            guard let paragraph = paragraphs.first(where: { $0.words.lowerBound == first }) else {
                throw PlaceError(
                    kind: .notFound, message: "There is no paragraph \(place); `rigo transcript show` lists the paragraphs now.")
            }
            guard numbers.count == 1 || paragraph.words.upperBound - 1 == last else {
                throw PlaceError(
                    kind: .notFound,
                    message: "The paragraph \(place) is \(Self.address(of: paragraph)) now: words were given to another speaker. "
                        + "Read the transcript again.")
            }
            return (paragraph.words, true)
        }
        if place.first == "w", numbers.count <= 2, let first = numbers[0], let last = numbers[numbers.count - 1], first <= last {
            guard last < words.count else {
                throw PlaceError(kind: .notFound, message: "There are no words \(place): the transcript has w0 to w\(words.count - 1).")
            }
            return (first..<last + 1, false)
        }
        throw PlaceError(kind: .usage, message: "A place is a paragraph, such as p40-59, or words, such as w24 or w24-26, not “\(place)”.")
    }

    /// A speaker by number, from 1, or by name; "new" for a new one where `new` allows it.
    public func speaker(named name: String, new: Bool = false) throws(PlaceError) -> Int {
        let count = speakerCount
        if new, name == "new" { return count }
        if let number = Int(name), number >= 1, number <= count { return number - 1 }
        let named = (0..<count).filter { speakerName($0).localizedCaseInsensitiveCompare(name) == .orderedSame }
        if named.count > 1 {
            throw PlaceError(
                kind: .usage,
                message: "Speakers " + named.map { "\($0 + 1)" }.joined(separator: " and ") + " are both called “\(name)”; give the number.")
        }
        if let found = named.first { return found }
        throw PlaceError(
            kind: .usage,
            message: "No speaker “\(name)”; there are " + (0..<count).map { "\($0 + 1) (\(speakerName($0)))" }.joined(separator: ", ")
                + (new ? ", and new for a new speaker." : "."))
    }

    /// A laugh by its address (l83.4).
    public func laugh(at address: String) throws(PlaceError) -> Laugh {
        let addresses = laughAddresses()
        guard let i = addresses.firstIndex(of: address) else {
            let several = addresses.filter { $0.hasPrefix(address + "-") }
            throw PlaceError(
                kind: .notFound,
                message: several.isEmpty
                    ? "There is no laughter \(address); `rigo transcript show` lists it with its address."
                    : "\(several.count) laughs start at \(address) now: \(several.joined(separator: ", ")). Give one of these.")
        }
        return laughs![i]
    }

    /// A laughter tag that `typed`, text for the words at `words`, has, as copied from the paragraph as it reads; it
    /// would then stand in the paragraph twice.
    public func laughterTag(in typed: String, at words: Range<Int>) -> String? {
        let paragraphs = paragraphs
        guard let p = paragraphs.firstIndex(where: { $0.words.contains(words.lowerBound) }) else { return nil }
        return Set(readings()[p].matches(of: /\([^()]*\)/).map { String($0.output) })
            .subtracting(text(of: paragraphs[p]).matches(of: /\([^()]*\)/).map { String($0.output) })
            .first(where: typed.contains)
    }
}

/// Codes and facts as the command line names them.
extension Project {
    /// A code by its name where no other code has it, its path from its main code with ">" between the names
    /// ("Arbeit > Belastung"), or its id or the start of its id (four characters or more).
    public func code(named name: String) throws(Transcript.PlaceError) -> Code {
        let parts = name.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
        let same = { (a: String, b: String) in a.localizedCaseInsensitiveCompare(b) == .orderedSame }
        let named = codes.filter { code in
            guard parts.count > 1 else { return same(code.name, parts.first ?? "") }
            let path = path(of: code.id).map(\.name)
            return path.count == parts.count && zip(path, parts).allSatisfy(same)
        }
        let found = !named.isEmpty ? named : codes.filter {
            $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame
                || name.count >= 4 && $0.id.uuidString.lowercased().hasPrefix(name.lowercased())
        }
        guard let code = found.first else {
            throw Transcript.PlaceError(kind: .notFound, message: "There is no code “\(name)”; `rigo code list` lists the codes.")
        }
        guard found.count == 1 else {
            throw Transcript.PlaceError(
                kind: .usage,
                message: "“\(name)” fits several codes: " + found.map { path(of: $0.id).map(\.name).joined(separator: " > ") }.joined(separator: ", ")
                    + ". Give its path or its id.")
        }
        return code
    }

    /// A fact by its id or the start of its id (four characters or more), or its name.
    public func fact(named name: String) throws(Transcript.PlaceError) -> Fact {
        let found = facts.first {
            $0.name.localizedCaseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame
                || $0.id.uuidString.caseInsensitiveCompare(name) == .orderedSame
                || name.count >= 4 && $0.id.uuidString.lowercased().hasPrefix(name.lowercased())
        }
        guard let found else {
            throw Transcript.PlaceError(
                kind: .notFound,
                message: "There is no fact “\(name)”; the project has " + (facts.isEmpty ? "none" : facts.map { "“\($0.name)”" }.joined(separator: ", "))
                    + ". `rigo fact add` adds one.")
        }
        return found
    }
}
