import CoreGraphics
import Foundation
import Testing
import TranscribeKit

/// The coding margin's layout on random brackets and labels: brackets in one lane never share a line, each takes the
/// lane nearest the text that is free, a group's lanes do not depend on the brackets before it, and labels never
/// cover each other; and what Code Selection… offers.
@Suite struct CodingMarginLayout {
    /// Random brackets over 60 lines, most of a few lines, some long.
    static func spans(using r: inout Seeded) -> [ClosedRange<Int>] {
        (0..<Int.random(in: 0...30, using: &r)).map { _ in
            let start = Int.random(in: 0..<60, using: &r)
            return start...start + (r.chance(0.1) ? Int.random(in: 0...30, using: &r) : Int.random(in: 0...3, using: &r))
        }
    }

    @Test(arguments: 0..<200)
    func lanes(seed: Int) {
        var r = Seeded(state: UInt64(seed) &* 0x9E37_79B9 &+ 11)
        let spans = Self.spans(using: &r), count = 4
        let lanes = CodingMargin.lanes(of: spans, count: count)
        let before = { (a: Int, b: Int) in
            (spans[a].lowerBound, -spans[a].upperBound, a) < (spans[b].lowerBound, -spans[b].upperBound, b)
        }
        for i in spans.indices {
            // Who holds each lane at the bracket's first line: an earlier bracket in it that reaches that line.
            let held = { (lane: Int) in
                spans.indices.contains { j in before(j, i) && lanes[j] == lane && spans[j].upperBound >= spans[i].lowerBound }
            }
            if let lane = lanes[i] {
                #expect((0..<count).contains(lane), "seed \(seed): lane \(lane)")
                #expect((0..<lane).allSatisfy(held), "seed \(seed): \(spans[i]) in lane \(lane) skips a free one")
                for j in spans.indices where j != i && lanes[j] == lane {
                    #expect(!spans[i].overlaps(spans[j]), "seed \(seed): \(spans[i]) and \(spans[j]) share lane \(lane)")
                }
            } else {
                #expect((0..<count).allSatisfy(held), "seed \(seed): \(spans[i]) has no lane while one is free")
            }
        }
        // Each group gets the lanes it gets on its own.
        let sorted = spans.sorted { ($0.lowerBound, -$0.upperBound) < ($1.lowerBound, -$1.upperBound) }
        let all = CodingMargin.lanes(of: sorted, count: count)
        for group in CodingMargin.groups(of: sorted) {
            #expect(Array(all[group]) == CodingMargin.lanes(of: Array(sorted[group]), count: count), "seed \(seed): \(sorted[group])")
        }
    }

    @Test(arguments: 0..<200)
    func groups(seed: Int) {
        var r = Seeded(state: UInt64(seed) &* 0x2545_F491 &+ 5)
        let spans = Self.spans(using: &r).sorted { $0.lowerBound < $1.lowerBound }
        let groups = CodingMargin.groups(of: spans)
        #expect(groups.flatMap { Array($0) } == Array(spans.indices), "seed \(seed): \(groups)")
        for (a, b) in zip(groups, groups.dropFirst()) {
            // Nothing before a cut reaches past it, and within a group each span meets one before it.
            #expect(spans[a].allSatisfy { $0.upperBound < spans[b.lowerBound].lowerBound }, "seed \(seed): \(spans)")
        }
        for group in groups {
            for i in group.dropFirst() {
                #expect(spans[group.lowerBound..<i].contains { $0.upperBound >= spans[i].lowerBound }, "seed \(seed): \(spans)")
            }
        }
    }

    @Test(arguments: 0..<200)
    func stacked(seed: Int) {
        var r = Seeded(state: UInt64(seed) &* 0x9E37_79B9 &+ 3)
        let labels = (0..<Int.random(in: 0...20, using: &r)).map { _ in
            (top: CGFloat(Int.random(in: 0...400, using: &r)), height: CGFloat([14, 28, 42].randomElement(using: &r)!))
        }.sorted { $0.top < $1.top }
        let gap: CGFloat = 3
        let tops = CodingMargin.stacked(labels, gap: gap)
        for i in labels.indices {
            #expect(tops[i] >= labels[i].top, "seed \(seed): label \(i) went up")
            guard i > 0 else {
                #expect(tops[i] == labels[i].top)
                continue
            }
            let floor = tops[i - 1] + labels[i - 1].height + gap
            #expect(tops[i] >= floor, "seed \(seed): label \(i) covers the one before")
            #expect(tops[i] == max(labels[i].top, floor), "seed \(seed): label \(i) went further down than it had to")
        }
    }

    @Test func choices() throws {
        var project = Project()
        let atmosphere = Code(name: "Atmosphäre"), isolation = Code(name: "Isolation", parent: atmosphere.id)
        let technik = Code(name: "Technik"), other = Code(name: "Sonstiges", parent: technik.id)
        let otherToo = Code(name: "Sonstiges", parent: atmosphere.id)
        for code in [atmosphere, isolation, technik, other, otherToo] { try project.apply(.newCode(code)) }
        #expect(project.outline.map(\.id) == [atmosphere.id, isolation.id, otherToo.id, technik.id, other.id])
        #expect(project.pathName(of: isolation.id) == "Atmosphäre › Isolation")

        // A subcode matches by its main code's name too; recent codes come first and only once.
        var found = project.codeChoices(matching: "atmo", recent: [otherToo.id, technik.id, UUID()])
        #expect(found.recent.map(\.id) == [otherToo.id])
        #expect(found.codes.map(\.id) == [atmosphere.id, isolation.id])
        #expect(found.new == "atmo")
        // Accents and case do not count in finding codes; a main code's name, in any case, is not offered again.
        found = project.codeChoices(matching: " atmosphare ", recent: [])
        #expect(found.codes.map(\.id) == [atmosphere.id, isolation.id, otherToo.id])
        #expect(found.new == "atmosphare")
        #expect(project.codeChoices(matching: "ATMOSPHÄRE", recent: []).new == nil)
        found = project.codeChoices(matching: "", recent: [technik.id])
        #expect(found.recent.map(\.id) == [technik.id])
        #expect(found.codes.count == 4)
        #expect(found.new == nil)
        // A subcode's name is free among the main codes.
        #expect(project.codeChoices(matching: "Isolation", recent: []).new == "Isolation")
    }
}
