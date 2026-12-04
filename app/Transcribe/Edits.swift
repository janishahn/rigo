import AppKit
import TranscribeKit

/// Who made a change. Undo names an agent's changes as theirs; the transcript does not record it.
enum Actor: String, Codable, Sendable {
    case user, agent
}

extension Change {
    /// What the change is called in the Edit menu. In German a noun, as macOS composes „%@ widerrufen“: where the
    /// English name is also a button's or menu item's, it has a key of its own.
    func name(by actor: Actor) -> String {
        switch self {
        case .text: actor == .user ? String(localized: "Typing") : String(localized: "Edit Text")
        case .words: String(localized: "Edit Text")
        case .mark(let address, let action):
            switch (action, address.first) {
            case (.confirm, _): String(localized: "Looks Right (undo name)", defaultValue: "Looks Right")
            case (.accept, "h"): String(localized: "Replace (undo name)", defaultValue: "Replace")
            case (.accept, "r"): String(localized: "Apply Smoothing")
            case (.accept, _): String(localized: "Accept Suggestion")
            case (.dismiss, "h"): String(localized: "Keep Words")
            case (.dismiss, _): String(localized: "Dismiss Suggestion (undo name)", defaultValue: "Dismiss Suggestion")
            case (.revert, "r"): String(localized: "Revert Smoothing")
            case (.revert, _): String(localized: "Revert Correction")
            }
        case .revertAll: String(localized: "Revert All Corrections")
        case .revertSmoothing: String(localized: "Revert All Smoothing")
        case .speaker(_, nil, nil, _?): String(localized: "Change Roles")
        case .speaker: String(localized: "Rename Speaker (undo name)", defaultValue: "Rename Speaker")
        case .assign: String(localized: "Change Speaker")
        case .laugh(nil, _): String(localized: "Add Laughter (undo name)", defaultValue: "Add Laughter")
        case .laugh(_, nil): String(localized: "Remove Laughter (undo name)", defaultValue: "Remove Laughter")
        case .laugh: String(localized: "Change Laughter")
        case .dictionary: String(localized: "Change Dictionary")
        case .title: String(localized: "Rename Interview")
        case .laterCorrections: String(localized: "Correct Later Occurrences")
        case .recording: String(localized: "Locate Recording")
        case .passage(nil, let new?) where new.codes.isEmpty: String(localized: "Edit Note")
        case .passage(nil, _): String(localized: "Code Selection (undo name)", defaultValue: "Code Selection")
        case .passage(_, nil): String(localized: "Remove Passage")
        case .passage(let old?, let new?) where old.words == new.words && old.codes == new.codes: String(localized: "Edit Note")
        case .passage(let old?, let new?) where old.words == new.words: String(localized: "Change Codes")
        case .passage: String(localized: "Change Passage")
        case .summary: String(localized: "Edit Summary")
        case .fact: String(localized: "Edit Fact")
        case .caseSummary: String(localized: "Edit Case Summary")
        }
    }
}

extension ProjectChange {
    /// What the change is called in the Edit menu, as `Change.name(by:)` names a change of an interview.
    var name: String {
        switch self {
        case .newCode: String(localized: "New Code (undo name)", defaultValue: "New Code")
        case .renameCode: String(localized: "Rename Code")
        case .defineCode: String(localized: "Edit Definition")
        case .example(_, nil): String(localized: "Remove Example (undo name)", defaultValue: "Remove Example")
        case .example: String(localized: "Use as Example (undo name)", defaultValue: "Use as Example")
        case .moveCode: String(localized: "Move Code")
        case .deleteCode: String(localized: "Delete Code (undo name)", defaultValue: "Delete Code")
        case .newFact: String(localized: "New Fact (undo name)", defaultValue: "New Fact")
        case .renameFact: String(localized: "Rename Fact")
        case .deleteFact: String(localized: "Delete Fact (undo name)", defaultValue: "Delete Fact")
        case .guide: String(localized: "Change Guide")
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
        var loaded: Set<String> = []
        return laterCorrections(since: earlier, in: visited, language: language) { word, language in
            if loaded.insert(language).inserted { NSSpellChecker.shared.loadWordsBlocking(of: language) }
            return NSSpellChecker.shared.checkSpelling(
                of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
            ).location != NSNotFound
        }
    }
}

// MARK: History

/// Each interview's changes, in order, for undo and redo: one history per interview, which the window's Edit menu and
/// `rigo undo` take back from the newest, whoever made them; and one of the changes of the project's codes, facts and
/// guide (`ProjectChange`), which `rigo project undo` takes back. The Edit menu takes back the newest change of the
/// histories the window shows.
@MainActor @Observable
final class Edits {
    struct Entry {
        let name: String
        let actor: Actor
        let date: Date
        let before: InterviewState
        var after: InterviewState
        /// What the user is typing in, while typing there adds to this entry.
        var typing: Typing?

        /// The name in the Edit menu.
        var title: String {
            actor == .agent ? String(localized: "\(name) (Agent)") : name
        }
    }

    /// Where typing adds to one entry: a paragraph, by its first word; a summary, by its main code; the case summary.
    enum Typing: Equatable {
        case paragraph(Int)
        case summary(UUID)
        case caseSummary
    }

