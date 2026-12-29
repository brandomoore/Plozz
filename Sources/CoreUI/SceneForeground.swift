#if canImport(UIKit)
import CoreNetworking
import SwiftUI
import UIKit

/// Tells a scene that is in front although tvOS never said so from one that is still covered.
///
/// An app opened while the "Who's Watching?" screen is up is never activated, not even once the viewer has
/// chosen: the scene stays `.foregroundInactive`, `scenePhase` stays `.inactive`, and nothing an app can ask
/// for changes that. Focus is the evidence: absent while the system covers the app, and back in the app the
/// moment that ends. A scene that is active or in the background needs no evidence.
struct SceneForegroundRule: Equatable {
    private(set) var awaitsActivation = false
    private var hasFocus = false

    /// An ordinary opening gets focus while the app still zooms in, about 0.7 s before its activation.
    static let activationGrace: Duration = .seconds(2)

    /// Moving between the app's own screens can leave nothing focused for a moment.
    static let focusLossGrace: Duration = .seconds(1)

    /// Has to last ``activationGrace`` before it is acted on, and its end by lost focus ``focusLossGrace``.
    var looksInFrontUnannounced: Bool { awaitsActivation && hasFocus }

    mutating func enteredForeground() { awaitsActivation = true }
    mutating func deactivated() { awaitsActivation = true }
    mutating func activated() { awaitsActivation = false }
    mutating func enteredBackground() {
        awaitsActivation = false
        hasFocus = false
    }
    mutating func focusChanged(hasFocus: Bool) { self.hasFocus = hasFocus }
}

public extension UIWindowScene {
    /// `activationState == .foregroundActive`, also when tvOS left the announcement out.
    @MainActor var isInFront: Bool {
        #if os(tvOS)
        activationState == .foregroundActive
            || (activationState == .foregroundInactive && SceneForeground.shared.isInFrontUnannounced)
        #else
        activationState == .foregroundActive
        #endif
    }
}

#if os(tvOS)
/// Applies ``SceneForegroundRule`` to the app's one scene.
@MainActor @Observable
public final class SceneForeground {
    public static let shared = SceneForeground()
    /// For UIKit code that otherwise waits for `UIApplication.didBecomeActiveNotification`.
    public static let cameToFrontUnannounced = Notification.Name("SceneForeground.cameToFrontUnannounced")
    public static let lostUnannouncedFocus = Notification.Name("SceneForeground.lostUnannouncedFocus")

    public private(set) var isInFrontUnannounced = false
    @ObservationIgnored private var rule = SceneForegroundRule()
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let grace: Duration
    @ObservationIgnored private let focusLossGrace: Duration
    @ObservationIgnored private let notifications: NotificationCenter
    @ObservationIgnored private let sceneHasFocus: @MainActor () -> Bool

    init(
        grace: Duration = SceneForegroundRule.activationGrace,
        focusLossGrace: Duration = SceneForegroundRule.focusLossGrace,
        notifications: NotificationCenter = .default,
        sceneHasFocus: (@MainActor () -> Bool)? = nil
    ) {
        self.notifications = notifications
        self.sceneHasFocus = sceneHasFocus ?? Self.connectedSceneHasFocus
        self.grace = grace
        self.focusLossGrace = focusLossGrace
    }

    /// Starts with the app, before its scene connects.
    public func start() {
        guard observers.isEmpty else { return }
        observe(UIScene.willEnterForegroundNotification) { [sceneHasFocus] in
            $0.enteredForeground()
            $0.focusChanged(hasFocus: sceneHasFocus())
        }
        observe(UIScene.didActivateNotification) { $0.activated() }
        observe(UIScene.willDeactivateNotification) { [sceneHasFocus] in
            $0.deactivated()
            $0.focusChanged(hasFocus: sceneHasFocus())
        }
        observe(UIScene.didEnterBackgroundNotification) { $0.enteredBackground() }
        observe(UIFocusSystem.didUpdateNotification) { [sceneHasFocus] in $0.focusChanged(hasFocus: sceneHasFocus()) }
    }

    private func observe(_ name: Notification.Name, _ change: @escaping @MainActor (inout SceneForegroundRule) -> Void) {
        observers.append(notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.update(change)
            }
        })
    }

    func update(_ change: (inout SceneForegroundRule) -> Void) {
        let before = rule
        change(&rule)
        guard rule != before else { return }
        pending?.cancel()
        pending = nil
        guard rule.awaitsActivation else {
            // The system has spoken: nothing to correct any more.
            if isInFrontUnannounced { isInFrontUnannounced = false }
            return
        }
        let target = rule.looksInFrontUnannounced
        guard target != isInFrontUnannounced else { return }
        pending = Task { [weak self, wait = target ? grace : focusLossGrace] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.isInFrontUnannounced = target
            self.notifications.post(name: target ? Self.cameToFrontUnannounced : Self.lostUnannouncedFocus, object: nil)
            PlozzLog.boot("scene never activated by the system, in front: \(target)")
        }
    }

    private static func connectedSceneHasFocus() -> Bool {
        UIApplication.shared.connectedScenes.contains { ($0 as? UIWindowScene)?.focusSystem?.focusedItem != nil }
    }
}

struct UnannouncedForeground: ViewModifier {
    var isInFrontForTesting: Bool?

    func body(content: Content) -> some View {
        let isInFront = isInFrontForTesting ?? SceneForeground.shared.isInFrontUnannounced
        // Transformed, not read: reading the phase here would rebuild on every phase change.
        content.transformEnvironment(\.scenePhase) { phase in
            if isInFront, phase == .inactive { phase = .active }
        }
    }
}

public extension View {
    /// Gives every view below the true `scenePhase` when tvOS leaves the activation out. Install once, at the root.
    func correctsUnannouncedForeground() -> some View { modifier(UnannouncedForeground()) }
}
#endif
#endif
