import AVFoundation
import FluidAudio
import Foundation
import SoundAnalysis
import Speech

struct Word: Encodable {
    var text: String
    var start: Double
    var end: Double
    var conf: Double?
}

struct Turn: Encodable {
    let speaker: String
    let start: Double
    let end: Double
}

func joinTokens(_ tokens: [Word]) -> [Word] {
    var words: [Word] = []
    for token in tokens {
        if token.text.first?.isWhitespace == true || words.isEmpty {
            words.append(Word(text: token.text.trimmingCharacters(in: .whitespaces), start: token.start, end: token.end, conf: token.conf))
        } else {
            words[words.count - 1].text += token.text
            words[words.count - 1].end = token.end
            if let conf = token.conf, let prev = words[words.count - 1].conf {
                words[words.count - 1].conf = min(prev, conf)
            }
        }
    }
    return words.filter { !$0.text.isEmpty }
}

/// Parakeet's decoder runs on the CPU while the encoder runs on the Neural Engine. Six chunk workers instead of
/// FluidAudio's default four keep the encoder busy on the M3 (704 s of audio: 1.89 s instead of 2.02 s, same
/// text); more workers gain nothing.
let parakeetWorkers = 6

/// Parakeet v3, or the compiled models of a model that runs as v3 in `directory`.
func parakeetResult(_ audio: URL, from directory: URL? = nil) async throws -> ASRResult {
    let version = AsrModelVersion.v3
    let asr = AsrManager(config: ASRConfig(tdtConfig: TdtConfig(blankId: version.blankId), encoderHiddenSize: version.encoderHiddenSize, parallelChunkConcurrency: parakeetWorkers))
    if let directory { try await asr.loadModels(try AsrModels.loadLocal(from: directory, version: version)) }
    else { try await asr.loadModels(try await AsrModels.downloadAndLoad(version: version)) }
    var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
    return try await asr.transcribe(audio, decoderState: &state)
}

func words(_ result: ASRResult) -> [Word] {
    joinTokens((result.tokenTimings ?? []).map {
        Word(text: $0.token, start: $0.startTime, end: $0.endTime, conf: Double($0.confidence))
    })
}

func apple(_ audio: URL, lang: String) async throws -> [Word] {
    let transcriber = SpeechTranscriber(
        locale: Locale(identifier: lang == "de" ? "de_DE" : "en_US"),
        transcriptionOptions: [],
        reportingOptions: [],
        attributeOptions: [.audioTimeRange, .transcriptionConfidence]
    )
    if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
        try await request.downloadAndInstall()
    }
    let analyzer = SpeechAnalyzer(modules: [transcriber])
    let collector = Task {
        var tokens: [Word] = []
        for try await result in transcriber.results {
            for run in result.text.runs {
                guard let range = run.audioTimeRange else { continue }
                let text = String(result.text[run.range].characters)
                tokens.append(Word(text: text, start: range.start.seconds, end: range.end.seconds, conf: run.transcriptionConfidence))
            }
        }
        return tokens
    }
    if let last = try await analyzer.analyzeSequence(from: try AVAudioFile(forReading: audio)) {
        try await analyzer.finalizeAndFinish(through: last)
    } else {
        await analyzer.cancelAndFinishNow()
    }
    return joinTokens(try await collector.value)
}

func nemotron(_ audio: URL, config: Nemotron3Config) async throws -> [Turn] {
    let diarizer = Nemotron3Diarizer(config: config, models: try await Nemotron3Models.loadFromHuggingFace(config: config))
    let (probabilities, frames) = try diarizer.processComplete(try AudioConverter().resampleAudioFile(audio))
    return Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames).map {
        Turn(speaker: "\($0.speakerIndex)", start: Double($0.startSeconds), end: Double($0.endSeconds))
    }
}

