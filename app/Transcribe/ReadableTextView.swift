import AppKit
import SwiftUI
import TranscribeKit

extension NSAttributedString.Key {
    /// A laughter tag's `LaughTag`, on its characters and the space that separates it.
    static let laugh = NSAttributedString.Key("TranscribeLaugh")
}

/// The laugh a tag in the text stands for. The text keeps it, so typing, undo and redo carry it with the tag; each
/// tag has its own, so two tags side by side stay two.
final class LaughTag: NSObject {
    let laugh: Transcript.Laugh

    init(_ laugh: Transcript.Laugh) {
        self.laugh = laugh
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let run: () -> Void

    init(title: String, action run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func runAction() { run() }
}

/// A button's title with the key that presses it, dimmed after it: "Keep ↩".
struct KeyLabel: View {
    let title: LocalizedStringKey
    let key: String

    init(_ title: LocalizedStringKey, key: String) {
        self.title = title
        self.key = key
    }

    var body: some View {
        HStack(spacing: Space.xs) {
            Text(title)
            Text(key).opacity(0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
    }
}

@MainActor
enum Style {
    static let bodyFont = NSFont.systemFont(ofSize: 16)
    static let nameFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    /// The space under each line, where the marks go: lines 26 pt apart.
    static let lineGap = 26 - bodyFont.ascender + bodyFont.descender

    /// A paragraph's attributes: lines 26 pt apart, with the space under each line where the marks go; 6 pt between
    /// paragraphs of one turn and 22 pt before a new turn; indented past the margin.
    static func body(turnStart: Bool, indent: CGFloat) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineGap
        style.paragraphSpacingBefore = turnStart ? 22 : 6
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        return [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
    }

    /// Whole seconds, cut off as players show them, with hours when the recording has them, so all its times have one
    /// form.
    nonisolated static func clock(_ seconds: TimeInterval, duration: TimeInterval) -> String {
        Duration.seconds(Int(seconds)).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    /// A dictionary term from selected text: its words without punctuation around them.
    static func term(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    nonisolated static func isSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0xA0
    }
}

/// A text view that keeps its text in a centered column of a readable width with a margin for the speakers, and
/// draws the margin, the marks under words and the playhead behind the current word.
final class ReadableTextView: NSTextView {
    static let column: CGFloat = 600
    weak var coordinator: TranscriptView.Coordinator?
    /// The margin's width, for the speakers' names and the paragraphs' times: the same in every interview, so the
    /// text's edge stays put. The default names, such as „Befragte Person 12“, fit; a longer name ends in "…".
    static let gutter: CGFloat = 148
    var gutter: CGFloat { Self.gutter }
    /// The word being played. Its place is found when drawing, so it follows layout changes such as a resize.
    var playhead: NSRange? {
        didSet { if playhead != oldValue { setNeedsDisplay(visibleRect) } }
    }
    var playingParagraph: Int? {
        didSet { if playingParagraph != oldValue { setNeedsDisplay(visibleRect) } }
    }
    var isPlaying = false {
        didSet {
            if isPlaying != oldValue { setNeedsDisplay(visibleRect) }
            if isPlaying { leftOff = nil }
        }
    }
    /// The words where the user left off, where the caret was put back as the interview opened: a short pencil stroke
    /// in the margin finds their line until the user moves on.
    var leftOff: NSRange? {
        didSet { if leftOff != oldValue { setNeedsDisplay(visibleRect) } }
    }
    /// The text the project search found, in the system's find highlight while its result is chosen; the text stays
    /// black on it, as the highlight is light in both appearances.
    var found: NSRange? {
        didSet {
            guard found != oldValue, let layoutManager = textLayoutManager else { return }
            layoutManager.removeRenderingAttribute(.backgroundColor, for: layoutManager.documentRange)
            layoutManager.removeRenderingAttribute(.foregroundColor, for: layoutManager.documentRange)
            foundRange = nil
            if let found, let content = layoutManager.textContentManager,
                let start = content.location(content.documentRange.location, offsetBy: found.location),
                let end = content.location(start, offsetBy: found.length) {
                foundRange = NSTextRange(location: start, end: end)
            }
            // TextKit drops rendering attributes when it lays a fragment out again, as on a resize: they go back then.
            layoutManager.renderingAttributesValidator = { [weak self] layoutManager, fragment in
                guard let range = self?.foundRange?.intersection(fragment.rangeInElement) else { return }
                Self.highlight(range, in: layoutManager)
            }
            if let foundRange { Self.highlight(foundRange, in: layoutManager) }
            setNeedsDisplay(visibleRect)
        }
    }
    private var foundRange: NSTextRange?

    private static func highlight(_ range: NSTextRange, in layoutManager: NSTextLayoutManager) {
        layoutManager.addRenderingAttribute(.backgroundColor, value: NSColor.findHighlightColor, for: range)
        layoutManager.addRenderingAttribute(.foregroundColor, value: NSColor.black, for: range)
    }
    /// The paragraph under the pointer, whose time in the margin gets a play button.
    private var hovered: Int? {
        didSet { if hovered != oldValue { setNeedsDisplay(visibleRect) } }
    }
    /// The reader's place while the width changes; scrolling drops it.
    var widthPlace: (word: Int, offset: CGFloat)?
    /// Whether the text was wrapped again since the place was last put back.
    private var placeWaits = false
    private var widthChanges = 0
    /// The names and times drawn last, for clicks on them.
    private(set) var gutterTargets: [(rect: NSRect, paragraph: Int, isName: Bool)] = []

    /// Where a range of the text is, in the view's coordinates.
    func rects(for range: NSRange) -> [NSRect] {
        segments(for: range).map(\.rect)
    }

    /// Lays out the text from the start to the end of a range. TextKit lays out a long text as it scrolls into view
    /// and estimates where the rest is; the text below a correction moves once the text above it is laid out.
    func layOut(through range: NSRange) {
        guard let layoutManager = textLayoutManager, let content = layoutManager.textContentManager,
            let end = content.location(content.documentRange.location, offsetBy: NSMaxRange(range)),
            let textRange = NSTextRange(location: content.documentRange.location, end: end)
        else { return }
        layoutManager.ensureLayout(for: textRange)
    }

    /// Where a range of the text is, line by line, with each line's baseline.
    func segments(for range: NSRange) -> [(rect: NSRect, baseline: CGFloat)] {
        guard let layoutManager = textLayoutManager, let content = layoutManager.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: range.location),
            let end = content.location(start, offsetBy: range.length),
            let textRange = NSTextRange(location: start, end: end)
        else { return [] }
        layoutManager.ensureLayout(for: textRange)
        var segments: [(NSRect, CGFloat)] = []
        layoutManager.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, baseline, _ in
            let rect = frame.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
            segments.append((rect, rect.minY + baseline))
            return true
        }
        return segments.map { (rect: $0.0, baseline: $0.1) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        // Another width wraps the lines again, and TextKit only estimates where text it has not laid out goes, so the
        // reader's place is put back in the same pass, and once more when the width has settled, as the layout of the
        // text above can still move it until then. Opening the inspector passes the view through several widths,
        // some without height, so the place is the one before the first of them, put back at the first size that
        // shows text.
        let resized = newSize.width != frame.width
        if resized, widthPlace == nil { widthPlace = coordinator?.topPlace() }
        layoutColumn(width: newSize.width)
        super.setFrameSize(newSize)
        if resized {
            placeWaits = true
            widthChanges += 1
            let change = widthChanges
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, change == self.widthChanges else { return }
                self.coordinator?.restore(self.widthPlace, settled: true)
                self.widthPlace = nil
            }
        }
        guard placeWaits, !visibleRect.isEmpty else { return }
        placeWaits = false
        coordinator?.restore(widthPlace)
    }

    /// Centers the column of margin and text; the paragraphs' indent keeps the text out of the margin.
    private func layoutColumn(width: CGFloat) {
        let inset = NSSize(width: max(20, (width - Self.column - gutter) / 2), height: Space.page)
        if textContainerInset != inset { textContainerInset = inset }
    }

    /// Takes the keyboard focus when the transcript appears, so typing, Select All and Find work without a click, but
    /// not when it appears to show a place found in the project search, whose list keeps it.
    /// Spelling and grammar checking start off here, because the window applies the app's settings: speech is not
    /// written language, and the marks would cover the page.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        if coordinator?.editor.reveal?.focuses != false, coordinator?.editor.focusesTitle != true { window?.makeFirstResponder(self) }
    }

    /// Pasted and dropped text arrives as plain text in the paragraph's style.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    /// Copied text leaves as plain text.
    override func copy(_ sender: Any?) {
        let text = selectedRanges.map { (string as NSString).substring(with: $0.rangeValue) }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        copy(sender)
        delete(sender)
    }

    /// A match found right after a resize stays in view.
    override func performTextFinderAction(_ sender: Any?) {
        widthPlace = nil
        super.performTextFinderAction(sender)
    }

    // MARK: Mouse and keys

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.userInfo?["tips"] != nil { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self,
            userInfo: ["tips": true]))
    }

