#if os(macOS)
import AppKit
import SwiftUI

/// A pointer-initiated push need not leave keyboard focus inside the detail stack.
struct MacBrowseEscape: NSViewRepresentable {
    let session: MacSession
    var dismissPeek: () -> Bool = { false }
    var pop: () -> Bool = { false }

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.handler = self
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.stop()
        view.handler = nil
    }

    final class Surface: NSView {
        var handler: MacBrowseEscape?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, !isHiddenOrHasHiddenAncestor,
                      handler?.handle(event, in: window) == true else { return event }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    static func acceptsEscape(in window: NSWindow) -> Bool {
        window.attachedSheet == nil && NSApp.modalWindow == nil
            && !(window.firstResponder is NSText) && !(window.firstResponder is NSTextField)
    }

    func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.keyCode == 53, !event.isARepeat, window === event.window,
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              Self.acceptsEscape(in: window),
              !session.switchingProfile, !session.choosingServer, !session.importing, session.failure == nil,
              session.player?.isMusic != false, session.musicPanel == nil, session.livePlayback == nil,
              session.cinema.player == nil, !session.busy, session.mediaLinks.request == nil else { return false }
        if dismissPeek() { return true }
        // Let native view-based pushes and custom Back buttons run their own dismissal first.
        if let back = NSEvent.keyEvent(with: .keyDown, location: event.locationInWindow, modifierFlags: .command,
                                       timestamp: event.timestamp, windowNumber: window.windowNumber, context: nil,
                                       characters: "[", charactersIgnoringModifiers: "[", isARepeat: false, keyCode: 33),
           window.performKeyEquivalent(with: back) { return true }
        // Some toolbar hosts don't register SwiftUI keyboard shortcuts. Only the visible
        // toolbar owns Back; prior detail pages can remain mounted below the current page.
        for item in window.toolbar?.visibleItems ?? [] {
            if let view = item.view, MacDetailBackAction.perform(in: view) { return true }
        }
        return pop()
    }
}

struct MacDetailBackAction: NSViewRepresentable {
    let back: () -> Void

    final class Target: NSView {
        var back: (() -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ target: Target, context: Context) { target.back = back }

    static func perform(in view: NSView) -> Bool {
        if let target = view as? Target, let back = target.back {
            back()
            return true
        }
        return view.subviews.contains { perform(in: $0) }
    }
}
#endif
