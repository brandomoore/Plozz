import Foundation
import os
#if canImport(UIKit)
import UIKit
#endif

@MainActor
public enum TVBackConsumption {
    public static let window: TimeInterval = 0.3

    private static var lastConsumedAt: TimeInterval?

    public static func consume(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastConsumedAt = now
    }

    public static func wasJustConsumed(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let lastConsumedAt else { return false }
        return now - lastConsumedAt >= 0 && now - lastConsumedAt < window
    }

    public static func claim(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard !wasJustConsumed(at: now) else { return false }
        consume(at: now)
        return true
    }

    public static func closePanel(_ panel: String, close: () -> Void) {
        if claim() {
            TVBackDiagnostics.notice("panel=\(panel) exitCommand fired: closing")
            close()
        } else {
            TVBackDiagnostics.notice("panel=\(panel) exitCommand ignored: the press was already spent")
        }
    }

    public static func reset() { lastConsumedAt = nil }
}

public enum TVBackDiagnostics {
    private static let logger = Logger(subsystem: "com.plozz.app", category: "tvBack")

    public static func notice(_ line: String) {
        #if DEBUG
        logger.notice("TVBACK \(line, privacy: .public)")
        #endif
    }

    @MainActor public static func focusSummary() -> String { // l10n:content — DEBUG log snapshot, not UI or accessibility copy.
        #if DEBUG && canImport(UIKit)
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        guard let window = windows.first(where: \.isKeyWindow) ?? windows.first,
              let item = UIFocusSystem.focusSystem(for: window)?.focusedItem else { return "none" }
        let label = (item as? NSObject)?.accessibilityLabel ?? ""
        return "\(type(of: item)) label=\"\(label)\" frame=\(item.frame.integral)"
        #else
        return "n/a"
        #endif
    }
}
