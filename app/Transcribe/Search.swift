import SwiftUI
import TranscribeKit

/// A place where a project search found its text, in the text as it reads now, with corrections.
struct Found: Identifiable {
    let interview: UUID
    /// The paragraph's text, and where the found text is in it.
    let text: String
    let range: Range<String.Index>
    /// The recognized words the found text is on; its paragraph's when the user added all of them.
    let words: Range<Int>
    /// What `project open --at` takes: the words (w24, w24-26), or the paragraph (p40-59).
    let address: String
    let time: TimeInterval
    let speaker: String

    var id: String { "\(interview)/\(words.lowerBound)/\(text.distance(from: text.startIndex, to: range.lowerBound))" }

    /// A few words of the text before the found text, as they adjoin it, starting with … where the paragraph goes on.
    var before: String {
        let words = text[..<range.lowerBound].split(separator: " ", omittingEmptySubsequences: false)
        return (words.count > 5 ? "…" : "") + words.suffix(5).joined(separator: " ")
    }

    var after: String {
        let words = text[range.upperBound...].split(separator: " ", omittingEmptySubsequences: false)
        return words.prefix(5).joined(separator: " ") + (words.count > 5 ? "…" : "")
    }
}

extension Transcript {
    /// Shorter text would find nearly every word.
    static let shortestSearch = 2

    /// Each place in the paragraphs' text where `query` is, ignoring case.
    func find(_ query: String, in interview: UUID) -> [Found] {
        guard query.count >= Self.shortestSearch else { return [] }
        var found: [Found] = []
        for paragraph in paragraphs {
            let text = text(of: paragraph)
            var next = text.range(of: query, options: .caseInsensitive)
            guard next != nil else { continue }
            // Each token is a run of the text without spaces, in order (`tokens(of:)`).
            let tokens = zip(text.split(whereSeparator: \.isWhitespace), tokens(of: paragraph))
            while let range = next {
                let touched = tokens.filter { $0.0.startIndex < range.upperBound && range.lowerBound < $0.0.endIndex }.map(\.1)
                let recognized = touched.map(\.recognized).filter { !$0.isEmpty }
                let words = recognized.first.map { $0.lowerBound..<recognized.last!.upperBound }
                found.append(Found(
                    interview: interview, text: text, range: range, words: words ?? paragraph.words,
                    address: words.map { $0.count == 1 ? "w\($0.lowerBound)" : "w\($0.lowerBound)-\($0.upperBound - 1)" }
                        ?? Self.address(of: paragraph),
                    time: touched.first?.word.start ?? self.words[paragraph.words.lowerBound].start,
                    speaker: speakerName(paragraph.speaker)))
                next = text.range(of: query, options: .caseInsensitive, range: range.upperBound..<text.endIndex)
            }
        }
        return found
    }
}

/// What a project search found, by interview, in the sidebar in place of the interviews. Choosing a place shows it in
/// its transcript, while the keyboard stays here to go on to the next; ⌘↩ plays from it.
struct SearchResults: View {
    @ObservedObject var document: ProjectDocument
    let query: String
    let reveal: @MainActor (UUID, Range<Int>?, String?) -> Void
    @State private var found: [UUID: [Found]] = [:]
    @State private var selected: Found.ID?
    @FocusState private var focused: Bool

    var body: some View {
        let interviews = document.project.interviews.filter { found[$0.id]?.isEmpty == false }
        List(selection: $selected) {
            ForEach(interviews) { interview in
                let found = found[interview.id]!
                let duration = document.project.transcripts[interview.id]?.duration ?? 0
                Section {
                    ForEach(found) { FoundRow(found: $0, duration: duration) }
                } header: {
                    HStack {
                        Text(interview.title).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(found.count, format: .number).monospacedDigit().padding(.trailing, Space.row)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .focused($focused)
        .overlay {
            if interviews.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .onChange(of: query, initial: true) {
            // A place found again under the new query is chosen anew, which shows it again.
            selected = nil
            search()
        }
        .onChange(of: document.project.transcripts) { search() }
        .onChange(of: selected) { _, id in
            guard let place = found.values.joined().first(where: { $0.id == id }) else { return }
            // Clicking a place leaves the keyboard in the search field, where the first ↓ would only move it here.
            focused = true
            reveal(place.interview, place.words, nil)
        }
    }

    private func search() {
        found = Dictionary(uniqueKeysWithValues: document.project.transcripts.map { ($0.key, $0.value.find(query, in: $0.key)) })
    }
}

struct FoundRow: View {
    let found: Found
    let duration: TimeInterval

    var body: some View {
        // A long word, such as a link, would fill the two lines and leave the found text out: the row keeps the
        // whole words of the last 30 characters, or their end when one word is longer.
        let tail = found.before.suffix(30)
        let words = found.before.suffix(31).drop { $0 != " " }.drop { $0 == " " }
        let before = found.before.count <= 30 ? found.before : "…" + String(words.isEmpty ? tail : words)
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text("\(before)\(Text(found.text[found.range]).bold())\(found.after)")
                .lineLimit(2)
            // The time at the line's end, as a list row puts a date.
            HStack(spacing: Space.s) {
                Text(found.speaker)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(Style.clock(found.time, duration: duration))
                    .monospacedDigit()
                    .fixedSize()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, Space.xxs)
    }
}
