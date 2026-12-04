import SwiftUI
import TranscribeKit

/// The interview guide, pasted: its questions as Rigo reads them beside the text, saved as the project's guide, and
/// main codes made from its top-level questions where the user wants them.
struct GuideSheet: View {
    @ObservedObject var document: ProjectDocument
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager
    @State private var text: String
    @State private var questions: [GuideQuestion]
    @State private var makesCodes: Bool

    init(document: ProjectDocument) {
        self.document = document
        let guide = document.project.guide
        _text = State(initialValue: guide.map { $0.number.isEmpty ? $0.text : "\($0.number) \($0.text)" }.joined(separator: "\n"))
        _questions = State(initialValue: guide)
        // A project without codes most likely starts them from its guide.
        _makesCodes = State(initialValue: document.project.codes.isEmpty)
    }

    var body: some View {
        let codes = codes
        VStack(alignment: .leading, spacing: Space.l) {
            Text("Guide")
                .font(.headline)
            HStack(alignment: .top, spacing: Space.xl) {
                TextEditor(text: $text)
                    .font(.body)
                    .scrollContentBackground(.hidden)
                    .padding(Space.xs)
                    .focusedValue(\.textField, true)
                    .overlay(alignment: .topLeading) {
                        // A guide as it is pasted, while there is none.
                        if text.isEmpty {
                            Text("1. How did you come to the visit?\n2. What made the atmosphere?\n2.1 How did the room feel?")
                                .foregroundStyle(.tertiary)
                                .padding(Space.s)
                                .allowsHitTesting(false)
                        }
                    }
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                    .accessibilityLabel("Guide")
                List(questions) { question in
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        Text(question.number)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(minWidth: 28, alignment: .trailing)
                        Text(question.text)
                    }
                    .padding(.leading, CGFloat(depth(of: question)) * Space.l)
                    .padding(.vertical, Space.xxs)
                }
                .listStyle(.plain)
                .overlay {
                    if questions.isEmpty {
                        Text("No Questions")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(height: 320)
            Toggle(isOn: codes.isEmpty ? .constant(false) : $makesCodes) {
                if codes.isEmpty {
                    Text("Make main codes from the questions")
                } else {
                    Text("Make \(codes.count) main codes from the questions")
                }
            }
            .disabled(codes.isEmpty)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(questions.isEmpty && document.project.guide.isEmpty)
            }
        }
        .padding(Space.xl)
        .frame(width: 720)
        .onChange(of: text) { _, text in questions = parse(text) }
    }

    /// The main codes the questions give that the project lacks (`Project.codesFromGuide()`).
    private var codes: [Code] {
        var project = document.project
        project.guide = questions
        return project.codesFromGuide()
    }

    /// The questions in the text, keeping the ids of those the guide has already, so saving changes only what changed.
    private func parse(_ text: String) -> [GuideQuestion] {
        var old = document.project.guide
        return GuideQuestion.questions(in: text).map { question in
            guard let i = old.firstIndex(where: { $0.number == question.number && $0.text == question.text }) else { return question }
            return old.remove(at: i)
        }
    }

    /// How far a question is indented: a point in its number for each level ("3.1" one), and a question without a
    /// number among numbered ones one.
    private func depth(of question: GuideQuestion) -> Int {
        guard !question.number.isEmpty else { return questions.contains { !$0.number.isEmpty } ? 1 : 0 }
        return question.number.count { $0 == "." }
    }

    /// Saves the guide if it changed, then makes the codes, so undo takes the codes back first.
    private func save() {
        let codes = makesCodes ? self.codes : []
        if questions != document.project.guide {
            _ = try? document.apply(.guide(questions), by: .user, undoManager: undoManager)
        }
        for code in codes {
            _ = try? document.apply(.newCode(code), by: .user, undoManager: undoManager)
        }
        dismiss()
    }
}
