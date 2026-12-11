@preconcurrency import AVFoundation
import CohereTranscribe2
import FluidAudio
import Foundation
import MLX
import NaturalLanguage
import Synchronization

public enum Pipeline {
    public enum Stage: Sendable, Equatable {
        case preparing
        case transcribing(Double)
        case findingSpeakers(Double?)
        case cleaningUp(Double?)
        case downloadingSmoothing(Double)
        case smoothing(Double?)
    }

    public enum Report: Sendable {
        case stage(Stage)
        case download(Download?)
        case speakers(Double)
        case draft(Transcript)
    }

    public struct Download: Sendable, Equatable {
        public enum Model: Sendable {
            case speech
            case parakeet
            case judge
            case cleanup
        }

        public let model: Model
        public let fraction: Double
    }

    public struct DownloadFailed: LocalizedError {
        public let error: any Error
        public var errorDescription: String? { error.localizedDescription }
    }

    static let parakeetWorkers = 6
    public static func transcribe(
        _ audio: URL, terms: [String] = [], cleanup: Bool = false, report: @escaping @Sendable (Report) -> Void
    ) async throws -> Transcript {
        let downloads = Downloads()
        do {
            let transcript = try await withTaskCancellationHandler {
                try await transcribing(audio, terms: terms, cleanup: cleanup, downloads: downloads, report: report)
            } onCancel: {
                downloads.cancel()
            }
            await downloads.stop()
            return transcript
        } catch {
            await downloads.stop()
            throw error
        }
    }

    final class Downloads: Sendable {
        private let state = Mutex((tasks: [Task<Void, any Error>](), cancelled: false))

        func add(_ task: Task<Void, any Error>?) -> Task<Void, any Error>? {
            if let task {
                state.withLock {
                    $0.tasks.append(task)
                    if $0.cancelled { task.cancel() }
                }
            }
            return task
        }

        func cancel() {
            state.withLock {
                $0.cancelled = true
                $0.tasks.forEach { $0.cancel() }
            }
        }

        func stop() async {
            cancel()
            for task in state.withLock({ $0.tasks }) { _ = await task.result }
        }
    }

