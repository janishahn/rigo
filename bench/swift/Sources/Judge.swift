import CoreML
import FluidAudio
import Foundation
import Synchronization

/// Dictionary terms with Parakeet as the judge.
/// Transcript spans that look or sound like a term are scored against the audio with and without the term,
/// on the encoder output of the transcription itself. margin = LL(term) - LL(original).
enum Judge {
    static let auto = 0.0
    static let review = -5.0
    static let context = 2
    static let prefixWords = 8
    static let pad = 0.15
    static let frameSeconds = 0.08
    static let minChars = 0.6
    static let minSound = 0.75
    static let inflections: Set<String> = ["s", "es", "e", "n", "en", "er", "ern", "ns"]

    struct Candidate: Encodable {
        let i: Int, j: Int
        let term: String
        let span: String
        let kind: String  // "judge", or "respell": same letters, other spaces or hyphens; no scoring
        var variants: [String]? = nil
        var best: String? = nil
        var margin: Double? = nil
    }

    struct Suggestion: Encodable {
        let span: String, best: String, term: String
        let margin: Double?
    }

    struct Result: Encodable {
        let words: [Word]
        let replacements: [Suggestion]
        let suggestions: [Suggestion]
        let candidates: [Candidate]
        let terms: [String]
        let timings: [String: Double]
    }

    // MARK: Text

