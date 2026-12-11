import Foundation
import MLX

public enum CohereTranscribe2Error: Error {
    case badTokenizer(URL)
    case badConfig(String)
    case missingWeight(String)
    case notAnMLProgram(URL)
    case notOnNeuralEngine(URL, operations: Int)
    case missingOutput(String)
    case unexpectedInput(String)
    case unexpectedOutputType
    case vocabularyMismatch(encoder: Int, tokenizer: Int)
    case pieceOutsideCTCVocabulary(String)
    case tooFewFramesForCTC
    case noBoundaryPlacement
    case unsupportedLanguage(String)
    case noEncoderOutputKept
    case encoderReleased
    case noSuchWindow(Int)
}

public final class Engine {
    public enum Mode: String, Sendable {
        case verbatim, clean
    }

    public static let languages: Set<String> = [
        "ar", "de", "el", "en", "es", "fr", "it", "ja", "ko", "nl", "pl", "pt", "vi", "zh",
    ]

    public struct EncoderFiles: Sendable {
        public let chunks: [URL]
        public let ctcScale: Float

        public init(chunks: [URL], ctcScale: Float) {
            self.chunks = chunks
            self.ctcScale = ctcScale
        }

        public static func nano(in directory: URL) -> EncoderFiles {
            EncoderFiles(chunks: [directory.appendingPathComponent("nano_fp16.mlmodelc")], ctcScale: 1)
        }

        public static func twoB(in directory: URL) -> EncoderFiles {
            EncoderFiles(
                chunks: ["2b_c0_0-12", "2b_c1_12-24", "2b_c2_24-36", "2b_c3_36-48"].map {
                    directory.appendingPathComponent($0 + ".mlmodelc")
                }, ctcScale: 16)
        }
    }

    public struct Word: Sendable {
        public let text: String
        public let start: Double
        public let end: Double
        public let confidence: Float?
    }

    public struct Window: Sendable {
        public let start: Double
        public let end: Double
        public let tokens: [Int]
    }

    public struct Timings: Sendable {
        public var frontend = 0.0, encoder = 0.0, decoder = 0.0, alignment = 0.0, encoderWait = 0.0

        public init() {}
    }

    public struct Transcript: Sendable {
        public let words: [Word]
        public let windows: [Window]
        public let timings: Timings
    }

    private var encoder: Encoder?
    private let decoder: Decoder
    private let tokenizer: Tokenizer
    private let eos: Int
    private let startToken: Int