    static func transcribing(
        _ audio: URL, terms: [String], cleanup: Bool, downloads: Downloads, report: @escaping @Sendable (Report) -> Void
    ) async throws -> Transcript {
        let stage = { @Sendable (stage: Stage) in report(.stage(stage)) }
        stage(.preparing)
        let speakersProgress = Mutex((fraction: Double?.none, reporting: false))
        let reportSpeakers = { @Sendable (fraction: Double) in
            speakersProgress.withLock {
                $0.fraction = fraction
                report(.speakers(fraction))
                if $0.reporting { stage(.findingSpeakers(fraction)) }
            }
        }
        let reading = Task { try samples(of: audio) { reportSpeakers(readShare * $0) } }
        defer { reading.cancel() }
        let recording = { @Sendable in
            try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        }
        let speakerModels = try await speechModels(report: report)
        stage(.preparing)
        async let speakers = speakerTurns(recording, models: speakerModels, progress: reportSpeakers)
        async let laughs = try? Laughter.laughs(in: audio)
        let spoken = try await SpokenLanguage.language(of: recording())
        let language = Engine.languages.contains(spoken) ? spoken : nil
        let asrModels =
            language == nil
            ? try await speechModels(downloadShare: 1) { report(.download(Download(model: .parakeet, fraction: $0))) } : nil
        if language == nil { report(.download(nil)) }
        let judgeDownload =
            language == nil ? downloads.add(laterDownload(.judge, after: nil, needed: false, report: report)) : nil
        async let judge: (model: JudgeModel, tokenizer: SentencePiece)? =
            language == nil ? try await judgeFiles(after: judgeDownload) : nil

        var recognized: [Transcript.Word], windowEnds: [Double], duration: Double
        var engine: Engine?, cohereWindows: [Engine.Window] = []
        let parakeetWindows = Judge.Windows()
        if let language {
            let samples = try await recording()
            let loaded = try await cohereEngine()
            let result = try await loaded.transcribe(
                samples, language: language, mode: .verbatim, keepingEncoderOutput: true
            ) { stage(.transcribing($0)) }
            loaded.releaseEncoder()
            recognized = result.words.map {
                Transcript.Word(text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence ?? 1, speaker: 0)
            }
            windowEnds = result.windows.dropLast().map(\.end)
            duration = Double(samples.count) / 16000
            (engine, cohereWindows) = (loaded, result.windows)
        } else {
            let result = try await recognize(audio, models: asrModels!, encoderOutput: parakeetWindows, stage: stage)
            recognized = words(result.tokenTimings ?? []).map {
                Transcript.Word(text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence, speaker: 0)
            }
            windowEnds = parakeetWindows.ends
            duration = result.duration
        }
        var cleanupDownload: Task<Void, any Error>?
        if cleanup, Transcript(recording: "", duration: 0, words: recognized, turns: []).language == .german {
            cleanupDownload = downloads.add(laterDownload(
                .cleanup, after: judgeDownload, needed: !terms.isEmpty, report: report))
        }
        speakersProgress.withLock {
            $0.reporting = true
            stage(.findingSpeakers($0.fraction))
        }

        let (turns, probabilities, speakerCount) = try await speakers
        let assigned = Self.speakers(
            of: recognized, probabilities: probabilities, speakers: speakerCount,
            recognizer: language == nil ? .parakeet : .cohere)
        for i in recognized.indices { recognized[i].speaker = assigned[i] }
        recognized = withoutWindowEnds(recognized, windowEnds: windowEnds)

        let times = recognized.map { ($0.text, $0.start, $0.end) }
        var scores: Judge.Scores?
        if let engine {
            scores = { try Judge.scores(of: $0, in: times, windows: cohereWindows, engine: engine) }
        } else {
            let judgeFiles: (model: JudgeModel, tokenizer: SentencePiece)?
            do {
                judgeFiles = try await judge
            } catch _ where terms.isEmpty {
                judgeFiles = nil
            }
            scores = judgeFiles.map { files in
                {
                    try Judge.scores(
                        of: $0, in: times, windows: parakeetWindows.sorted, model: files.model, tokenizer: files.tokenizer)
                }
            }
        }
        let thresholds = language == nil ? Judge.Thresholds.parakeet : .cohere
        let matches =
            try terms.isEmpty
            ? [] : scores.map { try Judge.matches(times, terms: terms, thresholds: thresholds, scores: $0) } ?? []
        let names = recurringNames(in: recognized).filter { !terms.contains($0) }
        let heardNames = scores.flatMap { try? Judge.matches(times, terms: names, thresholds: thresholds, scores: $0) } ?? []
        let nameMatches = heardNames.filter { match in
            (match.margin ?? -.infinity) > thresholds.names && !matches.contains { $0.words.overlaps(match.words) }
        }.map {
            Transcript.Match(words: $0.words, text: $0.text, term: $0.term, margin: $0.margin, clear: false, source: .name)
        }
        (scores, engine) = (nil, nil)
        Memory.clearCache()
        try Task.checkCancellation()
        var transcript = Transcript(recording: audio.lastPathComponent, duration: duration, words: recognized, turns: turns)
        transcript.matches = matches + nameMatches
        transcript.laughs = await laughs
        report(.draft(transcript))
        transcript.cleanup = cleanup ? try await cleanedUp(transcript, download: cleanupDownload, report: report) : nil
        return transcript
    }

    static func speechModels(report: @escaping @Sendable (Report) -> Void) async throws -> Nemotron3Models? {
        let downloading = { @Sendable (fraction: Double) in report(.download(Download(model: .speech, fraction: fraction))) }
        let models = [ModelFiles.language, ModelFiles.speech.files]
        let sizes = models.map { Double($0.files.map(\.1).reduce(0, +)) }
        let speechBytes = sizes.reduce(0, +), total = speechBytes + speakerModelBytes
        for (i, files) in models.enumerated() where !files.areDownloaded {
            let before = sizes[..<i].reduce(0, +)
            try await download { try await files.download { downloading((before + sizes[i] * $0) / total) } }
        }
        let speakerModels =
            speakerModelIsCached()
            ? nil
            : try await download {
                try await Nemotron3Models.loadFromHuggingFace(config: .offline) { progress in
                    if case .downloading(_, let files) = progress.phase, files > 0 {
                        downloading((speechBytes + speakerModelBytes * progress.fractionCompleted) / total)
                    }
                }
            }
        report(.download(nil))
        return speakerModels
    }

    static func cohereEngine() async throws -> Engine {
        let (files, folder) = ModelFiles.speech
        let model = files.directory.appending(path: folder)
        Memory.cacheLimit = 256 << 20
        return try await Engine(encoder: folder == "2b" ? .twoB(in: model) : .nano(in: model), checkpoint: model)
    }

