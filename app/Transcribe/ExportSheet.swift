import AppKit
import SwiftUI
import TranscribeKit
import UniformTypeIdentifiers

/// The export sheet: a format, transcription rules or which paragraphs get their time,
/// optionally every transcribed interview at once, and the start of the file as a preview; or, in a project with codes,
/// a Word file of its coding. Without an interview (in Codes and Table) only the coding.
struct ExportSheet: View {
    @ObservedObject var document: ProjectDocument
    let id: UUID?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("exportFormat") private var format = Export.Format.word
    @AppStorage("exportTimestamps") private var timestamps = Export.Timestamps.paragraph
    @AppStorage("exportRules") private var ruleSet = RuleSet.none
    @AppStorage("exportNumbers") private var numbers = true
    @AppStorage("exportTurnTimes") private var turnTimes = true
    @State private var all = false
    /// The coding chosen, or nil for the transcript in `format`.
    @State private var coding: Export.Coding?

    init(document: ProjectDocument, id: UUID?, coding: Export.Coding? = nil) {
        self.document = document
        self.id = id
        _coding = State(initialValue: id == nil ? coding ?? .passages : coding)
    }

    private enum Choice: Hashable {
        case transcript(Export.Format)
        case coding(Export.Coding)
    }

    var body: some View {
        let project = document.project
        let transcribed = project.interviews.filter { project.transcripts[$0.id] != nil }
        VStack(alignment: .leading, spacing: Space.l) {
            Group {
                if let coding {
                    Text("Export \(String(localized: Self.name(coding)))")
                } else {
                    Text("Export \(project.interviews.first { $0.id == id }?.title ?? "")")
                }
            }
            .font(.headline)
            HStack(alignment: .top, spacing: Space.xl) {
                choices
                VStack(alignment: .leading, spacing: Space.m) {
                    // Subtitles carry their own times and follow no rules, nor does coding. The options stay laid out,
                    // so the sheet keeps its height; without an interview (in Codes and Table) there is only the coding,
                    // and the sheet is shorter.
                    let subtitles = format == .subtitles || coding != nil
                    if id != nil {
                        Group {
                            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.m, verticalSpacing: Space.row) {
                                GridRow {
                                    // As wide as the labels below, so the choices stay put when the row below changes.
                                    ZStack(alignment: .leading) {
                                        Text("Timestamps").hidden()
                                        Text("Turns").hidden()
                                        Text("Rules")
                                    }
                                    .foregroundStyle(.secondary)
                                    Picker("Rules", selection: $ruleSet) {
                                        Text("None").tag(RuleSet.none)
                                        Text("Dresing & Pehl").tag(RuleSet.dresingPehl)
                                        Text("Kuckartz & Rädiker").tag(RuleSet.kuckartz)
                                    }
                                    .labelsHidden()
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
                                    }
                                case .dresingPehl:
                                    GridRow {
                                        Text("Turns").foregroundStyle(.secondary)
                                        Toggle("Numbered for citation", isOn: $numbers)
                                    }
                                case .kuckartz:
                                    GridRow {
                                        Text("Timestamps").foregroundStyle(.secondary)
                                        Toggle("At the end of each turn", isOn: $turnTimes)
                                    }
                                }
                            }
                            .pickerStyle(.radioGroup)
                            .horizontalRadioGroupLayout()
                            if ruleSet != .none, let id, document.project.transcripts[id]?.roles.contains(.interviewer) == false {
                                Text("No speaker is set as Interviewer, so names stay. Click a name in the transcript to set one.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .opacity(subtitles ? 0 : 1)
                        .disabled(subtitles)
                        .accessibilityHidden(subtitles)
                        if transcribed.count > 1 {
                            Toggle("All \(transcribed.count) transcribed interviews", isOn: $all)
                                .opacity(coding == nil ? 1 : 0)
                                .disabled(coding != nil)
                                .accessibilityHidden(coding != nil)
                        }
                    }
                    ScrollView {
                        Text(preview)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(Space.s)
                    }
                    .frame(height: id == nil ? 220 : 180)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                    .accessibilityLabel("Preview")
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…") {
                    if let coding { export(coding) } else { export(all ? transcribed : transcribed.filter { $0.id == id }) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.xl)
        .frame(width: 680)
    }

    /// The formats of the interview's transcript, and the coding where the project has codes.
    private var choices: some View {
        let selection = Binding<Choice?>(
            get: { coding.map(Choice.coding) ?? .transcript(format) },
            set: {
                switch $0 {
                case .transcript(let new)?:
                    format = new
                    coding = nil
                case .coding(let new)?: coding = new
                case nil: break
                }
            })
        let coded = !document.project.codes.isEmpty
        let formats = ForEach(Export.Format.allCases, id: \.self) { format in
            row(Self.name(format), Self.detail(format)).tag(Choice.transcript(format))
        }
        return List(selection: selection) {
            if !coded {
                formats
            } else {
                if id != nil { Section("Transcript") { formats } }
                Section("Coding") {
                    ForEach(Export.Coding.allCases, id: \.self) { coding in
                        row(Self.name(coding), ".docx").tag(Choice.coding(coding))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollDisabled(true)
        .frame(width: 180, height: id == nil ? 220 : coded ? 330 : 250)
    }

    private func row(_ name: LocalizedStringResource, _ detail: LocalizedStringResource) -> some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(name)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, Space.xxs)
    }

    /// The file's first lines; a Word file shows its text.
    private var preview: String {
        let text: String
        if let coding {
            text = Export.text(of: document.project, coding)
        } else if let id, let transcript = document.project.transcripts[id] {
            text = Export.text(of: transcript, as: format, timestamps: timestamps, rules: rules)
        } else {
            return ""
        }
        return text.split(separator: "\n", omittingEmptySubsequences: false).prefix(14).joined(separator: "\n")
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
        for file in files {
            write(file.transcript, to: Self.unused(folder.appending(path: file.name)), format: format, timestamps: timestamps, rules: rules)
        }
    }

    /// Asks where to put the coding's Word file, and writes it.
    private func export(_ coding: Export.Coding) {
        let project = document.project
        dismiss()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(String(localized: Self.name(coding))).docx"
        panel.allowedContentTypes = [Self.type(.word)]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Self.data(of: project, coding).write(to: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func write(_ transcript: Transcript, to url: URL, format: Export.Format, timestamps: Export.Timestamps, rules: Export.Rules?) {
        do {
            try Self.data(of: transcript, as: format, timestamps: timestamps, rules: rules).write(to: url)
        } catch {
            NSAlert(error: error).runModal()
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

    /// A Word file of a project's coding in the transcript export's font: codes and interviews as headings, each passage
    /// under the line that says where it is, its note in italics.
    static func data(of project: Project, _ coding: Export.Coding) throws -> Data {
        // ast-grep-ignore: fixed-font-size
        let body = NSFont(name: "Arial", size: 11) ?? .systemFont(ofSize: 11)
        let fonts = NSFontManager.shared
        let bold = fonts.convert(body, toHaveTrait: .boldFontMask)
        let out = NSMutableAttributedString()
        for block in Export.blocks(of: project, coding) {
            let style = NSMutableParagraphStyle()
            var font = body
            switch block.kind {
            case .title:
                font = fonts.convert(bold, toSize: 16)
                style.paragraphSpacing = 12
            case .heading(let level):
                font = fonts.convert(bold, toSize: level == 1 ? 14 : level == 2 ? 12 : 11)
                style.paragraphSpacingBefore = 14
                style.paragraphSpacing = 4
            case .source:
                font = bold
                style.paragraphSpacingBefore = 8
                style.paragraphSpacing = 2
            case .note:
                font = fonts.convert(body, toHaveTrait: .italicFontMask)
                style.paragraphSpacing = 4
            case .text, .detail:
                style.paragraphSpacing = 4
            }
            out.append(NSAttributedString(string: block.text + "\n", attributes: [.font: font, .paragraphStyle: style]))
        }
        return try out.data(
            from: NSRange(location: 0, length: out.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
    }

    static func name(_ coding: Export.Coding) -> LocalizedStringResource {
        switch coding {
        case .passages: "Passages by Code"
        case .codebook: "Codebook"
        case .table: "Table"
        }
    }

    static func name(_ format: Export.Format) -> LocalizedStringResource {
        switch format {
        case .word: "Word"
        case .text: "Plain text"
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
