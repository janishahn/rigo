import AppKit
import SwiftUI
import TranscribeKit

/// The transcript as one editable text, one paragraph per line. Speaker names and times are drawn in a margin to
/// the left, with a pencil stroke down each speaker's turn; uncertain words, corrections and suggestions
/// are marked under the words. Laughter reads as grey tags such as "(lacht)", which the caret steps over and which
/// carry their laugh. Line breaks cannot be edited. The text is rendered once; after that the text view
/// owns it, with its own undo, and each changed paragraph is stored in the document as a correction.
struct TranscriptView: NSViewRepresentable {
    let document: ProjectDocument
    let id: UUID
    let editor: EditorModel
    /// The transcript as the document has it now; a change of its names, colours or marks redraws them.
    let transcript: Transcript
    /// The playback time, nil without a playable recording.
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
        NotificationCenter.default.addObserver(
            coordinator, selector: #selector(Coordinator.scrolled), name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView)
        // Dragging the scroller; the wheel and the trackpad reach the text view's scrollWheel.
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
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        let document: ProjectDocument
        let id: UUID
        let editor: EditorModel
        weak var textView: ReadableTextView?
        var undoManager: UndoManager?
        private(set) var transcript: Transcript
        var showsOriginal = false

        /// The paragraphs of the recognized words; they change only when the user gives words to another speaker.
        private(set) var paragraphs: [Transcript.Paragraph]
        /// When each paragraph starts in the recording, for finding the playhead's paragraph.
        private(set) var paragraphStarts: [TimeInterval]
        /// Where each paragraph starts in the text, in UTF-16 units. Edits cannot add or remove line breaks; only a
        /// change of speakers moves them.
        private var starts: [Int] = []
        /// Each paragraph's words as they read now, where they are in its line, and its marks.
        private(set) var tokens: [[Transcript.Token]] = []
        private var tokenRanges: [[NSRange]] = []
        private(set) var marks: [[Mark]] = []
        /// Each paragraph's laughter tags: where they are in its line, with the space that separates them, and their
        /// laughs.
        private var laughTags: [[(range: NSRange, laugh: Transcript.Laugh)]] = []
        /// The language of the laughter tags, from the recognized words, which do not change.
        let tagLanguage: Transcript.TagLanguage
        /// The text changed since the paragraphs were last stored, in the text as it is now.
        private var edited: NSRange?
        private var playhead: NSRange?
        /// The editor's count of jumps (seeks, clicks on a time) this view has scrolled to.
        private var seenJumps = 0
        /// False while the text is being set: the text view reports a selection change before the lines are known.
        private var ready = false
        /// The popover for the mark being checked, and that mark.
        private var checkPopover: NSPopover?
        private(set) var checking: (paragraph: Int, mark: Mark)?
        /// The paragraph the caret is in, with its corrections of single words as they were when the caret came in or
        /// undo, redo or the document last changed its text: those made since are the user's.
        private var visit: (paragraph: Int, corrections: [Int: String])?
        /// Whether an undo or redo changed the text since the paragraphs were last stored.
        private var undid = false
        /// True while corrections are applied further on, which moves neither the caret nor a check.
        private var propagating = false
        /// The spell checker's language for the transcript; without one, corrections are not applied further on.
        let spellLanguage: String?

        init(document: ProjectDocument, id: UUID, editor: EditorModel, transcript: Transcript) {
            self.document = document
            self.id = id
            self.editor = editor
            self.transcript = transcript
            paragraphs = transcript.paragraphs
            paragraphStarts = paragraphs.map { transcript.words[$0.words.lowerBound].start }
            tagLanguage = transcript.tagLanguage
            spellLanguage = transcript.language.map(\.rawValue).flatMap {
                NSSpellChecker.shared.availableLanguages.contains($0) ? $0 : nil
            }
        }

        var isTurnStart: [Bool] {
            paragraphs.indices.map { $0 == 0 || paragraphs[$0].speaker != paragraphs[$0 - 1].speaker }
        }

        // MARK: Rendering

        func render() {
            guard let textView, let storage = textView.textStorage else { return }
            ready = false
            let turn = isTurnStart
            textView.gutter = gutterWidth()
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
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            textView.needsDisplay = true
        }

        /// Takes a newer transcript from the document: redraws what depends on it, and renders the text again when
        /// it no longer matches, as after the document's own undo.
        func update(_ new: Transcript, showsOriginal: Bool) {
            // Text changes not stored yet go first, so the view's text and the document's are compared as they are.
            storeEdits()
            let new = document.project.transcripts[id] ?? new
            let wasOriginal = self.showsOriginal
            self.showsOriginal = showsOriginal
            guard new != transcript || wasOriginal != showsOriginal else { return }
            let old = transcript
            transcript = new
            if wasOriginal != showsOriginal || (!showsOriginal && !matchesText(of: new)) {
                let selection = textView?.selectedRange()
                render()
                if let selection, let length = textView?.string.utf16.count, NSMaxRange(selection) <= length {
                    textView?.setSelectedRange(selection)
                }
                visit = visit.map { ($0.paragraph, corrections(inParagraph: $0.paragraph)) }
                // Laughter heard in a transcript from before it was listened for changed the text without the text
                // view's undo, whose steps no longer fit the text.
                if old.laughs == nil, new.laughs != nil { undoManager?.removeAllActions() }
                return
            }
            if old.speakerNames != new.speakerNames { textView?.gutter = gutterWidth() }
            for p in paragraphs.indices { refresh(paragraph: p) }
            remapPlayhead()
            textView?.needsDisplay = true
        }

        /// Whether the text reads as the transcript has it: the same words, and tags for the same laughs, wherever
        /// they are.
        private func matchesText(of transcript: Transcript) -> Bool {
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

        /// A paragraph's text in the view without its laughter tags, which is what its correction stores, and the
        /// laughs of its tags.
        private func contents(ofParagraph p: Int) -> (text: String, laughs: [Transcript.Laugh]) {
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

        /// A paragraph's text as it reads, with the tags of its laughs, in its style.
        private func reading(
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

        /// A laugh's tag in a paragraph, with the transcript's names for the speakers.
        private func tag(_ laugh: Transcript.Laugh, inParagraph p: Int, of transcript: Transcript) -> String {
            transcript.tag(of: laugh, speaker: paragraphs[p].speaker, language: tagLanguage, name: transcript.speakerName)
        }

        /// A tag in the paragraph's style, in grey: a note, not what was said. It carries its laugh.
        private func tagText(_ text: String, _ laugh: Transcript.Laugh, inParagraph p: Int, turnStart: [Bool]? = nil)
            -> NSAttributedString
        {
            var attributes = attributes(ofParagraph: p, turnStart)
            attributes[.foregroundColor] = NSColor.secondaryLabelColor
            attributes[.laugh] = LaughTag(laugh)
            return NSAttributedString(string: text, attributes: attributes)
        }

        /// The laughter tag of the character at `index`, if it is part of one.
        func tag(at index: Int) -> (range: NSRange, laugh: Transcript.Laugh)? {
            guard let storage = textView?.textStorage, index >= 0, index < storage.length else { return nil }
            var range = NSRange()
            guard let tag = storage.attribute(
                .laugh, at: index, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) as? LaughTag
            else { return nil }
            return (range, tag.laugh)
        }

        /// The laughter tag under a point of the text view.
        func tag(under point: NSPoint) -> (range: NSRange, laugh: Transcript.Laugh)? {
            guard let textView else { return nil }
            let index = textView.characterIndexForInsertion(at: point)
            return [index, index - 1].lazy.compactMap { self.tag(at: $0) }.first { tag in
                textView.rects(for: tag.range).contains { $0.insetBy(dx: 0, dy: -3).contains(point) }
            }
        }

        /// A range grown to take whole laughter tags where it starts or ends inside one.
        private func overWholeTags(_ range: NSRange) -> NSRange {
            var range = range
            if let tag = tag(at: range.location), tag.range.location < range.location { range = NSUnionRange(range, tag.range) }
            if range.length > 0, let tag = tag(at: NSMaxRange(range) - 1), NSMaxRange(tag.range) > NSMaxRange(range) {
                range = NSUnionRange(range, tag.range)
            }
            return range
        }

        private func attributes(ofParagraph p: Int, _ turnStart: [Bool]? = nil) -> [NSAttributedString.Key: Any] {
            Style.body(turnStart: p > 0 && (turnStart ?? isTurnStart)[p], indent: textView?.gutter ?? 96)
        }

        /// The margin's width: room for the longest speaker name.
        private func gutterWidth() -> CGFloat {
            let widest = (0..<transcript.speakerCount).map {
                (transcript.speakerName($0) as NSString).size(withAttributes: [.font: Style.nameFont]).width
            }.max() ?? 60
            return min(max(widest + 28, 88), 180)
        }

        // MARK: Paragraphs and words

        private func updateStarts() {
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

        /// A paragraph's text in the view, without its line break.
        func bodyRange(ofParagraph p: Int) -> NSRange {
            let end = p + 1 < starts.count ? starts[p + 1] - 1 : (textView?.string as NSString?)?.length ?? starts[p]
            return NSRange(starts[p]..<end)
        }

        /// Where the tokens of a paragraph are in the text.
        func range(ofTokens range: Range<Int>, inParagraph p: Int) -> NSRange? {
            guard !range.isEmpty, range.upperBound <= tokenRanges[p].count else { return nil }
            let first = tokenRanges[p][range.lowerBound], last = tokenRanges[p][range.upperBound - 1]
            return NSRange(location: starts[p] + first.location, length: NSMaxRange(last) - first.location)
        }

        private func refresh(paragraph p: Int) {
            guard let string = textView?.string as NSString?, let storage = textView?.textStorage else { return }
            let body = bodyRange(ofParagraph: p)
            var tags: [(range: NSRange, laugh: Transcript.Laugh)] = []
            storage.enumerateAttribute(.laugh, in: body) { value, range, _ in
                guard let tag = value as? LaughTag else { return }
                tags.append((NSRange(location: range.location - body.location, length: range.length), tag.laugh))
            }
            // The words are what is between spaces and tags.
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
                marks[p] = tokens[p].indices.compactMap { j in
                    let word = tokens[p][j].word, index = tokens[p][j].recognized.lowerBound
                    return transcript.isUncertain(index)
                        ? Mark(kind: .uncertain(words: index..<index + 1, confidence: word.confidence), tokens: j..<j + 1)
                        : nil
                }
            } else {
                tokens[p] = transcript.tokens(of: paragraphs[p])
                marks[p] = transcript.marks(in: paragraphs[p], tokens: tokens[p])
            }
        }

        /// The paragraph and token at a location, or the next token.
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

        // MARK: Editing

        /// Edits stay inside one paragraph: line breaks cannot change. Pasted line breaks become spaces. Undo and
        /// redo pass.
        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            shouldChange([range], [replacementString ?? ""], in: textView)
        }

        func textView(_ textView: NSTextView, shouldChangeTextInRanges ranges: [NSValue], replacementStrings: [String]?)
            -> Bool
        {
            shouldChange(ranges.map(\.rangeValue), replacementStrings ?? [], in: textView)
        }

        private func shouldChange(_ ranges: [NSRange], _ replacements: [String], in textView: NSTextView) -> Bool {
            if !ready || textView.undoManager?.isUndoing == true || textView.undoManager?.isRedoing == true { return true }
            guard !showsOriginal, replacements.count == ranges.count,
                ranges.allSatisfy({ NSMaxRange($0) <= NSMaxRange(bodyRange(ofParagraph: paragraphIndex(at: $0.location))) })
            else {
                NSSound.beep()
                return false
            }
            // A laughter tag goes whole: deleting a character of it, as Delete next to it does, deletes it all.
            let whole = ranges.map(overWholeTags)
            if whole != ranges {
                if whole.count == 1 {
                    DispatchQueue.main.async { [weak self] in self?.replace(whole[0], with: replacements[0]) }
                } else {
                    NSSound.beep()
                }
                return false
            }
            // Pasting comes this way too: text with line breaks is inserted again with spaces. Return alone does
            // nothing.
            if replacements.contains(where: { $0.contains(where: \.isNewline) }) {
                if ranges.count == 1, replacements[0].contains(where: { !$0.isNewline }) {
                    insertFlattened(replacements[0], in: ranges[0], of: textView)
                } else {
                    NSSound.beep()
                }
                return false
            }
            if !propagating { closeCheck() }
            return true
        }

        /// Inserts text with its line breaks turned into spaces, as its own change, after the rejected one.
        private func insertFlattened(_ text: String, in range: NSRange, of textView: NSTextView) {
            let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.replace(range, with: flat)
            }
        }

        /// Replaces text as the user would, so it can be undone with the rest of the typing.
        @discardableResult
        func replace(_ range: NSRange, with text: String) -> Bool {
            replace(range, with: NSAttributedString(string: text, attributes: attributes(ofParagraph: paragraphIndex(at: range.location))))
        }

        @discardableResult
        func replace(_ range: NSRange, with text: NSAttributedString) -> Bool {
            guard let textView else { return false }
            // Its own undo step, not part of the typing before it.
            textView.breakUndoCoalescing()
            guard textView.shouldChangeText(in: range, replacementString: text.string) else { return false }
            textView.textStorage?.replaceCharacters(in: range, with: text)
            textView.didChangeText()
            storeEdits()
            textView.setSelectedRange(NSRange(location: range.location + text.length, length: 0))
            return true
        }

        /// Replaces words, keeping the laughter tags among them after the new words.
        @discardableResult
        func replaceWords(_ range: NSRange, with text: String) -> Bool {
            guard let storage = textView?.textStorage else { return false }
            let new = NSMutableAttributedString(string: text, attributes: attributes(ofParagraph: paragraphIndex(at: range.location)))
            storage.enumerateAttribute(.laugh, in: range) { value, tag, _ in
                if value != nil { new.append(storage.attributedSubstring(from: tag)) }
            }
            return replace(range, with: new)
        }

        /// Every change of the text passes here, typing as well as undo and redo, which the text view makes
        /// without asking its delegate. The paragraphs are stored once the text storage has finished the change.
        nonisolated func textStorage(
            _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters) else { return }
            MainActor.assumeIsolated {
                guard ready else { return }
                if undoManager?.isUndoing == true || undoManager?.isRedoing == true { undid = true }
                edited = edited.map { NSUnionRange(NSRange(location: $0.location, length: max(0, $0.length + delta)), editedRange) } ?? editedRange
                DispatchQueue.main.async { [weak self] in self?.storeEdits() }
            }
        }

        /// Stores the paragraphs the text changed in, as corrections.
        func storeEdits() {
            guard let textView else { return }
            // Undo and redo of a change of speakers have put the line breaks where the document's paragraphs start.
            if let stored = document.project.transcripts[id], stored.speakerChanges != transcript.speakerChanges {
                adoptParagraphs(of: stored)
            }
            guard let range = edited else { return }
            edited = nil
            updateStarts()
            let length = (textView.string as NSString).length
            let first = paragraphIndex(at: min(range.location, length)), last = paragraphIndex(at: min(NSMaxRange(range), length))
            for p in first...last {
                let (text, laughs) = contents(ofParagraph: p)
                var removed = laughTags[p].map(\.laugh), added: [Transcript.Laugh] = []
                for laugh in laughs {
                    if let i = removed.firstIndex(of: laugh) { removed.remove(at: i) } else { added.append(laugh) }
                }
                document.setText(text, of: paragraphs[p], in: id, removing: removed, adding: added)
            }
            if let new = document.project.transcripts[id] { transcript = new }
            for p in first...last { refresh(paragraph: p) }
            // Corrections that undo or redo bring back are not taught again.
            if undid {
                undid = false
                visit = visit.map { ($0.paragraph, corrections(inParagraph: $0.paragraph)) }
            }
            remapPlayhead()
            textView.needsDisplay = true
        }

        func textDidChange(_ notification: Notification) {
            textView?.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard ready, !propagating, let textView else { return }
            let location = textView.selectedRange().location
            let p = paragraphIndex(at: location)
            if visit?.paragraph != p {
                DispatchQueue.main.async { [weak self] in self?.enter(paragraph: p) }
            }
            // Typing takes the style of its paragraph, including its spacing.
            textView.typingAttributes = attributes(ofParagraph: p)
            editor.caretTime = time(at: location)
            editor.caretMoved = true
            if let checking, let range = range(ofTokens: checking.mark.tokens, inParagraph: checking.paragraph),
                !NSLocationInRange(location, NSRange(location: range.location, length: range.length + 1))
            {
                closeCheck()
            }
        }

        /// The caret steps over a laughter tag, and a selection takes all of it or none of it.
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

        // MARK: Correcting further on

        /// The caret came into another paragraph: the corrections the user made in the one it left are applied
        /// further on.
        private func enter(paragraph p: Int) {
            storeEdits()
            guard let textView, visit?.paragraph != p, paragraphIndex(at: textView.selectedRange().location) == p
            else { return }
            if let visit { correctFurther(from: visit) }
            visit = (p, corrections(inParagraph: p))
        }

        /// A paragraph's corrections that replace one recognized word with one word: the word now, by recognized word.
        private func corrections(inParagraph p: Int) -> [Int: String] {
            var out: [Int: String] = [:]
            for (j, token) in tokens[p].enumerated() where token.changed && token.recognized.count == 1 {
                // Changed words next to each other replace their recognized words together.
                if (j == 0 || !tokens[p][j - 1].changed) && (j + 1 == tokens[p].count || !tokens[p][j + 1].changed) {
                    out[token.recognized.lowerBound] = token.word.text
                }
            }
            return out
        }

        /// Applies the corrections the user made while in a paragraph to the same recognized word further on, where
        /// nobody has changed it or said it is right, as one change that undo takes back first. A correction counts
        /// when it replaces a word of at least 4 letters that the spell checker knows neither in the transcript's
        /// language nor in English, whatever the case of its first letter, with a name or a word the spell checker
        /// does not know: a word the recognizer made up, which it makes up again where the same is said. Words are
        /// compared with their case, apart from the first letter, and without their punctuation, which each keeps.
        /// On the benchmark's oral history (26 hours) that replaces 11 words an hour, 85 % of them rightly and none
        /// that was right; the others get the name in another form ("Zwickau" where "Zwickauer" was said).
        private func correctFurther(from visit: (paragraph: Int, corrections: [Int: String])) {
            guard !showsOriginal, let language = spellLanguage, let textView else { return }
            let p = visit.paragraph
            var loaded: Set<String> = []
            let rejected = { (word: String, language: String) in
                if loaded.insert(language).inserted { NSSpellChecker.shared.loadWords(of: language) }
                return NSSpellChecker.shared.checkSpelling(
                    of: word, startingAt: 0, language: language, wrap: false, inSpellDocumentWithTag: 0, wordCount: nil
                ).location != NSNotFound
            }
            // The words each recognized form was corrected to, with the first recognized word corrected.
            var learned: [String: [(word: String, after: Int)]] = [:]
            for (i, text) in corrections(inParagraph: p).sorted(by: { $0.key < $1.key }) where visit.corrections[i] != text {
                let old = Self.parts(of: transcript.words[i].text).core, word = Self.parts(of: text).core
                let j = tokens[p].firstIndex { $0.changed && $0.recognized == i..<i + 1 }!
                let sentenceStart = j == 0 || tokens[p][j - 1].word.text.last.map(".?!:".contains) == true
                guard old.count >= 4, let first = word.first, Self.key(old) != Self.key(word),
                    !word.contains(where: \.isNumber), rejected(word, language) || first.isUppercase && !sentenceStart,
                    [old, old.prefix(1).uppercased() + old.dropFirst(), old.prefix(1).lowercased() + old.dropFirst()]
                        .allSatisfy({ rejected($0, language) && rejected($0, "en") })
                else { continue }
                learned[Self.key(old), default: []].append((word, i))
            }
            // A form corrected to two different words is left alone.
            let rules = learned.compactMapValues { Set($0.map(\.word)).count == 1 ? $0[0] : nil }
            guard !rules.isEmpty else { return }
            var targets: [(range: NSRange, text: String)] = []
            for q in p..<paragraphs.count {
                for (j, token) in tokens[q].enumerated() where !token.changed {
                    let i = token.recognized.lowerBound, parts = Self.parts(of: token.word.text)
                    guard let rule = rules[Self.key(parts.core)], i > rule.after, !transcript.confirmed.contains(i),
                        let range = range(ofTokens: j..<j + 1, inParagraph: q)
                    else { continue }
                    targets.append((range, parts.prefix + rule.word + parts.suffix))
                }
            }
            guard !targets.isEmpty else { return }
            // The check of a word that changes closes; another stays open.
            if let checking, let range = range(ofTokens: checking.mark.tokens, inParagraph: checking.paragraph),
                targets.contains(where: { NSIntersectionRange($0.range, range).length > 0 })
            {
                closeCheck()
            }
            // The selection stays on its text: it moves with the words replaced before it, and to the end of a word
            // it was in that got shorter.
            let selection = textView.selectedRange()
            var start = selection.location, end = NSMaxRange(selection)
            let moved = { (x: Int, range: NSRange, length: Int) in
                x >= NSMaxRange(range) ? x + length - range.length : min(x, range.location + length)
            }
            propagating = true
            undoManager?.beginUndoGrouping()
            for target in targets.reversed() {
                let length = (target.text as NSString).length
                start = moved(start, target.range, length)
                end = moved(end, target.range, length)
                replaceWords(target.range, with: target.text)
            }
            undoManager?.endUndoGrouping()
            undoManager?.setActionName(String(localized: "Correct Later Occurrences"))
            propagating = false
            textView.setSelectedRange(NSRange(start..<end))
            editor.show(notice: String(localized: "Also corrected \(targets.count) later occurrences"))
        }

        /// A word without the punctuation around it, and that punctuation.
        private static func parts(of word: String) -> (prefix: String, core: String, suffix: String) {
            let isLetter = { (c: Character) in c.isLetter || c.isNumber }
            let start = word.firstIndex(where: isLetter) ?? word.endIndex
            let end = word[start...].lastIndex(where: isLetter).map(word.index(after:)) ?? start
            return (String(word[..<start]), String(word[start..<end]), String(word[end...]))
        }

        /// A word as corrections compare it, with its first letter in lower case.
        private static func key(_ word: String) -> String {
            word.prefix(1).lowercased() + word.dropFirst()
        }

        // MARK: Actions on marks

        /// Selects the words of a mark, shows them, and offers what can be done with them.
        func focus(paragraph p: Int, mark: Mark) {
            guard let textView, let range = range(ofTokens: mark.tokens, inParagraph: p) else { return }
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

        func showCheck(paragraph p: Int, mark: Mark) {
            guard let textView, let range = range(ofTokens: mark.tokens, inParagraph: p),
                let anchor = textView.rects(for: range).first
            else { return }
            closeCheck()
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = true
            let content = NSHostingController(
                rootView: CheckPopover(mark: mark, transcript: transcript, text: tokens[p][mark.tokens].map(\.word.text).joined(separator: " ")) {
                    [weak self] action in self?.perform(action, paragraph: p, mark: mark)
                })
            popover.contentViewController = content
            // Sized before it shows: sized later, it can stay where its first size put it, away from the words.
            popover.contentSize = content.view.fittingSize
            popover.show(relativeTo: anchor, of: textView, preferredEdge: .maxY)
            // The text keeps the keyboard, so typing corrects the words; Return and Delete act on the popover.
            textView.window?.makeFirstResponder(textView)
            checkPopover = popover
            checking = (p, mark)
        }

        func closeCheck() {
            checkPopover?.close()
            checkPopover = nil
            checking = nil
        }

        enum CheckAction {
            case play, looksRight, accept, dismiss, revert
        }

        func perform(_ action: CheckAction, paragraph p: Int, mark: Mark) {
            storeEdits()
            switch action {
            case .play:
                let words = tokens[p][mark.tokens]
                if let first = words.first, let last = words.last { editor.playClip(from: first.word.start, to: last.word.end) }
                return
            case .looksRight:
                guard case .uncertain(let words, _) = mark.kind else { return }
                document.update(id, "Looks Right", undoManager: undoManager) { $0.confirmed.formUnion(words) }
            case .accept:
                guard let range = range(ofTokens: mark.tokens, inParagraph: p) else { return }
                undoManager?.beginUndoGrouping()
                switch mark.kind {
                case .suggestion(let m):
                    if replaceWords(range, with: transcript.matches[m].text) {
                        document.update(id, "Accept Suggestion", undoManager: undoManager) { $0.matches[m].state = .accepted }
                    }
                case .heard(let a):
                    if replaceWords(range, with: transcript.alternatives![a].text) {
                        document.update(id, "Replace", undoManager: undoManager) { $0.alternatives![a].state = .accepted }
                    }
                case .uncertain, .correction:
                    break
                }
                undoManager?.endUndoGrouping()
            case .dismiss:
                switch mark.kind {
                case .suggestion(let m):
                    document.update(id, "Dismiss Suggestion", undoManager: undoManager) { $0.matches[m].state = .dismissed }
                case .heard(let a):
                    document.update(id, "Keep Words", undoManager: undoManager) { $0.alternatives![a].state = .dismissed }
                case .uncertain, .correction:
                    return
                }
            case .revert:
                guard case .correction(let original, let term) = mark.kind,
                    let range = range(ofTokens: mark.tokens, inParagraph: p)
                else { return }
                // Read before the text changes under the tokens.
                let recognized = tokens[p][mark.tokens.lowerBound].recognized
                let text = tokens[p][mark.tokens].map(\.word.text).joined(separator: " ")
                undoManager?.beginUndoGrouping()
                if replaceWords(range, with: original) {
                    // A dictionary match or a second opinion that made the change is set aside.
                    document.update(id, "Revert", undoManager: undoManager) { transcript in
                        for i in transcript.matches.indices
                        where transcript.matches[i].words == recognized && transcript.matches[i].text == text {
                            transcript.matches[i].state = .dismissed
                        }
                        for i in transcript.alternatives?.indices ?? 0..<0
                        where transcript.alternatives![i].words == recognized && transcript.alternatives![i].text == text {
                            transcript.alternatives![i].state = .dismissed
                        }
                    }
                }
                undoManager?.endUndoGrouping()
                undoManager?.setActionName(String(localized: "Revert to Original"))
            }
            closeCheck()
        }

        /// Puts back the recognized text of every changed paragraph, as one change that can be undone.
        func revertAll() {
            storeEdits()
            closeCheck()
            undoManager?.beginUndoGrouping()
            var original = transcript
            original.edits = []
            for p in paragraphs.indices.reversed() {
                let words = transcript.words[paragraphs[p].words]
                let (text, laughs) = contents(ofParagraph: p)
                guard text != words.map(\.text).joined(separator: " ") else { continue }
                // Its laughs stay, among the recognized words.
                let placed = laughs.map { laugh in (laugh: laugh, after: words.count { $0.start < laugh.start }) }
                    .sorted { $0.after < $1.after }
                replace(bodyRange(ofParagraph: p), with: reading(ofParagraph: p, laughs: placed, in: original))
            }
            document.update(id, "Revert All Corrections", undoManager: undoManager) { transcript in
                for i in transcript.matches.indices where transcript.matches[i].state == .accepted {
                    transcript.matches[i].state = .dismissed
                }
                for i in transcript.alternatives?.indices ?? 0..<0 where transcript.alternatives![i].state == .accepted {
                    transcript.alternatives![i].state = .dismissed
                }
            }
            undoManager?.endUndoGrouping()
            undoManager?.setActionName(String(localized: "Revert All Corrections"))
        }

        /// What the keyboard does while a mark is being checked: Return accepts a suggestion, Delete dismisses it.
        /// Words heard differently are kept with Return and replaced with Tab: Apple's words are right a third of the
        /// time.
        func handleCheckKey(_ event: NSEvent) -> Bool {
            guard let checking, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return false }
            switch (event.keyCode, checking.mark.kind) {
            case (36, .uncertain), (76, .uncertain):
                perform(.looksRight, paragraph: checking.paragraph, mark: checking.mark)
            case (36, .suggestion), (76, .suggestion), (48, .heard):
                perform(.accept, paragraph: checking.paragraph, mark: checking.mark)
            case (51, .suggestion), (36, .heard), (76, .heard):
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
            let location = textView.selectedRange().location
            let here = token(at: location) ?? (0, 0)
            let filter = editor.reviewShown ? editor.reviewFilter : .everything
            let all = marks.enumerated().flatMap { p, list in
                list.filter { $0.needsCheck && filter.shows($0, in: transcript) }.map { (p, $0) }
            }
            guard !all.isEmpty else {
                NSSound.beep()
                return
            }
            let isAfter = { (item: (Int, Mark)) in
                item.0 > here.paragraph || (item.0 == here.paragraph && item.1.tokens.lowerBound > here.token)
                    || (item.0 == here.paragraph && item.1.tokens.lowerBound == here.token && self.checking == nil)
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
                rootView: RenameSpeaker(transcript: transcript, speaker: speaker) { [weak self, weak popover] name, color in
                    popover?.performClose(nil)
                    self?.setSpeaker(speaker, name: name, color: color)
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

        func setSpeaker(_ speaker: Int, name: String, color: Int) {
            storeEdits()
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            undoManager?.beginUndoGrouping()
            defer {
                retag()
                undoManager?.endUndoGrouping()
                undoManager?.setActionName(String(localized: "Rename Speaker"))
            }
            document.update(id, "Rename Speaker", undoManager: undoManager) { transcript in
                while transcript.speakerNames.count <= speaker { transcript.speakerNames.append(nil) }
                while transcript.speakerColors.count <= speaker { transcript.speakerColors.append(nil) }
                transcript.speakerNames[speaker] = trimmed.isEmpty || trimmed == Transcript.defaultName(of: speaker) ? nil : trimmed
                // Two speakers never share a colour: the one that had it takes this speaker's old colour.
                let old = transcript.colorIndex(of: speaker)
                for other in 0..<transcript.speakerCount where other != speaker && transcript.colorIndex(of: other) == color {
                    while transcript.speakerColors.count <= other { transcript.speakerColors.append(nil) }
                    transcript.speakerColors[other] = old
                }
                transcript.speakerColors[speaker] = color
            }
        }

        /// The recognized words a change of speaker takes: those of the selected words, or the caret's paragraph; nil
        /// when the selection has only added words or laughter.
        private func assignable(_ selection: NSRange) -> Range<Int>? {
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

        /// Gives recognized words to a speaker, or to a new one, as one step that can be undone. The line breaks move
        /// to where the paragraphs now start as changes of the text, so the text view's undo puts them back, and the
        /// paragraphs whose words changed store their text as it reads, which keeps their corrections.
        func assign(_ words: Range<Int>, to speaker: Int) {
            guard !showsOriginal, let textView, let storage = textView.textStorage,
                transcript.speakers[words].contains(where: { $0 != speaker })
            else { return }
            closeCheck()
            storeEdits()
            let change = Transcript.SpeakerChange(words: words, speaker: speaker)
            var changed = transcript
            changed.speakerChanges.append(change)
            let old = paragraphs, next = changed.paragraphs
            let now = Set(next.dropFirst().map(\.words.lowerBound)), before = Set(old.dropFirst().map(\.words.lowerBound))
            var breaks: [(range: NSRange, text: String)] = []
            // A paragraph that joins the one before: its line break becomes a space, or nothing next to an empty line.
            for q in old.indices.dropFirst() where !now.contains(old[q].words.lowerBound) {
                let empty = bodyRange(ofParagraph: q - 1).length == 0 || bodyRange(ofParagraph: q).length == 0
                breaks.append((NSRange(location: starts[q] - 1, length: 1), empty ? "" : " "))
            }
            // A paragraph that starts inside one: a line break before its first word as it reads, in place of the
            // space there.
            for start in now.subtracting(before).sorted() {
                let p = old.lastIndex { $0.words.lowerBound < start }!
                let j = tokens[p].indices.first {
                    !tokens[p][$0].recognized.isEmpty && tokens[p][$0].recognized.lowerBound >= start && $0 < tokenRanges[p].count
                }
                let location = j.map { starts[p] + tokenRanges[p][$0].location } ?? NSMaxRange(bodyRange(ofParagraph: p))
                let space = NSRange(location: location - 1, length: 1)
                if location > starts[p], Style.isSpace(storage.mutableString.character(at: location - 1)),
                    tag(at: location - 1) == nil, !breaks.contains(where: { $0.range == space })
                {
                    breaks.append((space, "\n"))
                } else {
                    breaks.append((NSRange(location: location, length: 0), "\n"))
                }
            }
            // The selection stays on its text.
            let selection = textView.selectedRange()
            var from = selection.location, to = NSMaxRange(selection)
            let moved = { (x: Int, range: NSRange, length: Int) in
                x >= NSMaxRange(range) ? x + length - range.length : min(x, range.location + length)
            }
            textView.breakUndoCoalescing()
            undoManager?.beginUndoGrouping()
            ready = false
            for line in breaks.sorted(by: { $0.range.location > $1.range.location }) {
                let attributes = attributes(ofParagraph: paragraphIndex(at: line.range.location))
                guard textView.shouldChangeText(in: line.range, replacementString: line.text) else { continue }
                storage.replaceCharacters(in: line.range, with: NSAttributedString(string: line.text, attributes: attributes))
                textView.didChangeText()
                from = moved(from, line.range, line.text.utf16.count)
                to = moved(to, line.range, line.text.utf16.count)
            }
            ready = true
            document.update(id, "Change Speaker", undoManager: undoManager) { transcript in
                // A new speaker gets a colour nobody has.
                if speaker == transcript.speakerCount {
                    let used = Set((0..<speaker).map { transcript.colorIndex(of: $0) })
                    while transcript.speakerColors.count <= speaker { transcript.speakerColors.append(nil) }
                    transcript.speakerColors[speaker] = Palette.speakers.indices.first { !used.contains($0) }
                }
                transcript.speakerChanges.append(change)
            }
            if let stored = document.project.transcripts[id] { adoptParagraphs(of: stored) }
            let kept = Set(old.map(\.words))
            let new = paragraphs.indices.filter { !kept.contains(paragraphs[$0].words) }
            if let first = new.first, let last = new.last {
                edited = NSRange(starts[first]..<NSMaxRange(bodyRange(ofParagraph: last)))
                storeEdits()
            }
            textView.setSelectedRange(NSRange(from..<to))
            retag()
            undoManager?.endUndoGrouping()
            undoManager?.setActionName(String(localized: "Change Speaker"))
        }

        /// Takes the paragraphs of a transcript whose speakers changed, whose line breaks the text already has; the
        /// text is rendered again if it does not.
        private func adoptParagraphs(of new: Transcript) {
            guard let textView, let storage = textView.textStorage else { return }
            closeCheck()
            let old = paragraphs
            let wasTurnStart = Dictionary(uniqueKeysWithValues: old.indices.map {
                (old[$0].words, $0 == 0 || old[$0].speaker != old[$0 - 1].speaker)
            })
            transcript = new
            paragraphs = new.paragraphs
            paragraphStarts = paragraphs.map { new.words[$0.words.lowerBound].start }
            textView.playingParagraph = nil
            updateStarts()
            guard !showsOriginal, starts.count == paragraphs.count else {
                // The rendered text is not the user's, so it is not stored.
                edited = nil
                return render()
            }
            textView.gutter = gutterWidth()
            // Paragraphs that are new, or now start a turn or no longer do, get their spacing.
            let turn = isTurnStart
            storage.beginEditing()
            for p in paragraphs.indices where wasTurnStart[paragraphs[p].words] != turn[p] {
                let line = NSRange(starts[p]..<(p + 1 < starts.count ? starts[p + 1] : storage.length))
                storage.addAttribute(.paragraphStyle, value: attributes(ofParagraph: p, turn)[.paragraphStyle]!, range: line)
            }
            storage.endEditing()
            for p in paragraphs.indices { refresh(paragraph: p) }
            // Corrections are compared by recognized word, so the caret's paragraph keeps those it had.
            visit = visit.map { (paragraphIndex(at: textView.selectedRange().location), $0.corrections) }
            remapPlayhead()
            textView.needsDisplay = true
        }

        /// Writes the laughter tags again where the speakers' names changed them, as changes of the text, so undo
        /// takes them back with the names.
        private func retag() {
            guard let renamed = document.project.transcripts[id], let textView else { return }
            let selection = textView.selectedRange()
            for p in paragraphs.indices.reversed() {
                for tag in laughTags[p].reversed() {
                    let range = NSRange(location: starts[p] + tag.range.location, length: tag.range.length)
                    let old = (textView.string as NSString).substring(with: range)
                    let text = self.tag(tag.laugh, inParagraph: p, of: renamed)
                    let new = old.hasPrefix(" ") ? " \(text)" : "\(text) "
                    if new != old { replace(range, with: tagText(new, tag.laugh, inParagraph: p)) }
                }
            }
            if NSMaxRange(selection) <= (textView.string as NSString).length { textView.setSelectedRange(selection) }
        }

        /// Puts a laugh's tag where it reads in place of the tag at `old`, or adds or removes one, as one step that
        /// can be undone.
        func setLaugh(_ laugh: Transcript.Laugh?, replacing old: NSRange?, action: LocalizedStringResource) {
            closeCheck()
            storeEdits()
            undoManager?.beginUndoGrouping()
            if let old { replace(old, with: NSAttributedString()) }
            if let laugh {
                var alone = transcript
                alone.laughs = [laugh]
                let placed = alone.laughs(in: paragraphs) { self.tokens[$0] }
                if let p = placed.firstIndex(where: { !$0.isEmpty }) {
                    let after = min(placed[p][0].after, tokenRanges[p].count)
                    let location = starts[p] + (after == 0 ? 0 : NSMaxRange(tokenRanges[p][after - 1]))
                    let tag = self.tag(laugh, inParagraph: p, of: transcript)
                    replace(NSRange(location: location, length: 0), with: tagText(after == 0 ? "\(tag) " : " \(tag)", laugh, inParagraph: p))
                }
            }
            undoManager?.endUndoGrouping()
            undoManager?.setActionName(String(localized: action))
        }

        /// The menu for a laughter tag: playing it, who laughed, and removing it, above Cut, Copy and Paste.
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
                    self?.setLaugh(changed, replacing: range, action: "Change Laughter")
                }
            }
            menu.addItem(.separator())
            item(String(localized: "Remove Laughter")) { [weak self] in self?.setLaugh(nil, replacing: range, action: "Remove Laughter") }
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
            if editor.player != nil {
                item("Play from Here", key: "\r", modifiers: .command) { [weak self] in self?.play(at: location) }
                let p = paragraphIndex(at: location)
                item("Play This Paragraph") { [weak self] in self?.playParagraph(p) }
            }
            if !showsOriginal, let textView {
                let selected = (textView.string as NSString).substring(with: textView.selectedRange())
                let term = Style.term(selected.isEmpty ? token(at: location).map { tokens[$0.paragraph][$0.token].word.text } ?? "" : selected)
                if !term.isEmpty {
                    item("Add “\(term)” to Dictionary", key: "d", modifiers: .command) { [weak self] in self?.editor.addToDictionary?(term) }
                }
                // After the word: whoever adds it heard it, so it is the speaker's until they say otherwise.
                if let (p, t) = token(at: location) {
                    let laugh = Transcript.Laugh(
                        start: tokens[p][t].word.end, end: tokens[p][t].word.end, speakers: [paragraphs[p].speaker])
                    item("Add Laughter") { [weak self] in self?.setLaugh(laugh, replacing: nil, action: "Add Laughter") }
                }
                if let words = assignable(textView.selectedRange()) {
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
                menu.addItem(.separator())
                switch mark.kind {
                case .uncertain:
                    item("Looks Right") { [weak self] in self?.perform(.looksRight, paragraph: p, mark: mark) }
                case .suggestion(let m):
                    item("Replace with “\(transcript.matches[m].text)”") { [weak self] in self?.perform(.accept, paragraph: p, mark: mark) }
                    item("Dismiss Suggestion") { [weak self] in self?.perform(.dismiss, paragraph: p, mark: mark) }
                case .heard(let a):
                    let words = tokens[p][mark.tokens].map(\.word.text).joined(separator: " ")
                    item("Replace with “\(transcript.alternatives![a].text)”") { [weak self] in self?.perform(.accept, paragraph: p, mark: mark) }
                    item("Keep “\(words)”") { [weak self] in self?.perform(.dismiss, paragraph: p, mark: mark) }
                case .correction(let original, _):
                    item(original.isEmpty ? "Remove Added Words" : "Revert to “\(original)”") { [weak self] in
                        self?.perform(.revert, paragraph: p, mark: mark)
                    }
                }
            }
            menu.addItem(.separator())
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
        private func playheadRange(at time: TimeInterval) -> (paragraph: Int, range: NSRange)? {
            let p = paragraphStarts.lastIndex { $0 <= time } ?? 0
            guard !tokens[p].isEmpty, !tokenRanges[p].isEmpty else { return nil }
            let t = min(tokens[p].lastIndex { $0.word.start <= time } ?? 0, tokenRanges[p].count - 1)
            return (p, NSRange(location: starts[p] + tokenRanges[p][t].location, length: tokenRanges[p][t].length))
        }

        /// Puts the pill back on the word heard after the text changed under it, without scrolling.
        private func remapPlayhead() {
            guard playhead != nil, let time = editor.player?.time, let (p, range) = playheadRange(at: time) else { return }
            playhead = range
            textView?.playhead = range
            textView?.playingParagraph = p
        }

        /// Scrolls a range to a little above the middle of the view. The text up to it is laid out first: TextKit
        /// estimates where text it has not laid out is, and the range moves once it is.
        private func center(_ range: NSRange) {
            guard let textView else { return }
            textView.layOut(through: range)
            textView.scrollRangeToVisible(range)
            guard let rect = textView.rects(for: range).first else { return }
            let visible = textView.visibleRect
            textView.scroll(NSPoint(
                x: visible.minX, y: max(0, min(rect.midY - visible.height * 0.38, textView.bounds.height - visible.height))))
        }

        @objc func scrolled() {
            textView?.updateHover()
        }

        /// The user scrolling while it plays stops following the playhead until they ask for it again. Only the
        /// user's scrolling counts: the view also moves when TextKit lays out text above what is shown.
        @objc func userScrolled() {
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
}

/// A menu item that runs a closure.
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

/// A button's title with the key that presses it, dimmed after it, as the design reference shows them: "Keep ↩".
struct KeyLabel: View {
    let title: LocalizedStringKey
    let key: String

    init(_ title: LocalizedStringKey, key: String) {
        self.title = title
        self.key = key
    }

    var body: some View {
        HStack(spacing: 5) {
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

    /// A paragraph's attributes: lines 26 pt apart, with the space under each line where the marks go; 12 pt between
    /// paragraphs of one turn and 28 pt before a new turn; indented past the margin.
    static func body(turnStart: Bool, indent: CGFloat) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineGap
        style.paragraphSpacingBefore = turnStart ? 22 : 6
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        return [.font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style]
    }

    /// Whole seconds, cut off as players and the exported timestamps show them.
    static func clock(_ seconds: TimeInterval, duration: TimeInterval) -> String {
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
    static let column: CGFloat = 680
    weak var coordinator: TranscriptView.Coordinator?
    /// The margin's width, for the speakers' names and the paragraphs' times.
    var gutter: CGFloat = 96 {
        didSet {
            guard gutter != oldValue else { return }
            layoutColumn()
        }
    }
    /// The word being played. Its place is found when drawing, so it follows layout changes such as a resize.
    var playhead: NSRange? {
        didSet { if playhead != oldValue { setNeedsDisplay(visibleRect) } }
    }
    var playingParagraph: Int? {
        didSet { if playingParagraph != oldValue { setNeedsDisplay(visibleRect) } }
    }
    var isPlaying = false {
        didSet { if isPlaying != oldValue { setNeedsDisplay(visibleRect) } }
    }
    /// The paragraph under the pointer, whose time in the margin gets a play button.
    private var hovered: Int? {
        didSet { if hovered != oldValue { setNeedsDisplay(visibleRect) } }
    }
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
        super.setFrameSize(newSize)
        layoutColumn()
    }

    /// Centers the column of margin and text; the paragraphs' indent keeps the text out of the margin.
    private func layoutColumn() {
        let inset = NSSize(width: max(20, (frame.width - Self.column - gutter) / 2), height: 40)
        if textContainerInset != inset { textContainerInset = inset }
        guard let storage = textStorage, storage.length > 0 else { return }
        storage.beginEditing()
        storage.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.headIndent != gutter else { return }
            let new = style.mutableCopy() as! NSMutableParagraphStyle
            new.headIndent = gutter
            new.firstLineHeadIndent = gutter
            storage.addAttribute(.paragraphStyle, value: new, range: range)
        }
        storage.endEditing()
    }

    /// Takes the keyboard focus when the transcript appears, so typing, Select All and Find work without a click.
    /// Spelling and grammar checking start off here, because the window applies the app's settings: speech is not
    /// written language, and the marks would cover the page.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        window?.makeFirstResponder(self)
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
            case .uncertain(_, let confidence):
                tip = String(localized: "Uncertain · \(confidence.formatted(.number.precision(.fractionLength(2))))")
            case .suggestion(let m):
                let match = coordinator.transcript.matches[m]
                tip = match.source == .name
                    ? String(localized: "Name: \(match.text) · click to review")
                    : String(localized: "Dictionary: \(match.text) · click to review")
            case .heard(let a):
                tip = String(localized: "Heard differently: “\(coordinator.transcript.alternatives![a].text)” · click to review")
            case .correction(let original, let term):
                let what = original.isEmpty ? String(localized: "Added") : String(localized: "Was: \(original)")
                tip = term != nil ? String(localized: "\(what) · from the dictionary") : what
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
        // A click on a dictionary suggestion, or on words heard differently, offers them.
        guard event.clickCount == 1, selectedRange().length == 0, let coordinator,
            let (p, mark) = coordinator.mark(at: characterIndexForInsertion(at: point)),
            mark.proposes, rects(for: coordinator.range(ofTokens: mark.tokens, inParagraph: p) ?? NSRange())
                .contains(where: { $0.contains(point) })
        else { return }
        coordinator.showCheck(paragraph: p, mark: mark)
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
    }

    /// Wavy underlines for uncertain words, a pencil line under corrections, a dotted one under suggestions.
    private func drawMarks(ofParagraph p: Int, coordinator: TranscriptView.Coordinator, in rect: NSRect) {
        for mark in coordinator.marks[p] {
            guard let range = coordinator.range(ofTokens: mark.tokens, inParagraph: p) else { continue }
            for (word, baseline) in segments(for: range) where word.intersects(rect.insetBy(dx: 0, dy: -8)) {
                let y = baseline + 3.5
                let path = NSBezierPath()
                switch mark.kind {
                case .uncertain:
                    // A wave with a period of 6 pt.
                    path.move(to: NSPoint(x: word.minX, y: y))
                    var x = word.minX, up = true
                    while x < word.maxX {
                        let next = min(x + 3, word.maxX)
                        path.curve(
                            to: NSPoint(x: next, y: y), controlPoint1: NSPoint(x: x + 1, y: y + (up ? -1.9 : 1.9)),
                            controlPoint2: NSPoint(x: next - 1, y: y + (up ? -1.9 : 1.9)))
                        x = next
                        up.toggle()
                    }
                    path.lineWidth = 1.25
                    Palette.attention.withAlphaComponent(0.85).setStroke()
                case .correction:
                    path.move(to: NSPoint(x: word.minX, y: y + 0.6))
                    path.curve(
                        to: NSPoint(x: word.maxX, y: y + 0.4), controlPoint1: NSPoint(x: word.minX + word.width * 0.25, y: y - 0.3),
                        controlPoint2: NSPoint(x: word.minX + word.width * 0.75, y: y - 0.5))
                    path.lineWidth = 1
                    NSColor.tertiaryLabelColor.withAlphaComponent(0.8).setStroke()
                case .suggestion, .heard:
                    path.move(to: NSPoint(x: word.minX, y: y + 0.5))
                    path.line(to: NSPoint(x: word.maxX, y: y + 0.3))
                    path.lineWidth = 1.5
                    path.setLineDash([2, 2.5], count: 2, phase: 0)
                    NSColor.controlAccentColor.setStroke()
                }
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
                attributes: [.font: Style.timeFont, .foregroundColor: NSColor.tertiaryLabelColor])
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
            coordinator.speakerColor(of: p).withAlphaComponent(playingTurn == turn ? 1 : 0.4).setStroke()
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
        VStack(alignment: .leading, spacing: 10) {
            switch mark.kind {
            case .uncertain(_, let confidence):
                Text("Uncertain · \(confidence.formatted(.number.precision(.fractionLength(2))))")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button { perform(.play) } label: { KeyLabel("Play", key: "⌘↩") }
                    Button { perform(.looksRight) } label: { KeyLabel("Looks Right", key: "↩") }
                        .buttonStyle(.borderedProminent)
                }
            case .suggestion(let m):
                let match = transcript.matches[m]
                Group {
                    if match.source == .name {
                        Text("Name used elsewhere in this interview")
                    } else if (match.margin ?? .infinity) > Judge.auto {
                        Text("Dictionary · clear match")
                    } else {
                        Text("Dictionary · likely")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                Text("\(Text(text).strikethrough().foregroundStyle(.secondary))  →  \(Text(match.text).bold())")
                    .font(.body)
                HStack {
                    Button { perform(.dismiss) } label: { KeyLabel("Dismiss", key: "⌫") }
                    Button { perform(.accept) } label: { KeyLabel("Accept", key: "↩") }
                        .buttonStyle(.borderedProminent)
                }
            case .heard(let a):
                Text("Heard differently")
                    .font(.caption).foregroundStyle(.secondary)
                Text("\(Text(text).strikethrough().foregroundStyle(.secondary))  →  \(Text(transcript.alternatives![a].text).bold())")
                    .font(.body)
                HStack {
                    Button { perform(.play) } label: { KeyLabel("Play", key: "⌘↩") }
                    Button { perform(.accept) } label: { KeyLabel("Replace", key: "⇥") }
                    Button { perform(.dismiss) } label: { KeyLabel("Keep", key: "↩") }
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
            }
        }
        .controlSize(.small)
        .padding(12)
        .frame(minWidth: 180, alignment: .leading)
    }
}

/// The popover for a speaker's name and colour. Return saves; an empty name goes back to "Speaker N".
struct RenameSpeaker: View {
    let placeholder: String
    let turns: Int
    @State private var name: String
    @State private var color: Int
    let commit: (String, Int) -> Void

    init(transcript: Transcript, speaker: Int, commit: @escaping (String, Int) -> Void) {
        placeholder = Transcript.defaultName(of: speaker)
        turns = transcript.paragraphs.indices.filter { p in
            transcript.paragraphs[p].speaker == speaker && (p == 0 || transcript.paragraphs[p - 1].speaker != speaker)
        }.count
        _name = State(initialValue: transcript.speakerName(speaker))
        _color = State(initialValue: transcript.colorIndex(of: speaker))
        self.commit = commit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Rename Speaker").font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 220)
                .onSubmit { commit(name, color) }
            HStack(spacing: 8) {
                ForEach(Palette.speakers.indices, id: \.self) { index in
                    Button {
                        color = index
                    } label: {
                        Circle()
                            .fill(Color(nsColor: Palette.speakers[index]))
                            .frame(width: 18, height: 18)
                            .padding(2)
                            .overlay(Circle().strokeBorder(Color(nsColor: Palette.speakers[index]), lineWidth: color == index ? 1.5 : 0))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Palette.speakerColorNames[index])
                    .accessibilityAddTraits(color == index ? .isSelected : [])
                }
            }
            HStack {
                Text("Applies to all \(turns) turns and to exports.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { commit(name, color) } label: { KeyLabel("Rename", key: "↩") }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }
}