    override func scrollWheel(with event: NSEvent) {
        coordinator?.userScrolled()
        super.scrollWheel(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hovered = nil
    }

    /// Finds the paragraph under a pointer that stays put while the text scrolls under it.
    func updateHover() {
        guard let window else { return }
        hover(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func hover(at point: NSPoint) {
        guard let coordinator, coordinator.editor.player != nil, visibleRect.contains(point) else {
            hovered = nil
            return
        }
        hovered = coordinator.paragraph(atY: point.y)
    }

    /// What the words or the margin under the pointer are, as a tooltip.
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        hover(at: point)
        var tip: String?
        if let target = gutterTargets.first(where: { $0.rect.insetBy(dx: -4, dy: -3).contains(point) }), let coordinator {
            let p = target.paragraph
            tip = target.isName ? String(localized: "Rename Speaker")
                : isPlaying && playingParagraph == p ? String(localized: "Pause")
                : String(localized: "Play \(coordinator.clock(coordinator.paragraphStarts[p]))–\(coordinator.clock(coordinator.paragraphEnd(p)))")
        } else if let coordinator, let (p, mark) = coordinator.mark(at: characterIndexForInsertion(at: point)),
            let range = coordinator.range(ofTokens: mark.tokens, inParagraph: p),
            rects(for: range).contains(where: { $0.insetBy(dx: 0, dy: -3).contains(point) })
        {
            switch mark.kind {
            case .suggestion(let m):
                let match = coordinator.transcript.matches[m]
                tip = match.source == .name
                    ? String(localized: "Name: \(match.text)")
                    : String(localized: "Dictionary: \(match.text)")
            case .correction(let original, let term):
                let what = original.isEmpty ? String(localized: "Added") : String(localized: "Was: \(original)")
                // Each on a line of its own.
                tip = term != nil ? what + "\n" + String(localized: "From the dictionary") : what
            case .smoothed(let c):
                tip = String(localized: "Smoothed") + "\n"
                    + String(localized: "Was: \(coordinator.transcript.smoothing(c).before)")
            }
        }
        if toolTip != tip { toolTip = tip }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let target = gutterTargets.first(where: { $0.rect.insetBy(dx: -4, dy: -3).contains(point) }),
            let coordinator
        {
            if target.isName {
                coordinator.rename(coordinator.paragraphs[target.paragraph].speaker, at: target.rect)
            } else if isPlaying && playingParagraph == target.paragraph {
                coordinator.editor.playPause()
            } else {
                coordinator.playParagraph(target.paragraph)
            }
            return
        }
        if event.modifierFlags.contains(.option), let coordinator {
            let index = characterIndexForInsertion(at: point)
            setSelectedRange(NSRange(location: index, length: 0))
            coordinator.play(at: index)
            return
        }
        super.mouseDown(with: event)
        // A click on a word to check opens its popover.
        guard event.clickCount == 1, selectedRange().length == 0, let coordinator, !coordinator.showsOriginal,
            let (p, mark) = coordinator.mark(at: characterIndexForInsertion(at: point)),
            mark.needsCheck, rects(for: coordinator.range(ofTokens: mark.tokens, inParagraph: p) ?? NSRange())
                .contains(where: { $0.contains(point) })
        else { return }
        coordinator.showCheck(paragraph: p, mark: mark, animated: true)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let coordinator else { return super.menu(for: event) }
        let point = convert(event.locationInWindow, from: nil)
        if !coordinator.showsOriginal, let tag = coordinator.tag(under: point) {
            setSelectedRange(tag.range)
            return coordinator.menu(forTag: tag.range, laugh: tag.laugh)
        }
        let index = characterIndexForInsertion(at: point)
        if selectedRange().length == 0 || !NSLocationInRange(index, selectedRange()) {
            setSelectedRange(NSRange(location: index, length: 0))
        }
        return coordinator.menu(at: index)
    }

    override func keyDown(with event: NSEvent) {
        if coordinator?.handleCheckKey(event) == true { return }
        super.keyDown(with: event)
    }

    /// Escape plays or pauses: it has nothing else to do in the text, and it is the key transcription tools use.
    override func cancelOperation(_ sender: Any?) {
        if coordinator?.checking != nil {
            coordinator?.closeCheck()
        } else {
            coordinator?.editor.playPause()
        }
    }

    // MARK: Drawing

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let coordinator else { return }
        let visible = coordinator.paragraphs(in: rect.union(visibleRect))
        if let playhead {
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            for (word, baseline) in segments(for: playhead) where word.intersects(rect) {
                let pill = NSRect(
                    x: word.minX - 2, y: baseline - Style.bodyFont.ascender - 1, width: word.width + 4,
                    height: Style.bodyFont.ascender - Style.bodyFont.descender + 3)
                NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4).fill()
            }
        }
        for p in visible { drawMarks(ofParagraph: p, coordinator: coordinator, in: rect) }
        drawMargin(visible, coordinator: coordinator)
        drawLeftOff()
    }

