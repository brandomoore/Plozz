import Foundation
import CoreModels
import CoreNetworking

/// One backend source that participates in an aggregated cross-server library
/// browse session: which account, that account's own container id for the
/// library, and the live provider to page it through.
public struct AggregatedLibrarySource: Sendable {
    public let accountID: String
    public let containerID: String
    public let provider: any MediaProvider
    /// The item kind to page this container with, when it differs from the kind
    /// the caller asks the aggregate for.
    ///
    /// A cross-server browse of ONE library leaves this `nil`: every server's copy
    /// holds the same kind, so the caller's kind is right for all of them. The
    /// combined "All Libraries" browse is the case that needs it — it pages a movie
    /// library and a TV library side by side, and asking a movie section for series
    /// cannot supply that library's movies.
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

    /// A key unique to this (account, container) pair. Two libraries on the SAME
    /// account are distinct sources, so the account id alone can't identify one in
    /// the combined browse.
    var sourceKey: String { "\(accountID)\u{1F}\(containerID)" }
}

/// A lightweight `MediaProvider` wrapper that pages several containers as one
/// grid and collapses the same title (a movie that lives on both a Plex and a
/// Jellyfin server) into one card — the Library-browse counterpart to the
/// Home-row de-duplication, sharing the exact same identity/merge core so a title
/// appears **once** wherever it is browsed (criterion 1).
///
/// Two shapes use it:
/// - **one library across several servers** — every source is the same library on
///   a different account, so they all page with the caller's kind; and
/// - **the combined "All Libraries" browse** — sources are different libraries
///   (possibly several on one account, of different kinds), so each declares its
///   own ``AggregatedLibrarySource/kind``.
///
/// Because a source is a (account, container) pair rather than an account, all
/// per-source bookkeeping is keyed by ``AggregatedLibrarySource/sourceKey``: two
/// libraries on one account must page independently.
///
/// It never walks a whole library: it pulls bounded, index-addressed pages from
/// each source concurrently (`withTaskGroup`), interleaves them, merges, and only
/// fetches further batches when the caller scrolls past what's already merged.
/// Each merged card keeps every server's source ref (via the merger) so tapping
/// it opens a detail view with a working server picker and unified watch-state.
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

    /// How many times one fill retries a silent source before emitting past it.
    ///
    /// Emitting past a source is a real (if bounded) cost: the ordered frontier has
    /// moved on, so anything that source contributes later lands at the tail rather
    /// than in its sorted place. That is the right trade against showing nothing —
    /// missing titles are worse than a late run — but it should only happen to a
    /// server that is actually down, never to one that dropped a single request.
    private static let silentAttemptsBeforeSkipping = 2

    private actor Cache {
        private var watchRevision: UInt64?
        var offsets: [String: Int] = [:]
        var totals: [String: Int] = [:]
        var exhausted: Set<String> = []
        /// Whole fills, back to back, in which a source was asked and answered
        /// nothing. Survives across calls (unlike the per-call `stalled` set) so a
        /// momentary outage can be told apart from a server that has gone.
        private var consecutiveSilentFills: [String: Int] = [:]
        /// When the current run of silence began, per source. Cleared when the
        /// source answers.
        private var silenceStartedAt: [String: Date] = [:]

        /// How many consecutive fills a source must miss before its undelivered
        /// remainder stops counting toward the grid's size.
        private static let silentFillsBeforeDeparted = 3

        /// How long that silence must ALSO have lasted.
        ///
        /// A fill count on its own is not a measure of time. One scroll gesture
        /// fans out into a burst of page requests — the browse view model prefetches
        /// up to three pages ahead — and when the network is down each of those
        /// fails instantly, so a purely count-based latch trips in milliseconds on
        /// the first fast scroll into unloaded territory. Since the total is
        /// destructive input to the grid, departure has to mean "gone for a while",
        /// which takes a clock.
        private let departureGrace: TimeInterval

        /// The stateful cross-server merge. Folding each batch in (rather than
        /// re-merging everything every page) is what keeps a deep scroll linear:
        /// only clusters an incoming batch actually touches are re-merged, so a
        /// title already on screen never pays `mergeGroup` again. Identity rules and
        /// output order are byte-for-byte the batch merger's — see
        /// ``IncrementalMediaItemMerger``.
        private var merger: IncrementalMediaItemMerger

        /// Single-flight gate for page-fills. `false` when no fill is running.
        private var fillInProgress = false
        private var fillWaiters: [CheckedContinuation<Void, Never>] = []

        /// Rebuilds a merger with this session's identity seams — used at init and
        /// whenever the sort changes and the accumulated merge has to be discarded.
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

        /// The sort every piece of retained state was fetched under. All paging
        /// state — offsets, buffers, exhaustion, totals and the running merge — is
        /// only meaningful for ONE ordering, so a changed sort has to throw it away.
        private var activeSort: CoreModels.SortDescriptor?
        private var activeFilters: LibraryFilters = .all
        private var activeCollectionPresentation: LibraryCollectionPresentation = .individualItems

        func initialize(with sourceIDs: [String]) {
            guard offsets.isEmpty else { return }
            for id in sourceIDs { offsets[id] = 0 }
        }

        func hasSuccessfulSource() -> Bool { !totals.isEmpty }

        /// Resets everything when the caller asks for a different ordering.
        ///
        /// `LibraryBrowseViewModel.setSort` reloads from index 0 against the SAME
        /// provider instance, so without this the aggregate would answer the new
        /// sort out of a buffer built for the old one — a sort menu that appears to
        /// do nothing, or worse, silently mixes two orderings.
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

        /// Records one whole fill's outcome per source: answering clears the
        /// departure latch, staying silent advances it.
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

        /// Fetched-but-not-yet-emitted items per source, in the server's own order.
        /// A source's head is therefore its smallest remaining item under the
        /// requested sort, which is what makes the merge below correct.
        private var pending: [String: [MediaItem]] = [:]

        func enqueue(_ items: [MediaItem], for sourceKey: String) {
            guard !items.isEmpty else { return }
            pending[sourceKey, default: []].append(contentsOf: items)
        }

        /// Sources that have nothing buffered and more to give — the ones a fill has
        /// to fetch from before it can emit anything else in order.
        func sourcesNeedingFetch(_ sourceKeys: [String]) -> [String] {
            sourceKeys.filter { (pending[$0]?.isEmpty ?? true) && !exhausted.contains($0) }
        }

        /// Pops every item that is *provably* next in the requested order.
        ///
        /// The rule is the classic k-way merge frontier: the globally smallest
        /// buffered head can only be emitted while every source that still has more
        /// to give has something buffered — otherwise an unfetched item from the
        /// empty source might belong before it. When a source runs dry (and isn't
        /// exhausted) the drain stops and the caller fetches more.
        ///
        /// `ordered` is false for sorts `MediaItemSortOrder` can't reproduce
        /// locally (date-added, community rating, random). Those simply drain
        /// everything buffered, round-robin — the pre-existing interleave.
        /// `stalled` names sources that have used up their in-fill retries. They are
        /// NOT exhausted (a later call retries them), but they must not block the
        /// frontier — otherwise one unreachable server would freeze the whole grid
        /// with items already buffered and nothing on screen.
        ///
        /// The cost of stepping over one is that its later arrivals land at the tail
        /// rather than in sorted position, so the grid can end up with a correctly
        /// sorted run followed by a shorter second run. That is deliberate: for a
        /// media browser, being unable to reach a whole server's titles is a worse
        /// failure than a visibly-appended late run, and the retry budget above
        /// keeps it to servers that are genuinely down.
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
                        // A source with more to give but nothing buffered blocks the
                        // frontier: we cannot know whether its next item sorts first.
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

        /// Round-robin drain used when the sort can't be reproduced locally.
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

        /// Whether anything at all is still buffered — part of the fill loop's
        /// termination test.
        func hasPending(_ sourceKeys: [String]) -> Bool {
            sourceKeys.contains { !(pending[$0]?.isEmpty ?? true) }
        }

        /// Folds the freshly fetched batch into the running merge, so duplicates
        /// that arrive on a later page (a title that sorts differently per server)
        /// still collapse. Done under the actor lock so concurrent page requests
        /// can't corrupt the buffer.
        func appendMergedBatch(_ items: [MediaItem]) {
            merger.append(items)
        }

        /// Optimistic post-merge total: each source's reported size, EXCEPT for
        /// sources judged to have DEPARTED, which contribute only what they
        /// actually delivered.
        ///
        /// A server that answered a first page and then went away leaves its full
        /// reported total behind. Counting it keeps the grid sized for items that
        /// are not coming, and the grid marks a short page loaded — so those slots
        /// become placeholders that can never retry.
        ///
        /// Departure is deliberately judged on ``consecutiveSilentFills``, a
        /// CROSS-CALL latch, and never on the per-call `stalled` set. The total is
        /// destructive input: `LibraryBrowseViewModel` resizes to it, and shrinking
        /// destroys slots, discards loaded pages and — on tvOS — takes the focused
        /// cell with it. A two-second blip must not be able to tear a scrolled grid
        /// down and rebuild it, so the discount waits for a source to miss several
        /// whole fills in a row, and is given back the moment it answers again.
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

        /// Whether every source has finished contributing — drained, or judged
        /// departed. This, not `allExhausted`, is what lets the grid settle on the
        /// exact merged count.
        ///
        /// A departed source's delivered offset is a count of RAW items, and raw
        /// items collapse: two servers holding the same 100 films merge to 100
        /// cards, not 200. So while a departed source is still counted optimistically
        /// the total overshoots, and because it never exhausts the total would never
        /// settle — leaving permanent placeholder cells at the end of the grid.
        func allSettled(sourceIDs: [String]) -> Bool {
            sourceIDs.allSatisfy { exhausted.contains($0) || hasDeparted($0) }
        }

        func allExhausted(sourceIDs: [String]) -> Bool {
            sourceIDs.allSatisfy { exhausted.contains($0) }
        }

        /// Acquires the page-fill gate, suspending until any in-flight fill
        /// completes. Concurrent `items(...)` calls (tvOS grid prefetch racing a
        /// scroll) would otherwise interleave `fetchNextBatch`'s per-source
        /// offset read → fetch → advance across `await`s, letting one fill jump a
        /// source's offset past a window the other never fetched — a permanent,
        /// invisible page skip (the merge hides the gap). Serializing the fill
        /// makes each read-fetch-advance sequence atomic with respect to others.
        func acquireFill() async {
            while fillInProgress {
                await withCheckedContinuation { fillWaiters.append($0) }
            }
            fillInProgress = true
        }

        /// Releases the gate and wakes the next waiting fill, if any.
        func releaseFill() {
            fillInProgress = false
            if !fillWaiters.isEmpty {
                fillWaiters.removeFirst().resume()
            }
        }
    }

    /// How long a source must be both silent and unproductive before its
    /// undelivered remainder stops counting toward the grid's size. Injectable so a
    /// test can exercise the departure path without sleeping.
    public static let defaultDepartureGrace: TimeInterval = 15

    public init(
        sources: [AggregatedLibrarySource],
        serverInfo: [String: SourceServerInfo] = [:],
        departureGrace: TimeInterval = AggregatedLibraryProvider.defaultDepartureGrace,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        /// The identity index's publish counter. The running merge re-folds when it
        /// moves, so cards that the index links only *after* they were paged still
        /// collapse — see ``IncrementalMediaItemMerger``. Defaulted for tests and
        /// callers with no index.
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

    // The aggregated provider exists purely to back a cross-server library grid;
    // the Home rows / search / playback all flow through the real per-account
    // providers, so these stay intentionally empty.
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

    /// Protocol-conformance fallback only — **not** the routing path for a user
    /// action. The grid uses paged title or collection discovery, and every
    /// paged item is tagged with its owning `sourceAccountID`, so tapping a grid
    /// cell opens its detail through the **real per-account provider** (resolved
    /// from that tag), never through this aggregate.
    ///
    /// That invariant matters because a bare `id` is **not globally unique** here:
    /// Plex `ratingKey`s are small per-server integers, so the same `id` can name
    /// *different* titles on two servers. This method can't disambiguate a bare id
    /// (the `MediaProvider` contract gives it no account scope), so it returns the
    /// first source that resolves it — which is only safe *because* nothing on the
    /// user-action path relies on it. If a future caller ever needs id lookup on
    /// the aggregate, the id must be account-scoped (e.g. resolve via the tagged
    /// `sourceAccountID`) rather than passed bare through here.
    public func item(id: String) async throws -> MediaItem {
        for source in sources {
            if let item = try? await source.provider.item(id: id) {
                return item.taggingSource(source.accountID)
            }
        }
        throw AppError.notFound
    }

    /// Protocol-conformance fallback only — see ``item(id:)`` for why a bare id is
    /// not disambiguated here and why that's safe (the grid never routes user
    /// actions through the aggregate).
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
        // Resolve against the actual merged stream, not a sum of native counts.
        // Already-browsed pages come from this provider's existing merge cache.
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

        // Serialize the fill: hold the single-flight gate across the whole
        // read-fetch-advance loop AND the merged-buffer snapshot so a concurrent
        // prefetch can't skip a page window nor observe a half-advanced buffer.
        //
        // Collection errors and cancellation must release the same gate as a
        // successful fill, or later retries would wait forever.
        await cache.acquireFill()
        defer { Task { [cache] in await cache.releaseFill() } }
        try Task.checkCancellation()
        // A changed sort invalidates every buffered page and the whole running
        // merge. Done inside the gate, so a concurrent prefetch can never observe
        // a half-reset cache or fold a page fetched under the old ordering.
        await cache.prepare(
            for: page.sort, sourceIDs: sourceIDs,
            force: content == .collections && page.startIndex == 0, filters: page.filters,
            collectionPresentation: page.collectionPresentation, watchRevision: await projectedWatchRevision
        )
        /// Sources that have used up their in-fill retries and are being emitted
        /// past. Scoped per call so a blip never persists into the next request.
        var stalled: Set<String> = []
        /// Consecutive silent attempts per source WITHIN this fill.
        var silentAttempts: [String: Int] = [:]
        /// Sources that produced at least once during this whole fill, and those
        /// that were asked and never did — folded into the cross-call departure
        /// latch once, after the loop.
        var answeredThisFill: Set<String> = []
        var askedThisFill: Set<String> = []
        while await cache.mergedCount() < targetCount {
            try Task.checkCancellation()
            let allExhausted = await cache.allExhausted(sourceIDs: sourceIDs)
            let hasPending = await cache.hasPending(sourceIDs)
            if allExhausted, !hasPending { break }

            // Top up only the sources that are actually blocking the merge
            // frontier — a source with a full buffer has nothing to gain from
            // another round-trip, and skipping it is what keeps the read
            // amplification of a many-library browse bounded.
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
                // A hungry source that answered with nothing is either offline or
                // erroring. Don't let it hold the ordered frontier hostage this
                // call; it stays un-exhausted, so the next page retries it.
                askedThisFill.formUnion(hungry)
                answeredThisFill.formUnion(produced)
                for key in produced { silentAttempts[key] = 0 }
                for key in hungry where !produced.contains(key) {
                    silentAttempts[key, default: 0] += 1
                }
                // Only give up on a source — and start emitting past it, which is
                // what puts its late arrivals out of order — once it has actually
                // been retried. A single dropped request should never cost the
                // grid its ordering.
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
            // Nothing moved — but a source that still has retry budget is worth one
            // more attempt before we give up and emit past it (or return short).
            let retryable = hungry.contains {
                (silentAttempts[$0] ?? 0) < Self.silentAttemptsBeforeSkipping
            }
            if !progressed, !retryable { break }
        }
        // One outcome per FILL, not per loop iteration: the loop retries a hungry
        // source a couple of times, and counting each retry would trip the
        // departure latch inside a single call — the very thing it exists to avoid.
        await cache.recordFillOutcome(
            answered: answeredThisFill,
            silent: askedThisFill.subtracting(answeredThisFill)
        )

        let mergedCount = await cache.mergedCount()
        // Only the requested window is materialized — a deep scroll never copies the
        // whole accumulated buffer just to hand back 60 cards.
        let pageItems = await cache.mergedSlice(from: page.startIndex, limit: page.limit)
        let allSettled = await cache.allSettled(sourceIDs: sourceIDs)
        let upperBound = await cache.totalUpperBound()
        // Until every source is drained the true post-merge total is unknown;
        // report an optimistic upper bound (sum of per-server totals) so the grid
        // keeps requesting pages, then settle on the exact merged count.
        //
        // Deliberately NOT padded to keep an unreachable server's slot open. The
        // grid marks a page loaded once it has been served, whatever it contained,
        // so a padded total would render as a permanently empty cell that can never
        // ask again — a visible defect traded for an invisible one. A server that
        // is down when the grid opens simply contributes nothing until the screen
        // is opened again, which is what the single-library browse has always done.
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

    /// Pulls one bounded page from each named source concurrently and buffers it,
    /// advancing per-source offsets and flagging exhaustion. No full-library scan:
    /// at most `chunkSize` items per source per call.
    ///
    /// Returns the sources that actually produced items. The fill loop uses it both
    /// as its progress signal (a round where every request failed must not spin) and
    /// to mark the silent ones as stalled so they stop blocking the ordered merge.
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
        // A missing source must not turn a collection list into an empty or
        // complete-looking success. Keep title browsing's existing resilience.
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
                // No page this round: the source was either already exhausted
                // (short-circuited above without a fetch) or hit a transient
                // error / offline blip on this page. Either way, contribute nothing
                // THIS batch but do NOT mark it exhausted — exhaustion is a one-way
                // latch, so silencing a healthy server on a single failed page would
                // drop it from the entire browse session (r8-agg-transient-exhaust).
                // A later batch simply retries it from the same offset. Genuine
                // end-of-list is detected below, only on a SUCCESSFUL page (empty
                // page, or offset past the provider-reported total).
                continue
            }

            let currentOffset = await cache.offset(for: result.sourceKey)
            let nextOffset = currentOffset + page.items.count
            await cache.setOffset(nextOffset, for: result.sourceKey)
            await cache.setTotal(page.totalCount, for: result.sourceKey)
            // Only trust `totalCount` as an end signal when the provider actually
            // reports one (> 0), mirroring `AppState.indexAccount`. A provider that
            // omits the server total falls back to `startIndex + items.count`, so a
            // bare `nextOffset >= totalCount` would mark the source exhausted after
            // the very first page and silently truncate that server's contribution
            // to the grid. An empty page is the reliable cross-provider end signal.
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
