import AppKit
import SwiftUI
import TranscribeKit

extension TranscriptView.Coordinator {

    func review(paragraph p: Int, mark: Mark) {
        guard showsOriginal else {
            focus(paragraph: p, mark: mark)
            perform(.play, paragraph: p, mark: mark)
            return
        }
        let read = transcript.tokens(of: paragraphs[p])[mark.tokens]
        let start = paragraphs[p].words.lowerBound
        var covered = read.map(\.recognized).filter { !$0.isEmpty }
        if case .smoothed(let c) = mark.kind, let words = transcript.smoothing?.changes[c].words { covered = [words] }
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

    func focus(paragraph p: Int, mark: Mark) {
        guard let textView, let range = shownRange(ofTokens: mark.tokens, inParagraph: p) else { return }
        textView.widthPlace = nil
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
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

    func showCheck(paragraph p: Int, mark: Mark, animated: Bool = false) {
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
        content.sizingOptions = []
        popover.contentSize = content.sizeThatFits(in: NSSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
        popover.show(relativeTo: anchor, of: textView, preferredEdge: .maxY)
        textView.window?.makeFirstResponder(textView)
        checkPopover = popover
        checking = (p, mark)
    }

    func playChecked() -> Bool {
        guard let checking else { return false }
        perform(.play, paragraph: checking.paragraph, mark: checking.mark)
        return true
    }

    func closeCheck() {
        checkPopover?.animates = false
        checkPopover?.close()
        checkPopover = nil
        checking = nil
    }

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

    func revertAll() {
        closeCheck()
        make(.revertAll, showing: .keep)
    }

    func revertSmoothing() {
        closeCheck()
        make(.revertSmoothing, showing: .keep)
    }

    func handleCheckKey(_ event: NSEvent) -> Bool {
        guard let checking, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty else { return false }
        switch (event.keyCode, checking.mark.kind) {
        case (48, .suggestion):
            perform(.accept, paragraph: checking.paragraph, mark: checking.mark)
        case (48, _):
            NSSound.beep()
        case (36, .suggestion), (76, .suggestion):
            perform(.dismiss, paragraph: checking.paragraph, mark: checking.mark)
        default:
            return false
        }
        return true
    }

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

    func play(at location: Int) {
        if let start = time(at: location) { editor.play(from: start) }
    }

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

    func renameSpeakerAtCaret() {
        guard let textView else { return }
        let p = paragraphIndex(at: textView.selectedRange().location)
        let anchor = textView.gutterTargets.first { $0.paragraph == p }?.rect
            ?? textView.rects(for: NSRange(location: starts[p], length: 0)).first ?? .zero
        rename(paragraphs[p].speaker, at: anchor)
    }

    func setSpeaker(_ speaker: Int, name: String?, color: Int?, interviewer: Bool?) {
        let read = name.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        let stored = speaker < transcript.speakerNames.count ? transcript.speakerNames[speaker] : nil
        let name = read.flatMap { ($0.isEmpty || $0 == transcript.label(of: speaker) ? nil : $0) == stored ? nil : $0 }
        let color = color == transcript.colorIndex(of: speaker) ? nil : color
        let isInterviewer = speaker < transcript.roles.count && transcript.roles[speaker] == .interviewer
        let interviewer = interviewer == isInterviewer ? nil : interviewer
        guard name != nil || color != nil || interviewer != nil else { return }
        make(.speaker(speaker, name: name, color: color, interviewer: interviewer), showing: .keep)
    }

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

    func assign(_ words: Range<Int>, to speaker: Int) {
        guard !showsOriginal, transcript.speakers[words].contains(where: { $0 != speaker }) else { return }
        closeCheck()
        make(.assign(words, to: speaker < transcript.speakerCount ? speaker : nil, paragraph: false), showing: .keep)
    }

    func setLaugh(_ laugh: Transcript.Laugh?, replacing old: Transcript.Laugh?) {
        closeCheck()
        make(.laugh(old: old, new: laugh), showing: .keep)
    }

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
        guard editor.following, following || jumped, checking == nil, let rect = textView.rects(for: range).first
        else { return }
        let visible = textView.visibleRect
        if rect.minY < visible.minY + visible.height * 0.25 || rect.maxY > visible.minY + visible.height * 0.66 {
            center(range)
        }
    }

    func playheadRange(at time: TimeInterval) -> (paragraph: Int, range: NSRange)? {
        let p = paragraphStarts.lastIndex { $0 <= time } ?? 0
        guard !tokens[p].isEmpty, !tokenRanges[p].isEmpty else { return nil }
        let t = min(tokens[p].lastIndex { $0.word.start <= time } ?? 0, tokenRanges[p].count - 1)
        return (p, NSRange(location: starts[p] + tokenRanges[p][t].location, length: tokenRanges[p][t].length))
    }

    func remapPlayhead() {
        guard playhead != nil, let time = editor.player?.time, let (p, range) = playheadRange(at: time) else { return }
        playhead = range
        textView?.playhead = range
        textView?.playingParagraph = p
    }

    func center(_ range: NSRange) {
        guard let textView else { return }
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
        revealPending()
    }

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

    func paragraphs(in rect: NSRect) -> Range<Int> {
        guard !starts.isEmpty else { return 0..<0 }
        let first = paragraph(atY: rect.minY) ?? 0, last = paragraph(atY: rect.maxY) ?? paragraphs.count - 1
        return max(0, first - 1)..<min(paragraphs.count, last + 2)
    }

    func paragraph(atY y: CGFloat) -> Int? {
        guard let textView, let layout = textView.textLayoutManager, let content = layout.textContentManager,
            let fragment = layout.textLayoutFragment(
                for: CGPoint(x: textView.gutter + 4, y: max(0, y - textView.textContainerOrigin.y)))
        else { return nil }
        return paragraphIndex(at: content.offset(from: content.documentRange.location, to: fragment.rangeInElement.location))
    }

    func topPlace() -> (word: Int, offset: CGFloat)? {
        guard let textView, !starts.isEmpty, !textView.visibleRect.isEmpty,
            let p = paragraph(atY: textView.visibleRect.minY), p < paragraphs.count, let top = lines(ofParagraph: p)?.top
        else { return nil }
        return (paragraphs[p].words.lowerBound, top - textView.visibleRect.minY)
    }

    func restore(_ place: (word: Int, offset: CGFloat)?, settled: Bool = false) {
        guard let place, let textView, !textView.visibleRect.isEmpty,
            let p = paragraphs.firstIndex(where: { $0.words.contains(place.word) }), p < starts.count
        else { return }
        let start = NSRange(location: starts[p], length: 0)
        textView.layOut(through: start)
        textView.scrollRangeToVisible(start)
        for _ in 0..<(settled ? 2 : 1) {
            guard let top = lines(ofParagraph: p)?.top else { return }
            let visible = textView.visibleRect
            textView.scroll(NSPoint(
                x: visible.minX, y: max(0, min(top - place.offset, textView.bounds.height - visible.height))))
            textView.textLayoutManager?.textViewportLayoutController.layoutViewport()
        }
        textView.needsDisplay = true
    }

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
