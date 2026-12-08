import AppKit
import SwiftUI
import TranscribeKit

/// The transcript as one editable text, one paragraph per line. Speaker names and times are drawn in a margin to
/// the left, with a pencil stroke down each speaker's turn; uncertain words, corrections and suggestions
/// are marked under the words. Laughter reads as grey tags such as "(lacht)", which the caret steps over and which
/// carry their laugh. Line breaks cannot be edited. The text is rendered once; typing changes it, and each changed
/// paragraph is stored in the document as a correction. Every other change is made in the document (`Change`), and
/// the paragraphs it changed are written again; undo, which is the document's, too.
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
        // Undo is the document's: typing is stored as changes of the transcript (`Edits`).
        textView.allowsUndo = false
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
        editor.checking = nil
        // Once the view has its size.
        DispatchQueue.main.async { coordinator.revealPending() }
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
    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate, NSPopoverDelegate {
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
        private(set) var checking: (paragraph: Int, mark: Mark)? {
            didSet { editor.checking = checking }
        }
        /// The paragraph the caret is in, by its recognized words, with its corrections of single words as they were
        /// when the caret came in or undo, redo or an agent last changed the transcript: those made since are the
        /// user's. Its words stay the same when a change of speakers splits the paragraph.
        private var visit: (words: Range<Int>, corrections: [Int: String])?
        /// Where the text changed last: the caret there goes on typing, as do the moves of a key that composes a
        /// character.
        private var typed: NSRange?
        /// The count of the document's last change (`Edits.last`) this view has shown.
        private var seen = 0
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
            spellLanguage = transcript.spellLanguage
        }

        var isTurnStart: [Bool] {
            paragraphs.indices.map { $0 == 0 || paragraphs[$0].speaker != paragraphs[$0 - 1].speaker }
        }

        // MARK: Rendering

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
            // The caret starts over in the new text; where the user is in the interview stays.
            let word = Place[id].word
            textView.setSelectedRange(NSRange(location: 0, length: 0))
            Place[id].word = word
            textView.needsDisplay = true
        }

        /// Where the selection goes when a change from elsewhere than typing here rewrites paragraphs.
        enum Showing {
            /// It stays on its text: an agent's change, or what the transcriber found.
            case keep
            /// It selects what changed: undo and redo.
            case change
            /// The caret goes after what changed: accepting or reverting words here.
            case after
        }

        /// Takes a newer transcript from the document: redraws what depends on it, writes again the paragraphs whose
        /// text or laughter it changed, and renders the text again when its speakers changed.
        func update(_ new: Transcript, showsOriginal: Bool, showing: Showing? = nil) {
            // Text changes not stored yet go first, so the view's text and the document's are compared as they are.
            storeEdits()
            // While a key composes a character, the text waits: storing the character shows what changed meanwhile.
            guard textView?.hasMarkedText() != true else { return }
            let new = document.project.transcripts[id] ?? new
            let wasOriginal = self.showsOriginal
            self.showsOriginal = showsOriginal
            guard new != transcript || wasOriginal != showsOriginal else { return }
            let old = transcript
            transcript = new
            // The found text may have moved or gone; the user moved on from where they stopped.
            textView?.found = nil
            textView?.leftOff = nil
            let last = document.edits.last.flatMap { $0.id == id && $0.count > seen ? $0 : nil }
            if let last { seen = last.count }
            let showing = showing ?? (last?.origin == .undo || last?.origin == .redo ? .change : .keep)
            // The text is laid out again below; the reader stays where they are in it.
            let place = topPlace()
            if wasOriginal != showsOriginal || new.speakerChanges != old.speakerChanges {
                let selection = textView?.selectedRange()
                // Between the original words and the reading the text differs: the selection stays on its recognized
                // words, from the first selected word's first to the last one's last.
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
                // The token a recognized word is in now, or the paragraph's start; for the end of a selection, the last
                // token of a run that shares the word, or the token before a word that went.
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
                // The check stays open while its mark is still there.
                if let checking, checking.paragraph >= marks.count || !marks[checking.paragraph].contains(checking.mark) {
                    closeCheck()
                }
                // Undo and redo scroll to what they changed.
                if !shown { restore(place) }
                remapPlayhead()
                textView?.needsDisplay = true
            }
            // What undo, redo, an agent or the transcriber changed is not the user's correction to carry further on;
            // the user's own since they entered the paragraph still are.
            if last?.origin != .window, let visit {
                let was = old.wordCorrections(of: visit.words), now = transcript.wordCorrections(of: visit.words)
                var corrections = visit.corrections
                for word in Set(was.keys).union(now.keys) where was[word] != now[word] { corrections[word] = now[word] }
                self.visit = (visit.words, corrections)
            }
        }

        /// Writes again the paragraphs whose text or laughter tags differ from the transcript's, as the text view's own
        /// change, which typing does not undo. True when it scrolled to what changed.
        @discardableResult
        private func patch(_ showing: Showing) -> Bool {
            guard let textView, let storage = textView.textStorage, !textView.hasMarkedText() else { return false }
            let laughs = transcript.laughs(in: paragraphs) { self.transcript.tokens(of: self.paragraphs[$0]) }
            let selection = textView.selectedRange(), before = starts
            // Each rewritten paragraph's difference: where it starts in the paragraph, its length before and after.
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
                // A resize just before does not take the view back from the change.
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
            Style.body(turnStart: p > 0 && (turnStart ?? isTurnStart)[p], indent: ReadableTextView.gutter)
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
            return self.range(covering: range, inParagraph: p)
        }

        /// The text of tokens; for none, as of words the smoothing left out, the word after their place, or before it
        /// at the paragraph's end.
        func shownRange(ofTokens range: Range<Int>, inParagraph p: Int) -> NSRange? {
            guard range.isEmpty, !tokenRanges[p].isEmpty else { return self.range(ofTokens: range, inParagraph: p) }
            let at = min(range.lowerBound, tokenRanges[p].count - 1)
            return self.range(covering: at..<at + 1, inParagraph: p)
        }

        private func range(covering range: Range<Int>, inParagraph p: Int) -> NSRange? {
            guard range.upperBound <= tokenRanges[p].count else { return nil }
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
                // Uncertain words marked together as they read are marked together here too, so that they have the
                // same address.
                let together = transcript.marks(in: paragraphs[p], tokens: transcript.tokens(of: paragraphs[p]))
                    .compactMap { mark -> Range<Int>? in
                        if case .uncertain(let words, _) = mark.kind { words } else { nil }
                    }
                marks[p] = []
                var j = 0
                while j < tokens[p].count {
                    let index = tokens[p][j].recognized.lowerBound
                    let words = together.first { $0.lowerBound == index } ?? index..<index + 1
                    if words.count > 1 || transcript.isUncertain(index) {
                        let confidence = transcript.words[words].map(\.confidence).min()!
                        marks[p].append(Mark(kind: .uncertain(words: words, confidence: confidence), tokens: j..<j + words.count))
                    }
                    j += words.count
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
            if !ready { return true }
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
            closeCheck()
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

        /// Replaces text as the user would: as typing.
        func replace(_ range: NSRange, with text: String) {
            replace(range, with: NSAttributedString(string: text, attributes: attributes(ofParagraph: paragraphIndex(at: range.location))))
        }

        func replace(_ range: NSRange, with text: NSAttributedString) {
            guard let textView, textView.shouldChangeText(in: range, replacementString: text.string) else { return }
            textView.textStorage?.replaceCharacters(in: range, with: text)
            textView.didChangeText()
            // Before storing: what changed elsewhere meanwhile moves the caret along with the text.
            textView.setSelectedRange(NSRange(location: range.location + text.length, length: 0))
            storeEdits()
        }

        /// Every change of the text passes here: typing, pasting, and the text view's other edits. The paragraphs are
        /// stored once the text storage has finished the change.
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

        /// Stores the paragraphs the text changed in, as corrections: one step of the history while the typing goes on
        /// in one paragraph.
        func storeEdits() {
            guard let textView, let range = edited else { return }
            edited = nil
            updateStarts()
            let length = (textView.string as NSString).length
            // The line break after a paragraph is the paragraph's.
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
            // The transcript as the view shows it once the typing is in.
            let latest = document.project.transcripts[id] ?? transcript
            var shown = transcript
            do {
                // An agent changed the paragraphs, or gave their words to another speaker, before the view showed it:
                // that change stands, and the typing goes.
                guard (first...last).allSatisfy({ latest.text(of: paragraphs[$0]) == transcript.text(of: paragraphs[$0]) }) else {
                    throw Refusal(message: "The paragraph changed before the typing was stored.")
                }
                try shown.apply(.text(texts))
                try document.apply(.text(texts), to: id, by: .user, undoManager: undoManager)
            } catch {
                // The text goes back to the document's, and the caret stays where it is.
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
            // What changed elsewhere since the view last showed the transcript.
            if let new = document.project.transcripts[id], new != shown { update(new, showsOriginal: showsOriginal) }
        }

        /// Makes a change of the transcript in the document, as the user, and shows it.
        @discardableResult
        private func make(_ change: Change, showing: Showing) -> Bool {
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
            // An edit is moving on, also one that leaves the caret where it was, as Forward Delete does.
            textView?.leftOff = nil
            // The margin finds the paragraphs by where they start, before the typing is stored.
            updateStarts()
            textView?.needsDisplay = true
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard ready, let textView else { return }
            // The caret leaving where the user stopped is moving on.
            if let leftOff = textView.leftOff, textView.selectedRange() != NSRange(location: leftOff.location, length: 0) {
                textView.leftOff = nil
            }
            // The caret going elsewhere than where the text changed ends the step that typing adds to.
            let location = textView.selectedRange().location
            if typed.map({ $0.location <= location && location <= NSMaxRange($0) }) != true {
                typed = nil
                document.edits.closeTyping(id)
            }
            let p = paragraphIndex(at: location)
            if visit?.words != paragraphs[p].words {
                DispatchQueue.main.async { [weak self] in self?.enter(paragraph: p) }
            }
            // Typing takes the style of its paragraph, including its spacing.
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
        /// further on (`Transcript.laterCorrections`), as a change of its own that undo takes back first.
        private func enter(paragraph p: Int) {
            storeEdits()
            guard let textView, paragraphIndex(at: textView.selectedRange().location) == p, visit?.words != paragraphs[p].words
            else { return }
            if let visit, !showsOriginal, let spellLanguage {
                let corrections = transcript.laterCorrections(since: visit.corrections, in: visit.words, language: spellLanguage)
                if !corrections.isEmpty, make(.laterCorrections(corrections), showing: .keep) {
                    editor.show(notice: String(localized: "Also corrected \(corrections.count) later occurrences"))
                }
            }
            visit = (paragraphs[p].words, transcript.wordCorrections(in: paragraphs[p]))
        }

        /// Shows the place the command line asked for (`EditorModel.reveal`), if it is in this transcript: the caret
        /// goes to its start, and the find indicator marks it, without selecting it, so typing does not replace it.
        func revealPending() {
            // Not before the view has its size, which can come after the first pass: centring needs its lines.
            guard let pending = editor.reveal, pending.id == id, let textView, !textView.visibleRect.isEmpty else { return }
            editor.reveal = nil
            var words = pending.words, range: NSRange?
            if let address = pending.mark, let (paragraph, mark, marked) = transcript.mark(at: address) {
                if !showsOriginal, let p = paragraphs.firstIndex(where: { $0.words == paragraph.words }) {
                    range = shownRange(ofTokens: mark.tokens, inParagraph: p)
                } else {
                    // The original words are shown: the mark is where the recognized words it covers are, or a
                    // smoothing change's words, which it may have left out.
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
                // The user deleted the words: their paragraph is shown.
                if range == nil, let p = paragraphs.firstIndex(where: { $0.words.overlaps(words) }) {
                    range = bodyRange(ofParagraph: p)
                }
            }
            guard let range else { return }
            // Following the playhead would scroll the place away again, as when the user scrolls.
            if editor.player?.isPlaying == true { editor.following = false }
            if pending.focuses, !editor.focusesTitle { textView.window?.makeFirstResponder(textView) }
            textView.setSelectedRange(NSRange(location: range.location, length: 0))
            // Only the place where the user left off is ticked: the search and the command line highlight theirs.
            textView.leftOff = pending.highlights ? nil : range
            center(range)
            if pending.highlights, range.length > 0 { textView.showFindIndicator(for: range) }
            // What the project search found stays marked while its result is chosen, as the list keeps the keyboard.
            textView.found = pending.highlights && !pending.focuses && range.length > 0 ? range : nil
        }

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
            case play, looksRight, accept, dismiss, revert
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
            case .looksRight: make(.mark(address, .confirm), showing: .keep)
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
        /// says the words are right (Looks Right, Dismiss, Keep), Tab puts in the words offered (Accept, Replace).
        func handleCheckKey(_ event: NSEvent) -> Bool {
            // Caps Lock and the keypad's flag leave a key what it is.
            guard let checking, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty else { return false }
            // Every other key, Delete included, edits the text, as it does without a popover.
            switch (event.keyCode, checking.mark.kind) {
            case (36, .uncertain), (76, .uncertain):
                perform(.looksRight, paragraph: checking.paragraph, mark: checking.mark)
            case (48, .suggestion), (48, .heard):
                perform(.accept, paragraph: checking.paragraph, mark: checking.mark)
            case (48, _):
                // Nothing is offered to take, and a tab in the words is never meant.
                NSSound.beep()
            case (36, .suggestion), (76, .suggestion), (36, .heard), (76, .heard):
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
                case .uncertain:
                    item("Looks Right") { [weak self] in self?.perform(.looksRight, paragraph: p, mark: mark) }
                case .suggestion(let m):
                    item("Accept “\(transcript.matches[m].text)”") { [weak self] in self?.perform(.accept, paragraph: p, mark: mark) }
                    item("Dismiss Suggestion") { [weak self] in self?.perform(.dismiss, paragraph: p, mark: mark) }
                case .heard(let a):
                    let words = tokens[p][mark.tokens].map(\.word.text).joined(separator: " ")
                    item("Replace with “\(transcript.alternatives![a].text)”") { [weak self] in self?.perform(.accept, paragraph: p, mark: mark) }
                    item("Keep “\(words)”") { [weak self] in self?.perform(.dismiss, paragraph: p, mark: mark) }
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
}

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
            case .uncertain:
                tip = String(localized: "Uncertain")
            case .suggestion(let m):
                let match = coordinator.transcript.matches[m]
                tip = match.source == .name
                    ? String(localized: "Name: \(match.text)")
                    : String(localized: "Dictionary: \(match.text)")
            case .heard(let a):
                tip = String(localized: "Heard differently: “\(coordinator.transcript.alternatives![a].text)”")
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

    /// Wavy underlines for uncertain words, dotted ones under suggestions and words heard differently. Corrections
    /// and smoothing changes ask for nothing, so the page leaves them unmarked; Review lists them.
    private func drawMarks(ofParagraph p: Int, coordinator: TranscriptView.Coordinator, in rect: NSRect) {
        for mark in coordinator.marks[p] where mark.needsCheck {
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
                case .suggestion, .heard:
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
            case .uncertain:
                Text("Uncertain")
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
