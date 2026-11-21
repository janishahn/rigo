import AppKit
import SwiftUI

/// Keeps a project transcribing after the user closes its window: while recordings wait, closing hides the window with
/// its project and transcriber, and opening the project again shows it. When the last is done, the window closes, which
/// saves the project; it shows again instead when a recording failed, to say why. A project never saved is asked
/// about first, as AppKit asks the document before the window: saved, it hides; deleted, it closes.
struct HidesWhileTranscribing: NSViewRepresentable {
    let hider: WindowHider
    let transcribing: Bool
    let failed: Bool

    func makeNSView(context: Context) -> WindowHider { hider }

    func updateNSView(_ hider: WindowHider, context: Context) {
        hider.transcribing = transcribing
        hider.failed = failed
        // Not during the update: closing or showing the window changes what the views show.
        Task { hider.closeIfDone() }
    }
}

/// The view in a project window that hides it, and shows or closes it for the start window and the command line.
final class WindowHider: NSView {
    var transcribing = false
    var failed = false
    /// Told when the window hides, and when it shows again.
    var closedChanged: (Bool) -> Void = { _ in }
    private(set) var closed = false
    /// Closing once more, now, whatever waits.
    private var closing = false
    private var delegate: CloseDelegate?

    override func viewDidMoveToWindow() {
        guard let window, delegate == nil else { return }
        // SwiftUI's delegate does the rest; only closing asks here first.
        let delegate = CloseDelegate(original: window.delegate) { [weak self] in self?.mayClose() ?? true }
        window.delegate = delegate
        self.delegate = delegate
        // Opened again from the Finder, File > Open or the Window menu.
        NotificationCenter.default.addObserver(
            self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: window)
    }

    func show() {
        window?.makeKeyAndOrderFront(nil)
        shown()
    }

    /// Closes the window even while recordings wait: they wait in the project until it opens again.
    func close() {
        closing = true
        window?.performClose(nil)
    }

    func closeIfDone() {
        guard closed, !transcribing, let window else { return }
        if failed {
            window.orderFront(nil)
            shown()
        } else {
            closed = false
            window.performClose(nil)
        }
    }

    private func mayClose() -> Bool {
        // Without a file, the user just deleted the project when asked whether to keep it.
        guard transcribing, !closing, let window, (window.windowController?.document as? NSDocument)?.fileURL != nil else {
            closing = false
            return true
        }
        window.orderOut(nil)
        closed = true
        closedChanged(true)
        return false
    }

    @objc private func becameKey() {
        shown()
    }

    private func shown() {
        guard closed else { return }
        closed = false
        closedChanged(false)
    }
}

/// Stands in for a window's delegate, to be asked first whether the window may close, and passes on everything else.
final class CloseDelegate: NSObject {
    private weak var original: (any NSWindowDelegate)?
    private let mayClose: @MainActor () -> Bool

    init(original: (any NSWindowDelegate)?, mayClose: @escaping @MainActor () -> Bool) {
        self.original = original
        self.mayClose = mayClose
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || original?.responds(to: aSelector) == true
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        original
    }
}

extension CloseDelegate: NSWindowDelegate {
    @MainActor
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        mayClose() && original?.windowShouldClose?(sender) ?? true
    }
}
