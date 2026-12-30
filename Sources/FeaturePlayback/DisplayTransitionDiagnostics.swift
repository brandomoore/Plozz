#if canImport(SwiftUI)
import CoreModels
import Foundation
import SwiftUI
#if os(tvOS)
import AVKit
#endif

enum DisplayTransitionDiagnostics {
    static func emit(_ event: @autoclosure () -> String) {
        guard HandoffDiagnostics.isEnabled else { return }
        HandoffDiagnostics.emit(String(format: "DISPLAY t=%.3f ", ProcessInfo.processInfo.systemUptime) + event())
    }

    @MainActor
    static var displayState: String { // l10n:content - structured display diagnostics, never shown in the UI.
        #if os(tvOS)
        guard let manager = DisplayContentMatching.displayManager else { return "manager=none" }
        return "matching=\(manager.isDisplayCriteriaMatchingEnabled) switching=\(manager.isDisplayModeSwitchInProgress)"
        #else
        return "manager=none"
        #endif
    }
}

public extension View {
    func displayModeSwitchDiagnostics() -> some View {
        #if os(tvOS)
        self
            .onReceive(NotificationCenter.default.publisher(for: .AVDisplayManagerModeSwitchStart)) { _ in
                DisplayTransitionDiagnostics.emit("modeSwitch start")
            }
            .onReceive(NotificationCenter.default.publisher(for: .AVDisplayManagerModeSwitchEnd)) { _ in
                DisplayTransitionDiagnostics.emit("modeSwitch end")
            }
        #else
        self
        #endif
    }
}
#endif
