import SwiftUI
import TranscribeKit

/// The project's interviews by its main codes, with their facts and summaries (the sidebar's Table). The interviews and
/// their facts stay in view while the case summary and the codes scroll sideways. A cell shows how many of the
/// interview's passages have the code or one of its subcodes, and the start of its summary; the selected cell's
/// passages and summary open in a pane under the table. The arrow keys move between cells, Return edits the cell.
struct CodingTable: View {
    @ObservedObject var document: ProjectDocument
    /// Plays a passage: `editor.open(_:of:undoManager:)` opens its interview's recording, unless it is open already.
    let editor: EditorModel
    /// Show Codes selects `.codes`.
    @Binding var selection: SidebarItem?
    /// Shows an interview's transcript at recognized words.
    let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void
    @Environment(\.undoManager) private var undoManager
    /// The fact the rows are grouped by, by its id; empty for none.
    @SceneStorage("tableGroup") private var group = ""
    @State private var selected: Cell?
    /// The fact value being written in its cell, and what it says so far.
    @State private var editing: Cell?
    @State private var draft = ""
    @State private var naming: Naming?
    @State private var scroll = SideScroll()
    @State private var position = ScrollPosition(edge: .leading)
    /// The interview whose recording the table opened to play a passage, and the passage it played last.
    @State private var played: UUID?
    @State private var playedQuote: Transcript.Quote?
    @FocusState private var focus: Focus?

    struct Cell: Hashable {
        var interview: UUID
        var column: Column
    }

    enum Column: Hashable {
        case fact(UUID)
        case caseSummary
        case code(UUID)

        var hasPane: Bool {
            if case .fact = self { false } else { true }
        }
    }

    /// Where the keyboard is: the table's cells or the summary under it. A fact's value being written has its own.
    enum Focus: Hashable {
        case grid, summary
    }

    /// A fact being named: a new one, or one renamed.
    enum Naming: Hashable {
        case new
        case rename(UUID)
    }

    nonisolated static let interviewWidth: CGFloat = 170
    nonisolated static let factWidth: CGFloat = 110
    nonisolated static let caseWidth: CGFloat = 200
    nonisolated static let codeWidth: CGFloat = 160
    /// A count and three lines of a summary.
    nonisolated static let rowHeight: CGFloat = 80
    nonisolated static let groupHeight: CGFloat = 30
    /// Two lines of a column's name.
    nonisolated static let headerHeight: CGFloat = 46
    nonisolated static let paneHeight: CGFloat = 240

