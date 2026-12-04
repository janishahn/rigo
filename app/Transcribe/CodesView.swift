import AppKit
import SwiftUI
import TranscribeKit

/// The project's codes and their passages (the sidebar's Codes): the codebook as an outline beside the selected code,
/// with its definition, its example and its passages by interview.
struct CodesView: View {
    @ObservedObject var document: ProjectDocument
    /// Plays a passage: `editor.open(_:of:undoManager:)` opens its interview's recording, unless it is open already.
    let editor: EditorModel
    @Binding var selection: SidebarItem?
    /// Shows an interview's transcript at recognized words.
    let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void
    @Environment(\.undoManager) private var undoManager
    @State private var selected: UUID?
    @State private var adding: NewCode?
    @State private var editingGuide = false
    @State private var deleting: Code?
    /// Whether a code's name is being typed in the outline.
    @State private var editingName = false

    var body: some View {
        let project = document.project
        Group {
            if project.codes.isEmpty && adding == nil {
                ContentUnavailableView {
                    Text("No Codes")
                } actions: {
                    HStack(spacing: Space.s) {
                        guideButton
                        Button("New Code") { adding = NewCode(parent: nil) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        CodeOutline(
                            document: document, rows: rows(of: project), selection: $selected, adding: $adding,
                            editingName: $editingName, delete: askToDelete)
                            .focusedValue(\.textField, editingName)
                        Divider()
                        // New Code shows only its icon where both names do not fit, as German's do not.
                        ViewThatFits(in: .horizontal) {
                            footer(newCodeStyle: .titleAndIcon)
                            footer(newCodeStyle: .iconOnly)
                        }
                        .buttonStyle(.borderless)
                        .padding(.horizontal, Space.row)
                        .padding(.vertical, Space.s)
                    }
                    .frame(width: 250)
                    .background(Color(nsColor: .controlBackgroundColor))
                    Divider()
                    if let code = selected.flatMap(project.code) {
                        CodeDetail(document: document, code: code, editor: editor, reveal: reveal)
                            .id(code.id)
                    } else {
                        Color.clear
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: Palette.paper))
        .sheet(isPresented: $editingGuide) {
            GuideSheet(document: document)
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { code in
            Button("Delete", role: .destructive) { delete(code.id) }
        } message: { code in
            Text(consequence(of: code))
        }
        // A code deleted, by undo or an agent, leaves the first one selected.
        .onChange(of: project.codes.map(\.id), initial: true) { _, ids in
            if selected.map(ids.contains) != true { selected = ids.first }
        }
        // The passage playing is of the code that was shown; the new one's list cannot pause it.
        .onChange(of: selected) { editor.player?.pause() }
        .onDisappear {
            // What played of a passage stops, unless the window now shows its transcript, which plays its own.
            guard let id = editor.interview, selection != .interview(id) else { return }
            editor.playback.close()
            editor.interview = nil
        }
    }

    private func footer(newCodeStyle: some LabelStyle) -> some View {
        HStack(spacing: Space.s) {
            Menu {
                Button("New Code") { adding = NewCode(parent: nil) }
                Button("New Subcode") { adding = NewCode(parent: selected) }
                    .disabled(selected == nil)
            } label: {
                Label("New Code", systemImage: "plus")
                    .labelStyle(newCodeStyle)
            } primaryAction: {
                adding = NewCode(parent: nil)
            }
            .menuStyle(.button)
            .fixedSize()
            .help("New Code")
            Spacer()
            guideButton
                .fixedSize()
        }
    }

    @ViewBuilder
    private var guideButton: some View {
        if document.project.guide.isEmpty {
            Button("Add Guide…") { editingGuide = true }
        } else {
            Button("Edit Guide…") { editingGuide = true }
        }
    }

    private func rows(of project: Project) -> [CodeOutline.Row] {
        let counts = project.counts()
        return project.codes.map { CodeOutline.Row(id: $0.id, parent: $0.parent, name: $0.name, count: counts[$0.id] ?? 0) }
    }

    /// Deletes a code at once where it takes nothing with it, else after saying what it takes.
    private func askToDelete(_ id: UUID) {
        guard let code = document.project.code(id) else { return }
        if document.project.counts()[id] == nil && document.project.subcodes(of: id).isEmpty && summaries(of: id) == 0 {
            delete(id)
        } else {
            deleting = code
        }
    }

    private func delete(_ id: UUID) {
        _ = try? document.apply(.deleteCode(id), by: .user, undoManager: undoManager)
    }

    /// The interviews with a summary of the code in the table.
    private func summaries(of id: UUID) -> Int {
        document.project.interviews.count { $0.summaries[id] != nil }
    }

    /// The line before deleting: what goes with the code.
    private func consequence(of code: Code) -> String {
        let passages = document.project.counts()[code.id] ?? 0
        let hasSummaries = summaries(of: code.id) > 0
        if document.project.subcodes(of: code.id).isEmpty {
            if !hasSummaries { return String(localized: "\(passages) passages lose this code.") }
            return passages == 0
                ? String(localized: "Its summaries in the table are deleted too.")
                : String(localized: "\(passages) passages lose this code, and its summaries in the table are deleted.")
        }
        let line = passages == 0
            ? String(localized: "Its subcodes are deleted too.")
            : String(localized: "Its subcodes are deleted too, and \(passages) passages lose them.")
        guard hasSummaries else { return line }
        return line + " " + String(localized: "Its summaries in the table are deleted too. (after its subcodes)", defaultValue: "Its summaries in the table are deleted too.")
    }
}

// MARK: - A code

/// The selected code: where it is, its name, its definition and example, and its passages by interview, which play
/// and open in their transcript.
struct CodeDetail: View {
    @ObservedObject var document: ProjectDocument
    let code: Code
    let editor: EditorModel
    let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void
    @Environment(\.undoManager) private var undoManager
    @State private var definition = ""
    @FocusState private var defining: Bool
    /// The interview the list keeps to; nil for all.
    @State private var interview: UUID?
    @State private var subcode = SubcodeFilter.all
    @State private var chosen: Set<UUID> = []
    @State private var expanded: Set<UUID> = []
    /// The passage whose play button was pressed last.
    @State private var playing: UUID?
    @State private var groups: [InterviewPassages] = []
    @State private var example: Item?
    @State private var numbers = CitationNumbers()
    /// The most the filters take, so a long interview or subcode name cuts their title instead of widening the
    /// header. A pop-up is as wide as its longest item, so it keeps its width whatever it shows.
    static let filterWidth: CGFloat = 180

    enum SubcodeFilter: Hashable {
        /// The code's passages and its subcodes'.
        case all
        /// The passages with the code and none of its subcodes.
        case none
        case code(UUID)
    }

    /// The subcodes of the code's a passage has, as its pop-up shows them.
    enum SubcodeSelection: Hashable {
        /// The code itself.
        case none
        case one(UUID)
        /// Several, shown until the user picks one or No Subcode, which replaces them.
        case multiple([UUID])
    }

    /// A passage as the list shows it.
    struct Item: Identifiable {
        let interview: UUID
        let passage: Transcript.Passage
        let text: String
        let start: TimeInterval
        let end: TimeInterval
        /// The numbers its first and last paragraphs are cited by (`Transcript.citationNumbers()`); nil where they
        /// read as nothing.
        let numbers: ClosedRange<Int>?
        /// The recording's, for the clock's form.
        let duration: TimeInterval

        var id: UUID { passage.id }

        /// Its paragraphs as cited, "4" or "4–5", as the coding export cites them.
        var paragraphs: String? {
            numbers.map { $0.lowerBound == $0.upperBound ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }
        }
    }

    struct InterviewPassages: Identifiable {
        let interview: Interview
        let items: [Item]

        var id: UUID { interview.id }
    }

    /// What the list is read from; a change reads it again.
    private struct Source: Equatable {
        let code: UUID
        let codes: Set<UUID>
        let example: PassageRef?
        let revisions: [UUID: Int]
        let interviews: [String]
    }

    var body: some View {
        let project = document.project
        let subcodes = subcodeTitles(in: project)
        let shown = filtered(in: project)
        List(selection: $chosen) {
            header(project, subcodes: subcodes, shown: shown)
                .selectionDisabled()
                .listRowSeparator(.hidden)
            ForEach(shown) { group in
                Section {
                    ForEach(group.items) { row($0, subcodes: subcodes) }
                } header: {
                    Text(group.interview.title)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .focusedSceneValue(\.passagePlayback, playback)
        .contextMenu(forSelectionType: UUID.self) { ids in
            if ids.count == 1, let item = item(ids.first) { menu(item) }
        } primaryAction: { ids in
            if let item = item(ids.first) { reveal(item.interview, item.passage.words, nil) }
        }
        .onChange(of: source(project), initial: true) { load() }
        .onChange(of: groups.map(\.id)) { _, ids in
            if let interview, !ids.contains(interview) { self.interview = nil }
        }
        .onChange(of: subcodes.map(\.id)) { _, ids in
            if case .code(let id) = subcode, !ids.contains(id) { subcode = .all }
        }
        .onChange(of: code.definition, initial: true) { _, new in
            if !defining { definition = new }
        }
        .onChange(of: defining) { _, now in
            if !now { commitDefinition() }
        }
        .onDisappear { commitDefinition() }
    }

    // MARK: Header

    private func header(_ project: Project, subcodes: [(id: UUID, title: String)], shown: [InterviewPassages]) -> some View {
        let path = project.path(of: code.id).dropLast()
        let count = shown.reduce(0) { $0 + $1.items.count }
        return VStack(alignment: .leading, spacing: Space.xs) {
            if !path.isEmpty {
                Text(path.map(\.name).joined(separator: " › ") + " ›")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text(code.name)
                .font(.title2.weight(.semibold))
            TextField("Definition", text: $definition, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...12)
                .focused($defining)
                .focusedValue(\.textField, true)
                // Losing the keyboard stores it.
                .onSubmit { defining = false }
            if let example { exampleLine(example, in: project) }
            HStack(spacing: Space.s) {
                Picker("Interview", selection: $interview) {
                    Text("All Interviews").tag(UUID?.none)
                    if !groups.isEmpty { Divider() }
                    ForEach(groups) { group in
                        Text(group.interview.title.truncatedInMiddle(40)).tag(UUID?.some(group.interview.id))
                    }
                }
                .labelsHidden()
                .frame(width: Self.filterWidth, alignment: .leading)
                .disabled(groups.isEmpty)
                if !subcodes.isEmpty {
                    Picker("Subcode", selection: $subcode) {
                        Text("All Subcodes").tag(SubcodeFilter.all)
                        Text("No Subcode").tag(SubcodeFilter.none)
                        Divider()
                        ForEach(subcodes, id: \.id) { subcode in
                            Text(subcode.title).tag(SubcodeFilter.code(subcode.id))
                        }
                    }
                    .labelsHidden()
                    .frame(width: Self.filterWidth, alignment: .leading)
                }
                Spacer()
                Text(count == 0 ? String(localized: "No Passages") : String(localized: "\(count) passages in \(shown.count) interviews"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.top, Space.s)
        }
        .padding(.top, Space.xl)
        .padding(.bottom, Space.s)
        .padding(.horizontal, Space.s)
    }

    /// The example, which opens in its transcript.
    private func exampleLine(_ example: Item, in project: Project) -> some View {
        let title = project.interviews.first { $0.id == example.interview }?.title ?? ""
        let line = example.paragraphs.map { paragraphs in
            let cited = String(localized: "para. \(paragraphs)")
            return String(localized: "Example: “\(example.text)” · \(title), \(cited)")
        } ?? String(localized: "Example: “\(example.text)” · \(title)")
        return Button { reveal(example.interview, example.passage.words, nil) } label: {
            Text(line)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Show in Transcript") { reveal(example.interview, example.passage.words, nil) }
            Button("Remove Example") { setExample(nil) }
        }
    }

    // MARK: Passages

    private func row(_ item: Item, subcodes: [(id: UUID, title: String)]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            VStack(alignment: .trailing, spacing: Space.xxs) {
                if let paragraphs = item.paragraphs { Text("para. \(paragraphs)") }
                playButton(item)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .frame(width: 72, alignment: .trailing)
            VStack(alignment: .leading, spacing: Space.xs) {
                PassageText(text: item.text, expanded: Binding(
                    get: { expanded.contains(item.id) }, set: { if $0 { expanded.insert(item.id) } else { expanded.remove(item.id) } }))
                if let note = item.passage.note {
                    Text(note)
                        .font(.callout)
                        .italic()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            Spacer(minLength: 0)
            if !subcodes.isEmpty {
                let selection = given(item.passage, among: subcodes)
                let names = several(selection, subcodes)
                Picker("Subcode", selection: Binding(get: { selection }, set: { give(item, $0, subcodes) })) {
                    if let names {
                        Text(names).tag(selection)
                        Divider()
                    }
                    Text("No Subcode").tag(SubcodeSelection.none)
                    Divider()
                    ForEach(subcodes, id: \.id) { subcode in
                        Text(subcode.title).tag(SubcodeSelection.one(subcode.id))
                    }
                }
                .labelsHidden()
                .frame(width: 170, alignment: .trailing)
                .help(names ?? "")
            }
        }
        .padding(.vertical, Space.s)
        // The pop-ups end where the header's count does.
        .padding(.trailing, Space.s)
    }

    /// Plays the passage and pauses at its end; pauses it while it plays.
    private func playButton(_ item: Item) -> some View {
        let isPlaying = isPlaying(item)
        let clock = { (seconds: TimeInterval) in Style.clock(seconds, duration: item.duration) }
        return Button {
            toggle(item, isPlaying: isPlaying)
        } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .foregroundStyle(.tint)
                Text(clock(item.start))
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(isPlaying ? String(localized: "Pause") : String(localized: "Play \(clock(item.start))–\(clock(item.end))"))
    }

    private func isPlaying(_ item: Item) -> Bool {
        playing == item.id && editor.interview == item.interview && editor.player?.isPlaying == true
    }

    private func toggle(_ item: Item, isPlaying: Bool) {
        if isPlaying {
            editor.player?.pause()
            return
        }
        if editor.interview != item.interview { editor.open(item.interview, of: document, undoManager: undoManager) }
        guard editor.player != nil else { return NSSound.beep() }
        playing = item.id
        editor.playSection(from: item.start, to: item.end)
    }

    /// ⌘K plays the selected passage, or pauses the one playing.
    private var playback: PassagePlaybackAction? {
        guard let item = chosen.count == 1 ? item(chosen.first) : item(playing) else { return nil }
        let isPlaying = isPlaying(item)
        return PassagePlaybackAction(isPlaying: isPlaying) { toggle(item, isPlaying: isPlaying) }
    }

    @ViewBuilder
    private func menu(_ item: Item) -> some View {
        Button("Show in Transcript") { reveal(item.interview, item.passage.words, nil) }
        if example?.id == item.id {
            Button("Remove Example") { setExample(nil) }
        } else {
            Button("Use as Example") { setExample(PassageRef(interview: item.interview, passage: item.id)) }
        }
    }

    // MARK: Reading

    /// The groups and passages the filters keep.
    private func filtered(in project: Project) -> [InterviewPassages] {
        let below = project.subtree(of: code.id).subtracting([code.id])
        let wanted: (Transcript.Passage) -> Bool
        switch subcode {
        case .all: wanted = { _ in true }
        case .none: wanted = { !$0.codes.contains(where: below.contains) }
        case .code(let id):
            let codes = project.subtree(of: id)
            wanted = { $0.codes.contains(where: codes.contains) }
        }
        return groups.compactMap { group in
            guard interview == nil || group.id == interview else { return nil }
            let items = group.items.filter { wanted($0.passage) }
            return items.isEmpty ? nil : InterviewPassages(interview: group.interview, items: items)
        }
    }

    /// The code's subcodes, theirs and so on, in the outline's order, named by their path below the code.
    private func subcodeTitles(in project: Project) -> [(id: UUID, title: String)] {
        var out: [(id: UUID, title: String)] = []
        func add(under parent: UUID, prefix: String) {
            for code in project.subcodes(of: parent) where !out.contains(where: { $0.id == code.id }) {
                out.append((code.id, prefix + code.name))
                add(under: code.id, prefix: prefix + code.name + " › ")
            }
        }
        add(under: code.id, prefix: "")
        return out
    }

    private func source(_ project: Project) -> Source {
        Source(
            code: code.id, codes: project.subtree(of: code.id), example: code.example, revisions: project.revisions,
            interviews: project.interviews.map { $0.id.uuidString + $0.title })
    }

    /// Reads the passages with the code or one of its subcodes as they read now, once per change, not per drawing.
    private func load() {
        let project = document.project
        let codes = project.subtree(of: code.id)
        let example = project.example(of: code.id)
        self.example = nil
        groups = project.interviews.compactMap { interview in
            guard let transcript = project.transcripts[interview.id] else { return nil }
            var passages = transcript.passages.filter { $0.codes.contains(where: codes.contains) }
            let exampleHere = example.flatMap { $0.interview == interview.id ? $0.passage : nil }
            if let exampleHere, !passages.contains(where: { $0.id == exampleHere.id }) { passages.append(exampleHere) }
            guard !passages.isEmpty else { return nil }
            let cited = numbers.of(transcript, interview.id, revision: project.revisions[interview.id] ?? 0)
            let items = transcript.quotes(of: passages).map { quote in
                let paragraphs = quote.parts.compactMap { cited[$0.paragraph] }
                return Item(
                    interview: interview.id, passage: quote.passage, text: quote.text, start: quote.start, end: quote.end,
                    numbers: paragraphs.first.map { first in first...max(first, paragraphs.last ?? first) }, duration: transcript.duration)
            }
            if let exampleHere { self.example = items.first { $0.id == exampleHere.id } }
            let listed = items.filter { $0.passage.codes.contains(where: codes.contains) }
            return listed.isEmpty ? nil : InterviewPassages(interview: interview, items: listed)
        }
    }

    private func item(_ id: UUID?) -> Item? {
        groups.lazy.flatMap(\.items).first { $0.id == id }
    }

    /// The subcodes a passage has of the code's, in the order it was given them.
    private func given(_ passage: Transcript.Passage, among subcodes: [(id: UUID, title: String)]) -> SubcodeSelection {
        let given = passage.codes.filter { id in subcodes.contains { $0.id == id } }
        switch given.count {
        case 0: return .none
        case 1: return .one(given[0])
        default: return .multiple(given)
        }
    }

    /// The names of several subcodes a passage has, joined; nil for one or none.
    private func several(_ given: SubcodeSelection, _ subcodes: [(id: UUID, title: String)]) -> String? {
        guard case .multiple(let ids) = given else { return nil }
        return ids.compactMap { id in subcodes.first { $0.id == id }?.title }.joined(separator: ", ")
    }

    /// Gives a passage a subcode in place of the code and its other subcodes, or the code itself (none).
    private func give(_ item: Item, _ selection: SubcodeSelection, _ subcodes: [(id: UUID, title: String)]) {
        let subcode: UUID?
        switch selection {
        case .none: subcode = nil
        case .one(let id): subcode = id
        case .multiple: return
        }
        let replaced = Set(subcodes.map(\.id)).union([code.id])
        var changed = item.passage
        let at = changed.codes.firstIndex(where: replaced.contains) ?? changed.codes.count
        changed.codes.removeAll(where: replaced.contains)
        changed.codes.insert(subcode ?? code.id, at: min(at, changed.codes.count))
        _ = try? document.apply(.passage(old: item.passage, new: changed), to: item.interview, by: .user, undoManager: undoManager)
    }

    private func setExample(_ example: PassageRef?) {
        _ = try? document.apply(.example(code.id, example), by: .user, undoManager: undoManager)
    }

    private func commitDefinition() {
        guard definition.trimmingCharacters(in: .whitespacesAndNewlines) != code.definition else { return }
        _ = try? document.apply(.defineCode(code.id, definition), by: .user, undoManager: undoManager)
    }
}

/// The numbers each transcript's paragraphs are cited by, kept until the transcript changes, as working them out reads
/// every paragraph.
final class CitationNumbers {
    private var stored: [UUID: (revision: Int, numbers: [Int?])] = [:]

    func of(_ transcript: Transcript, _ id: UUID, revision: Int) -> [Int?] {
        if let kept = stored[id], kept.revision == revision { return kept.numbers }
        let numbers = transcript.citationNumbers()
        stored[id] = (revision, numbers)
        return numbers
    }
}

/// A passage's text in `lineLimit` lines, with Show All where it has more.
struct PassageText: View {
    let text: String
    @Binding var expanded: Bool
    var lineLimit: Int = 5
    var font: Font = .title3
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(text)
                .font(font)
                .lineLimit(expanded ? nil : lineLimit)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                // The whole text, unseen, measures whether the lines cut it.
                .background(alignment: .topLeading) {
                    Text(text)
                        .font(font)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if !expanded && fullHeight > shownHeight + 1 {
                Button("Show All") { expanded = true }
                    .buttonStyle(.link)
                    .font(.callout)
            }
        }
    }
}
