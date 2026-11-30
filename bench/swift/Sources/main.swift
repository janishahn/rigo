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
case "apple": try JSONEncoder().encode(["words": try await apple(audio, lang: args[3])]).write(to: out)
case "nemotron3-fast128": try JSONEncoder().encode(["segments": try await nemotron(audio, config: .fast128)]).write(to: out)
case "nemotron3-offline": try JSONEncoder().encode(["segments": try await nemotron(audio, config: .offline)]).write(to: out)
case "community1": try JSONEncoder().encode(["segments": try await community1(audio)]).write(to: out)
case "vad": try JSONEncoder().encode(["speech": try await vad(audio)]).write(to: out)
case "apple-laughter": try JSONEncoder().encode(["laughter": try appleLaughter(audio)]).write(to: out)
default: fatalError("unknown system \(args[1])")
}
