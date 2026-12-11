import Foundation

public enum Smoother {
    public static let model = "gemma-4-e4b-it-4bit"

    static let system = """
        Du bekommst in <absatz> einen Absatz aus der automatischen Abschrift eines gesprochenen deutschen \
        Forschungsinterviews. Die Spracherkennung macht Fehler: falsch erkannte Wörter, Sätze, die an der falschen \
        Stelle mit Punkt oder Fragezeichen enden, falsche Groß- und Kleinschreibung. Gesprochene Sprache hat außerdem \
        Füllwörter, Wiederholungen und abgebrochene Satzanfänge.

        Mach daraus eine saubere, gut lesbare Abschrift nah am Wortlaut: Korrigiere Erkennungsfehler, Satzzeichen und \
        Groß- und Kleinschreibung, lass Füllwörter, Wiederholungen und abgebrochene Satzanfänge weg und glätte den \
        Satzbau nur, wo er sonst schwer zu lesen ist. In <kontext> steht davor der vorige Absatz, nur zum Verständnis. \
        Antworte nur mit dem überarbeiteten Absatz in <absatz>…</absatz>.
        """

    static func smoothing(of transcript: Transcript, model: Gemma, progress: (Double) -> Void) throws
        -> Transcript.Smoothing
    {
        let known = try germanWords()
        let pieces = pieces(of: transcript) { paragraph in !transcript.edits.contains { $0.words == paragraph.words } }
        let marked = Cleanup.kept(in: transcript)
        let total = max(1, pieces.map(\.words.count).reduce(0, +))
        var changes: [Transcript.Smoothing.Change] = [], done = 0
        for piece in pieces {
            try Task.checkCancellation()
            let limit = min(3000, Int(Double(model.count(piece.words.joined(separator: " "))) * 1.5) + 30)
            let answer = try model.answer(system: system, user: request(piece), limit: limit, stop: "</absatz")
            for var change in Self.changes(of: piece, answer: answer.text, hitLimit: answer.hitLimit, known: known.contains) {
                if change.state == .applied, change.words.contains(where: marked.contains) {
                    (change.state, change.reason) = (.held, "marked")
                }
                changes.append(change)
            }
            done += piece.words.count
            progress(Double(done) / Double(total))
        }
        let paragraphs = transcript.paragraphs.map { transcript.kept($0.words) }
        return Transcript.Smoothing(model: Self.model, changes: holdingSentences(changes, in: paragraphs))
    }

    static func holdingSentences(_ changes: [Transcript.Smoothing.Change], in parts: [[(index: Int, text: String)]])
        -> [Transcript.Smoothing.Change]
    {
        var sentence: [Int: Int] = [:], ends: Set<Int> = [], n = 0
        for part in parts {
            for (k, word) in part.enumerated() {
                sentence[word.index] = n
                let next = k + 1 < part.count ? part[k + 1].text : ""
                if word.text.last.map(".?!".contains) == true, next.first?.isLowercase != true, !isAbbreviation(word.text) {
                    ends.insert(word.index)
                    n += 1
                }
            }
            n += 1
        }
        let sentences = changes.map { change in
            var ids = Set(change.words.compactMap { sentence[$0] })
            if let last = change.words.last(where: { sentence[$0] != nil }), ends.contains(last),
                change.text.last.map(".?!".contains) != true
            {
                ids.insert(sentence[last]! + 1)
            }
            return ids
        }
        var out = changes, grew = true
        while grew {
            let held = out.indices.filter { out[$0].state == .held }.reduce(into: Set<Int>()) { $0.formUnion(sentences[$1]) }
            let more = out.indices.filter { out[$0].state == .applied && !sentences[$0].isDisjoint(with: held) }
            for c in more { (out[c].state, out[c].reason) = (.held, "sentence") }
            grew = !more.isEmpty
        }
        return out
    }

