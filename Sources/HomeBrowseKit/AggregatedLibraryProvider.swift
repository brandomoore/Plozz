import Foundation
import CoreModels
import CoreNetworking

public struct AggregatedLibrarySource: Sendable {
    public let accountID: String
    public let containerID: String
    public let provider: any MediaProvider
    public let kind: MediaItemKind?

    public init(
        accountID: String,
        containerID: String,
        provider: any MediaProvider,
        kind: MediaItemKind? = nil
    ) {
        self.accountID = accountID
        self.containerID = containerID
        self.provider = provider
        self.kind = kind
    }

    var sourceKey: String { "\(accountID)\u{1F}\(containerID)" }
}

public final class AggregatedLibraryProvider: MediaLibraryQueryProviding, LibraryQueryFailureRecovering, CapabilityReporting, @unchecked Sendable {
    public let kind: ProviderKind
    public let session: UserSession
    public let trackerWatchHistory: TrackerWatchHistory?

    package let sources: [AggregatedLibrarySource]
    let inventoryCounts = InventoryCounts()
    let queryRecovery = QueryRecovery()
    let inventoryServerInfo: [String: SourceServerInfo]
    let inventoryIdentitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    private let cache: Cache
    private let collectionCache: Cache
    private let videoPlaylistCache = VideoPlaylistSnapshotCache()

    public var capabilities: ProviderCapability {
        var result: ProviderCapability = []
        if sources.allSatisfy({
            ($0.provider as? any CapabilityReporting)?.capabilities.contains(.libraryCollections) == true
        }) { result.insert(.libraryCollections) }
        if sources.contains(where: {
            ($0.provider as? any CapabilityReporting)?.capabilities.contains(.videoPlaylists) == true
        }) { result.insert(.videoPlaylists) }
        return result
    }

    private enum BrowseContent: Equatable, Sendable {
        case titles
        case collections
    }

    actor QueryRecovery {
        private var excluded: Set<String> = []
        func sources() -> Set<String> { excluded }
        func reset() { excluded = [] }
        func exclude(_ failed: Set<String>, from all: Set<String>) -> Bool {
            let next = excluded.union(failed.intersection(all))
            guard next != excluded, next != all else { return false }
            excluded = next
            return true
        }
    }

    public func resetLibraryQueryRecovery() async {
        await queryRecovery.reset()
    }

    public func recoverLibraryQuery(after failure: LibrarySourceFailure) async -> Bool {
        guard (failure.underlyingError as? AppError) == .serverUnreachable else { return false }
        let recovered = await queryRecovery.exclude(failure.sourceKeys, from: Set(sources.map(\.sourceKey)))
        if recovered {
            PlozzLog.app.error("Aggregation: rebuilding unpublished query without unavailable sources")
        }
        return recovered
    }

    func attributedFailure(_ error: Error, sources failed: [AggregatedLibrarySource]) -> Error {
        guard !(error is CancellationError), (error as? AppError) != .cancelled else { return error }
        var seen: Set<String> = []
        let servers = failed.map(\.provider.session.server).filter {
            seen.insert("\($0.provider.rawValue):\($0.identityKey)").inserted
        }
        return LibrarySourceFailure(
            underlyingError: LibrarySourceFailure.underlying(error),
            servers: servers, sourceKeys: Set(failed.map(\.sourceKey)))
    }

    private static let silentAttemptsBeforeSkipping = 2

