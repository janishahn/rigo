import AVFoundation
import Foundation
import NaturalLanguage
import Speech

/// A second recognizer's view of a recording: Apple's, on this Mac (the Speech framework's `SpeechTranscriber`). It is
/// less accurate than Parakeet but wrong in other places. On the interview test set, where Parakeet is unsure of a
/// word and Apple heard the same, Parakeet is right 94 % of the time; where Apple heard something else, Parakeet is
/// wrong about half the time, and Apple often has the right word.
public enum SecondOpinion {
    /// A word Apple heard, with its time in seconds.
    public struct Word: Sendable {
        public var text: String
        public var start: Double
        public var end: Double
    }

    /// Where Apple hears the recording differently from `words`, or nil when it does not know their language. The
    /// system downloads Apple's model for the language the first time. Reports the fraction of the recording heard;
    /// cancelling the calling task stops it.
    public static func alternatives(
        of audio: URL, words: [Transcript.Word], progress: @escaping @Sendable (Double) -> Void
    ) async throws -> [Transcript.Alternative]? {
        guard let locale = await locale(of: words) else { return nil }
        return alternatives(words, try await self.words(of: audio, locale: locale, progress: progress))
    }

    /// Apple's locale for the language of the words, if it has one.
    static func locale(of words: [Transcript.Word]) async -> Locale? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(words.prefix(2000).map(\.text).joined(separator: " "))
        guard let language = recognizer.dominantLanguage else { return nil }
        return await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language.rawValue))
    }

    static func words(of audio: URL, locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
        -> [Word]
    {
        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        let file = try AVAudioFile(forReading: audio)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let collector = Task {
            var tokens: [Word] = []
            for try await result in transcriber.results {
                for run in result.text.runs {
                    guard let range = run.audioTimeRange else { continue }
                    tokens.append(Word(
                        text: String(result.text[run.range].characters), start: range.start.seconds,
                        end: range.end.seconds))
                }
                progress(min(1, result.range.end.seconds / max(duration, 1)))
            }
            return tokens
        }
        do {
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            throw error
        }
        // Apple's pieces of words: a piece that starts with a space starts a word.
        var words: [Word] = []
        for token in try await collector.value {
            if token.text.first?.isWhitespace == true || words.isEmpty {
                words.append(Word(text: token.text.trimmingCharacters(in: .whitespaces), start: token.start, end: token.end))
            } else {
                words[words.count - 1].text += token.text
                words[words.count - 1].end = token.end
            }
        }
        return words.filter { !$0.text.isEmpty }
    }

    /// Where Apple's words differ from ours: our words of each difference with what Apple heard there. Words are
    /// compared without case, punctuation and hyphens, and a run of words is the same as another with the same
    /// letters, so "Home-Office", "Homeoffice" and "Home Office" agree.
    static func alternatives(_ ours: [Transcript.Word], _ theirs: [Word]) -> [Transcript.Alternative] {
        var out: [Transcript.Alternative] = []
        var start = 0, j = 0
        while start < ours.count {
            // Stretches of our words that end at a pause, so that no word of Apple's lies across two of them.
            var end = start + 1
            while end < ours.count, end - start < 400, end - start < 50 || ours[end].start - ours[end - 1].end < 0.3 {
                end += 1
            }
            let cut = end < ours.count ? (ours[end - 1].end + ours[end].start) / 2 : .infinity
            var k = j
            while k < theirs.count, (theirs[k].start + theirs[k].end) / 2 < cut { k += 1 }
            out += differences(ours[start..<end].map(\.text), from: start, theirs[j..<k].map(\.text))
            start = end
            j = k
        }
        return out
    }

    /// The differences of two stretches of words, ours starting at word `offset`.
    private static func differences(_ ours: [String], from offset: Int, _ theirs: [String]) -> [Transcript.Alternative] {
        let a = ours.map(key), b = theirs.map(key)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in b.difference(from: a) {
            switch change {
            case .remove(let i, _, _): removed.insert(i)
            case .insert(let j, _, _): inserted.insert(j)
            }
        }
        // The words both have pair up in order; the words between two pairs are a difference.
        var out: [Transcript.Alternative] = []
        var i = 0, j = 0
        while i < a.count || j < b.count {
            let i0 = i, j0 = j
            while i < a.count, removed.contains(i) { i += 1 }
            while j < b.count, inserted.contains(j) { j += 1 }
            if i == i0 && j == j0 {
                i += 1
                j += 1
            } else if i > i0, a[i0..<i].joined() != b[j0..<j].joined() {
                out.append(Transcript.Alternative(
                    words: offset + i0..<offset + i, text: theirs[j0..<j].joined(separator: " ")))
            }
        }
        return out
    }

    /// A word's letters and digits in lower case.
    private static func key(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }
}
