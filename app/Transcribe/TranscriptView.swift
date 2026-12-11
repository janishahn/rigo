import AppKit
import SwiftUI
import TranscribeKit

struct TranscriptView: NSViewRepresentable {
    let document: ProjectDocument
    let id: UUID
    let editor: EditorModel
    let transcript: Transcript
    let time: TimeInterval?
    let isPlaying: Bool
    let showsOriginal: Bool
    @Environment(\.undoManager) private var undoManager

    func makeCoordinator() -> Coordinator {
        Coordinator(document: document, id: id, editor: editor, transcript: transcript)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ReadableTextView(usingTextLayoutManager: true)
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = false
        textView.importsGraphics = false
        textView.usesFontPanel = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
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
        textView.drawsBackground = true
        textView.backgroundColor = Palette.paper
        textView.insertionPointColor = .controlAccentColor
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = .width
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(String(localized: "Transcript"))
        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = Palette.paper

        let coordinator = context.coordinator
        coordinator.undoManager = undoManager
        coordinator.textView = textView
        textView.delegate = coordinator
        textView.textStorage?.delegate = coordinator
        textView.coordinator = coordinator
        coordinator.showsOriginal = showsOriginal
        coordinator.render()
        editor.transcriptView = coordinator
        editor.checking = nil
        DispatchQueue.main.async { coordinator.revealPending() }
        NotificationCenter.default.addObserver(
            coordinator, selector: #selector(Coordinator.scrolled), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        NotificationCenter.default.addObserver(
            coordinator, selector: #selector(Coordinator.userScrolled), name: NSScrollView.willStartLiveScrollNotification,
            object: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.undoManager = undoManager
        coordinator.update(transcript, showsOriginal: showsOriginal)
        coordinator.textView?.isPlaying = isPlaying
        coordinator.showPlayhead(at: time, following: isPlaying)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate, NSPopoverDelegate {
        let document: ProjectDocument
        let id: UUID
        let editor: EditorModel
        weak var textView: ReadableTextView?
        var undoManager: UndoManager?
        private(set) var transcript: Transcript
        var showsOriginal = false

        private(set) var paragraphs: [Transcript.Paragraph]
        private(set) var paragraphStarts: [TimeInterval]
        var starts: [Int] = []
        private(set) var tokens: [[Transcript.Token]] = []
        var tokenRanges: [[NSRange]] = []
        private(set) var marks: [[Mark]] = []
        var laughTags: [[(range: NSRange, laugh: Transcript.Laugh)]] = []
        let tagLanguage: Transcript.TagLanguage
        var edited: NSRange?
        var playhead: NSRange?
        var seenJumps = 0
        var ready = false
        var checkPopover: NSPopover?
        var checking: (paragraph: Int, mark: Mark)? {
            didSet { editor.checking = checking }
        }
        var visit: (words: Range<Int>, corrections: [Int: String])?
        var typed: NSRange?
        var seen = 0
        let spellLanguage: String?

        init(document: ProjectDocument, id: UUID, editor: EditorModel, transcript: Transcript) {
            self.document = document
            self.id = id
            self.editor = editor
            self.transcript = transcript
            paragraphs = transcript.paragraphs
            paragraphStarts = paragraphs.map { transcript.words[$0.words.lowerBound].start }
            tagLanguage = transcript.tagLanguage
            spellLanguage = transcript.spellLanguage
        }

        var isTurnStart: [Bool] {
            paragraphs.indices.map { $0 == 0 || paragraphs[$0].speaker != paragraphs[$0 - 1].speaker }
        }

        func render() {
            guard let textView, let storage = textView.textStorage else { return }
            ready = false
            let turn = isTurnStart
            let text = NSMutableAttributedString()
            let laughs = transcript.laughs(in: paragraphs) { self.transcript.tokens(of: self.paragraphs[$0]) }
            for (p, paragraph) in paragraphs.enumerated() {
                if showsOriginal {
                    let words = transcript.words[paragraph.words].map(\.text).joined(separator: " ")
                    text.append(NSAttributedString(string: words, attributes: attributes(ofParagraph: p, turn)))
                } else {
                    text.append(reading(ofParagraph: p, laughs: laughs[p], in: transcript, turnStart: turn))
                }
                if p < paragraphs.count - 1 {
                    text.append(NSAttributedString(string: "\n", attributes: attributes(ofParagraph: p, turn)))
                }
            }
            storage.setAttributedString(text)
            textView.isEditable = !showsOriginal
            updateStarts()
            for p in paragraphs.indices { refresh(paragraph: p) }
            ready = true
            let word = Place[id].word
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            Place[id].word = word
            textView.needsDisplay = true
        }

        enum Showing {
            case keep
            case change
            case after
        }

        func update(_ new: Transcript, showsOriginal: Bool, showing: Showing? = nil) {
            storeEdits()
            guard textView?.hasMarkedText() != true else { return }
            let new = document.project.transcripts[id] ?? new
            let wasOriginal = self.showsOriginal
            self.showsOriginal = showsOriginal
            guard new != transcript || wasOriginal != showsOriginal else { return }
            let old = transcript
            transcript = new
            textView?.found = nil
            textView?.leftOff = nil
            let last = document.edits.last.flatMap { $0.id == id && $0.count > seen ? $0 : nil }
            if let last { seen = last.count }
            let showing = showing ?? (last?.origin == .undo || last?.origin == .redo ? .change : .keep)
            let place = topPlace()
            if wasOriginal != showsOriginal || new.speakerChanges != old.speakerChanges {
                let selection = textView?.selectedRange()
                func recognized(at location: Int, last: Bool) -> Int? {
                    guard let (p, t) = token(at: location) else { return nil }
                    return last ? tokens[p][t].recognized.last : tokens[p][t].recognized.first
                }
                let word = wasOriginal == showsOriginal ? nil : selection.flatMap { recognized(at: $0.location, last: false) }
                let lastWord = wasOriginal == showsOriginal ? nil
                    : selection.flatMap { $0.length > 0 ? recognized(at: NSMaxRange($0) - 1, last: true) : nil }
                paragraphs = new.paragraphs
                paragraphStarts = paragraphs.map { new.words[$0.words.lowerBound].start }
                textView?.playingParagraph = nil
                closeCheck()
                render()
                func tokenRange(of word: Int, last: Bool) -> NSRange? {
                    guard let p = paragraphs.firstIndex(where: { $0.words.contains(word) }) else { return nil }
                    let t = last ? tokens[p].lastIndex { $0.recognized.lowerBound <= word }
                        : tokens[p].firstIndex { $0.recognized.upperBound > word }
                    return t.flatMap { range(ofTokens: $0..<$0 + 1, inParagraph: p) } ?? NSRange(location: starts[p], length: 0)
                }
                if let word, let start = tokenRange(of: word, last: false) {
                    let end = lastWord.flatMap { tokenRange(of: $0, last: true) }.map(NSMaxRange) ?? start.location
                    textView?.setSelectedRange(NSRange(location: start.location, length: max(0, end - start.location)))
                } else if let selection, let length = textView?.string.utf16.count, NSMaxRange(selection) <= length {
                    textView?.setSelectedRange(selection)
                }
                restore(place)
            } else {
                let shown = !showsOriginal && patch(showing)
                for p in paragraphs.indices { refresh(paragraph: p) }
                if let checking, checking.paragraph >= marks.count || !marks[checking.paragraph].contains(checking.mark) {
                    closeCheck()
                }
                if !shown { restore(place) }
                remapPlayhead()
                textView?.needsDisplay = true
            }
            if last?.origin != .window, let visit {
                let was = old.wordCorrections(of: visit.words), now = transcript.wordCorrections(of: visit.words)
                var corrections = visit.corrections
                for word in Set(was.keys).union(now.keys) where was[word] != now[word] { corrections[word] = now[word] }
                self.visit = (visit.words, corrections)
            }
        }

        @discardableResult
        func patch(_ showing: Showing) -> Bool {
            guard let textView, let storage = textView.textStorage, !textView.hasMarkedText() else { return false }
            let laughs = transcript.laughs(in: paragraphs) { self.transcript.tokens(of: self.paragraphs[$0]) }
            let selection = textView.selectedRange(), before = starts
            var changes: [(p: Int, at: Int, old: Int, new: Int)] = []
            ready = false
            storage.beginEditing()
            for p in paragraphs.indices.reversed() {
                let body = bodyRange(ofParagraph: p)
                let new = reading(ofParagraph: p, laughs: laughs[p], in: transcript)
                let old = storage.attributedSubstring(from: body)
                var tagged: [Transcript.Laugh] = []
                old.enumerateAttribute(.laugh, in: NSRange(location: 0, length: old.length)) { value, _, _ in
                    if let tag = value as? LaughTag { tagged.append(tag.laugh) }
                }
                guard old.string != new.string || tagged != laughs[p].map(\.laugh) else { continue }
                let a = old.string as NSString, b = new.string as NSString
                var prefix = 0, suffix = 0
                while prefix < min(a.length, b.length), a.character(at: prefix) == b.character(at: prefix) { prefix += 1 }
                while suffix < min(a.length, b.length) - prefix,
                    a.character(at: a.length - 1 - suffix) == b.character(at: b.length - 1 - suffix)
                {
                    suffix += 1
                }
                storage.replaceCharacters(in: body, with: new)
                changes.insert((p, prefix, a.length - prefix - suffix, b.length - prefix - suffix), at: 0)
            }
            storage.endEditing()
            updateStarts()
            ready = true
            guard let first = changes.first, let last = changes.last else { return false }
            switch showing {
            case .change:
                let range = NSRange((starts[first.p] + first.at)..<(starts[last.p] + last.at + last.new))
                textView.setSelectedRange(range)
                textView.widthPlace = nil
                textView.scrollRangeToVisible(range)
            case .after:
                textView.setSelectedRange(NSRange(location: starts[last.p] + last.at + last.new, length: 0))
            case .keep:
                let moved = { (x: Int) -> Int in
                    var shift = 0
                    for change in changes {
                        let start = before[change.p] + change.at
                        if x >= start + change.old {
                            shift += change.new - change.old
                        } else if x > start {
                            return start + shift + min(x - start, change.new)
                        } else {
                            break
                        }
                    }
                    return x + shift
                }
                textView.setSelectedRange(NSRange(moved(selection.location)..<moved(NSMaxRange(selection))))
            }
            assert(matchesText(of: transcript), "The text no longer reads as the transcript has it.")
            return showing == .change
        }

        func matchesText(of transcript: Transcript) -> Bool {
            guard textView != nil else { return true }
            var laughs: [Transcript.Laugh] = []
            for p in paragraphs.indices {
                let contents = contents(ofParagraph: p)
                guard contents.text == transcript.text(of: paragraphs[p]) else { return false }
                laughs += contents.laughs
            }
            let order = { (a: Transcript.Laugh, b: Transcript.Laugh) in
                (a.start, a.end) < (b.start, b.end)
                    || (a.start, a.end) == (b.start, b.end) && a.speakers.lexicographicallyPrecedes(b.speakers)
            }
            return laughs.sorted(by: order) == (transcript.laughs ?? []).sorted(by: order)
        }

        func contents(ofParagraph p: Int) -> (text: String, laughs: [Transcript.Laugh]) {
            guard let storage = textView?.textStorage else { return ("", []) }
            var text = "", laughs: [Transcript.Laugh] = []
            storage.enumerateAttribute(.laugh, in: bodyRange(ofParagraph: p)) { value, range, _ in
                if let tag = value as? LaughTag {
                    laughs.append(tag.laugh)
                } else {
                    text += storage.mutableString.substring(with: range)
                }
            }
            return (text, laughs)
        }

        func reading(
            ofParagraph p: Int, laughs: [(laugh: Transcript.Laugh, after: Int)], in transcript: Transcript,
            turnStart: [Bool]? = nil
        ) -> NSAttributedString {
            let text = NSMutableAttributedString()
            let runs = transcript.reading(of: paragraphs[p], laughs: laughs) { self.tag($0, inParagraph: p, of: transcript) }
            for run in runs {
                text.append(
                    run.laugh.map { tagText(run.text, $0, inParagraph: p, turnStart: turnStart) }
                        ?? NSAttributedString(string: run.text, attributes: attributes(ofParagraph: p, turnStart)))
            }
            return text
        }

        func tag(_ laugh: Transcript.Laugh, inParagraph p: Int, of transcript: Transcript) -> String {
            transcript.tag(of: laugh, speaker: paragraphs[p].speaker, language: tagLanguage, name: transcript.speakerName)
        }

        func tagText(_ text: String, _ laugh: Transcript.Laugh, inParagraph p: Int, turnStart: [Bool]? = nil)
            -> NSAttributedString
        {
            var attributes = attributes(ofParagraph: p, turnStart)
            attributes[.foregroundColor] = NSColor.secondaryLabelColor
            attributes[.laugh] = LaughTag(laugh)
            return NSAttributedString(string: text, attributes: attributes)
        }

        func tag(at index: Int) -> (range: NSRange, laugh: Transcript.Laugh)? {
            guard let storage = textView?.textStorage, index >= 0, index < storage.length else { return nil }
            var range = NSRange()
            guard let tag = storage.attribute(
                .laugh, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) as? LaughTag
            else { return nil }
            return (range, tag.laugh)
        }

        func tag(under point: NSPoint) -> (range: NSRange, laugh: Transcript.Laugh)? {
            guard let textView else { return nil }
            let index = textView.characterIndexForInsertion(at: point)
            return [index, index - 1].lazy.compactMap { self.tag(at: $0) }.first { tag in
                textView.rects(for: tag.range).contains { $0.insetBy(dx: 0, dy: -3).contains(point) }
            }
        }

        func overWholeTags(_ range: NSRange) -> NSRange {
            var range = range
            if let tag = tag(at: range.location), tag.range.location < range.location { range = NSUnionRange(range, tag.range) }
            if range.length > 0, let tag = tag(at: NSMaxRange(range) - 1), NSMaxRange(tag.range) > NSMaxRange(range) {
                range = NSUnionRange(range, tag.range)
            }
            return range
        }

        func attributes(ofParagraph p: Int, _ turnStart: [Bool]? = nil) -> [NSAttributedString.Key: Any] {
            Style.body(turnStart: p > 0 && (turnStart ?? isTurnStart)[p], indent: ReadableTextView.gutter)
        }

        func updateStarts() {
            guard let string = textView?.string as NSString? else { return }
            starts = [0]
            var from = 0
            while from < string.length {
                let found = string.range(of: "\n", options: .literal, range: NSRange(from..<string.length))
                guard found.location != NSNotFound else { break }
                starts.append(found.location + 1)
                from = found.location + 1
            }
        }

        func paragraphIndex(at location: Int) -> Int {
            var low = 0, high = starts.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if starts[middle] <= location { low = middle } else { high = middle - 1 }
            }
            return low
        }

        func bodyRange(ofParagraph p: Int) -> NSRange {
            let end = p + 1 < starts.count ? starts[p + 1] - 1 : (textView?.string as NSString?)?.length ?? starts[p]
            return NSRange(starts[p]..<end)
        }

        func range(ofTokens range: Range<Int>, inParagraph p: Int) -> NSRange? {
            guard !range.isEmpty, range.upperBound <= tokenRanges[p].count else { return nil }
            return self.range(covering: range, inParagraph: p)
        }

        func shownRange(ofTokens range: Range<Int>, inParagraph p: Int) -> NSRange? {
            guard range.isEmpty, !tokenRanges[p].isEmpty else { return self.range(ofTokens: range, inParagraph: p) }
            let at = min(range.lowerBound, tokenRanges[p].count - 1)
            return self.range(covering: at..<at + 1, inParagraph: p)
        }

        func range(covering range: Range<Int>, inParagraph p: Int) -> NSRange? {
            guard range.upperBound <= tokenRanges[p].count else { return nil }
            let first = tokenRanges[p][range.lowerBound], last = tokenRanges[p][range.upperBound - 1]
            return NSRange(location: starts[p] + first.location, length: NSMaxRange(last) - first.location)
        }

        func refresh(paragraph p: Int) {
            guard let string = textView?.string as NSString?, let storage = textView?.textStorage else { return }
            let body = bodyRange(ofParagraph: p)
            var tags: [(range: NSRange, laugh: Transcript.Laugh)] = []
            storage.enumerateAttribute(.laugh, in: body) { value, range, _ in
                guard let tag = value as? LaughTag else { return }
                tags.append((NSRange(location: range.location - body.location, length: range.length), tag.laugh))
            }
            let isWord = { (i: Int) in
                !Style.isSpace(string.character(at: i)) && !tags.contains { NSLocationInRange(i - body.location, $0.range) }
            }
            var ranges: [NSRange] = []
            var i = body.location
            while i < NSMaxRange(body) {
                while i < NSMaxRange(body), !isWord(i) { i += 1 }
                let start = i
                while i < NSMaxRange(body), isWord(i) { i += 1 }
                if i > start { ranges.append(NSRange(location: start - body.location, length: i - start)) }
            }
            if tokens.count != paragraphs.count {
                tokens = Array(repeating: [], count: paragraphs.count)
                tokenRanges = Array(repeating: [], count: paragraphs.count)
                marks = Array(repeating: [], count: paragraphs.count)
                laughTags = Array(repeating: [], count: paragraphs.count)
            }
            tokenRanges[p] = ranges
            laughTags[p] = tags
            if showsOriginal {
                tokens[p] = paragraphs[p].words.map { Transcript.Token(word: transcript.words[$0], recognized: $0..<$0 + 1, changed: false) }
                marks[p] = []
            } else {
                tokens[p] = transcript.tokens(of: paragraphs[p])
                marks[p] = transcript.marks(in: paragraphs[p], tokens: tokens[p])
            }
        }

        func token(at location: Int) -> (paragraph: Int, token: Int)? {
            let p = paragraphIndex(at: location)
            guard !tokens[p].isEmpty else { return nil }
            let offset = location - starts[p]
            let t = tokenRanges[p].firstIndex { NSMaxRange($0) >= offset } ?? tokenRanges[p].count - 1
            return (p, min(t, tokens[p].count - 1))
        }

        func time(at location: Int) -> TimeInterval? {
            tag(at: location)?.laugh.start ?? token(at: location).map { tokens[$0.paragraph][$0.token].word.start }
        }

        func mark(at location: Int) -> (paragraph: Int, mark: Mark)? {
            guard let (p, t) = token(at: location) else { return nil }
            return marks[p].first { $0.tokens.contains(t) }.map { (p, $0) }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            shouldChange([range], [replacementString ?? ""], in: textView)
        }

        func textView(_ textView: NSTextView, shouldChangeTextInRanges ranges: [NSValue], replacementStrings: [String]?)
            -> Bool
        {
            shouldChange(ranges.map(\.rangeValue), replacementStrings ?? [], in: textView)
        }

        func shouldChange(_ ranges: [NSRange], _ replacements: [String], in textView: NSTextView) -> Bool {
            if !ready { return true }
            guard !showsOriginal, replacements.count == ranges.count,
                ranges.allSatisfy({ NSMaxRange($0) <= NSMaxRange(bodyRange(ofParagraph: paragraphIndex(at: $0.location))) })
            else {
                NSSound.beep()
                return false
            }
            let whole = ranges.map(overWholeTags)
            if whole != ranges {
                if whole.count == 1 {
                    DispatchQueue.main.async { [weak self] in self?.replace(whole[0], with: replacements[0]) }
                } else {
                    NSSound.beep()
                }
                return false
            }
            if replacements.contains(where: { $0.contains(where: \.isNewline) }) {
                if ranges.count == 1, replacements[0].contains(where: { !$0.isNewline }) {
                    insertFlattened(replacements[0], in: ranges[0], of: textView)
                } else {
                    NSSound.beep()
                }
                return false
            }
            closeCheck()
            return true
        }

        func insertFlattened(_ text: String, in range: NSRange, of textView: NSTextView) {
            let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.replace(range, with: flat)
            }
        }

        func replace(_ range: NSRange, with text: String) {
            replace(range, with: NSAttributedString(string: text, attributes: attributes(ofParagraph: paragraphIndex(at: range.location))))
        }

        func replace(_ range: NSRange, with text: NSAttributedString) {
            guard let textView, textView.shouldChangeText(in: range, replacementString: text.string) else { return }
            textView.textStorage?.replaceCharacters(in: range, with: text)
            textView.didChangeText()
            textView.setSelectedRange(NSRange(location: range.location + text.length, length: 0))
            storeEdits()
        }

        nonisolated func textStorage(
            _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                guard ready else { return }
                typed = editedRange
                edited = edited.map { NSUnionRange(NSRange(location: $0.location, length: max(0, $0.length + delta)), editedRange) } ?? editedRange
                DispatchQueue.main.async { [weak self] in self?.storeEdits() }
            }
        }

