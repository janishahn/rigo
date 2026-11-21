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
                    kind: .notFound, message: "There is no paragraph \(place); `transcribe transcript show` lists the paragraphs now.")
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
                    ? "There is no laughter \(address); `transcribe transcript show` lists it with its address."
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
