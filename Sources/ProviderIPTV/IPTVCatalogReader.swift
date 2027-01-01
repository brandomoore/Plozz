import CoreModels
import CoreNetworking
import Foundation
import os

final class IPTVCatalogReader: Sendable {
    static let playlistCatalogScope = "playlist-v5"
    static let maximumIdleHandles = 4

    struct OffActorReadResult<T: Sendable>: Sendable {
        let value: T
        let needsBackgroundRefresh: Bool
    }

    private struct PublishedSavedGuideState: Sendable {
        var handleID: UUID?
        var revision: String?
        var dataVersion: Int64 = 0
        var inputs: IPTVClient.SavedGuideInputs?
        var activeFlight: ColdReadFlight?
        var isClosed = false
        var isRevoked = false
        var generation: UInt64 = 0
    }

    private struct PublishedLiveCatalogState: Sendable {
        var handleID: UUID?
        var revision: String?
        var dataVersion: Int64 = 0
        var channels: [ServerLiveTVChannel]?
        var isClosed = false
    }

    private final class ReadOnlyPool: @unchecked Sendable {
        enum Checkout {
            case closed
            case reused(IPTVCatalog, generation: UInt64)
            case miss(generation: UInt64)
        }

        private let lock = NSLock()
        private var idleHandles: [IPTVCatalog] = []
        private var poolGeneration: UInt64 = 0
        private var isClosed = false

        func checkout() -> Checkout {
            lock.lock()
            defer { lock.unlock() }
            if isClosed { return .closed }
            if let handle = idleHandles.popLast() {
                return .reused(handle, generation: poolGeneration)
            }
            return .miss(generation: poolGeneration)
        }

        func release(_ handle: IPTVCatalog, generation: UInt64, storageActive: Bool) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !isClosed, poolGeneration == generation, storageActive,
                  idleHandles.count < IPTVCatalogReader.maximumIdleHandles else {
                return false
            }
            idleHandles.append(handle)
            return true
        }

