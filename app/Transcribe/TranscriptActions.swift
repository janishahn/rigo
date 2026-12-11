import AppKit
import SwiftUI
import TranscribeKit

extension TranscriptView.Coordinator {
    // MARK: Actions on marks

    /// Shows and plays a mark of the review, which is on the words as they read. Where the original words are
    /// shown, it selects the recognized words the mark covers, without its check.
    func review(paragraph p: Int, mark: Mark) {
        guard showsOriginal else {
            focus(paragraph: p, mark: mark)
            perform(.play, paragraph: p, mark: mark)
            return
        }
        let read = transcript.tokens(of: paragraphs[p])[mark.tokens]
        let start = paragraphs[p].words.lowerBound
        var covered = read.map(\.recognized).filter { !$0.isEmpty }
        // A smoothing change covers the words it replaced, also where it left them out and reads as none.
        if case .smoothed(let c) = mark.kind, let words = transcript.smoothing?.changes[c].words { covered = [words] }
        // The original words as shown are split at white space, which a recognized word may hold.
        let shown = { (end: Int) in
            self.transcript.words[start..<end].reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count }
        }
        guard let textView, let from = covered.first?.lowerBound ?? read.first?.recognized.lowerBound,
            let to = covered.last?.upperBound ?? read.last?.recognized.upperBound
        else { return }
        if !covered.isEmpty, let range = range(ofTokens: shown(from)..<shown(to), inParagraph: p) {
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(range)
            textView.scrollRangeToVisible(range)
        }
        editor.playClip(from: read.first?.word.start ?? transcript.words[from].start, to: read.last?.word.end ?? transcript.words[to - 1].end)
    }

    /// Selects the words of a mark, shows them, and offers what can be done with them.
    func focus(paragraph p: Int, mark: Mark) {
        guard let textView, let range = shownRange(ofTokens: mark.tokens, inParagraph: p) else { return }
        // A resize just before does not take the view back from the mark.
        textView.widthPlace = nil
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
        // The popover stays where the words are when it opens, so they must already be where they stay.
        textView.layOut(through: range)
        textView.scrollRangeToVisible(range)
        if let rect = textView.rects(for: range).first {
            let visible = textView.visibleRect
            if rect.minY < visible.minY + 60 || rect.maxY > visible.maxY - 80 {
                textView.scroll(NSPoint(x: visible.minX, y: max(0, rect.midY - visible.height * 0.38)))
            }
        }
        showCheck(paragraph: p, mark: mark)
    }

    /// Shows the check of a mark; it grows from its words when a click opened it, and appears at once for the keyboard.
    func showCheck(paragraph p: Int, mark: Mark, animated: Bool = false) {
        // It points at the first line of the words on screen: AppKit doesn't show a popover for one out of view.
        guard let textView, let range = shownRange(ofTokens: mark.tokens, inParagraph: p),
            let anchor = textView.rects(for: range).first(where: { $0.intersects(textView.visibleRect) })
        else { return }
        closeCheck()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = animated
        popover.delegate = self
        let content = NSHostingController(
            rootView: CheckPopover(mark: mark, transcript: transcript, text: tokens[p][mark.tokens].map(\.word.text).joined(separator: " ")) {
                [weak self] action in self?.perform(action, paragraph: p, mark: mark)
            })
        popover.contentViewController = content
        // Sized before it shows: sized later, it can stay where its first size put it, away from the words.
        // Long words wrap at 360 pt; the view takes the popover's size rather than its one-line ideal.
        content.sizingOptions = []
        popover.contentSize = content.sizeThatFits(in: NSSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
        popover.show(relativeTo: anchor, of: textView, preferredEdge: .maxY)
        // The text keeps the keyboard, so typing corrects the words; Return and Tab act on the popover.
        textView.window?.makeFirstResponder(textView)
        checkPopover = popover
        checking = (p, mark)
    }

    /// Plays the words of the open popover, as its Play button does; false without one.
    func playChecked() -> Bool {
        guard let checking else { return false }
        perform(.play, paragraph: checking.paragraph, mark: checking.mark)
        return true
    }

    func closeCheck() {
        // At once, as the keyboard closes it mostly: moving the caret, Escape, Return, undo or ⌘U.
        checkPopover?.animates = false
        checkPopover?.close()
        checkPopover = nil
        checking = nil
    }

    /// A click outside closes the popover too: its keys go back to the text.
    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === checkPopover else { return }
        checkPopover = nil
        checking = nil
    }

    enum CheckAction {
        case play, accept, dismiss, revert
    }

    func perform(_ action: CheckAction, paragraph p: Int, mark: Mark) {
        storeEdits()
        let address = transcript.address(of: mark, in: paragraphs[p], tokens: tokens[p])
        switch action {
        case .play:
            // What the smoothing changed plays as it was said, also where it left the words out.
            if case .smoothed(let c) = mark.kind, let change = transcript.smoothing?.changes[c] {
                editor.playClip(from: transcript.words[change.words.lowerBound].start, to: transcript.words[change.words.upperBound - 1].end)
                return
            }
            let words = tokens[p][mark.tokens]
            if let first = words.first, let last = words.last { editor.playClip(from: first.word.start, to: last.word.end) }
            return
        case .accept: make(.mark(address, .accept), showing: .after)
        case .dismiss: make(.mark(address, .dismiss), showing: .keep)
        case .revert: make(.mark(address, .revert), showing: .after)
        }
        closeCheck()
    }

    /// Puts back the recognized text of every changed paragraph, as one change that can be undone.
    func revertAll() {
        closeCheck()
        make(.revertAll, showing: .keep)
    }

    /// Takes back every applied smoothing change, as one change that can be undone.
    func revertSmoothing() {
        closeCheck()
        make(.revertSmoothing, showing: .keep)
    }

    /// What the keyboard does while a mark is being checked. Each key means one thing in every popover: Return
    /// leaves the words as they are (Dismiss), Tab puts in the words offered (Accept).
    func handleCheckKey(_ event: NSEvent) -> Bool {
        // Caps Lock and the keypad's flag leave a key what it is.
        guard let checking, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty else { return false }
        // Every other key, Delete included, edits the text, as it does without a popover.
        switch (event.keyCode, checking.mark.kind) {
        case (48, .suggestion):
            perform(.accept, paragraph: checking.paragraph, mark: checking.mark)
        case (48, _):
            // Nothing is offered to take, and a tab in the words is never meant.
            NSSound.beep()
        case (36, .suggestion), (76, .suggestion):
            perform(.dismiss, paragraph: checking.paragraph, mark: checking.mark)
        default:
            return false
        }
        return true
    }

    /// The next or previous mark to check after the caret, wrapping around; while Review is on screen, among
    /// the marks it lists.
    func step(_ direction: Int) {
        guard let textView else { return }
        let selection = textView.selectedRange()
        let here = token(at: selection.location) ?? (0, 0)
        let filter = editor.reviewShown ? editor.reviewFilter : .toCheck
        let all = marks.enumerated().flatMap { p, list in
            list.filter { $0.needsCheck && filter.shows($0, in: transcript) }.map { (p, $0) }
        }
        guard !all.isEmpty else {
            NSSound.beep()
            return
        }
        // A mark at the caret is next, but not one whose words are selected: ⌘U showed it, and Escape closed it.
        let isAfter = { (item: (Int, Mark)) in
            item.0 > here.paragraph || (item.0 == here.paragraph && item.1.tokens.lowerBound > here.token)
                || (item.0 == here.paragraph && item.1.tokens.contains(here.token) && self.checking == nil
                    && selection.length == 0)
        }
        let isBefore = { (item: (Int, Mark)) in
            item.0 < here.paragraph || (item.0 == here.paragraph && item.1.tokens.lowerBound < here.token)
        }
        let next = direction > 0 ? all.first(where: isAfter) ?? all[0] : all.last(where: isBefore) ?? all[all.count - 1]
        focus(paragraph: next.0, mark: next.1)
        perform(.play, paragraph: next.0, mark: next.1)
    }

    // MARK: Speakers, times and the context menu

    func play(at location: Int) {
        if let start = time(at: location) { editor.play(from: start) }
    }

    /// Plays a paragraph from its start and pauses at its end.
    func playParagraph(_ p: Int) {
        editor.playSection(from: paragraphStarts[p], to: paragraphEnd(p))
    }

    func paragraphEnd(_ p: Int) -> TimeInterval {
        transcript.words[paragraphs[p].words.upperBound - 1].end
    }

    func rename(_ speaker: Int, at anchor: NSRect) {
        guard let textView else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        let content = NSHostingController(
            rootView: RenameSpeaker(transcript: transcript, speaker: speaker) {
                [weak self, document, id, undoManager] name, color, interviewer in
                // The popover can close as another interview opens and this view goes: the change is still made.
                if let self {
                    self.setSpeaker(speaker, name: name, color: color, interviewer: interviewer)
                } else {
                    let change = Change.speaker(speaker, name: name, color: color, interviewer: interviewer)
                    _ = try? document.apply(change, to: id, by: .user, undoManager: undoManager)
                }
            } close: { [weak popover] in
                popover?.performClose(nil)
            })
        popover.contentViewController = content
        popover.contentSize = content.view.fittingSize
        popover.show(relativeTo: anchor, of: textView, preferredEdge: .maxY)
    }

    /// Renames the speaker of the paragraph with the caret.
    func renameSpeakerAtCaret() {
        guard let textView else { return }
        let p = paragraphIndex(at: textView.selectedRange().location)
        let anchor = textView.gutterTargets.first { $0.paragraph == p }?.rect
            ?? textView.rects(for: NSRange(location: starts[p], length: 0)).first ?? .zero
        rename(paragraphs[p].speaker, at: anchor)
    }

    /// Changes what differs from the speaker as they are now, as one step that can be undone; nil leaves it.
    func setSpeaker(_ speaker: Int, name: String?, color: Int?, interviewer: Bool?) {
        // A name reads as the change stores it: on one line, and the default when empty.
        let read = name.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        let stored = speaker < transcript.speakerNames.count ? transcript.speakerNames[speaker] : nil
        let name = read.flatMap { ($0.isEmpty || $0 == transcript.label(of: speaker) ? nil : $0) == stored ? nil : $0 }
        let color = color == transcript.colorIndex(of: speaker) ? nil : color
        let isInterviewer = speaker < transcript.roles.count && transcript.roles[speaker] == .interviewer
        let interviewer = interviewer == isInterviewer ? nil : interviewer
        guard name != nil || color != nil || interviewer != nil else { return }
        make(.speaker(speaker, name: name, color: color, interviewer: interviewer), showing: .keep)
    }

    /// The recognized words a change of speaker takes: those of the selected words, or the caret's paragraph; nil
    /// when the selection has only added words or laughter.
    func assignable(_ selection: NSRange) -> Range<Int>? {
        guard selection.length > 0 else { return paragraphs[paragraphIndex(at: selection.location)].words }
        var words: Range<Int>?
        for p in paragraphIndex(at: selection.location)...paragraphIndex(at: NSMaxRange(selection)) {
            for (t, token) in tokens[p].enumerated() where !token.recognized.isEmpty && t < tokenRanges[p].count {
                let range = NSRange(location: starts[p] + tokenRanges[p][t].location, length: tokenRanges[p][t].length)
                guard NSIntersectionRange(range, selection).length > 0 else { continue }
                words = words.map {
                    min($0.lowerBound, token.recognized.lowerBound)..<max($0.upperBound, token.recognized.upperBound)
                } ?? token.recognized
            }
        }
        return words
    }

    /// Gives recognized words to a speaker, or to a new one, as one step that can be undone. The text is rendered
    /// again with the paragraphs' new line breaks, and the paragraphs whose words changed keep their text as it
    /// reads, with its corrections.
    func assign(_ words: Range<Int>, to speaker: Int) {
        guard !showsOriginal, transcript.speakers[words].contains(where: { $0 != speaker }) else { return }
        closeCheck()
        make(.assign(words, to: speaker < transcript.speakerCount ? speaker : nil, paragraph: false), showing: .keep)
    }

    /// Adds, changes or removes a laugh, as one step that can be undone.
    func setLaugh(_ laugh: Transcript.Laugh?, replacing old: Transcript.Laugh?) {
        closeCheck()
        make(.laugh(old: old, new: laugh), showing: .keep)
    }

    /// The menu for a laughter tag: playing it, who laughed, and removing it, above Cut and Copy.
    func menu(forTag range: NSRange, laugh: Transcript.Laugh) -> NSMenu {
        let menu = NSMenu()
        func item(_ title: String, checked: Bool = false, _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, action: action)
            item.state = checked ? .on : .off
            menu.addItem(item)
        }
        if editor.player != nil {
            item(String(localized: "Play Laughter")) { [weak self] in self?.editor.playClip(from: laugh.start, to: laugh.end) }
            menu.addItem(.separator())
        }
        menu.addItem(.sectionHeader(title: String(localized: "Who Laughed")))
        let count = transcript.speakerCount
        var choices = [([Int](), String(localized: "Unknown"))] + (0..<count).map { ([$0], transcript.speakerName($0)) }
        if count > 1 { choices.append((Array(0..<count), count == 2 ? String(localized: "Both") : String(localized: "Everyone"))) }
        for (speakers, title) in choices {
            item(title, checked: laugh.speakers == speakers) { [weak self] in
                guard laugh.speakers != speakers else { return }
                var changed = laugh
                changed.speakers = speakers
                self?.setLaugh(changed, replacing: laugh)
            }
        }
        menu.addItem(.separator())
        item(String(localized: "Remove Laughter")) { [weak self] in self?.setLaugh(nil, replacing: laugh) }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        return menu
    }

    /// The menu for the words under the pointer: playing, the dictionary, laughter, their speaker, and what a mark
    /// offers, above Cut, Copy and Paste.
    func menu(at location: Int) -> NSMenu {
        let menu = NSMenu()
        func item(
            _ title: LocalizedStringResource, key: String = "", modifiers: NSEvent.ModifierFlags = [], _ action: @escaping () -> Void
        ) {
            let item = ClosureMenuItem(title: String(localized: title), action: action)
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = modifiers
            menu.addItem(item)
        }
        // A line between groups that have items: playing, this word, its speaker, the mark's own actions, the
        // clipboard.
        func group() {
            if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
        }
        if editor.player != nil {
            item("Play from Here", key: "\r", modifiers: .command) { [weak self] in self?.play(at: location) }
            let p = paragraphIndex(at: location)
            item("Play This Paragraph") { [weak self] in self?.playParagraph(p) }
        }
        if !showsOriginal, let textView {
            group()
            let selected = (textView.string as NSString).substring(with: textView.selectedRange())
            let term = Style.term(selected.isEmpty ? token(at: location).map { tokens[$0.paragraph][$0.token].word.text } ?? "" : selected)
            if !term.isEmpty {
                item("Add “\(term)” to Dictionary", key: "d", modifiers: .command) { [weak self] in self?.editor.addToDictionary?(term) }
            }
            // After the word: whoever adds it heard it, so it is the speaker's until they say otherwise.
            if let (p, t) = token(at: location) {
                let laugh = Transcript.Laugh(
                    start: tokens[p][t].word.end, end: tokens[p][t].word.end, speakers: [paragraphs[p].speaker])
                item("Add Laughter") { [weak self] in self?.setLaugh(laugh, replacing: nil) }
            }
            if let words = assignable(textView.selectedRange()) {
                group()
                let speakers = Set(transcript.speakers[words]), count = transcript.speakerCount
                let choices = NSMenu()
                for speaker in 0..<count {
                    let item = ClosureMenuItem(title: transcript.speakerName(speaker)) { [weak self] in self?.assign(words, to: speaker) }
                    item.state = speakers == [speaker] ? .on : .off
                    choices.addItem(item)
                }
                choices.addItem(.separator())
                choices.addItem(ClosureMenuItem(title: String(localized: "New Speaker")) { [weak self] in self?.assign(words, to: count) })
                let title = textView.selectedRange().length > 0 ? String(localized: "Speaker of Selection") : String(localized: "Speaker of Paragraph")
                menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = choices
            }
        }
        if !showsOriginal, let (p, mark) = mark(at: location) {
            group()
            switch mark.kind {
            case .suggestion(let m):
                item("Accept “\(transcript.matches[m].text)”") { [weak self] in self?.perform(.accept, paragraph: p, mark: mark) }
                item("Dismiss Suggestion") { [weak self] in self?.perform(.dismiss, paragraph: p, mark: mark) }
            case .correction(let original, _):
                item(original.isEmpty ? "Remove Added Words" : "Revert to “\(original)”") { [weak self] in
                    self?.perform(.revert, paragraph: p, mark: mark)
                }
            case .smoothed(let c):
                item("Revert Smoothing to “\(transcript.smoothing(c).before)”") { [weak self] in
                    self?.perform(.revert, paragraph: p, mark: mark)
                }
            }
        }
        group()
        menu.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        return menu
    }

    // MARK: Playhead

    func showPlayhead(at time: TimeInterval?, following: Bool) {
        guard ready, let textView else { return }
        guard let time, !paragraphs.isEmpty else {
            playhead = nil
            textView.playhead = nil
            return
        }
        guard let (p, range) = playheadRange(at: time) else { return }
        let jumped = editor.jumps != seenJumps
        seenJumps = editor.jumps
        if jumped { editor.following = true }
        guard range != playhead || jumped else { return }
        playhead = range
        textView.playhead = range
        textView.playingParagraph = p
        // Follow the playhead in the middle third of the view until the user scrolls away; not while a word is
        // being checked, whose popover would be left behind.
        guard editor.following, following || jumped, checking == nil, let rect = textView.rects(for: range).first
        else { return }
        let visible = textView.visibleRect
        if rect.minY < visible.minY + visible.height * 0.25 || rect.maxY > visible.minY + visible.height * 0.66 {
            center(range)
        }
    }

    /// The paragraph and the word heard at a time.
    func playheadRange(at time: TimeInterval) -> (paragraph: Int, range: NSRange)? {
        let p = paragraphStarts.lastIndex { $0 <= time } ?? 0
        guard !tokens[p].isEmpty, !tokenRanges[p].isEmpty else { return nil }
        let t = min(tokens[p].lastIndex { $0.word.start <= time } ?? 0, tokenRanges[p].count - 1)
        return (p, NSRange(location: starts[p] + tokenRanges[p][t].location, length: tokenRanges[p][t].length))
    }

    /// Puts the pill back on the word heard after the text changed under it, without scrolling.
    func remapPlayhead() {
        guard playhead != nil, let time = editor.player?.time, let (p, range) = playheadRange(at: time) else { return }
        playhead = range
        textView?.playhead = range
        textView?.playingParagraph = p
    }

    /// Scrolls a range to a little above the middle of the view. The text up to it is laid out first: TextKit
    /// estimates where text it has not laid out is, and the range moves once it is.
    func center(_ range: NSRange) {
        guard let textView else { return }
        // The reader is here now, not where they were before the width last changed.
        textView.widthPlace = nil
        textView.layOut(through: range)
        textView.scrollRangeToVisible(range)
        guard let rect = textView.rects(for: range).first else { return }
        let visible = textView.visibleRect
        textView.scroll(NSPoint(
            x: visible.minX, y: max(0, min(rect.midY - visible.height * 0.38, textView.bounds.height - visible.height))))
    }

    @objc func scrolled() {
        textView?.updateHover()
        // The view has its size now.
        revealPending()
    }

    /// The user scrolling while it plays stops following the playhead until they ask for it again. Only the
    /// user's scrolling counts: the view also moves when TextKit lays out text above what is shown.
    @objc func userScrolled() {
        textView?.widthPlace = nil
        guard editor.player?.isPlaying == true, editor.following else { return }
        editor.following = false
    }

    func followPlayhead() {
        editor.following = true
        guard let time = editor.player?.time, let (p, range) = playheadRange(at: time) else { return }
        playhead = range
        textView?.playhead = range
        textView?.playingParagraph = p
        center(range)
    }

    // MARK: Drawing

    /// Where a paragraph's lines are: the first line's baseline, and the top and bottom of its lines.
    func lines(ofParagraph p: Int) -> (baseline: CGFloat, top: CGFloat, bottom: CGFloat)? {
        guard let textView, let layout = textView.textLayoutManager, let content = layout.textContentManager,
            let location = content.location(content.documentRange.location, offsetBy: starts[p]),
            let fragment = layout.textLayoutFragment(for: location)
        else { return nil }
        layout.ensureLayout(for: fragment.rangeInElement)
        guard let first = fragment.textLineFragments.first, let last = fragment.textLineFragments.last else { return nil }
        let origin = fragment.layoutFragmentFrame.origin
        let dy = origin.y + textView.textContainerOrigin.y
        return (dy + first.typographicBounds.minY + first.glyphOrigin.y, dy + first.typographicBounds.minY,
                dy + last.typographicBounds.maxY)
    }

    /// Paragraphs whose lines are in a rect of the view, with one more on each side.
    func paragraphs(in rect: NSRect) -> Range<Int> {
        guard !starts.isEmpty else { return 0..<0 }
        let first = paragraph(atY: rect.minY) ?? 0, last = paragraph(atY: rect.maxY) ?? paragraphs.count - 1
        return max(0, first - 1)..<min(paragraphs.count, last + 2)
    }

    /// The paragraph laid out at a height of the view, if one is.
    func paragraph(atY y: CGFloat) -> Int? {
        guard let textView, let layout = textView.textLayoutManager, let content = layout.textContentManager,
            let fragment = layout.textLayoutFragment(
                for: CGPoint(x: textView.gutter + 4, y: max(0, y - textView.textContainerOrigin.y)))
        else { return nil }
        return paragraphIndex(at: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
    }

    /// The first recognized word of the paragraph at the top of the view, and how far below the view's top its lines
    /// start.
    func topPlace() -> (word: Int, offset: CGFloat)? {
        guard let textView, !starts.isEmpty, !textView.visibleRect.isEmpty,
            let p = paragraph(atY: textView.visibleRect.minY), p < paragraphs.count, let top = lines(ofParagraph: p)?.top
        else { return nil }
        return (paragraphs[p].words.lowerBound, top - textView.visibleRect.minY)
    }

    /// Scrolls the paragraph of a place's word to where it was. The text up to it is laid out first, as TextKit
    /// estimates where text it has not laid out is.
    func restore(_ place: (word: Int, offset: CGFloat)?, settled: Bool = false) {
        guard let place, let textView, !textView.visibleRect.isEmpty,
            let p = paragraphs.firstIndex(where: { $0.words.contains(place.word) }), p < starts.count
        else { return }
        let start = NSRange(location: starts[p], length: 0)
        textView.layOut(through: start)
        // Brings the view's height up to the layout, as `center` does, which the scroll below is limited to.
        textView.scrollRangeToVisible(start)
        // The lines shown move to where the layout now has them, with the margin and marks drawn from it. That
        // layout can move the paragraph, as it replaces estimates above it, so once the width has settled the
        // scroll is made once more on it. Made twice while the width still changes, it leaves the view drawn from
        // the start of the text until the next layout.
        for _ in 0..<(settled ? 2 : 1) {
            guard let top = lines(ofParagraph: p)?.top else { return }
            let visible = textView.visibleRect
            textView.scroll(NSPoint(
                x: visible.minX, y: max(0, min(top - place.offset, textView.bounds.height - visible.height))))
            textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        textView.needsDisplay = true
    }

    /// The turn a paragraph belongs to: its first and last paragraph.
    func turn(of p: Int) -> ClosedRange<Int> {
        let turnStart = isTurnStart
        var first = p, last = p
        while first > 0, !turnStart[first] { first -= 1 }
        while last + 1 < paragraphs.count, !turnStart[last + 1] { last += 1 }
        return first...last
    }

    func speakerColor(of p: Int) -> NSColor {
        Palette.speakers[transcript.colorIndex(of: paragraphs[p].speaker)]
    }

    func clock(_ seconds: TimeInterval) -> String {
        Style.clock(seconds, duration: transcript.duration)
    }
}
