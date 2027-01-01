import CoreModels
import CoreNetworking
import Foundation

public enum LiveTVGuideAutoUpdate {
    public static let startDelay: TimeInterval = 60
    static let minimumWait: TimeInterval = 300
    static let firstRetry: TimeInterval = 900

    @MainActor
    public static func run(
        accountIDs: [String], interval: TimeInterval, resolver: @escaping LiveTVServerProviderResolver,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await LiveTVTimer.sleep(for: .seconds($0)) }
    ) async {
        guard interval > 0, !accountIDs.isEmpty else { return }
        let coordinator = LiveTVGuideRefreshCoordinator(scope: .init(
            accountIDs: accountIDs, authorizationID: "", isAuthorized: true, resolver: resolver
        ))
        await run(coordinator: coordinator, interval: interval, now: now, sleep: sleep)
    }

    @MainActor
    public static func run(
        coordinator: LiveTVGuideRefreshCoordinator, interval: TimeInterval,
        now: @escaping @Sendable () -> Date = Date.init,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await LiveTVTimer.sleep(for: .seconds($0)) }
    ) async {
        guard interval > 0 else { return }
        do {
            try await sleep(startDelay)
            var failures = 0
            while true {
                try Task.checkCancellation()
                let result = await coordinator.refresh(.scheduled)
                try Task.checkCancellation()
                guard let result else { return }
                if result.failed { PlozzLog.app.error("Automatic guide update failed; saved listings retained") }
                try await sleep(wait(
                    next: result.nextDue, failed: result.failed, failures: &failures, interval: interval, now: now()
                ))
            }
        } catch {
        }
    }

    static func wait(
        next: Date?, failed: Bool, failures: inout Int, interval: TimeInterval, now: Date
    ) -> TimeInterval {
        let wanted: TimeInterval
        if failed {
            failures += 1
            wanted = firstRetry * pow(2, Double(min(failures, 6) - 1))
        } else {
            failures = 0
            wanted = next.map { $0.timeIntervalSince(now) } ?? interval
        }
        return min(interval, max(minimumWait, wanted))
    }
}