    var body: some View {
        if document.project.codes.isEmpty {
            ContentUnavailableView {
                Text("No Codes")
            } actions: {
                Button("Show Codes") { selection = .codes }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // On the paper, as the table is, and Codes' empty state.
            .background(Color(nsColor: Palette.paper))
        } else {
            let layout = Layout(document.project, group: UUID(uuidString: group))
            VStack(spacing: 0) {
                bar(layout)
                Divider()
                grid(layout)
                // A fact's value is written in its cell.
                if let cell = selected, layout.has(cell), cell.column.hasPane {
                    Divider()
                    pane(cell, layout)
                }
            }
            .onChange(of: selected) { old, _ in
                // Another cell's summary is another step.
                if let old { document.edits.closeTyping(old.interview) }
            }
            .onChange(of: focus) { old, _ in
                if old == .summary, let cell = selected { document.edits.closeTyping(cell.interview) }
            }
            .onDisappear { closePlayback() }
            .focusedSceneValue(\.passagePlayback, playback)
        }
    }

    // MARK: Layout

    /// What the table shows now: its columns, and its rows under their groups.
    struct Layout {
        let project: Project
        let facts: [Fact]
        let codes: [Code]
        /// Each main code with its subcodes.
        let subtrees: [UUID: Set<UUID>]
        let lines: [Line]

        enum Line: Identifiable {
            /// A group's value, empty for interviews without one, and how many interviews it has.
            case group(String, Int)
            case row(Interview)

            var id: String {
                switch self {
                case .group(let value, _): "group/\(value)"
                case .row(let interview): interview.id.uuidString
                }
            }
        }

        init(_ project: Project, group: UUID?) {
            self.project = project
            facts = project.facts
            codes = project.subcodes(of: nil)
            subtrees = Dictionary(uniqueKeysWithValues: codes.map { ($0.id, project.subtree(of: $0.id)) })
            guard let group, project.facts.contains(where: { $0.id == group }) else {
                lines = project.interviews.map(Line.row)
                return
            }
            let values = Dictionary(grouping: project.interviews) { $0.facts[group] ?? "" }
            // In order of their values, those without one last.
            let order = values.keys.sorted { a, b in b.isEmpty || (!a.isEmpty && a.localizedStandardCompare(b) == .orderedAscending) }
            lines = order.flatMap { value in [Line.group(value, values[value]!.count)] + values[value]!.map(Line.row) }
        }

        var rows: [Interview] {
            lines.compactMap { if case .row(let interview) = $0 { interview } else { nil } }
        }

        var columns: [Column] {
            facts.map { .fact($0.id) } + [.caseSummary] + codes.map { .code($0.id) }
        }

        var pinnedWidth: CGFloat { CodingTable.interviewWidth + CGFloat(facts.count) * CodingTable.factWidth }

        var height: CGFloat {
            lines.reduce(0) { total, line in
                if case .group = line { total + CodingTable.groupHeight } else { total + CodingTable.rowHeight }
            }
        }

        func has(_ cell: Cell) -> Bool {
            rows.contains { $0.id == cell.interview } && columns.contains(cell.column)
        }

        /// Where a scrolling column starts, past the pinned ones; nil for a fact's.
        func offset(of column: Column) -> CGFloat? {
            switch column {
            case .fact: nil
            case .caseSummary: 0
            case .code(let id): codes.firstIndex { $0.id == id }.map { CodingTable.caseWidth + CGFloat($0) * CodingTable.codeWidth }
            }
        }

        /// How many of an interview's passages have a main code or one of its subcodes.
        func count(_ interview: Interview, _ code: UUID) -> Int {
            let codes = subtrees[code] ?? [code]
            return project.transcripts[interview.id]?.passages.count { !codes.isDisjoint(with: $0.codes) } ?? 0
        }
    }

    // MARK: The bar

    private func bar(_ layout: Layout) -> some View {
        HStack(spacing: Space.s) {
            Picker("Group By", selection: Binding(
                get: { layout.facts.contains { $0.id.uuidString == group } ? group : "" }, set: { group = $0 }
            )) {
                Text("None").tag("")
                ForEach(layout.facts) { fact in Text(fact.name).tag(fact.id.uuidString) }
            }
            .fixedSize()
            .disabled(layout.facts.isEmpty)
            Spacer()
            Button("New Fact…") { naming = .new }
                .popover(isPresented: naming(.new)) {
                    FactName(name: "", placeholder: String(localized: "Group"), action: "Add") { name in
                        if apply(.newFact(Fact(name: name))) { naming = nil }
                    }
                }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
    }

    private func naming(_ which: Naming) -> Binding<Bool> {
        Binding(get: { naming == which }, set: { if !$0 { naming = nil } })
    }

    // MARK: The grid

    private func grid(_ layout: Layout) -> some View {
        ScrollViewReader { proxy in
            VStack(spacing: 0) {
                header(layout)
                rule
                ScrollView(.vertical) {
                    HStack(alignment: .top, spacing: 0) {
                        pinned(layout)
                        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1, height: layout.height)
                        ScrollView(.horizontal) {
                            scrolling(layout)
                        }
                        .scrollPosition($position)
                        .onScrollGeometryChange(for: CGRect.self, of: \.visibleRect) { _, new in scroll.visible = new }
                        .frame(height: layout.height)
                    }
                }
            }
            .background(Color(nsColor: Palette.paper))
            .focusable()
            .focusEffectDisabled()
            .focused($focus, equals: .grid)
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return]) { press in
                guard focus == .grid, editing == nil else { return .ignored }
                move(press.key, in: layout, proxy: proxy)
                return .handled
            }
            .accessibilityElement(children: .contain)
        }
    }

    private var rule: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
    }

    private func header(_ layout: Layout) -> some View {
        HStack(spacing: 0) {
            heading(String(localized: "Interview"), width: Self.interviewWidth)
            ForEach(layout.facts) { fact in
                heading(fact.name, width: Self.factWidth)
                    .contextMenu {
                        Button("Rename Fact…") { naming = .rename(fact.id) }
                        Button("Delete Fact") { _ = apply(.deleteFact(fact.id)) }
                    }
                    .popover(isPresented: naming(.rename(fact.id))) {
                        FactName(name: fact.name, placeholder: fact.name, action: "Rename") { name in
                            if name == fact.name || apply(.renameFact(fact.id, name)) { naming = nil }
                        }
                    }
            }
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            // The case summary's and the codes' names move with their columns.
            ScrolledHeadings(scroll: scroll, codes: layout.codes)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .clipped()
        }
        .frame(height: Self.headerHeight)
    }

    private func pinned(_ layout: Layout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(layout.lines) { line in
                switch line {
                case .group(let value, let count):
                    Text("\(value.isEmpty ? String(localized: "No Group") : value) · \(count) interviews")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, Space.s)
                        .padding(.bottom, Space.xs)
                        .frame(width: layout.pinnedWidth, height: Self.groupHeight, alignment: .bottomLeading)
                        .overlay(alignment: .bottom) { rule }
                case .row(let interview):
                    HStack(spacing: 0) {
                        Text(interview.title)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(interview.title)
                            .padding(Space.s)
                            .frame(width: Self.interviewWidth, height: Self.rowHeight, alignment: .topLeading)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { reveal(interview.id, nil, nil) }
                            .overlay(alignment: .bottom) { rule }
                        ForEach(layout.facts) { fact in factCell(interview, fact) }
                    }
                    .id(interview.id)
                }
            }
        }
    }

    private func scrolling(_ layout: Layout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(layout.lines) { line in
                switch line {
                case .group:
                    Color.clear
                        .frame(width: Self.caseWidth + CGFloat(layout.codes.count) * Self.codeWidth, height: Self.groupHeight)
                        .overlay(alignment: .bottom) { rule }
                case .row(let interview):
                    HStack(spacing: 0) {
                        caseCell(interview)
                        ForEach(layout.codes) { code in codeCell(interview, code, count: layout.count(interview, code.id)) }
                    }
                }
            }
        }
    }

    // MARK: Cells

    private func factCell(_ interview: Interview, _ fact: Fact) -> some View {
        let cell = Cell(interview: interview.id, column: .fact(fact.id))
        let value = interview.facts[fact.id] ?? ""
        return Group {
            if editing == cell {
                FactField(text: $draft, label: fact.name) {
                    commitFact()
                    focus = .grid
                } cancel: {
                    editing = nil
                    focus = .grid
                }
            } else {
                Text(value).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .font(.callout)
        .cell(width: Self.factWidth, selected: selected == cell, focused: focus == .grid || editing == cell)
        .onTapGesture { tap(cell) }
        .accessibilityElement(children: editing == cell ? .contain : .ignore)
        .accessibilityLabel(Text("\(fact.name), \(interview.title)"))
        .accessibilityValue(value)
    }

    private func caseCell(_ interview: Interview) -> some View {
        let cell = Cell(interview: interview.id, column: .caseSummary)
        return Text(interview.caseSummary)
            .font(.callout)
            .lineLimit(4)
            .cell(width: Self.caseWidth, selected: selected == cell, focused: focus == .grid)
            .onTapGesture { tap(cell) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Case Summary, \(interview.title)"))
            .accessibilityValue(interview.caseSummary)
    }

    private func codeCell(_ interview: Interview, _ code: Code, count: Int) -> some View {
        let cell = Cell(interview: interview.id, column: .code(code.id))
        let summary = interview.summaries[code.id] ?? ""
        return VStack(alignment: .leading, spacing: Space.xxs) {
            Group {
                if count == 0 { Text("–") } else { Text(count, format: .number) }
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            Text(summary)
                .font(.callout)
                .lineLimit(3)
        }
        .cell(width: Self.codeWidth, selected: selected == cell, focused: focus == .grid)
        .onTapGesture { tap(cell) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(code.name), \(interview.title)"))
        .accessibilityValue(String(localized: "\(count) passages") + (summary.isEmpty ? "" : ". \(summary)"))
    }

    // MARK: Selecting and editing

    private func tap(_ cell: Cell) {
        if editing != nil { commitFact() }
        if selected == cell, case .fact = cell.column {
            edit(cell)
            return
        }
        selected = cell
        focus = .grid
    }

    /// Moves the selection with the arrow keys and keeps it in view; Return edits the selected cell.
    private func move(_ key: KeyEquivalent, in layout: Layout, proxy: ScrollViewProxy) {
        let rows = layout.rows.map(\.id), columns = layout.columns
        guard let current = selected, let r = rows.firstIndex(of: current.interview), let c = columns.firstIndex(of: current.column) else {
            if let row = rows.first, let column = columns.first { selected = Cell(interview: row, column: column) }
            return
        }
        var (row, column) = (r, c)
        switch key {
        case .upArrow: row = max(0, r - 1)
        case .downArrow: row = min(rows.count - 1, r + 1)
        case .leftArrow: column = max(0, c - 1)
        case .rightArrow: column = min(columns.count - 1, c + 1)
        default:
            edit(current)
            return
        }
        let cell = Cell(interview: rows[row], column: columns[column])
        selected = cell
        proxy.scrollTo(cell.interview)
        if let x = layout.offset(of: cell.column) {
            let width = cell.column == .caseSummary ? Self.caseWidth : Self.codeWidth
            let visible = scroll.visible
            if x < visible.minX {
                position.scrollTo(x: x)
            } else if x + width > visible.maxX {
                position.scrollTo(x: x + width - visible.width)
            }
        }
    }

    /// Writes a fact's value in its cell, or goes to the summary under the table.
    private func edit(_ cell: Cell) {
        guard case .fact(let fact) = cell.column else {
            focus = .summary
            return
        }
        draft = document.project.interviews.first { $0.id == cell.interview }?.facts[fact] ?? ""
        selected = cell
        editing = cell
    }

    private func commitFact() {
        guard let cell = editing, case .fact(let fact) = cell.column else { return }
        editing = nil
        apply(.fact(fact, draft), to: cell.interview)
    }

    private func apply(_ change: Change, to id: UUID) {
        do {
            try document.apply(change, to: id, by: .user, undoManager: undoManager)
        } catch {
            NSSound.beep()
        }
    }

    /// Whether the project took the change.
    private func apply(_ change: ProjectChange) -> Bool {
        do {
            try document.apply(change, by: .user, undoManager: undoManager)
            return true
        } catch {
            NSSound.beep()
            return false
        }
    }

    // MARK: The pane

    private func pane(_ cell: Cell, _ layout: Layout) -> some View {
        let interview = layout.rows.first { $0.id == cell.interview }
        return HStack(alignment: .top, spacing: Space.xxl) {
            if let interview {
                switch cell.column {
                case .code(let code):
                    if let main = layout.project.code(code) {
                        passages(of: interview, under: main, layout)
                            .frame(width: 380, alignment: .leading)
                        editor(String(localized: "Summary"), text: Binding(
                            get: { document.project.interviews.first { $0.id == interview.id }?.summaries[code] ?? "" },
                            set: { apply(.summary(code, $0), to: interview.id) }))
                    }
                case .caseSummary:
                    Text(interview.title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(width: 380, alignment: .topLeading)
                    editor(String(localized: "Case Summary"), text: Binding(
                        get: { document.project.interviews.first { $0.id == interview.id }?.caseSummary ?? "" },
                        set: { apply(.caseSummary($0), to: interview.id) }))
                case .fact:
                    EmptyView()
                }
            }
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.paneHeight)
    }

    /// The interview's passages with the main code or a subcode, each with a play button, its subcodes and three lines.
    private func passages(of interview: Interview, under code: Code, _ layout: Layout) -> some View {
        let transcript = layout.project.transcripts[interview.id]
        let codes = layout.subtrees[code.id] ?? [code.id]
        let quotes = transcript.map { t in t.quotes(of: t.passages.filter { !codes.isDisjoint(with: $0.codes) }) } ?? []
        return VStack(alignment: .leading, spacing: Space.xxs) {
            Text("\(interview.title) · \(code.name)")
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .help("\(interview.title) · \(code.name)")
            Text("\(quotes.count) passages")
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(quotes, id: \.passage.id) { quote in
                        passage(quote, of: interview.id, duration: transcript?.duration ?? 0, subcodes: quote.passage.codes
                            .filter { $0 != code.id && codes.contains($0) }.compactMap { layout.project.code($0)?.name })
                    }
                }
            }
        }
    }

    private func passage(_ quote: Transcript.Quote, of id: UUID, duration: TimeInterval, subcodes: [String]) -> some View {
        let clock = { Style.clock($0, duration: duration) }
        let playing = editor.interview == id && playedQuote?.passage.id == quote.passage.id
            && editor.player?.isPlaying == true
        return VStack(alignment: .leading, spacing: Space.xxs) {
            HStack(spacing: Space.xs) {
                // The passage that plays pauses.
                Button {
                    if playing { editor.player?.pause() } else { play(quote, of: id) }
                } label: {
                    Label(clock(quote.start), systemImage: playing ? "pause.fill" : "play.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tint)
                .accessibilityLabel(playing ? Text("Pause") : Text("Play \(clock(quote.start))–\(clock(quote.end))"))
                if !subcodes.isEmpty {
                    Text("· \(subcodes.joined(separator: ", "))").foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .font(.subheadline)
            .monospacedDigit()
            Text(quote.text)
                .font(.callout)
                .lineLimit(3)
        }
        .padding(.vertical, Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { rule }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Show in Transcript") { reveal(id, quote.passage.words, nil) }
        }
    }

    /// A summary to write, which every change stores as the interview's; typing in it is one step of its history.
    private func editor(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            TextEditor(text: text)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(Space.xs)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                .focused($focus, equals: .summary)
                .onKeyPress(.escape) {
                    focus = .grid
                    return .handled
                }
                .accessibilityLabel(label)
        }
    }

    // MARK: Playing

    private func play(_ quote: Transcript.Quote, of id: UUID) {
        if editor.interview != id { editor.open(id, of: document, undoManager: undoManager) }
        played = id
        playedQuote = quote
        editor.playSection(from: quote.start, to: quote.end)
    }

    /// ⌘K pauses the passage playing, or plays the one played last again.
    private var playback: PassagePlaybackAction? {
        guard let played, let quote = playedQuote else { return nil }
        let isPlaying = editor.interview == played && editor.player?.isPlaying == true
        return PassagePlaybackAction(isPlaying: isPlaying) {
            if isPlaying { editor.player?.pause() } else { play(quote, of: played) }
        }
    }

    /// Closes the recording the table opened, unless its transcript is what shows next and has it open.
    private func closePlayback() {
        guard let played, editor.interview == played, selection != .interview(played) else { return }
        editor.playback.close()
        editor.interview = nil
    }
}

/// How far the codes' columns have scrolled, which only their headings follow, so scrolling redraws nothing else.
@Observable @MainActor
final class SideScroll {
    var visible: CGRect = .zero
}

/// The headings of the case summary's and the codes' columns, moved with the columns.
private struct ScrolledHeadings: View {
    let scroll: SideScroll
    let codes: [Code]

    var body: some View {
        HStack(spacing: 0) {
            heading(String(localized: "Case Summary"), width: CodingTable.caseWidth)
            ForEach(codes) { code in heading(code.name, width: CodingTable.codeWidth) }
        }
        .fixedSize()
        .offset(x: -scroll.visible.minX)
    }
}

/// A column's name, on up to two lines.
private func heading(_ name: String, width: CGFloat) -> some View {
    Text(name)
        .font(.callout.weight(.semibold))
        .foregroundStyle(.secondary)
        .lineLimit(2)
        .help(name)
        .padding(.horizontal, Space.s)
        .padding(.bottom, Space.xs)
        .frame(width: width, height: CodingTable.headerHeight, alignment: .bottomLeading)
}

extension View {
    /// A cell of the table: its width, a row's height, its content at the top, a line under it, and a border when
    /// selected, in the accent colour while the table has the keyboard.
    fileprivate func cell(width: CGFloat, selected: Bool, focused: Bool) -> some View {
        padding(Space.s)
            .frame(width: width, height: CodingTable.rowHeight, alignment: .topLeading)
            .background {
                if selected {
                    Rectangle()
                        .fill(Color(nsColor: .textBackgroundColor))
                        .overlay(Rectangle().strokeBorder(focused ? Color.accentColor : Color.secondary, lineWidth: 2))
                }
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1) }
            .contentShape(Rectangle())
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A fact's value written in its cell: it takes the keyboard when it appears, Return or the keyboard leaving saves it,
/// Esc leaves the value as it was. Its own focus, so the field and the table never ask for the keyboard at once.
private struct FactField: View {
    @Binding var text: String
    let label: String
    let commit: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool
    /// Leaving saves only once the field had the keyboard.
    @State private var hadFocus = false

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .focused($focused)
            .focusedValue(\.textField, true)
            .onAppear { focused = true }
            .onChange(of: focused) { _, now in
                if now { hadFocus = true } else if hadFocus { commit() }
            }
            .onSubmit { commit() }
            .onExitCommand { cancel() }
            .accessibilityLabel(label)
    }
}

/// The popover that names a fact: Return adds or renames it.
private struct FactName: View {
    @State var name: String
    let placeholder: String
    let action: LocalizedStringKey
    let commit: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            TextField(placeholder, text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .focusedValue(\.textField, true)
                .onSubmit { commit(name) }
            HStack {
                Spacer()
                Button { commit(name) } label: { KeyLabel(action, key: "↩") }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.m)
    }
}
