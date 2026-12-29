#if canImport(UIKit)
import SwiftUI
import Testing
import UIKit
@testable import CoreUI

/// The sequences are the ones recorded on an Apple TV (tvOS 27.4).
struct SceneForegroundRuleTests {
    @Test func openedBehindTheProfileScreenItIsInFrontOnceThatScreenCloses() {
        var rule = SceneForegroundRule()
        rule.enteredForeground()
        #expect(!rule.looksInFrontUnannounced, "still covered")
        rule.focusChanged(hasFocus: true)
        #expect(rule.looksInFrontUnannounced)
        rule.focusChanged(hasFocus: false)
        #expect(!rule.looksInFrontUnannounced, "covered again")
    }

    @Test func anAnnouncedActivationNeedsNoEvidence() {
        var rule = SceneForegroundRule()
        rule.enteredForeground()
        rule.focusChanged(hasFocus: true)
        rule.activated()
        #expect(!rule.looksInFrontUnannounced, "the system says so itself")
        // Control Center takes the focus along.
        rule.deactivated()
        rule.focusChanged(hasFocus: false)
        #expect(!rule.looksInFrontUnannounced)
        // Uncovered, but the activation that belongs to it is missing.
        rule.focusChanged(hasFocus: true)
        #expect(rule.looksInFrontUnannounced)
    }

    @Test func leavingEndsIt() {
        var rule = SceneForegroundRule()
        rule.enteredForeground()
        rule.focusChanged(hasFocus: true)
        rule.enteredBackground()
        #expect(!rule.looksInFrontUnannounced)
        rule.enteredForeground()
        #expect(!rule.looksInFrontUnannounced, "the last foreground's focus is not evidence for this one")
        rule.enteredBackground()
        rule.focusChanged(hasFocus: true)
        #expect(!rule.looksInFrontUnannounced, "focus alone says nothing in the background")
    }

    #if os(tvOS)
    @MainActor @Test func anOrdinaryOpeningIsNeverCorrected() async throws {
        let foreground = SceneForeground(grace: .milliseconds(200))
        foreground.update { $0.enteredForeground() }
        foreground.update { $0.focusChanged(hasFocus: true) }
        #expect(!foreground.isInFrontUnannounced)
        foreground.update { $0.activated() }
        try await Task.sleep(for: .milliseconds(400))
        #expect(!foreground.isInFrontUnannounced)
    }

    @MainActor @Test func aMissingActivationIsCorrectedAndEndsWithTheFocus() async throws {
        let foreground = SceneForeground(grace: .milliseconds(20), focusLossGrace: .milliseconds(300))
        foreground.update { $0.enteredForeground() }
        foreground.update { $0.focusChanged(hasFocus: true) }
        for _ in 0..<100 where !foreground.isInFrontUnannounced { try await Task.sleep(for: .milliseconds(20)) }
        #expect(foreground.isInFrontUnannounced)
        foreground.update { $0.focusChanged(hasFocus: false) }
        foreground.update { $0.focusChanged(hasFocus: true) }
        try await Task.sleep(for: .milliseconds(450))
        #expect(foreground.isInFrontUnannounced, "a gap between two of the app's own screens")
        foreground.update { $0.focusChanged(hasFocus: false) }
        for _ in 0..<100 where foreground.isInFrontUnannounced { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!foreground.isInFrontUnannounced, "covered, or left")
        foreground.update { $0.focusChanged(hasFocus: true) }
        for _ in 0..<100 where !foreground.isInFrontUnannounced { try await Task.sleep(for: .milliseconds(20)) }
        #expect(foreground.isInFrontUnannounced, "opened again, still without an announcement")
        foreground.update { $0.enteredBackground() }
        #expect(!foreground.isInFrontUnannounced, "at once when the system says so")
    }

    /// Through `start()`, so that a notification nobody listens to any more fails here.
    @MainActor @Test func theSystemsNotificationsDriveIt() async throws {
        var focused = false
        let center = NotificationCenter()
        let foreground = SceneForeground(
            grace: .milliseconds(20), focusLossGrace: .milliseconds(20), notifications: center, sceneHasFocus: { focused })
        foreground.start()
        func waits(until expected: Bool) async throws {
            for _ in 0..<100 where foreground.isInFrontUnannounced != expected { try await Task.sleep(for: .milliseconds(20)) }
            #expect(foreground.isInFrontUnannounced == expected)
        }
        var announced = 0
        let token = center.addObserver(
            forName: SceneForeground.cameToFrontUnannounced, object: nil, queue: .main) { _ in announced += 1 }
        var suspended = 0
        let loss = center.addObserver(
            forName: SceneForeground.lostUnannouncedFocus, object: nil, queue: .main) { _ in suspended += 1 }
        defer { center.removeObserver(token); center.removeObserver(loss) }

        center.post(name: UIScene.willEnterForegroundNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!foreground.isInFrontUnannounced, "the profile screen is still up")
        focused = true
        center.post(name: UIFocusSystem.didUpdateNotification, object: nil)
        try await waits(until: true)
        #expect(announced == 1)
        center.post(name: UIScene.didActivateNotification, object: nil)
        #expect(!foreground.isInFrontUnannounced)
        #expect(suspended == 0)
        center.post(name: UIScene.willDeactivateNotification, object: nil)
        try await waits(until: true)
        focused = false
        center.post(name: UIFocusSystem.didUpdateNotification, object: nil)
        try await waits(until: false)
        #expect(suspended == 1)
        focused = true
        center.post(name: UIFocusSystem.didUpdateNotification, object: nil)
        try await waits(until: true)
        center.post(name: UIScene.didEnterBackgroundNotification, object: nil)
        #expect(!foreground.isInFrontUnannounced)
        focused = false
        center.post(name: UIScene.willEnterForegroundNotification, object: nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!foreground.isInFrontUnannounced)
    }

    private struct PhaseReader: View {
        @Environment(\.scenePhase) private var phase
        let seen: (ScenePhase) -> Void
        var body: some View { Color.clear.onChange(of: phase, initial: true) { _, phase in seen(phase) } }
    }

    @MainActor @Test(arguments: [
        (true, ScenePhase.inactive, ScenePhase.active), (true, .background, .background), (false, .inactive, .inactive)
    ])
    func viewsBelowTheRootReadTheCorrectedPhase(isInFront: Bool, system: ScenePhase, expected: ScenePhase) async throws {
        var seen: ScenePhase?
        let host = UIHostingController(rootView: PhaseReader { seen = $0 }
            .modifier(UnannouncedForeground(isInFrontForTesting: isInFront))
            .environment(\.scenePhase, system))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<100 where seen == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(seen == expected)
    }
    #endif
}
#endif