    private actor Cache {
        private var watchRevision: UInt64?
        var offsets: [String: Int] = [:]
        var totals: [String: Int] = [:]
        var exhausted: Set<String> = []
        private var consecutiveSilentFills: [String: Int] = [:]
        private var silenceStartedAt: [String: Date] = [:]

        private static let silentFillsBeforeDeparted = 3

        /// A single scroll can trigger several immediate prefetch failures, so a failure
        /// count alone cannot establish that a source has departed.
        private let departureGrace: TimeInterval

        private var merger: IncrementalMediaItemMerger

        private var fillInProgress = false
        private var fillWaiters: [CheckedContinuation<Void, Never>] = []

        private let makeMerger: () -> IncrementalMediaItemMerger

        init(
            serverInfo: [String: SourceServerInfo],
            identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
            identityRevision: @escaping @Sendable () -> Int,
            departureGrace: TimeInterval
        ) {
            self.departureGrace = departureGrace
            let make = {
                IncrementalMediaItemMerger(
                    serverInfo: { serverInfo[$0] },
                    identitySources: identitySources,
                    identityRevision: identityRevision
                )
            }
            self.makeMerger = make
            self.merger = make()
        }

        private var activeSort: CoreModels.SortDescriptor?
        private var activeFilters: LibraryFilters = .all
        private var activeCollectionPresentation: LibraryCollectionPresentation = .individualItems

        func initialize(with sourceIDs: [String]) {
            guard offsets.isEmpty else { return }
            for id in sourceIDs { offsets[id] = 0 }
        }

        func hasSuccessfulSource() -> Bool { !totals.isEmpty }

        func prepare(for sort: CoreModels.SortDescriptor, sourceIDs: [String], force: Bool = false,
                     filters: LibraryFilters = .all,
                     collectionPresentation: LibraryCollectionPresentation = .individualItems, watchRevision: UInt64? = nil) {
            guard force || activeSort != sort || activeFilters != filters
                || activeCollectionPresentation != collectionPresentation || self.watchRevision != watchRevision else { return }
            self.watchRevision = watchRevision
            activeSort = sort
            activeFilters = filters
            activeCollectionPresentation = collectionPresentation
            offsets = Dictionary(uniqueKeysWithValues: sourceIDs.map { ($0, 0) })
            totals.removeAll()
            exhausted.removeAll()
            consecutiveSilentFills.removeAll()
            silenceStartedAt.removeAll()
            pending.removeAll()
            merger = makeMerger()
        }

        func offset(for sourceKey: String) -> Int { offsets[sourceKey] ?? 0 }
        func setOffset(_ offset: Int, for sourceKey: String) { offsets[sourceKey] = offset }
        func setTotal(_ total: Int, for sourceKey: String) { totals[sourceKey] = total }
        func markExhausted(_ sourceKey: String) { exhausted.insert(sourceKey) }

        func recordFillOutcome(answered: Set<String>, silent: Set<String>, now: Date = Date()) {
            for key in answered {
                consecutiveSilentFills[key] = 0
                silenceStartedAt[key] = nil
            }
            for key in silent where !exhausted.contains(key) {
                consecutiveSilentFills[key, default: 0] += 1
                if silenceStartedAt[key] == nil { silenceStartedAt[key] = now }
            }
        }
        func isExhausted(_ sourceKey: String) -> Bool { exhausted.contains(sourceKey) }
        func mergedCount() -> Int { merger.count }
        func mergedSlice(from start: Int, limit: Int) -> [MediaItem] {
            merger.slice(from: start, limit: limit)
        }

        func bufferedLetterPosition(_ letter: String, page: PageRequest) -> Int? {
            guard activeSort == page.sort, activeFilters == page.filters,
                  activeCollectionPresentation == page.collectionPresentation else { return nil }
            return merger.mergedItems().firstIndex { MediaItemSortOrder.alphabetBucket(for: $0) == letter }
        }

        // MARK: Ordered k-way merge

        private var pending: [String: [MediaItem]] = [:]

        func enqueue(_ items: [MediaItem], for sourceKey: String) {
            guard !items.isEmpty else { return }
            pending[sourceKey, default: []].append(contentsOf: items)
        }

        func sourcesNeedingFetch(_ sourceKeys: [String]) -> [String] {
            sourceKeys.filter { (pending[$0]?.isEmpty ?? true) && !exhausted.contains($0) }
        }

        func drainOrdered(
            sourceKeys: [String],
            sort: CoreModels.SortDescriptor,
            stalled: Set<String> = []
        ) -> [MediaItem] {
            guard MediaItemSortOrder.supportsLocalOrdering(sort.field) else {
                return drainInterleaved(sourceKeys: sourceKeys)
            }
            var emitted: [MediaItem] = []
            while true {
                var bestKey: String?
                var best: MediaItem?
                for key in sourceKeys {
                    guard let queue = pending[key], let head = queue.first else {
                        if !exhausted.contains(key), !stalled.contains(key) { return emitted }
                        continue
                    }
                    if best == nil || MediaItemSortOrder.isOrderedBefore(head, best!, sort: sort, identityTieBreak: false) {
                        best = head
                        bestKey = key
                    }
                }
                guard let bestKey, best != nil else { return emitted }
                emitted.append(pending[bestKey]!.removeFirst())
            }
        }

        private func drainInterleaved(sourceKeys: [String]) -> [MediaItem] {
            var emitted: [MediaItem] = []
            var exhaustedThisPass = false
            while !exhaustedThisPass {
                exhaustedThisPass = true
                for key in sourceKeys where !(pending[key]?.isEmpty ?? true) {
                    emitted.append(pending[key]!.removeFirst())
                    exhaustedThisPass = false
                }
            }
            return emitted
        }

        func hasPending(_ sourceKeys: [String]) -> Bool {
            sourceKeys.contains { !(pending[$0]?.isEmpty ?? true) }
        }

        func appendMergedBatch(_ items: [MediaItem]) {
            merger.append(items)
        }

        /// Shrinking the reported total discards loaded grid slots and can remove the
        /// focused tvOS cell. A stall within one fill is not enough to shrink it.
        func totalUpperBound() -> Int {
            totals.reduce(0) { running, entry in
                let (key, total) = entry
                guard hasDeparted(key) else { return running + total }
                return running + (offsets[key] ?? 0)
            }
        }

        private func hasDeparted(_ sourceKey: String, now: Date = Date()) -> Bool {
            guard !exhausted.contains(sourceKey),
                  (consecutiveSilentFills[sourceKey] ?? 0) >= Self.silentFillsBeforeDeparted,
                  let since = silenceStartedAt[sourceKey]
            else { return false }
            return now.timeIntervalSince(since) >= departureGrace
        }

        func allSettled(sourceIDs: [String]) -> Bool {
            sourceIDs.allSatisfy { exhausted.contains($0) || hasDeparted($0) }
        }

        func allExhausted(sourceIDs: [String]) -> Bool {
            sourceIDs.allSatisfy { exhausted.contains($0) }
        }

        /// Actor isolation permits another fill during the fetch. Serialize offset reads
        /// through advancement or concurrent fills can skip a page.
        func acquireFill() async {
            while fillInProgress {
                await withCheckedContinuation { fillWaiters.append($0) }
            }
            fillInProgress = true
        }

        func releaseFill() {
            fillInProgress = false
            if !fillWaiters.isEmpty {
                fillWaiters.removeFirst().resume()
            }
        }
    }

