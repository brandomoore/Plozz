import Foundation

/// Scheduling state, not render state. Input must never invalidate Home.
@MainActor
package final class HomeNavigationActivity {
    package static let settleInterval: Duration = .milliseconds(800)
    private let started: ContinuousClock.Instant
    package private(set) var lastInteraction: ContinuousClock.Instant?
    private var pressingDirection = false

    package nonisolated init(now: ContinuousClock.Instant = .now) {
        started = now
    }

    package func recordInteraction(at now: ContinuousClock.Instant = .now) {
        lastInteraction = now
    }

    package func setPressingDirection(_ pressed: Bool, at now: ContinuousClock.Instant = .now) {
        guard pressingDirection != pressed else { return }
        pressingDirection = pressed
        recordInteraction(at: now)
    }

    package func isIdle(for interval: Duration, at now: ContinuousClock.Instant = .now) -> Bool {
        !pressingDirection && (lastInteraction ?? started).duration(to: now) >= interval
    }

    package var isNavigating: Bool {
        lastInteraction != nil && !isIdle(for: Self.settleInterval)
    }

    package func waitUntilSettled(
        includeInitialDelay: Bool = true, deadline: ContinuousClock.Instant? = nil
    ) async throws {
        let start = includeInitialDelay ? ContinuousClock.now : lastInteraction
        while true {
            try Task.checkCancellation()
            guard let start else { return }
            let last = pressingDirection ? .now : max(start, lastInteraction ?? start)
            let settled = last + Self.settleInterval
            let wake = min(settled, deadline ?? settled)
            guard wake > .now else { return }
            try await Task.sleep(until: wake, clock: .continuous)
        }
    }
}
