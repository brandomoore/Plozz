import CoreModels
import CoreNetworking
import Foundation
import Observation

/// Observes the same profile/connection grants as tracker delivery. Reading
/// tracker-only history never creates a history-import session or server grant.
@MainActor
package final class TrackerWatchHistoryLoader {
    private struct Connection: Hashable {
        let tracker: String
        let connection: String
        let activation: String
    }

    private struct Request: Equatable {
        let owner: ObjectIdentifier
        let refresh: UInt64
        let connections: [Connection]
        let foreground: Bool
    }

    private let readers: [any TrackerHistorySyncReading]
    private let scope: @MainActor () -> (TrackerWatchHistory, String?, Bool, Bool)?
    private var request: Request?
    private weak var owner: TrackerWatchHistory?
    private var cache: [Connection: TrackerHistorySnapshot] = [:]
    private var load: Task<Void, Never>?

    package init(readers: [any TrackerHistorySyncReading],
                 scope: @escaping @MainActor () -> (TrackerWatchHistory, String?, Bool, Bool)?) {
        self.readers = readers
        self.scope = scope
        observe()
    }

    private func current() -> (Request, TrackerWatchHistory)? {
        guard let (history, namespace, authorized, foreground) = scope() else { return nil }
        let refresh = history.refreshGeneration
        let sources = history.enabled && authorized ? readers.compactMap { reader -> Connection? in
            guard reader.historySyncNamespace == namespace,
                  let activation = reader.historyActivationID,
                  let connection = reader.historyConnectionID else { return nil }
            return Connection(tracker: reader.historySyncTrackerID, connection: connection, activation: activation)
        } : []
        return (Request(owner: ObjectIdentifier(history), refresh: refresh, connections: sources,
                        foreground: foreground && authorized && history.enabled), history)
    }

    private func observe() {
        let state = withObservationTracking { current() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        guard let (next, history) = state, next != request else { return }
        load?.cancel()
        if owner !== history {
            owner?.replace(snapshots: [])
            owner = history
            cache.removeAll()
        }
        let previousCount = cache.count
        cache = cache.filter { next.connections.contains($0.key) }
        if cache.count != previousCount {
            // Withdraw disconnected identities before suspending for another read.
            history.replace(snapshots: Array(cache.values))
        }
        let refreshing = history.writeGeneration == next.refresh && request?.refresh != next.refresh
        request = next
        if next.connections.isEmpty { history.refreshFailed = false }
        guard next.foreground, !next.connections.isEmpty else { return }
        load = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            var fresh = cache
            var failed = false
            for connection in next.connections {
                guard !Task.isCancelled, current()?.0 == next,
                      let reader = readers.first(where: { $0.historySyncTrackerID == connection.tracker }) else { return }
                do {
                    let snapshot = try await snapshot(for: connection, reader: reader, request: next, refreshing: refreshing)
                    guard snapshot.trackerID == connection.tracker,
                          snapshot.connectionID == connection.connection else { throw TrackerHistoryError.scopeChanged }
                    fresh[connection] = snapshot
                } catch {
                    guard !Task.isCancelled, current()?.0 == next else { return }
                    failed = true
                    PlozzLog.app.error("Could not refresh tracker watch history for \(connection.tracker)")
                }
            }
            guard !Task.isCancelled, current()?.0 == next else { return }
            let snapshots = Array(fresh.values)
            let index = await Task.detached(priority: .utility) { TrackerWatchHistory.Index(snapshots) }.value
            guard !Task.isCancelled, current()?.0 == next else { return }
            cache = fresh
            history.install(index)
            history.refreshFailed = failed
        }
    }

    private func snapshot(
        for connection: Connection, reader: any TrackerHistorySyncReading, request: Request, refreshing: Bool
    ) async throws -> TrackerHistorySnapshot {
        // A scrobble receipt can precede both the activity stamp and consistent
        // pagination. Retry reads only; never replay the mutation.
        if refreshing, connection.tracker == "trakt", let prior = cache[connection] {
            for delay in [Duration.seconds(1), .seconds(3), .seconds(6)] {
                let result = try await reader.historySnapshot(expectedConnectionID: connection.connection)
                guard result.connectionID == connection.connection, result.trackerID == connection.tracker,
                      result.observations == prior.observations else { return result }
                try await Task.sleep(for: delay)
                guard current()?.0 == request else { throw TrackerHistoryError.scopeChanged }
            }
        }
        return try await reader.historySnapshot(expectedConnectionID: connection.connection)
    }

    deinit { load?.cancel() }
}