func community1(_ audio: URL) async throws -> [Turn] {
    let manager = OfflineDiarizerManager()
    try await manager.prepareModels()
    let result = try await manager.process(audio: try AudioConverter().resampleAudioFile(audio))
    return result.segments.map {
        Turn(speaker: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
    }
}

func vad(_ audio: URL) async throws -> [[Double]] {
    let manager = try await VadManager(config: VadConfig(defaultThreshold: 0.3))
    let config = VadSegmentationConfig(minSilenceDuration: 2.0, maxSpeechDuration: .infinity, speechPadding: 0.4)
    let segments = try await manager.segmentSpeech(try AudioConverter().resampleAudioFile(audio), config: config)
    return segments.map { [$0.startTime, $0.endTime] }
}

struct CoherePiece: Encodable {
    let start: Double
    let end: Double
    let tokens: Int
    let encoderSeconds: Double
    let decoderSeconds: Double
}

struct CohereResult: Encodable {
    let words: [Word]
    let pieces: [CoherePiece]
    let halved: Int
    var wall = 0.0
}

/// Cohere Transcribe's models in FluidAudio's Core ML port, downloaded the first time.
func cohereModels() async throws -> CoherePipeline.LoadedModels {
    let base = URL.applicationSupportDirectory.appending(path: "FluidAudio/Models")
    let dir = base.appending(path: Repo.cohereTranscribeCoreml.folderName)
    if !FileManager.default.fileExists(atPath: dir.appending(path: ModelNames.CohereTranscribe.encoderCompiledFile).path) {
        try await ModelHub.download(.cohereTranscribeCoreml, to: base)
    }
    return try await CoherePipeline.loadModels(encoderDir: dir, decoderDir: dir, vocabDir: dir)
}

/// Cohere Transcribe through FluidAudio's Core ML port, on pieces of at most `seconds` cut in pauses that Silero VAD
/// finds. Its decoder holds 108 tokens with the prompt's 10, so a piece whose text needs more loses its end: such a
/// piece has 99 tokens and is transcribed again in two halves, cut in its pause nearest the middle. No repetition
/// penalty or n-gram ban, which drop words said twice. A piece's words share its time evenly. Cutting at the quietest
/// point instead, as the benchmark does for the MLX model, gave 10.4 % WER instead of 9.6 % on de-forschergeist.
func cohere(_ audio: URL, lang: String, seconds: Double, models: CoherePipeline.LoadedModels) async throws
    -> CohereResult
{
    let samples = try AudioConverter().resampleAudioFile(audio)
    // Stretches of speech of at most 10 seconds, which never need 99 tokens, so that a piece of several can be halved.
    let speech = try await VadManager(config: VadConfig(defaultThreshold: 0.3)).segmentSpeech(
        samples, config: VadSegmentationConfig(minSilenceDuration: 0.3, maxSpeechDuration: 10, speechPadding: 0.1))
    var spans: [[(start: Double, end: Double)]] = []
    for segment in speech {
        if let first = spans.last?.first, segment.endTime - first.start <= seconds {
            spans[spans.count - 1].append((segment.startTime, segment.endTime))
        } else {
            spans.append([(segment.startTime, segment.endTime)])
        }
    }
    let pipeline = CoherePipeline()
    var words: [Word] = []
    var pieces: [CoherePiece] = []
    var halved = 0
    while !spans.isEmpty {
        let span = spans.removeFirst()
        let start = span.first!.start, end = span.last!.end
        let piece = Array(samples[max(0, Int(start * 16000))..<min(samples.count, Int(end * 16000))])
        let result = try await pipeline.transcribe(
            audio: piece, models: models, language: CohereAsrConfig.Language(rawValue: lang)!, maxNewTokens: 108,
            repetitionPenalty: 1, noRepeatNgram: 0)
        if result.tokenIds.count == 99, span.count > 1 {
            let middle = (start + end) / 2
            let cut = (1..<span.count).min { abs(span[$0].start - middle) < abs(span[$1].start - middle) }!
            spans.insert(contentsOf: [Array(span[..<cut]), Array(span[cut...])], at: 0)
            halved += 1
            continue
        }
        let texts = result.text.split(separator: " ")
        let step = (end - start) / Double(max(texts.count, 1))
        words += texts.enumerated().map { i, text in
            Word(text: String(text), start: start + Double(i) * step, end: start + Double(i + 1) * step)
        }
        pieces.append(CoherePiece(
            start: start, end: end, tokens: result.tokenIds.count, encoderSeconds: result.encoderSeconds,
            decoderSeconds: result.decoderSeconds))
    }
    return CohereResult(words: words, pieces: pieces, halved: halved)
}

/// [start, end, confidence] of each window of Apple's sound classifier as the app's `Laughter` runs it: one-second
/// windows every half second, the confidence of the likeliest of its laughter classes. The app keeps windows from 0.4.
func appleLaughter(_ audio: URL) throws -> [[Double]] {
    let file = try AVAudioFile(forReading: audio)
    let analyzer = SNAudioStreamAnalyzer(format: file.processingFormat)
    let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
    request.windowDuration = CMTime(seconds: 1, preferredTimescale: 1000)
    request.overlapFactor = 0.5
    let observer = LaughterObserver()
    try analyzer.add(request, withObserver: observer)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16)!
    while true {
        let position = file.framePosition
        do { try file.read(into: buffer) } catch { break }
        guard buffer.frameLength > 0 else { break }
        analyzer.analyze(buffer, atAudioFramePosition: position)
    }
    analyzer.completeAnalysis()
    return observer.windows
}

