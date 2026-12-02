import Foundation

/// Cleans up a transcript for reading: a word tagger (`Tagger`, fine-tuned for this) gives each word the probability
/// that it is a filler, a repetition, part of a restarted sentence or an empty phrase, and the likely ones go, apart
/// from words that change what is said. Nothing is added or reworded, so the words keep their times, and "Show
/// original transcript" shows what was said. Where words went, the next word starts its sentence with a capital, a
/// sentence's end that went moves to the word before, and so does a comma before a subordinate clause.
enum Cleanup {
    /// The fine-tuning: LoRA factors (rank 64) of the model's linear layers, and the head and classifier.
    static let adapter = Bundle.module.url(forResource: "Cleanup", withExtension: "safetensors")!
    /// Above this probability a word goes: about 85 % of the words left out are ones the teacher left out, and 1 % of
    /// the words it kept go.
    static let threshold: Float = 0.7
    /// The model was trained on paragraphs of up to about 200 tokens.
    static let stretchTokens = 198

    /// The cleanup of the transcript's paragraphs (`Transcript.cleanup`), reporting the fraction of words done. Words
    /// of pending dictionary matches and words marked uncertain stay, as does every paragraph that would lose all its
    /// words; where Apple heard nothing, the words are often a repetition, and may go. Cancelling the calling task
    /// stops it within a stretch.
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

    /// The words that stay whatever the model gives: of pending dictionary matches, and marked uncertain, except
    /// where Apple heard nothing.
    static func kept(in transcript: Transcript) -> Set<Int> {
        var kept = Set<Int>()
        for match in transcript.matches where match.state == .pending { kept.formUnion(match.words) }
        if let alternatives = transcript.alternatives {
            for alternative in alternatives
            where alternative.state == .pending && !alternative.text.isEmpty && transcript.needsCheck(alternative) {
                kept.formUnion(alternative.words)
            }
        } else {
            kept.formUnion(transcript.words.indices.filter { transcript.isUncertain($0) })
        }
        return kept
    }

    /// A paragraph's words, with their tokens, cut into stretches of whole sentences, or of words where a sentence is
    /// too long, of up to `stretchTokens` tokens; a word longer than that is a stretch of its own.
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
                // The rest of the sentence may still be too long: then it is cut before this word.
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

    /// What goes of a paragraph's `words`, given each one's probability of going: an empty text for each word that
    /// goes, and the new form of a word whose capital, sentence end or comma changes with it. Words that are `kept` or
    /// that `mayGo` refuses stay, and nothing goes where all would. A modal verb goes only with a form of "sagen" near
    /// it ("muss ich sagen"), a subject pronoun only with the word after it ("ich meine"), unless a punctuation mark
    /// ends it or that word repeats it, and a set phrase ("das heißt") only as a whole. Words that carry a sentence's
    /// end stay where the end would move as a "?" or onto a word a sentence rarely ends on (`unfinished`).
    static func cleaned(_ words: [String], probabilities: [Float], kept: (Int) -> Bool) -> [Int: String] {
        var going = Set(words.indices.filter { probabilities[$0] > threshold && !kept($0) && mayGo(words, $0) })
        // Each rule only keeps words, which can undo what another let go: "ich" before a kept "das heißt".
        while true {
            let before = going
            for i in going where modals.contains(key(words[i])) {
                if !going.contains(where: { says.contains(key(words[$0])) && abs($0 - i) <= 3 }) { going.remove(i) }
            }
            // From the end, so that whether the word after a pronoun goes is already settled: "er es verstanden".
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
            // A sentence's end that would move stays on its words when it is a "?", which often belonged to a tag
            // ("…, ne?"), or when the word before would end the sentence unfinished ("weil." for "weil halt.").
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
        // Each word that stays, and the paragraph's end, after the words that went before it.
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
                // "ist einfach, dass": "ist, dass"; but not "und ja, dass" or "was war, was", the start of a clause.
                out[previous] = form(previous) + ","
            }
            if i < words.count, previous.map({ endsSentence(form($0)) }) ?? true, let first = words[i].first, first.isLowercase {
                out[i] = first.uppercased() + words[i].dropFirst()
            }
        }
        return out
    }

    /// Whether a word may go: never a negation, a number or a capital within a sentence (a noun or a name).
    static func mayGo(_ words: [String], _ i: Int) -> Bool {
        let k = key(words[i])
        if negations.contains(k) || k.hasPrefix("kein") || k.contains(where: \.isNumber) { return false }
        if words[i].first?.isUppercase == true, i > 0, !endsSentence(words[i - 1]) { return false }
        return true
    }

    /// A word's letters and digits in lower case.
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
    /// Phrases that go whole or not at all: half of one reads as broken ("Das ich bin auch").
    static let phrases = [
        "das heißt", "muss ich sagen", "was weiß ich", "sag ich mal", "sage ich mal", "wie gesagt", "ich meine",
    ].map { $0.split(separator: " ").map(String.init) }
    /// Words that open a subordinate clause, which takes a comma before it.
    static let clauseOpeners = Set("""
        dass daß weil ob wo was wie wenn als obwohl obgleich damit während bevor nachdem sodass falls warum wieso \
        weshalb wer wem wen wessen wohin woher womit worauf worüber wofür woran wodurch welche welcher welches welchen \
        welchem seitdem sobald solange indem sondern
        """.split(separator: " ").map(String.init))
    static let conjunctions: Set = ["und", "oder", "aber", "denn", "sondern"]
    /// Words a sentence rarely ends on: conjunctions, articles and prepositions that are no verb particle, and
    /// "nicht". Pronouns, "das", "so" and particles such as "an" or "mit" end sentences often ("Das fängt an.").
    static let unfinished = Set("""
        und oder aber sondern denn weil dass daß ob wenn als wie obwohl während bevor nachdem damit sodass falls \
        der die den dem des eine einen einem einer eines diese dieser dieses diesen diesem \
        im am vom zum zur beim ins fürs für von ohne gegen zwischen wegen nicht
        """.split(separator: " ").map(String.init))
}
