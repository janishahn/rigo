import FluidAudio
import Foundation
import Synchronization

/// Dictionary terms, with Parakeet as the judge. Recognized words that look or sound like a term are scored against
/// the audio with the term in their place and as recognized, on the encoder output of the transcription itself:
/// margin = log P(term | audio) − log P(recognized words | audio). The benchmark's `app+judge` system measures it.
public enum Judge {
    /// Matches with a margin above this are applied automatically. At 0, the controls with absent terms on the
    /// benchmark had "Aber" become "Uber" twice (+1.18, +0.18), and the term sets one right match (+1.49), which is
    /// suggested.
    public static let auto = 2.0
    /// Names used elsewhere in the interview (`Pipeline.recurringNames`) with a margin above this are suggested; they
    /// are never applied unasked.
    public static let names = 0.0
    /// Matches with a margin above this are suggested; the others are left out. On the benchmark's term sets and
    /// interviews, the 13 matches from −8 to −5 all made the text better, and the controls with absent terms had one
    /// there; below −8, wrong ones begin.
    public static let review = -8.0

    /// Recognized words scored on each side of a candidate, and words before those that condition the prediction
    /// network without being scored.
    static let context = 2
    static let prefixWords = 8
    /// Seconds of audio scored before and after the words.
    static let pad = 0.15
    static let frameSeconds = 0.08
    static let minChars = 0.6
    static let minSound = 0.75
    /// Endings after a term that make the words an inflected form of it, which is not a candidate.
    static let inflections: Set<String> = ["s", "es", "e", "n", "en", "er", "ern", "ns"]

    typealias Word = (text: String, start: Double, end: Double)

    /// Recognized words that may be a term: `variants` are the texts that may replace them, the term with their
    /// punctuation. A respelling has the term's letters already, so it is not scored.
    struct Candidate {
        let words: Range<Int>
        let term: String
        let span: String
        let variants: [String]
        let isRespelling: Bool
    }

    /// The matches of the terms in the words, judged on the encoder windows of their recording: every candidate above
    /// `review` that no larger margin overlaps, and every respelling, in the order of the words.
    static func matches(
        _ words: [Word], terms: [String], windows: [Window], model: JudgeModel, tokenizer: SentencePiece
    ) throws -> [Transcript.Match] {
        let cands = candidates(words, terms: terms)
        try Task.checkCancellation()
        let scoredCands = cands.indices.filter { !cands[$0].isRespelling }
        let candidateScores = Dictionary(
            uniqueKeysWithValues: zip(
                scoredCands,
                try scores(
                    of: scoredCands.map { (cands[$0].words, [cands[$0].span] + cands[$0].variants) }, in: words,
                    windows: windows, model: model, tokenizer: tokenizer)))
        let judged = cands.enumerated().map { k, c in
            // [original, variants...]
            guard let scores = candidateScores[k] else {
                return Transcript.Match(words: c.words, text: c.variants[0], term: c.term, margin: nil)
            }
            // The likeliest variant; the first of equals.
            let best = scores.indices.dropFirst().max {
                scores[$0] < scores[$1] || (scores[$0] == scores[$1] && $0 > $1)
            }!
            return Transcript.Match(
                words: c.words, text: c.variants[best - 1], term: c.term,
                margin: ((scores[best] - scores[0]) * 1000).rounded() / 1000)
        }
        return select(judged, above: review).sorted { $0.words.lowerBound < $1.words.lowerBound }
    }

    /// How much likelier each alternative's text is than the words it would replace: log P(its text | audio) −
    /// log P(the words | audio), judged on the encoder windows of their recording.
    static func margins(
        of alternatives: [Transcript.Alternative], in words: [Word], windows: [Window], model: JudgeModel,
        tokenizer: SentencePiece
    ) throws -> [Double] {
        let items = alternatives.map { ($0.words, [words[$0.words].map(\.text).joined(separator: " "), $0.text]) }
        return try scores(of: items, in: words, windows: windows, model: model, tokenizer: tokenizer).map {
            (($0[1] - $0[0]) * 1000).rounded() / 1000
        }
    }

