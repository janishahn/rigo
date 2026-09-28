import AppKit
import SwiftUI
import TranscribeKit

/// Words recognized with less confidence than this are marked. On the interview test set that marks 4 % of the
/// words, a quarter of which are wrong, and finds a third of all wrong words.
let uncertainBelow: Float = 0.6

/// The transcript as one editable text: a label with the speaker and time before each change of speaker, then
/// what they said, one paragraph per line. Labels and the breaks between paragraphs cannot be edited. The text is
/// rendered once; after that the text view owns it, with its own undo, and each changed paragraph is stored in
/// the document as a correction.
struct TranscriptView: NSViewRepresentable {
    let document: TranscriptDocument
    let editor: EditorModel
    /// The playback time, nil without a playable recording.
    let time: TimeInterval?
    let isPlaying: Bool
    let showsUncertain: Bool
    @Environment(\.undoManager) private var undoManager

    func makeCoordinator() -> Coordinator {
        Coordinator(document: document, editor: editor)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ReadableTextView(usingTextLayoutManager: true)
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        // Nothing may silently change what was said.
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.writingToolsBehavior = .none
        // Speaker names and times are links that keep their own look.
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.backgroundColor = .textBackgroundColor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = .width
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Transcript")
        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        let coordinator = context.coordinator
        coordinator.undoManager = undoManager
        coordinator.textView = textView
        textView.delegate = coordinator
        textView.optionClick = { [weak coordinator] index in coordinator?.play(at: index) }
        coordinator.render()
        editor.transcriptView = coordinator
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.undoManager = undoManager
        coordinator.setShowsUncertain(showsUncertain)
        coordinator.showPlayhead(at: time, following: isPlaying)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        let document: TranscriptDocument
        let editor: EditorModel
        weak var textView: ReadableTextView?
        var undoManager: UndoManager?

        /// The paragraphs of the recognized words; they do not change while editing.
        let paragraphs: [Transcript.Paragraph]
        /// When each paragraph starts in the recording, for finding the playhead's paragraph.
        let paragraphStarts: [TimeInterval]
        enum Line: Equatable {
            case label(speaker: Int)
            case body(paragraph: Int)
        }
        /// The text's lines. Their number never changes: edits cannot add or remove line breaks.
        private var lines: [Line] = []
        /// Where each line starts, in UTF-16 units.
        private var lineStarts: [Int] = []
        private var bodyLine: [Int] = []
        /// Each paragraph's words with their times, and where they are in its line.
        private var words: [[Transcript.Word]] = []
        private var wordRanges: [[NSRange]] = []
        /// Lines touched by the change the text view is making.
        private var changedLines = Set<Int>()
        private var renaming = false
        private var showsUncertain = true
        private var playhead: NSRange?
        /// The editor's count of jumps (seeks, clicks on a time) this view has scrolled to.
        private var seenJumps = 0
        /// False while the text is being set: the text view reports a selection change before the lines are known.
        private var ready = false

        init(document: TranscriptDocument, editor: EditorModel) {
            self.document = document
            self.editor = editor
            let transcript = document.transcript!
            paragraphs = transcript.paragraphs
            paragraphStarts = paragraphs.map { transcript.words[$0.words.lowerBound].start }
        }

        // MARK: Rendering

        func render() {
            guard let transcript = document.transcript, let textView, let storage = textView.textStorage else { return }
            ready = false
            let text = NSMutableAttributedString()
            lines = []
            bodyLine = []
            var previous: Int?
            for (p, paragraph) in paragraphs.enumerated() {
                if paragraph.speaker != previous {
                    lines.append(.label(speaker: paragraph.speaker))
                    text.append(label(paragraph, in: transcript, first: previous == nil))
                    previous = paragraph.speaker
                }
                bodyLine.append(lines.count)
                lines.append(.body(paragraph: p))
                let end = p < paragraphs.count - 1 ? "\n" : ""
                text.append(NSAttributedString(string: transcript.text(of: paragraph) + end, attributes: Style.body))
            }
            storage.setAttributedString(text)
            updateLineStarts()
            words = paragraphs.map { transcript.words(of: $0) }
            wordRanges = paragraphs.indices.map { tokenRanges(ofParagraph: $0) }
            textView.typingAttributes = Style.body
            ready = true
            markUncertainWords()
            // The caret starts at the beginning, like in any document.
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        }

        private func label(_ paragraph: Transcript.Paragraph, in transcript: Transcript, first: Bool) -> NSAttributedString {
            let style = first ? Style.firstLabelParagraph : Style.labelParagraph
            let start = transcript.words[paragraph.words.lowerBound].start
            let label = NSMutableAttributedString(
                string: transcript.speakerName(paragraph.speaker), attributes: Style.name(paragraph.speaker, style))
            label.append(NSAttributedString(string: "  ", attributes: [.font: Style.time, .paragraphStyle: style]))
            label.append(NSAttributedString(
                string: Style.clock(start, duration: transcript.duration),
                attributes: [
                    .font: Style.time, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                    .link: URL(string: "transcribe://time/\(start)")!,
                ]))
            label.append(NSAttributedString(string: "\n", attributes: [.font: Style.time, .paragraphStyle: style]))
            return label
        }

        // MARK: Lines and words

        private func updateLineStarts() {
            guard let string = textView?.string as NSString? else { return }
            lineStarts = [0]
            var from = 0
            while from < string.length {
                let found = string.range(of: "\n", options: .literal, range: NSRange(from..<string.length))
                guard found.location != NSNotFound else { break }
                lineStarts.append(found.location + 1)
                from = found.location + 1
            }
        }

        private func lineIndex(at location: Int) -> Int {
            var low = 0, high = lineStarts.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if lineStarts[middle] <= location { low = middle } else { high = middle - 1 }
            }
            return low
        }