    static func germanWords() throws -> Set<String> {
        let file = Bundle.module.url(forResource: "German.words", withExtension: "xz")!
        let data = try (Data(contentsOf: file) as NSData).decompressed(using: .lzma) as Data
        return Set(String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
    }

    public struct Piece: Sendable, Equatable {
        public var indices: [Int]
        public var words: [String]
        public var label: String
        public var context: (label: String, text: String)?
        public var first: Bool

        public static func == (a: Piece, b: Piece) -> Bool {
            a.indices == b.indices && a.words == b.words && a.label == b.label && a.first == b.first
                && a.context?.label == b.context?.label && a.context?.text == b.context?.text
        }
    }

    public static func pieces(of transcript: Transcript, include: (Transcript.Paragraph) -> Bool = { _ in true }) -> [Piece] {
        let paragraphs = transcript.paragraphs
        let texts = paragraphs.map { transcript.cleaned($0.words) }
        var out: [Piece] = []
        for (p, paragraph) in paragraphs.enumerated() where include(paragraph) {
            let words = texts[p]
            let context = p > 0 ? (label(of: paragraphs[p - 1].speaker, in: transcript), tail(texts[p - 1].map(\.text))) : nil
            var pieces: [[(index: Int, text: String)]] = [], current: [(index: Int, text: String)] = []
            for (k, word) in words.enumerated() {
                current.append(word)
                let next = k + 1 < words.count ? words[k + 1].text : ""
                if current.count >= 72, word.text.last.map(".?!".contains) == true, next.first?.isUppercase == true,
                    words.count - k - 1 >= 15
                {
                    pieces.append(current)
                    current = []
                } else if current.count >= 180 {
                    pieces.append(current)
                    current = []
                }
            }
            if !current.isEmpty { pieces.append(current) }
            for (n, piece) in pieces.enumerated() {
                out.append(Piece(
                    indices: piece.map(\.index), words: piece.map(\.text), label: label(of: paragraph.speaker, in: transcript),
                    context: context, first: n == 0))
            }
        }
        return out
    }

    static func label(of speaker: Int, in transcript: Transcript) -> String {
        switch speaker < transcript.roles.count ? transcript.roles[speaker] : nil {
        case .interviewer: "Interviewer"
        case .participant: "Befragte Person"
        case nil: "Person \(speaker + 1)"
        }
    }

    private static func tail(_ words: [String]) -> String {
        let text = words.joined(separator: " ")
        let split = text.split(whereSeparator: \.isWhitespace)
        return split.count <= 80 ? text : "… " + split.suffix(80).joined(separator: " ")
    }

    static func request(_ piece: Piece) -> String {
        let context = piece.context.map { "<kontext sprecher=\"\($0.label)\">\($0.text)</kontext>\n" } ?? ""
        return "Überarbeite diesen Absatz:\n\(context)<absatz sprecher=\"\(piece.label)\">\(piece.words.joined(separator: " "))</absatz>"
    }

    static func extract(_ raw: String, label: String) -> String {
        var out = raw.replacing(/(?s)<think>.*?<\/think>/, with: "")
        out = out.replacing(/(?s)^.*?<\/think>/, with: "", maxReplacements: 1).trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = out.firstMatch(of: /(?s)<absatz[^>]*>(.*?)(<\/absatz>?|<\/?$|$)/) { out = String(match.1) }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if let gap = out.firstRange(of: /\n\s*\n/) { out = String(out[..<gap.lowerBound]) }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.hasPrefix(label + ":") { out.removeFirst(label.count + 1) }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"„“"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return out.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func gate(_ words: [String], _ out: String, hitLimit: Bool) -> String? {
        if out.allSatisfy(\.isWhitespace) { return "empty" }
        if hitLimit { return "max tokens" }
        if out.contains(/Überarbeite|<absatz|<\/absatz|<kontext|Vorher \(|Befragte Person:|Interviewer:/) { return "echo" }
        let a = words.count { !key($0).isEmpty }
        let b = out.split(whereSeparator: \.isWhitespace).count { !key(String($0)).isEmpty }
        if a >= 4, !(0.5...1.3).contains(Double(b) / Double(a)) { return "ratio" }
        if a < 4, b > a + 3 { return "longer" }
        return nil
    }

    static func output(_ words: [String], _ answer: String, first: Bool) -> [String] {
        let had = Set(words.joined())
        let marks = Set("„“”\"‚‘’»«–—").subtracting(had)
        var out: [String] = []
        for word in answer.split(whereSeparator: \.isWhitespace).map({ String($0.filter { !marks.contains($0) }) }) {
            let word = had.contains(";") ? word : word.replacingOccurrences(of: ";", with: ",")
            if !out.isEmpty, !word.isEmpty, word.allSatisfy({ ",.:?!".contains($0) }) {
                out[out.count - 1] += word
            } else if !word.isEmpty {
                out.append(word)
            }
        }
        if first, let new = out.first, let old = words.first, key(new) == key(old), new.first != old.first {
            out[0] = String(old.prefix(1)) + new.dropFirst()
        }
        return out
    }

    struct Edit: Equatable {
        var range: Range<Int>
        var text: [String]
    }

    public enum Kind: Sendable { case form, omission, wording }

    static func edits(_ words: [String], _ out: [String]) -> [Edit] {
        let a = words.map(key), b = out.map(key)
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in a.indices {
            for j in b.indices {
                d[i + 1][j + 1] = min(d[i][j] + (a[i] == b[j] ? 0 : 1), d[i][j + 1] + 1, d[i + 1][j] + 1)
            }
        }
        var ops: [(Int?, Int?)] = []
        var i = a.count, j = b.count
        while i > 0 || j > 0 {
            if i > 0, j > 0, d[i][j] == d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1) {
                ops.append((i - 1, j - 1))
                (i, j) = (i - 1, j - 1)
            } else if i > 0, d[i][j] == d[i - 1][j] + 1 {
                ops.append((i - 1, nil))
                i -= 1
            } else {
                ops.append((nil, j - 1))
                j -= 1
            }
        }
        var spans: [Edit] = [], current: Edit?, position = 0
        for (i, j) in ops.reversed() {
            if let i, let j, words[i] == out[j] {
                if let span = current { spans.append(span) }
                current = nil
                position = i + 1
                continue
            }
            if current == nil { current = Edit(range: position..<position, text: []) }
            if let i {
                current!.range = current!.range.lowerBound..<i + 1
                position = i + 1
            }
            if let j { current!.text.append(out[j]) }
        }
        if let span = current { spans.append(span) }
        var fixed: [Edit] = []
        for var span in spans {
            if span.range.isEmpty {
                let at = span.range.lowerBound
                if at > 0, fixed.last?.range.upperBound != at {
                    span = Edit(range: at - 1..<at, text: [words[at - 1]] + span.text)
                } else if let last = fixed.last, last.range.upperBound == at {
                    fixed.removeLast()
                    span = Edit(range: last.range.lowerBound..<at, text: last.text + span.text)
                } else {
                    span = Edit(range: at..<at + 1, text: span.text + [words[at]])
                }
            }
            if let last = fixed.last, last.range.upperBound == span.range.lowerBound {
                fixed.removeLast()
                span = Edit(range: last.range.lowerBound..<span.range.upperBound, text: last.text + span.text)
            }
            fixed.append(span)
        }
        return fixed
    }

    static func kind(_ words: some Collection<String>, _ text: [String]) -> Kind {
        let a = words.flatMap { key($0).split(separator: " ") }, b = text.flatMap { key($0).split(separator: " ") }
        if a == b { return .form }
        var rest = a[...]
        let subsequence = b.allSatisfy { word in
            guard let at = rest.firstIndex(of: word) else { return false }
            rest = rest[(at + 1)...]
            return true
        }
        return subsequence ? .omission : .wording
    }

    public static func changes(of piece: Piece, answer raw: String, hitLimit: Bool, known: (String) -> Bool)
        -> [Transcript.Smoothing.Change]
    {
        let answer = extract(raw, label: piece.label)
        let limited = hitLimit && raw.firstMatch(of: /(?s)<absatz[^>]*>.*?<\/absatz/) == nil
        guard gate(piece.words, answer, hitLimit: limited) == nil else { return [] }
        let edits = edits(piece.words, output(piece.words, answer, first: piece.first))
        let why = reasons(piece.words, edits, context: piece.context?.text, known: known)
        let changes = zip(edits, why).map { edit, reason in
            Transcript.Smoothing.Change(
                words: piece.indices[edit.range.lowerBound]..<piece.indices[edit.range.upperBound - 1] + 1,
                text: edit.text.joined(separator: " "), state: reason == nil ? .applied : .held, reason: reason)
        }
        return holdingSentences(changes, in: [zip(piece.indices, piece.words).map { (index: $0, text: $1) }])
    }

    static func reasons(_ words: [String], _ edits: [Edit], context: String?, known: (String) -> Bool) -> [String?] {
        let contextWords = Set(guardWords(context.map { $0.split(whereSeparator: \.isWhitespace).map(String.init) } ?? []))
        let all = Set(guardWords(words)), stems = Set(all.map(stem))
        return edits.map { edit in
            guard keepsInnerCapitals(words[edit.range], edit.text) else { return "case" }
            let kind = kind(words[edit.range], edit.text)
            guard kind != .form else { return written(words[edit.range]) == written(edit.text) ? nil : "num" }
            let a = guardWords(Array(words[edit.range])), b = guardWords(edit.text)
            let added = b.filter { !all.contains($0) }
            let gone = a.filter { isContent($0) && !b.contains($0) }
            let cut = gone.filter { g in
                b.contains { $0.count >= 3 && g.hasPrefix($0) && g.count - $0.count >= 3 && !b.contains(String(g.dropFirst($0.count))) }
            }
            if !cut.isEmpty { return "cut " + cut.joined(separator: ",") }
            func own(_ w: String) -> Bool {
                stems.contains(stem(w)) || a.contains { prefix4(w) == prefix4($0) }
                    || gone.contains { recognitionFix($0, w, known: known) }
            }
            let restart = kind == .omission && repeatOrFiller(words, edit)
            let fromContext = added.filter { isContent($0) && contextWords.contains($0) && !own($0) }
            if !fromContext.isEmpty { return "ctx " + fromContext.joined(separator: ",") }
            if !restart, a.count(where: negations.contains) != b.count(where: negations.contains) { return "neg" }
            if !restart, numbers(a) != numbers(b) { return "num" }
            if counts(a.filter(degree.contains)) != counts(b.filter(degree.contains)) { return "deg" }
            let new = added.filter { isContent($0) && !isDigits($0) && !own($0) }
            return new.isEmpty ? nil : "new " + new.joined(separator: ",")
        }
    }

    static func isAbbreviation(_ word: String) -> Bool {
        let letters = word.filter { $0 != "." }
        return word.hasSuffix(".") && (word.dropLast().contains(".") || abbreviations.contains(letters.lowercased())
            || (1...2).contains(letters.count) && letters.allSatisfy(\.isNumber))
    }

    static func keepsInnerCapitals(_ words: some Sequence<String>, _ text: [String]) -> Bool {
        let letters = { (w: String) in String(w.filter(\.isLetter)) }
        var left = counts(text.map(letters))
        for word in words.map(letters) where zip(word, word.dropFirst()).contains(where: { $0.isLowercase && $1.isUppercase }) {
            guard let n = left[word], n > 0 else { return false }
            left[word] = n - 1
        }
        return true
    }

    static func recognitionFix(_ a: String, _ b: String, known: (String) -> Bool) -> Bool {
        a != b && !known(a) && known(b) && similarity(a, b) >= 65
    }

    static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        guard !x.isEmpty || !y.isEmpty else { return 100 }
        var row = Array(repeating: 0, count: y.count + 1)
        for i in x.indices {
            var diagonal = 0
            for j in y.indices {
                let above = row[j + 1]
                row[j + 1] = x[i] == y[j] ? diagonal + 1 : max(row[j + 1], row[j])
                diagonal = above
            }
        }
        return 100 * Double(2 * row[y.count]) / Double(x.count + y.count)
    }

    static func repeatOrFiller(_ words: [String], _ edit: Edit) -> Bool {
        let n = max(3, edit.range.count)
        let window = words[max(0, edit.range.lowerBound - n)..<min(words.count, edit.range.upperBound + n)].map(key)
        var gone = words[edit.range].map(key)
        for k in edit.text.map(key) {
            if let i = gone.firstIndex(of: k) { gone.remove(at: i) }
        }
        return gone.allSatisfy { k in k.isEmpty || fillers.contains(k) || window.count { $0 == k } >= 2 }
    }

    static func guardWords(_ tokens: [String]) -> [String] {
        tokens.flatMap { key($0).split(separator: " ").map { canon(String($0)) } }
    }

    private static func numbers(_ words: [String]) -> [String: Int] {
        counts(words.filter { numberWords[$0] != nil || $0.contains(where: \.isNumber) || $0.wholeMatch(of: numberPattern) != nil }
            .map { numberWords[$0] ?? (String($0.filter(\.isASCIIDigit)).nonEmpty ?? $0) })
    }

    private static func written(_ words: some Sequence<String>) -> [String] {
        words.joined(separator: " ").matches(of: /\d+(?:[.,]\d+)*/).map { $0.output.replacingOccurrences(of: ".", with: "") }
    }

    private static func counts(_ words: [String]) -> [String: Int] {
        words.reduce(into: [:]) { $0[$1, default: 0] += 1 }
    }

    static func canon(_ k: String) -> String {
        if let digits = numberWords[k] { return digits }
        for (short, long) in colloquial
        where k == short || k.hasPrefix(short) && k.unicodeScalars.count > short.unicodeScalars.count + 3 && prefixed.contains(short) {
            return long + k.dropFirst(short.count)
        }
        return k
    }

    static func stem(_ k: String) -> String {
        var k = canon(k)
        if k.unicodeScalars.count > 6, k.hasPrefix("ge") { k.removeFirst(2) }
        return prefix4(k)
    }

    private static func prefix4(_ k: String) -> String {
        String(String.UnicodeScalarView(k.unicodeScalars.prefix(4)))
    }

    private static func isContent(_ k: String) -> Bool {
        !k.isEmpty && !stopWords.contains(k) && k.unicodeScalars.count >= 3
    }

    private static func isDigits(_ k: String) -> Bool {
        !k.isEmpty && k.unicodeScalars.allSatisfy { $0.properties.numericType == .decimal || $0.properties.numericType == .digit }
    }

    static func key(_ text: String) -> String {
        let lower = text.precomposedStringWithCompatibilityMapping.lowercased().replacingOccurrences(of: "ß", with: "ss")
        var scalars = String.UnicodeScalarView()
        for scalar in lower.unicodeScalars {
            if "-‐–—/".unicodeScalars.contains(scalar) {
                scalars.append(" ")
            } else if scalar.properties.isWhitespace || scalar != "_" && isWordScalar(scalar) {
                scalars.append(scalar)
            }
        }
        return String(scalars).split(whereSeparator: \.isWhitespace).filter { !fillerSounds.contains(String($0)) }
            .joined(separator: " ")
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: scalar.properties.numericType != nil
        }
    }