    /// log P(text | audio) of each text of an item in place of its words, with `context` recognized words on each
    /// side scored too. One scoring job per distinct (frames, prefix, text).
    static func scores(
        of items: [(words: Range<Int>, texts: [String])], in words: [Word], windows: [Window], model: JudgeModel,
        tokenizer: SentencePiece
    ) throws -> [[Double]] {
        var tokenizer = tokenizer
        let totalFrames = windows.map { $0.globalFrameOffset + $0.frames }.max() ?? 0
        var jobs: [Job] = [], jobIndex: [Job: Int] = [:]
        let itemJobs = try items.map { item in
            let a = max(0, item.words.lowerBound - context), b = min(words.count, item.words.upperBound + context)
            let f0 = max(0, Int((words[a].start - pad) / frameSeconds))
            let f1 = min(totalFrames, Int(((words[b - 1].end + pad) / frameSeconds).rounded(.up)))
            guard f0 < f1 else { throw JudgeError.wordsAfterRecording }
            let sources = frameSources(windows, from: f0, to: f1).map { $0.window * 100_000 + $0.frame }
            let left = words[a..<item.words.lowerBound].map(\.text), right = words[item.words.upperBound..<b].map(\.text)
            let prefixText = words[max(0, a - prefixWords)..<a].map(\.text).joined(separator: " ")
            let prefix = prefixText.isEmpty ? [] : tokenizer.encode(prefixText)
            return item.texts.map { x in
                // An empty text is the words left out.
                let tokens = tokenizer.encode((left + [x] + right).filter { !$0.isEmpty }.joined(separator: " "))
                let job = Job(sources: sources, prefix: prefix, tokens: tokens)
                if let hit = jobIndex[job] { return hit }
                jobIndex[job] = jobs.count
                jobs.append(job)
                return jobs.count - 1
            }
        }
        try Task.checkCancellation()
        let ll = try likelihoods(of: jobs, windows: windows, model: model)
        return itemJobs.map { $0.map { ll[$0] } }
    }