    /// Python's `\w`: letters, numbers and the underscore.
    static func isWord(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
            .letterNumber, .otherNumber:
            return true
        default: return s == "_"
        }
    }

    static func letters(_ text: String) -> [Unicode.Scalar] {
        text.lowercased().unicodeScalars.filter { isWord($0) && $0 != "_" }
    }

    static func string(_ scalars: some Sequence<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// Leading non-word characters, the rest, and trailing non-word characters.
    static func splitPunct(_ word: String) -> (lead: String, core: String, trail: String) {
        let s = Array(word.unicodeScalars)
        guard let first = s.firstIndex(where: isWord), let last = s.lastIndex(where: isWord) else {
            return (word, "", "")
        }
        return (string(s[..<first]), string(s[first...last]), string(s[(last + 1)...]))
    }

    /// Kölner Phonetik: a German sound code, so März and Merz, or aber and Uber, get the same code.
    static func koelner(_ text: String) -> [UInt8] { koelnerCode(koelnerLetters(text)) }

    /// The letters Kölner Phonetik codes: a-z after lowercasing and ä, ö, ü, ß -> a, o, u, s. The letters of a
    /// span are the letters of its words, one after another.
    static func koelnerLetters(_ text: String) -> [UInt8] {
        text.lowercased().replacingOccurrences(of: "ä", with: "a").replacingOccurrences(of: "ö", with: "o")
            .replacingOccurrences(of: "ü", with: "u").replacingOccurrences(of: "ß", with: "s")
            .unicodeScalars.filter { ("a"..."z").contains($0) }.map { UInt8($0.value) }
    }

    static func koelnerCode(_ w: [UInt8]) -> [UInt8] {
        func code(_ c: UInt8, _ prev: UInt8?, _ next: UInt8?, first: Bool) -> [UInt8] {
            func nextIn(_ set: String) -> Bool { next.map { set.utf8.contains($0) } ?? false }
            func prevIn(_ set: String) -> Bool { prev.map { set.utf8.contains($0) } ?? false }
            switch Character(Unicode.Scalar(c)) {
            case "a", "e", "i", "j", "o", "u", "y": return [0]
            case "h": return []
            case "b": return [1]
            case "p": return next == UInt8(ascii: "h") ? [3] : [1]
            case "d", "t": return nextIn("csz") ? [8] : [2]
            case "f", "v", "w": return [3]
            case "g", "k", "q": return [4]
            case "c":
                if first { return nextIn("ahkloqrux") ? [4] : [8] }
                return prevIn("sz") ? [8] : (nextIn("ahkoqux") ? [4] : [8])
            case "x": return prevIn("ckq") ? [8] : [4, 8]
            case "l": return [5]
            case "m", "n": return [6]
            case "r": return [7]
            case "s", "z": return [8]
            default: return []
            }
        }
        var out: [UInt8] = []
        for (i, c) in w.enumerated() {
            for x in code(c, i > 0 ? w[i - 1] : nil, i + 1 < w.count ? w[i + 1] : nil, first: i == 0)
            where out.last != x {
                out.append(x)
            }
        }
        return out.prefix(1) + out.dropFirst().filter { $0 != 0 }
    }

    static func levenshtein<T: Equatable>(_ a: [T], _ b: [T]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...b.count {
                let above = row[j]
                row[j] = a[i - 1] == b[j - 1] ? diagonal : 1 + min(diagonal, above, row[j - 1])
                diagonal = above
            }
        }
        return row[b.count]
    }

    /// rapidfuzz's Levenshtein.normalized_similarity.
    static func similarity<T: Equatable>(_ a: [T], _ b: [T]) -> Double {
        let longest = max(a.count, b.count)
        return longest == 0 ? 1 : 1 - Double(levenshtein(a, b)) / Double(longest)
    }

    /// Letter similarity, or nil when the text is too far from the term in letters and sound.
    static func similar(_ text: String, _ term: String, termLetters t: [Unicode.Scalar], termSound kt: [UInt8])
        -> Double?
    {
        let s = letters(text)
        let ratio = Double(s.count) / Double(t.count)
        guard !s.isEmpty, 0.65 <= ratio, ratio <= 1.5 else { return nil }
        let chars = similarity(s, t)
        if chars >= minChars { return chars }
        let ks = koelner(text)
        let sound = min(ks.count, kt.count) >= 3 ? similarity(ks, kt) : 0
        return sound >= minSound ? chars : nil
    }

    static func containsWord(_ haystack: [Unicode.Scalar], _ needle: [Unicode.Scalar]) -> Bool {
        guard needle.count <= haystack.count else { return false }
        for start in 0...(haystack.count - needle.count) where haystack[start..<start + needle.count].elementsEqual(needle) {
            let end = start + needle.count
            if (start == 0 || !isWord(haystack[start - 1])) && (end == haystack.count || !isWord(haystack[end])) {
                return true
            }
        }
        return false
    }

    // MARK: Candidates

    static func candidates(_ words: [Word], terms: [String]) -> [Candidate] {
        let wordLetters = words.map { letters($0.text) }
        let wordSound = words.map { koelnerLetters($0.text) }
        let punct = words.map { splitPunct($0.text) }
        var letterCount = [0]  // letters before word i
        for l in wordLetters { letterCount.append(letterCount.last! + l.count) }
        // Per term, in parallel; the output keeps the order of the terms.
        let results = UnsafeMutableBufferPointer<[Candidate]>.allocate(capacity: terms.count)
        results.initialize(repeating: [])
        defer {
            results.deinitialize()
            results.deallocate()
        }
        DispatchQueue.concurrentPerform(iterations: terms.count) { k in
            results[k] = candidates(
                terms[k], words: words, wordLetters: wordLetters, wordSound: wordSound, punct: punct, letterCount: letterCount)
        }
        return results.flatMap { $0 }
    }

    private static func candidates(_ term: String, words: [Word], wordLetters: [[Unicode.Scalar]], wordSound: [[UInt8]],
                                   punct: [(lead: String, core: String, trail: String)], letterCount: [Int]) -> [Candidate]
    {
        var out: [Candidate] = []
        let t = letters(term)
        guard t.count >= 3 else { return [] }
        let kt = koelner(term)
        let termWords = term.split(whereSeparator: \.isWhitespace)
        let n = termWords.count
        let tWords = Array(termWords.map { string(letters(String($0))) }.joined(separator: " ").unicodeScalars)
        for m in Set([max(1, n - 1), n, n + 1]).sorted() where m <= words.count {
            for i in 0...(words.count - m) {
                // Everything below needs this ratio, except a respelling, which has ratio 1.
                let count = letterCount[i + m] - letterCount[i]
                let ratio = Double(count) / Double(t.count)
                guard count > 0, 0.65 <= ratio, ratio <= 1.5 else { continue }
                let s = Array(wordLetters[i..<i + m].joined())
                if s == t {
                    let span = words[i..<i + m].map(\.text).joined(separator: " ")
                    let stripped = string(span.unicodeScalars.filter { isWord($0) || $0.properties.isWhitespace || $0 == "-" })
                    if stripped.lowercased() != term.lowercased() {
                        out.append(Candidate(
                            i: i, j: i + m, term: term, span: span, kind: "respell",
                            best: punct[i].lead + term + punct[i + m - 1].trail))
                    }
                    continue
                }
                let chars = similarity(s, t)
                if chars < minChars {
                    let ks = koelnerCode(Array(wordSound[i..<i + m].joined()))
                    let sound = min(ks.count, kt.count) >= 3 ? similarity(ks, kt) : 0
                    if sound < minSound { continue }
                }
                if s.starts(with: t), inflections.contains(string(s[t.count...])) { continue }
                let joined = Array(wordLetters[i..<i + m].map { string($0) }.joined(separator: " ").unicodeScalars)
                if containsWord(joined, tWords) { continue }
                let span = words[i..<i + m].map(\.text).joined(separator: " ")
                let lead = punct[i].lead, core = punct[i + m - 1].core, trail = punct[i + m - 1].trail
                if m > n {
                    let sub = [i, i + m - n].map { k in similarity(Array(wordLetters[k..<k + n].joined()), t) }
                    if sub.max()! >= chars { continue }
                }
                var variants = [lead + term + trail]
                if core.hasSuffix("s") && !term.hasSuffix("s") { variants.append(lead + term + "s" + trail) }
                out.append(Candidate(i: i, j: i + m, term: term, span: span, kind: "judge", variants: variants))
            }
        }
        guard n <= 1 else { return out }
        // A part of a hyphenated compound may be the term: "SARS-Software" -> "SaaS-Software".
        for (i, w) in words.enumerated() where w.text.contains("-") {
            let parts = w.text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            for (p, part) in parts.enumerated() {
                if letters(part) == t || similar(part, term, termLetters: t, termSound: kt) == nil { continue }
                let (lead, _, trail) = splitPunct(part)
                let new = (parts[..<p] + [lead + term + trail] + parts[(p + 1)...]).joined(separator: "-")
                out.append(Candidate(i: i, j: i + 1, term: term, span: w.text, kind: "judge", variants: [new]))
            }
        }
        return out
    }

    // MARK: Encoder frames

    /// One encoder window: frame-major features [frames x 1024] in fp16, which holds the Neural Engine's output
    /// exactly; timestamps are local frame + globalFrameOffset.
    struct Window: Sendable {
        let features: [Float16]
        let frames: Int
        let globalFrameOffset: Int
    }

    /// Encoder windows of one transcription, collected from FluidAudio's workers.
    final class Windows: Sendable {
        let all = Mutex<[Window]>([])
        func add(_ w: EncoderWindow) {
            precondition(w.contextFrames == 0, "mel context windows are not supported")
            let window = Window(features: w.features.map { Float16($0) }, frames: w.frames, globalFrameOffset: w.globalFrameOffset)
            all.withLock { $0.append(window) }
        }
    }

    /// Where each frame of a scoring region comes from: one window that contains the whole region, the one
    /// where it is most central; or, when no window contains it, each frame from the window where it is.
    static func frameSources(_ windows: [Window], from f0: Int, to f1: Int) -> [(window: Int, frame: Int)] {
        func margin(_ w: Window, _ a: Int, _ b: Int) -> Int {
            min(a - w.globalFrameOffset, w.globalFrameOffset + w.frames - b)
        }
        if let best = windows.indices.filter({ margin(windows[$0], f0, f1) >= 0 })
            .max(by: { margin(windows[$0], f0, f1) < margin(windows[$1], f0, f1) })
        {
            return (f0..<f1).map { (best, $0 - windows[best].globalFrameOffset) }
        }
        return (f0..<f1).map { f in
            let w = windows.indices.filter { margin(windows[$0], f, f + 1) >= 0 }
                .max { margin(windows[$0], f, f + 1) < margin(windows[$1], f, f + 1) }
            precondition(w != nil, "encoder frame \(f) is in no window")
            return (w!, f - windows[w!].globalFrameOffset)
        }
    }

    // MARK: Scoring

    /// Scores one text: log P(tokens | frames) after the prefix tokens.
    struct Job: Hashable {
        let sources: [Int]  // window * 100_000 + local frame, per frame
        let prefix: [Int]
        let tokens: [Int]
    }

    /// Candidates whose margin is this close to a threshold, whose best variants are this close, or whose margin
    /// is this close to an overlapping candidate's are decided again with the fp32 CPU head. The fp16 head's
    /// margins differ from it by up to 0.031 on the benchmark sets.
    static let recheckBand = 0.25

    static func run(words: [Word], terms: [String], windows: [Window], model: JudgeModel,
                    tokenizer: SentencePiece, head: ANEHead) -> Result
    {
        var timings: [String: Double] = [:]
        let clock = ContinuousClock()
        var mark = clock.now
        func lap(_ name: String) {
            let now = clock.now
            timings[name, default: 0] += Double((now - mark).components.attoseconds) / 1e18
                + Double((now - mark).components.seconds)
            mark = now
        }
        var cands = candidates(words, terms: terms)
        lap("candidates")

        // One scoring job per distinct (frames, prefix, text).
        let totalFrames = windows.map { $0.globalFrameOffset + $0.frames }.max() ?? 0
        var jobs: [Job] = [], jobIndex: [Job: Int] = [:]
        var candidateJobs: [Int: [Int]] = [:]  // candidate -> [original, variants...]
        for (k, c) in cands.enumerated() where c.kind == "judge" {
            let a = max(0, c.i - context), b = min(words.count, c.j + context)
            let f0 = max(0, Int((words[a].start - pad) / frameSeconds))
            let f1 = min(totalFrames, Int(((words[b - 1].end + pad) / frameSeconds).rounded(.up)))
            precondition(f0 < f1, "no encoder frames for \(c.span) at \(words[a].start) s")
            let sources = frameSources(windows, from: f0, to: f1).map { $0.window * 100_000 + $0.frame }
            let left = words[a..<c.i].map(\.text), right = words[c.j..<b].map(\.text)
            let prefixText = words[max(0, a - prefixWords)..<a].map(\.text).joined(separator: " ")
            let prefix = prefixText.isEmpty ? [] : tokenizer.encode(prefixText)
            candidateJobs[k] = ([c.span] + c.variants!).map { x in
                let job = Job(sources: sources, prefix: prefix, tokens: tokenizer.encode((left + [x] + right).joined(separator: " ")))
                if let hit = jobIndex[job] { return hit }
                jobIndex[job] = jobs.count
                jobs.append(job)
                return jobs.count - 1
            }
        }
        lap("tokens")

        let prepared = jointInputs(jobs, windows: windows, model: model, lap: lap)
        let ll = likelihoods(Array(jobs.indices), of: jobs, inputs: prepared, model: model, head: .ane(head), lap: lap)
        func decide(_ k: Int, _ scores: [Double]) {
            let best = scores.dropFirst().indices.max { scores[$0] < scores[$1] || (scores[$0] == scores[$1] && $0 > $1) }!
            cands[k].best = cands[k].variants![best - 1]
            cands[k].margin = ((scores[best] - scores[0]) * 1000).rounded() / 1000
        }
        for (k, js) in candidateJobs { decide(k, js.map { ll[$0] }) }
        // Uncertain candidates are decided again from fp32 scores of all their texts.
        let pool = candidateJobs.keys.filter { cands[$0].margin! > review - recheckBand }
        let unsure = pool.filter { k in
            let m = cands[k].margin!, scores = candidateJobs[k]!.dropFirst().map { ll[$0] }.sorted(by: >)
            return abs(m - auto) < recheckBand || abs(m - review) < recheckBand
                || (scores.count > 1 && scores[0] - scores[1] < recheckBand)
                || pool.contains { o in
                    o != k && cands[o].i < cands[k].j && cands[k].i < cands[o].j && abs(cands[o].margin! - m) < recheckBand
                }
        }
        let again = Array(Set(unsure.flatMap { candidateJobs[$0]! })).sorted()
        if !again.isEmpty {
            let exact = Dictionary(uniqueKeysWithValues: zip(
                again, likelihoods(again, of: jobs, inputs: prepared, model: model, head: .cpu, lap: { _ in })))
            for k in unsure { decide(k, candidateJobs[k]!.map { exact[$0]! }) }
        }
        timings["rechecked"] = Double(unsure.count)
        lap("recheck")

        let accepted = select(cands, above: auto)
        let review = select(cands, above: review).filter { c in !accepted.contains { $0.i == c.i && $0.j == c.j && $0.best == c.best } }
        lap("select")
        return Result(
            words: apply(words, accepted),
            replacements: accepted.map { Suggestion(span: $0.span, best: $0.best!, term: $0.term, margin: $0.margin) },
            suggestions: review.map { Suggestion(span: $0.span, best: $0.best!, term: $0.term, margin: $0.margin) },
            candidates: cands, terms: terms, timings: timings)
    }

    /// The joint's inputs for the jobs: their encoder frames and token states, each projected once.
    struct JointInputs {
        let encoder: [Float]
        let frameRow: [Int: Int]
        let states: JudgeModel.States
    }

    static func jointInputs(_ jobs: [Job], windows: [Window], model: JudgeModel, lap: (String) -> Void)
        -> JointInputs
    {
        var frameRow: [Int: Int] = [:], frames: [Int] = []
        for job in jobs {
            for source in job.sources where frameRow[source] == nil {
                frameRow[source] = frames.count
                frames.append(source)
            }
        }
        // Projected in chunks of frames, converted to fp32 on the way.
        let E = JudgeModel.encoderHidden, H = JudgeModel.hidden, chunk = 1024
        var encoder = [Float](repeating: 0, count: frames.count * H)
        let raw = UnsafeMutablePointer<Float>.allocate(capacity: chunk * E)
        defer { raw.deallocate() }
        for start in Swift.stride(from: 0, to: frames.count, by: chunk) {
            let n = min(chunk, frames.count - start)
            for r in 0..<n {
                let source = frames[start + r]
                windows[source / 100_000].features.withUnsafeBufferPointer { f in
                    let row = f.baseAddress! + source % 100_000 * E
                    for k in 0..<E { raw[r * E + k] = Float(row[k]) }
                }
            }
            encoder.withUnsafeMutableBufferPointer {
                JudgeModel.matmul(raw, model.encW, $0.baseAddress! + start * H, m: n, n: H, k: E, bias: model.encB)
            }
        }
        lap("encoder projection")
        let states = model.predict(jobs.map { ($0.prefix + $0.tokens, $0.prefix.count) })
        lap("predictor")
        return JointInputs(encoder: encoder, frameRow: frameRow, states: states)
    }

    /// log P(text | frames) of the jobs at `subset` with the given joint head.
    static func likelihoods(_ subset: [Int], of jobs: [Job], inputs: JointInputs, model: JudgeModel,
                            head: JudgeModel.Head, lap: (String) -> Void) -> [Double]
    {
        // Joint cells (encoder row, prediction row) and label requests (cell, token), each computed once.
        var cells: [(encoder: Int, prediction: Int)] = [], cellIndex: [Int: Int] = [:]
        var requests: [(cell: Int, token: Int)] = [], requestIndex: [Int: Int] = [:]
        var jobCells: [[Int]] = [], jobLabels: [[Int]] = []
        for q in subset {
            let job = jobs[q], U = job.tokens.count
            let rows = inputs.states.path[q][job.prefix.count...].map { inputs.states.row[$0]! }
            var ids = [Int](repeating: 0, count: job.sources.count * (U + 1))
            var labels = [Int](repeating: 0, count: job.sources.count * U)
            for (t, source) in job.sources.enumerated() {
                let e = inputs.frameRow[source]!
                for (u, p) in rows.enumerated() {
                    let key = e << 32 | p
                    let id = cellIndex[key] ?? {
                        cells.append((e, p))
                        cellIndex[key] = cells.count - 1
                        return cells.count - 1
                    }()
                    ids[t * (U + 1) + u] = id
                    if u < U {
                        let rkey = id << 16 | job.tokens[u]
                        labels[t * U + u] = requestIndex[rkey] ?? {
                            requests.append((id, job.tokens[u]))
                            requestIndex[rkey] = requests.count - 1
                            return requests.count - 1
                        }()
                    }
                }
            }
            jobCells.append(ids)
            jobLabels.append(labels)
        }
        lap("cells")
        let joint = model.joint(encoder: inputs.encoder, prediction: inputs.states.projected, cells: cells,
                                requests: requests, head: head)
        lap("joint")
        let ll = subset.indices.map { n in
            let job = jobs[subset[n]], U = job.tokens.count
            return JudgeModel.forward(
                T: job.sources.count, U: U, cell: { t, u in jobCells[n][t * (U + 1) + u] },
                label: { t, u in joint.label[jobLabels[n][t * U + u]] }, cells: joint)
        }
        lap("forward")
        return ll
    }

    /// Non-overlapping candidates above the threshold, larger margins first; respellings always.
    static func select(_ cands: [Candidate], above threshold: Double) -> [Candidate] {
        let pool = cands.enumerated().filter { $0.element.kind == "respell" || $0.element.margin! > threshold }
        let ordered = pool.sorted {
            let a = $0.element.kind == "respell" ? -Double.infinity : -$0.element.margin!
            let b = $1.element.kind == "respell" ? -Double.infinity : -$1.element.margin!
            return a < b || (a == b && $0.offset < $1.offset)
        }
        var chosen: [Candidate] = [], used = Set<Int>()
        for (_, c) in ordered where used.isDisjoint(with: c.i..<c.j) {
            chosen.append(c)
            used.formUnion(c.i..<c.j)
        }
        return chosen
    }

    /// Words with the accepted replacements. New words share the time of the words they replace.
    static func apply(_ words: [Word], _ accepted: [Candidate]) -> [Word] {
        var out: [Word] = [], k = 0
        for c in accepted.sorted(by: { $0.i < $1.i }) {
            out += words[k..<c.i]
            let t0 = words[c.i].start, t1 = words[c.j - 1].end
            let new = c.best!.split(separator: " ").map(String.init)
            let step = (t1 - t0) / Double(new.count)
            for (n, w) in new.enumerated() {
                out.append(Word(text: w, start: t0 + Double(n) * step, end: t0 + Double(n + 1) * step, conf: nil))
            }
            k = c.j
        }
        return out + words[k...]
    }
}

