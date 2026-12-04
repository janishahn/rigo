import CoreGraphics
import Foundation

/// How the transcript's coding margin places its pencil brackets and their names. A bracket spans lines, given as
/// numbers that grow down the page; brackets that share a line take different lanes.
public enum CodingMargin {
    /// The lane of each span, in the order given, or nil where every lane is taken at its first line. The spans go in
    /// order of their first line, a longer one first, and each takes the lane nearest the text that is free from its
    /// first line on. A span after a line no earlier span reaches gets the lane it would get without them, so the lanes
    /// of a group of brackets do not depend on what comes before it.
    public static func lanes(of spans: [ClosedRange<Int>], count: Int) -> [Int?] {
        let order = spans.indices.sorted {
            (spans[$0].lowerBound, -spans[$0].upperBound, $0) < (spans[$1].lowerBound, -spans[$1].upperBound, $1)
        }
        // The last line of the bracket last put in each lane.
        var ends: [Int] = []
        var lanes = [Int?](repeating: nil, count: spans.count)
        for i in order {
            if let lane = ends.firstIndex(where: { $0 < spans[i].lowerBound }) {
                ends[lane] = spans[i].upperBound
                lanes[i] = lane
            } else if ends.count < count {
                ends.append(spans[i].upperBound)
                lanes[i] = ends.count - 1
            }
        }
        return lanes
    }

    /// The spans, in order of their first line, cut where no earlier span reaches the next one's first line: the
    /// groups of brackets whose lanes depend on each other.
    public static func groups(of spans: [ClosedRange<Int>]) -> [Range<Int>] {
        var groups: [Range<Int>] = [], start = 0, reach = Int.min
        for (i, span) in spans.enumerated() {
            if i > start, span.lowerBound > reach {
                groups.append(start..<i)
                start = i
            }
            reach = max(reach, span.upperBound)
        }
        if start < spans.count { groups.append(start..<spans.count) }
        return groups
    }

    /// Where labels go, in the order given, which is the order of where each wants to be: there, or under the label
    /// before with `gap` between, so none covers another.
    public static func stacked(_ labels: [(top: CGFloat, height: CGFloat)], gap: CGFloat) -> [CGFloat] {
        var floor = -CGFloat.infinity
        return labels.map { label in
            let top = max(label.top, floor)
            floor = top + label.height + gap
            return top
        }
    }
}

extension Project {
    /// The codes in the order Codes lists them: each main code, then its subcodes and theirs, depth first.
    public var outline: [Code] {
        func below(_ parent: UUID?, _ seen: Set<UUID>) -> [Code] {
            subcodes(of: parent).filter { !seen.contains($0.id) }.flatMap { [$0] + below($0.id, seen.union([$0.id])) }
        }
        return below(nil, [])
    }

    /// A code's path as the windows write it, its main code first: "Atmosphäre › Isolation".
    public func pathName(of id: UUID) -> String {
        path(of: id).map(\.name).joined(separator: " › ")
    }

    /// What Code Selection… offers for typed text: the recent codes whose path has the text, then every other code
    /// whose path has it in outline order, then the text as the name of a new main code, unless it is empty or a
    /// main code has that name. Case and accents do not count.
    public func codeChoices(matching query: String, recent: [UUID]) -> (recent: [Code], codes: [Code], new: String?) {
        let query = query.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let matches = { (code: Code) in
            query.isEmpty || self.pathName(of: code.id).range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        var recentCodes: [Code] = []
        for id in recent where !recentCodes.contains(where: { $0.id == id }) {
            if let code = code(id), matches(code) { recentCodes.append(code) }
        }
        let codes = outline.filter { code in matches(code) && !recentCodes.contains { $0.id == code.id } }
        let taken = subcodes(of: nil).contains { $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame }
        return (recentCodes, codes, query.isEmpty || taken ? nil : query)
    }
}
