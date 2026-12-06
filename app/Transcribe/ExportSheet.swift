import AppKit
import SwiftUI
import TranscribeKit
import UniformTypeIdentifiers

/// The export sheet: a format, transcription rules or which paragraphs get their time, optionally every transcribed
/// interview at once, and the start of the file as a preview on the transcript's paper.
struct ExportSheet: View {
    @ObservedObject var document: ProjectDocument
    let id: UUID
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportFormat") private var format = Export.Format.word
    @AppStorage("exportTimestamps") private var timestamps = Export.Timestamps.paragraph
    @AppStorage("exportRules") private var ruleSet = RuleSet.none
    @AppStorage("exportNumbers") private var numbers = true
    @AppStorage("exportTurnTimes") private var turnTimes = true
    @State private var all = false
    /// Nobody interviewed when the sheet opened, so the rules ask who does; the row stays once someone is chosen.
    @State private var asksInterviewer: Bool

    init(document: ProjectDocument, id: UUID) {
        _document = ObservedObject(wrappedValue: document)
        self.id = id
        _asksInterviewer = State(initialValue: document.project.transcripts[id].map { Self.interviewer(in: $0) == nil } ?? false)
    }

    /// The speaker who interviews, of those who speak now: a role stays with a speaker whose words all went to others.
    private static func interviewer(in transcript: Transcript) -> Int? {
        Set(transcript.speakers).sorted().first { $0 < transcript.roles.count && transcript.roles[$0] == .interviewer }
    }

