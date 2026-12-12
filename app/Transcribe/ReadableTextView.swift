import AppKit
import SwiftUI
import TranscribeKit

extension NSAttributedString.Key {
    static let laugh = NSAttributedString.Key("TranscribeLaugh")
}

final class LaughTag: NSObject {
    let laugh: Transcript.Laugh

    init(_ laugh: Transcript.Laugh) {
        self.laugh = laugh
    }
}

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
    static let lineGap = 26 - bodyFont.ascender + bodyFont.descender

    static func body(turnStart: Bool, indent: CGFloat) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineGap
        style.paragraphSpacingBefore = turnStart ? 22 : 6
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        return [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
    }

    nonisolated static func clock(_ seconds: TimeInterval, duration: TimeInterval) -> String {
        Duration.seconds(Int(seconds)).formatted(.time(pattern: duration >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    static func term(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace)
            .map { $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)) }
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    nonisolated static func isSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0xA0
    }
}

final class ReadableTextView: NSTextView {
    static let column: CGFloat = 600
    weak var coordinator: TranscriptView.Coordinator?
    static let gutter: CGFloat = 148
    var gutter: CGFloat { Self.gutter }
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
    var leftOff: NSRange? {
        didSet { if leftOff != oldValue { setNeedsDisplay(visibleRect) } }
    }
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
    private var hovered: Int? {
        didSet { if hovered != oldValue { setNeedsDisplay(visibleRect) } }
    }
    var widthPlace: (word: Int, offset: CGFloat)?
    private var placeWaits = false
    private var widthChanges = 0
    private(set) var gutterTargets: [(rect: NSRect, paragraph: Int, isName: Bool)] = []

    func rects(for range: NSRange) -> [NSRect] {
        if range.length == 0, let window {
            let caret = firstRect(forCharacterRange: range, actualRange: nil)
            return [convert(window.convertFromScreen(caret), from: nil).insetBy(dx: -1, dy: 0)]
        }
        return segments(for: range).map(\.rect)
    }

    func layOut(through range: NSRange) {
        guard let layoutManager = textLayoutManager, let content = layoutManager.textContentManager,
            let end = content.location(content.documentRange.location, offsetBy: NSMaxRange(range)),
            let textRange = NSTextRange(location: content.documentRange.location, end: end)
        else { return }
        layoutManager.ensureLayout(for: textRange)
    }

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

    private func layoutColumn(width: CGFloat) {
        let inset = NSSize(width: max(20, (width - Self.column - gutter) / 2), height: Space.page)
        if textContainerInset != inset { textContainerInset = inset }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        if coordinator?.editor.reveal?.focuses != false, coordinator?.editor.focusesTitle != true { window?.makeFirstResponder(self) }
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func copy(_ sender: Any?) {
        let text = selectedRanges.map { (string as NSString).substring(with: $0.rangeValue) }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        copy(sender)
        delete(sender)
    }

    override func performTextFinderAction(_ sender: Any?) {
        widthPlace = nil
        super.performTextFinderAction(sender)
    }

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

    override func cancelOperation(_ sender: Any?) {
        if coordinator?.checking != nil {
            coordinator?.closeCheck()
        } else {
            coordinator?.editor.playPause()
        }
    }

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
                if mark.tokens.isEmpty {
                    Text("Deleted").font(.caption).foregroundStyle(.secondary)
                    Text(original).lineLimit(5)
                } else {
                    (term != nil ? Text("Corrected from the dictionary") : Text("Corrected"))
                        .font(.caption).foregroundStyle(.secondary)
                    original.isEmpty ? Text("Added words") : Text("Was: \(original)")
                }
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

struct RenameSpeaker: View {
    let speaker: Int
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
            Toggle("Interviewer", isOn: $interviewer)
                .onChange(of: interviewer) { _, interviewer in
                    let shown = transcript.speakerName(speaker)
                    change(nil, nil, interviewer)
                    transcript.roles = interviewer ? transcript.roles(interviewer: speaker) : []
                    if name == shown { name = transcript.speakerName(speaker) }
                }
        }
        .padding(Space.m)
        .onDisappear { rename() }
    }

    private func rename() {
        if name != transcript.speakerName(speaker) { change(name, nil, nil) }
    }
}
