#if os(iOS)
import UIKit

/// Designed for iPad on Mac only. AppKit owns the host window and cursor,
/// but its Swift module is not available in the iOS SDK.
@MainActor
enum MacPlayback {
    static var available: Bool { ProcessInfo.processInfo.isiOSAppOnMac }

    static func toggleFullScreen() {
        let shared = NSSelectorFromString("sharedApplication")
        let keyWindow = NSSelectorFromString("keyWindow")
        guard available, let application = NSClassFromString("NSApplication") as? NSObject.Type,
              application.responds(to: shared),
              let app = application.perform(shared)?.takeUnretainedValue() as? NSObject,
              app.responds(to: keyWindow),
              let window = app.perform(keyWindow)?.takeUnretainedValue() as? NSObject else { return }
        let toggle = NSSelectorFromString("toggleFullScreen:")
        if window.responds(to: toggle) { window.perform(toggle, with: nil) }
    }

    static func hideUntilMouseMoves(_ hidden: Bool) {
        guard available, let cursor = NSClassFromString("NSCursor") else { return }
        let selector = NSSelectorFromString("setHiddenUntilMouseMoves:")
        guard let method = class_getClassMethod(cursor, selector) else { return }
        typealias SetHidden = @convention(c) (AnyClass, Selector, Bool) -> Void
        let setHidden = unsafeBitCast(method_getImplementation(method), to: SetHidden.self)
        setHidden(cursor, selector, hidden)
    }
}
#endif