    /// Where the user left off: a short graphite stroke between the turn's stroke and the text, at the middle of the
    /// line's lowercase letters, free of the name, the time and its play button.
    private func drawLeftOff() {
        guard let leftOff, let line = segments(for: leftOff).first else { return }
        let x = textContainerOrigin.x + gutter, y = line.baseline - Style.bodyFont.xHeight / 2
        let stroke = NSBezierPath()
        stroke.move(to: NSPoint(x: x - 7, y: y + 0.4))
        stroke.line(to: NSPoint(x: x + 1, y: y - 0.4))
        stroke.lineWidth = 1.5
        stroke.lineCapStyle = .round
        NSColor.secondaryLabelColor.setStroke()
        stroke.stroke()
    }

    /// Dotted underlines under suggestions. Corrections and smoothing changes ask for nothing, so the page leaves them
    /// unmarked; Review lists them.
    private func drawMarks(ofParagraph p: Int, coordinator: TranscriptView.Coordinator, in rect: NSRect) {
        for mark in coordinator.marks[p] where mark.needsCheck {
            guard let range = coordinator.range(ofTokens: mark.tokens, inParagraph: p) else { continue }
            for (word, baseline) in segments(for: range) where word.intersects(rect.insetBy(dx: 0, dy: -8)) {
                let y = baseline + 3.5
                let path = NSBezierPath()
                switch mark.kind {
                case .suggestion:
                    path.move(to: NSPoint(x: word.minX, y: y + 0.5))
                    path.line(to: NSPoint(x: word.maxX, y: y + 0.3))
                    path.lineWidth = 1.5
                    path.setLineDash([2, 2.5], count: 2, phase: 0)
                case .correction, .smoothed:
                    continue
                }
                Palette.ink(mark.kind).setStroke()
                path.lineCapStyle = .round
                path.stroke()
            }
        }
    }

