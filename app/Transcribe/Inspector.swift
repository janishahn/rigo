import SwiftUI
import TranscribeKit

enum InspectorTab: Hashable {
    case review, dictionary
}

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
            .buttonSizing(.flexible)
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
                DictionaryPanel(document: document, id: id, editor: editor, tab: $tab, transcriber: transcriber)
            }
        }
    }
}

struct ReviewPanel: View {
    let interview: Interview
    let transcript: Transcript
    let dictionary: [String]
    @Bindable var editor: EditorModel
    @Binding var showsOriginal: Bool

    var body: some View {
        let items = transcript.review
        let filter = editor.reviewFilter
        let shown = items.filter { filter.shows($0.mark, in: transcript) }
        let left = items.filter(\.mark.needsCheck).count
        let current = editor.checking.flatMap { checking in
            shown.first { $0.paragraph == checking.paragraph && $0.mark == checking.mark }
        }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("Show", selection: $editor.reviewFilter) {
                    options(items, suggestions: left)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .monospacedDigit()
                .buttonSizing(.flexible)
                .controlSize(.large)
                Menu {
                    Toggle("Compare with Original Transcript", isOn: $showsOriginal)
                    Button("Revert All Corrections") { editor.transcriptView?.revertAll() }
                        .disabled(transcript.edits.isEmpty || showsOriginal)
                    if transcript.smoothing?.changes.contains(where: { $0.state == .applied }) == true {
                        Button("Revert All Smoothing") { editor.transcriptView?.revertSmoothing() }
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
                List(selection: .constant(current)) {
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
                        .listRowInsets(.horizontal, Space.s)
                    }
                    if shown.isEmpty || (filter != .changes && !shown.contains(where: \.mark.needsCheck)) {
                        VStack(spacing: Space.s) {
                            if filter == .changes {
                                Text("No changes.")
                            } else if left > 0 {
                                Button("Check Others (\(left))") {
                                    editor.reviewFilter = .toCheck
                                    editor.transcriptView?.step(1)
                                }
                                .monospacedDigit()
                            } else if case .term(let term) = filter {
                                Text("No suggestions left for “\(term)”.")
                            } else {
                                let (played, toEnd) = interview.listening(to: transcript)
                                Text("No suggestions.")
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
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Space.xxl)
                        .listRowInsets(.horizontal, Space.s)
                        .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onChange(of: current, initial: true) { if let current { proxy.scrollTo(current) } }
            }
        }
        .onAppear { editor.reviewShown = true }
        .onDisappear { editor.reviewShown = false }
    }

    @ViewBuilder
    private func options(_ items: [ReviewItem], suggestions: Int) -> some View {
        let count = { (filter: ReviewFilter) in items.filter { filter.shows($0.mark, in: transcript) }.count }
        Text("Suggestions (\(suggestions))").tag(ReviewFilter.toCheck)
        if items.count > suggestions || editor.reviewFilter == .changes {
            Text("Changes (\(items.count - suggestions))").tag(ReviewFilter.changes)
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

    private func row(_ item: ReviewItem) -> Text {
        let tail = item.before.suffix(30)
        let words = item.before.suffix(31).drop { $0 != " " }.drop { $0 == " " }
        let context = item.before.count <= 30 ? (item.startsParagraph ? "" : "… ") + item.before
            : words.isEmpty ? "…" + String(tail) : "… " + String(words)
        let before = Text(context + (item.before.isEmpty ? "" : " "))
            .foregroundStyle(.secondary)
        let after = Text((item.after.isEmpty ? "" : " ") + item.after + (item.endsParagraph ? "" : " …"))
            .foregroundStyle(.secondary)
        let ink = Color(nsColor: Palette.ink(item.mark.kind))
        func change(from original: String) -> Text {
            if item.text.isEmpty { return Text(original).strikethrough() }
            let was = original.isEmpty || original == item.text ? Text("") : Text(original + " ").strikethrough().foregroundStyle(.secondary)
            return Text("\(was)\(Text(item.text).underline(color: ink))")
        }
        let marked: Text
        switch item.mark.kind {
        case .suggestion(let m):
            let word = Text(item.text).underline(pattern: .dot, color: ink)
            marked = Text("\(word)\(Text(" → \(transcript.matches[m].text)").foregroundStyle(.secondary))")
        case .correction(let original, _): marked = change(from: original)
        case .smoothed(let c): marked = change(from: transcript.smoothing(c).before)
        }
        return Text("\(before)\(marked)\(after)")
    }
}

struct DictionaryPanel: View {
    @ObservedObject var document: ProjectDocument
    let id: UUID?
    let editor: EditorModel
    @Binding var tab: InspectorTab
    let transcriber: Transcriber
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
                            let (toCheck, corrected) = transcript.map { Self.counts(term, in: $0, items: items) } ?? (0, 0)
                            let checked = transcript?.judgedTerms.contains(term) == true
                            let failure = checked ? nil : transcriber.dictionaryFailures[interview.id]?[term]
                            let label = VStack(alignment: .leading, spacing: Space.xxs) {
                                Text(term).lineLimit(1).truncationMode(.middle)
                                Group {
                                    if let failure {
                                        switch failure {
                                        case .missingRecording: Text("Recording not found").foregroundStyle(.red)
                                        case .search(let reason): Text("Search failed").foregroundStyle(.red).help(reason)
                                        }
                                    } else if !checked {
                                        if transcriber.job(interview.id)?.checking.contains(term) == true {
                                            Text("Looking for it…")
                                        } else {
                                            Text("Waiting")
                                        }
                                    } else if corrected > 0 {
                                        Text("\(corrected) corrected").monospacedDigit()
                                    } else if toCheck == 0 {
                                        Text("No suggestions.")
                                    } else {
                                        Text(verbatim: " ")
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            if failure != nil {
                                VStack(alignment: .leading, spacing: Space.xs) {
                                    label
                                    Button("Try Again") { transcriber.retry(term, in: interview.id) }
                                        .controlSize(.small)
                                }
                                Spacer()
                            } else if let transcript, toCheck + corrected > 0 {
                                Button {
                                    review(term, in: transcript, items: items)
                                } label: {
                                    HStack {
                                        label
                                        Spacer()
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

    private func review(_ term: String, in transcript: Transcript, items: [ReviewItem]) {
        editor.reviewFilter = .term(term)
        tab = .review
        guard let first = items.first(where: { $0.mark.needsCheck && ReviewFilter.term(term).shows($0.mark, in: transcript) })
        else { return }
        editor.transcriptView?.review(paragraph: first.paragraph, mark: first.mark)
    }

    static func counts(_ term: String, in transcript: Transcript, items: [ReviewItem]) -> (toCheck: Int, corrected: Int) {
        let shown = items.filter { ReviewFilter.term(term).shows($0.mark, in: transcript) }
        let toCheck = shown.filter(\.mark.needsCheck).count
        return (toCheck, shown.count - toCheck)
    }
}