        /// A paragraph's text in the view, without its line break.
        private func bodyRange(ofParagraph p: Int) -> NSRange {
            let line = bodyLine[p]
            let start = lineStarts[line]
            let end = line + 1 < lineStarts.count ? lineStarts[line + 1] - 1 : (textView?.string as NSString?)?.length ?? start
            return NSRange(start..<end)
        }

        private func tokenRanges(ofParagraph p: Int) -> [NSRange] {
            guard let string = textView?.string as NSString? else { return [] }
            let body = bodyRange(ofParagraph: p)
            var ranges: [NSRange] = []
            var i = body.location
            while i < NSMaxRange(body) {
                while i < NSMaxRange(body), Style.isSpace(string.character(at: i)) { i += 1 }
                let start = i
                while i < NSMaxRange(body), !Style.isSpace(string.character(at: i)) { i += 1 }
                if i > start { ranges.append(NSRange(location: start - body.location, length: i - start)) }
            }
            return ranges
        }

        /// The paragraph and word at a location, or the next word; the first word of the paragraph after a label.
        private func word(at location: Int) -> (paragraph: Int, word: Int)? {
            let line = lineIndex(at: location)
            switch lines[line] {
            case .label:
                guard line + 1 < lines.count, case .body(let p) = lines[line + 1], !words[p].isEmpty else { return nil }
                return (p, 0)
            case .body(let p):
                guard !words[p].isEmpty else { return nil }
                let offset = location - lineStarts[line]
                let w = wordRanges[p].firstIndex { NSMaxRange($0) >= offset } ?? wordRanges[p].count - 1
                return (p, min(w, words[p].count - 1))
            }
        }

        func time(at location: Int) -> TimeInterval? {
            word(at: location).map { words[$0.paragraph][$0.word].start }
        }

        // MARK: Editing