    /// The speakers' names at the start of their turns, each paragraph's time, and a pencil stroke down each turn.
    private func drawMargin(_ visible: Range<Int>, coordinator: TranscriptView.Coordinator) {
        let right = textContainerOrigin.x + gutter - 24
        let turnStart = coordinator.isTurnStart
        var targets: [(NSRect, Int, Bool)] = []
        var drawnTurns = Set<Int>()
        let playingTurn = playingParagraph.map { coordinator.turn(of: $0) }
        for p in visible {
            guard let lines = coordinator.lines(ofParagraph: p) else { continue }
            var y = lines.baseline
            if turnStart[p] {
                let name = NSAttributedString(
                    string: coordinator.transcript.speakerName(coordinator.paragraphs[p].speaker),
                    attributes: [.font: Style.nameFont, .foregroundColor: coordinator.speakerColor(of: p)])
                let size = name.size()
                let origin = NSPoint(x: right - min(size.width, gutter - 28), y: y - Style.nameFont.ascender)
                let box = NSRect(origin: origin, size: NSSize(width: min(size.width, gutter - 28), height: size.height))
                name.draw(with: box, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                targets.append((box, p, true))
                y += 17
            }
            let time = NSAttributedString(
                string: coordinator.clock(coordinator.paragraphStarts[p]),
                attributes: [.font: Style.timeFont, .foregroundColor: NSColor.secondaryLabelColor])
            let size = time.size()
            let box = NSRect(x: right - size.width, y: y - Style.timeFont.ascender, width: size.width, height: size.height)
            time.draw(at: box.origin)
            // Under the pointer, a button before the time plays the paragraph, or pauses it while it plays.
            let button = NSRect(x: box.minX - 15, y: box.midY - 5, width: 10, height: 10)
            if p == hovered, let symbol = NSImage(
                systemSymbolName: isPlaying && playingParagraph == p ? "pause.fill" : "play.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold).applying(.init(paletteColors: [.secondaryLabelColor])))
            {
                let glyph = NSRect(
                    x: button.midX - symbol.size.width / 2, y: button.midY - symbol.size.height / 2,
                    width: symbol.size.width, height: symbol.size.height)
                symbol.draw(in: glyph, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            targets.append((box.union(button), p, false))

            let turn = coordinator.turn(of: p)
            guard !drawnTurns.contains(turn.lowerBound),
                let top = coordinator.lines(ofParagraph: turn.lowerBound)?.top,
                let bottom = coordinator.lines(ofParagraph: turn.upperBound)?.bottom
            else { continue }
            drawnTurns.insert(turn.lowerBound)
            let x = textContainerOrigin.x + gutter - 12
            let stroke = NSBezierPath()
            let end = max(bottom - Style.lineGap - 3, top + 21)
            var yy = top + 3
            stroke.move(to: NSPoint(x: x + 0.7 * Sketch.drift(yy * 1.7, seed: 3 + turn.lowerBound), y: yy))
            while yy < end {
                yy = min(yy + 6, end)
                stroke.line(to: NSPoint(x: x + 0.7 * Sketch.drift(yy * 1.7, seed: 3 + turn.lowerBound), y: yy))
            }
            stroke.lineWidth = 2
            stroke.lineCapStyle = .round
            stroke.lineJoinStyle = .round
            coordinator.speakerColor(of: p).withAlphaComponent(playingTurn == turn ? 1 : 0.6).setStroke()
            stroke.stroke()
        }
        gutterTargets = targets.map { (rect: $0.0, paragraph: $0.1, isName: $0.2) }
    }
}

/// What can be done with a marked word: shown under it when stepping through the marks or clicking a suggestion.
struct CheckPopover: View {
    let mark: Mark
    let transcript: Transcript
    let text: String
    let perform: (TranscriptView.Coordinator.CheckAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            switch mark.kind {
            case .suggestion(let m):
                let match = transcript.matches[m]
                Group {
                    if match.source == .name {
                        Text("Name used elsewhere in this interview")
                    } else if match.clear {
                        Text("Clear match from the dictionary")
                    } else {
                        Text("Likely match from the dictionary")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                Text("\(Text(text).strikethrough().foregroundStyle(.secondary))  →  \(Text(match.text).bold())")
                    .font(.body)
                HStack {
                    Button { perform(.play) } label: { KeyLabel("Play", key: "⌘↩") }
                    Button { perform(.accept) } label: { KeyLabel("Accept", key: "⇥") }
                    Button { perform(.dismiss) } label: { KeyLabel("Dismiss", key: "↩") }
                        .buttonStyle(.borderedProminent)
                }
            case .correction(let original, let term):
                (term != nil ? Text("Corrected from the dictionary") : Text("Corrected"))
                    .font(.caption).foregroundStyle(.secondary)
                original.isEmpty ? Text("Added words") : Text("Was: \(original)")
                HStack {
                    Button("Play") { perform(.play) }
                    Button("Revert") { perform(.revert) }
                }
            case .smoothed(let c):
                let change = transcript.smoothing(c)
                (change.kind == .omission ? Text("Left out by smoothing") : Text("Smoothed"))
                    .font(.caption).foregroundStyle(.secondary)
                Text("Was: \(change.before)")
                HStack {
                    Button("Play") { perform(.play) }
                    Button("Revert") { perform(.revert) }
                }
            }
        }
        .controlSize(.small)
        .padding(Space.m)
        .frame(minWidth: 180, alignment: .leading)
    }
}

/// The popover for a speaker's name, colour and role. A colour and the role take effect as they are picked; the name
/// on Return, which closes the popover, and when it closes. An empty name goes back to the default.
struct RenameSpeaker: View {
    let speaker: Int
    /// The transcript with the role picked here, for the default name.
    @State private var transcript: Transcript
    @State private var name: String
    @State private var color: Int
    @State private var interviewer: Bool
    let change: (_ name: String?, _ color: Int?, _ interviewer: Bool?) -> Void
    let close: () -> Void

    init(
        transcript: Transcript, speaker: Int, change: @escaping (_ name: String?, _ color: Int?, _ interviewer: Bool?) -> Void,
        close: @escaping () -> Void
    ) {
        self.speaker = speaker
        _transcript = State(initialValue: transcript)
        _name = State(initialValue: transcript.speakerName(speaker))
        _color = State(initialValue: transcript.colorIndex(of: speaker))
        _interviewer = State(initialValue: speaker < transcript.roles.count && transcript.roles[speaker] == .interviewer)
        self.change = change
        self.close = close
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.row) {
            TextField(transcript.label(of: speaker), text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .focusedValue(\.textField, true)
                .onSubmit {
                    rename()
                    close()
                }
            HStack(spacing: Space.s) {
                ForEach(Palette.speakers.indices, id: \.self) { index in
                    Button {
                        color = index
                        change(nil, index, nil)
                    } label: {
                        Circle()
                            .fill(Color(nsColor: Palette.speakers[index]))
                            .frame(width: 18, height: 18)
                            .padding(Space.xxs)
                            .overlay(Circle().strokeBorder(Color(nsColor: Palette.speakers[index]), lineWidth: color == index ? 1.5 : 0))
                    }
                    .buttonStyle(.plain)
                    .help(Palette.speakerColorNames[index])
                    .accessibilityLabel(Palette.speakerColorNames[index])
                    .accessibilityAddTraits(color == index ? .isSelected : [])
                }
            }
            // The others with a share of the words become participants; without an interviewer, nobody has a role.
            Toggle("Interviewer", isOn: $interviewer)
                .onChange(of: interviewer) { _, interviewer in
                    let shown = transcript.speakerName(speaker)
                    change(nil, nil, interviewer)
                    transcript.roles = interviewer ? transcript.roles(interviewer: speaker) : []
                    // A default name follows the role.
                    if name == shown { name = transcript.speakerName(speaker) }
                }
        }
        .padding(Space.m)
        .onDisappear { rename() }
    }

    /// Changes the name if the user changed it, so a default name is not kept as the speaker's own.
    private func rename() {
        if name != transcript.speakerName(speaker) { change(name, nil, nil) }
    }
}
