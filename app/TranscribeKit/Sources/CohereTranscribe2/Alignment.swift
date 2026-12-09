import Foundation

/// Word times from the encoder's two timestamp heads, as mlx-audio's `cohere_asr_v2/alignment.py` places them: a CTC
/// forced alignment of the transcript's words gives each word's frames, and a dynamic program moves its start and end
/// to the boundary head's most likely frames near them.
public enum Alignment {
    /// mlx-audio's WordAligner.align: words with times in seconds, `offset` added.
    /// `ctc` is the word timestamp head's logits, frame-major with `vocabulary` labels per frame, of which the first
    /// `(length + 7) / 8` frames are used; `boundary` the boundary head's, two per frame (start, end); `length` the
    /// window's valid feature frames. In Chinese and Japanese ("zh", "ja") each piece is a word.
    public static func words(
        text: String, language: String, ctc: [Float], vocabulary: Int, boundary: [Float], length: Int,
        offset: Double, tokenizer: Tokenizer
    ) throws -> [(text: String, start: Double, end: Double)] {
        let ids = tokenizer.encode(text)
        let eachPieceAWord = language == "ja" || language == "zh"
        var words: [String] = []
        var labels: [Int] = []
        var lastLabel: [Int] = []  // per word, the end of its labels in `labels`
        var groupStart = 0
        while groupStart < ids.count {
            var groupEnd = groupStart + 1
            while !eachPieceAWord, groupEnd < ids.count, !tokenizer.startsWord[ids[groupEnd]] { groupEnd += 1 }
            let word = tokenizer.decode(Array(ids[groupStart..<groupEnd]), skipSpecial: false)
            groupStart = groupEnd
            let normalized = normalize(word, keepSpaces: true, language: language)
            let count = labels.count
            for id in normalized.isEmpty ? [] : tokenizer.encode(normalized) {
                let label = tokenizer.ctcLabel[id]
                if label >= 0 {
                    labels.append(label)
                } else if label == Tokenizer.outsideLabels {
                    throw CohereTranscribe2Error.pieceOutsideCTCVocabulary(normalize(piece: tokenizer.pieces[id]))
                }
            }
            if labels.count > count {
                words.append(word)
                lastLabel.append(labels.count)
            }
        }
        guard !labels.isEmpty else { return [] }
        guard vocabulary == tokenizer.ctcCount + 1 else {
            throw CohereTranscribe2Error.vocabularyMismatch(encoder: vocabulary, tokenizer: tokenizer.ctcCount + 1)
        }
        let spans = try ctcSpans(
            ctc: ctc, vocabulary: vocabulary, frames: min((length + 7) / 8, ctc.count / vocabulary), labels: labels)
        // each word's start and end, in feature frames: 8 per encoder frame
        var anchors: [Int] = []
        anchors.reserveCapacity(2 * words.count)
        var firstLabel = 0
        for end in lastLabel {
            anchors.append(spans[2 * firstLabel] * 8)
            anchors.append(spans[2 * (end - 1) + 1] * 8)
            firstLabel = end
        }
        // log sigmoid of the boundary logits as NumPy computes it, the last frame repeated
        let rows = min(length, boundary.count / 2)
        guard rows > 0 else { throw CohereTranscribe2Error.noBoundaryPlacement }
        var starts = [Double](repeating: 0, count: rows + 1), ends = starts
        for frame in 0..<rows {
            starts[frame] = -logAddExp(0, -Double(boundary[2 * frame]))
            ends[frame] = -logAddExp(0, -Double(boundary[2 * frame + 1]))
        }
        starts[rows] = starts[rows - 1]
        ends[rows] = ends[rows - 1]
        guard let frames = placeBoundaries(starts: starts, ends: ends, anchors: anchors) else {
            throw CohereTranscribe2Error.noBoundaryPlacement
        }
        return words.indices.map {
            (words[$0], rounded(offset + Double(frames[2 * $0]) * 0.01), rounded(offset + Double(frames[2 * $0 + 1]) * 0.01))
        }
    }

    /// Python's `round(seconds, 3)`: the nearest of the decimals, ties to even on the exact binary value.
    static func rounded(_ seconds: Double) -> Double {
        Double(String(format: "%.3f", seconds))!
    }