        func storeEdits() {
            guard let textView, let range = edited else { return }
            edited = nil
            updateStarts()
            let length = (textView.string as NSString).length
            let first = paragraphIndex(at: min(range.location, length))
            let last = paragraphIndex(at: min(max(range.location, NSMaxRange(range) - 1), length))
            let texts = (first...last).map { p in
                let (text, laughs) = contents(ofParagraph: p)
                var removed = laughTags[p].map(\.laugh), added: [Transcript.Laugh] = []
                for laugh in laughs {
                    if let i = removed.firstIndex(of: laugh) { removed.remove(at: i) } else { added.append(laugh) }
                }
                return Change.ParagraphText(words: paragraphs[p].words, text: text, removed: removed, added: added)
            }
            let latest = document.project.transcripts[id] ?? transcript
            var shown = transcript
            do {
                guard (first...last).allSatisfy({ latest.text(of: paragraphs[$0]) == transcript.text(of: paragraphs[$0]) }) else {
                    throw Refusal(message: "The paragraph changed before the typing was stored.")
                }
                try shown.apply(.text(texts))
                try document.apply(.text(texts), to: id, by: .user, undoManager: undoManager)
            } catch {
                NSSound.beep()
                if latest != transcript {
                    update(latest, showsOriginal: showsOriginal)
                } else {
                    patch(.keep)
                    for p in first...last { refresh(paragraph: p) }
                }
                return
            }
            transcript = shown
            for p in first...last { refresh(paragraph: p) }
            remapPlayhead()
            textView.needsDisplay = true
            if let new = document.project.transcripts[id], new != shown { update(new, showsOriginal: showsOriginal) }
        }

