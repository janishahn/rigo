import FluidAudio
import Foundation

/// Transcribes a recording on the device: NVIDIA Parakeet TDT v3 for the words and Nemotron 3 for the speakers,
/// at the same time. Each word gets the speaker whose turn overlaps it most.
public enum Pipeline {
    public enum Stage: Sendable, Equatable {
        /// Loading the models and reading the recording.
        case preparing
        /// The first time only: downloading the models, about 1 GB. The fraction covers both models.
        case downloading(Double)
        case transcribing(Double)
        /// The words are done and the speakers are not.
        case findingSpeakers
    }

    /// Parakeet's decoder runs on the CPU while its encoder runs on the Neural Engine. Six chunk workers instead of
    /// FluidAudio's four keep the encoder busy on an M3: the same text, about 7 % faster.
    static let parakeetWorkers = 6
    /// The speech model's share of the download: about 460 MB of 1 GB.
    static let speechDownloadShare = 0.45

    /// Transcribes the recording, reporting each stage. Cancelling the calling task stops it within a model load or a
    /// chunk of audio.
    public static func transcribe(_ audio: URL, stage: @escaping @Sendable (Stage) -> Void) async throws -> Transcript {
        stage(.preparing)
        let version = AsrModelVersion.v3
        // The first time, the models download one after the other, so the progress is one bar. FluidAudio reports a
        // repository download as 0-0.5 of its progress and the compilation after it as 0.5-1.
        let asrModels = try await AsrModels.downloadAndLoad(version: version) { progress in
            switch progress.phase {
            case .downloading(_, let files) where files > 0:
                stage(.downloading(speechDownloadShare * min(progress.fractionCompleted / 0.5, 1)))
            case .compiling: stage(.preparing)
            default: break
            }
        }
        // Loading the speaker model takes seconds, so it loads while the speech model transcribes, unless it has to
        // be downloaded first.
        let speakerModels =
            speakerModelIsCached()
            ? nil
            : try await Nemotron3Models.loadFromHuggingFace(config: .offline) { progress in
                if case .downloading(_, let files) = progress.phase, files > 0 {
                    stage(.downloading(speechDownloadShare + (1 - speechDownloadShare) * progress.fractionCompleted))
                }
            }
        stage(.preparing)
        async let speakers = speakerTurns(audio, models: speakerModels)

        let asr = AsrManager(
            config: ASRConfig(
                tdtConfig: TdtConfig(blankId: version.blankId), encoderHiddenSize: version.encoderHiddenSize,
                parallelChunkConcurrency: parakeetWorkers))
        try await asr.loadModels(asrModels)
        let progress = await asr.transcriptionProgressStream
        let reporter = Task {
            for try await fraction in progress { stage(.transcribing(fraction)) }
        }
        // FluidAudio ends the progress of recordings up to 15 s only when they succeed.
        defer { reporter.cancel() }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(audio, decoderState: &state)
        reporter.cancel()
        _ = await reporter.result
        stage(.findingSpeakers)

        let turns = try await speakers
        let words = words(result.tokenTimings ?? []).map { word in
            Transcript.Word(
                text: word.text, start: word.start, end: word.end, confidence: word.confidence,
                speaker: speaker(from: word.start, to: word.end, turns: turns))
        }
        return Transcript(recording: audio.lastPathComponent, duration: result.duration, words: words, turns: turns)
    }

    /// Whether the speaker model is downloaded, by FluidAudio's own test: the marker of the current weights and the
    /// compiled model.
    static func speakerModelIsCached() -> Bool {
        let config = Nemotron3Config.offline
        let directory = URL.applicationSupportDirectory
            .appending(path: "FluidAudio/Models/\(Repo.nemotron3Diarization.folderName)")
        let marker = try? String(
            contentsOf: directory.appending(path: ModelNames.Nemotron3.weightsVersionFile), encoding: .utf8)
        let model = directory.appending(path: "\(config.hubSubdirectory)/\(config.modelFileName)/coremldata.bin")
        return marker?.trimmingCharacters(in: .whitespacesAndNewlines) == ModelNames.Nemotron3.weightsVersion
            && FileManager.default.fileExists(atPath: model.path)
    }

    static func speakerTurns(_ audio: URL, models: sending Nemotron3Models?) async throws -> [Transcript.Turn] {
        let loaded: Nemotron3Models
        if let models {
            loaded = models
        } else {
            loaded = try await Nemotron3Models.loadFromHuggingFace(config: .offline)
        }
        let samples = try AudioConverter().resampleAudioFile(audio)
        let (probabilities, frames) = try Nemotron3Diarizer(config: .offline, models: loaded).processComplete(samples)
        // The segments are in order of their start, so numbering on first sight numbers speakers by first turn.
        var number: [Int: Int] = [:]
        return Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames).map { segment in
            if number[segment.speakerIndex] == nil { number[segment.speakerIndex] = number.count }
            // The turns are in 10 ms frames; rounding keeps Float noise out of the document.
            return Transcript.Turn(
                speaker: number[segment.speakerIndex]!, start: (Double(segment.startSeconds) * 100).rounded() / 100,
                end: (Double(segment.endSeconds) * 100).rounded() / 100)
        }
    }

    /// The words of Parakeet's tokens: a token that starts with a space starts a word. A word's confidence is its
    /// lowest token confidence.
    static func words(_ tokens: [TokenTiming]) -> [(text: String, start: Double, end: Double, confidence: Float)] {
        var words: [(text: String, start: Double, end: Double, confidence: Float)] = []
        for token in tokens {
            if token.token.first?.isWhitespace == true || words.isEmpty {
                words.append(
                    (token.token.trimmingCharacters(in: .whitespaces), token.startTime, token.endTime, token.confidence))
            } else {
                words[words.count - 1].text += token.token
                words[words.count - 1].end = token.endTime
                words[words.count - 1].confidence = min(words[words.count - 1].confidence, token.confidence)
            }
        }
        return words.filter { !$0.text.isEmpty }
    }

    /// The speaker of the turn that overlaps start...end most; for a word outside every turn, the nearest turn's.
    /// Speaker 0 when there are no turns.
    static func speaker(from start: Double, to end: Double, turns: [Transcript.Turn]) -> Int {
        let overlap = { (turn: Transcript.Turn) in min(turn.end, end) - max(turn.start, start) }
        return turns.max { overlap($0) < overlap($1) }?.speaker ?? 0
    }
}