/// Parakeet v3, then the judge on the dictionary, on the encoder output of the same transcription.
/// `headModel` is the compiled Neural Engine head from `bench.export_head`.
func parakeetJudge(_ audio: URL, vocabulary: URL, headModel: URL) async throws -> Judge.Result {
    let windows = Judge.Windows()
    let version = AsrModelVersion.v3
    let asr = AsrManager(
        config: ASRConfig(
            tdtConfig: TdtConfig(blankId: version.blankId), encoderHiddenSize: version.encoderHiddenSize,
            parallelChunkConcurrency: parakeetWorkers,
            encoderOutputHandler: { windows.add($0) }))
    try await asr.loadModels(try await AsrModels.downloadAndLoad(version: version))
    // The judge's weights, tokenizer and joint head load while the audio is transcribed.
    async let setup = judgeSetup(headModel: headModel)
    var state = TdtDecoderState.make(decoderLayers: await asr.decoderLayerCount)
    let result = try await asr.transcribe(audio, decoderState: &state)
    let (judgeModel, tokenizer, head) = try await setup
    let terms = try JSONDecoder().decode([String].self, from: Data(contentsOf: vocabulary))
    return Judge.run(
        words: words(result), terms: terms,
        windows: windows.all.withLock { $0 }.sorted { $0.globalFrameOffset < $1.globalFrameOffset }, model: judgeModel,
        tokenizer: tokenizer, head: head)
}

private func judgeSetup(headModel: URL) async throws -> (JudgeModel, SentencePiece, ANEHead) {
    // The snapshot that bench.export_head also reads: the one refs/main points to.
    let repo = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".cache/huggingface/hub/models--mlx-community--parakeet-tdt-0.6b-v3")
    let commit = try String(contentsOf: repo.appending(path: "refs/main"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let snapshot = repo.appending(path: "snapshots/\(commit)")
    async let tokenizer = SentencePiece(model: snapshot.appending(path: "tokenizer.model"))
    let model = try JudgeModel(safetensors: snapshot.appending(path: "model.safetensors"))
    // The head runs once here, so the first real batch does not pay for its setup.
    let head = try ANEHead(model: headModel)
    try head.run(0)
    return (model, try await tokenizer, head)
}