        @discardableResult
        func make(_ change: Change, showing: Showing) -> Bool {
            storeEdits()
            do {
                guard try document.apply(change, to: id, by: .user, undoManager: undoManager) != nil else { return false }
            } catch {
                NSSound.beep()
                return false
            }
            if let new = document.project.transcripts[id] { update(new, showsOriginal: showsOriginal, showing: showing) }
            return true
        }

        func textDidChange(_ notification: Notification) {
            textView?.found = nil
            textView?.leftOff = nil
            updateStarts()
            textView?.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard ready, let textView else { return }
            if let leftOff = textView.leftOff, textView.selectedRange() != NSRange(location: leftOff.location, length: 0) {
                textView.leftOff = nil
            }
            let location = textView.selectedRange().location
            if typed.map({ $0.location <= location && location <= NSMaxRange($0) }) != true {
                typed = nil
                document.edits.closeTyping(id)
            }
            let p = paragraphIndex(at: location)
            if visit?.words != paragraphs[p].words {
                DispatchQueue.main.async { [weak self] in self?.enter(paragraph: p) }
            }
            textView.typingAttributes = attributes(ofParagraph: p)
            editor.caretTime = time(at: location)
            editor.caretMoved = true
            if let (p, t) = token(at: location) {
                Place[id].word = tokens[p][t].recognized.first ?? paragraphs[p].words.lowerBound
            }
            if let checking, let range = range(ofTokens: checking.mark.tokens, inParagraph: checking.paragraph),
                !NSLocationInRange(location, NSRange(location: range.location, length: range.length + 1))
            {
                closeCheck()
            }
        }

