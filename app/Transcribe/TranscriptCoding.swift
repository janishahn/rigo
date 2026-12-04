import AppKit
import SwiftUI
import TranscribeKit

/// The coding margin's geometry, right of the text (DESIGN.md, The coding margin).
enum CodingGeometry {
    /// From the end of the text's lines to the first lane.
    static let gap: CGFloat = 16
    /// From one lane to the next, and how many there are; the passages beyond show as "+N more".
    static let lane: CGFloat = 7
    static let lanes = 4
    /// A bracket's pencil line, and how far its ends reach towards the names.
    static let stroke: CGFloat = 1.5
    static let tick: CGFloat = 4
    /// How far the upright wobbles, and how often it turns.
    static let wobble: CGFloat = 0.4
    static let wobbleStep: CGFloat = 6
    /// How far beside a bracket the pointer still points at it.
    static let reach: CGFloat = 3
    /// From the last lane in use to the names, and between names stacked under each other.
    static let nameGap: CGFloat = 6
    static let stackGap: CGFloat = 3
    /// The names take what room the window has up to the most; with less than the least, they go.
    static let nameWidth: ClosedRange<CGFloat> = 100...150
    /// The margin with the brackets alone, and with their names at the most.
    static let bracketsOnly = gap + CGFloat(lanes) * lane
    static let withNames = bracketsOnly + nameGap + nameWidth.upperBound
}

extension TranscriptView.Coordinator: NSPopoverDelegate {
    /// A passage as the margin shows it: its first and last token as the text reads.
    struct ShownPassage {
        let passage: Transcript.Passage
        let first: (paragraph: Int, token: Int)
        let last: (paragraph: Int, token: Int)
    }

    /// Where the passages read, for drawing the margin: rebuilt when the text or the passages change.
    struct MarginCache {
        /// The passages that have words in the text, in order of where they start.
        var passages: [ShownPassage] = []
        /// The passages in groups that share no paragraph with each other, and each group's paragraphs.
        var groups: [Range<Int>] = []
        var groupParagraphs: [ClosedRange<Int>] = []
        /// Where each paragraph's lines start in it, as laid out now; and each group's lanes, worked out from them.
        var lineStarts: [Int: [Int]] = [:]
        var lanes: [Int: [Int?]] = [:]
    }

    /// A bracket to draw, between its first and last line's baselines.
    struct MarginBracket {
        let passage: Transcript.Passage
        let lane: Int
        let top: CGFloat
        let bottom: CGFloat
    }

    /// A name to draw at a baseline, after the lanes its group uses: a passage's codes and note, or "+N more" for the
    /// passages that have no lane.
    struct MarginLabel {
        let passage: Transcript.Passage?
        let overflow: [Transcript.Passage]
        let lanes: Int
        let baseline: CGFloat
        /// Where it comes among the names, for names on one line.
        let order: Int
    }

    // MARK: Where passages read

    /// Finds again where each passage reads, after the text, its tokens or the passages changed.
    func resetMargin() {
        var shown: [ShownPassage] = []
        for passage in transcript.passages {
            guard let first = shownToken(of: passage.words, last: false), let last = shownToken(of: passage.words, last: true)
            else { continue }
            shown.append(ShownPassage(passage: passage, first: first, last: last))
        }
        shown.sort { ($0.first.paragraph, $0.first.token) < ($1.first.paragraph, $1.first.token) }
        let spans = shown.map { $0.first.paragraph...$0.last.paragraph }
        margin.passages = shown
        margin.groups = CodingMargin.groups(of: spans)
        margin.groupParagraphs = margin.groups.map { group in
            spans[group.lowerBound].lowerBound...(spans[group].map(\.upperBound).max() ?? spans[group.lowerBound].upperBound)
        }
        margin.lanes = [:]
    }

    /// The width or the text changed: the lines are laid out again.
    func forgetLines() {
        margin.lineStarts = [:]
        margin.lanes = [:]
    }

    func forgetLines(ofParagraph p: Int) {
        guard margin.lineStarts.removeValue(forKey: p) != nil else { return }
        margin.lanes = [:]
    }

