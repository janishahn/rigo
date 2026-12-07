import SwiftUI
import TranscribeKit

enum InspectorTab: Hashable {
    case review, dictionary
}

/// The inspector: what to check in the open transcript, and the open interview's dictionary.
struct Inspector: View {
    @ObservedObject var document: ProjectDocument
    let id: UUID?
    let editor: EditorModel
    let transcriber: Transcriber
    @Binding var tab: InspectorTab
    @Binding var showsOriginal: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $tab) {
                Text("Review").tag(InspectorTab.review)
                Text("Dictionary").tag(InspectorTab.dictionary)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            // As wide as the inspector: at its own width, the control measures narrower in the inspector than
            // elsewhere, and SwiftUI picks up the narrower width only when the inspector next updates.
            .buttonSizing(.flexible)
            // Large controls are capsules, as the window's toolbar buttons and search field are.
            .controlSize(.large)
            .padding(.vertical, Space.m)
            .padding(.horizontal, Space.l)
            switch tab {
            case .review:
                if let interview = document.project.interviews.first(where: { $0.id == id }),
                    let transcript = document.project.transcripts[interview.id]
                {
                    ReviewPanel(
                        interview: interview, transcript: transcript, dictionary: interview.dictionary, editor: editor,
                        showsOriginal: $showsOriginal)
                } else if id == nil {
                    ContentUnavailableView("No Interview Selected", systemImage: "checklist")
                        .frame(maxHeight: .infinity)
                } else {
                    ContentUnavailableView("No Transcript Open", systemImage: "checklist")
                        .frame(maxHeight: .infinity)
                }
            case .dictionary:
                DictionaryPanel(
                    document: document, id: id, editor: editor, tab: $tab,
                    checking: id.map { transcriber.job($0)?.kind == .dictionaryCheck } ?? false)
            }
        }
    }
}

// MARK: - Review

struct ReviewPanel: View {
    let interview: Interview
    let transcript: Transcript
    let dictionary: [String]
    @Bindable var editor: EditorModel
    @Binding var showsOriginal: Bool
    /// The list shown last, kept while the interview's last check is gone, so the tick draws itself for the check that
    /// went here and not for a list that was empty when shown.
    @State private var before: Listed?

    private struct Listed: Equatable {
        let interview: UUID
        let filter: ReviewFilter
        let checks: Int
    }