    /// Non-overlapping matches above the threshold, larger margins first; respellings always. Among equal margins,
    /// the earlier candidate.
    static func select(_ matches: [Transcript.Match], above threshold: Double) -> [Transcript.Match] {
        let pool = matches.enumerated().filter { $0.element.margin.map { $0 > threshold } ?? true }
        let ordered = pool.sorted {
            let a = $0.element.margin ?? .infinity, b = $1.element.margin ?? .infinity
            return a > b || (a == b && $0.offset < $1.offset)
        }
        var chosen: [Transcript.Match] = [], used = IndexSet()
        for (_, m) in ordered where !used.intersects(integersIn: m.words) {
            chosen.append(m)
            used.insert(integersIn: m.words)
        }
        return chosen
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
    static func similar(_ text: String, termLetters t: [Unicode.Scalar], termSound kt: [UInt8]) -> Double? {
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
        for start in 0...(haystack.count - needle.count)
        where haystack[start..<start + needle.count].elementsEqual(needle) {
            let end = start + needle.count
            if (start == 0 || !isWord(haystack[start - 1])) && (end == haystack.count || !isWord(haystack[end])) {
                return true
            }
        }
        return false
    }

    // MARK: Candidates

    /// The candidates of all terms, in the order of the terms.
    static func candidates(_ words: [Word], terms: [String]) -> [Candidate] {
        let wordLetters = words.map { letters($0.text) }
        let wordSound = words.map { koelnerLetters($0.text) }
        let punct = words.map { splitPunct($0.text) }
        let letterCount = wordLetters.reduce(into: [0]) { $0.append($0.last! + $1.count) }  // letters before word i
        // Per term, in parallel.
        let results = Mutex([[Candidate]](repeating: [], count: terms.count))
        DispatchQueue.concurrentPerform(iterations: terms.count) { k in
            let found = candidates(
                terms[k], words: words, wordLetters: wordLetters, wordSound: wordSound, punct: punct,
                letterCount: letterCount)
            results.withLock { $0[k] = found }
        }
        return results.withLock { $0.flatMap { $0 } }
    }

    private static func candidates(
        _ term: String, words: [Word], wordLetters: [[Unicode.Scalar]], wordSound: [[UInt8]],
        punct: [(lead: String, core: String, trail: String)], letterCount: [Int]
    ) -> [Candidate] {
        var out: [Candidate] = []
        let t = letters(term)
        guard t.count >= 3 else { return [] }
        let kt = koelner(term)
        let termWords = term.split(whereSeparator: \.isWhitespace)
        let n = termWords.count
        let tWords = Array(termWords.map { string(letters(String($0))) }.joined(separator: " ").unicodeScalars)
        // Spoken, the parts of a hyphenated term may be words of their own: "Mecklenburg vor Pommern".
        let parts = term.split { $0.isWhitespace || $0 == "-" }.count
        for m in max(1, n - 1)...max(n, parts) + 1 where m <= words.count {
            for i in 0...(words.count - m) {
                // Everything below needs this ratio, except a respelling, which has ratio 1.
                let count = letterCount[i + m] - letterCount[i]
                let ratio = Double(count) / Double(t.count)
                guard count > 0, 0.65 <= ratio, ratio <= 1.5 else { continue }
                let s = Array(wordLetters[i..<i + m].joined())
                let span = words[i..<i + m].map(\.text).joined(separator: " ")
                if s == t {
                    let stripped = string(
                        span.unicodeScalars.filter { isWord($0) || $0.properties.isWhitespace || $0 == "-" })
                    // Not across the end of a sentence: "eine E Mail. Adresse steht" is no "E-Mail-Adresse".
                    let ends = punct[i..<i + m - 1].contains { $0.trail.contains(where: ".?!".contains) }
                    if stripped.lowercased() != term.lowercased() && !span.lowercased().contains(term.lowercased())
                        && !ends
                    {
                        out.append(Candidate(
                            words: i..<i + m, term: term, span: span,
                            variants: [punct[i].lead + term + punct[i + m - 1].trail], isRespelling: true))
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
                let lead = punct[i].lead, core = punct[i + m - 1].core, trail = punct[i + m - 1].trail
                if m > n {
                    let sub = [i, i + 1].map { k in similarity(Array(wordLetters[k..<k + m - 1].joined()), t) }
                    if sub.max()! >= chars { continue }
                }
                var variants = [lead + term + trail]
                if core.hasSuffix("s") && !term.hasSuffix("s") { variants.append(lead + term + "s" + trail) }
                out.append(Candidate(words: i..<i + m, term: term, span: span, variants: variants, isRespelling: false))
            }
        }
        guard n <= 1 else { return out }
        // A part of a hyphenated compound may be the term: "SARS-Software" -> "SaaS-Software".
        for (i, w) in words.enumerated() where w.text.contains("-") {
            let parts = w.text.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            for (p, part) in parts.enumerated() {
                if letters(part) == t || similar(part, termLetters: t, termSound: kt) == nil { continue }
                let (lead, _, trail) = splitPunct(part)
                let new = (parts[..<p] + [lead + term + trail] + parts[(p + 1)...]).joined(separator: "-")
                out.append(Candidate(words: i..<i + 1, term: term, span: w.text, variants: [new], isRespelling: false))
            }
        }
        return out
    }

    // MARK: Encoder frames

    #if arch(arm64)
    typealias Feature = Float16
    #else
    /// Intel Macs have no Float16. The app is built for Apple Silicon only; this lets its package compile for Intel.
    typealias Feature = Float
    #endif

    /// One encoder window: frame-major features [frames x 1024] in fp16, which holds the Neural Engine's output
    /// exactly; local frame f is global frame f + globalFrameOffset.
    struct Window: Sendable {
        let features: [Feature]
        let frames: Int
        let globalFrameOffset: Int
    }

    /// The encoder windows of one transcription, collected from FluidAudio's workers: their features where
    /// `keepingFeatures`, and where each window of the recording ends.
    final class Windows: Sendable {
        private let all = Mutex<[Window]>([])
        private let allEnds = Mutex<[Double]>([])
        let keepingFeatures: Bool

        init(keepingFeatures: Bool = true) { self.keepingFeatures = keepingFeatures }

        func add(_ w: EncoderWindow) {
            precondition(w.contextFrames == 0, "mel context windows are not supported")
            let end = Double(w.globalFrameOffset + w.frames) * Judge.frameSeconds
            if !w.seamRepair { allEnds.withLock { $0.append(end) } }
            guard keepingFeatures else { return }
            let window = Window(
                features: w.features.map { Feature($0) }, frames: w.frames, globalFrameOffset: w.globalFrameOffset)
            all.withLock { $0.append(window) }
        }

        /// The windows in the order of their frames.
        var sorted: [Window] { all.withLock { $0 }.sorted { $0.globalFrameOffset < $1.globalFrameOffset } }

        /// Where the windows of the recording end, in seconds, in order, without the seam-gap repair's probes and
        /// without the last window, which ends with the recording.
        var ends: [Double] { Array(allEnds.withLock { $0 }.sorted().dropLast()) }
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

    /// log P(text | frames) of each job. Every encoder frame and prediction state is projected once, and every joint
    /// cell (frame, state) is computed once, whichever jobs share it.
    static func likelihoods(of jobs: [Job], windows: [Window], model: JudgeModel) throws -> [Double] {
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
        let states = try model.predict(jobs.map { ($0.prefix + $0.tokens, $0.prefix.count) })

        // Joint cells (encoder row, prediction row) and label requests (cell, token), each computed once.
        var cells: [(encoder: Int, prediction: Int)] = [], cellIndex: [Int: Int] = [:]
        var requests: [(cell: Int, token: Int)] = [], requestIndex: [Int: Int] = [:]
        var jobCells: [[Int]] = [], jobLabels: [[Int]] = []
        for (q, job) in jobs.enumerated() {
            let U = job.tokens.count
            let rows = states.path[q][job.prefix.count...].map { states.row[$0]! }
            var ids = [Int](repeating: 0, count: job.sources.count * (U + 1))
            var labels = [Int](repeating: 0, count: job.sources.count * U)
            for (t, source) in job.sources.enumerated() {
                let e = frameRow[source]!
                for (u, p) in rows.enumerated() {
                    let key = e << 32 | p
                    let id =
                        cellIndex[key] ?? {
                            cells.append((e, p))
                            cellIndex[key] = cells.count - 1
                            return cells.count - 1
                        }()
                    ids[t * (U + 1) + u] = id
                    if u < U {
                        let rkey = id << 16 | job.tokens[u]
                        labels[t * U + u] =
                            requestIndex[rkey] ?? {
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
        let joint = try model.joint(encoder: encoder, prediction: states.projected, cells: cells, requests: requests)
        return jobs.indices.map { n in
            let job = jobs[n], U = job.tokens.count
            return JudgeModel.forward(
                T: job.sources.count, U: U, cell: { t, u in jobCells[n][t * (U + 1) + u] },
                label: { t, u in joint.label[jobLabels[n][t * U + u]] }, cells: joint)
        }
    }
}

/// Why the dictionary judge could not run.
enum JudgeError: LocalizedError {
    /// The server did not answer a download with the bytes asked for.
    case download(URL, status: Int)
    /// A file of the judge does not have the content it needs.
    case badFile(URL)
    /// A word is after the end of the recording's audio, so the words are not the recording's.
    case wordsAfterRecording

    var errorDescription: String? {
        switch self {
        case .download(let url, let status):
            "The word-checking model could not be downloaded: \(url.host() ?? "the server") answered with status "
                + "\(status)."
        case .badFile(let url): "The word-checking model’s file “\(url.lastPathComponent)” is not as expected."
        case .wordsAfterRecording: "The transcript’s words go on after the end of the recording."
        }
    }
}
