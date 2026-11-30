import AVFoundation
import AppKit
import Foundation
import NaturalLanguage
import Speech

/// A second recognizer's view of a recording: Apple's, on this Mac (the Speech framework's `SpeechTranscriber`). It is
/// less accurate than Parakeet but wrong in other places. On the interview test set, where Parakeet is unsure of a
/// word and Apple heard the same, Parakeet is right 94 % of the time; where Apple heard something else, Parakeet is
/// wrong about half the time, and Apple often has the right word.
public enum SecondOpinion {
    /// A word Apple heard, with its time in seconds and Apple's confidence in it from 0 to 1, the lowest of its pieces.
    public struct Word: Sendable {
        public var text: String
        public var start: Double
        public var end: Double
        public var confidence: Float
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
            locale: locale, transcriptionOptions: [], reportingOptions: [],
            attributeOptions: [.audioTimeRange, .transcriptionConfidence])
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
                    guard let range = run.audioTimeRange, let confidence = run.transcriptionConfidence else { continue }
                    tokens.append(Word(
                        text: String(result.text[run.range].characters), start: range.start.seconds,
                        end: range.end.seconds, confidence: Float(confidence)))
                }
                progress(min(1, result.range.end.seconds / max(duration, 1)))
            }
            return tokens
        }
        do {
            // The analyzer goes on reading the file when its task is cancelled.
            try await withTaskCancellationHandler {
                if let last = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
            } onCancel: {
                Task { await analyzer.cancelAndFinishNow() }
            }
            try Task.checkCancellation()
        } catch {
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            throw error
        }
        // Apple's pieces of words: a piece that starts with a space starts a word.
        var words: [Word] = []
        for token in try await collector.value {
            if token.text.first?.isWhitespace == true || words.isEmpty {
                var word = token
                word.text = token.text.trimmingCharacters(in: .whitespaces)
                words.append(word)
            } else {
                words[words.count - 1].text += token.text
                words[words.count - 1].end = token.end
                words[words.count - 1].confidence = min(words[words.count - 1].confidence, token.confidence)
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
            out += differences(ours[start..<end].map(\.text), from: start, Array(theirs[j..<k]))
            start = end
            j = k
        }
        return out
    }

    /// The differences of two stretches of words, ours starting at word `offset`.
    private static func differences(_ ours: [String], from offset: Int, _ theirs: [Word]) -> [Transcript.Alternative] {
        let a = ours.map(key), b = theirs.map { key($0.text) }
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
                    words: offset + i0..<offset + i, text: theirs[j0..<j].map(\.text).joined(separator: " "),
                    confidence: theirs[j0..<j].map(\.confidence).min()))
            }
        }
        return out
    }

    /// The differences, each with whether the system spell checker rejects one of our words in it; as they are where
    /// it has no dictionary for the language. A word it rejects is often one the recognizer made up ("rosisch"), but
    /// dialect forms ("nich", "ooch") count too.
    @MainActor static func checkingSpelling(
        _ alternatives: [Transcript.Alternative], of words: [Transcript.Word], locale: Locale
    ) async -> [Transcript.Alternative] {
        let checker = NSSpellChecker.shared
        guard let language = locale.language.languageCode?.identifier, checker.availableLanguages.contains(language)
        else { return alternatives }
        await checker.loadWords(of: language)
        guard !Task.isCancelled else { return alternatives }
        return alternatives.map { alternative in
            var alternative = alternative
            let text = words[alternative.words].map(\.text).joined(separator: " ")
            alternative.misspelled =
                checker.checkSpelling(
                    of: text, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
                ).location != NSNotFound
            return alternative
        }
    }

    /// A word's letters and digits in lower case.
    private static func key(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)))
    }
}

extension NSSpellChecker {
    /// Waits, at most 10 s, until the spell checker's service has loaded all its words of the language. It loads most
    /// of them, names and colloquial forms among them, in the background when it first checks a language, and
    /// rejects them until then; a check it does not answer within 0.4 s counts as accepted. macOS stops the service
    /// when memory runs short, as while Cohere runs, so it often starts afresh. Completions are answered from those
    /// words, loaded first, so it is asked for them every 50 ms until it answers; cancelling the calling task stops the
    /// wait. Some languages never answer, French and Italian among them on macOS 27, and wait the full 10 s.
    @MainActor public func loadWords(of language: String) async {
        let deadline = ContinuousClock.now + .seconds(10)
        while !hasLoadedWords(of: language), ContinuousClock.now < deadline {
            guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return }
        }
    }

    /// `loadWords(of:)` for a caller that cannot wait for it: it blocks the thread meanwhile.
    public func loadWordsBlocking(of language: String) {
        let deadline = ContinuousClock.now + .seconds(10)
        while !hasLoadedWords(of: language), ContinuousClock.now < deadline { Thread.sleep(forTimeInterval: 0.05) }
    }

    private func hasLoadedWords(of language: String) -> Bool {
        !(completions(
            forPartialWordRange: NSRange(location: 0, length: 0), in: "", language: language, inSpellDocumentWithTag: 0
        ) ?? []).isEmpty
    }
}
