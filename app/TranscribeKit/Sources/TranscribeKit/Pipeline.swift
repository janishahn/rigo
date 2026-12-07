@preconcurrency import AVFoundation
import CohereTranscribe
import FluidAudio
import Foundation
import MLX
import NaturalLanguage
import Synchronization

/// Transcribes a recording on the device: Parakeet Ultra (`ModelFiles.parakeet`) for the words and Nemotron 3 for the
/// speakers, at the same time, and Apple's sound classifier listens for laughter meanwhile. The words get their
/// speakers from the speaker model's probabilities and the words' sentences (`speakers(of:probabilities:speakers:)`).
public enum Pipeline {
    public enum Stage: Sendable, Equatable {
        /// Loading the models, downloading the speech models the first time, and reading the recording.
        case preparing
        case transcribing(Double)
        /// With Cohere on, the words are done, and Apple has heard them if it listens: how much of the stretches
        /// Parakeet is least sure of Cohere has transcribed again, or nil while it loads or downloads.
        case retranscribing(Double?)
        /// The words are done and the speakers are not: how far the speaker model has read the recording and gone
        /// through it, or nil while the model still loads. It started with the transcription, so it can be well on its
        /// way.
        case findingSpeakers(Double?)
        /// The words are done: how much of the recording Apple's recognizer has heard for a second opinion on them
        /// (`SecondOpinion`), which also tells Cohere where to transcribe again, or nil while it still loads. It started
        /// with the transcription, so it can be well on its way.
        case checkingWords(Double?)
        /// Everything else is done: how much of the transcript the cleanup has gone through, or nil while its model
        /// loads or downloads.
        case cleaningUp(Double?)
        /// The first smoothing only, after the cleanup: downloading its model (`Gemma`), about 5.2 GB.
        case downloadingSmoothing(Double)
        /// The cleanup is done: how much of the transcript the smoothing has gone through, or nil while its model
        /// loads.
        case smoothing(Double?)
    }

    /// What a transcription tells while it runs: its stage, and what goes on beside it.
    public enum Report: Sendable {
        case stage(Stage)
        /// A model downloading the first time it is needed, or nil once none is.
        case download(Download?)
        /// How far the speaker model has got, from the start: reading the recording is the first `readShare` of it.
        case speakers(Double)
        /// The transcript with its words, speakers and marks, before the cleanup.
        case draft(Transcript)
    }

    /// A model downloading, and how much of it is done. The speech models download first and alone; the others, one
    /// after the other while the recording is transcribed.
    public struct Download: Sendable, Equatable {
        public enum Model: Sendable {
            /// Parakeet and the speaker model, about 830 MB, one after the other; or in a dictionary check the part of
            /// the speech model that judges dictionary terms, names and Apple's words (`Judge`), about 36 MB.
            case speech
            /// The judge, about 36 MB.
            case judge
            /// Cohere Transcribe (`Cohere`), with Cohere on, about 2.4 GB.
            case cohere
            /// The cleanup's tagger (`Cleanup`), with the cleanup on and once the words are German, about 580 MB.
            case cleanup
        }

        public let model: Model
        public let fraction: Double
    }

    /// A model the transcription needs could not be downloaded.
    public struct DownloadFailed: LocalizedError {
        public let error: any Error
        public var errorDescription: String? { error.localizedDescription }
    }

    /// Parakeet's decoder runs on the CPU while its encoder runs on the Neural Engine. Six chunk workers instead of
    /// FluidAudio's four keep the encoder busy on an M3: the same text, about 7 % faster.
    static let parakeetWorkers = 6
    /// The speech model's share of the download: about 630 of 830 MB.
    static let speechDownloadShare = 0.76

