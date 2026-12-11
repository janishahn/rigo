import AppKit
import SwiftUI

struct HidesWhileTranscribing: NSViewRepresentable {
    let hider: WindowHider
    let transcribing: Bool
    let failed: Bool

    func makeNSView(context: Context) -> WindowHider { hider }

    func updateNSView(_ hider: WindowHider, context: Context) {
        hider.transcribing = transcribing
        hider.failed = failed
        Task { hider.closeIfDone() }
    }
}

final class WindowHider: NSView {
    var transcribing = false
    var failed = false
    var closedChanged: (Bool) -> Void = { _ in }
    private(set) var closed = false
    private var closing = false
    private var delegate: CloseDelegate?

    override func viewDidMoveToWindow() {
        guard let window, delegate == nil else { return }
        let delegate = CloseDelegate(original: window.delegate) { [weak self] in self?.mayClose() ?? true }
        window.delegate = delegate
        self.delegate = delegate
        NotificationCenter.default.addObserver(
            self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: window)
    }

    func show() {
        window?.makeKeyAndOrderFront(nil)
        shown()
    }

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