final class LaughterObserver: NSObject, SNResultsObserving {
    static let classes: Set<String> = ["laughter", "giggling", "snicker", "belly_laugh", "chuckle_chortle"]
    var windows: [[Double]] = []

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let confidence = result.classifications.filter { Self.classes.contains($0.identifier) }.map(\.confidence).max()
        windows.append([result.timeRange.start.seconds, result.timeRange.end.seconds, confidence ?? 0])
    }
}

let args = CommandLine.arguments
let audio = URL(fileURLWithPath: args[2])
let out = URL(fileURLWithPath: args[4])
switch args[1] {
case "parakeet-v3": try JSONEncoder().encode(["words": words(try await parakeetResult(audio))]).write(to: out)
case "parakeet-ultra":
    let models = URL(fileURLWithPath: args[5])
    try JSONEncoder().encode(["words": words(try await parakeetResult(audio, from: models))]).write(to: out)
case "parakeet-v3+judge", "parakeet-v3+judge-absent":
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let result = try await parakeetJudge(
        audio, vocabulary: URL(fileURLWithPath: args[5]), headModel: URL(fileURLWithPath: args[6]))
    try encoder.encode(result).write(to: out)
case "apple": try JSONEncoder().encode(["words": try await apple(audio, lang: args[3])]).write(to: out)
case "nemotron3-fast128": try JSONEncoder().encode(["segments": try await nemotron(audio, config: .fast128)]).write(to: out)
case "nemotron3-offline": try JSONEncoder().encode(["segments": try await nemotron(audio, config: .offline)]).write(to: out)
case "community1": try JSONEncoder().encode(["segments": try await community1(audio)]).write(to: out)
case "vad": try JSONEncoder().encode(["speech": try await vad(audio)]).write(to: out)
case "apple-laughter": try JSONEncoder().encode(["laughter": try appleLaughter(audio)]).write(to: out)
case let system where system.hasPrefix("cohere-coreml-"):
    // Files in threes of audio, language and output, all in this process: Core ML spends two minutes on the encoder's
    // first prediction in every process. `wall` is each file's time after that.
    let seconds = Double(system.dropFirst("cohere-coreml-".count))!
    let models = try await cohereModels()
    _ = try await CoherePipeline().transcribe(audio: [Float](repeating: 0, count: 16000), models: models)
    for i in stride(from: 2, to: args.count, by: 3) {
        let started = ContinuousClock.now
        var result = try await cohere(URL(fileURLWithPath: args[i]), lang: args[i + 1], seconds: seconds, models: models)
        result.wall = (ContinuousClock.now - started) / .seconds(1)
        try JSONEncoder().encode(result).write(to: URL(fileURLWithPath: args[i + 2]))
    }
default: fatalError("unknown system \(args[1])")
}