    /// Transcribes the recording, reporting each stage and what goes on beside it. With `secondOpinion`, it has Apple's
    /// recognizer listen too, in `alternatives`, each judged against the words it would replace (`Judge`). With
    /// `cohere`, Cohere Transcribe transcribes again the stretches Parakeet is least sure of, where Apple heard most
    /// differently if it listened, and its words replace Parakeet's there (`Cohere`). With dictionary terms, it then
    /// finds the words that may be one of them and judges them against the audio, in `matches`; it does the same for
    /// names the transcript has more than once (`recurringNames`). The matches are not applied. With `cleanup`, a German
    /// transcript is then cleaned up for reading (`Cleanup`), if its model is on the Mac or can be downloaded.
    /// The first time, the speech models download first and alone, so the transcription starts as soon as it can; the
    /// models of the later stages download one after the other meanwhile, and a stage that needs one waits for it.
    /// Cancelling the calling task stops it within a model load, a chunk of audio, a stretch or a paragraph, and stops
    /// the downloads.
    public static func transcribe(
        _ audio: URL, terms: [String] = [], cohere: Bool = false, secondOpinion: Bool = false, cleanup: Bool = false,
        report: @escaping @Sendable (Report) -> Void
    ) async throws -> Transcript {
        let downloads = Downloads()
        do {
            let transcript = try await withTaskCancellationHandler {
                try await transcribing(
                    audio, terms: terms, cohere: cohere, secondOpinion: secondOpinion, cleanup: cleanup,
                    downloads: downloads, report: report)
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

    /// The models downloading beside a transcription, so that it can stop them, and wait until they have stopped,
    /// when it ends.
    final class Downloads: Sendable {
        private let state = Mutex((tasks: [Task<Void, any Error>](), cancelled: false))

        /// Keeps `task`, cancelled at once when the downloads were.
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

    /// `transcribe`, with the models downloading beside it in `downloads`.
    static func transcribing(
        _ audio: URL, terms: [String], cohere: Bool, secondOpinion: Bool, cleanup: Bool, downloads: Downloads,
        report: @escaping @Sendable (Report) -> Void
    ) async throws -> Transcript {
        let stage = { @Sendable (stage: Stage) in report(.stage(stage)) }
        stage(.preparing)
        // The speaker model's progress is reported from the start, and is the stage's once the words are done.
        let speakersProgress = Mutex((fraction: Double?.none, reporting: false))
        // Reported under the lock, so that no report comes after a newer one.
        let reportSpeakers = { @Sendable (fraction: Double) in
            speakersProgress.withLock {
                $0.fraction = fraction
                report(.speakers(fraction))
                if $0.reporting { stage(.findingSpeakers(fraction)) }
            }
        }
        // The speaker model and Cohere hear the recording at 16 kHz. It is read once, from the start, while the
        // models download and load and Parakeet transcribes; reading is most of the speaker stage's progress.
        let reading = Task { try samples(of: audio) { reportSpeakers(readShare * $0) } }
        defer { reading.cancel() }
        let recording = { @Sendable in
            try await withTaskCancellationHandler { try await reading.value } onCancel: { reading.cancel() }
        }
        let (asrModels, speakerModels) = try await speechModels(report: report)
        // The judge is needed for dictionary terms, Cohere when it is on: the downloads after a needed one that
        // failed do not start.
        let judgeDownload = downloads.add(laterDownload(.judge, after: nil, needed: false, report: report))
        let cohereDownload =
            cohere ? downloads.add(laterDownload(.cohere, after: judgeDownload, needed: !terms.isEmpty, report: report)) : nil
        stage(.preparing)
        // Apple's recognizer needs the language. The first minute tells it, so it can listen from the start; its
        // progress is the stage's once the words are done.
        let wordsProgress = Mutex((fraction: Double?.none, reporting: false))
        // Reported under the lock, so that no report comes after the stage has moved on.
        let reportWords = { @Sendable (fraction: Double) in
            wordsProgress.withLock {
                $0.fraction = fraction
                if $0.reporting { stage(.checkingWords(fraction)) }
            }
        }
        let early = secondOpinion ? await firstMinuteLocale(audio, models: asrModels) : nil
        let earlyWords = early.map { locale in
            Task { try await SecondOpinion.words(of: audio, locale: locale, progress: reportWords) }
        }
        defer { earlyWords?.cancel() }
        async let speakers = speakerTurns(recording, models: speakerModels, progress: reportSpeakers)
        // The judge is needed for dictionary terms. Names it only suggests, and Apple's words it only weighs, so
        // without its model there are no name suggestions and Apple's words are offered unweighed.
        async let judge = judgeFiles(after: judgeDownload)
        // Laughter takes seconds, and the transcription goes on without it.
        async let laughs = try? Laughter.laughs(in: audio)

        let windows = Judge.Windows()
        // Parakeet's models go before Cohere's load.
        let result = try await recognize(audio, models: consume asrModels, encoderOutput: windows, stage: stage)
        var recognized = words(result.tokenTimings ?? []).map {
            Transcript.Word(text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence, speaker: 0)
        }
        // The cleanup is for German only, so its model downloads once the words say the language.
        var cleanupDownload: Task<Void, any Error>?
        if cleanup, Transcript(recording: "", duration: 0, words: recognized, turns: []).language == .german {
            cleanupDownload = downloads.add(laterDownload(
                .cleanup, after: cohereDownload ?? judgeDownload, needed: cohereDownload != nil || !terms.isEmpty,
                report: report))
        }
        // Apple's words tell Cohere where to transcribe again, so it waits for them.
        var heard: (locale: Locale, words: [SecondOpinion.Word])?
        if secondOpinion {
            wordsProgress.withLock {
                $0.reporting = true
                stage(.checkingWords($0.fraction))
            }
            heard = await hear(
                audio, words: recognized, early: early.flatMap { locale in earlyWords.map { (locale, $0) } },
                progress: reportWords)
            wordsProgress.withLock { $0.reporting = false }
            try Task.checkCancellation()
        }
        var replaced: [Range<Double>] = []
        if cohere {
            (recognized, replaced) = try await retranscribed(
                recognized, heard: heard?.words, recording: recording, download: cohereDownload, stage: stage)
        }
        speakersProgress.withLock {
            $0.reporting = true
            stage(.findingSpeakers($0.fraction))
        }

        let (turns, probabilities, speakerCount) = try await speakers
        let assigned = Self.speakers(of: recognized, probabilities: probabilities, speakers: speakerCount)
        for i in recognized.indices { recognized[i].speaker = assigned[i] }
        recognized = withoutWindowEnds(recognized, windowEnds: windows.ends, outside: replaced)

        let transcribed = recognized, heardWords = heard
        async let opinion = Self.opinion(on: transcribed, heard: heardWords)
        let checked = await opinion
        let judgeFiles: (model: JudgeModel, tokenizer: SentencePiece)?
        do {
            judgeFiles = try await judge
        } catch _ where terms.isEmpty {
            judgeFiles = nil
        }
        let times = recognized.map { ($0.text, $0.start, $0.end) }
        let matches =
            try terms.isEmpty
            ? []
            : judgeFiles.map {
                try Judge.matches(times, terms: terms, windows: windows.sorted, model: $0.model, tokenizer: $0.tokenizer)
            } ?? []
        // A name recognized elsewhere is suggested where the judge finds it likelier than the words, outside the
        // dictionary's matches. Respellings are left out: "er, ich" has the letters of "Erich".
        let names = recurringNames(in: recognized).filter { !terms.contains($0) }
        let heardNames = judgeFiles.flatMap {
            try? Judge.matches(times, terms: names, windows: windows.sorted, model: $0.model, tokenizer: $0.tokenizer)
        } ?? []
        let nameMatches = heardNames.filter { match in
            (match.margin ?? -.infinity) > Judge.names && !matches.contains { $0.words.overlaps(match.words) }
        }.map { Transcript.Match(words: $0.words, text: $0.text, term: $0.term, margin: $0.margin, source: .name) }
        var alternatives = checked
        if let judgeFiles, let checked,
            let margins = try? Judge.margins(
                of: checked, in: times, windows: windows.sorted, model: judgeFiles.model,
                tokenizer: judgeFiles.tokenizer)
        {
            alternatives = zip(checked, margins).map { alternative, margin in
                var alternative = alternative
                alternative.margin = margin
                return alternative
            }
        }
        try Task.checkCancellation()
        var transcript = Transcript(
            recording: audio.lastPathComponent, duration: result.duration, words: recognized, turns: turns)
        transcript.matches = matches + nameMatches
        transcript.alternatives = alternatives
        transcript.laughs = await laughs
        report(.draft(transcript))
        transcript.cleanup = cleanup ? try await cleanedUp(transcript, download: cleanupDownload, report: report) : nil
        return transcript
    }

    /// Parakeet and the speaker model, downloaded first and alone the first time, one after the other, so the
    /// progress is one bar. Loading the speaker model takes seconds, so it loads while the speech model transcribes
    /// (nil), unless it has to be downloaded first.
    static func speechModels(report: @escaping @Sendable (Report) -> Void) async throws
        -> (AsrModels, Nemotron3Models?)
    {
        let downloading = { @Sendable (fraction: Double) in report(.download(Download(model: .speech, fraction: fraction))) }
        let asrModels = try await speechModels(downloadShare: speechDownloadShare, progress: downloading)
        let speakerModels =
            speakerModelIsCached()
            ? nil
            : try await download {
                try await Nemotron3Models.loadFromHuggingFace(config: .offline) { progress in
                    if case .downloading(_, let files) = progress.phase, files > 0 {
                        downloading(speechDownloadShare + (1 - speechDownloadShare) * progress.fractionCompleted)
                    }
                }
            }
        report(.download(nil))
        return (asrModels, speakerModels)
    }

    /// Downloads a model beside the work, unless it is on the Mac, once the download `after` it is done or failed,
    /// reporting its progress; its failure is a `DownloadFailed`. When the one before is `needed` and failed, it fails
    /// the same way without starting.
    static func laterDownload(
        _ model: Download.Model, after previous: Task<Void, any Error>?, needed: Bool,
        report: @escaping @Sendable (Report) -> Void
    ) -> Task<Void, any Error>? {
        let progress = { @Sendable (fraction: Double) in report(.download(Download(model: model, fraction: fraction))) }
        let files: ModelFiles? = switch model {
        case .speech, .judge: nil
        case .cohere: .cohere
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

    /// Waits for a model downloading beside the work; cancelling the calling task stops the download.
    static func wait(for download: Task<Void, any Error>) async throws {
        try await withTaskCancellationHandler { try await download.value } onCancel: { download.cancel() }
    }

    /// What a download returns, its failure a `DownloadFailed`.
    static func download<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DownloadFailed(error: error)
        }
    }

    /// The judge's model and tokenizer, once their download beside the work is done.
    static func judgeFiles(after download: Task<Void, any Error>?) async throws
        -> (model: JudgeModel, tokenizer: SentencePiece)
    {
        if let download { try await wait(for: download) }
        return try JudgeFiles.load()
    }

    /// The cleanup of a German transcript (`Cleanup`), or nil in other languages, when its model can't be downloaded
    /// or when it fails: then the transcript stays as it is. Its model downloads the first time, as other languages
    /// don't need it: it waits for its `download` beside the work, or downloads it without one.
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
            // MLX's errors would otherwise end the app.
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

    /// The words with Cohere's in place of the stretches Parakeet is least sure of (`Cohere.unsure`), where Cohere
    /// knows their language, and the times of the stretches whose words it changed, from their `Cohere.clip`. Waits for
    /// Cohere's `download` beside the work first.
    static func retranscribed(
        _ words: [Transcript.Word], heard: [SecondOpinion.Word]?, recording: @Sendable () async throws -> [Float],
        download: Task<Void, any Error>?, stage: @escaping @Sendable (Stage) -> Void
    ) async throws -> (words: [Transcript.Word], replaced: [Range<Double>]) {
        // Its download is needed even with nothing to transcribe again, as the transcription fails without it.
        if let download {
            if !ModelFiles.cohere.areDownloaded { stage(.retranscribing(nil)) }
            try await wait(for: download)
        }
        guard let language = Cohere.language(of: words), case let unsure = Cohere.unsure(words, heard: heard),
            !unsure.isEmpty
        else { return (words, []) }
        stage(.retranscribing(nil))
        let retranscribed = try Cohere.retranscribe(
            words, stretches: unsure, samples: try await recording(), language: language,
            model: CohereTranscribeModel.fromDirectory(ModelFiles.cohere.directory)
        ) { stage(.retranscribing($0)) }
        // MLX would otherwise keep the model's freed buffers, up to 2 GB, for reuse.
        Memory.clearCache()
        let replaced = unsure.map { Cohere.clip($0, of: words) }.map { $0.from..<$0.to }.filter { clip in
            let texts = { (words: [Transcript.Word]) in words.filter { clip.contains($0.start) }.map(\.text) }
            return texts(retranscribed) != texts(words)
        }
        return (retranscribed, replaced)
    }

    /// What Apple heard, in the language of the words, or nil where there is no second opinion: a language it does not
    /// know, or no model for it and no connection to download one. It never stops the transcription. What Apple heard
    /// from the start is used when the whole transcript is in the language the first minute was.
    static func hear(
        _ audio: URL, words: [Transcript.Word], early: (locale: Locale, words: Task<[SecondOpinion.Word], Error>)?,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> (locale: Locale, words: [SecondOpinion.Word])? {
        guard let locale = await SecondOpinion.locale(of: words) else { return nil }
        if let early, early.locale == locale,
            let value = try? await withTaskCancellationHandler(
                operation: { try await early.words.value }, onCancel: { early.words.cancel() })
        {
            return (locale, value)
        }
        early?.words.cancel()
        guard !Task.isCancelled else { return nil }
        return (try? await SecondOpinion.words(of: audio, locale: locale, progress: progress)).map { (locale, $0) }
    }

    /// Apple's second opinion on the words, from what it `heard`: where Apple heard them differently.
    static func opinion(on words: [Transcript.Word], heard: (locale: Locale, words: [SecondOpinion.Word])?) async
        -> [Transcript.Alternative]?
    {
        guard let heard else { return nil }
        let alternatives = SecondOpinion.alternatives(words, heard.words)
        return await SecondOpinion.checkingSpelling(alternatives, of: words, locale: heard.locale)
    }

    /// The language of the recording's first minute, as Apple's recognizer knows it, from Parakeet's words for it.
    static func firstMinuteLocale(_ audio: URL, models: AsrModels) async -> Locale? {
        guard let file = try? AVAudioFile(forReading: audio) else { return nil }
        let frames = AVAudioFrameCount(min(file.length, AVAudioFramePosition(file.processingFormat.sampleRate * 60)))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
            (try? file.read(into: buffer, frameCount: frames)) != nil
        else { return nil }
        let version = AsrModelVersion.v3
        let asr = AsrManager(
            config: ASRConfig(tdtConfig: TdtConfig(blankId: version.blankId), encoderHiddenSize: version.encoderHiddenSize))
        guard (try? await asr.loadModels(models)) != nil else { return nil }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        guard let result = try? await asr.transcribe(buffer, decoderState: &state) else { return nil }
        return await SecondOpinion.locale(of: words(result.tokenTimings ?? []).map {
            Transcript.Word(text: $0.text, start: $0.start, end: $0.end, confidence: $0.confidence, speaker: 0)
        })
    }

    /// The matches of dictionary terms added after the recording was transcribed. The judge needs the encoder output
    /// of the recording, so Parakeet transcribes it again, reporting `.transcribing`; the transcription is
    /// deterministic, so its frames line up with `words` and the matches are those `transcribe` finds with these
    /// terms. Cancelling the calling task stops it within a model load or a chunk of audio.
    public static func judge(
        _ audio: URL, words: [Transcript.Word], terms: [String], report: @escaping @Sendable (Report) -> Void
    ) async throws -> [Transcript.Match] {
        guard !terms.isEmpty else { return [] }
        let stage = { @Sendable (stage: Stage) in report(.stage(stage)) }
        stage(.preparing)
        let asrModels = try await speechModels(downloadShare: 1) {
            report(.download(Download(model: .speech, fraction: $0)))
        }
        if !JudgeFiles.areDownloaded {
            try await download { try await JudgeFiles.download { report(.download(Download(model: .judge, fraction: $0))) } }
        }
        report(.download(nil))
        async let judge = JudgeFiles.load()
        let windows = Judge.Windows()
        _ = try await recognize(audio, models: asrModels, encoderOutput: windows, stage: stage)
        let (model, tokenizer) = try await judge
        return try Judge.matches(
            words.map { ($0.text, $0.start, $0.end) }, terms: terms, windows: windows.sorted, model: model,
            tokenizer: tokenizer)
    }

    /// Parakeet Ultra (`ModelFiles.parakeet`), downloaded the first time; the download is `downloadShare` of the
    /// progress reported.
    static func speechModels(downloadShare: Double, progress: @escaping @Sendable (Double) -> Void) async throws
        -> AsrModels
    {
        if !ModelFiles.parakeet.areDownloaded {
            try await download { try await ModelFiles.parakeet.download { progress(downloadShare * $0) } }
        }
        return try AsrModels.loadLocal(from: ModelFiles.parakeet.directory, version: .v3)
    }

    /// Runs Parakeet over the recording, reporting its progress. `encoderOutput` collects the encoder windows.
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
            // The chunks finish out of order, so the progress reported can step back a little.
            var highest = 0.0
            for try await fraction in progress {
                highest = max(highest, fraction)
                stage(.transcribing(highest))
            }
        }
        // FluidAudio ends the progress of recordings up to 15 s only when they succeed.
        defer { reporter.cancel() }
        var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
        let result = try await asr.transcribe(audio, decoderState: &state)
        reporter.cancel()
        _ = await reporter.result
        return result
    }

    /// Whether each model the app downloads the first time it needs it is on this Mac, by its files.
    public static var speechModelIsDownloaded: Bool { ModelFiles.parakeet.areDownloaded }
    public static var speakerModelIsDownloaded: Bool { speakerModelIsCached() }
    public static var judgeIsDownloaded: Bool { JudgeFiles.areDownloaded }
    public static var cohereIsDownloaded: Bool { ModelFiles.cohere.areDownloaded }
    public static var cleanupIsDownloaded: Bool { ModelFiles.cleanup.areDownloaded }
    public static var smoothingIsDownloaded: Bool { ModelFiles.gemma.areDownloaded }

    /// The smoothing of a transcript's paragraphs that have no correction (`Smoother`), downloading its model the
    /// first time. Cancelling the calling task stops it within a piece of a paragraph.
    public static func smoothing(of transcript: Transcript, stage: @escaping @Sendable (Stage) -> Void) async throws
        -> Transcript.Smoothing
    {
        if !ModelFiles.gemma.areDownloaded {
            try await ModelFiles.gemma.download { stage(.downloadingSmoothing($0)) }
        }
        try Task.checkCancellation()
        stage(.smoothing(nil))
        defer { Memory.clearCache() }
        // MLX's errors would otherwise end the app.
        return try withError {
            let model = try Gemma(directory: ModelFiles.gemma.directory)
            return try Smoother.smoothing(of: transcript, model: model) { stage(.smoothing($0)) }
        }
    }

    /// The folder of each model in Rigo's folder, with the commit of its files this version uses.
    private static let modelFolders = [ModelFiles.parakeet, .cohere, .cleanup, .gemma].map { ($0.name, $0.directory.lastPathComponent) }
        + [("Judge", JudgeFiles.commit)]

    /// Deletes the models' files that other versions of the app downloaded into its own folder and this one does not
    /// use: in each model's folder, those of every other commit. Parakeet v3, which earlier versions had FluidAudio
    /// download into its folder, stays: other apps share that folder, and nothing tells whose copy it is.
    public static func removeOtherModelVersions(in support: URL = .applicationSupportDirectory) {
        for (name, commit) in modelFolders {
            let folder = support.appending(path: "Rigo/\(name)")
            let commits = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for other in commits where other.lastPathComponent != commit {
                try? FileManager.default.removeItem(at: other)
            }
        }
    }

    /// Deletes the models of the steps that are off, given whether each is on, with all their files. The smoothing's
    /// model stays: Smooth uses it whatever its setting says.
    public static func removeSwitchedOffModels(
        in support: URL = .applicationSupportDirectory, cohere: Bool, cleanup: Bool
    ) {
        for (model, on) in [(ModelFiles.cohere, cohere), (.cleanup, cleanup)] where !on {
            try? FileManager.default.removeItem(at: support.appending(path: "Rigo/\(model.name)"))
        }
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

    /// The share of the speaker stage's progress that is reading the recording: reading takes about three times as
    /// long as the speaker model's pass over it.
    public static let readShare = 0.75

    /// The speakers' turns, and for each frame of 10 ms the probability of each of the `speakers` that have a turn, a
    /// row of them in the turns' numbering.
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
        // The segments are in order of their start, so numbering on first sight numbers speakers by first turn.
        var number: [Int: Int] = [:]
        let turns = Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames).map { segment in
            if number[segment.speakerIndex] == nil { number[segment.speakerIndex] = number.count }
            // The turns are in 10 ms frames; rounding keeps Float noise out of the document.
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

    /// The recording at 16 kHz, as FluidAudio's `AudioConverter` reads it and with its converter settings, but a piece
    /// at a time, reporting the fraction read. At this quality, converting 47 minutes takes about 25 s on an M3, and
    /// the speaker model tells speakers apart better than at faster settings: on the interviews, a DER of 9.5 %
    /// instead of 9.9 %. The channels are averaged, so that a recording with each speaker on a channel has both.
    /// Cancelling the calling task stops it within a piece.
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
                // AVAudioFile's length is an estimate for AAC and MP3, so reading the last frames can fail.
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

    /// The words of names the transcript has at least twice, tagged as a name in at least half of their occurrences.
    /// Judged as terms, they find where a name was misheard that was recognized elsewhere. On the benchmark's 40
    /// hours of conversations and interviews, of the 35 matches above `Judge.names`, 26 make the text better and 1
    /// worse; 30 are in its 26 hours of oral history, full of place names.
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

    /// The words without the sentence ends Parakeet writes because a window of the recording it hears ends there,
    /// while the sentence goes on in the next window: a word's ".", "?" or "!" goes when a window ends within 0.5 s
    /// after it and the next word, of the same speaker, follows within 2 s in lowercase. Words in the stretches Cohere
    /// `replaced` keep Cohere's marks. On the benchmark's oral history and interviews, the references judge 117 of
    /// these changes and 89 of them right; with Cohere on, on the full Zenodo and Forschergeist sets, 27 of 27.
    static func withoutWindowEnds(
        _ words: [Transcript.Word], windowEnds: [Double], outside replaced: [Range<Double>]
    ) -> [Transcript.Word] {
        var words = words
        for i in words.indices.dropLast() {
            let (word, next) = (words[i], words[i + 1])
            guard Sentence.ends(word.text), Sentence.startsLowercase(next.text), word.speaker == next.speaker,
                next.start - word.end < 2, !replaced.contains(where: { $0.contains(word.start) }),
                let end = windowEnds.first(where: { $0 >= word.end }), end - word.end <= 0.5
            else { continue }
            let closing = word.text.reversed().prefix { "\"'»«“”)".contains($0) }
            let mark = word.text.dropLast(closing.count)
            words[i].text = String(mark.reversed().drop { ".?!".contains($0) }.reversed()) + closing.reversed()
        }
        return words
    }

    /// Each word's speaker: the likeliest run of speakers through the words, by each speaker's mean probability over
    /// the frames of a word (`probabilities`, a row of one for each of the `speakers` in each frame of 10 ms), where
    /// changing speaker costs 0.6 within a sentence, 0.05 after a sentence's end, and nothing after a pause of 0.5 s or
    /// more. So a short reply keeps its own speaker where its sentence ends ("Ja."), and the first or last word of a
    /// sentence is not split off to the other speaker. Parakeet's times are about 0.1 s ahead of the speaker model's,
    /// so each word is moved by that much. Speaker 0 when no speaker has a turn. Against giving each word the speaker
    /// whose turn overlaps it most, on the benchmark's interviews and oral history (37 hours), 811 words get the right
    /// speaker and 67 the wrong one; the cpWER of the interview test set goes from 7.00 to 6.35 %, that of the oral
    /// history from 20.01 to 19.67 %.
    static func speakers(of words: [Transcript.Word], probabilities: [Float], speakers: Int) -> [Int] {
        let frames = speakers > 0 ? probabilities.count / speakers : 0
        guard frames > 0, !words.isEmpty else { return words.map { _ in 0 } }
        // Sums from the first frame, so that a word's mean is a difference.
        var sums = [Double](repeating: 0, count: (frames + 1) * speakers)
        for (n, probability) in probabilities.enumerated() { sums[n + speakers] = sums[n] + Double(probability) }
        let scores = words.map { word in
            let a = min(max(Int(((word.start + 0.1) * 100).rounded()), 0), frames - 1)
            let b = min(max(Int(((word.end + 0.1) * 100).rounded()), a + 1), frames)
            return (0..<speakers).map { (sums[b * speakers + $0] - sums[a * speakers + $0]) / Double(b - a) }
        }
        // The best score of a run ending with each speaker, and for each word the speaker before it on that run. On
        // equal scores a run stays with its speaker, and the lower speaker leads.
        var best = scores[0]
        var before = [[Int]](repeating: [], count: words.count)
        for i in 1..<words.count {
            let cost =
                words[i].start - words[i - 1].end >= 0.5 ? 0
                : words[i - 1].text.last.map(".?!".contains) == true ? 0.05 : 0.6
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
