import Foundation
import HomeBrowseKit

/// Coordinates non-critical post-launch background work so it does not compete
/// with Home's initial live load on startup.
///
/// Background jobs (`IdentityIndexModel.warmIdentityIndex`, `musicAvailability.probe`,
/// `seerService.refreshStatus`, `refreshServerNames`, `TopShelfPublisher`) suspend on
/// ``waitUntilReleased()`` until Home's initial live rows settle — or until a
/// bounded fallback timer fires if Home is empty, offline, or gated behind
/// onboarding/profile selection.
@MainActor
public final class StartupBackgroundWorkGate {
    public private(set) var isReleased: Bool
    package weak var homeNavigation: HomeNavigationActivity?
    private let fallbackDelay: Duration
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private nonisolated(unsafe) var fallbackTask: Task<Void, Never>?

    /// A released gate for previews, tests, and contexts that must not defer work.
    public nonisolated static var immediatelyReleased: StartupBackgroundWorkGate {
        StartupBackgroundWorkGate(initiallyReleased: true)
    }

    public nonisolated init(
        fallbackDelay: Duration = .seconds(4),
        initiallyReleased: Bool = false
    ) {
        self.fallbackDelay = fallbackDelay
        self.isReleased = initiallyReleased
    }

    deinit {
        fallbackTask?.cancel()
    }

    /// Arms the bounded fallback timer once, so deferred work still runs when
    /// Home never settles.
    public func armFallbackTimerIfNeeded() {
        guard !isReleased, fallbackTask == nil else { return }
        let delay = fallbackDelay
        fallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.release()
        }
    }

    /// Releases all current and future waiters immediately (idempotent).
    public func release() {
        guard !isReleased else { return }
        isReleased = true
        fallbackTask?.cancel()
        fallbackTask = nil
        let pending = Array(waiters.values)
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

    /// Suspends until ``release()`` is called, the fallback timer expires, or
    /// the calling task is cancelled.
    public func waitUntilReleased() async {
        if isReleased || Task.isCancelled { return }
        armFallbackTimerIfNeeded()
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isReleased || Task.isCancelled {
                    continuation.resume()
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.waiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    /// Optional work should not compete with a viewer already moving through
    /// the first live rows. A sustained hold must not starve household sync.
    package func waitForLaunchWindow() async throws {
        await waitUntilReleased()
        try Task.checkCancellation()
        try await homeNavigation?.waitUntilSettled(deadline: .now + fallbackDelay)
    }
}