    var body: some View {
        let project = document.project
        let transcribed = project.interviews.filter { project.transcripts[$0.id] != nil }
        let interview = project.interviews.first { $0.id == id }
        // All of them only while there are others: the toggle goes when an agent removes them.
        let all = self.all && transcribed.count > 1
        // Subtitles carry their own times and follow no rules: the options stay, disabled, so the sheet keeps its height.
        let subtitles = format == .subtitles
        let ruled = ruleSet != .none && !subtitles
        let asks = (asksInterviewer || project.transcripts[id].map { Self.interviewer(in: $0) == nil } == true) && ruled && !all
        // Of the interviews written, those whose files keep a name under the rules.
        let named = all && ruled ? transcribed.count(where: { project.transcripts[$0.id].map(Export.keepsNames) == true }) : 0
        VStack(alignment: .leading, spacing: Space.l) {
            Group {
                if all { Text("Export \(transcribed.count) Interviews") } else { Text("Export \(interview?.title ?? "")") }
            }
            .font(.headline)
            .lineLimit(1)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.m, verticalSpacing: Space.row) {
                GridRow {
                    // As wide as the labels below, so the choices stay put when the rows below change.
                    ZStack(alignment: .leading) {
                        Text("Rules").hidden()
                        Text("Timestamps").hidden()
                        Text("Turns").hidden()
                        Text("Interviewer").hidden()
                        Text("Format")
                    }
                    .foregroundStyle(.secondary)
                    Picker("Format", selection: $format) {
                        ForEach(Export.Format.allCases, id: \.self) { format in
                            Text("\(Text(Self.name(format))) (\(Text(Self.detail(format))))").tag(format)
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Rules").foregroundStyle(.secondary)
                    Picker("Rules", selection: $ruleSet) {
                        Text("None").tag(RuleSet.none)
                        Text("Dresing & Pehl").tag(RuleSet.dresingPehl)
                        Text("Kuckartz & Rädiker").tag(RuleSet.kuckartz)
                    }
                    .labelsHidden()
                    .disabled(subtitles)
                }
                switch ruleSet {
                case .none:
                    GridRow {
                        Text("Timestamps").foregroundStyle(.secondary)
                        Picker("Timestamps", selection: $timestamps) {
                            Text("Paragraph").tag(Export.Timestamps.paragraph)
                            Text("Turn").tag(Export.Timestamps.turn)
                            Text("None").tag(Export.Timestamps.none)
                        }
                        .labelsHidden()
                        .disabled(subtitles)
                    }
                case .dresingPehl:
                    GridRow {
                        Text("Turns").foregroundStyle(.secondary)
                        Toggle("Numbered for citation", isOn: $numbers).disabled(subtitles)
                    }
                case .kuckartz:
                    GridRow {
                        Text("Timestamps").foregroundStyle(.secondary)
                        Toggle("At the end of each turn", isOn: $turnTimes).disabled(subtitles)
                    }
                }
                // One row for who interviews in this interview, or, for all of them, in how many names stay.
                GridRow {
                    Text("Interviewer").foregroundStyle(.secondary).opacity(asks ? 1 : 0).accessibilityHidden(!asks)
                    ZStack(alignment: .leading) {
                        if let transcript = project.transcripts[id] {
                            Picker("Interviewer", selection: Binding(
                                get: { Self.interviewer(in: transcript) }, set: setInterviewer))
                            {
                                Text("Nobody").tag(Int?.none)
                                // Who speaks now: a speaker whose words all went to others is not offered.
                                ForEach(Set(transcript.speakers).sorted(), id: \.self) { Text(transcript.speakerName($0)).tag(Int?.some($0)) }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .fixedSize()
                            .opacity(asks ? 1 : 0)
                            .disabled(!asks)
                            .accessibilityHidden(!asks)
                        }
                        Text("Names stay in \(named) interviews.")
                            .foregroundStyle(.secondary)
                            .opacity(named > 0 ? 1 : 0)
                            .accessibilityHidden(named == 0)
                    }
                }
                if transcribed.count > 1 {
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        Toggle("All \(transcribed.count) transcribed interviews", isOn: $all)
                    }
                }
            }
            .pickerStyle(.radioGroup)
            .horizontalRadioGroupLayout()
            VStack(alignment: .leading, spacing: Space.xs) {
                // For all of them, which one the preview shows.
                Text(interview.map { Self.fileName(of: $0, as: format) } ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .opacity(all ? 1 : 0)
                    .accessibilityHidden(!all)
                ScrollView {
                    Text(preview)
                        .font(format == .word ? .body : .system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Space.m)
                }
                .frame(height: 260)
                .background(Color(nsColor: Palette.paper), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                .accessibilityLabel("Preview")
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") { export(all ? transcribed : transcribed.filter { $0.id == id }) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.xl)
        .frame(width: 600)
    }

    /// The file's start: for Word its text with each speaker's line or label in bold, as `data(of:)` lays it out.
    private var preview: AttributedString {
        guard let transcript = document.project.transcripts[id] else { return AttributedString() }
        guard format == .word else {
            return AttributedString(Export.text(of: transcript, as: format, timestamps: timestamps, rules: rules)
                .split(separator: "\n", omittingEmptySubsequences: false).prefix(14).joined(separator: "\n"))
        }
        let bold = AttributeContainer().inlinePresentationIntent(.stronglyEmphasized)
        var out = AttributedString()
        if let rules {
            for turn in Export.turns(of: transcript, rules: rules).prefix(8) {
                out += AttributedString(turn.number.map { "\($0)\t" } ?? "")
                out += AttributedString(turn.label, attributes: bold)
                out += AttributedString(" \(turn.text)\n\n")
            }
        } else {
            for paragraph in Export.paragraphs(of: transcript, rules: nil).prefix(8) {
                if let heading = Export.heading(of: paragraph, timestamps: timestamps) {
                    out += AttributedString(heading + "\n", attributes: bold)
                }
                out += AttributedString(paragraph.text + "\n\n")
            }
        }
        return out
    }

    /// Makes a speaker the interviewer, as the speaker's popover does, or nobody; undo takes it back.
    private func setInterviewer(_ speaker: Int?) {
        guard let transcript = document.project.transcripts[id] else { return }
        let change: Change
        if let speaker {
            change = .speaker(speaker, name: nil, color: nil, interviewer: true)
        } else if let interviewer = Self.interviewer(in: transcript) {
            change = .speaker(interviewer, name: nil, color: nil, interviewer: false)
        } else {
            return
        }
        // The undo manager of the project window this sheet is on, which marks the document edited; the sheet's window
        // has its own.
        let window = NSApp.keyWindow?.sheetParent
        _ = try? document.apply(
            change, to: id, by: .user, undoManager: window.flatMap(NSDocumentController.shared.document(for:))?.undoManager)
    }

    private enum RuleSet: String {
        case none, dresingPehl, kuckartz
    }

    private var rules: Export.Rules? {
        switch ruleSet {
        case .none: nil
        case .dresingPehl: .dresingPehl(numbers: numbers)
        case .kuckartz: .kuckartz(times: turnTimes)
        }
    }

    /// Asks where to put the file, or the folder for several, and writes them.
    private func export(_ interviews: [Interview]) {
        let (format, timestamps, rules, project) = (format, timestamps, rules, document.project)
        dismiss()
        let files = interviews.compactMap { interview in
            project.transcripts[interview.id].map { (name: Self.fileName(of: interview, as: format), transcript: $0) }
        }
        if files.count == 1 {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = files[0].name
            panel.allowedContentTypes = [Self.type(format)]
            guard panel.runModal() == .OK, let url = panel.url else { return }
            write(files[0].transcript, to: url, format: format, timestamps: timestamps, rules: rules)
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export")
        panel.message = String(localized: "Choose a folder for \(files.count) files.")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        var written: [URL] = []
        for file in files {
            let url = Self.unused(folder.appending(path: file.name))
            if write(file.transcript, to: url, format: format, timestamps: timestamps, rules: rules) { written.append(url) }
        }
        // Finder shows the files under the names they got.
        if !written.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(written) }
    }

    @discardableResult
    private func write(_ transcript: Transcript, to url: URL, format: Export.Format, timestamps: Export.Timestamps, rules: Export.Rules?)
        -> Bool
    {
        do {
            try Self.data(of: transcript, as: format, timestamps: timestamps, rules: rules).write(to: url)
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    static func data(of transcript: Transcript, as format: Export.Format, timestamps: Export.Timestamps, rules: Export.Rules?) throws
        -> Data
    {
        guard format == .word else {
            return Data(Export.text(of: transcript, as: format, timestamps: timestamps, rules: rules).utf8)
        }
        // A Word file in a font every copy of Word has, each speaker's line in bold above the text; under rules, each
        // turn opens with its number and its speaker's label in bold. Word ignores the hanging indent AppKit writes.
        // ast-grep-ignore: fixed-font-size
        let body = NSFont(name: "Arial", size: 11) ?? .systemFont(ofSize: 11)
        let bold = NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask)
        let headingStyle = NSMutableParagraphStyle(), textStyle = NSMutableParagraphStyle()
        headingStyle.paragraphSpacing = 2
        textStyle.paragraphSpacing = 10
        let out = NSMutableAttributedString()
        if let rules {
            for turn in Export.turns(of: transcript, rules: rules) {
                if let number = turn.number {
                    out.append(NSAttributedString(string: "\(number)\t", attributes: [.font: body, .paragraphStyle: textStyle]))
                }
                out.append(NSAttributedString(string: turn.label, attributes: [.font: bold, .paragraphStyle: textStyle]))
                out.append(NSAttributedString(string: " \(turn.text)\n", attributes: [.font: body, .paragraphStyle: textStyle]))
            }
        } else {
            for paragraph in Export.paragraphs(of: transcript, rules: nil) {
                if let heading = Export.heading(of: paragraph, timestamps: timestamps) {
                    out.append(NSAttributedString(string: heading + "\n", attributes: [.font: bold, .paragraphStyle: headingStyle]))
                }
                out.append(NSAttributedString(string: paragraph.text + "\n", attributes: [.font: body, .paragraphStyle: textStyle]))
            }
        }
        return try out.data(
            from: NSRange(location: 0, length: out.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
    }

    static func name(_ format: Export.Format) -> LocalizedStringResource {
        switch format {
        case .word: "Word"
        case .text: "Plain Text"
        case .subtitles: "Subtitles"
        }
    }

    static func detail(_ format: Export.Format) -> LocalizedStringResource {
        switch format {
        case .word: ".docx"
        case .text: ".txt"
        case .subtitles: ".srt"
        }
    }

    static func type(_ format: Export.Format) -> UTType {
        switch format {
        case .word: UTType("org.openxmlformats.wordprocessingml.document") ?? .data
        case .subtitles: UTType(filenameExtension: "srt") ?? .plainText
        case .text: .plainText
        }
    }

    /// "B03_Hoffmann.docx"
    static func fileName(of interview: Interview, as format: Export.Format) -> String {
        let title = interview.title.replacingOccurrences(of: "/", with: "-")
        switch format {
        case .word: return "\(title).docx"
        case .text: return "\(title).txt"
        case .subtitles: return "\(title).srt"
        }
    }

    /// The URL, or the same name with a number where a file has it already, so exporting never overwrites.
    static func unused(_ url: URL) -> URL {
        var candidate = url, n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appending(path: "\(url.deletingPathExtension().lastPathComponent) \(n).\(url.pathExtension)")
            n += 1
        }
        return candidate
    }
}
