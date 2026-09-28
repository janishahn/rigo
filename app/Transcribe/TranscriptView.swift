import AppKit
import SwiftUI
import TranscribeKit

/// The transcript as one text that can be selected, copied and searched: the speaker and the time above each change
/// of speaker, then what they said, in paragraphs.
struct TranscriptView: NSViewRepresentable {
    let transcript: Transcript

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ReadableTextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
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
        show(in: textView, context: context)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        show(in: scrollView.documentView as! NSTextView, context: context)
    }

    /// Replaces the text only when the transcript changed; replacing it resets the selection and scroll position.
    private func show(in textView: NSTextView, context: Context) {
        guard context.coordinator.shown != transcript else { return }
        textView.textStorage?.setAttributedString(Self.text(transcript))
        context.coordinator.shown = transcript
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var shown: Transcript?
    }

    static let speakerColors: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPurple, .systemTeal, .systemPink]

    static func text(_ transcript: Transcript) -> NSAttributedString {
        let body = NSFont.preferredFont(forTextStyle: .body)
        let label = NSFont.preferredFont(forTextStyle: .subheadline)
        let name = NSFont(descriptor: label.fontDescriptor.withSymbolicTraits(.bold), size: label.pointSize) ?? label
        let time = NSFont.monospacedDigitSystemFont(ofSize: label.pointSize, weight: .regular)
        let labelStyle = NSMutableParagraphStyle()
        labelStyle.paragraphSpacingBefore = 22
        labelStyle.paragraphSpacing = 4
        let firstLabelStyle = NSMutableParagraphStyle()
        firstLabelStyle.paragraphSpacing = 4
        let bodyStyle = NSMutableParagraphStyle()
        bodyStyle.lineHeightMultiple = 1.25
        bodyStyle.paragraphSpacing = 10

        let text = NSMutableAttributedString()
        var previous: Int?
        for paragraph in transcript.paragraphs {
            if !text.string.isEmpty {
                text.append(NSAttributedString(string: "\n", attributes: [.font: body, .paragraphStyle: bodyStyle]))
            }
            if paragraph.speaker != previous {
                let style = previous == nil ? firstLabelStyle : labelStyle
                let start = transcript.words[paragraph.words.lowerBound].start
                let pattern: Duration.TimeFormatStyle.Pattern = transcript.duration >= 3600 ? .hourMinuteSecond : .minuteSecond
                text.append(NSAttributedString(string: "Speaker \(paragraph.speaker + 1)", attributes: [
                    .font: name, .foregroundColor: speakerColors[paragraph.speaker % speakerColors.count],
                    .paragraphStyle: style,
                ]))
                text.append(NSAttributedString(string: "  \(Duration.seconds(start).formatted(.time(pattern: pattern)))\n", attributes: [
                    .font: time, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
                ]))
                previous = paragraph.speaker
            }
            text.append(NSAttributedString(
                string: transcript.words[paragraph.words].map(\.text).joined(separator: " "),
                attributes: [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: bodyStyle]))
        }
        return text
    }
}

/// A text view that keeps its text in a centered column of a readable width.
final class ReadableTextView: NSTextView {
    static let column: CGFloat = 680

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let inset = NSSize(width: max(24, (newSize.width - Self.column) / 2), height: 28)
        if textContainerInset != inset { textContainerInset = inset }
    }

    /// Takes the keyboard focus when the transcript appears, so Select All, Copy and Find work without a click.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }
}
