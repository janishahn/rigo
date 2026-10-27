import CohereTranscribe
import Foundation
import NaturalLanguage

/// Cohere Transcribe, a larger speech model (2B parameters, in MLX at 8 bits), transcribes again the stretches of the
/// recording Parakeet is least sure of, and its words replace Parakeet's there. It is wrong less often where the audio
/// is hard: on the benchmark's sample of public interviews (3.3 hours), the WER goes from 17.6 to 15.4 %, from 21.6 to
/// 19.2 on oral history recorded far from the speakers; clean recordings have few such stretches and stay as they
/// were. On an M3 it adds about 2.5 minutes per hour of that sample and 3.6 GB of memory while it runs.
enum Cohere {
    /// Stretches whose words have a mean confidence below this are transcribed again: 40 % of those of the public
    /// interview sample.
    static let below: Float = 0.912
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

    /// The stretches Parakeet is least sure of.
    static func unsure(_ words: [Transcript.Word]) -> [Range<Int>] {
        stretches(words).filter { stretch in
            words[stretch].map(\.confidence).reduce(0, +) / Float(stretch.count) < below
        }
    }

    /// The language of the words, if Cohere knows it.
    static func language(of words: [Transcript.Word]) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words.prefix(2000).map(\.text).joined(separator: " "))
        return recognizer.dominantLanguage.map(\.rawValue).flatMap { languages.contains($0) ? $0 : nil }
    }

    /// The words with Cohere's in place of those of the stretches, reporting the fraction of the stretches' time done.
    /// Each stretch's audio reaches halfway to the words around it, but at most a second beyond its own. Cancelling the
    /// calling task stops it within a stretch.
    static func retranscribe(
        _ words: [Transcript.Word], stretches: [Range<Int>], samples: [Float], language: String,
        model: CohereTranscribeModel, progress: (Double) -> Void
    ) throws -> [Transcript.Word] {
        let total = stretches.map { words[$0.upperBound - 1].end - words[$0.lowerBound].start }.reduce(0, +)
        var done = 0.0
        var out: [Transcript.Word] = []
        var kept = 0
        for stretch in stretches {
            try Task.checkCancellation()
            let first = words[stretch.lowerBound], last = words[stretch.upperBound - 1]
            let before = stretch.lowerBound > 0 ? words[stretch.lowerBound - 1].end : 0
            let after = stretch.upperBound < words.count ? words[stretch.upperBound].start : .infinity
            let from = max((before + first.start) / 2, first.start - 1)
            let to = min((last.end + after) / 2, last.end + 1)
            let clip = Array(samples[min(samples.count, Int(from * 16000))..<min(samples.count, Int(to * 16000))])
            out += words[kept..<stretch.lowerBound]
            out += merge(words[stretch], unlabelled(model.words(of: clip, language: language)), from: from, to: to)
            kept = stretch.upperBound
            done += last.end - first.start
            progress(done / max(total, 1))
        }
        return out + words[kept...]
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
            // Words of ours replaced, or else the gap between the words around.
            let start = i > i0 ? ours[i0].start : out.last?.end ?? from
            let end = i > i0 ? ours[i - 1].end : i < ours.count ? ours[i].start : to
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

enum CohereError: LocalizedError {
    /// The server did not answer a download with the file asked for.
    case download(URL, status: Int)

    var errorDescription: String? {
        switch self {
        case .download(let url, let status):
            "Cohere Transcribe could not be downloaded: \(url.host() ?? "the server") answered with status \(status)."
        }
    }
}
