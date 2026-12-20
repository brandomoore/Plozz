import Foundation

/// One cursor per source keeps round-robin ordering stable across unequal server
/// page sizes. A page never scans an entire library to fill a sparse preview.
public actor HomeContentPager {
    public typealias Loader = @Sendable (HomeContentSource, Int, Int) async throws -> HomeRowPage

    public struct Snapshot: Sendable {
        public let items: [MediaItem]
        public let hasMore: Bool
        public let failures: [HomeContentSource.ID: AppError]
        public let groups: [HomeContentSource: [MediaItem]]
        public let continuingSources: Set<HomeContentSource.ID>
    }

    private struct Cursor: Sendable {
        private struct CatalogKey: Hashable, Sendable {
            let kind: MediaItemKind
            let identity: MediaIdentity
        }

        var offset: Int? = 0
        var buffer: [MediaItem] = []
        var position = 0
        var seen = Set<String>()
        private var catalogKeys = Set<CatalogKey>()
        var emitted: [MediaItem] = []
        var refreshedSnapshot = false

        mutating func fresh(_ items: [MediaItem], for source: HomeContentSource) -> [MediaItem] {
            items.filter { item in
                let first = seen.insert(item.stablePresentationID).inserted
                guard source.isMDBList else { return first }
                // Different pages can identify the same work by different
                // primary IDs. Keep the first entry and remember its aliases.
                let keys = MediaItemIdentity.identities(for: item).compactMap { id -> CatalogKey? in
                    guard case .external = id else { return nil }
                    return CatalogKey(kind: item.kind, identity: id)
                }
                let fresh = catalogKeys.isDisjoint(with: keys)
                catalogKeys.formUnion(keys)
                return first && fresh
            }
        }
    }

    public nonisolated let sources: [HomeContentSource]
    private let loader: Loader
    private let serverInfo: [String: SourceServerInfo]
    private let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    package nonisolated let filtersInventory: Bool
    private var cursors: [Cursor]
    private var items: [MediaItem] = []
    private var turn = 0
    private let gate = ConcurrencyLimiter(limit: 1)

    public init(
        sources: [HomeContentSource], serverInfo: [String: SourceServerInfo] = [:],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        filtersInventory: Bool = false,
        loader: @escaping Loader
    ) {
        self.sources = HomeContentSource.normalized(sources)
        self.cursors = self.sources.map { _ in Cursor() }
        self.serverInfo = serverInfo
        self.identitySources = { $0.discoverySources.contains(.mdbList) ? [] : identitySources($0) }
        self.filtersInventory = filtersInventory
        self.loader = loader
    }

    public nonisolated func loadNext(limit: Int) async throws -> Snapshot {
        try await loadNext(limit: limit, from: nil)
    }

    /// Advance only the selected feeds, leaving other offsets and buffered cards
    /// untouched. The snapshot is cumulative; failures belong to this attempt.
    package nonisolated func loadNext(
        limit: Int, from sourceIDs: Set<HomeContentSource.ID>?, refreshing snapshots: Set<HomeGlobalRow> = []
    ) async throws -> Snapshot {
        try await gate.runUnlessCancelled { try await self.advance(limit: limit, from: sourceIDs, refreshing: snapshots) }
    }

    public nonisolated static func interleave<T>(_ groups: [[T]]) -> [T] {
        var result: [T] = []
        result.reserveCapacity(groups.reduce(0) { $0 + $1.count })
        for offset in 0..<(groups.map(\.count).max() ?? 0) {
            for group in groups where offset < group.count { result.append(group[offset]) }
        }
        return result
    }

    /// Alternate ordering and filters require complete membership. Never return
    /// a sorted prefix or silently accept a failed source as a complete result.
    public nonisolated func load(
        limit: Int, query: HomeContentQuery, watchlistDates: Bool = false
    ) async throws -> Snapshot {
        guard limit > 0, limit <= PageRequest.defaultLimit else { throw AppError.invalidResponse }
        if query.isDefault { return try await loadNext(limit: limit) }
        let result = try await loadAll()
        try Task.checkCancellation()
        return Snapshot(
            items: try query.applying(
                to: result.items, watchlistDates: watchlistDates, checkCancellation: Task.checkCancellation
            ),
            hasMore: false, failures: result.failures,
            groups: result.groups, continuingSources: result.continuingSources
        )
    }

    public nonisolated func loadAll() async throws -> Snapshot {
        try await gate.runUnlessCancelled { try await self.complete() }
    }

    // A cursor and its cached page belong to one page size. Keep previews,
    // Browse and full traversals on the same chain, even for sparse results.
    private nonisolated static func requestSize(for source: HomeContentSource, batchSize: Int) -> Int {
        source.isMDBList ? 20 : batchSize
    }

    private func complete() async throws -> Snapshot {
        if cursors.allSatisfy({ $0.offset == nil && $0.position == $0.buffer.count }) {
            try Task.checkCancellation()
            return Snapshot(
                items: items, hasMore: false, failures: [:],
                groups: Dictionary(uniqueKeysWithValues: sources.indices.map { (sources[$0], cursors[$0].emitted) }),
                continuingSources: []
            )
        }
        let sources = sources
        let loader = loader
        let current = cursors
        let concurrency = 3
        let requests = ConcurrencyLimiter(limit: concurrency)
        let completed = try await withThrowingTaskGroup(of: (Int, Cursor).self) { group in
            let fetch: @Sendable (Int) async throws -> (Int, Cursor) = { index in
                var cursor = current[index]
                cursor.emitted += cursor.buffer.dropFirst(cursor.position)
                cursor.buffer = []
                cursor.position = 0
                let pageLimit = Self.requestSize(for: sources[index], batchSize: sources[index].inventoryPageLimit)
                var parallelPages = pageLimit > PageRequest.defaultLimit
                var stride: Int?
                var totalCountHint: Int?
                var terminalOffsetHint: Int?
                while let start = cursor.offset {
                    try Task.checkCancellation()
                    let initialLimit: Int
                    if start == 0, case .library = sources[index].feed {
                        initialLimit = 1
                    } else {
                        initialLimit = pageLimit
                    }
                    typealias PageResult = Result<HomeRowPage, any Error>
                    try await withThrowingTaskGroup(of: (Int, Int, PageResult).self) { pages in
                        var pending = Set<Int>()
                        var buffered: [Int: (Int, PageResult)] = [:]
                        var replan = false
                        var nextStart: Int? = start
                        repeat {
                            if !replan, let nextStart {
                                var offset = nextStart
                                for slot in 0..<(concurrency * 2) {
                                    if slot > 0 {
                                        guard parallelPages, let stride,
                                              offset <= Int.max - stride else { break }
                                        offset += stride
                                        guard let totalCountHint, offset < totalCountHint else { break }
                                        if let terminalOffsetHint, offset >= terminalOffsetHint { break }
                                    }
                                    guard pending.count < concurrency,
                                          pending.count + buffered.count < concurrency * 2 else { break }
                                    if pending.contains(offset) || buffered[offset] != nil { continue }
                                    let requestedOffset = offset
                                    let limit = offset == start ? initialLimit : pageLimit
                                    pending.insert(offset)
                                    pages.addTask {
                                        do {
                                            let page = try await requests.runUnlessCancelled {
                                                try await loader(sources[index], requestedOffset, limit)
                                            }
                                            return (requestedOffset, limit, .success(page))
                                        } catch {
                                            if error is CancellationError { throw error }
                                            if let failure = error as? AppError, failure.interruptsAccountReads || failure.deniesLibraryAccess {
                                                throw failure
                                            }
                                            return (requestedOffset, limit, .failure(error))
                                        }
                                    }
                                }
                            }
                            guard let (offset, limit, result) = try await pages.next() else { break }
                            try Task.checkCancellation()
                            pending.remove(offset)
                            if replan { continue }
                            if case let .success(page) = result, page.nextOffset == nil {
                                terminalOffsetHint = min(terminalOffsetHint ?? offset, offset)
                            }
                            buffered[offset] = (limit, result)
                            while let expected = cursor.offset,
                                  let (limit, result) = buffered.removeValue(forKey: expected) {
                                let page = try result.get()
                                guard page.nextOffset.map({ $0 > expected }) ?? true,
                                      page.items.count <= limit else { throw AppError.invalidResponse }
                                let fresh = cursor.fresh(page.items, for: sources[index])
                                guard page.items.isEmpty || !fresh.isEmpty || page.nextOffset == nil
                                        || sources[index].isMDBList else {
                                    throw AppError.invalidResponse
                                }
                                cursor.emitted += fresh
                                cursor.offset = page.nextOffset
                                let actualStride = page.nextOffset.map { $0 - expected }
                                // A capped/changed page invalidates speculative offsets.
                                // Drain that bounded window, then resume at the actual continuation.
                                if let stride, actualStride != stride {
                                    replan = true
                                    buffered.removeAll()
                                }
                                stride = limit < pageLimit && expected == 0 ? pageLimit : actualStride
                                totalCountHint = page.totalCountHint
                                parallelPages = pageLimit > PageRequest.defaultLimit || page.allowsParallelShelfPages
                                if replan { break }
                            }
                            nextStart = cursor.offset
                        } while !pending.isEmpty || (!replan && nextStart != nil)
                    }
                }
                try Task.checkCancellation()
                return (index, cursor)
            }
            var queued = 0
            for index in sources.indices.prefix(concurrency) {
                group.addTask { try await fetch(index) }
                queued += 1
            }
            var next = current
            while let (index, cursor) = try await group.next() {
                next[index] = cursor
                if queued < sources.count {
                    let index = queued
                    group.addTask { try await fetch(index) }
                    queued += 1
                }
            }
            return next
        }
        try Task.checkCancellation()
        let interleaved = Self.interleave(completed.map(\.emitted))
        let merged = sources.count == 1 ? interleaved
            : MediaItemMerger.merge(interleaved, serverInfo: { serverInfo[$0] }, identitySources: identitySources)
        try Task.checkCancellation()
        cursors = completed
        items = merged
        return Snapshot(
            items: merged, hasMore: false, failures: [:],
            groups: Dictionary(uniqueKeysWithValues: sources.indices.map { (sources[$0], completed[$0].emitted) }),
            continuingSources: []
        )
    }

    private func advance(
        limit: Int, from sourceIDs: Set<HomeContentSource.ID>?, refreshing snapshots: Set<HomeGlobalRow>
    ) async throws -> Snapshot {
        guard limit > 0, limit <= PageRequest.defaultLimit else { throw AppError.invalidResponse }
        try Task.checkCancellation()
        var next = cursors
        var nextTurn = turn
        var consumedTotal = 0
        var failures: [HomeContentSource.ID: AppError] = [:]
        var recoveredSources: [String: [MediaSourceRef]] = [:]
        var scanned = 0
        var merged = items
        let included = sources.map { sourceIDs?.contains($0.id) ?? true }
        let selected = sources.indices.filter { included[$0] }
        // Refreshed snapshots can insert new cards before the previous end.
        // Retain seen IDs, pending cards and the committed prefix while rescanning.
        if !snapshots.isEmpty {
            for index in selected where sources[index].home.map(snapshots.contains) == true {
                next[index].offset = 0
                next[index].refreshedSnapshot = true
            }
        }
        // A single combined feed can now have a different primary owner for
        // an existing title, so its account-local presentation ID isn't enough.
        let mergeSources = sources.count > 1 || next.first?.refreshedSnapshot == true
        let target = items.count + limit
        let scanBudget = limit * max(4, selected.count) + (selected.count > 1 ? 20 * selected.count : 0)
        while merged.count < target, !selected.isEmpty {
            try Task.checkCancellation()
            let remaining = target - merged.count
            let uniqueAdded = max(1, merged.count - items.count)
            let overlap = max(1, (consumedTotal + uniqueAdded - 1) / uniqueAdded)
            let initialBatch = (limit + selected.count - 1) / selected.count
            let batchSize = selected.count == 1 ? min(20, remaining)
                : min(20, max(initialBatch, (remaining * overlap + selected.count - 1) / selected.count))
            let needed = selected.filter {
                next[$0].position == next[$0].buffer.count
                    && next[$0].offset != nil && failures[sources[$0].id] == nil
            }
            if !needed.isEmpty, scanned < scanBudget {
                let requests = needed.map { ($0, next[$0].offset ?? 0) }
                let sources = sources
                let loader = loader
                let filtersInventory = filtersInventory
                let fetch: @Sendable ((Int, Int)) async -> (Int, Result<HomeRowPage, AppError>) = { request in
                    do {
                        let source = sources[request.0]
                        let size = Self.requestSize(for: source, batchSize: filtersInventory ? source.inventoryPageLimit : batchSize)
                        return (request.0, .success(try await loader(source, request.1, size)))
                    } catch {
                        return (request.0, .failure(
                            error is CancellationError ? .cancelled : (error as? AppError) ?? .invalidResponse
                        ))
                    }
                }
                let results = await withTaskGroup(of: (Int, Result<HomeRowPage, AppError>).self) { group in
                    var queued = 0
                    for request in requests.prefix(3) {
                        group.addTask { await fetch(request) }
                        queued += 1
                    }
                    var results: [(Int, Result<HomeRowPage, AppError>)] = []
                    while let result = await group.next() {
                        results.append(result)
                        if Task.isCancelled { group.cancelAll() }
                        else if queued < requests.count {
                            let request = requests[queued]
                            queued += 1
                            group.addTask { await fetch(request) }
                        }
                    }
                    return results
                }
                try Task.checkCancellation()
                for (index, result) in results {
                    switch result {
                    case let .success(page):
                        let source = sources[index]
                        let size = Self.requestSize(for: source, batchSize: filtersInventory ? source.inventoryPageLimit : batchSize)
                        guard let start = next[index].offset,
                              page.nextOffset.map({ $0 > start }) ?? true,
                              page.items.count <= size
                        else { throw AppError.invalidResponse }
                        if next[index].refreshedSnapshot {
                            for item in page.items where item.hasMultipleSources && next[index].seen.contains(item.stablePresentationID) {
                                recoveredSources[item.stablePresentationID] = item.sources
                            }
                        }
                        let fresh = next[index].fresh(page.items, for: source)
                        next[index].offset = page.nextOffset
                        next[index].buffer = fresh
                        next[index].position = 0
                        // Filtered pages advance over nonmatches, which still count toward the scan budget.
                        scanned += filtersInventory || source.isMDBList ? size : max(1, page.items.count)
                    case let .failure(error):
                        if error == .cancelled { throw CancellationError() }
                        failures[sources[index].id] = error
                    }
                }
            }
            var visited = 0
            var consumed = 0
            var emitted: [MediaItem] = []
            var reachedScanBoundary = false
            while consumed < remaining, visited < sources.count {
                let index = nextTurn
                nextTurn = (nextTurn + 1) % sources.count
                visited += 1
                guard included[index] else { continue }
                if next[index].position < next[index].buffer.count {
                    let item = next[index].buffer[next[index].position]
                    emitted.append(item)
                    consumed += 1
                    visited = 0
                    next[index].emitted.append(item)
                    next[index].position += 1
                } else if !filtersInventory, next[index].offset != nil && failures[sources[index].id] == nil {
                    // This source's next item belongs before the following source.
                    nextTurn = index
                    reachedScanBoundary = scanned >= scanBudget
                    break
                }
            }
            if consumed > 0 {
                consumedTotal += consumed
                merged = !mergeSources ? merged + emitted
                    : MediaItemMerger.merge(merged + emitted, serverInfo: { serverInfo[$0] }, identitySources: identitySources)
                // Don't hold visible matches behind a full scan of another, possibly untagged, catalog.
                if filtersInventory, merged.count > items.count { break }
            }
            if reachedScanBoundary { break }
            let canContinue = selected.contains {
                next[$0].position < next[$0].buffer.count
                    || (scanned < scanBudget && next[$0].offset != nil && failures[sources[$0].id] == nil)
            }
            if !canContinue { break }
        }
        if !recoveredSources.isEmpty {
            // The same primary can now expose a second playable copy. Enrich
            // the committed card rather than consuming a second grid slot.
            merged = MediaItemMerger.merge(merged, serverInfo: { serverInfo[$0] }) { item in
                identitySources(item) + (recoveredSources[item.stablePresentationID] ?? [])
            }
        }
        try Task.checkCancellation()
        cursors = next
        turn = nextTurn
        items = merged
        return Snapshot(
            items: merged,
            hasMore: next.contains { $0.position < $0.buffer.count || $0.offset != nil },
            failures: failures,
            groups: Dictionary(uniqueKeysWithValues: sources.indices.map { (sources[$0], next[$0].emitted) }),
            continuingSources: Set(sources.indices.filter {
                next[$0].position < next[$0].buffer.count || next[$0].offset != nil
            }.map { sources[$0].id })
        )
    }
}
