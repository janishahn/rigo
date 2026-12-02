import CohereTranscribe
import Foundation
import NaturalLanguage

/// Cohere Transcribe, a larger speech model (2B parameters, in MLX at 8 bits), transcribes again the stretches of the
/// recording where Apple heard Parakeet's words most differently, and its words replace Parakeet's there. It is wrong
/// less often where the audio is hard: on the benchmark's sample of public interviews (3.3 hours), the WER goes from
/// 16.2 to 14.8 %, from 19.9 to 18.5 on oral history recorded far from the speakers. Clean recordings have fewer such
/// stretches and change little: on the interview test set, 6.3 to 6.2 %. On an M3 it adds about 1.8 minutes per hour of
/// that sample and 3.8 GB of memory while it runs.
enum Cohere {
    /// With Apple's words (`SecondOpinion`), stretches where at least this many of Apple's words per word of ours are
    /// missing from ours or different (`edits`) are transcribed again: 44 % of the time of the public interview
    /// sample's stretches. Words of ours that Apple left out do not count: it leaves out words Parakeet has right in
    /// crosstalk and fast speech, and Cohere, sent there, leaves them out too. Counting them, at 0.155, the interview
    /// test set went from 6.3 to 6.7 % instead of 6.2. At 0.08, which takes 53 %, the interview test set and the
    /// public sample come out a little worse (6.22 and 14.80 % against 6.16 and 14.78), the phone conversations a
    /// little better (12.13 and 14.00 against 12.22 and 14.07).
    static let disagreeing = 0.09
    /// Without them, stretches whose words have a mean confidence below this: 40 % of the time of the sample's
    /// stretches, with a WER of 15.2 %. Where Apple heard differently tells better where Cohere helps: at 0.95, which
    /// takes 44 % as Apple's words do, it is 15.1 % against their 14.8.
    static let below: Float = 0.9457
    /// The languages of both models.
    static let languages: Set<String> = ["en", "fr", "de", "es", "it", "pt", "nl", "pl", "el"]
    /// Words Cohere now and then puts between those it hears, as labels from its training data: "Input transcript
    /// corrected:", "Output transcript:".
    static let labels = [["input", "transcript", "corrected"], ["output", "transcript"]]

    /// The stretches of words that Cohere takes in one piece: up to 30 s each, cut at the longest pause after 15 s.
    static func stretches(_ words: [Transcript.Word]) -> [Range<Int>] {
        var stretches: [Range<Int>] = []
        var a = 0
        while a < words.count {
            var b = a + 1
            while b < words.count, words[b].end - words[a].start < 30 { b += 1 }
            if b < words.count {
                let later = (a + 1..<b).filter { words[$0 - 1].end - words[a].start >= 15 }
                b = later.max { words[$0].start - words[$0 - 1].end < words[$1].start - words[$1 - 1].end } ?? b
            }
            stretches.append(a..<b)
            a = b
        }
        return stretches
    }

    /// The stretches Parakeet is least sure of: by where Apple heard differently when it heard words, otherwise by
    /// Parakeet's confidence. Words are compared without case and punctuation, Apple's in the audio Cohere would hear.
    static func unsure(_ words: [Transcript.Word], heard: [SecondOpinion.Word]?) -> [Range<Int>] {
        stretches(words).filter { stretch in
            guard let heard, !heard.isEmpty else { return words[stretch].map(\.confidence).reduce(0, +) / Float(stretch.count) < below }
            let (from, to) = clip(stretch, of: words)
            let ours = words[stretch].map { key($0.text) }.filter { !$0.isEmpty }
            let theirs = heard.filter { (from..<to).contains(($0.start + $0.end) / 2) }.map { key($0.text) }
                .filter { !$0.isEmpty }
            return Double(edits(ours, theirs)) / Double(max(ours.count, 1)) >= disagreeing
        }
    }

    /// The fewest words to insert or replace to turn one list into the other, where removing words is free: the words
    /// of the second that the first lacks or has differently.
    static func edits(_ a: [String], _ b: [String]) -> Int {
        var previous = Array(0...b.count)
        for x in a {
            var current = [0]
            for (j, y) in b.enumerated() {
                current.append(min(previous[j + 1], current[j] + 1, previous[j] + (x == y ? 0 : 1)))
            }
            previous = current
        }
        return previous[b.count]
    }