    /// NumPy's `logaddexp`.
    private static func logAddExp(_ x: Double, _ y: Double) -> Double {
        if x == y { return x + M_LN2 }
        let difference = x - y
        if difference > 0 { return x + log1p(exp(-difference)) }
        if difference <= 0 { return y + log1p(exp(difference)) }
        return difference
    }

    /// The text as the CTC vocabulary has it: NFKC, case folded, without control characters, punctuation or symbols
    /// except a decimal point between digits, single spaces; without spaces (in Chinese and Japanese, or with
    /// `keepSpaces` off) every point is kept.
    static func normalize(_ text: String, keepSpaces: Bool, language: String?) -> String {
        let keepSpaces = keepSpaces && language != "ja" && language != "zh"
        let scalars = Array(text.precomposedStringWithCompatibilityMapping.unicodeScalars)
        var result = String.UnicodeScalarView()
        var lastWasSpace = false
        for (index, scalar) in scalars.enumerated() {
            if isSpace(scalar) {
                if keepSpaces, !result.isEmpty, !lastWasSpace {
                    result.append(" ")
                    lastWasSpace = true
                }
                continue
            }
            lastWasSpace = false
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned:
                continue
            case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation,
                .finalPunctuation, .otherPunctuation, .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
                let betweenDigits =
                    index > 0 && index < scalars.count - 1 && isDigit(scalars[index - 1]) && isDigit(scalars[index + 1])
                if scalar == "." || scalar == "\u{066B}", betweenDigits || !keepSpaces { result.append(".") }
            default:
                // Python's `casefold`, which Foundation's folding equals but for Cherokee, whose capitals are the folded
                // form, and the old Cyrillic letter variants
                switch scalar.value {
                case 0x41...0x5A: result.append(Unicode.Scalar(scalar.value + 0x20)!)
                case 0...0x7F, 0x13A0...0x13F5: result.append(scalar)
                case 0x13F8...0x13FD: result.append(Unicode.Scalar(scalar.value - 8)!)
                case 0xAB70...0xABBF: result.append(Unicode.Scalar(scalar.value - 0xAB70 + 0x13A0)!)
                case 0x1C80...0x1C88:
                    result.append(["в", "д", "о", "с", "т", "т", "ъ", "ѣ", "\u{A64B}"][Int(scalar.value - 0x1C80)])
                default: result += String(scalar).folding(options: .caseInsensitive, locale: nil).unicodeScalars
                }
            }
        }
        if result.last == " " { result.removeLast() }
        return String(result)
    }

    /// A tokenizer piece as a piece of the CTC vocabulary ("" if nothing is left): byte pieces as they are, else the
    /// normalized text after its "▁".
    static func normalize(piece: String) -> String {
        let utf8 = Array(piece.utf8)
        if utf8.count == 6, utf8.starts(with: Array("<0x".utf8)), utf8[5] == UInt8(ascii: ">"),
            utf8[3...4].allSatisfy({ $0 < 128 && Character(Unicode.Scalar($0)).isHexDigit })
        {
            return piece
        }
        var body = piece.unicodeScalars[...]
        let prefix = body.first == "▁"
        if prefix { body = body.dropFirst() }
        let normalized = normalize(String(body), keepSpaces: false, language: nil)
        return normalized.isEmpty ? "" : (prefix ? "▁" : "") + normalized
    }

    /// Python's `str.isspace`.
    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || (0x1C...0x1F).contains(scalar.value)
    }

    /// Python's `str.isdigit`.
    private static func isDigit(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.numericType == .decimal || scalar.properties.numericType == .digit
    }

    /// Viterbi CTC forced alignment, the first of equal options (stay, one state on, two states on) at each step:
    /// the encoder frames [first, last + 1) of each label, flat. The blank is the last label.
    static func ctcSpans(ctc: [Float], vocabulary: Int, frames: Int, labels: [Int]) throws -> [Int] {
        guard frames > 0 else { throw CohereTranscribe2Error.tooFewFramesForCTC }
        let blank = vocabulary - 1
        let states = 2 * labels.count + 1
        var targets = [Int](repeating: blank, count: states)
        var skip = [Bool](repeating: false, count: states)
        for (k, label) in labels.enumerated() {
            targets[2 * k + 1] = label
            skip[2 * k + 1] = k > 0 && label != labels[k - 1]
        }
        var previous = [Double](repeating: -.infinity, count: states)
        previous[0] = Double(ctc[blank])
        previous[1] = Double(ctc[labels[0]])
        var current = previous
        var back = [UInt8](repeating: 0, count: frames * states)
        for frame in 1..<max(1, frames) {
            let row = frame * vocabulary
            let moves = frame * states
            current[0] = previous[0] + Double(ctc[row + blank])
            for state in 1..<states {
                var best = previous[state], move: UInt8 = 0
                if previous[state - 1] > best {
                    best = previous[state - 1]
                    move = 1
                }
                if skip[state], previous[state - 2] > best {
                    best = previous[state - 2]
                    move = 2
                }
                back[moves + state] = move
                current[state] = best + Double(ctc[row + targets[state]])
            }
            swap(&previous, &current)
        }
        var state = previous[states - 1] >= previous[states - 2] ? states - 1 : states - 2
        guard previous[state].isFinite else { throw CohereTranscribe2Error.tooFewFramesForCTC }
        var spans = [Int](repeating: 0, count: 2 * labels.count)
        for frame in stride(from: frames - 1, through: 0, by: -1) {
            if state % 2 == 1 {
                if spans[state] == 0 { spans[state] = frame + 1 }  // the end, met first going back
                spans[state - 1] = frame
            }
            state -= Int(back[frame * states + state])
        }
        return spans
    }

    /// The starts and ends of the words, flat, `start_1 < end_1 <= start_2 < end_2 <= ...`, each word at least 6
    /// frames long and each boundary within 48 frames of its anchor, maximizing the boundary scores less 0.05 per frame
    /// away from the anchors; nil if no placement fits. `anchors` are the CTC starts and ends, flat.
    static func placeBoundaries(starts: [Double], ends: [Double], anchors: [Int]) -> [Int]? {
        let window = 48, penalty = 0.05, minDuration = 6, width = 2 * window + 1
        let unreachable = -1e18
        let positions = starts.count
        var lows = [Int](repeating: 0, count: anchors.count)
        // per boundary and position in its window, the position in the previous boundary's window it continues
        var back = [Int](repeating: 0, count: anchors.count * width)
        var values = [Double](repeating: 0, count: width)
        // the running maximum of the previous boundary's values and, among equals, its latest position
        var best = values
        var bestIndex = [Int](repeating: 0, count: width)
        var previousLow = 0, previousCount = 0
        for boundary in anchors.indices {
            let anchor = anchors[boundary]
            let low = max(0, anchor - window)
            let high = min(positions - 1, anchor + window)
            guard low <= high else { return nil }
            let scores = boundary % 2 == 0 ? starts : ends
            let gap = boundary % 2 == 1 ? minDuration : 0
            var top = -Double.infinity
            for k in 0...(high - low) {
                let position = low + k
                var value = scores[position] - penalty * Double(abs(position - anchor))
                if boundary > 0 {
                    // a start no earlier than the previous end, an end at least `minDuration` after its start
                    let latest = min(position - gap, previousLow + previousCount - 1) - previousLow
                    let reached = latest >= 0 ? best[latest] : unreachable
                    value = reached > unreachable / 2 ? value + reached : unreachable
                    back[boundary * width + k] = latest >= 0 ? bestIndex[latest] : 0
                }
                values[k] = value
                top = max(top, value)
            }
            guard top >= unreachable / 2 else { return nil }
            lows[boundary] = low
            previousLow = low
            previousCount = high - low + 1
            var running = -Double.infinity, runningIndex = 0
            for k in 0..<previousCount {
                running = max(running, values[k])
                if values[k] >= running { runningIndex = k }
                best[k] = running
                bestIndex[k] = runningIndex
            }
        }
        // the first of equal maxima
        var last = 0
        for k in 0..<previousCount where values[k] > values[last] { last = k }
        var path = [Int](repeating: 0, count: anchors.count)
        var position = previousLow + last
        path[anchors.count - 1] = position
        for boundary in stride(from: anchors.count - 1, to: 0, by: -1) {
            position = lows[boundary - 1] + back[boundary * width + position - lows[boundary]]
            path[boundary - 1] = position
        }
        return path
    }
}