    var body: some View {
        let items = transcript.review
        let filter = editor.reviewFilter
        let shown = items.filter { filter.shows($0.mark, in: transcript) }
        let checks = shown.filter(\.mark.needsCheck).count
        // The interview's: a filter can be clear while others wait.
        let left = items.filter(\.mark.needsCheck).count
        let listed = Listed(interview: interview.id, filter: filter, checks: left)
        let emptied = before.map { $0.interview == listed.interview && $0.filter == filter && $0.checks > 0 } == true
        let current = editor.checking.flatMap { checking in
            shown.first { $0.paragraph == checking.paragraph && $0.mark == checking.mark }
        }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                // As wide as the row leaves it, and as large as the tabs above; a long term's name ends in an ellipsis.
                Picker("Show", selection: $editor.reviewFilter) {
                    options(items)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .monospacedDigit()
                .buttonSizing(.flexible)
                .controlSize(.large)
                // Each revert is one change that can be undone, so it acts at once; neither can be asked of the
                // original transcript.
                Menu {
                    Toggle("Show Original Transcript", isOn: $showsOriginal)
                    let corrections = items.filter { ReviewFilter.corrections.shows($0.mark, in: transcript) }.count
                    Button("Revert All \(corrections) Corrections") { editor.transcriptView?.revertAll() }
                        .disabled(corrections == 0 || showsOriginal)
                    let smoothed = items.filter { ReviewFilter.smoothing.shows($0.mark, in: transcript) }.count
                    if smoothed > 0 {
                        Button("Revert All \(smoothed) Smoothing Changes") { editor.transcriptView?.revertSmoothing() }
                            .disabled(showsOriginal)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More")
            }
            .padding(.horizontal, Space.l)
            ScrollViewReader { proxy in
                // Shows the mark being checked; a click on a row opens its check, which selects it.
                List(selection: .constant(current)) {
                    // By the whole item: a smoothing change that left words out starts where the next one does.
                    ForEach(shown, id: \.self) { item in
                        Button {
                            editor.transcriptView?.review(paragraph: item.paragraph, mark: item.mark)
                        } label: {
                            HStack(alignment: .firstTextBaseline) {
                                row(item)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(Style.clock(item.time, duration: transcript.duration))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, Space.xxs)
                        // The plain list adds 8 pt of its own: the rows start at Space.l, as the controls above do.
                        .listRowInsets(.horizontal, Space.s)
                    }
                    // After the marks left, so they stay where they are when it appears.
                    if checks == 0, filter != .corrections, filter != .smoothing {
                        // The tick is for the interview: a clear filter with others left leads on to them, in the
                        // place the tick and its lines keep.
                        VStack(spacing: Space.s) {
                            if left > 0 {
                                Color.clear.frame(width: 28, height: 28)
                            } else {
                                DrawnSymbol(name: "checkmark.circle", draws: emptied)
                                    .font(.title)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, height: 28)
                            }
                            Group {
                                if case .term(let term) = filter {
                                    Text("No suggestions left for “\(term)”.")
                                } else {
                                    // Marks find a part of the wrong words only; what played says how much was heard.
                                    let (played, toEnd) = interview.listening(to: transcript)
                                    Text("Nothing left to check.")
                                    if toEnd {
                                        Text("All played.")
                                    } else if played >= 1 {
                                        Text("\(ProgressDetail.progress(played, of: transcript.duration)) played.")
                                            .monospacedDigit()
                                    }
                                }
                            }
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                            .opacity(left > 0 ? 0 : 1)
                            .accessibilityHidden(left > 0)
                        }
                        .frame(maxWidth: .infinity)
                        .overlay {
                            if left > 0 {
                                Button("Check Others (\(left))") {
                                    editor.reviewFilter = .toCheck
                                    editor.transcriptView?.step(1)
                                }
                                .monospacedDigit()
                            }
                        }
                        .padding(.vertical, Space.xxl)
                        .listRowInsets(.horizontal, Space.s)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // At once: ⌘U steps here.
                .onChange(of: current, initial: true) { if let current { proxy.scrollTo(current) } }
            }
        }
        .onAppear { editor.reviewShown = true }
        .onDisappear { editor.reviewShown = false }
        .onChange(of: listed, initial: true) { old, new in
            if new.checks > 0 || old.interview != new.interview || old.filter != new.filter { before = new }
        }
    }

    /// The words to check, uncertain words, suggestions, words heard differently, corrections, smoothing changes, and
    /// each dictionary term found here, with their numbers.
    @ViewBuilder
    private func options(_ items: [ReviewItem]) -> some View {
        let count = { (filter: ReviewFilter) in items.filter { filter.shows($0.mark, in: transcript) }.count }
        Text("To Check (\(count(.toCheck)))").tag(ReviewFilter.toCheck)
        ForEach([ReviewFilter.uncertain, .allSuggestions, .heard, .corrections, .smoothing], id: \.self) { filter in
            let n = count(filter)
            if n > 0 || editor.reviewFilter == filter {
                switch filter {
                case .uncertain: Text("Uncertain Words (\(n))").tag(filter)
                case .allSuggestions: Text("Suggestions (\(n))").tag(filter)
                case .heard: Text("Heard Differently (\(n))").tag(filter)
                case .smoothing: Text("Smoothing (\(n))").tag(filter)
                default: Text("Corrections (\(n))").tag(filter)
                }
            }
        }
        let terms = dictionary.filter { count(.term($0)) > 0 || editor.reviewFilter == .term($0) }
        if !terms.isEmpty {
            Section("Dictionary Terms") {
                ForEach(terms, id: \.self) { term in
                    Text("\(term) (\(count(.term(term))))").tag(ReviewFilter.term(term))
                }
            }
        }
    }

    /// The marked words in their context, marked the way the text marks them.
    private func row(_ item: ReviewItem) -> Text {
        // A long word, such as a link, would fill the two lines and leave the marked words out: the row keeps the
        // whole words of the last 30 characters, or their end when one word is longer.
        let tail = item.before.suffix(30)
        let words = item.before.suffix(31).drop { $0 != " " }.drop { $0 == " " }
        let context = item.before.count <= 30 ? (item.startsParagraph ? "" : "… ") + item.before
            : words.isEmpty ? "…" + String(tail) : "… " + String(words)
        let before = Text(context + (item.before.isEmpty ? "" : " "))
            .foregroundStyle(.secondary)
        let after = Text((item.after.isEmpty ? "" : " ") + item.after + (item.endsParagraph ? "" : " …"))
            .foregroundStyle(.secondary)
        let ink = Color(nsColor: Palette.ink(item.mark.kind))
        let marked: Text
        switch item.mark.kind {
        case .uncertain:
            marked = Text(item.text).underline(pattern: .dash, color: ink)
        case .suggestion(let m):
            let word = Text(item.text).underline(pattern: .dot, color: ink)
            marked = Text("\(word)\(Text(" → \(transcript.matches[m].text)").foregroundStyle(.secondary))")
        case .heard(let a):
            let word = Text(item.text).underline(pattern: .dot, color: ink)
            marked = Text("\(word)\(Text(" → \(transcript.alternatives![a].text)").foregroundStyle(.secondary))")
        case .correction(let original, _):
            let was = original.isEmpty ? Text("") : Text(original + " ").strikethrough().foregroundStyle(.tertiary)
            marked = Text("\(was)\(Text(item.text).underline(color: ink))")
        case .smoothed(let c):
            let before = transcript.smoothing(c).before
            let was = before.isEmpty || before == item.text ? Text("") : Text(before + " ").strikethrough().foregroundStyle(.tertiary)
            marked = Text("\(was)\(Text(item.text).underline(color: ink))")
        }
        return Text("\(before)\(marked)\(after)")
    }
}

// MARK: - Dictionary

struct DictionaryPanel: View {
    @ObservedObject var document: ProjectDocument
    let id: UUID?
    let editor: EditorModel
    @Binding var tab: InspectorTab
    /// Whether the open interview is being checked for new terms right now.
    let checking: Bool
    @Environment(\.undoManager) private var undoManager
    @State private var term = ""
    @FocusState private var adding: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let interview = document.project.interviews.first(where: { $0.id == id }) {
                terms(of: interview)
            } else {
                ContentUnavailableView("No Interview Selected", systemImage: "character.book.closed")
                    .frame(maxHeight: .infinity)
            }
        }
    }

    private func terms(of interview: Interview) -> some View {
        let terms = interview.dictionary
        let transcript = document.project.transcripts[interview.id]
        let items = transcript?.review ?? []
        return VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                TextField("Term", text: $term, prompt: Text(verbatim: "Wieczorek"))
                    .textFieldStyle(.roundedBorder)
                    .focused($adding)
                    .focusedValue(\.textField, true)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(Style.term(term).isEmpty)
            }
            // As large as the tabs above.
            .controlSize(.large)
            .padding(.horizontal, Space.l)
            if terms.isEmpty {
                Text("Add names and terms the recognizer gets wrong.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.l)
                Spacer()
            } else {
                List {
                    ForEach(terms, id: \.self) { term in
                        HStack {
                            let found = found(term, in: transcript, items: items)
                            let toCheck = transcript.map { DictionaryPanel.counts(term, in: $0, items: items).toCheck } ?? 0
                            let label = VStack(alignment: .leading, spacing: Space.xxs) {
                                Text(term).lineLimit(1).truncationMode(.middle)
                                // A line kept for what the term found, so the row keeps its height when that comes or goes.
                                Text(found ?? " ").font(.caption).foregroundStyle(.secondary)
                            }
                            if let transcript, items.contains(where: { ReviewFilter.term(term).shows($0.mark, in: transcript) }) {
                                Button {
                                    review(term, in: transcript, items: items)
                                } label: {
                                    HStack {
                                        label
                                        Spacer()
                                        // As the sidebar counts an interview's words to check.
                                        if toCheck > 0 {
                                            Text("\(toCheck)")
                                                .foregroundStyle(.secondary)
                                                .monospacedDigit()
                                                .accessibilityLabel("\(toCheck) words to check")
                                        }
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Show in Review")
                            } else {
                                label
                                Spacer()
                            }
                            Button {
                                if editor.reviewFilter == .term(term) { editor.reviewFilter = .toCheck }
                                _ = try? document.apply(
                                    .dictionary(add: [], remove: [term]), to: interview.id, by: .user, undoManager: undoManager)
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove “\(term)”")
                            .accessibilityLabel("Remove \(term)")
                        }
                        .padding(.vertical, Space.xxs)
                        .listRowInsets(.horizontal, Space.s)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .onAppear { if terms.isEmpty { adding = true } }
    }

    private func add() {
        let new = Style.term(term)
        guard let id, !new.isEmpty else { return }
        term = ""
        _ = try? document.apply(.dictionary(add: [new], remove: []), to: id, by: .user, undoManager: undoManager)
    }

    /// Review, showing only the term's suggestions and corrections, at its first suggestion.
    private func review(_ term: String, in transcript: Transcript, items: [ReviewItem]) {
        editor.reviewFilter = .term(term)
        tab = .review
        guard let first = items.first(where: { $0.mark.needsCheck && ReviewFilter.term(term).shows($0.mark, in: transcript) })
        else { return }
        editor.transcriptView?.review(paragraph: first.paragraph, mark: first.mark)
    }

    /// The words the term corrected in the open transcript, or that it is being looked for; nil when there is nothing
    /// to say. Its words to check are counted at the row's end.
    private func found(_ term: String, in transcript: Transcript?, items: [ReviewItem]) -> String? {
        guard let transcript else { return nil }
        guard transcript.judgedTerms.contains(term) else { return checking ? String(localized: "Looking for it…") : nil }
        let corrected = Self.counts(term, in: transcript, items: items).corrected
        return corrected > 0 ? String(localized: "\(corrected) corrected") : nil
    }

    /// The term's words to check and its corrections, counted from what Review shows.
    static func counts(_ term: String, in transcript: Transcript, items: [ReviewItem]) -> (toCheck: Int, corrected: Int) {
        let shown = items.filter { ReviewFilter.term(term).shows($0.mark, in: transcript) }
        let toCheck = shown.filter(\.mark.needsCheck).count
        return (toCheck, shown.count - toCheck)
    }
}