    /// The audio of a stretch Cohere hears, in seconds: halfway to the words around it, but at most a second beyond
    /// its own.
    static func clip(_ stretch: Range<Int>, of words: [Transcript.Word]) -> (from: Double, to: Double) {
        let first = words[stretch.lowerBound], last = words[stretch.upperBound - 1]
        let before = stretch.lowerBound > 0 ? words[stretch.lowerBound - 1].end : 0
        let after = stretch.upperBound < words.count ? words[stretch.upperBound].start : .infinity
        return (max((before + first.start) / 2, first.start - 1), min((last.end + after) / 2, last.end + 1))
    }

    /// The language of the words, if Cohere knows it.
    static func language(of words: [Transcript.Word]) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words.prefix(2000).map(\.text).joined(separator: " "))
        return recognizer.dominantLanguage.map(\.rawValue).flatMap { languages.contains($0) ? $0 : nil }
    }

    /// The words with Cohere's in place of those of the stretches, at their edges in our form (`edges`), reporting
    /// the fraction of the stretches' time done. Each stretch's audio is its `clip`. Cancelling the calling task stops
    /// it within a stretch.
    static func retranscribe(
        _ words: [Transcript.Word], stretches: [Range<Int>], samples: [Float], language: String,
        model: CohereTranscribeModel, progress: (Double) -> Void
    ) throws -> [Transcript.Word] {
        let total = stretches.map { words[$0.upperBound - 1].end - words[$0.lowerBound].start }.reduce(0, +)
        var done = 0.0
        var out: [Transcript.Word] = []
        var kept = 0
        var replaced: [(words: Range<Int>, ours: ArraySlice<Transcript.Word>)] = []
        for stretch in stretches {
            try Task.checkCancellation()
            let first = words[stretch.lowerBound], last = words[stretch.upperBound - 1]
            let (from, to) = clip(stretch, of: words)
            let audio = Array(samples[min(samples.count, Int(from * 16000))..<min(samples.count, Int(to * 16000))])
            out += words[kept..<stretch.lowerBound]
            let theirs = replacing(
                words[stretch], with: unlabelled(model.words(of: audio, language: language)), from: from, to: to)
            if theirs.map(\.text) != words[stretch].map(\.text) {
                replaced.append((out.count..<out.count + theirs.count, words[stretch]))
            }
            out += theirs
            kept = stretch.upperBound
            done += last.end - first.start
            progress(done / max(total, 1))
        }
        return edges(out + words[kept...], replaced: replaced)
    }

    /// The words with the edges of the stretches Cohere `replaced` in our form. Cohere hears each stretch alone and
    /// writes it as a sentence, with a capital first and a sentence's end last, where the stretch often starts or
    /// ends within one. So a stretch's first word takes the case of our first letter where we have the word too.
    /// Then its last word takes our punctuation after it where we have the word too, unless Cohere ends a sentence
    /// there and the word after does not start in lowercase; where we don't, Cohere's sentence end before a lowercase
    /// word goes. On the benchmark's interviews and public sample, the references judge 134 of these changes, and
    /// 122 of them right.
    static func edges(
        _ words: [Transcript.Word], replaced: [(words: Range<Int>, ours: ArraySlice<Transcript.Word>)]
    ) -> [Transcript.Word] {
        var words = words
        // Our word, where we have the word too: it keeps our time.
        let ours = { (i: Int, stretch: ArraySlice<Transcript.Word>) in
            words[i].retranscribed ? nil : stretch.first { $0.start == words[i].start && $0.end == words[i].end }
        }
        for stretch in replaced where !stretch.words.isEmpty {
            let i = stretch.words.lowerBound
            if let our = ours(i, stretch.ours), let mine = our.text.first(where: Sentence.isLetterOrNumber),
                let index = words[i].text.firstIndex(where: Sentence.isLetterOrNumber)
            {
                let first = words[i].text[index]
                let form = mine.isUppercase ? first.uppercased() : first.lowercased()
                words[i].text.replaceSubrange(index...index, with: form)
            }
        }
        for stretch in replaced where !stretch.words.isEmpty {
            let i = stretch.words.upperBound - 1
            let nextIsLowercase = i + 1 < words.count && Sentence.startsLowercase(words[i + 1].text)
            let ends = Sentence.ends(words[i].text)
            if ends && !nextIsLowercase { continue }
            if let our = ours(i, stretch.ours) {
                words[i].text = Sentence.withoutTrailing(words[i].text) + Sentence.trailing(our.text)
            } else if ends {
                words[i].text = Sentence.withoutTrailing(words[i].text)
            }
        }
        return words
    }

    /// Cohere's words for a stretch of ours from `from` to `to`, with times. A word that both have, compared without
    /// case and punctuation, keeps our time and confidence; the others share the time of the words they replace, or
    /// the gap they fill, by their letters, and have Cohere's confidence; they are `retranscribed`.
    static func merge(
        _ ours: ArraySlice<Transcript.Word>, _ theirs: [(text: String, probability: Float)], from: Double, to: Double
    ) -> [Transcript.Word] {
        let ours = Array(ours)
        let a = ours.map { key($0.text) }, b = theirs.map { key($0.text) }
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        var out: [Transcript.Word] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            let i0 = i, j0 = j
            while i < a.count, removed.contains(i) { i += 1 }
            while j < b.count, inserted.contains(j) { j += 1 }
            if i == i0 && j == j0 {
                var word = ours[i]
                word.text = theirs[j].text
                out.append(word)
                i += 1
                j += 1
                continue
            }
            guard j > j0 else { continue }
            // Words of ours replaced, or else the gap between the words around, which is none where they overlap.
            let end = i > i0 ? ours[i - 1].end : i < ours.count ? ours[i].start : to
            let start = min(i > i0 ? ours[i0].start : out.last?.end ?? from, end)
            let letters = theirs[j0..<j].map { Double(max(1, $0.text.count)) }
            let step = max(0, end - start) / letters.reduce(0, +)
            var time = start
            for (word, length) in zip(theirs[j0..<j], letters) {
                out.append(Transcript.Word(
                    text: word.text, start: time, end: time + length * step, confidence: word.probability, speaker: 0,
                    retranscribed: true))
                time += length * step
            }
        }
        return out
    }

    /// Cohere's words for a stretch of ours (`merge`), or ours where Cohere runs in a loop that ours do not have, or
    /// has fewer than nine in ten of our words: where a speaker says a sentence again and Cohere writes it once, or it
    /// stops before the last sentence. On the benchmark's phone conversations one stretch ran in a loop whose 173
    /// words would add a point to the WER; too few words, 3 stretches of the phone conversations and 16 of the public
    /// sample, where keeping ours takes the WER from 12.50 to 12.22 % and from 14.80 to 14.78.
    static func replacing(
        _ ours: ArraySlice<Transcript.Word>, with theirs: [(text: String, probability: Float)], from: Double, to: Double
    ) -> [Transcript.Word] {
        let count = { (texts: [String]) in texts.filter { !key($0).isEmpty }.count }
        guard loops(theirs.map(\.text)).isSubset(of: loops(ours.map(\.text))),
            10 * count(theirs.map(\.text)) >= 9 * count(ours.map(\.text))
        else { return Array(ours) }
        return merge(ours, theirs, from: from, to: to)
    }

    /// The pairs of words that come four times in a row, compared without case and punctuation.
    static func loops(_ texts: [String]) -> Set<[String]> {
        let keys = texts.map(key).filter { !$0.isEmpty }
        return Set((0..<max(keys.count - 7, 0)).compactMap { i in
            let pair = Array(keys[i..<i + 2])
            return Array(keys[i..<i + 8]) == pair + pair + pair + pair ? pair : nil
        })
    }

    /// Cohere's words without its `labels`.
    static func unlabelled(_ words: [(text: String, probability: Float)]) -> [(text: String, probability: Float)] {
        var out: [(text: String, probability: Float)] = []
        var i = 0
        while i < words.count {
            if let label = labels.first(where: { words[i...].prefix($0.count).map { key($0.text) } == $0 }) {
                i += label.count
            } else {
                out.append(words[i])
                i += 1
            }
        }
        return out
    }

    /// A word's letters and digits in lower case.
    private static func key(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }
}