        /// Edits stay inside one paragraph's text: labels and line breaks cannot change. Pasted line breaks become
        /// spaces. Undo, redo and renaming change labels on purpose and pass.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            if renaming || textView.undoManager?.isUndoing == true || textView.undoManager?.isRedoing == true {
                changedLines.insert(lineIndex(at: range.location))
                return true
            }
            guard let replacement = replacementString, paragraph(containing: range) != nil else {
                NSSound.beep()
                return false
            }
            if replacement.contains(where: \.isNewline) {
                insertFlattened(replacement, in: range, of: textView)
                return false
            }
            changedLines.insert(lineIndex(at: range.location))
            return true
        }

        /// Inserts text with its line breaks turned into spaces, as its own change, after the rejected one.
        private func insertFlattened(_ text: String, in range: NSRange, of textView: NSTextView) {
            let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            DispatchQueue.main.async {
                guard textView.shouldChangeText(in: range, replacementString: flat) else { return }
                textView.textStorage?.replaceCharacters(in: range, with: NSAttributedString(string: flat, attributes: Style.body))
                textView.didChangeText()
                textView.setSelectedRange(NSRange(location: range.location + (flat as NSString).length, length: 0))
            }
        }

        func textView(_ textView: NSTextView, shouldChangeTextInRanges ranges: [NSValue], replacementStrings: [String]?)
            -> Bool
        {
            let lines = ranges.map { lineIndex(at: $0.rangeValue.location) }
            if renaming || textView.undoManager?.isUndoing == true || textView.undoManager?.isRedoing == true {
                changedLines.formUnion(lines)
                return true
            }
            guard let replacementStrings, ranges.allSatisfy({ paragraph(containing: $0.rangeValue) != nil }) else {
                NSSound.beep()
                return false
            }
            // Pasting comes this way: text with line breaks is inserted again with spaces.
            if replacementStrings.contains(where: { $0.contains(where: \.isNewline) }) {
                if ranges.count == 1 { insertFlattened(replacementStrings[0], in: ranges[0].rangeValue, of: textView) }
                else { NSSound.beep() }
                return false
            }
            changedLines.formUnion(lines)
            return true
        }

        private func paragraph(containing range: NSRange) -> Int? {
            guard case .body(let p) = lines[lineIndex(at: range.location)],
                NSMaxRange(range) <= NSMaxRange(bodyRange(ofParagraph: p))
            else { return nil }
            return p
        }

        func textDidChange(_ notification: Notification) {
            updateLineStarts()
            let changed = changedLines.compactMap { line -> Int? in
                if case .body(let p) = lines[line] { p } else { nil }
            }
            changedLines = []
            for p in changed { store(paragraph: p) }
        }

        private func store(paragraph p: Int) {
            guard let textView else { return }
            let text = (textView.string as NSString).substring(with: bodyRange(ofParagraph: p))
            document.setText(text, of: paragraphs[p])
            words[p] = document.transcript?.words(of: paragraphs[p]) ?? []
            wordRanges[p] = tokenRanges(ofParagraph: p)
            markUncertain(paragraph: p)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard ready, let textView else { return }
            // The body is all one style, so typing at the start of a paragraph does not take a label's style.
            textView.typingAttributes = Style.body
            editor.caretTime = time(at: textView.selectedRange().location)
            editor.caretMoved = true
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }



        // MARK: Links, clicks and renaming

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL else { return false }
            switch url.host() {
            case "time":
                if let start = Double(url.lastPathComponent) { editor.play(from: start) }
            case "speaker":
                if let speaker = Int(url.lastPathComponent) { rename(speaker, at: charIndex) }
            default:
                return false
            }
            return true
        }

        func play(at location: Int) {
            if let start = time(at: location) { editor.play(from: start) }
        }

        /// Renames the speaker of the paragraph with the caret.
        func renameSpeakerAtCaret() {
            guard let textView else { return }
            var line = lineIndex(at: textView.selectedRange().location)
            while line > 0, case .body = lines[line] { line -= 1 }
            if case .label(let speaker) = lines[line] { rename(speaker, at: lineStarts[line]) }
        }

        /// The name in the label on a line.
        private func nameRange(onLine line: Int) -> NSRange {
            var range = NSRange()
            textView?.textStorage?.attribute(
                .transcriptSpeaker, at: lineStarts[line], longestEffectiveRange: &range,
                in: NSRange(location: lineStarts[line], length: lineStarts[line + 1] - lineStarts[line]))
            return range
        }

        private func rename(_ speaker: Int, at location: Int) {
            guard let textView, let transcript = document.transcript else { return }
            let popover = NSPopover()
            popover.behavior = .transient
            let current = speaker < transcript.speakerNames.count ? transcript.speakerNames[speaker] : nil
            popover.contentViewController = NSHostingController(
                rootView: RenameField(placeholder: "Speaker \(speaker + 1)", name: current ?? "") {
                    [weak self, weak popover] name in
                    popover?.performClose(nil)
                    self?.setName(name, of: speaker)
                })
            let anchor = textView.rects(for: nameRange(onLine: lineIndex(at: location))).first ?? .zero
            popover.show(relativeTo: anchor, of: textView, preferredEdge: .maxY)
        }

        /// Renames a speaker in the document and in every label, as one change that can be undone.
        private func setName(_ name: String, of speaker: Int) {
            guard let textView, let storage = textView.textStorage, let transcript = document.transcript else { return }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            var names = transcript.speakerNames
            while names.count <= speaker { names.append(nil) }
            names[speaker] = trimmed.isEmpty ? nil : trimmed
            guard names != transcript.speakerNames else { return }
            let display = names[speaker] ?? "Speaker \(speaker + 1)"
            undoManager?.beginUndoGrouping()
            document.setSpeakerNames(names, undoManager: undoManager)
            renaming = true
            // From the end, so the earlier labels' positions stay valid.
            for line in lines.indices.reversed() where lines[line] == .label(speaker: speaker) {
                let range = nameRange(onLine: line)
                let style = line == 0 ? Style.firstLabelParagraph : Style.labelParagraph
                guard textView.shouldChangeText(in: range, replacementString: display) else { continue }
                storage.replaceCharacters(
                    in: range, with: NSAttributedString(string: display, attributes: Style.name(speaker, style)))
                textView.didChangeText()
            }
            renaming = false
            undoManager?.setActionName("Rename Speaker")
            undoManager?.endUndoGrouping()
        }

        // MARK: Playhead

        func showPlayhead(at time: TimeInterval?, following: Bool) {
            guard ready, let textView else { return }
            guard let time, !paragraphs.isEmpty else {
                playhead = nil
                textView.playhead = nil
                return
            }
            let p = paragraphStarts.lastIndex { $0 <= time } ?? 0
            guard !words[p].isEmpty, !wordRanges[p].isEmpty else { return }
            let w = min(words[p].lastIndex { $0.start <= time } ?? 0, wordRanges[p].count - 1)
            let range = NSRange(
                location: lineStarts[bodyLine[p]] + wordRanges[p][w].location, length: wordRanges[p][w].length)
            let jumped = editor.jumps != seenJumps
            seenJumps = editor.jumps
            guard range != playhead || jumped else { return }
            let wasVisible = textView.playhead.flatMap { textView.rects(for: $0).first }
                .map { textView.visibleRect.intersects($0) } ?? true
            playhead = range
            textView.playhead = range
            // Follow the playhead while it is in view; once the user scrolls away, stop following until a jump.
            if let rect = textView.rects(for: range).first, !textView.visibleRect.contains(rect),
                jumped || (following && wasVisible)
            {
                let visible = textView.visibleRect
                textView.scroll(NSPoint(x: visible.minX, y: max(0, rect.minY - visible.height / 3)))
            }
        }

        private func textRange(_ range: NSRange) -> NSTextRange? {
            guard let content = textView?.textLayoutManager?.textContentManager,
                let start = content.location(content.documentRange.location, offsetBy: range.location),
                let end = content.location(start, offsetBy: range.length)
            else { return nil }
            return NSTextRange(location: start, end: end)
        }


        // MARK: Uncertain words

        func setShowsUncertain(_ shows: Bool) {
            guard shows != showsUncertain else { return }
            showsUncertain = shows
            markUncertainWords()
        }

        /// A dotted underline under uncertain words. It is an attribute of the text, set around the text view's own
        /// changes: it does not register undo, and copying writes plain text without it. (TextKit 2 does not draw
        /// underlines given as rendering attributes.)
        private func markUncertainWords() {
            guard let storage = textView?.textStorage else { return }
            storage.beginEditing()
            for p in paragraphs.indices { markUncertain(paragraph: p) }
            storage.endEditing()
        }

        private func markUncertain(paragraph p: Int) {
            guard let storage = textView?.textStorage else { return }
            let body = bodyRange(ofParagraph: p)
            storage.removeAttribute(.underlineStyle, range: body)
            storage.removeAttribute(.underlineColor, range: body)
            guard showsUncertain else { return }
            for (w, word) in words[p].enumerated() where word.confidence < uncertainBelow && w < wordRanges[p].count {
                let r = wordRanges[p][w]
                storage.addAttributes(Style.uncertain, range: NSRange(location: body.location + r.location, length: r.length))
            }
        }
    }
}

