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
            Picker("", selection: $tab) {
                Text("Review").tag(InspectorTab.review)
                Text("Dictionary").tag(InspectorTab.dictionary)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(12)
            switch tab {
            case .review:
                if let interview = document.project.interviews.first(where: { $0.id == id }),
                    let transcript = document.project.transcripts[interview.id]
                {
                    ReviewPanel(
                        interview: interview, transcript: transcript, dictionary: interview.dictionary, editor: editor,
                        showsOriginal: $showsOriginal)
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

    var body: some View {
        let items = transcript.review
        let filter = editor.reviewFilter
        let shown = items.filter { filter.shows($0.mark, in: transcript) }
        let checks = shown.filter(\.mark.needsCheck).count
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("Show", selection: $editor.reviewFilter) {
                    options(items)
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .monospacedDigit()
                Spacer()
                if checks > 0 {
                    Button { editor.transcriptView?.step(1) } label: { KeyLabel("Next", key: "⌘U") }
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            List {
                ForEach(shown) { item in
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
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 3)
                    .help("Shows the words and plays a short clip")
                }
                // After the marks left, so they stay where they are when it appears.
                if checks == 0, filter != .corrections, filter != .smoothing {
                    VStack(spacing: 8) {
                        SketchedCheck(color: Color(nsColor: Palette.speakers[1]))
                            .frame(width: 28, height: 28)
                        Group {
                            if case .term(let term) = filter {
                                Text("No suggestions left for “\(term)” in this interview.")
                            } else {
                                // Marks find a part of the wrong words only; what played says how much was heard.
                                let (played, toEnd) = interview.listening(to: transcript)
                                Text("No marks left.")
                                if toEnd {
                                    Text("Full recording played.")
                                } else if played >= 1 {
                                    Text("\(ProgressDetail.progress(played, of: transcript.duration)) played.")
                                }
                            }
                        }
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                    .padding(.horizontal, 16)
                    .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Show original transcript", isOn: $showsOriginal)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                // A line kept for the links below, so the list above keeps its height when one comes or goes.
                ZStack(alignment: .leading) {
                    Text(verbatim: " ").font(.caption).hidden()
                    // Reverting puts back whole paragraphs, typing included, so it is offered only with all corrections in view.
                    let corrections = items.filter { ReviewFilter.corrections.shows($0.mark, in: transcript) }.count
                    if corrections > 0, !showsOriginal, filter == .everything || filter == .corrections {
                        Button("Revert all \(corrections) corrections") {
                            editor.transcriptView?.revertAll()
                        }
                        .buttonStyle(.link)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    }
                    let smoothed = items.filter { ReviewFilter.smoothing.shows($0.mark, in: transcript) }.count
                    if smoothed > 0, !showsOriginal, filter == .smoothing {
                        Button("Revert all \(smoothed) smoothing changes") {
                            editor.transcriptView?.revertSmoothing()
                        }
                        .buttonStyle(.link)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    }
                }
            }
            .padding(16)
        }
        .onAppear { editor.reviewShown = true }
        .onDisappear { editor.reviewShown = false }
    }

    /// Every mark, uncertain words, suggestions, corrections, and each dictionary term found here, with their numbers.
    @ViewBuilder
    private func options(_ items: [ReviewItem]) -> some View {
        let count = { (filter: ReviewFilter) in items.filter { filter.shows($0.mark, in: transcript) }.count }
        Text("All marks (\(count(.everything)))").tag(ReviewFilter.everything)
        ForEach([ReviewFilter.uncertain, .proposals, .corrections, .smoothing], id: \.self) { filter in
            let n = count(filter)
            if n > 0 || editor.reviewFilter == filter {
                switch filter {
                case .uncertain: Text("Uncertain words (\(n))").tag(filter)
                case .proposals: Text("Suggestions (\(n))").tag(filter)
                case .smoothing: Text("Smoothing (\(n))").tag(filter)
                default: Text("Corrections (\(n))").tag(filter)
                }
            }
        }
        let terms = dictionary.filter { count(.term($0)) > 0 || editor.reviewFilter == .term($0) }
        if !terms.isEmpty {
            Section("Dictionary Terms") {
                ForEach(terms, id: \.self) { term in
                    Text("\(term) (\(DictionaryPanel.found(term, in: transcript, items: items) ?? String(localized: "none left")))")
                        .tag(ReviewFilter.term(term))
                }
            }
        }
    }

    /// The marked words in their context, marked the way the text marks them.
    private func row(_ item: ReviewItem) -> Text {
        let before = Text((item.startsParagraph ? "" : "… ") + item.before + (item.before.isEmpty ? "" : " "))
            .foregroundStyle(.secondary)
        let after = Text((item.after.isEmpty ? "" : " ") + item.after + (item.endsParagraph ? "" : " …"))
            .foregroundStyle(.secondary)
        let marked: Text
        switch item.mark.kind {
        case .uncertain:
            marked = Text(item.text).underline(pattern: .dot, color: Color(nsColor: Palette.attention))
        case .suggestion(let m):
            let word = Text(item.text).underline(pattern: .dash, color: .accentColor)
            marked = Text("\(word)\(Text(" → \(transcript.matches[m].text)").foregroundStyle(.secondary))")
        case .heard(let a):
            let word = Text(item.text).underline(pattern: .dash, color: .accentColor)
            marked = Text("\(word)\(Text(" → \(transcript.alternatives![a].text)").foregroundStyle(.secondary))")
        case .correction(let original, _):
            let was = original.isEmpty ? Text("") : Text(original + " ").strikethrough().foregroundStyle(.tertiary)
            marked = Text("\(was)\(Text(item.text).underline(color: Color(nsColor: .tertiaryLabelColor)))")
        case .smoothed(let c):
            let before = transcript.smoothing(c).before
            let was = before.isEmpty || before == item.text ? Text("") : Text(before + " ").strikethrough().foregroundStyle(.tertiary)
            marked = Text("\(was)\(Text(item.text).underline(color: Color(nsColor: .quaternaryLabelColor)))")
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
                ContentUnavailableView(
                    "No Interview Selected", systemImage: "character.book.closed",
                    description: Text("Each interview has its own dictionary. Select an interview to see or add its terms."))
                .frame(maxHeight: .infinity)
            }
        }
    }

    private func terms(of interview: Interview) -> some View {
        let terms = interview.dictionary
        let transcript = document.project.transcripts[interview.id]
        let items = transcript?.review ?? []
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Add a term…", text: $term)
                    .textFieldStyle(.roundedBorder)
                    .focused($adding)
                    .focusedValue(\.textField, true)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(Style.term(term).isEmpty)
            }
            .padding(.horizontal, 16)
            Text("In \(interview.title)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 16)
            if terms.isEmpty {
                Text("No terms yet. Add names, places and technical terms the recognizer should know, such as Wieczorek, Personio or Jour fixe.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                Spacer()
            } else {
                List {
                    ForEach(terms, id: \.self) { term in
                        HStack {
                            let found = found(term, in: transcript, items: items)
                            let label = VStack(alignment: .leading, spacing: 1) {
                                Text(term).fontWeight(.medium)
                                if let found {
                                    Text(found).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if let transcript, items.contains(where: { ReviewFilter.term(term).shows($0.mark, in: transcript) }) {
                                Button {
                                    review(term, in: transcript, items: items)
                                } label: {
                                    HStack {
                                        label
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Review “\(term)” in this interview")
                            } else {
                                label
                                Spacer()
                            }
                            Button {
                                if editor.reviewFilter == .term(term) { editor.reviewFilter = .everything }
                                _ = try? document.apply(
                                    .dictionary(add: [], remove: [term]), to: interview.id, by: .user, undoManager: undoManager)
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(term)")
                        }
                        .padding(.vertical, 2)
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

    /// What the term found in the open transcript, or when it applies without one.
    private func found(_ term: String, in transcript: Transcript?, items: [ReviewItem]) -> String? {
        guard let transcript else { return String(localized: "Applied during transcription") }
        guard transcript.judgedTerms.contains(term) else {
            return checking ? String(localized: "Checking…") : String(localized: "Not checked yet")
        }
        return Self.found(term, in: transcript, items: items) ?? String(localized: "No match in this interview")
    }

    /// "2 to review · 5 corrected · 1 dismissed", counted from what Review shows; nil without any.
    static func found(_ term: String, in transcript: Transcript, items: [ReviewItem]) -> String? {
        let shown = items.filter { ReviewFilter.term(term).shows($0.mark, in: transcript) }
        let toReview = shown.filter(\.mark.needsCheck).count
        let dismissed = transcript.matches.filter {
            $0.source == .dictionary && $0.term == term && $0.state == .dismissed
        }.count
        let parts = [
            toReview > 0 ? String(localized: "\(toReview) to review") : nil,
            shown.count > toReview ? String(localized: "\(shown.count - toReview) corrected") : nil,
            dismissed > 0 ? String(localized: "\(dismissed) dismissed") : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