    /// The first or last token that reads for some of the recognized words, if any does.
    private func shownToken(of words: Range<Int>, last: Bool) -> (paragraph: Int, token: Int)? {
        guard !paragraphs.isEmpty, tokens.count == paragraphs.count else { return nil }
        // The paragraph of the first word, found by halving.
        var low = 0, high = paragraphs.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if paragraphs[middle].words.lowerBound <= words.lowerBound { low = middle } else { high = middle - 1 }
        }
        var touched: [Int] = []
        for p in low..<paragraphs.count {
            guard paragraphs[p].words.lowerBound < words.upperBound else { break }
            if paragraphs[p].words.overlaps(words) { touched.append(p) }
        }
        for p in last ? touched.reversed() : touched {
            let reads = { (token: Transcript.Token) in !token.recognized.isEmpty && token.recognized.overlaps(words) }
            if let t = last ? tokens[p].lastIndex(where: reads) : tokens[p].firstIndex(where: reads) { return (p, t) }
        }
        return nil
    }

    /// Where recognized words read in the text: from the first token that stands for some of them to the last.
    func range(ofWords words: Range<Int>) -> NSRange? {
        var range: NSRange?
        for p in paragraphs.indices where paragraphs[p].words.overlaps(words) {
            let touched = tokens[p].indices.filter { tokens[p][$0].recognized.overlaps(words) }
            guard let first = touched.first, let last = touched.last,
                let found = self.range(ofTokens: first..<last + 1, inParagraph: p)
            else { continue }
            range = range.map { NSUnionRange($0, found) } ?? found
        }
        return range
    }

    func textRange(of shown: ShownPassage) -> NSRange? {
        guard let first = range(ofTokens: shown.first.token..<shown.first.token + 1, inParagraph: shown.first.paragraph),
            let last = range(ofTokens: shown.last.token..<shown.last.token + 1, inParagraph: shown.last.paragraph)
        else { return nil }
        return NSUnionRange(first, last)
    }

    // MARK: Laying out the margin

    /// A paragraph's lines as laid out now, and how far down the view its layout fragment is.
    private func lineFragments(ofParagraph p: Int) -> (lines: [NSTextLineFragment], dy: CGFloat)? {
        guard let textView, let layout = textView.textLayoutManager, let content = layout.textContentManager,
            let location = content.location(content.documentRange.location, offsetBy: bodyRange(ofParagraph: p).location),
            let fragment = layout.textLayoutFragment(for: location)
        else { return nil }
        layout.ensureLayout(for: fragment.rangeInElement)
        return (fragment.textLineFragments, fragment.layoutFragmentFrame.origin.y + textView.textContainerOrigin.y)
    }

    /// The line of a paragraph a token starts or ends on, counted from the paragraph's first.
    private func line(ofToken t: Int, inParagraph p: Int, end: Bool) -> Int? {
        guard let range = range(ofTokens: t..<t + 1, inParagraph: p) else { return nil }
        let offset = (end ? NSMaxRange(range) - 1 : range.location) - bodyRange(ofParagraph: p).location
        if margin.lineStarts[p] == nil {
            guard let lines = lineFragments(ofParagraph: p)?.lines, !lines.isEmpty else { return nil }
            margin.lineStarts[p] = lines.map(\.characterRange.location)
        }
        return margin.lineStarts[p]?.lastIndex { $0 <= offset } ?? 0
    }

    /// The baseline of a token's first or last line.
    private func baseline(ofToken t: Int, inParagraph p: Int, end: Bool) -> CGFloat? {
        guard let index = line(ofToken: t, inParagraph: p, end: end), let (lines, dy) = lineFragments(ofParagraph: p),
            index < lines.count
        else { return nil }
        return dy + lines[index].typographicBounds.minY + lines[index].glyphOrigin.y
    }

    /// Each passage's lane in a group, by the lines it spans: passages on a line of another take another lane.
    private func lanes(ofGroup g: Int) -> [Int?] {
        if let lanes = margin.lanes[g] { return lanes }
        // A line by its paragraph and its place there; a line not laid out counts as the paragraph's first or last.
        let spans = margin.passages[margin.groups[g]].map { shown -> ClosedRange<Int> in
            let first = line(ofToken: shown.first.token, inParagraph: shown.first.paragraph, end: false) ?? 0
            let last = line(ofToken: shown.last.token, inParagraph: shown.last.paragraph, end: true) ?? 0xFFF
            return (shown.first.paragraph << 12 | min(first, 0xFFF))...(shown.last.paragraph << 12 | min(last, 0xFFF))
        }
        let lanes = CodingMargin.lanes(of: spans, count: CodingGeometry.lanes)
        margin.lanes[g] = lanes
        return lanes
    }

    /// The brackets of the passages in the paragraphs given, and the names of those that start there or a little
    /// above, so names stacked from above come down the same way.
    func marginLayout(near visible: Range<Int>) -> (brackets: [MarginBracket], labels: [MarginLabel]) {
        let named = max(0, visible.lowerBound - 2)..<visible.upperBound
        var brackets: [MarginBracket] = [], labels: [MarginLabel] = []
        for g in margin.groups.indices where margin.groupParagraphs[g].overlaps(named) {
            let groupLanes = lanes(ofGroup: g)
            let used = (groupLanes.compactMap { $0 }.max() ?? 0) + 1
            var more: [ShownPassage] = []
            for (i, lane) in zip(margin.groups[g], groupLanes) {
                let shown = margin.passages[i]
                guard let lane else {
                    more.append(shown)
                    continue
                }
                // Only what is drawn is laid out.
                let drawn = (shown.first.paragraph...shown.last.paragraph).overlaps(visible)
                guard drawn || named.contains(shown.first.paragraph),
                    let top = baseline(ofToken: shown.first.token, inParagraph: shown.first.paragraph, end: false)
                else { continue }
                if drawn, let bottom = baseline(ofToken: shown.last.token, inParagraph: shown.last.paragraph, end: true) {
                    brackets.append(MarginBracket(passage: shown.passage, lane: lane, top: top, bottom: bottom))
                }
                if named.contains(shown.first.paragraph) {
                    labels.append(MarginLabel(passage: shown.passage, overflow: [], lanes: used, baseline: top, order: i))
                }
            }
            if let first = more.first, named.contains(first.first.paragraph),
                let top = baseline(ofToken: first.first.token, inParagraph: first.first.paragraph, end: false)
            {
                labels.append(MarginLabel(
                    passage: nil, overflow: more.map(\.passage), lanes: used, baseline: top, order: margin.groups[g].upperBound))
            }
        }
        // Names on one line stack in the passages' order, the same each time.
        return (brackets, labels.sorted { ($0.baseline, $0.order) < ($1.baseline, $1.order) })
    }

    /// The tooltip of a passage in the margin: each code's path, or the note of a passage without codes; of "+N more",
    /// a line for each passage it stands for.
    func codingTip(_ target: CodingTarget) -> String? {
        let project = document.project
        let paths = { (passage: Transcript.Passage) in
            passage.codes.filter { project.code($0) != nil }.map { project.pathName(of: $0) }
        }
        switch target {
        case .passage(let id):
            guard let passage = shownPassage(id) else { return nil }
            return paths(passage).isEmpty ? passage.note : paths(passage).joined(separator: "\n")
        case .overflow(let ids):
            let lines = ids.compactMap(shownPassage).compactMap { passage in
                paths(passage).isEmpty ? passage.note?.split(whereSeparator: \.isNewline).joined(separator: " ")
                    : paths(passage).joined(separator: ", ")
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
    }

    private func shownPassage(_ id: UUID) -> Transcript.Passage? {
        margin.passages.first { $0.passage.id == id }?.passage
    }

    // MARK: Code Selection… and Note…

    /// The recognized words Code Selection… and Note… act on: the selected words, or the turn of the caret. Nil where
    /// the selection holds only words the user added. A selection that is a passage as the margin shows it, the one
    /// whose popover is open or the only one, is that passage's words, also where its first or last word does not read.
    private func codingWords() -> Range<Int>? {
        guard let textView, !paragraphs.isEmpty else { return nil }
        let selection = textView.selectedRange()
        guard selection.length == 0 else {
            if let open = margin.passages.first(where: { $0.passage.id == codingPassage }), textRange(of: open) == selection {
                return open.passage.words
            }
            let exact = margin.passages.filter { textRange(of: $0) == selection }
            return exact.count == 1 ? exact[0].passage.words : assignable(selection)
        }
        // A passage already on the whole turn (one coded through rigo), or else the words that read in the turn, as a
        // passage selected in it has them.
        let turn = turn(of: paragraphIndex(at: selection.location))
        let whole = paragraphs[turn.lowerBound].words.lowerBound..<paragraphs[turn.upperBound].words.upperBound
        if margin.passages.contains(where: { $0.passage.words == whole }) { return whole }
        let start = bodyRange(ofParagraph: turn.lowerBound).location
        let text = NSRange(location: start, length: NSMaxRange(bodyRange(ofParagraph: turn.upperBound)) - start)
        return assignable(text) ?? whole
    }

    /// Where a popover for the selection comes from: under its last line, or under the word at the caret.
    private func codingAnchor() -> NSRect? {
        guard let textView else { return nil }
        let selection = textView.selectedRange()
        if selection.length > 0 { return textView.rects(for: selection).last }
        let p = paragraphIndex(at: selection.location)
        let word = token(at: selection.location).flatMap { range(ofTokens: $0.token..<$0.token + 1, inParagraph: $0.paragraph) }
        return textView.rects(for: word ?? NSRange(location: bodyRange(ofParagraph: p).location, length: 0)).first
    }

    /// Opens the popover that codes the selection, or the turn of the caret, at once: the keyboard goes to its search.
    /// The original transcript is read-only.
    func codeSelection() {
        guard !showsOriginal, let words = codingWords() else {
            NSSound.beep()
            return
        }
        pickCode(for: words)
    }

    /// Opens Code Selection…'s popover for recognized words, under the selection or the caret.
    private func pickCode(for words: Range<Int>) {
        guard let textView, let anchor = codingAnchor() else {
            NSSound.beep()
            return
        }
        closeCheck()
        closeCoding()
        let picker = CodePicker(project: document.project, recent: editor.recentCodes) { [weak self] choice in
            self?.code(words, with: choice)
        } close: { [weak self] in
            self?.closeCoding()
            self?.textView?.window?.makeFirstResponder(self?.textView)
        }
        showCoding(picker, at: anchor, of: textView, edge: .maxY, animated: false, passage: nil)
    }

    /// Codes recognized words with a code, or with a new main code, which is a step of the project's history of its own.
    private func code(_ words: Range<Int>, with choice: CodeChoice) {
        closeCoding()
        textView?.window?.makeFirstResponder(textView)
        let code: UUID
        switch choice {
        case .code(let id):
            code = id
        case .new(let name):
            let new = Code(name: name)
            do {
                try document.apply(.newCode(new), by: .user, undoManager: undoManager)
            } catch {
                NSSound.beep()
                return
            }
            code = new.id
        }
        guard let transcript = document.project.transcripts[id] else { return }
        make(transcript.coding(words, with: [code]), showing: .keep)
        editor.remember(code)
    }

    /// Opens a passage's popover for its note: the passage on the selected words, the shortest one at the caret, or a
    /// new note on the selected words or the caret's turn.
    func editNote() {
        guard !showsOriginal, let textView, let anchor = codingAnchor() else {
            NSSound.beep()
            return
        }
        let selection = textView.selectedRange()
        var atCaret: Transcript.Passage?
        if selection.length == 0, let (p, t) = token(at: selection.location), let word = tokens[p][t].recognized.first {
            atCaret = transcript.passages.filter { $0.words.contains(word) }.min { $0.words.count < $1.words.count }
        }
        guard let words = atCaret?.words ?? codingWords() else {
            NSSound.beep()
            return
        }
        closeCheck()
        closeCoding()
        let passage = atCaret ?? transcript.passage(at: words)
        showCoding(popover(for: passage?.id, on: words, editsNote: true), at: anchor, of: textView, edge: .maxY, animated: false,
                   passage: passage?.id)
    }

    /// Selects a passage clicked in the margin and opens its popover there; the keyboard stays in the text.
    func showPassage(_ id: UUID, at anchor: NSRect) {
        guard !showsOriginal, let textView, let shown = margin.passages.first(where: { $0.passage.id == id }), let range = textRange(of: shown)
        else { return }
        closeCheck()
        closeCoding()
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
        showCoding(popover(for: id, on: shown.passage.words, editsNote: false), at: anchor, of: textView, edge: .maxX,
                   animated: true, passage: id)
        textView.window?.makeFirstResponder(textView)
    }

    /// Lists the passages "+N more" stands for where it was clicked; choosing one selects it and opens its popover there.
    func showOverflow(_ ids: [UUID], at anchor: NSRect) {
        guard !showsOriginal, let textView else { return }
        let project = document.project
        let rows = ids.compactMap(shownPassage).map { passage in
            OverflowPopover.Row(
                id: passage.id,
                codes: passage.codes.filter { project.code($0) != nil }.map { project.label(of: $0) }.joined(separator: ", "),
                note: passage.note)
        }
        guard !rows.isEmpty else { return }
        closeCheck()
        closeCoding()
        textView.window?.makeFirstResponder(textView)
        showCoding(OverflowPopover(rows: rows) { [weak self] id in self?.showPassage(id, at: anchor) },
                   at: anchor, of: textView, edge: .maxX, animated: true, passage: nil)
        textView.window?.makeFirstResponder(textView)
    }

    private func popover(for passage: UUID?, on words: Range<Int>, editsNote: Bool) -> PassagePopover {
        PassagePopover(
            document: document, interview: id, passage: passage, editsNote: editsNote,
            setNote: { [weak self] note in self?.setNote(note, of: passage, on: words) },
            removeCode: { [weak self] code in self?.remove(code, from: passage) },
            addCode: { [weak self] in
                // Under the passage, which is selected again: a change made while its popover was open may have moved
                // the selection.
                if let self, let range = range(ofWords: words) { textView?.setSelectedRange(range) }
                self?.pickCode(for: words)
            },
            remove: { [weak self] in self?.remove(passage) },
            close: { [weak self] in self?.closeCoding() })
    }

    private func showCoding(
        _ view: some View, at anchor: NSRect, of textView: NSTextView, edge: NSRectEdge, animated: Bool, passage: UUID?
    ) {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = animated
        let content = NSHostingController(rootView: view)
        // Sized before it shows, as the check's popover is, and again as its list grows and shrinks.
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        popover.contentSize = content.view.fittingSize
        popover.delegate = self
        popover.show(relativeTo: anchor, of: textView, preferredEdge: edge)
        codingPopover = popover
        codingPassage = passage
    }

    func closeCoding() {
        codingPopover?.close()
        codingPopover = nil
        codingPassage = nil
    }

    /// A click elsewhere closed the popover. One closed for another that opened since leaves that one.
    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover, popover === codingPopover else { return }
        codingPopover = nil
        codingPassage = nil
    }

    /// Writes a passage's note, or a new passage with only a note on the words; an empty note removes it.
    private func setNote(_ note: String, of id: UUID?, on words: Range<Int>) {
        guard let transcript = document.project.transcripts[self.id] else { return }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        // A passage gone meanwhile stays gone.
        if let old = id.map({ id in transcript.passages.first { $0.id == id } }) ?? transcript.passage(at: words) {
            guard old.note ?? "" != note else { return }
            var new = old
            new.note = note.isEmpty ? nil : note
            make(.passage(old: old, new: new), showing: .keep)
        } else if id == nil, !note.isEmpty {
            make(.passage(old: nil, new: Transcript.Passage(words: words, codes: [], note: note)), showing: .keep)
        }
    }

    private func remove(_ code: UUID, from id: UUID?) {
        guard let old = document.project.transcripts[self.id]?.passages.first(where: { $0.id == id }) else { return }
        var new = old
        new.codes.removeAll { $0 == code }
        make(.passage(old: old, new: new), showing: .keep)
    }

    private func remove(_ id: UUID?) {
        guard let old = document.project.transcripts[self.id]?.passages.first(where: { $0.id == id }) else { return }
        closeCoding()
        make(.passage(old: old, new: nil), showing: .keep)
    }
}

