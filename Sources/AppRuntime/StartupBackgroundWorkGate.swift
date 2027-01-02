import Foundation
import HomeBrowseKit

@MainActor
public final class StartupBackgroundWorkGate {
    public private(set) var isReleased: Bool
    package weak var homeNavigation: HomeNavigationActivity?
    private var libraryInventory: StartupBackgroundWorkGate?
    private let fallbackDelay: Duration
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private nonisolated(unsafe) var fallbackTask: Task<Void, Never>?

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

    public func armFallbackTimerIfNeeded() {
        guard !isReleased, fallbackTask == nil else { return }
        let delay = fallbackDelay
        fallbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.release()
        }
    }

    public func release() {
        guard !isReleased else { return }
        isReleased = true
        fallbackTask?.cancel()
        fallbackTask = nil
        let pending = Array(waiters.values)
        waiters.removeAll()
        pending.forEach { $0.resume() }
    }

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

    package func deferIndexForLibraryInventory() {
        guard !isReleased, libraryInventory == nil else { return }
        libraryInventory = StartupBackgroundWorkGate(fallbackDelay: .seconds(12))
    }

    package func homeLoadSettled() {
        libraryInventory?.release()
        libraryInventory = nil
        release()
    }

    package func waitForIndexWindow() async throws {
        await waitUntilReleased()
        try Task.checkCancellation()
        await libraryInventory?.waitUntilReleased()
        try Task.checkCancellation()
        try await homeNavigation?.waitUntilSettled(deadline: .now + fallbackDelay)
    }

    package func waitForLaunchWindow() async throws {
        await waitUntilReleased()
        try Task.checkCancellation()
        try await homeNavigation?.waitUntilSettled(deadline: .now + fallbackDelay)
    }
}