    public static let defaultDepartureGrace: TimeInterval = 15

    public init(
        sources: [AggregatedLibrarySource],
        serverInfo: [String: SourceServerInfo] = [:],
        departureGrace: TimeInterval = AggregatedLibraryProvider.defaultDepartureGrace,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        identityRevision: @escaping @Sendable () -> Int = { 0 }
    ) {
        precondition(!sources.isEmpty, "AggregatedLibraryProvider requires at least one source")
        self.sources = sources
        self.trackerWatchHistory = sources.lazy.compactMap(\.provider.trackerWatchHistory).first
        self.inventoryServerInfo = serverInfo
        self.inventoryIdentitySources = identitySources
        self.cache = Cache(
            serverInfo: serverInfo,
            identitySources: identitySources,
            identityRevision: identityRevision,
            departureGrace: departureGrace
        )
        self.collectionCache = Cache(
            serverInfo: serverInfo,
            identitySources: { _ in [] },
            identityRevision: { 0 },
            departureGrace: departureGrace
        )
        self.kind = sources[0].provider.kind
        self.session = sources[0].provider.session
    }

    public func libraries() async throws -> [MediaLibrary] { [] }
    public func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    public func latest(limit: Int) async throws -> [MediaItem] { [] }
    public func search(query: String, limit: Int) async throws -> [MediaItem] { [] }