// MARK: Drawing the margin

extension ReadableTextView {
    /// The light shading over the words of the passage under the pointer.
    func shade(_ id: UUID, coordinator: TranscriptView.Coordinator, in rect: NSRect) {
        guard let shown = coordinator.margin.passages.first(where: { $0.passage.id == id }),
            let range = coordinator.textRange(of: shown)
        else { return }
        Palette.passageShade.setFill()
        for (line, baseline) in segments(for: range) where line.intersects(rect) {
            NSBezierPath(rect: NSRect(
                x: line.minX, y: baseline - Style.bodyFont.ascender - 1, width: line.width,
                height: Style.bodyFont.ascender - Style.bodyFont.descender + 2)).fill()
        }
    }

    /// A pencil bracket for each passage in its lane, beside the end of the text's lines, and right of the lanes the
    /// names of its codes and the start of its note, stacked where they would collide. Where the window is narrow,
    /// the brackets alone.
    func drawCodingMargin(_ visible: Range<Int>, coordinator: TranscriptView.Coordinator, in rect: NSRect) {
        guard hasPassages, let width = textContainer?.size.width else {
            codingTargets = []
            return
        }
        // The margin is right of the text container.
        let right = textContainerOrigin.x + width + codingMarginWidth
        let x0 = right - codingMarginWidth + CodingGeometry.gap
        let layout = coordinator.marginLayout(near: visible)
        var targets: [(rect: NSRect, target: CodingTarget)] = []
        for bracket in layout.brackets {
            let x = x0 + CGFloat(bracket.lane) * CodingGeometry.lane
            let top = bracket.top - Style.bodyFont.ascender - 1, bottom = bracket.bottom - Style.bodyFont.descender + 1
            let box = NSRect(
                x: x - CodingGeometry.reach, y: top, width: CodingGeometry.tick + 2 * CodingGeometry.reach, height: bottom - top)
            targets.append((box, .passage(bracket.passage.id)))
            guard box.intersects(rect) else { continue }
            // The upright wobbles a little, as the speakers' strokes do.
            let seed = bracket.passage.words.lowerBound
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x + CodingGeometry.tick, y: top))
            var y = top
            path.line(to: NSPoint(x: x + CodingGeometry.wobble * Sketch.drift(y * 1.7, seed: seed), y: y))
            while y < bottom {
                y = min(y + CodingGeometry.wobbleStep, bottom)
                path.line(to: NSPoint(x: x + CodingGeometry.wobble * Sketch.drift(y * 1.7, seed: seed), y: y))
            }
            path.line(to: NSPoint(x: x + CodingGeometry.tick, y: bottom))
            path.lineWidth = CodingGeometry.stroke
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            (bracket.passage.id == pointedPassage ? Palette.pointedBracket : Palette.bracket).setStroke()
            path.stroke()
        }
        if codingMarginWidth > CodingGeometry.bracketsOnly {
            drawCodeNames(layout.labels, project: coordinator.document.project, x0: x0, right: right, in: rect, targets: &targets)
        }
        codingTargets = targets
    }

    private func drawCodeNames(
        _ labels: [TranscriptView.Coordinator.MarginLabel], project: Project, x0: CGFloat, right: CGFloat, in rect: NSRect,
        targets: inout [(rect: NSRect, target: CodingTarget)]
    ) {
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        let wrapping = NSMutableParagraphStyle()
        wrapping.lineBreakMode = .byWordWrapping
        let texts = labels.map { label -> (name: NSAttributedString?, note: NSAttributedString?, x: CGFloat, height: CGFloat) in
            let pointed = label.passage != nil && label.passage?.id == pointedPassage
            let x = x0 + CGFloat(max(1, label.lanes)) * CodingGeometry.lane + CodingGeometry.nameGap
            let names = !label.overflow.isEmpty ? String(localized: "+\(label.overflow.count.formatted()) more")
                : label.passage?.codes.filter { project.code($0) != nil }.map { project.label(of: $0) }.joined(separator: ", ") ?? ""
            let name = names.isEmpty ? nil : NSAttributedString(string: names, attributes: [
                .font: pointed ? Style.pointedCodeFont : Style.codeFont,
                .foregroundColor: pointed ? NSColor.labelColor : NSColor.secondaryLabelColor, .paragraphStyle: truncating,
            ])
            let note = label.passage?.note.map {
                NSAttributedString(string: $0, attributes: [
                    .font: Style.noteFont, .foregroundColor: pointed ? NSColor.labelColor : NSColor.secondaryLabelColor,
                    .paragraphStyle: wrapping,
                ])
            }
            // A note shows its first two lines.
            let noteHeight = note.map {
                min($0.boundingRect(with: NSSize(width: right - x, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin)
                    .height.rounded(.up), 2 * Style.codeLine)
            } ?? 0
            return (name, note, x, (name == nil ? 0 : Style.codeLine) + noteHeight)
        }
        let tops = CodingMargin.stacked(
            zip(labels, texts).map { (top: $0.baseline - Style.codeFont.ascender, height: $1.height) }, gap: CodingGeometry.stackGap)
        for (label, (text, top)) in zip(labels, zip(texts, tops)) {
            let box = NSRect(x: text.x, y: top, width: right - text.x, height: text.height)
            if let passage = label.passage {
                targets.append((box, .passage(passage.id)))
            } else if !label.overflow.isEmpty {
                targets.append((box, .overflow(label.overflow.map(\.id))))
            }
            guard box.intersects(rect), box.width > 0 else { continue }
            var y = top
            if let name = text.name {
                name.draw(with: NSRect(x: text.x, y: y, width: box.width, height: Style.codeLine), options: .usesLineFragmentOrigin)
                y += Style.codeLine
            }
            text.note?.draw(
                with: NSRect(x: text.x, y: y, width: box.width, height: box.maxY - y),
                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        }
    }
}

// MARK: Popovers

/// What is under the pointer in the coding margin: a passage's bracket or names, or "+N more" with the passages it
/// stands for.
enum CodingTarget: Equatable {
    case passage(UUID)
    case overflow([UUID])

    var passage: UUID? {
        if case .passage(let id) = self { id } else { nil }
    }
}

/// The passages beyond the coding margin's lanes, from "+N more": each with its codes' names and its note. A click
/// opens the passage's popover.
struct OverflowPopover: View {
    struct Row: Identifiable {
        let id: UUID
        let codes: String
        let note: String?
    }

    let rows: [Row]
    let open: (UUID) -> Void
    @State private var hovered: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                let pointed = hovered == row.id
                Button {
                    open(row.id)
                } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        if !row.codes.isEmpty { Text(row.codes).lineLimit(1) }
                        if let note = row.note {
                            Text(note).font(.subheadline).italic().lineLimit(2)
                                .foregroundStyle(pointed ? Color(nsColor: .alternateSelectedControlTextColor).opacity(0.85) : .secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s)
                    .padding(.vertical, Space.xxs)
                    .foregroundStyle(pointed ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
                    .background(
                        pointed ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                        in: RoundedRectangle(cornerRadius: CodePicker.rowRadius))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? row.id : hovered == row.id ? nil : hovered }
            }
        }
        .padding(Space.s)
        .frame(width: PassagePopover.width)
    }
}

