import Foundation

enum Cleanup {
    static let adapter = Bundle.module.url(forResource: "Cleanup", withExtension: "safetensors")!
    static let threshold: Float = 0.7
    static let stretchTokens = 198

    static func cleanup(of transcript: Transcript, model: Tagger, progress: (Double) -> Void) throws -> [Int: String] {
        let kept = kept(in: transcript)
        var out: [Int: String] = [:]
        for paragraph in transcript.paragraphs {
            try Task.checkCancellation()
            let start = paragraph.words.lowerBound
            let words = transcript.words[paragraph.words].map(\.text)
            let tokens = words.map(model.tokenizer.encode(word:))
            var probabilities: [Float] = []
            for stretch in stretches(words, tokens: tokens) {
                try Task.checkCancellation()
                probabilities += model.probabilities(Array(tokens[stretch]))
            }
            for (i, text) in cleaned(words, probabilities: probabilities, kept: { kept.contains(start + $0) }) {
                out[start + i] = text
            }
            progress(Double(paragraph.words.upperBound) / Double(transcript.words.count))
        }
        try Task.checkCancellation()
        return out
    }

    static func kept(in transcript: Transcript) -> Set<Int> {
        var kept = Set<Int>()
        for match in transcript.matches where match.state == .pending { kept.formUnion(match.words) }
        return kept
    }

    static func stretches(_ words: [String], tokens: [[Int32]]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0, count = 0, sentenceEnd: Int?
        for i in tokens.indices {
            count += tokens[i].count
            if count > stretchTokens, i > start {
                let end = sentenceEnd ?? i
                out.append(start..<end)
                start = end
                count = tokens[end...i].map(\.count).reduce(0, +)
                sentenceEnd = nil
                if count > stretchTokens, i > start {
                    out.append(start..<i)
                    start = i
                    count = tokens[i].count
                }
            }
            if endsSentence(words[i]) { sentenceEnd = i + 1 }
        }
        out.append(start..<tokens.count)
        return out
    }

    static func cleaned(_ words: [String], probabilities: [Float], kept: (Int) -> Bool) -> [Int: String] {
        var going = Set(words.indices.filter { probabilities[$0] > threshold && !kept($0) && mayGo(words, $0) })
        while true {
            let before = going
            for i in going where modals.contains(key(words[i])) {
                if !going.contains(where: { says.contains(key(words[$0])) && abs($0 - i) <= 3 }) { going.remove(i) }
            }
            for i in going.sorted().reversed() {
                let k = key(words[i])
                if pronouns.contains(k) && words[i].last?.isLetter == true && !going.contains(i + 1)
                    && (i + 1 == words.count || key(words[i + 1]) != k)
                {
                    going.remove(i)
                }
            }
            for phrase in phrases where phrase.count <= words.count {
                for i in 0...(words.count - phrase.count) {
                    let span = i..<i + phrase.count
                    if zip(span, phrase).allSatisfy({ key(words[$0]) == $1 }), !span.allSatisfy(going.contains) {
                        going.subtract(span)
                    }
                }
            }
            let staying = words.indices.filter { !going.contains($0) }
            for (n, i) in staying.enumerated() where !endsSentence(words[i]) {
                let next = n + 1 < staying.count ? staying[n + 1] : words.count
                if let end = (i + 1..<next).last(where: { endsSentence(words[$0]) }),
                    words[end].hasSuffix("?") || unfinished.contains(key(words[i]))
                {
                    going.subtract(i + 1...end)
                }
            }
            if going == before { break }
        }
        let gone = going.sorted()
        guard gone.count < words.count else { return [:] }
        var out = Dictionary(uniqueKeysWithValues: gone.map { ($0, "") })
        let staying = words.indices.filter { out[$0] == nil }
        func form(_ i: Int) -> String { out[i] ?? words[i] }
        for (n, i) in (staying + [words.count]).enumerated() {
            let previous = n > 0 ? staying[n - 1] : nil
            let gap = (previous.map { $0 + 1 } ?? 0)..<i
            guard !gap.isEmpty else { continue }
            if let previous, let mark = words[gap].last(where: endsSentence)?.last, !endsSentence(form(previous)) {
                out[previous] = String(form(previous).reversed().drop { ",;:".contains($0) }.reversed()) + String(mark)
            } else if let previous, i < words.count, words[gap].contains(where: { $0.hasSuffix(",") }),
                clauseOpeners.contains(key(words[i])), case let k = key(words[previous]),
                !clauseOpeners.contains(k), !conjunctions.contains(k), form(previous).last?.isPunctuation == false
            {
                out[previous] = form(previous) + ","
            }
            if i < words.count, previous.map({ endsSentence(form($0)) }) ?? true, let first = words[i].first, first.isLowercase {
                out[i] = first.uppercased() + words[i].dropFirst()
            }
        }
        return out
    }

    static func mayGo(_ words: [String], _ i: Int) -> Bool {
        let k = key(words[i])
        if negations.contains(k) || k.hasPrefix("kein") || k.contains(where: \.isNumber) { return false }
        if words[i].first?.isUppercase == true, i > 0, !endsSentence(words[i - 1]) { return false }
        return true
    }

    static func key(_ word: String) -> String {
        String(word.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    private static func endsSentence(_ word: String) -> Bool { word.last.map(".?!".contains) == true }

    static let negations: Set = ["nicht", "nichts", "nie", "niemals", "niemand", "nein", "nee"]
    static let modals = Set("""
        kann können konnte konnten muss müssen musste mussten soll sollen sollte sollten würde würden darf dürfen \
        durfte möchte möchten will wollen wollte wollten
        """.split(separator: " ").map(String.init))
    static let says: Set = ["sagen", "sage", "sag", "gesagt"]
    static let pronouns: Set = ["ich", "du", "er", "sie", "es", "wir", "ihr", "man"]
    static let phrases = [
        "das heißt", "muss ich sagen", "was weiß ich", "sag ich mal", "sage ich mal", "wie gesagt", "ich meine",
    ].map { $0.split(separator: " ").map(String.init) }
    static let clauseOpeners = Set("""
        dass daß weil ob wo was wie wenn als obwohl obgleich damit während bevor nachdem sodass falls warum wieso \
        weshalb wer wem wen wessen wohin woher womit worauf worüber wofür woran wodurch welche welcher welches welchen \
        welchem seitdem sobald solange indem sondern
        """.split(separator: " ").map(String.init))
    static let conjunctions: Set = ["und", "oder", "aber", "denn", "sondern"]
    static let unfinished = Set("""
        und oder aber sondern denn weil dass daß ob wenn als wie obwohl während bevor nachdem damit sodass falls \
        der die den dem des eine einen einem einer eines diese dieser dieses diesen diesem \
        im am vom zum zur beim ins fürs für von ohne gegen zwischen wegen nicht
        """.split(separator: " ").map(String.init))
}
