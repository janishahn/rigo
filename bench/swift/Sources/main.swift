import AVFoundation
import FluidAudio
import Foundation
import FoundationModels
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

func parakeet(_ audio: URL) async throws -> [Word] {
    let version = AsrModelVersion.v3
    let asr = AsrManager(config: ASRConfig(tdtConfig: TdtConfig(blankId: version.blankId), encoderHiddenSize: version.encoderHiddenSize))
    try await asr.loadModels(try await AsrModels.downloadAndLoad(version: version))
    var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
    let result = try await asr.transcribe(audio, decoderState: &state)
    return joinTokens((result.tokenTimings ?? []).map {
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

func nemotron(_ audio: URL) async throws -> [Turn] {
    let config = Nemotron3Config.fast128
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

@Generable
struct Decision {
    @Guide(description: "0 keeps the original words; 1 or higher picks that replacement")
    var choice: Int
}

struct JudgeCase: Decodable {
    let sentence: String
    let span: String
    let candidates: [String]
    let expected: Int
}

struct JudgeCases: Decodable {
    let instructions: String
    let cases: [JudgeCase]
}

func judge(_ path: String) async throws {
    let spec = try JSONDecoder().decode(JudgeCases.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    guard case .available = SystemLanguageModel.default.availability else {
        print("apple-foundation-model: unavailable (\(SystemLanguageModel.default.availability))")
        return
    }
    var correct = 0
    let start = Date()
    for c in spec.cases {
        let options = ["0: keep \"\(c.span)\""] + c.candidates.enumerated().map { "\($0.offset + 1): \($0.element)" }
        let prompt = "Sentence: \(c.sentence)\nSuspect span: \(c.span)\nOptions:\n\(options.joined(separator: "\n"))"
        let session = LanguageModelSession(instructions: spec.instructions)
        let decision = try await session.respond(to: prompt, generating: Decision.self).content
        correct += decision.choice == c.expected ? 1 : 0
    }
    let ms = Int(Date().timeIntervalSince(start) * 1000) / spec.cases.count
    print("apple-foundation-model: \(correct)/\(spec.cases.count) correct, \(ms) ms/case")
}

let args = CommandLine.arguments
if args[1] == "judge" {
    try await judge(args[2])
    exit(0)
}
let audio = URL(fileURLWithPath: args[2])
let out = URL(fileURLWithPath: args[4])
switch args[1] {
case "parakeet-v3": try JSONEncoder().encode(["words": try await parakeet(audio)]).write(to: out)
case "apple": try JSONEncoder().encode(["words": try await apple(audio, lang: args[3])]).write(to: out)
case "nemotron3": try JSONEncoder().encode(["segments": try await nemotron(audio)]).write(to: out)
case "community1": try JSONEncoder().encode(["segments": try await community1(audio)]).write(to: out)
default: fatalError("unknown system \(args[1])")
}