    static let abbreviations: Set = [
        "dr", "prof", "nr", "st", "hr", "fr", "bzw", "ca", "vgl", "usw", "etc", "ggf", "evtl", "inkl", "max", "min", "mio",
        "mrd", "tel", "str", "abs", "bspw", "sog", "z", "u", "d", "s",
    ]
    static let fillerSounds: Set = ["äh", "ähm", "öh", "öhm", "hm", "hmm", "mhm", "uh", "uhm", "erm", "ah"]
    static let fillers: Set = [
        "äh", "ähm", "öh", "hm", "mhm", "also", "halt", "so", "ja", "eben", "irgendwie", "quasi", "sozusagen", "dann",
        "mal", "na", "nun", "und", "da", "was", "ne",
    ]
    static let negations = Set("""
        kein keine keinem keinen keiner keines nein nicht nichts nie niemals niemand niemanden nirgends nirgendwo ohne weder
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    static let degree = Set("""
        absolut alle allen alles beide beiden bestimmt bisschen definitiv eher eigentlich einige einigen einiger einiges \
        etwa etwas eventuell extrem fast ganz gar häufig immer jede jeden jeder jedes kaum manche manchen manchmal mehr \
        mehrere meist meistens möglicherweise nur oft relativ sehr selten sicher sicherlich total trotzdem unbedingt \
        vermutlich viel viele vielen vieles vielleicht wahrscheinlich wenig wenige weniger wenigsten ziemlich öfter \
        überhaupt
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    static let stopWords = Set("""
        ab aber ach als also am an auch auf aus bei beim bin bis bist da dabei dafür daher dahin damit dann daran darauf \
        darf darfst darüber das dass davon dazu dein dem den denn der des dich die dies diese diesem diesen dieser dieses \
        dir doch dort du durch durfte durften dürfen dürft dürfte dürften eben ein eine einem einen einer eines einfach \
        einmal er erst es euch für gegen genau gerade gewesen geworden gut hab habe haben halt hat hatte hatten hier \
        hinter ich ihm ihn ihnen ihr ihre ihrem ihren ihrer im in irgendwie ist ja jene jetzt kann kannst konnte konnten \
        können könnt könnte könnten mag magst mal man mein meine meinem meinen meiner mich mir mit mochte muss musst \
        musste mussten möchte möchten möchtest mögen müssen müsst müsste müssten na nach naja ne neben nein noch nun ob \
        oder oh ok okay quasi schon sein seine seinem seinen seiner seit sich sie sind so soll sollen sollst sollt sollte \
        sollten sondern sozusagen um und uns unser unsere unter vom von vor war waren warum was weil welche welchen \
        welcher welches wenn wer werden weshalb wie wieder wieso will willst wir wird wo wollen wollt wollte wollten \
        worden wurde wurden würde würden zu zum zur zwischen über
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    static let numberWords = [
        "null": "0", "eins": "1", "zwei": "2", "drei": "3", "vier": "4", "fünf": "5", "sechs": "6", "sieben": "7",
        "acht": "8", "neun": "9", "zehn": "10", "elf": "11", "zwölf": "12", "zwanzig": "20", "dreissig": "30",
        "vierzig": "40", "fünfzig": "50", "hundert": "100", "tausend": "1000",
    ]
    nonisolated(unsafe) static let numberPattern =
        /\d+|\w*(zehn|zig|ssig)|hundert\w*|tausend\w*|million\w*|milliard\w*|prozent|hälfte|drittel|viertel|zweit\w*|dritt\w*|viert\w*|fünft\w*/
    static let colloquial = [
        ("drauf", "darauf"), ("drin", "darin"), ("dran", "daran"), ("drüber", "darüber"), ("drunter", "darunter"),
        ("raus", "heraus"), ("rein", "herein"), ("rauf", "herauf"), ("runter", "herunter"), ("rüber", "herüber"),
        ("nee", "nein"), ("nö", "nein"), ("nix", "nichts"), ("nich", "nicht"), ("sowas", "soetwas"),
    ]
    static let prefixed: Set = ["raus", "rein", "rauf", "runter", "rüber"]
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}