/// What Code Selection… codes the words with: a code of the project, or a new main code by its name.
enum CodeChoice {
    case code(UUID)
    case new(String)
}

/// Code Selection…'s popover: a search, the codes given last, every code that matches with its path and its number of
/// passages, and a new code of the typed name. ↑ and ↓ choose, Return codes, Escape empties the search, then closes.
struct CodePicker: View {
    let project: Project
    let recent: [UUID]
    let choose: (CodeChoice) -> Void
    let close: () -> Void
    /// How many passages have each code or one of its subcodes, as Codes counts them, counted once when the popover
    /// opens.
    private let counts: [UUID: Int]
    static let width: CGFloat = 300
    /// The list scrolls beyond this height.
    static let listHeight: CGFloat = 320
    static let rowRadius: CGFloat = 5
    @State private var query = ""
    @State private var selected = 0

    init(project: Project, recent: [UUID], choose: @escaping (CodeChoice) -> Void, close: @escaping () -> Void) {
        self.project = project
        self.recent = recent
        self.choose = choose
        self.close = close
        counts = project.counts()
    }

    var body: some View {
        let found = project.codeChoices(matching: query, recent: recent)
        let rows = found.recent.map { CodeChoice.code($0.id) } + found.codes.map { CodeChoice.code($0.id) }
            + (found.new.map { [CodeChoice.new($0)] } ?? [])
        VStack(alignment: .leading, spacing: Space.xs) {
            CodeSearchField(text: $query) { step in
                selected = min(max(selected + step, 0), max(rows.count - 1, 0))
            } submit: {
                if rows.indices.contains(selected) { choose(rows[selected]) } else { NSSound.beep() }
            } cancel: {
                close()
            }
            .focusedValue(\.textField, true)
            if !rows.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if !found.recent.isEmpty {
                                header("Recent")
                                ForEach(Array(found.recent.enumerated()), id: \.offset) { i, code in row(code, index: i, rows: rows) }
                            }
                            if !found.codes.isEmpty {
                                header("Codes")
                                ForEach(Array(found.codes.enumerated()), id: \.offset) { i, code in
                                    row(code, index: found.recent.count + i, rows: rows)
                                }
                            }
                            if let new = found.new {
                                if rows.count > 1 { Divider().padding(.vertical, Space.xs) }
                                choice(index: rows.count - 1, rows: rows) { Text("New Code “\(new)”").lineLimit(1) }
                            }
                        }
                    }
                    .frame(maxHeight: Self.listHeight)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: selected) { proxy.scrollTo(selected) }
                }
            }
        }
        .padding(Space.s)
        .frame(width: Self.width)
        .onChange(of: query) { selected = 0 }
    }

    private func header(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, Space.s)
            .padding(.top, Space.xs)
            .padding(.bottom, Space.xxs)
    }

    private func row(_ code: Code, index: Int, rows: [CodeChoice]) -> some View {
        let parents = project.path(of: code.id).dropLast().map(\.name).joined(separator: " › ")
        return choice(index: index, rows: rows) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(code.name).lineLimit(1)
                    if !parents.isEmpty {
                        Text(parents).font(.subheadline).lineLimit(1).foregroundStyle(secondary(index))
                    }
                }
                Spacer(minLength: Space.s)
                Text(counts[code.id] ?? 0, format: .number).font(.subheadline).monospacedDigit()
                    .foregroundStyle(secondary(index))
            }
            .help(project.pathName(of: code.id))
        }
    }

    /// A row's parents and count: secondary, and on the chosen row's highlight its text colour a little lighter.
    private func secondary(_ index: Int) -> Color {
        index == selected ? Color(nsColor: .alternateSelectedControlTextColor).opacity(0.85) : .secondary
    }

    /// A row that codes with its choice when clicked, highlighted while chosen.
    private func choice(index: Int, rows: [CodeChoice], @ViewBuilder label: () -> some View) -> some View {
        Button {
            choose(rows[index])
        } label: {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Space.s)
                .padding(.vertical, Space.xxs)
                .foregroundStyle(index == selected ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
                .background(
                    index == selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
                    in: RoundedRectangle(cornerRadius: Self.rowRadius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(index)
    }
}

/// The popover's search field, in AppKit for its keys: ↑ and ↓ move through the codes, Return codes, and Escape in an
/// empty field closes, while the typing stays in the field.
private struct CodeSearchField: NSViewRepresentable {
    @Binding var text: String
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Delegate { Delegate(self) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = FocusedSearchField()
        field.placeholderString = String(localized: "Code")
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.field = self
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor
    final class Delegate: NSObject, NSSearchFieldDelegate {
        var field: CodeSearchField

        init(_ field: CodeSearchField) {
            self.field = field
        }

        func controlTextDidChange(_ notification: Notification) {
            field.text = (notification.object as? NSTextField)?.stringValue ?? ""
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): field.move(-1)
            case #selector(NSResponder.moveDown(_:)): field.move(1)
            case #selector(NSResponder.insertNewline(_:)): field.submit()
            // Escape empties the field first, as in every search field.
            case #selector(NSResponder.cancelOperation(_:)) where field.text.isEmpty: field.cancel()
            default: return false
            }
            return true
        }
    }

    /// Takes the keyboard when the popover shows.
    final class FocusedSearchField: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                window.makeKey()
                window.makeFirstResponder(self)
            }
        }
    }
}

