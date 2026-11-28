import Foundation

/// Cleans up a transcript for reading: a word tagger (`Tagger`, fine-tuned for this) gives each word the probability
/// that it is a filler, a repetition, part of a restarted sentence or an empty phrase, and the likely ones go, apart
/// from words that change what is said. Nothing is added or reworded, so the words keep their times, and "Show
/// original transcript" shows what was said. Where words went, the next word starts its sentence with a capital, and
/// a sentence's end that went moves to the word before.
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
    /// goes, and the new form of a word whose capital or sentence end changes with it. Words that are `kept` or that
    /// `mayGo` refuses stay, and nothing goes where all would.
    static func cleaned(_ words: [String], probabilities: [Float], kept: (Int) -> Bool) -> [Int: String] {
        let gone = words.indices.filter { probabilities[$0] > threshold && !kept($0) && mayGo(words, $0) }
        guard gone.count < words.count else { return [:] }
        var out = Dictionary(uniqueKeysWithValues: gone.map { ($0, "") })
        let staying = words.indices.filter { out[$0] == nil }
        func form(_ i: Int) -> String { out[i] ?? words[i] }
        // Each word that stays, and the paragraph's end, after the words that went before it.
        for (n, i) in (staying + [words.count]).enumerated() {
            let previous = n > 0 ? staying[n - 1] : nil
            let gap = (previous.map { $0 + 1 } ?? 0)..<i
            guard let last = gap.last else { continue }
            if let previous, let mark = words[last].last, ".?!".contains(mark), !endsSentence(form(previous)) {
                out[previous] = String(form(previous).reversed().drop { ",;:".contains($0) }.reversed()) + String(mark)
            }
            if i < words.count, previous.map({ endsSentence(form($0)) }) ?? true, let first = words[i].first, first.isLowercase {
                out[i] = first.uppercased() + words[i].dropFirst()
            }
        }
        return out
    }

    /// Whether a word may go: never a negation, a number or a capital within a sentence (a noun or a name), and a
    /// modal verb only next to a form of "sagen" ("muss ich sagen"), where the phrase goes.
    static func mayGo(_ words: [String], _ i: Int) -> Bool {
        let k = key(words[i])
        if negations.contains(k) || k.hasPrefix("kein") || k.contains(where: \.isNumber) { return false }
        if words[i].first?.isUppercase == true, i > 0, !endsSentence(words[i - 1]) { return false }
        guard modals.contains(k) else { return true }
        return (words[max(0, i - 3)..<i] + words[(i + 1)..<min(words.count, i + 4)]).contains { says.contains(key($0)) }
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
}