        func textView(
            _ textView: NSTextView, willChangeSelectionFromCharacterRanges old: [NSValue], toCharacterRanges new: [NSValue]
        ) -> [NSValue] {
            guard ready else { return new }
            let before = old.first?.rangeValue.location ?? 0
            return new.map { value in
                let range = value.rangeValue
                guard range.length == 0 else { return NSValue(range: overWholeTags(range)) }
                guard let tag = tag(at: range.location), tag.range.location < range.location else { return value }
                let end = NSMaxRange(tag.range)
                return NSValue(range: NSRange(location: before <= tag.range.location ? end : tag.range.location, length: 0))
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            undoManager
        }

        func enter(paragraph p: Int) {
            storeEdits()
            guard let textView, paragraphIndex(at: textView.selectedRange().location) == p, visit?.words != paragraphs[p].words
            else { return }
            if let visit, !showsOriginal, let spellLanguage {
                if NSSpellChecker.shared.isReady(for: spellLanguage) {
                    let corrections = transcript.laterCorrections(since: visit.corrections, in: visit.words, language: spellLanguage)
                    if !corrections.isEmpty, make(.laterCorrections(corrections), showing: .keep) {
                        editor.show(notice: String(localized: "Also corrected \(corrections.count) later occurrences"))
                    }
                } else {
                    let interviewID = id
                    Task { @MainActor [weak self] in
                        await NSSpellChecker.shared.warmWords(of: spellLanguage)
                        guard let self, self.id == interviewID, !self.showsOriginal else { return }
                        let corrections = self.transcript.laterCorrections(
                            since: visit.corrections, in: visit.words, language: spellLanguage)
                        if !corrections.isEmpty, self.make(.laterCorrections(corrections), showing: .keep) {
                            self.editor.show(notice: String(localized: "Also corrected \(corrections.count) later occurrences"))
                        }
                    }
                }
            }
            visit = (paragraphs[p].words, transcript.wordCorrections(in: paragraphs[p]))
        }

        func revealPending() {
            guard let pending = editor.reveal, pending.id == id, let textView, !textView.visibleRect.isEmpty else { return }
            editor.reveal = nil
            var words = pending.words, range: NSRange?
            if let address = pending.mark, let (paragraph, mark, marked) = transcript.mark(at: address) {
                if !showsOriginal, let p = paragraphs.firstIndex(where: { $0.words == paragraph.words }) {
                    range = shownRange(ofTokens: mark.tokens, inParagraph: p)
                } else {
                    let covered = marked[mark.tokens].map(\.recognized).filter { !$0.isEmpty }
                    if case .smoothed(let c) = mark.kind, let changed = transcript.smoothing?.changes[c].words {
                        words = changed
                    } else if let first = covered.first, let last = covered.last {
                        words = first.lowerBound..<last.upperBound
                    } else {
                        words = paragraph.words
                    }
                }
            }
            if range == nil, let words {
                for p in paragraphs.indices where paragraphs[p].words.overlaps(words) {
                    let touched = tokens[p].indices.filter { tokens[p][$0].recognized.overlaps(words) }
                    guard let first = touched.first, let last = touched.last,
                        let found = self.range(ofTokens: first..<last + 1, inParagraph: p)
                    else { continue }
                    range = range.map { NSUnionRange($0, found) } ?? found
                }
                if range == nil, let p = paragraphs.firstIndex(where: { $0.words.overlaps(words) }) {
                    range = bodyRange(ofParagraph: p)
                }
            }
            guard let range else { return }
            if editor.player?.isPlaying == true { editor.following = false }
            if pending.focuses, !editor.focusesTitle { textView.window?.makeFirstResponder(textView) }
            textView.setSelectedRange(NSRange(location: range.location, length: 0))
            textView.leftOff = pending.highlights ? nil : range
            center(range)
            if pending.highlights, range.length > 0 { textView.showFindIndicator(for: range) }
            textView.found = pending.highlights && !pending.focuses && range.length > 0 ? range : nil
        }

    }
}