extension NSAttributedString.Key {
    /// The speaker number on the name in a label.
    static let transcriptSpeaker = NSAttributedString.Key("TranscriptSpeaker")
}

@MainActor
enum Style {
    static let speakerColors: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPurple, .systemTeal, .systemPink]
    static let bodyFont = NSFont.preferredFont(forTextStyle: .body)
    static let labelFont = NSFont.preferredFont(forTextStyle: .subheadline)
    static let nameFont =
        NSFont(descriptor: labelFont.fontDescriptor.withSymbolicTraits(.bold), size: labelFont.pointSize) ?? labelFont
    static let time = NSFont.monospacedDigitSystemFont(ofSize: labelFont.pointSize, weight: .regular)

    static let labelParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = 22
        style.paragraphSpacing = 4
        return style
    }()
    static let firstLabelParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 4
        return style
    }()
    static let bodyParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.25
        style.paragraphSpacing = 10
        return style
    }()
    static let body: [NSAttributedString.Key: Any] = [
        .font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: bodyParagraph,
    ]
    static let uncertain: [NSAttributedString.Key: Any] = [
        .underlineStyle: NSUnderlineStyle.single.union(.patternDot).rawValue, .underlineColor: NSColor.systemOrange,
    ]

    static func name(_ speaker: Int, _ style: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
        [
            .font: nameFont, .foregroundColor: speakerColors[speaker % speakerColors.count], .paragraphStyle: style,
            .link: URL(string: "transcribe://speaker/\(speaker)")!, .transcriptSpeaker: speaker,
        ]
    }

    static func clock(_ seconds: TimeInterval, duration: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    nonisolated static func isSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0xA0
    }
}

