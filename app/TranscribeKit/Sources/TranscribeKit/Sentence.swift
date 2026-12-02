/// What a word's punctuation and first letter tell of the sentence it is in.
enum Sentence {
    /// Whether a word ends a sentence: in ".", "?" or "!", not in "..." and not as an abbreviation ("bzw.", "z.B.",
    /// "3.").
    static func ends(_ word: String) -> Bool {
        let word = String(word.reversed().drop { "\"'»«“”)".contains($0) }.reversed()).lowercased()
        guard let last = word.last, ".?!".contains(last), !word.hasSuffix("..."), !word.hasSuffix("…") else {
            return false
        }
        guard last == "." else { return true }
        let letters = word.dropLast()
        let parts = letters.split(separator: ".", omittingEmptySubsequences: false)
        return !(abbreviations.contains(String(letters)) || !letters.isEmpty && letters.allSatisfy(\.isNumber)
            || parts.count >= 2 && parts.allSatisfy { $0.count == 1 && $0.first?.isLetter == true })
    }

    /// Abbreviations a sentence's end would be mistaken for, without their last ".".
    static let abbreviations: Set = [
        "z.b", "bzw", "ca", "d.h", "usw", "u.a", "dr", "prof", "nr", "ggf", "evtl", "vgl", "etc", "o.ä", "u.s.w",
        "z.t", "s", "bspw", "inkl", "max", "min", "mio", "mrd", "jh", "jhd", "st",
    ]

    /// Whether a word's first letter or digit is a lowercase letter.
    static func startsLowercase(_ word: String) -> Bool {
        word.first(where: isLetterOrNumber)?.isLowercase == true
    }

    /// A word without the punctuation after it.
    static func withoutTrailing(_ word: String) -> String {
        String(word.reversed().drop { !isLetterOrNumber($0) }.reversed())
    }

    /// The punctuation after a word.
    static func trailing(_ word: String) -> String {
        String(word.reversed().prefix { !isLetterOrNumber($0) }.reversed())
    }

    static func isLetterOrNumber(_ character: Character) -> Bool { character.isLetter || character.isNumber }
}