    public init(
        encoder files: EncoderFiles, checkpoint: URL, decoderBits: Int? = nil, checkingPlacement: Bool = true
    ) async throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let configuration = try decoder.decode(
            Decoder.Configuration.self, from: Data(contentsOf: checkpoint.appendingPathComponent("config.json")))
        eos = configuration.eosTokenId
        startToken = configuration.decoderStartTokenId
        tokenizer = try Tokenizer(file: checkpoint.appendingPathComponent("tokenizer.json"))
        self.decoder = try Decoder(checkpoint: checkpoint, configuration: configuration, bits: decoderBits)
        encoder = try await Encoder(
            chunks: files.chunks, ctcScale: files.ctcScale, checkingPlacement: checkingPlacement)
    }

    private var kept: (prompt: [Int], windows: [Int: (memory: [Float16], rows: Int, frames: Int)])?

    public static func windows(of samples: [Float]) -> [Window] {
        Frontend.windows(samples).map {
            Window(
                start: Alignment.rounded(Double($0.lowerBound) / 16_000),
                end: Alignment.rounded(Double($0.upperBound) / 16_000), tokens: [])
        }
    }

    private func prompt(language: String?, mode: Mode) throws -> [Int] {
        let languageToken: Int
        if let language {
            guard Self.languages.contains(language), let id = tokenizer.id("<|\(language)|>") else {
                throw CohereTranscribe2Error.unsupportedLanguage(language)
            }
            languageToken = id
        } else {
            guard let id = tokenizer.id("<|unklang|>") else { throw CohereTranscribe2Error.unsupportedLanguage("auto") }
            languageToken = id
        }
        return [startToken] + ["<|startofcontext|>", "<|startoftranscript|>", "<|pnc|>", "<|\(mode.rawValue)|>"]
            .compactMap(tokenizer.id) + [languageToken]
    }

    public func keepEncoderOutput(
        of samples: [Float], windows: some Sequence<Int>, language: String?, mode: Mode
    ) async throws {
        guard let encoder else { throw CohereTranscribe2Error.encoderReleased }
        kept = (prompt: try prompt(language: language, mode: mode), windows: [:])
        let ranges = Frontend.windows(samples)
        for window in windows {
            try Task.checkCancellation()
            let input = Frontend.features(samples[ranges[window]])
            let output = try await encoder.encode(features: input.values, length: input.frames)
            kept?.windows[window] = (output.memory, output.memoryFrames, (ranges[window].count / 160 + 7) / 8)
        }
    }

    public func transcribe(
        _ samples: [Float], language: String?, mode: Mode, batchSize: Int = 16, pipelined: Bool = true,
        keepingEncoderOutput: Bool = false, progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> Transcript {
        let prompt = try prompt(language: language, mode: mode)
        kept = nil
        if keepingEncoderOutput { kept = (prompt: prompt, windows: [:]) }
        var timings = Timings()
        var clock = ContinuousClock.now
        func lap() -> Double {
            let now = ContinuousClock.now
            defer { clock = now }
            return Self.seconds(now - clock)
        }
        let ranges = Frontend.windows(samples)
        guard let encoder else { throw CohereTranscribe2Error.encoderReleased }
        @Sendable func encode(_ window: Int, into times: inout (frontend: Duration, encoder: Duration)) async throws
            -> Encoder.Output
        {
            try Task.checkCancellation()
            let started = ContinuousClock.now
            let input = Frontend.features(samples[ranges[window]])
            let featured = ContinuousClock.now
            let output = try await encoder.encode(features: input.values, length: input.frames)
            times.frontend += featured - started
            times.encoder += ContinuousClock.now - featured
            return output
        }
        let queue = EncodedWindows(capacity: batchSize)
        let producer = Task {
            var times = (frontend: Duration.zero, encoder: Duration.zero)
            do {
                for window in ranges.indices where pipelined {
                    try await queue.put(try await encode(window, into: &times))
                }
                await queue.finish(nil)
            } catch {
                await queue.finish(error)
            }
            return times
        }
        defer {
            producer.cancel()
            Task { await queue.close() }
        }
        timings.frontend += lap()
        var words: [Word] = []
        var windows: [Window] = []
        var times = (frontend: Duration.zero, encoder: Duration.zero)
        while windows.count < ranges.count {
            let first = windows.count
            let outputs: [Encoder.Output]
            if pipelined {
                outputs = try await withTaskCancellationHandler {
                    try await queue.take(batchSize)
                } onCancel: {
                    producer.cancel()
                }
            } else {
                var encoded: [Encoder.Output] = []
                for window in first..<min(first + batchSize, ranges.count) {
                    encoded.append(try await encode(window, into: &times))
                }
                outputs = encoded
            }
            try Task.checkCancellation()
            guard !outputs.isEmpty else { throw CancellationError() }
            timings.encoderWait += lap()
            let batch = first..<first + outputs.count
            let frames = outputs[0].memoryFrames
            let width = outputs[0].memory.count / frames
            let memory = MLXArray(outputs.flatMap(\.memory), [outputs.count, frames, width]).asType(.bfloat16)
            let lengths = batch.map { (ranges[$0].count / 160 + 7) / 8 }
            if keepingEncoderOutput {
                for (k, window) in batch.enumerated() {
                    kept?.windows[window] = (outputs[k].memory, outputs[k].memoryFrames, lengths[k])
                }
            }
            let sequences = try decoder.generate(
                memory: memory, lengths: lengths, prompt: prompt, eos: eos, maxTokens: 1024, readEvery: 8)
            timings.decoder += lap()
            for (k, window) in batch.enumerated() {
                let output = outputs[k], sequence = sequences[k], range = ranges[window]
                let text = Self.stripped(tokenizer.decode(sequence.tokens))
                let offset = Double(range.lowerBound) / 16_000
                let length = range.count / 160
                let alignmentLanguage = language ?? (Self.isChineseOrJapaneseScript(text) ? "zh" : "auto")
                let timed =
                    text.isEmpty
                    ? []
                    : try Alignment.words(
                        text: text, language: alignmentLanguage,
                        ctc: output.ctcLogits(frames: min((length + 7) / 8, output.memoryFrames)),
                        vocabulary: output.labels, boundary: output.boundary.prefix(length * 2).map(Float.init),
                        length: length, offset: offset, tokenizer: tokenizer)
                let confidences = confidences(
                    of: timed.map(\.text), tokens: sequence.tokens, probabilities: sequence.probabilities)
                words += zip(timed, confidences).map {
                    Word(text: $0.text, start: $0.start, end: $0.end, confidence: $1)
                }
                windows.append(
                    Window(
                        start: Alignment.rounded(offset), end: Alignment.rounded(Double(range.upperBound) / 16_000),
                        tokens: sequence.tokens))
            }
            timings.alignment += lap()
            progress(Double(batch.upperBound) / Double(ranges.count))
        }
        await queue.close()
        let produced = await producer.value
        timings.frontend += Self.seconds(times.frontend + produced.frontend)
        timings.encoder += Self.seconds(times.encoder + produced.encoder)
        return Transcript(words: words, windows: windows, timings: timings)
    }

    public func releaseEncoder() {
        encoder = nil
    }

    public func releaseEncoderOutput() {
        kept = nil
    }

    public func encode(_ text: String) -> [Int] {
        tokenizer.encode(text)
    }

    public func scores(_ jobs: [(window: Int, prefix: [Int], tokens: [Int])]) throws -> [Double] {
        guard let kept else { throw CohereTranscribe2Error.noEncoderOutputKept }
        var result: [Double] = []
        for start in stride(from: 0, to: jobs.count, by: 16) {
            try Task.checkCancellation()
            let batch = jobs[start..<min(start + 16, jobs.count)]
            let windows = try batch.map { job in
                guard let window = kept.windows[job.window] else { throw CohereTranscribe2Error.noSuchWindow(job.window) }
                return window
            }
            let first = windows[0]
            let memory = MLXArray(
                windows.flatMap(\.memory), [batch.count, first.rows, first.memory.count / first.rows]
            ).asType(.bfloat16)
            result += decoder.logProbabilities(
                memory: memory, lengths: windows.map(\.frames),
                context: batch.map { kept.prompt + $0.prefix }, scored: batch.map(\.tokens))
        }
        return result
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    static func stripped(_ text: String) -> String {
        func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            scalar.properties.isWhitespace || (0x1C...0x1F).contains(scalar.value)
        }
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { !isSpace($0) }),
            let last = scalars.lastIndex(where: { !isSpace($0) })
        else { return "" }
        return String(scalars[first...last])
    }

    static func isChineseOrJapaneseScript(_ text: String) -> Bool {
        let ranges: [ClosedRange<UInt32>] = [
            0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0x2A700...0x2B73F, 0x2B740...0x2B81F,
            0x2B820...0x2CEAF, 0xF900...0xFAFF, 0x2F800...0x2FA1F, 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F,
        ]
        let letters = text.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
            default: false
            }
        }
        return 2 * letters.filter { scalar in ranges.contains { $0.contains(scalar.value) } }.count > letters.count
    }

    private func confidences(of words: [String], tokens: [Int], probabilities: [Float]) -> [Float?] {
        var tokenWords: [(text: String, confidence: Float)] = []
        for (token, probability) in zip(tokens, probabilities) {
            let piece = tokenizer.piece(token)
            if piece.hasPrefix("▁") || tokenWords.isEmpty {
                tokenWords.append((String(piece.drop { $0 == "▁" }), probability))
            } else {
                tokenWords[tokenWords.count - 1].text += piece
                let last = tokenWords.count - 1
                tokenWords[last].confidence = min(tokenWords[last].confidence, probability)
            }
        }
        var result = [Float?](repeating: nil, count: words.count)
        for (tag, a, b) in SequenceMatcher.opcodes(words, tokenWords.map(\.text)) {
            if tag == .equal {
                for k in 0..<a.count { result[a.lowerBound + k] = tokenWords[b.lowerBound + k].confidence }
            } else {
                let low = b.map { tokenWords[$0].confidence }.min()
                for k in a { result[k] = low }
            }
        }
        return result
    }
}

