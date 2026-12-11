import AppKit
import TranscribeKit

extension Change {
    /// What the change is called in the Edit menu. In German a noun, as macOS composes „%@ widerrufen“: where the
    /// English name is also a button's or menu item's, it has a key of its own.
    func name(by actor: Actor) -> String {
        switch self {
        case .text: actor == .user ? String(localized: "Typing") : String(localized: "Edit Text")
        case .words: String(localized: "Edit Text")
        case .mark(let address, let action):
            switch (action, address.first) {
            case (.accept, "r"): String(localized: "Apply Smoothing")
            case (.accept, _): String(localized: "Accept Suggestion")
            case (.dismiss, _): String(localized: "Dismiss Suggestion (undo name)", defaultValue: "Dismiss Suggestion")
            case (.revert, "r"): String(localized: "Revert Smoothing")
            case (.revert, _): String(localized: "Revert Correction")
            }
        case .revertAll: String(localized: "Revert All Corrections")
        case .revertSmoothing: String(localized: "Revert All Smoothing")
        case .speaker(_, nil, nil, _?): String(localized: "Change Roles")
        case .speaker(_, nil, _?, nil): String(localized: "Change Speaker Color")
        case .speaker: String(localized: "Rename Speaker (undo name)", defaultValue: "Rename Speaker")
        case .assign: String(localized: "Change Speaker")
        case .laugh(nil, _): String(localized: "Add Laughter (undo name)", defaultValue: "Add Laughter")
        case .laugh(_, nil): String(localized: "Remove Laughter (undo name)", defaultValue: "Remove Laughter")
        case .laugh: String(localized: "Change Laughter")
        case .dictionary: String(localized: "Change Dictionary")
        case .title: String(localized: "Rename Interview")
        case .laterCorrections: String(localized: "Correct Later Occurrences")
        case .recording: String(localized: "Locate Recording")
        }
    }
}

// MARK: Fix once

extension Transcript {
    /// The spell checker's language for the transcript; without one, corrections are not carried further.
    @MainActor
    var spellLanguage: String? {
        language.map(\.rawValue).flatMap { NSSpellChecker.shared.availableLanguages.contains($0) ? $0 : nil }
    }

    /// The corrections carried further on (`laterCorrections(since:in:language:rejected:)`), as the system spell checker
    /// judges the words.
    @MainActor
    func laterCorrections(since earlier: [Int: String], in visited: Range<Int>, language: String) -> [Change.Correction] {
        laterCorrections(since: earlier, in: visited, language: language) { word, language in
            NSSpellChecker.shared.checkSpelling(
                of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
            ).location != NSNotFound
        }
    }
}

extension NSSpellChecker {
    @MainActor private static var unresponsiveLanguages: Set<String> = []

    @MainActor
    private func languagesToWarm(for language: String) -> [String] {
        var list = [language]
        if language != "en", availableLanguages.contains("en") { list.append("en") }
        return list
    }

    @MainActor
    func isReady(for language: String) -> Bool {
        languagesToWarm(for: language).allSatisfy { Self.unresponsiveLanguages.contains($0) || hasLoadedWords(of: $0) }
    }

    @MainActor
    func warmWords(of language: String) async {
        for lang in languagesToWarm(for: language) {
            guard !Self.unresponsiveLanguages.contains(lang), !hasLoadedWords(of: lang) else { continue }
            let deadline = ContinuousClock.now + .seconds(10)
            while !hasLoadedWords(of: lang), ContinuousClock.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !Task.isCancelled, !hasLoadedWords(of: lang) {
                Self.unresponsiveLanguages.insert(lang)
            }
        }
    }

    private func hasLoadedWords(of language: String) -> Bool {
        !(completions(
            forPartialWordRange: NSRange(location: 0, length: 0), in: "", language: language, inSpellDocumentWithTag: 0
        ) ?? []).isEmpty
    }
}

// MARK: History

/// Each interview's changes, in order, for undo and redo: one history per interview, which the window's Edit menu and
/// `rigo undo` take back from the newest, whoever made them.
extension EditHistory.Entry {
    var title: String {
        actor == .agent ? String(localized: "\(name) (Agent)") : name
    }
}

@MainActor @Observable
final class Edits {
    typealias Entry = EditHistory.Entry
    typealias History = EditHistory.History
    typealias Origin = EditHistory.Origin

    @ObservationIgnored private var store = EditHistory()
    private(set) var histories: [UUID: History] = [:]
    @ObservationIgnored var last: (id: UUID, origin: Origin, count: Int)? {
        store.last.map { ($0.id, $0.origin, $0.count) }
    }

    nonisolated init() {}

    func record(_ entry: Entry, of id: UUID, from origin: Origin) {
        store.record(entry, of: id, from: origin)
        histories = store.histories
    }

    func closeTyping(_ id: UUID) {
        guard store.histories[id]?.done.last?.typing != nil else { return }
        store.closeTyping(id)
        histories = store.histories
    }

    func takeUndo(_ id: UUID) -> Entry? {
        guard let entry = store.takeUndo(id) else { return nil }
        histories = store.histories
        return entry
    }

    func takeRedo(_ id: UUID) -> Entry? {
        guard let entry = store.takeRedo(id) else { return nil }
        histories = store.histories
        return entry
    }

    func undid(_ entry: Entry, of id: UUID) {
        store.undid(entry, of: id)
        histories = store.histories
    }

    func redid(_ entry: Entry, of id: UUID) {
        store.redid(entry, of: id)
        histories = store.histories
    }

    func forget(_ id: UUID) {
        guard store.histories[id] != nil else { return }
        store.forget(id)
        histories = store.histories
    }
}