    struct History {
        var done: [Entry] = []
        var undone: [Entry] = []
    }

    /// A change of the whole project, with the project before and after it: the codes, facts and guide, and the
    /// passages, summaries and values of every interview it changed.
    struct ProjectEntry {
        let change: ProjectChange
        let name: String
        let actor: Actor
        let date: Date
        var before: Project
        var after: Project

        var title: String {
            actor == .agent ? String(localized: "\(name) (Agent)") : name
        }
    }

    struct ProjectHistory {
        var done: [ProjectEntry] = []
        var undone: [ProjectEntry] = []
    }

    /// A history the Edit menu takes from: an interview's, or the project's.
    enum Source: Equatable {
        case interview(UUID)
        case project
    }

    /// Where the last change that did not come from typing came from, so its window shows it.
    enum Origin {
        case window, agent, undo, redo
    }

    private(set) var histories: [UUID: History] = [:]
    private(set) var project = ProjectHistory()
    @ObservationIgnored private(set) var last: (id: UUID, origin: Origin, count: Int)?
    @ObservationIgnored private var count = 0
    /// Undo goes back this far.
    private static let limit = 500

    nonisolated init() {}

    func record(_ entry: Entry, of id: UUID, from origin: Origin) {
        var history = histories[id] ?? History()
        history.undone = []
        // A new change ends what redo offers in every history the Edit menu shows with this one.
        project.undone = []
        if let typing = entry.typing, let top = history.done.last, top.typing == typing {
            history.done[history.done.count - 1].after = entry.after
        } else {
            if !history.done.isEmpty { history.done[history.done.count - 1].typing = nil }
            history.done.append(entry)
            if history.done.count > Self.limit { history.done.removeFirst() }
        }
        histories[id] = history
        if entry.typing == nil { moved(id, origin) }
    }

    /// Ends the typing that adds to the newest entry: the caret moved, or something else changed the interview.
    func closeTyping(_ id: UUID) {
        guard let count = histories[id]?.done.count, count > 0, histories[id]!.done[count - 1].typing != nil else { return }
        histories[id]!.done[count - 1].typing = nil
    }

    func takeUndo(_ id: UUID) -> Entry? {
        histories[id]?.done.popLast()
    }

    func takeRedo(_ id: UUID) -> Entry? {
        histories[id]?.undone.popLast()
    }

    func undid(_ entry: Entry, of id: UUID) {
        var entry = entry
        entry.typing = nil
        histories[id, default: History()].undone.append(entry)
        moved(id, .undo)
    }

    func redid(_ entry: Entry, of id: UUID) {
        histories[id, default: History()].done.append(entry)
        moved(id, .redo)
    }

    func forget(_ id: UUID) {
        histories[id] = nil
    }

    func record(_ entry: ProjectEntry) {
        project.undone = []
        project.done.append(entry)
        if project.done.count > Self.limit { project.done.removeFirst() }
        for id in histories.keys {
            histories[id]!.undone = []
            // Typing after this change is a step after it.
            closeTyping(id)
        }
    }

    func takeProjectUndo() -> ProjectEntry? {
        project.done.popLast()
    }

    func takeProjectRedo() -> ProjectEntry? {
        project.undone.popLast()
    }

    func projectUndid(_ entry: ProjectEntry) {
        project.undone.append(entry)
        for id in histories.keys { closeTyping(id) }
    }

    func projectRedid(_ entry: ProjectEntry) {
        project.done.append(entry)
        for id in histories.keys { closeTyping(id) }
    }

    /// The history whose newest change Undo takes back in a window that shows an interview, or every interview (nil):
    /// that interview's or the project's, whichever changed last.
    func undoSource(showing id: UUID?) -> Source? {
        var newest: (source: Source, date: Date)?
        for (key, history) in histories where id == nil || key == id {
            if let entry = history.done.last, entry.date > newest?.date ?? .distantPast { newest = (.interview(key), entry.date) }
        }
        if let entry = project.done.last, entry.date > newest?.date ?? .distantPast { newest = (.project, entry.date) }
        return newest?.source
    }

    /// The history whose change Redo makes again: the one taken back last, which is the oldest of those on top.
    func redoSource(showing id: UUID?) -> Source? {
        var oldest: (source: Source, date: Date)?
        for (key, history) in histories where id == nil || key == id {
            if let entry = history.undone.last, entry.date < oldest?.date ?? .distantFuture { oldest = (.interview(key), entry.date) }
        }
        if let entry = project.undone.last, entry.date < oldest?.date ?? .distantFuture { oldest = (.project, entry.date) }
        return oldest?.source
    }

    /// The name of the change Undo or Redo would take from a history, as the Edit menu shows it.
    func title(of source: Source, redo: Bool) -> String? {
        switch source {
        case .interview(let id): (redo ? histories[id]?.undone.last : histories[id]?.done.last)?.title
        case .project: (redo ? project.undone.last : project.done.last)?.title
        }
    }

    private func moved(_ id: UUID, _ origin: Origin) {
        count += 1
        last = (id, origin, count)
    }
}