    static func laterDownload(
        _ model: Download.Model, after previous: Task<Void, any Error>?, needed: Bool,
        report: @escaping @Sendable (Report) -> Void
    ) -> Task<Void, any Error>? {
        let progress = { @Sendable (fraction: Double) in report(.download(Download(model: model, fraction: fraction))) }
        let files: ModelFiles? = switch model {
        case .speech, .parakeet, .judge: nil
        case .cleanup: .cleanup
        }
        guard files.map({ !$0.areDownloaded }) ?? !JudgeFiles.areDownloaded else { return nil }
        return Task {
            if case .failure(let error) = await previous?.result, needed { throw error }
            try Task.checkCancellation()
            defer { report(.download(nil)) }
            try await download {
                if let files { try await files.download(progress: progress) } else { try await JudgeFiles.download(progress: progress) }
            }
        }
    }

    static func wait(for download: Task<Void, any Error>) async throws {
        try await withTaskCancellationHandler { try await download.value } onCancel: { download.cancel() }
    }

    static func download<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DownloadFailed(error: error)
        }
    }

    static func judgeFiles(after download: Task<Void, any Error>?) async throws
        -> (model: JudgeModel, tokenizer: SentencePiece)
    {
        if let download { try await wait(for: download) }
        return try JudgeFiles.load()
    }

    static func cleanedUp(
        _ transcript: Transcript, download: Task<Void, any Error>?, report: @escaping @Sendable (Report) -> Void
    ) async throws -> [Int: String]? {
        guard transcript.language == .german else { return nil }
        report(.stage(.cleaningUp(nil)))
        if !ModelFiles.cleanup.areDownloaded {
            if let download {
                try? await wait(for: download)
            } else {
                try? await ModelFiles.cleanup.download { report(.download(Download(model: .cleanup, fraction: $0))) }
                report(.download(nil))
            }
            try Task.checkCancellation()
            guard ModelFiles.cleanup.areDownloaded else { return nil }
        }
        defer { Memory.clearCache() }
        do {
            return try withError {
                let model = try Tagger(directory: ModelFiles.cleanup.directory, adapter: Cleanup.adapter)
                return try Cleanup.cleanup(of: transcript, model: model) { report(.stage(.cleaningUp($0))) }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    public static func judge(
        _ audio: URL, words: [Transcript.Word], terms: [String], report: @escaping @Sendable (Report) -> Void
    ) async throws -> [Transcript.Match] {
        guard !terms.isEmpty else { return [] }
        let stage = { @Sendable (stage: Stage) in report(.stage(stage)) }
        stage(.preparing)
        let times = words.map { ($0.text, $0.start, $0.end) }
        let language = Transcript(recording: "", duration: 0, words: words, turns: []).language.map {
            String($0.rawValue.prefix { $0 != "-" })
        }
        if let language, Engine.languages.contains(language) {
            let samples = try samples(of: audio) { _ in }
            let windows = Engine.windows(of: samples)
            let needed = try Set(Judge.candidates(times, terms: terms).filter { !$0.isRespelling }.map {
                try Judge.window(at: words[$0.words.lowerBound].start, in: windows)
            })
            var engine: Engine?
            if !needed.isEmpty {
                _ = try await speechModels(report: report)
                let loaded = try await cohereEngine()
                try await loaded.keepEncoderOutput(of: samples, windows: needed.sorted(), language: language, mode: .verbatim)
                loaded.releaseEncoder()
                engine = loaded
            }
            defer { Memory.clearCache() }
            return try Judge.matches(times, terms: terms, thresholds: .cohere) { items in
                guard let engine else { return [] }
                return try Judge.scores(of: items, in: times, windows: windows, engine: engine)
            }
        }
        let asrModels = try await speechModels(downloadShare: 1) {
            report(.download(Download(model: .parakeet, fraction: $0)))
        }
        if !JudgeFiles.areDownloaded {
            try await download { try await JudgeFiles.download { report(.download(Download(model: .judge, fraction: $0))) } }
        }
        report(.download(nil))
        async let judge = JudgeFiles.load()
        let windows = Judge.Windows()
        _ = try await recognize(audio, models: asrModels, encoderOutput: windows, stage: stage)
        let (model, tokenizer) = try await judge
        return try Judge.matches(times, terms: terms, thresholds: .parakeet) {
            try Judge.scores(of: $0, in: times, windows: windows.sorted, model: model, tokenizer: tokenizer)
        }
    }

    static func speechModels(downloadShare: Double, progress: @escaping @Sendable (Double) -> Void) async throws
        -> AsrModels
    {
        if !ModelFiles.parakeet.areDownloaded {
            try await download { try await ModelFiles.parakeet.download { progress(downloadShare * $0) } }
        }
        return try AsrModels.loadLocal(from: ModelFiles.parakeet.directory, version: .v3)
    }

    static func recognize(
        _ audio: URL, models: AsrModels, encoderOutput: Judge.Windows, stage: @escaping @Sendable (Stage) -> Void
    ) async throws -> ASRResult {
        let version = AsrModelVersion.v3
        let asr = AsrManager(
            config: ASRConfig(
                tdtConfig: TdtConfig(blankId: version.blankId), encoderHiddenSize: version.encoderHiddenSize,
                parallelChunkConcurrency: parakeetWorkers, encoderOutputHandler: encoderOutput.add))
        try await asr.loadModels(models)
        let progress = await asr.transcriptionProgressStream
        let reporter = Task {
            var highest = 0.0
            for try await fraction in progress {
                highest = max(highest, fraction)
                stage(.transcribing(highest))
            }
        }
        defer { reporter.cancel() }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(audio, decoderState: &state)
        reporter.cancel()
        _ = await reporter.result
        return result
    }

    public static let speakerModelBytes = 200e6
    public static var speechDownloadMegabytes: Double {
        Double([ModelFiles.language, ModelFiles.speech.files].flatMap(\.files).map(\.1).reduce(0, +)) / 1e6
            + speakerModelBytes / 1e6
    }

    public static var speechModelName: String { ModelFiles.speech.files.name }

    public static var speechModelIsDownloaded: Bool { ModelFiles.language.areDownloaded && ModelFiles.speech.files.areDownloaded }
    public static var parakeetIsDownloaded: Bool { ModelFiles.parakeet.areDownloaded }
    public static var speakerModelIsDownloaded: Bool { speakerModelIsCached() }
    public static var judgeIsDownloaded: Bool { JudgeFiles.areDownloaded }
    public static var cleanupIsDownloaded: Bool { ModelFiles.cleanup.areDownloaded }
    public static var smoothingIsDownloaded: Bool { ModelFiles.gemma.areDownloaded }

    public static func smoothing(of transcript: Transcript, stage: @escaping @Sendable (Stage) -> Void) async throws
        -> Transcript.Smoothing
    {
        if !ModelFiles.gemma.areDownloaded {
            try await ModelFiles.gemma.download { stage(.downloadingSmoothing($0)) }
        }
        try Task.checkCancellation()
        stage(.smoothing(nil))
        defer { Memory.clearCache() }
        return try withError {
            let model = try Gemma(directory: ModelFiles.gemma.directory)
            return try Smoother.smoothing(of: transcript, model: model) { stage(.smoothing($0)) }
        }
    }

    private static let modelFolders = [ModelFiles.parakeet, .cohere2, .cohere2Nano, .language, .cleanup, .gemma].map { ($0.name, $0.directory.lastPathComponent) }
        + [("Judge", JudgeFiles.commit)]

    public static func removeOtherModelVersions(in support: URL = .applicationSupportDirectory) {
        for (name, commit) in modelFolders {
            let folder = support.appending(path: "Rigo/\(name)")
            let commits = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for other in commits where other.lastPathComponent != commit {
                try? FileManager.default.removeItem(at: other)
            }
        }
        try? FileManager.default.removeItem(at: support.appending(path: "Rigo/Cohere"))
    }

    public static func removeSwitchedOffModels(in support: URL = .applicationSupportDirectory, cleanup: Bool) {
        if !cleanup { try? FileManager.default.removeItem(at: support.appending(path: "Rigo/\(ModelFiles.cleanup.name)")) }
    }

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

    public static let readShare = 0.75

    static func speakerTurns(
        _ recording: @Sendable () async throws -> [Float], models: sending Nemotron3Models?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> (turns: [Transcript.Turn], probabilities: [Float], speakers: Int) {
        let loaded: Nemotron3Models
        if let models {
            loaded = models
        } else {
            loaded = try await Nemotron3Models.loadFromHuggingFace(config: .offline)
        }
        let (probabilities, frames) = try Nemotron3Diarizer(config: .offline, models: loaded)
            .processComplete(try await recording()) { progress(readShare + (1 - readShare) * $0) }
        var number: [Int: Int] = [:]
        let turns = Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames).map { segment in
            if number[segment.speakerIndex] == nil { number[segment.speakerIndex] = number.count }
            return Transcript.Turn(
                speaker: number[segment.speakerIndex]!, start: (Double(segment.startSeconds) * 100).rounded() / 100,
                end: (Double(segment.endSeconds) * 100).rounded() / 100)
        }
        let speakers = number.sorted { $0.value < $1.value }.map(\.key)
        let row = probabilities.count / max(frames, 1)
        var theirs: [Float] = []
        theirs.reserveCapacity(frames * speakers.count)
        for frame in 0..<frames {
            for speaker in speakers { theirs.append(probabilities[frame * row + speaker]) }
        }
        return (turns, theirs, speakers.count)
    }

    static func samples(of audio: URL, progress: (Double) -> Void) throws -> [Float] {
        let file = try AVAudioFile(forReading: audio)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
        let converter = AVAudioConverter(from: file.processingFormat, to: format)!
        converter.downmix = true
        converter.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1 << 16)!
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16)!
        var samples: [Float] = []
        samples.reserveCapacity(Int(Double(file.length) * format.sampleRate / file.processingFormat.sampleRate) + 1)
        var status = AVAudioConverterOutputStatus.haveData
        while status == .haveData {
            try Task.checkCancellation()
            var error: NSError?
            status = converter.convert(to: output, error: &error) { _, inputStatus in
                do { try file.read(into: input) } catch { input.frameLength = 0 }
                inputStatus.pointee = input.frameLength > 0 ? .haveData : .endOfStream
                return input.frameLength > 0 ? input : nil
            }
            if let error { throw error }
            samples.append(contentsOf: UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
            progress(Double(file.framePosition) / Double(max(file.length, 1)))
        }
        return samples
    }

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

    static func recurringNames(in words: [Transcript.Word]) -> [String] {
        let core = { (word: Substring) in
            String(word.trimmingCharacters(in: .punctuationCharacters.subtracting(["-"])))
        }
        var occurrences: [String: Int] = [:]
        for word in words { occurrences[core(Substring(word.text)), default: 0] += 1 }
        let text = words.map(\.text).joined(separator: " ")
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var tagged: [String: Int] = [:]
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
            options: [.omitPunctuation, .omitWhitespace, .joinNames]
        ) { tag, range in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag) {
                for word in text[range].split(separator: " ") { tagged[core(word), default: 0] += 1 }
            }
            return true
        }
        return tagged.filter { word, n in n >= 2 && 2 * n >= occurrences[word, default: 0] }.keys.sorted()
    }

    static func withoutWindowEnds(_ words: [Transcript.Word], windowEnds: [Double]) -> [Transcript.Word] {
        var words = words
        for i in words.indices.dropLast() {
            let (word, next) = (words[i], words[i + 1])
            guard Sentence.ends(word.text), Sentence.startsLowercase(next.text), word.speaker == next.speaker,
                next.start - word.end < 2, let end = windowEnds.first(where: { $0 >= word.end }), end - word.end <= 0.5
            else { continue }
            let closing = word.text.reversed().prefix { "\"'»«“”)".contains($0) }
            let mark = word.text.dropLast(closing.count)
            words[i].text = String(mark.reversed().drop { ".?!".contains($0) }.reversed()) + closing.reversed()
        }
        return words
    }

    enum Recognizer {
        case parakeet, cohere

        var timing: (shift: Double, sentenceEnd: Double, pause: Double) {
            switch self {
            case .parakeet: (0.1, 0.05, 0.5)
            case .cohere: (0.05, 0, 1)
            }
        }
    }

    static func speakers(
        of words: [Transcript.Word], probabilities: [Float], speakers: Int, recognizer: Recognizer
    ) -> [Int] {
        let timing = recognizer.timing
        let frames = speakers > 0 ? probabilities.count / speakers : 0
        guard frames > 0, !words.isEmpty else { return words.map { _ in 0 } }
        var sums = [Double](repeating: 0, count: (frames + 1) * speakers)
        for (n, probability) in probabilities.enumerated() { sums[n + speakers] = sums[n] + Double(probability) }
        let scores = words.map { word in
            let a = min(max(Int(((word.start + timing.shift) * 100).rounded()), 0), frames - 1)
            let b = min(max(Int(((word.end + timing.shift) * 100).rounded()), a + 1), frames)
            return (0..<speakers).map { (sums[b * speakers + $0] - sums[a * speakers + $0]) / Double(b - a) }
        }
        var best = scores[0]
        var before = [[Int]](repeating: [], count: words.count)
        for i in 1..<words.count {
            let cost =
                words[i].start - words[i - 1].end >= timing.pause ? 0
                : words[i - 1].text.last.map(".?!".contains) == true ? timing.sentenceEnd : 0.6
            let leader = best.indices.max { best[$0] < best[$1] }!
            let changed = best[leader] - cost
            before[i] = best.indices.map { best[$0] < changed ? leader : $0 }
            best = best.indices.map { max(best[$0], changed) + scores[i][$0] }
        }
        var speaker = best.indices.max { best[$0] < best[$1] }!
        var out = [speaker]
        for i in stride(from: words.count - 1, to: 0, by: -1) {
            speaker = before[i][speaker]
            out.append(speaker)
        }
        return out.reversed()
    }
}
