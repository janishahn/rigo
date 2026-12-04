extension String {
    /// The string in at most `length` characters, its middle left out where it is longer, for a name cut where AppKit
    /// cannot cut it, such as a pop-up button's item: interview names often differ only at their end (a date, a
    /// number).
    func truncatedInMiddle(_ length: Int) -> String {
        guard count > length else { return self }
        return prefix(length / 2) + "…" + suffix(length - length / 2 - 1)
    }
}