        func drain(close: Bool) -> [IPTVCatalog] {
            lock.lock()
            defer { lock.unlock() }
            if close { isClosed = true }
            poolGeneration &+= 1
            let drained = idleHandles
            idleHandles.removeAll()
            return drained
        }
    }

    private final class ColdReadFlight: Sendable {
        private struct State: Sendable {
            var result: Result<IPTVClient.SavedGuideInputs?, any Error>?
            var waiters: [UUID: CheckedContinuation<IPTVClient.SavedGuideInputs?, any Error>] = [:]
            var task: Task<Void, Never>?
        }

        let generation: UInt64
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(generation: UInt64) {
            self.generation = generation
        }

        func attachTask(_ task: Task<Void, Never>) {
            let shouldCancel = state.withLock { state -> Bool in
                if state.result != nil { return true }
                state.task = task
                return false
            }
            if shouldCancel { task.cancel() }
        }

        func awaitResult() async throws -> IPTVClient.SavedGuideInputs? {
            try Task.checkCancellation()
            let waiterID = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let immediate: Result<IPTVClient.SavedGuideInputs?, any Error>? = state.withLock { state in
                        if let result = state.result { return result }
                        if Task.isCancelled { return .failure(CancellationError()) }
                        state.waiters[waiterID] = continuation
                        return nil
                    }
                    if let immediate {
                        continuation.resume(with: immediate)
                    }
                }
            } onCancel: {
                self.cancelWaiter(waiterID)
            }
        }

        private func cancelWaiter(_ waiterID: UUID) {
            let (continuation, taskToCancel) = state.withLock {
                state -> (CheckedContinuation<IPTVClient.SavedGuideInputs?, any Error>?, Task<Void, Never>?) in
                let cont = state.waiters.removeValue(forKey: waiterID)
                let cancelTask = (cont != nil && state.waiters.isEmpty && state.result == nil) ? state.task : nil
                return (cont, cancelTask)
            }
            continuation?.resume(throwing: CancellationError())
            taskToCancel?.cancel()
        }

        func finish(_ result: Result<IPTVClient.SavedGuideInputs?, any Error>) {
            let waiters = state.withLock { state -> [CheckedContinuation<IPTVClient.SavedGuideInputs?, any Error>] in
                guard state.result == nil else { return [] }
                state.result = result
                state.task = nil
                let pending = Array(state.waiters.values)
                state.waiters.removeAll()
                return pending
            }
            for waiter in waiters {
                waiter.resume(with: result)
            }
        }

        func abortForInvalidation() {
            let (waiters, task) = state.withLock {
                state -> ([CheckedContinuation<IPTVClient.SavedGuideInputs?, any Error>], Task<Void, Never>?) in
                guard state.result == nil else { return ([], nil) }
                state.result = .failure(CancellationError())
                let pending = Array(state.waiters.values)
                state.waiters.removeAll()
                let running = state.task
                state.task = nil
                return (pending, running)
            }
            task?.cancel()
            for waiter in waiters {
                waiter.resume(throwing: CancellationError())
            }
        }
    }

    private let credential: IPTVCredential
    private let catalogFileURL: URL
    private let catalogKeyData: Data
    private let storageLifecycle: ApplicationStorageLifecycle
    private let xtreamGuideURL: URL?

    private let pool = ReadOnlyPool()
    private let publishedSavedGuide = OSAllocatedUnfairLock(initialState: PublishedSavedGuideState())
    private let publishedLiveCatalog = OSAllocatedUnfairLock(initialState: PublishedLiveCatalogState())

    init(
        credential: IPTVCredential,
        catalogFileURL: URL,
        catalogKeyData: Data,
        storageLifecycle: ApplicationStorageLifecycle,
        xtreamGuideURL: URL?
    ) {
        self.credential = credential
        self.catalogFileURL = catalogFileURL
        self.catalogKeyData = catalogKeyData
        self.storageLifecycle = storageLifecycle
        self.xtreamGuideURL = xtreamGuideURL
    }

    func withReadOnlyCatalog<T>(
        returnNilIfClosed: Bool = false,
        _ body: (IPTVCatalog) throws -> T
    ) throws -> T? {
        try storageLifecycle.checkAccess()
        try Task.checkCancellation()

        let handle: IPTVCatalog
        let generation: UInt64
        switch pool.checkout() {
        case .closed:
            if returnNilIfClosed { return nil }
            throw CancellationError()
        case .reused(let reused, let gen):
            handle = reused
            generation = gen
        case .miss(let gen):
            guard let opened = try IPTVCatalog.openReadOnly(
                url: catalogFileURL,
                key: catalogKeyData,
                storageLifecycle: storageLifecycle
            ) else {
                return nil
            }
            handle = opened
            generation = gen
        }

        var succeeded = false
        defer {
            let kept = succeeded && pool.release(
                handle,
                generation: generation,
                storageActive: storageLifecycle.isActive
            )
            if !kept {
                try? handle.closeForSuspension()
            }
        }

        let result = try body(handle)
        succeeded = true
        return result
    }

    private func withReadSnapshot<T>(
        returnNilIfClosed: Bool = false,
        _ body: (IPTVCatalog) throws -> T
    ) throws -> T? {
        try withReadOnlyCatalog(returnNilIfClosed: returnNilIfClosed) { readOnly in
            try readOnly.execute("BEGIN")
            do {
                let value = try body(readOnly)
                try Task.checkCancellation()
                try readOnly.execute("COMMIT")
                return value
            } catch {
                try? readOnly.execute("ROLLBACK")
                throw error
            }
        }
    }

    func suspend() {
        let drained = pool.drain(close: false)
        let aborted = publishedSavedGuide.withLock { state -> ColdReadFlight? in
            state.handleID = nil
            state.revision = nil
            state.dataVersion = 0
            state.inputs = nil
            let flight = state.activeFlight
            state.activeFlight = nil
            state.generation &+= 1
            return flight
        }
        publishedLiveCatalog.withLock { state in
            state.handleID = nil
            state.revision = nil
            state.dataVersion = 0
            state.channels = nil
        }
        for handle in drained {
            try? handle.closeForSuspension()
        }
        aborted?.abortForInvalidation()
    }

    func close() {
        let drained = pool.drain(close: true)
        let aborted = publishedSavedGuide.withLock { state -> ColdReadFlight? in
            state.isClosed = true
            state.handleID = nil
            state.revision = nil
            state.dataVersion = 0
            state.inputs = nil
            let flight = state.activeFlight
            state.activeFlight = nil
            state.generation &+= 1
            return flight
        }
        publishedLiveCatalog.withLock { state in
            state.isClosed = true
            state.handleID = nil
            state.revision = nil
            state.dataVersion = 0
            state.channels = nil
        }
        for handle in drained {
            try? handle.closeForSuspension()
        }
        aborted?.abortForInvalidation()
    }

    func publishSavedGuideInputs(_ inputs: IPTVClient.SavedGuideInputs) {
        guard let revision = inputs.lineup.stamp.revision else { return }
        publishedSavedGuide.withLock { state in
            guard !state.isClosed, !state.isRevoked else { return }
            state.handleID = inputs.lineup.stamp.handleID
            state.revision = revision
            state.dataVersion = inputs.lineup.stamp.dataVersion
            state.inputs = inputs
            state.generation &+= 1
        }
    }

    func clearPublishedSavedGuide(unrevoke: Bool) {
        let aborted = publishedSavedGuide.withLock { state -> ColdReadFlight? in
            state.handleID = nil
            state.revision = nil
            state.dataVersion = 0
            state.inputs = nil
            if unrevoke, !state.isClosed { state.isRevoked = false }
            let flight = state.activeFlight
            state.activeFlight = nil
            state.generation &+= 1
            return flight
        }
        publishedLiveCatalog.withLock { state in
            state.handleID = nil
            state.revision = nil
            state.dataVersion = 0
            state.channels = nil
        }
        aborted?.abortForInvalidation()
    }

    func setSavedGuideRevoked(_ revoked: Bool) {
        let aborted = publishedSavedGuide.withLock { state -> ColdReadFlight? in
            guard !state.isClosed else { return nil }
            state.isRevoked = revoked
            var flight: ColdReadFlight?
            if revoked {
                state.handleID = nil
                state.revision = nil
                state.dataVersion = 0
                state.inputs = nil
                flight = state.activeFlight
                state.activeFlight = nil
            }
            state.generation &+= 1
            return flight
        }
        aborted?.abortForInvalidation()
    }

    func publishedSavedGuideInputsLookup() throws -> IPTVClient.PublishedGuideInputsLookup {
        try storageLifecycle.checkAccess()
        try Task.checkCancellation()
        return publishedSavedGuide.withLock { state in
            if state.isClosed || state.isRevoked { return .blocked }
            if let inputs = state.inputs { return .hit(inputs) }
            return .miss
        }
    }

    func checkPublishedGuideLineup(_ lineup: IPTVClient.SavedGuideLineup) throws -> IPTVClient.PublishedGuideLineupCheck {
        try storageLifecycle.checkAccess()
        try Task.checkCancellation()
        return publishedSavedGuide.withLock { state in
            if state.isClosed || state.isRevoked { return .known(false) }
            guard let lineupRevision = lineup.stamp.revision else { return .miss }
            if let cachedRevision = state.revision, cachedRevision != lineupRevision {
                return .known(false)
            }
            if state.handleID == lineup.stamp.handleID,
               state.inputs != nil,
               state.dataVersion != lineup.stamp.dataVersion {
                return .known(false)
            }
            return .miss
        }
    }

    func isCurrentGuideLineupOffActor(_ lineup: IPTVClient.SavedGuideLineup) throws -> Bool {
        guard let expectedRevision = lineup.stamp.revision else { return false }
        switch try checkPublishedGuideLineup(lineup) {
        case .known(let isCurrent):
            return isCurrent
        case .miss:
            break
        }
        return try withReadSnapshot(returnNilIfClosed: true) { readOnly in
            guard try readOnly.state("live-revision") == expectedRevision else { return false }
            let currentDataVersion = try readOnly.dataVersion()
            if readOnly.instanceID == lineup.stamp.handleID {
                return currentDataVersion == lineup.stamp.dataVersion
            }
            let staleOnThisHandle = publishedSavedGuide.withLock { state in
                state.handleID == readOnly.instanceID
                    && state.revision == expectedRevision
                    && state.dataVersion != currentDataVersion
            }
            return !staleOnThisHandle
        } ?? false
    }

    private func validatedPublishedSavedGuide() throws -> (inputs: IPTVClient.SavedGuideInputs?, blocked: Bool, generation: UInt64) {
        let snapshot = publishedSavedGuide.withLock { state in
            (
                handleID: state.handleID,
                revision: state.revision,
                dataVersion: state.dataVersion,
                inputs: state.inputs,
                blocked: state.isClosed || state.isRevoked,
                generation: state.generation
            )
        }
        if snapshot.blocked { return (nil, true, snapshot.generation) }
        guard let cached = snapshot.inputs,
              let cachedHandleID = snapshot.handleID,
              let cachedRevision = snapshot.revision else {
            return (nil, false, snapshot.generation)
        }
        let matched = try withReadSnapshot(returnNilIfClosed: true) { readOnly -> Bool in
            guard readOnly.instanceID == cachedHandleID else { return false }
            guard try readOnly.state("live-revision") == cachedRevision else { return false }
            return try readOnly.dataVersion() == snapshot.dataVersion
        }
        return (matched == true ? cached : nil, false, snapshot.generation)
    }

    func savedGuideInputsOffActor() async throws -> IPTVClient.SavedGuideInputs? {
        while true {
            try storageLifecycle.checkAccess()
            try Task.checkCancellation()

            let validated = try validatedPublishedSavedGuide()
            if validated.blocked { return nil }
            if let inputs = validated.inputs { return inputs }

            enum Action {
                case blocked
                case revalidate
                case join(ColdReadFlight)
                case run(ColdReadFlight)
            }

            let action: Action = publishedSavedGuide.withLock { state in
                if state.isClosed || state.isRevoked { return .blocked }
                if state.inputs != nil, state.generation != validated.generation {
                    return .revalidate
                }
                if let existing = state.activeFlight, existing.generation == state.generation {
                    return .join(existing)
                }
                let flight = ColdReadFlight(generation: state.generation)
                state.activeFlight = flight
                return .run(flight)
            }

            let flight: ColdReadFlight
            switch action {
            case .blocked:
                return nil
            case .revalidate:
                continue
            case .join(let existing):
                flight = existing
            case .run(let created):
                flight = created
                #if DEBUG
                let probe = IPTVLineupProbe.record
                #endif
                let task = Task.detached(priority: Task.currentPriority) { [self, created] in
                    let outcome: Result<IPTVClient.SavedGuideInputs?, any Error>
                    do {
                        #if DEBUG
                        let read = try IPTVLineupProbe.$record.withValue(probe) {
                            try self.readSavedGuideInputsFromCatalog()
                        }
                        #else
                        let read = try self.readSavedGuideInputsFromCatalog()
                        #endif
                        outcome = .success(read)
                    } catch {
                        outcome = .failure(error)
                    }

                    let blockedAfterRead = self.publishedSavedGuide.withLock { state -> Bool in
                        if state.activeFlight === created {
                            state.activeFlight = nil
                        }
                        if state.isClosed || state.isRevoked { return true }
                        if case .success(let result) = outcome,
                           let result,
                           let revision = result.lineup.stamp.revision,
                           state.generation == created.generation {
                            state.handleID = result.lineup.stamp.handleID
                            state.revision = revision
                            state.dataVersion = result.lineup.stamp.dataVersion
                            state.inputs = result
                            state.generation &+= 1
                        }
                        return false
                    }
                    if blockedAfterRead {
                        created.finish(.success(nil))
                    } else {
                        created.finish(outcome)
                    }
                }
                created.attachTask(task)
            }

            do {
                let inputs = try await flight.awaitResult()
                try storageLifecycle.checkAccess()
                try Task.checkCancellation()
                let postWait = publishedSavedGuide.withLock { state in
                    (blocked: state.isClosed || state.isRevoked, generation: state.generation)
                }
                if postWait.blocked { return nil }
                if let inputs { return inputs }
                if postWait.generation != flight.generation { continue }
                return nil
            } catch is CancellationError {
                try storageLifecycle.checkAccess()
                try Task.checkCancellation()
                continue
            }
        }
    }

    private func readSavedGuideInputsFromCatalog() throws -> IPTVClient.SavedGuideInputs? {
        let result = try withReadSnapshot(returnNilIfClosed: true) { readOnly -> IPTVClient.SavedGuideInputs? in
            let committed: Bool
            switch credential.mode {
            case .file:
                committed = try readOnly.state("playlist") != nil
            case .xtream:
                committed = try Self.catalogCommittedAt("live", using: readOnly) != nil
            case .playlist:
                committed = try Self.catalogCommittedAt(Self.playlistCatalogScope, using: readOnly) != nil
            }
            guard committed else { return nil }
            let stamp = IPTVClient.LiveLineupStamp(
                handleID: readOnly.instanceID,
                revision: try readOnly.state("live-revision"),
                dataVersion: try readOnly.dataVersion()
            )
            let entries = try Self.readLineupEntries(using: readOnly, stamp: stamp).entries
            let lineup = try Self.buildSavedGuideLineup(stamp: stamp, entries: entries)
            let providerURLs = (try? Self.savedGuideURLs(
                credential: credential,
                xtreamGuideURL: xtreamGuideURL,
                using: readOnly
            )) ?? []
            return IPTVClient.SavedGuideInputs(lineup: lineup, providerURLs: providerURLs)
        }
        return result ?? nil
    }

    private func scopeFreshness(
        library: String,
        using catalog: IPTVCatalog,
        guideUpdateInterval: @Sendable () -> TimeInterval?
    ) throws -> (committed: Bool, needsBackgroundRefresh: Bool) {
        switch credential.mode {
        case .file:
            return (committed: try catalog.state("playlist") != nil, needsBackgroundRefresh: false)
        case .playlist:
            let scope = Self.playlistCatalogScope
            guard let committedAt = try Self.catalogCommittedAt(scope, using: catalog) else {
                return (committed: false, needsBackgroundRefresh: false)
            }
            let needsGuideDiscovery = try !credential.automaticallyDiscoversGuides
                && credential.explicitGuideURLs.isEmpty
                && catalog.state(Self.playlistCatalogScope) == nil
            if needsGuideDiscovery {
                return (committed: false, needsBackgroundRefresh: false)
            }
            let ceiling = max(
                guideUpdateInterval() ?? IPTVClient.maximumSavedLiveLineupAge,
                IPTVClient.minimumListingInterval
            )
            let refreshesWhenRead = Date().timeIntervalSince(committedAt) >= ceiling
            return (committed: true, needsBackgroundRefresh: refreshesWhenRead)
        case .xtream:
            let scope = library
            guard let committedAt = try Self.catalogCommittedAt(scope, using: catalog) else {
                return (committed: false, needsBackgroundRefresh: false)
            }
            let ceiling = scope == "live"
                ? IPTVClient.maximumSavedLiveLineupAge
                : max(
                    guideUpdateInterval() ?? IPTVClient.maximumSavedLiveLineupAge,
                    IPTVClient.minimumListingInterval
                )
            return (committed: true, needsBackgroundRefresh: Date().timeIntervalSince(committedAt) >= ceiling)
        }
    }

    func recordOffActor(
        _ id: String,
        guideUpdateInterval: @Sendable () -> TimeInterval?
    ) throws -> OffActorReadResult<IPTVRecord>? {
        enum Lookup {
            case fallbackToActor
            case notFound
            case found(OffActorReadResult<IPTVRecord>)
        }

        let library = id.hasPrefix("movie:") ? "movies"
            : (id.hasPrefix("series:") || id.hasPrefix("season:") || id.hasPrefix("episode:")) ? "series" : "live"
        let lookup = try withReadOnlyCatalog(returnNilIfClosed: false) { readOnly -> Lookup in
            let freshness = try scopeFreshness(
                library: library,
                using: readOnly,
                guideUpdateInterval: guideUpdateInterval
            )
            guard freshness.committed else { return .fallbackToActor }
            do {
                let record = try readOnly.record(id)
                return .found(OffActorReadResult(
                    value: record,
                    needsBackgroundRefresh: freshness.needsBackgroundRefresh
                ))
            } catch AppError.notFound {
                let parts = id.split(separator: ":")
                if credential.mode == .xtream, parts.count == 3,
                   parts[0] == "episode" || parts[0] == "season" {
                    return .fallbackToActor
                }
                return .notFound
            }
        }

        switch lookup {
        case .found(let result):
            return result
        case .notFound:
            throw AppError.notFound
        case .fallbackToActor, nil:
            return nil
        }
    }

    func pageOffActor(
        library: String,
        kind: MediaItemKind,
        page: PageRequest,
        guideUpdateInterval: @Sendable () -> TimeInterval?
    ) throws -> OffActorReadResult<MediaPage>? {
        enum Lookup {
            case fallbackToActor
            case unsupported
            case found(OffActorReadResult<MediaPage>)
        }

        let lookup = try withReadSnapshot(returnNilIfClosed: false) { readOnly -> Lookup in
            let freshness = try scopeFreshness(
                library: library,
                using: readOnly,
                guideUpdateInterval: guideUpdateInterval
            )
            guard freshness.committed else { return .fallbackToActor }
            guard page.filters.isEmpty else { return .unsupported }
            let field: String
            switch page.sort.field {
            case .name: field = "title COLLATE NOCASE"
            case .dateAdded: field = "added"
            case .year: field = "year"
            default: return .unsupported
            }
            let values = [library, kind.rawValue]
            let predicate = "library = ? AND kind = ?"
            let order = field + (page.sort.direction == .descending ? " DESC" : " ASC") + ", id"
            let records = try readOnly.records(
                where: predicate,
                values: values,
                order: order,
                start: page.startIndex,
                limit: page.limit
            )
            let items = try records.map { record -> MediaItem in
                var item = record.item
                let detailsFetched = try readOnly.detailsFetched(item.id)
                item.catalogIdentityIsComplete = Self.hasStrongListingID(item) || detailsFetched
                return item
            }
            let totalCount = try readOnly.count(where: predicate, values: values)
            return .found(OffActorReadResult(
                value: MediaPage(items: items, startIndex: page.startIndex, totalCount: totalCount),
                needsBackgroundRefresh: freshness.needsBackgroundRefresh
            ))
        }

        switch lookup {
        case .found(let result):
            return result
        case .unsupported:
            throw IPTVError.unsupported
        case .fallbackToActor, nil:
            return nil
        }
    }

    func searchOffActor(
        _ query: String,
        libraries: [String],
        limit: Int,
        guideUpdateInterval: @Sendable () -> TimeInterval?
    ) throws -> (items: [MediaItem], staleLibraries: [String])? {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, limit > 0, !libraries.isEmpty else { return ([], []) }

        let result = try withReadSnapshot(returnNilIfClosed: false) { readOnly -> (items: [MediaItem], staleLibraries: [String])? in
            var staleLibraries: [String] = []
            for library in libraries {
                let freshness = try scopeFreshness(
                    library: library,
                    using: readOnly,
                    guideUpdateInterval: guideUpdateInterval
                )
                guard freshness.committed else { return nil }
                if freshness.needsBackgroundRefresh {
                    staleLibraries.append(library)
                }
            }
            let items = try readOnly.searchVOD(query, libraries: libraries, limit: limit)
            return (items: items, staleLibraries: staleLibraries)
        }
        return result ?? nil
    }

    func cachedLiveTVCatalogOffActor() throws -> OffActorReadResult<ServerLiveTVCatalogSnapshot>? {
        let result = try withReadSnapshot(returnNilIfClosed: false) { readOnly -> OffActorReadResult<ServerLiveTVCatalogSnapshot>? in
            let scope = credential.mode == .xtream ? "live" : Self.playlistCatalogScope
            let committed: Bool
            let needsBackgroundRefresh: Bool
            switch credential.mode {
            case .file:
                committed = try readOnly.state("playlist") != nil
                needsBackgroundRefresh = false
            case .playlist:
                guard try Self.catalogCommittedAt(scope, using: readOnly) != nil else {
                    return nil
                }
                let needsGuideDiscovery = try !credential.automaticallyDiscoversGuides
                    && credential.explicitGuideURLs.isEmpty
                    && readOnly.state(Self.playlistCatalogScope) == nil
                if needsGuideDiscovery { return nil }
                committed = true
                needsBackgroundRefresh = false
            case .xtream:
                guard let savedAt = try Self.catalogCommittedAt("live", using: readOnly) else {
                    return nil
                }
                committed = true
                needsBackgroundRefresh = Date().timeIntervalSince(savedAt) >= IPTVClient.maximumSavedLiveLineupAge
            }
            guard committed else { return nil }
            let supportsGuide = try credential.mode == .xtream || !credential.explicitGuideURLs.isEmpty
                || !credential.extraGuideURLs.isEmpty
                || readOnly.count(where: "kind = ?", values: [MediaItemKind.unknown.rawValue]) > 0
            let channels = try readLiveChannels(using: readOnly)
            return OffActorReadResult(
                value: ServerLiveTVCatalogSnapshot(channels: channels, supportsGuide: supportsGuide),
                needsBackgroundRefresh: needsBackgroundRefresh
            )
        }
        return result ?? nil
    }

    func committedLineupRevisionOffActor() throws -> String? {
        let result = try withReadSnapshot(returnNilIfClosed: true) { readOnly -> String? in
            guard let revision = try readOnly.state("live-revision") else { return nil }
            let token = try Self.liveLineupToken(using: readOnly)
            return "\(revision)#\(token)"
        }
        return result ?? nil
    }

    func committedLiveChannelsOffActor(
        guideUpdateInterval: @Sendable () -> TimeInterval?
    ) throws -> OffActorReadResult<[ServerLiveTVChannel]>? {
        let result = try withReadSnapshot(returnNilIfClosed: true) { readOnly -> OffActorReadResult<[ServerLiveTVChannel]>? in
            let freshness = try scopeFreshness(
                library: "live",
                using: readOnly,
                guideUpdateInterval: guideUpdateInterval
            )
            guard freshness.committed else { return nil }
            let channels = try readLiveChannels(using: readOnly)
            return OffActorReadResult(value: channels, needsBackgroundRefresh: freshness.needsBackgroundRefresh)
        }
        return result ?? nil
    }

    private func readLiveChannels(using readOnly: IPTVCatalog) throws -> [ServerLiveTVChannel] {
        let handleID = readOnly.instanceID
        let revision = try readOnly.state("live-revision")
        let dataVersion = try readOnly.dataVersion()
        if let revision {
            let cached = publishedLiveCatalog.withLock { state -> [ServerLiveTVChannel]? in
                guard !state.isClosed,
                      state.handleID == handleID,
                      state.revision == revision,
                      state.dataVersion == dataVersion else { return nil }
                return state.channels
            }
            if let cached { return cached }
        }
        let stamp = IPTVClient.LiveLineupStamp(handleID: handleID, revision: revision, dataVersion: dataVersion)
        let entries = try Self.readLineupEntries(using: readOnly, stamp: stamp).entries
        let channels = Self.buildLiveChannels(entries)
        if let revision, storageLifecycle.isActive {
            publishedLiveCatalog.withLock { state in
                guard !state.isClosed else { return }
                state.handleID = handleID
                state.revision = revision
                state.dataVersion = dataVersion
                state.channels = channels
            }
        } else {
            publishedLiveCatalog.withLock { state in
                state.handleID = nil
                state.revision = nil
                state.dataVersion = 0
                state.channels = nil
            }
        }
        return channels
    }

    static func buildLiveChannels(_ entries: [IPTVLineupEntry]) -> [ServerLiveTVChannel] {
        entries.enumerated().map { index, entry in
            ServerLiveTVChannel(
                id: entry.id, name: entry.title,
                number: entry.channelNumber.map(String.init) ?? String(index + 1),
                imageURL: entry.posterURL, isAdult: entry.isAdult, groups: entry.tags,
                replayAvailability: entry.replayAvailability,
                guideID: entry.guideID, guideName: entry.guideName, guideCountry: entry.guideCountry,
                guideLanguage: entry.guideLanguage
            )
        }
    }

    func liveChannelCountOffActor(
        guideUpdateInterval: @Sendable () -> TimeInterval?
    ) throws -> OffActorReadResult<Int>? {
        let result = try withReadOnlyCatalog(returnNilIfClosed: false) { readOnly -> OffActorReadResult<Int>? in
            let freshness = try scopeFreshness(
                library: "live",
                using: readOnly,
                guideUpdateInterval: guideUpdateInterval
            )
            guard freshness.committed else { return nil }
            let count = try readOnly.count(where: "live = 1")
            return OffActorReadResult(value: count, needsBackgroundRefresh: freshness.needsBackgroundRefresh)
        }
        return result ?? nil
    }

    func hasItemsOffActor(
        in library: String,
        kind: MediaItemKind,
        guideUpdateInterval: @Sendable () -> TimeInterval?
    ) throws -> OffActorReadResult<Bool>? {
        let result = try withReadOnlyCatalog(returnNilIfClosed: false) { readOnly -> OffActorReadResult<Bool>? in
            let freshness = try scopeFreshness(
                library: library,
                using: readOnly,
                guideUpdateInterval: guideUpdateInterval
            )
            guard freshness.committed else { return nil }
            let hasItems = try readOnly.count(where: "library = ? AND kind = ?", values: [library, kind.rawValue]) > 0
            return OffActorReadResult(value: hasItems, needsBackgroundRefresh: freshness.needsBackgroundRefresh)
        }
        return result ?? nil
    }

    func playedFactsOffActor(for items: [MediaItem]) throws -> [String: PlayedStreamFacts] {
        let files = items.filter { $0.kind == .movie || $0.kind == .episode }
        guard !files.isEmpty else { return [:] }
        return try withReadOnlyCatalog(returnNilIfClosed: false) { readOnly in
            let stored = try readOnly.playedFacts(ids: files.map(\.id))
            var result: [String: PlayedStreamFacts] = [:]
            for item in files {
                guard let entry = stored[item.id], entry.revision == Self.playedRevision(item),
                      let facts = try? JSONDecoder().decode(PlayedStreamFacts.self, from: Data(entry.payload.utf8))
                else { continue }
                result[item.id] = facts
            }
            return result
        } ?? [:]
    }

    func matchedTMDBIDsOffActor(for items: [MediaItem]) throws -> [String: String] {
        let titles = items.filter {
            ($0.kind == .movie || $0.kind == .series) && $0.providerIDs["tmdb"]?.isEmpty != false
        }
        guard !titles.isEmpty else { return [:] }
        return try withReadOnlyCatalog(returnNilIfClosed: false) { readOnly in
            try readOnly.matchedTMDBIDs(ids: titles.map(\.id))
        } ?? [:]
    }

    static func catalogCommittedAt(_ scope: String, using catalog: IPTVCatalog) throws -> Date? {
        var raw = try catalog.state(scope)
        if raw == nil, scope == playlistCatalogScope { raw = try catalog.state("playlist-v4") }
        guard let raw, let time = TimeInterval(raw), time.isFinite else { return nil }
        return Date(timeIntervalSince1970: time)
    }

    static func readLineupEntries(
        using catalog: IPTVCatalog,
        stamp: IPTVClient.LiveLineupStamp,
        includePosterURLs: Bool = true
    ) throws -> (entries: [IPTVLineupEntry], missingToken: String?) {
        let token = try stamp.revision.map { _ in try liveLineupToken(using: catalog) }
        if let token, let saved = try catalog.lineup(token: token, includePosterURLs: includePosterURLs) {
            return (saved, nil)
        }
        let entries = try catalog.liveLineupEntries()
        return (entries, token)
    }

    static func liveLineupToken(using catalog: IPTVCatalog) throws -> String {
        let scopes = ["live", playlistCatalogScope, "playlist", "playlist-v4"]
        let committed = try scopes.map { try catalog.state($0) ?? "" }
        return (committed + [String(try catalog.count(where: "live = 1"))]).joined(separator: "|")
    }

    static func buildSavedGuideLineup(
        stamp: IPTVClient.LiveLineupStamp,
        entries: [IPTVLineupEntry]
    ) throws -> IPTVClient.SavedGuideLineup {
        guard entries.count <= 100_000 else { throw LiveTVSourceImportError.guideTooLarge }
        #if DEBUG
        IPTVLineupProbe.record?(.fullClientMaps)
        #endif
        let ordered = entries.map {
            IPTVProvider.IPTVGuideChannel(
                id: $0.id, name: $0.title, guideID: $0.guideID, guideName: $0.guideName, country: $0.guideCountry,
                groups: $0.tags
            )
        }
        #if DEBUG
        IPTVLineupProbe.record?(.providerIDMaps)
        #endif
        var byID: [String: IPTVProvider.IPTVGuideChannel] = [:]
        byID.reserveCapacity(ordered.count)
        for channel in ordered {
            try Task.checkCancellation()
            byID[channel.id] = channel
        }
        try Task.checkCancellation()
        return IPTVClient.SavedGuideLineup(
            stamp: stamp,
            revision: stamp.revision.map { _ in UUID().uuidString },
            ordered: ordered,
            byID: byID
        )
    }

    static func committedPlaylistGuideURLs(using catalog: IPTVCatalog) throws -> [URL] {
        let guides = try catalog.records(
            where: "kind = ?",
            values: [MediaItemKind.unknown.rawValue],
            order: "id",
            limit: 32
        ).compactMap(\.streamURL)
        guard guides.allSatisfy(LiveTVPlaylistSource.isSupportedURL) else {
            throw LiveTVSourceImportError.invalidGuide
        }
        return guides
    }

    static func savedGuideURLs(
        credential: IPTVCredential,
        xtreamGuideURL: URL?,
        using catalog: IPTVCatalog
    ) throws -> [URL] {
        if !credential.explicitGuideURLs.isEmpty { return credential.explicitGuideURLs }
        if let xtreamGuideURL { return [xtreamGuideURL] }
        return try committedPlaylistGuideURLs(using: catalog)
    }

    static func hasStrongListingID(_ item: MediaItem) -> Bool {
        [ProviderIDNamespace.tmdb, .imdb, .tvdb].contains { item.providerIDs.providerID($0) != nil }
    }

    static func playedRevision(_ item: MediaItem) -> String {
        item.librarySortValues?.dateAdded
            .flatMap { Int64(exactly: $0.timeIntervalSince1970.rounded(.towardZero)) }.map { String($0) } ?? ""
    }
}