/// The popover field for a speaker's name. Return saves it; an empty name goes back to "Speaker N".
struct RenameField: View {
    let placeholder: String
    @State var name: String
    let commit: (String) -> Void

    init(placeholder: String, name: String, commit: @escaping (String) -> Void) {
        self.placeholder = placeholder
        _name = State(initialValue: name)
        self.commit = commit
    }

    var body: some View {
        TextField(placeholder, text: $name)
            .textFieldStyle(.roundedBorder)
            .frame(width: 220)
            .onSubmit { commit(name) }
            .padding(12)
    }
}

/// A text view that keeps its text in a centered column of a readable width, draws the playhead as a highlighter
/// stroke behind the current word, and plays from a word on Option-click.
final class ReadableTextView: NSTextView {
    static let column: CGFloat = 680
    var optionClick: ((Int) -> Void)?
    /// The word being played. Its place is found when drawing, so it follows layout changes such as a resize.
    var playhead: NSRange? {
        didSet { if playhead != oldValue { setNeedsDisplay(visibleRect) } }
    }

    /// Where a range of the text is, in the view's coordinates.
    func rects(for range: NSRange) -> [NSRect] {
        guard let layoutManager = textLayoutManager, let content = layoutManager.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length),
            let textRange = NSTextRange(location: start, end: end)
        else { return [] }
        layoutManager.ensureLayout(for: textRange)
        var rects: [NSRect] = []
        layoutManager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, _, _ in
            rects.append(frame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y))
            return true
        }
        return rects
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let inset = NSSize(width: max(24, (newSize.width - Self.column) / 2), height: 28)
        if textContainerInset != inset { textContainerInset = inset }
    }

    /// Takes the keyboard focus when the transcript appears, so typing, Select All and Find work without a click.
    /// Spelling and grammar checking start off here, because the window applies the app's settings: speech is not
    /// written language, and the marks would cover the page. The Edit menu can turn them on.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        window?.makeFirstResponder(self)
    }

    /// Pasted and dropped text arrives as plain text in the paragraph's style.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// Copied text leaves as plain text, without the labels' links and colors or the underlines.
    override func copy(_ sender: Any?) {
        let text = selectedRanges.map { (string as NSString).substring(with: $0.rangeValue) }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        copy(sender)
        delete(sender)
    }

    override func mouseDown(with event: NSEvent) {
        guard event.modifierFlags.contains(.option), let optionClick else { return super.mouseDown(with: event) }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        setSelectedRange(NSRange(location: index, length: 0))
        optionClick(index)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let playhead else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.3).setFill()
        for word in rects(for: playhead) where word.intersects(rect) {
            // A marker stroke: a little wider than the word, its ends slanted.
            let r = word.insetBy(dx: -3, dy: 1)
            let stroke = NSBezierPath()
            stroke.move(to: NSPoint(x: r.minX + 2, y: r.minY))
            stroke.line(to: NSPoint(x: r.maxX + 1, y: r.minY + 1))
            stroke.line(to: NSPoint(x: r.maxX - 1, y: r.maxY))
            stroke.line(to: NSPoint(x: r.minX, y: r.maxY - 1))
            stroke.close()
            stroke.fill()
        }
    }
}
