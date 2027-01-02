import CoreModels
import CoreNetworking
import Foundation
import Observation
import TraktService

/// Tracker-only reads honor existing profile and connection grants. They do not start imports or
/// grant server access.
@MainActor
package final class TrackerWatchHistoryLoader {
    private struct Connection: Hashable {
        let tracker: String
        let connection: String
        let activation: String
        var service: LibraryDiagnosticJournal.Service { .init(rawValue: tracker) ?? .other }
    }

    private struct Request: Equatable {
        let owner: ObjectIdentifier
        let refresh: UInt64
        let connections: [Connection]
        let foreground: Bool
    }

    private let readers: [any TrackerHistorySyncReading]
    private let mappingStore: AnimeEpisodeMappingStore
    private let scope: @MainActor () -> (TrackerWatchHistory, String?, Bool, Bool)?
    private var request: Request?
    private weak var owner: TrackerWatchHistory?
    private var cache: [Connection: TrackerWatchHistory.Read] = [:]
    private var retryAfter: [Connection: Date] = [:]
    private var load: Task<Void, Never>?
    private var animeMappings: AnimeEpisodeMappings?
    private var installedRevision: UInt64?
    private var needsMappings = false

    package convenience init(readers: [any TrackerHistorySyncReading],
                             scope: @escaping @MainActor () -> (TrackerWatchHistory, String?, Bool, Bool)?) {
        self.init(readers: readers, mappingStore: .shared, scope: scope)
    }

    init(readers: [any TrackerHistorySyncReading], mappingStore: AnimeEpisodeMappingStore,
         scope: @escaping @MainActor () -> (TrackerWatchHistory, String?, Bool, Bool)?) {
        self.readers = readers
        self.mappingStore = mappingStore
        self.scope = scope
        observe()
    }

    private func current() -> (Request, TrackerWatchHistory, Bool, Bool)? {
        guard let (history, namespace, authorized, foreground) = scope() else { return nil }
        let refresh = history.refreshGeneration
        let sources = history.enabled && authorized ? readers.compactMap { reader -> Connection? in
            guard reader.historySyncNamespace == namespace,
                  let activation = reader.historyActivationID,
                  let connection = reader.historyConnectionID else { return nil }
            return Connection(tracker: reader.historySyncTrackerID, connection: connection, activation: activation)
        } : []
        return (Request(owner: ObjectIdentifier(history), refresh: refresh, connections: sources,
                        foreground: foreground && authorized && history.enabled), history, authorized, foreground)
    }

    private func observe() {
        let state = withObservationTracking { current() } onChange: { [weak self] in
            Task { @MainActor in self?.observe() }
        }
        guard let (next, history, authorized, foreground) = state else {
            load?.cancel()
            owner?.upcomingPreview = nil
            if owner?.isRecentPreview == true { owner?.replace(snapshots: []) }
            owner?.preparingSnapshot = false
            owner?.prepareUnwatch = nil
            request = nil
            return
        }
        guard next != request else { return }
        let refresh = UUID()
        LibraryDiagnosticJournal.shared.recordHistory(.admission(
            enabled: history.enabled, authorized: authorized, foreground: foreground,
            services: next.connections.map(\.service), retry: history.retryIncomplete, afterWrite: history.pendingTraktWrite
        ), refresh: refresh)
        load?.cancel()
        owner?.upcomingPreview = nil
        if history.isRecentPreview { history.replace(snapshots: []) }
        owner?.prepareUnwatch = nil
        if owner !== history {
            owner?.preparingSnapshot = false
            owner?.replace(snapshots: [])
            owner = history
            cache.removeAll()
            retryAfter.removeAll()
            installedRevision = nil
        }
        let previousCount = cache.count
        cache = cache.filter { next.connections.contains($0.key) }
        retryAfter = retryAfter.filter { next.connections.contains($0.key) && $0.value > Date() }
        if cache.count != previousCount {
            history.diagnosticRefresh = history.enabled ? refresh : nil
            history.install(.init(reads: Array(cache.values)), replacingAuthority: true)
            installedRevision = nil
        }
        let refreshing = history.pendingTraktWrite
        request = next
        let grants = next.connections.map { "\($0.tracker):\($0.activation)" }.sorted().joined(separator: "|")
        let key = grants.isEmpty ? nil : SettingsKey.scoped(
            "com.plozz.trackerDismissals." + WatchlistReconciliationIdentity.credential(grants), namespace: scope()?.1
        )
        history.configureDismissal(key: key) { [weak self] pause in
            let validate: @MainActor @Sendable () throws -> Void = { [weak self] in
                try Task.checkCancellation()
                guard let state = self?.current()?.0, state.foreground, state.owner == next.owner,
                      state.connections == next.connections else { throw TrackerHistoryError.scopeChanged }
            }
            try validate()
            guard let pause else { return }
            guard let trakt = self?.readers.compactMap({ $0 as? TraktService }).first,
                  let grant = next.connections.first(where: { $0.tracker == "trakt" }),
                  self?.cache[grant]?.snapshot?.observations.contains(pause) == true else { throw TrackerHistoryError.scopeChanged }
            try await trakt.removePause(pause, validate: validate)
            try validate()
        }
        if next.connections.isEmpty {
            history.refreshFailed = false
            history.accessDenied = false
        }
        history.preparingSnapshot = next.foreground && !next.connections.isEmpty && cache.isEmpty
        guard next.foreground, !next.connections.isEmpty else { return }
        if history.preparingSnapshot, next.connections.count == 1, next.connections.first?.tracker == "trakt",
           !refreshing, !history.retryIncomplete {
            history.upcomingPreview = .init()
        }
        if history.observations.isEmpty { history.diagnosticRefresh = refresh }
        let priority: TaskPriority = history.preparingSnapshot ? .userInitiated : .utility
        load = Task(priority: priority) { [weak self] in
            guard let self else { return }
            let start = ContinuousClock.now
            var installed = false
            defer {
                if !installed {
                    LibraryDiagnosticJournal.shared.recordHistory(
                        request != nil && request != next ? .superseded : .cancelled, refresh: refresh, since: start
                    )
                }
            }
            let (snapshots, denied) = await LibraryDiagnosticJournal.$refreshID.withValue(refresh) {
                await read(next, refreshing: refreshing, forDisplay: true)
            }
            guard !Task.isCancelled, current()?.0 == next else { return }
            history.pendingTraktWrite = false
            history.retryIncomplete = false
            let failed = snapshots.count != next.connections.count || snapshots.values.contains { $0.snapshot == nil }
            let fresh = cache.filter { !denied.contains($0.key) }.merging(snapshots) { _, updated in updated }
            let previous = cache
            let reuse = installedRevision == history.revision
            let inputs = await Task.detached(priority: priority) { [fresh, needsMappings] in
                if reuse, previous.count == fresh.count, fresh.allSatisfy({ key, read in
                    previous[key].map { read.hasSameContent(as: $0) } == true
                }) {
                    return (changed: false, anime: needsMappings)
                }
                let anime = fresh.values.contains { snapshot in
                    switch snapshot.trackerID {
                    case "simkl":
                        return snapshot.observations.contains { $0.kind == .episode && $0.recordID.hasPrefix("anime/") }
                    case "anilist", "myanimelist":
                        return snapshot.observations.contains {
                            guard $0.kind == .series, case .animeList(let progress) = $0.fact else { return false }
                            return (progress.episodesWatched ?? 0) > 0
                        }
                    default: return false
                    }
                }
                return (changed: true, anime: anime)
            }.value
            guard !Task.isCancelled, current()?.0 == next else { return }
            if inputs.changed || installedRevision != history.revision {
                // Apply cached anime mappings before publication, but never delay
                // ordinary watches for the initial download.
                let local = inputs.anime ? await mappingStore.cachedMappings() : nil
                guard !Task.isCancelled, current()?.0 == next else { return }
                let index = await Self.index(Array(fresh.values), mappings: local, reusing: reuse ? history : nil)
                guard !Task.isCancelled, current()?.0 == next else { return }
                cache = fresh
                needsMappings = inputs.anime
                animeMappings = local
                history.install(index, replacingAuthority: !denied.isEmpty || (history.isRecentPreview && snapshots.isEmpty))
                installedRevision = history.revision
            }
            history.diagnosticRefresh = refresh
            history.refreshFailed = failed
            history.accessDenied = !denied.isEmpty
            history.upcomingPreview = nil
            history.preparingSnapshot = false
            installed = true
            LibraryDiagnosticJournal.shared.recordHistory(.installed(
                revision: history.revision, observations: history.observations.count,
                fresh: snapshots.count, retained: fresh.count - snapshots.count, failed: failed
            ), refresh: refresh, since: start)
            if !failed {
                history.prepareUnwatch = { [weak self] selection, validate in
                    self?.prepareUnwatch(selection, request: next, validateSource: validate)
                }
            }
            guard needsMappings, let mappings = await mappingStore.mappings(), mappings !== animeMappings,
                  !Task.isCancelled, current()?.0 == next else { return }
            let enriched = await Self.index(Array(fresh.values), mappings: mappings)
            guard !Task.isCancelled, current()?.0 == next else { return }
            animeMappings = mappings
            history.install(enriched)
            installedRevision = history.revision
        }
    }

    private func prepareUnwatch(_ selection: [TrackerWatchHistory.WatchSelection],
                                request: Request, validateSource: @escaping TrackerWatchHistory.ValidateSource) -> TrackerWatchHistory.Unwatch? {
        var targets: [(any TrackerWatchRemoving, MediaItem, [TrackerHistoryObservation])] = []
        for reader in readers {
            var seen = Set<String>()
            for entry in selection {
                guard let records = entry.watches[reader.historySyncTrackerID] else { continue }
                guard let writer = reader as? any TrackerWatchRemoving,
                      writer.canRemoveWatches(records, for: entry.item),
                      records.allSatisfy({ seen.insert($0.recordID).inserted }) else { return nil }
                targets.append((writer, entry.item, records))
            }
        }
        guard !targets.isEmpty, targets.count == selection.reduce(0, { $0 + $1.watches.count }),
              let version = owner?.revision else { return nil }
        return { [weak self] in
            let validate: @MainActor @Sendable () throws -> Void = { [weak self] in
                try Task.checkCancellation()
                guard let self, self.owner?.revision == version, self.current()?.0 == request,
                      request.foreground else { throw TrackerHistoryError.scopeChanged }
                try validateSource()
            }
            try validate()
            guard let self else { throw TrackerHistoryError.scopeChanged }
            // Recheck every service before deleting. Even a noncontributor may have
            // gained a play since the menu opened.
            let (fresh, _) = await self.read(request, refreshing: false, forDisplay: false)
            try validate()
            guard fresh.count == request.connections.count, fresh.values.allSatisfy({ $0.snapshot != nil }) else {
                throw TrackerHistoryError.incompleteSnapshot
            }
            let index = await Self.index(Array(fresh.values), mappings: self.animeMappings)
            try validate()
            guard selection.allSatisfy({ index.removableWatches(for: $0.item) == $0.watches }) else {
                throw TrackerHistoryError.stalePreview
            }
            for (writer, item, records) in targets {
                try await WatchMutationDeliveryAuthorization.check()
                try validate()
                try await writer.removeWatches(records, for: item, validate: validate)
            }
            try validate()
        }
    }

    private enum ReadOutcome {
        case success(TrackerWatchHistory.Read)
        case denied
        case unavailable
    }

    private func read(_ next: Request, refreshing: Bool, forDisplay: Bool) async -> ([Connection: TrackerWatchHistory.Read], Set<Connection>) {
        await withTaskGroup(of: (Connection, ReadOutcome).self) { group in
            for connection in next.connections {
                guard (retryAfter[connection] ?? .distantPast) <= Date(),
                      let reader = readers.first(where: { $0.historySyncTrackerID == connection.tracker }) else { continue }
                let allowPartial = forDisplay && cache[connection]?.snapshot == nil
                group.addTask {
                    await (connection, self.read(connection, from: reader, request: next, refreshing: refreshing, allowPartial: allowPartial))
                }
            }
            var result: [Connection: TrackerWatchHistory.Read] = [:]
            var denied = Set<Connection>()
            for await (connection, outcome) in group {
                switch outcome {
                case .success(let snapshot): result[connection] = snapshot
                case .denied: denied.insert(connection)
                case .unavailable: break
                }
            }
            return (result, denied)
        }
    }

    private func read(_ connection: Connection, from reader: any TrackerHistorySyncReading,
                      request: Request, refreshing: Bool, allowPartial: Bool) async -> ReadOutcome {
        guard !Task.isCancelled, current()?.0 == request else { return .unavailable }
        let start = ContinuousClock.now
        LibraryDiagnosticJournal.shared.recordHistory(.reading(service: connection.service))
        do {
            let result = try await snapshot(for: connection, reader: reader, request: request, refreshing: refreshing, allowPartial: allowPartial)
            guard result.trackerID == connection.tracker,
                  result.connectionID == connection.connection else { throw TrackerHistoryError.scopeChanged }
            LibraryDiagnosticJournal.shared.recordHistory(.snapshot(
                service: connection.service, observations: result.observations.count, failure: nil
            ), since: start)
            return .success(result)
        } catch {
            LibraryDiagnosticJournal.shared.recordHistory(.snapshot(
                service: connection.service, observations: 0, failure: .init(error)
            ), since: start)
            guard !Task.isCancelled, current()?.0 == request else { return .unavailable }
            if connection.tracker == "anilist" || connection.tracker == "myanimelist",
               case AppError.rateLimited(let seconds) = error {
                retryAfter[connection] = Date().addingTimeInterval(seconds.flatMap {
                    $0.isFinite && $0 > 0 ? $0 : nil
                } ?? 60)
            }
            PlozzLog.app.error("Could not refresh tracker watch history for \(connection.tracker)")
            return (error as? AppError)?.deniesLibraryAccess == true ? .denied : .unavailable
        }
    }

    private static func index(
        _ snapshots: [TrackerWatchHistory.Read], mappings: AnimeEpisodeMappings?, reusing history: TrackerWatchHistory? = nil
    ) async -> TrackerWatchHistory.Index {
        await Task.detached(priority: Task.currentPriority) {
            do {
                let anime = snapshots.first { $0.trackerID == "simkl" }?.observations ?? []
                let aliases = try mappings.map { try anime.compactMap($0.alias(for:)) } ?? []
                let ordered = snapshots.sorted { $0.trackerID < $1.trackerID }
                let ranges = try mappings.map { try ordered.compactMap(\.snapshot).flatMap($0.listRanges(for:)) } ?? []
                return TrackerWatchHistory.Index(reads: snapshots, animeAliases: aliases, animeRanges: ranges, reusing: history)
            } catch {
                PlozzLog.app.error("Could not index anime episode mappings")
                return TrackerWatchHistory.Index(reads: snapshots)
            }
        }.value
    }

    private func snapshot(
        for connection: Connection, reader: any TrackerHistorySyncReading, request: Request, refreshing: Bool, allowPartial: Bool
    ) async throws -> TrackerWatchHistory.Read {
        func readHistory(reconcilePauses: Bool = false) async throws -> TrackerWatchHistory.Read {
            if allowPartial, let trakt = reader as? TraktService {
                let force = refreshing || owner?.retryIncomplete == true
                let onRecent: (@Sendable (TrackerWatchHistory.Read, Date) async -> Void)?
                if !force, request.connections.count == 1, cache.isEmpty {
                    onRecent = { [weak self] recent, bound in
                        let index = await Self.index([recent], mappings: nil)
                        await self?.showRecent(index, after: bound, for: request)
                    }
                } else {
                    onRecent = nil
                }
                return try await trakt.readHistory(
                    expectedConnectionID: connection.connection,
                    policy: reconcilePauses ? .reconcilePauses : (force ? .retry : .automatic),
                    onRecent: onRecent, upcoming: owner?.upcomingPreview
                )
            }
            return .complete(try await reader.historySnapshot(expectedConnectionID: connection.connection))
        }
        // Trakt receipts may precede activity stamps and consistent pagination. Retry reads
        // only, never the mutation.
        if refreshing, connection.tracker == "trakt", let prior = cache[connection] {
            var reconcilePauses = false
            for delay in [Duration.seconds(1), .seconds(3), .seconds(6)] {
                do {
                    let result = try await readHistory(reconcilePauses: reconcilePauses)
                    guard result.connectionID == connection.connection, result.trackerID == connection.tracker,
                          await Self.samePlays(result.observations, prior.observations) else { return result }
                    reconcilePauses = result.snapshot == nil
                } catch TrackerHistoryError.incompleteSnapshot {
                    reconcilePauses = false
                    HandoffDiagnostics.emit("TRAKT_HISTORY retry=post-write-incomplete")
                }
                try await Task.sleep(for: delay)
                guard current()?.0 == request else { throw TrackerHistoryError.scopeChanged }
            }
        }
        return try await readHistory()
    }

    private func showRecent(_ index: TrackerWatchHistory.Index, after bound: Date, for request: Request) {
        guard !Task.isCancelled, current()?.0 == request, cache.isEmpty, let owner,
              owner.preparingSnapshot, owner.observations.isEmpty else { return }
        owner.install(index, recentPreviewAfter: bound)
    }

    @concurrent
    private static func samePlays(_ current: [TrackerHistoryObservation], _ previous: [TrackerHistoryObservation]) async -> Bool {
        guard current.count == previous.count else { return false }
        if current == previous { return true }
        let byID = Dictionary(uniqueKeysWithValues: previous.map { ($0.recordID, $0) })
        return current.allSatisfy { byID[$0.recordID] == $0 }
    }

    deinit { load?.cancel() }
}