/// A passage's popover: its codes, each with its path, its note, Add Code… and Remove. Opened by Note… for a passage
/// that is not there yet, it makes one with the note.
struct PassagePopover: View {
    @ObservedObject var document: ProjectDocument
    let interview: UUID
    let passage: UUID?
    /// Whether the note takes the keyboard, as when Note… opened the popover.
    let editsNote: Bool
    let setNote: (String) -> Void
    let removeCode: (UUID) -> Void
    let addCode: () -> Void
    let remove: () -> Void
    let close: () -> Void
    static let width: CGFloat = 280
    @State private var note: String?
    @State private var removed = false
    @FocusState private var noteFocused: Bool

    var body: some View {
        let project = document.project
        let current = passage.flatMap { id in project.transcripts[interview]?.passages.first { $0.id == id } }
        VStack(alignment: .leading, spacing: Space.s) {
            ForEach(current?.codes.compactMap { project.code($0) } ?? []) { code in
                let parents = project.path(of: code.id).dropLast().map(\.name).joined(separator: " › ")
                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                    VStack(alignment: .leading, spacing: Space.xxs) {
                        Text(code.name)
                        if !parents.isEmpty { Text(parents).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: Space.s)
                    Button {
                        // The note typed goes first, so the last code's passage stays as a margin note.
                        commit()
                        note = nil
                        removeCode(code.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(String(localized: "Remove “\(code.name)”"))
                    .accessibilityLabel(String(localized: "Remove “\(code.name)”"))
                }
            }
            TextField("Note", text: Binding(get: { note ?? current?.note ?? "" }, set: { note = $0 }), axis: .vertical)
                .lineLimit(1...6)
                .textFieldStyle(.roundedBorder)
                .focused($noteFocused)
                .focusedValue(\.textField, true)
                .onSubmit {
                    commit()
                    close()
                }
            if current != nil {
                HStack {
                    Button("Add Code…") {
                        commit()
                        note = nil
                        addCode()
                    }
                    Spacer()
                    Button("Remove") {
                        removed = true
                        remove()
                    }
                }
            }
        }
        .padding(Space.m)
        .frame(width: Self.width)
        .onAppear { if editsNote { noteFocused = true } }
        // Closing the popover keeps the note as typed.
        .onDisappear { if !removed { commit() } }
    }

    private func commit() {
        if let note { setNote(note) }
    }
}

/// Code Selection… and Note… in the Edit menu, off while the transcript shows the original, which is read-only.
struct CodingCommands: View {
    @FocusedValue(\.editor) private var editor

    var body: some View {
        Button("Code Selection…") { editor?.transcriptView?.codeSelection() }
            .keyboardShortcut("r")
            .disabled(editor == nil || editor?.showsOriginal == true)
        Button("Note…") { editor?.transcriptView?.editNote() }
            .disabled(editor == nil || editor?.showsOriginal == true)
    }
}

// MARK: Questions

/// The guide's questions at the right of an interview's header, each with the time it is asked; one not asked is
/// dimmed. Choosing one moves the caret there.
struct QuestionsMenu: View {
    let guide: [GuideQuestion]
    let transcript: Transcript
    let show: (Range<Int>) -> Void
    /// Where each question is asked, worked out when the transcript or the guide changes, not as the playhead moves.
    @State private var asked: [(words: Range<Int>, time: TimeInterval)?] = []

    var body: some View {
        QuestionsButton(
            guide: guide, asked: asked, duration: transcript.duration, hasInterviewer: transcript.roles.contains(.interviewer),
            show: show)
            .fixedSize()
            .onChange(of: transcript, initial: true) { asked = transcript.asked(guide) }
            .onChange(of: guide) { asked = transcript.asked(guide) }
    }
}

/// A pull-down button whose menu lists the questions in columns: the number, the question cut to one line, and the
/// time at the right.
private struct QuestionsButton: NSViewRepresentable {
    let guide: [GuideQuestion]
    let asked: [(words: Range<Int>, time: TimeInterval)?]
    let duration: TimeInterval
    /// Without an interviewer no question is matched, and the menu says why.
    let hasInterviewer: Bool
    let show: (Range<Int>) -> Void
    /// How wide a question may be in the menu before it is cut off.
    static let questionWidth: CGFloat = 360

    func makeCoordinator() -> Target { Target() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.menu?.autoenablesItems = false
        button.setAccessibilityLabel(String(localized: "Questions"))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.show = show
        let times = asked.map { $0.map { Style.clock($0.time, duration: duration) } }
        // The header is drawn again as the recording plays; the menu changes only with the questions, so an open one
        // stays as it is.
        let shown = guide.map { "\($0.number) \($0.text)" } + asked.map { $0.map { "\($0.words)" } ?? "" } + times.map { $0 ?? "" }
            + ["\(hasInterviewer)"]
        guard shown != context.coordinator.shown else { return }
        context.coordinator.shown = shown
        let menu = NSMenu()
        menu.autoenablesItems = false
        // A pull-down button shows its first item as its title.
        menu.addItem(withTitle: String(localized: "Questions"), action: nil, keyEquivalent: "")
        if !hasInterviewer {
            let why = menu.addItem(
                // A disabled explanation, not an action.
                // ast-grep-ignore: title-case
                withTitle: String(localized: "Set a speaker as Interviewer to match questions"), action: nil, keyEquivalent: "")
            why.isEnabled = false
            menu.addItem(.separator())
        }
        let font = NSFont.monospacedDigits(.menuFont(ofSize: 0))
        let numberWidth = guide.map { ($0.number as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let timeWidth = times.compactMap { $0.map { ($0 as NSString).size(withAttributes: [.font: font]).width } }.max() ?? 0
        // Without numbers, the questions start at the left.
        let textStart = numberWidth > 0 ? numberWidth + Space.s : 0
        let style = NSMutableParagraphStyle()
        style.tabStops = (numberWidth > 0 ? [NSTextTab(textAlignment: .left, location: textStart)] : [])
            + [NSTextTab(textAlignment: .right, location: textStart + Self.questionWidth + Space.l + timeWidth)]
        for (i, question) in guide.enumerated() {
            let text = Self.cut(question.text, to: Self.questionWidth, font: font)
            let time = i < times.count ? times[i] ?? "" : ""
            let item = NSMenuItem(title: question.text, action: #selector(Target.choose(_:)), keyEquivalent: "")
            item.attributedTitle = NSAttributedString(
                string: (numberWidth > 0 ? "\(question.number)\t" : "") + "\(text)\t\(time)",
                attributes: [.font: font, .paragraphStyle: style])
            item.target = context.coordinator
            item.tag = i
            item.representedObject = i < asked.count ? asked[i].map { NSValue(range: NSRange($0.words)) } : nil
            item.isEnabled = item.representedObject != nil
            if text != question.text { item.toolTip = question.text }
            menu.addItem(item)
        }
        button.menu = menu
    }

    /// A question cut at a word to fit the width, with "…".
    private static func cut(_ text: String, to width: CGFloat, font: NSFont) -> String {
        let fits = { (text: String) in (text as NSString).size(withAttributes: [.font: font]).width <= width }
        guard !fits(text) else { return text }
        var words = text.split(separator: " ")
        while words.count > 1, !fits(words.joined(separator: " ") + "…") { words.removeLast() }
        return words.joined(separator: " ") + "…"
    }

    @MainActor
    final class Target: NSObject {
        var show: ((Range<Int>) -> Void)?
        /// What the menu was made from.
        var shown: [String]?

        @objc func choose(_ item: NSMenuItem) {
            guard let range = (item.representedObject as? NSValue)?.rangeValue, let words = Range(range) else { return }
            show?(words)
        }
    }
}