    public func contains(_ item: MediaItem, inLibrary _: String) -> Bool {
        sources.contains { source in
            (item.sourceAccountID == source.accountID && item.libraryID == source.containerID)
                || item.sources.contains {
                    $0.accountID == source.accountID && $0.libraryID == source.containerID
                }
        }
    }

    public func continueWatching(limit: Int, inLibraries _: [String]?) async throws -> [MediaItem] {
        guard limit > 0 else { return [] }
        let results = await withTaskGroup(of: (Int, Result<[MediaItem], Error>).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do {
                        let items = try await source.provider.viewerContinueWatching(
                            accountID: source.accountID, limit: limit, inLibraries: [source.containerID], separateNextUp: false
                        )
                        return (index, .success(items.filter { $0.libraryID == source.containerID }.map {
                            $0.taggingSource(source.accountID)
                        }))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var bySource: [Int: [MediaItem]] = [:]
            var firstError: Error?
            for await (index, result) in group {
                switch result {
                case .success(let items): bySource[index] = items
                case .failure(let error):
                    firstError = firstError ?? error
                    PlozzLog.app.error("Continue Watching failed for library source \(self.sources[index].accountID): \(String(describing: error))")
                }
            }
            return (bySource, firstError)
        }
        if results.0.isEmpty, let error = results.1 {
            throw attributedFailure(error, sources: sources)
        }
        let merged = MediaItemMerger.merge(
            sources.indices.flatMap { results.0[$0] ?? [] },
            serverInfo: { inventoryServerInfo[$0] }
        )
        return Array(HomeAggregator.sortedByRecency(merged).prefix(limit))
    }

    public func libraryHubs(libraryID _: String, kind: MediaItemKind, limit: Int) async throws -> [LibrarySection] {
        let results = await withTaskGroup(of: (Int, Result<[LibrarySection], Error>).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do {
                        let sections = try await source.provider.libraryHubs(
                            libraryID: source.containerID, kind: source.kind ?? kind, limit: limit
                        )
                        return (index, .success(sections.map { section in
                            LibrarySection(
                                id: "\(source.sourceKey):\(section.id)",
                                title: "\(section.title) · \(source.provider.session.server.name)",
                                localizedTitle: section.localizedTitle,
                                localizedTitleSuffix: (section.localizedTitleSuffix ?? "")
                                    + " · \(source.provider.session.server.name)",
                                style: section.style,
                                items: section.items.map {
                                    $0.taggingSource(source.accountID).taggingLibrary(source.containerID)
                                }
                            )
                        }))
                    } catch {
                        return (index, .failure(error))
                    }
                }
            }
            var result: [Int: [LibrarySection]] = [:]
            var firstError: Error?
            for await (index, outcome) in group {
                switch outcome {
                case .success(let sections): result[index] = sections
                case .failure(let error):
                    firstError = firstError ?? error
                    PlozzLog.app.error("Recommendation hubs failed for library source \(self.sources[index].accountID): \(String(describing: error))")
                }
            }
            return (result, firstError)
        }
        if results.0.isEmpty, let error = results.1 {
            throw attributedFailure(error, sources: sources)
        }
        return sources.indices.flatMap { results.0[$0] ?? [] }
    }

    /// Plex rating keys can name different titles on different servers. Route user actions
    /// through the item's sourceAccountID, never this bare-ID lookup.
    public func item(id: String) async throws -> MediaItem {
        for source in sources {
            if let item = try? await source.provider.item(id: id) {
                return item.taggingSource(source.accountID)
            }
        }
        throw AppError.notFound
    }

    public func children(of itemID: String) async throws -> [MediaItem] {
        for source in sources {
            if let children = try? await source.provider.children(of: itemID), !children.isEmpty {
                return children.map { $0.taggingSource(source.accountID) }
            }
        }
        return []
    }

    public func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        if let projected = try await projectedLibraryPage(in: containerID, kind: kind, page: page) { return projected }
        return try await loadPage(kind: kind, page: page, content: .titles, cache: cache)
    }

    public func letterIndex(in containerID: String, kind: MediaItemKind,
                            sort: CoreModels.SortDescriptor) async throws -> [LibraryLetterIndexEntry] {
        guard sort.field == .name, kind != .collection,
              sources.contains(where: { $0.provider.kind != .mediaShare }) else { return [] }
        return LibraryLetterIndex.deferredEntries(direction: sort.direction)
    }

    public func letterPosition(in containerID: String, kind: MediaItemKind, letter: String,
                               sort: CoreModels.SortDescriptor) async throws -> Int? {
        try await libraryQueryLetterPosition(
            in: containerID, kind: kind, letter: letter, page: .init(sort: sort)
        )
    }

    public func libraryQueryLetterPosition(
        in containerID: String, kind: MediaItemKind, letter: String, page: PageRequest
    ) async throws -> Int? {
        guard page.sort.field == .name, LibraryLetterIndex.railLetters.contains(letter) else {
            throw AppError.invalidResponse
        }
        try Task.checkCancellation()
        if let position = await cache.bufferedLetterPosition(letter, page: page) {
            try Task.checkCancellation()
            return position
        }
        return try await LibraryLetterIndex.findPosition(
            fetch: { [self] offset, limit in
                try await loadPage(kind: kind, page: .init(
                    startIndex: offset, limit: limit, sort: page.sort, filters: page.filters,
                    collectionPresentation: page.collectionPresentation),
                                   content: .titles, cache: cache, requiresAllSources: true)
            },
            matches: { MediaItemSortOrder.alphabetBucket(for: $0) == letter }
        )
    }

    public func collections(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        guard capabilities.contains(.libraryCollections) else { throw AppError.notFound }
        guard page.startIndex >= 0, page.limit > 0 else { throw AppError.invalidResponse }
        return try await loadPage(kind: .collection, page: page, content: .collections, cache: collectionCache)
    }

    public func videoPlaylists(in libraryID: String, page: PageRequest) async throws -> MediaPage {
        guard page.startIndex >= 0, page.limit > 0, capabilities.contains(.videoPlaylists) else {
            throw AppError.invalidResponse
        }
        let key = "\(libraryID)#\(page.sort.direction.rawValue)"
        let snapshot = try await videoPlaylistCache.snapshot(
            key: key, refresh: page.startIndex == 0
        ) {
            let eligible = self.sources.filter {
                ($0.provider as? any CapabilityReporting)?.capabilities.contains(.videoPlaylists) == true
            }
            let grouped = try await withThrowingTaskGroup(of: (Int, [MediaItem]).self) { group in
                for (index, source) in eligible.enumerated() {
                    group.addTask {
                        do {
                            var start = 0
                            var items: [MediaItem] = []
                            while true {
                                try Task.checkCancellation()
                                let page = try await source.provider.videoPlaylists(
                                    in: source.containerID,
                                    page: PageRequest(startIndex: start, limit: 100, sort: page.sort)
                                )
                                guard page.startIndex == start,
                                      !page.items.isEmpty || start >= page.totalCount else {
                                    throw AppError.invalidResponse
                                }
                                items += page.items.map { $0.taggingSource(source.accountID) }
                                start += page.items.count
                                if start >= page.totalCount { break }
                            }
                            return (index, items)
                        } catch {
                            try Self.checkQueryCancellation(error)
                            throw self.attributedFailure(error, sources: [source])
                        }
                    }
                }
                var results: [(Int, [MediaItem])] = []
                for try await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }
            }
            var seen = Set<String>()
            return grouped.flatMap(\.1).filter {
                seen.insert("\($0.sourceAccountID ?? "")#\($0.id)").inserted
            }.sorted {
                let comparison = $0.title.localizedStandardCompare($1.title)
                return page.sort.direction == .ascending
                    ? comparison == .orderedAscending : comparison == .orderedDescending
            }
        }
        return MediaPage(
            items: Array(snapshot.dropFirst(page.startIndex).prefix(page.limit)),
            startIndex: page.startIndex, totalCount: snapshot.count
        )
    }

    private func loadPage(
        kind: MediaItemKind, page: PageRequest, content: BrowseContent, cache: Cache,
        requiresAllSources: Bool = false
    ) async throws -> MediaPage {
        let sourceIDs = sources.map(\.sourceKey)
        await cache.initialize(with: sourceIDs)

        let targetCount = page.startIndex + page.limit
        let t0 = Date()
        var fetchMs = 0
        var mergeMs = 0

        await cache.acquireFill()
        defer { Task { [cache] in await cache.releaseFill() } }
        try Task.checkCancellation()
        await cache.prepare(
            for: page.sort, sourceIDs: sourceIDs,
            force: content == .collections && page.startIndex == 0, filters: page.filters,
            collectionPresentation: page.collectionPresentation, watchRevision: await projectedWatchRevision
        )
        var stalled: Set<String> = []
        var silentAttempts: [String: Int] = [:]
        var answeredThisFill: Set<String> = []
        var askedThisFill: Set<String> = []
        while await cache.mergedCount() < targetCount {
            try Task.checkCancellation()
            let allExhausted = await cache.allExhausted(sourceIDs: sourceIDs)
            let hasPending = await cache.hasPending(sourceIDs)
            if allExhausted, !hasPending { break }

            let hungry = await cache.sourcesNeedingFetch(sourceIDs)
            var progressed = false
            if !hungry.isEmpty {
                let tf = Date()
                let produced = try await fetchNextBatch(
                    into: hungry,
                    kind: kind,
                    sort: page.sort,
                    filters: page.filters,
                    collectionPresentation: page.collectionPresentation,
                    limit: page.limit,
                    content: content,
                    cache: cache,
                    requiresAllSources: requiresAllSources
                )
                fetchMs += Int(Date().timeIntervalSince(tf) * 1000)
                progressed = !produced.isEmpty
                askedThisFill.formUnion(hungry)
                answeredThisFill.formUnion(produced)
                for key in produced { silentAttempts[key] = 0 }
                for key in hungry where !produced.contains(key) {
                    silentAttempts[key, default: 0] += 1
                }
                stalled = Set(
                    silentAttempts
                        .filter { $0.value >= Self.silentAttemptsBeforeSkipping }
                        .keys
                )
            }

            let tm = Date()
            let ready = await cache.drainOrdered(
                sourceKeys: sourceIDs,
                sort: page.sort,
                stalled: stalled
            )
            if !ready.isEmpty {
                await cache.appendMergedBatch(ready)
                progressed = true
            }
            mergeMs += Int(Date().timeIntervalSince(tm) * 1000)
            let retryable = hungry.contains {
                (silentAttempts[$0] ?? 0) < Self.silentAttemptsBeforeSkipping
            }
            if !progressed, !retryable { break }
        }
        await cache.recordFillOutcome(
            answered: answeredThisFill,
            silent: askedThisFill.subtracting(answeredThisFill)
        )

        let mergedCount = await cache.mergedCount()
        let pageItems = await cache.mergedSlice(from: page.startIndex, limit: page.limit)
        let allSettled = await cache.allSettled(sourceIDs: sourceIDs)
        let upperBound = await cache.totalUpperBound()
        // The grid marks even short pages loaded. Padding the total for an unreachable
        // source leaves empty cells that cannot retry.
        let totalCount = allSettled ? mergedCount : max(mergedCount, upperBound)

        if ProcessInfo.processInfo.environment["PLZXPAGE"] == "1" {
            let totalMs = Int(Date().timeIntervalSince(t0) * 1000)
            HandoffDiagnostics.emit("PAGE start=\(page.startIndex) limit=\(page.limit) total=\(totalMs)ms fetch=\(fetchMs)ms merge=\(mergeMs)ms mergedCount=\(mergedCount) sources=\(sourceIDs.count)")
        }

        let items = trackerWatchHistory?.enabled == true ? pageItems.map(projectingWatchHistory) : pageItems
        return MediaPage(items: items, startIndex: page.startIndex, totalCount: totalCount)
    }

    public func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    public func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    public func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }

    private func fetchNextBatch(
        into sourceKeys: [String],
        kind: MediaItemKind,
        sort: CoreModels.SortDescriptor,
        filters: LibraryFilters,
        collectionPresentation: LibraryCollectionPresentation,
        limit: Int,
        content: BrowseContent,
        cache: Cache,
        requiresAllSources: Bool
    ) async throws -> Set<String> {
        let chunkSize = max(20, limit)
        let wanted = Set(sourceKeys)
        let targets = sources.filter { wanted.contains($0.sourceKey) }
        guard !targets.isEmpty else { return [] }

        typealias BatchResult = (sourceKey: String, source: AggregatedLibrarySource, page: MediaPage?, error: AppError?)
        let results: [BatchResult] = await withTaskGroup(of: BatchResult.self) { group in
            for source in targets {
                group.addTask {
                    if await cache.isExhausted(source.sourceKey) {
                        return (source.sourceKey, source, nil, nil)
                    }
                    let offset = await cache.offset(for: source.sourceKey)
                    let request = PageRequest(
                        startIndex: offset, limit: chunkSize, sort: sort, filters: filters,
                        collectionPresentation: collectionPresentation
                    )
                    do {
                        let page: MediaPage
                        if content == .collections {
                            page = try await source.provider.collections(in: source.containerID, page: request)
                            guard page.startIndex == offset, page.totalCount >= 0,
                                  !page.items.isEmpty || offset >= page.totalCount else {
                                throw AppError.invalidResponse
                            }
                        } else {
                            page = try await source.provider.items(
                                in: source.containerID,
                                kind: source.kind ?? kind,
                                page: request
                            )
                        }
                        return (source.sourceKey, source, page, nil)
                    } catch is CancellationError {
                        return (source.sourceKey, source, nil, .cancelled)
                    } catch let error as AppError {
                        return (source.sourceKey, source, nil, error)
                    } catch {
                        return (source.sourceKey, source, nil, .unknown(""))
                    }
                }
            }

            var collected: [BatchResult] = []
            for await result in group { collected.append(result) }
            return collected
        }

        try Task.checkCancellation()
        if results.contains(where: { $0.error == .cancelled }) { throw CancellationError() }
        if content == .collections || requiresAllSources, let error = results.compactMap(\.error).first {
            let failed = Set(results.filter { $0.error != nil }.map(\.sourceKey))
            throw attributedFailure(error, sources: targets.filter { failed.contains($0.sourceKey) })
        }
        if results.allSatisfy({ $0.page == nil }),
           !(await cache.hasSuccessfulSource()),
           let error = results.compactMap(\.error).first {
            throw attributedFailure(error, sources: targets)
        }
        var produced: Set<String> = []
        for result in results {
            guard let page = result.page else {
                if result.error != nil {
                    PlozzLog.app.error("Aggregation: page unavailable for account \(result.source.accountID)")
                }
                continue
            }

            let currentOffset = await cache.offset(for: result.sourceKey)
            let nextOffset = currentOffset + page.items.count
            await cache.setOffset(nextOffset, for: result.sourceKey)
            await cache.setTotal(page.totalCount, for: result.sourceKey)
            if page.items.isEmpty || (page.totalCount > 0 && nextOffset >= page.totalCount) {
                await cache.markExhausted(result.sourceKey)
            }
            guard !page.items.isEmpty else { continue }
            produced.insert(result.sourceKey)
            await cache.enqueue(
                page.items.map { $0.taggingSource(result.source.accountID).taggingLibrary($0.libraryID ?? result.source.containerID) },
                for: result.sourceKey
            )
        }

        return produced
    }
}