private actor EncodedWindows {
    private let capacity: Int
    private var windows: [Encoder.Output] = []
    private var ended = false
    private var failure: (any Error)?
    private var consumer: CheckedContinuation<Void, Never>?
    private var producer: CheckedContinuation<Void, Never>?

    init(capacity: Int) {
        self.capacity = capacity
    }

    func put(_ window: Encoder.Output) async throws {
        while windows.count >= capacity, !ended { await withCheckedContinuation { producer = $0 } }
        if ended { throw CancellationError() }
        windows.append(window)
        consumer?.resume()
        consumer = nil
    }

    func finish(_ error: (any Error)?) {
        failure = error
        ended = true
        consumer?.resume()
        consumer = nil
    }

    func close() {
        ended = true
        windows = []
        producer?.resume()
        producer = nil
    }

    func take(_ count: Int) async throws -> [Encoder.Output] {
        while windows.count < count, !ended { await withCheckedContinuation { consumer = $0 } }
        if windows.isEmpty, let failure { throw failure }
        let taken = Array(windows.prefix(count))
        windows.removeFirst(taken.count)
        producer?.resume()
        producer = nil
        return taken
    }
}

enum SequenceMatcher {
    enum Tag { case equal, replace, delete, insert }

    static func opcodes(_ a: [String], _ b: [String]) -> [(Tag, Range<Int>, Range<Int>)] {
        var positions: [String: [Int]] = [:]
        for (j, element) in b.enumerated() { positions[element, default: []].append(j) }
        func longestMatch(_ aLow: Int, _ aHigh: Int, _ bLow: Int, _ bHigh: Int) -> (Int, Int, Int) {
            var best = (aLow, bLow, 0)
            var lengths: [Int: Int] = [:]
            for i in aLow..<aHigh {
                var next: [Int: Int] = [:]
                for j in positions[a[i]] ?? [] {
                    if j < bLow { continue }
                    if j >= bHigh { break }
                    let k = (lengths[j - 1] ?? 0) + 1
                    next[j] = k
                    if k > best.2 { best = (i - k + 1, j - k + 1, k) }
                }
                lengths = next
            }
            while best.0 > aLow, best.1 > bLow, a[best.0 - 1] == b[best.1 - 1] {
                best = (best.0 - 1, best.1 - 1, best.2 + 1)
            }
            while best.0 + best.2 < aHigh, best.1 + best.2 < bHigh, a[best.0 + best.2] == b[best.1 + best.2] {
                best.2 += 1
            }
            return best
        }
        var queue = [(0, a.count, 0, b.count)]
        var blocks: [(Int, Int, Int)] = []
        while let (aLow, aHigh, bLow, bHigh) = queue.popLast() {
            let match = longestMatch(aLow, aHigh, bLow, bHigh)
            guard match.2 > 0 else { continue }
            blocks.append(match)
            if aLow < match.0, bLow < match.1 { queue.append((aLow, match.0, bLow, match.1)) }
            if match.0 + match.2 < aHigh, match.1 + match.2 < bHigh {
                queue.append((match.0 + match.2, aHigh, match.1 + match.2, bHigh))
            }
        }
        blocks.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
        var merged: [(Int, Int, Int)] = []
        for block in blocks {
            if let last = merged.last, last.0 + last.2 == block.0, last.1 + last.2 == block.1 {
                merged[merged.count - 1].2 += block.2
            } else {
                merged.append(block)
            }
        }
        merged.append((a.count, b.count, 0))
        var opcodes: [(Tag, Range<Int>, Range<Int>)] = []
        var i = 0, j = 0
        for (ai, bj, size) in merged {
            if i < ai, j < bj {
                opcodes.append((.replace, i..<ai, j..<bj))
            } else if i < ai {
                opcodes.append((.delete, i..<ai, j..<bj))
            } else if j < bj {
                opcodes.append((.insert, i..<ai, j..<bj))
            }
            i = ai + size
            j = bj + size
            if size > 0 { opcodes.append((.equal, ai..<i, bj..<j)) }
        }
        return opcodes
    }
}
