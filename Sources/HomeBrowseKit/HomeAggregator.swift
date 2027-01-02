import Foundation
import CoreModels
import CoreNetworking

/// Publish row families independently while preserving deterministic cross-server order and the
/// owning account needed for selection.
public struct HomeAggregator: Sendable {
    package typealias PrepareCovers = @Sendable ([MediaItem]) async throws -> [MediaItem]
    private let prepareCovers: PrepareCovers
    private let globalRows: Set<HomeRowKind>?
    private let includesServerRows: Bool
    package var historyOrigin = ContinueWatchingOrigin()
    package var previousHistory: [String: [MediaItem]] = [:]
    package var onLeadingTrackerItems: (@Sendable (Int, [MediaItem]?, Date?) async -> Void)?

    package init(prepareCovers: @escaping PrepareCovers) {
        self.prepareCovers = prepareCovers
        globalRows = nil
        includesServerRows = true
    }

    package init(globalRows: Set<HomeRowKind>, includesServerRows: Bool = false) {
        self.globalRows = globalRows
        self.includesServerRows = includesServerRows
        prepareCovers = { $0 }
    }

    public struct Content: Equatable, Sendable {
        public var continueWatching: [MediaItem]
        public var latest: [MediaItem]
        public var recentlyAddedCandidates: [MediaItem]?
        public var watchlist: [MediaItem]
        public var libraries: [AggregatedLibrary]

        public init(
            continueWatching: [MediaItem] = [],
            latest: [MediaItem] = [],
            watchlist: [MediaItem] = [],
            libraries: [AggregatedLibrary] = [],
            recentlyAddedCandidates: [MediaItem]? = nil
        ) {
            self.continueWatching = continueWatching
            self.latest = latest
            self.watchlist = watchlist
            self.libraries = libraries
            self.recentlyAddedCandidates = recentlyAddedCandidates
        }
    }

    public struct Progress: Equatable, Sendable {
        public var content: UnmergedContent
        public var loadingRows: Set<HomeRowKind>
        public var failures: [HomeRowKind: AppError]
        public var continueWatchingDiagnostic: LibraryLoadDiagnostic? = nil
        package var sourceHistory: [String: [MediaItem]]? = nil
        package var inventories: [String: [MediaLibrary]] = [:]
        package var sourceFailures: [HomeRowKind: [String: AppError]] = [:]
    }

    public func content(
        from accounts: [ResolvedAccount],
        policy: ContinueWatchingPolicy = .default,
        continueWatchingLimit: Int? = nil,
        latestLimit: Int = 20,
        watchlistLimit: Int = 10_000,
        visibility: HomeLibraryVisibility = .default,
        forceLibraryScoping: Bool = false,
        homeLoad: HomeLoadLibraryInventory? = nil,
        releaseRows: UpcomingHomeReleases = .init([]),
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        onContinueWatching: @escaping @Sendable (String, [MediaItem]) async -> Void = { _, _ in },
        onProgress: @escaping @Sendable (Progress) async -> Void = { _ in }
    ) async -> Content {
        let result = await Self.loadContent(
            from: accounts, plan: self, policy: policy,
            continueWatchingLimit: continueWatchingLimit ?? policy.rowLimit,
            latestLimit: latestLimit, watchlistLimit: watchlistLimit,
            perLibraryLimit: nil, visibility: visibility, homeLoad: homeLoad,
            releaseRows: releaseRows, forceLibraryScoping: forceLibraryScoping,
            identitySources: identitySources,
            onContinueWatching: onContinueWatching, onProgress: onProgress
        ).content
        return Content(
            continueWatching: result.continueWatching, latest: result.latest,
            watchlist: result.watchlist, libraries: result.libraries,
            recentlyAddedCandidates: result.recentlyAddedCandidates
        )
    }

    package func feeds(
        from accounts: [ResolvedAccount], visibility: HomeLibraryVisibility,
        onProgress: @escaping @Sendable (Progress) async -> Void = { _ in }
    ) async -> Progress {
        await Self.loadContent(
            from: accounts, plan: self, policy: .default, continueWatchingLimit: ContinueWatchingPolicy.default.rowLimit,
            latestLimit: HomeRecentlyAddedPolicy.rowLimit, watchlistLimit: 10_000, perLibraryLimit: nil, visibility: visibility,
            homeLoad: nil, releaseRows: .init([]), identitySources: { _ in [] },
            onContinueWatching: { _, _ in }, onProgress: onProgress
        )
    }

    public func libraries(from accounts: [ResolvedAccount]) async -> [AggregatedLibrary] {
        await libraryDiscovery(from: accounts).libraries
    }

    public static func cachedLibraries(
        from accounts: [ResolvedAccount]
    ) -> (libraries: [AggregatedLibrary], accountIDs: Set<String>) {
        var libraries: [AggregatedLibrary] = []
        var accountIDs: Set<String> = []
        for resolved in accounts {
            guard let cached = LibraryInventoryStore.shared.load(for: resolved) else { continue }
            accountIDs.insert(resolved.account.id)
            libraries += cached.map { aggregated($0, from: resolved) }
        }
        return (libraries, accountIDs)
    }

    /// Track failed accounts separately so Settings can distinguish an unreachable server from
    /// an empty one.
    public struct LibraryDiscovery: Sendable {
        public let libraries: [AggregatedLibrary]
        public let unreachableAccountIDs: Set<String>
        public let failures: [String: AppError]
        public init(libraries: [AggregatedLibrary], unreachableAccountIDs: Set<String>, failures: [String: AppError] = [:]) {
            self.libraries = libraries
            self.unreachableAccountIDs = unreachableAccountIDs
            self.failures = failures
        }

        public func canSkipSelection(for accounts: [ResolvedAccount]) -> Bool {
            libraries.isEmpty && unreachableAccountIDs.isEmpty && failures.isEmpty
                && !accounts.isEmpty && accounts.allSatisfy { $0.account.server.provider == .iptv }
        }
    }

    public func libraryDiscovery(
        from accounts: [ResolvedAccount], expectedAccountIDs: Set<String> = []
    ) async -> LibraryDiscovery {
        let outcomes = await Self.loadPerAccount(accounts) { resolved in
            await Self.libraryOutcome(from: resolved)
        }
        var libraries: [AggregatedLibrary] = []
        let unresolved = expectedAccountIDs.subtracting(accounts.map(\.account.id))
        var unreachable = unresolved
        var failures = Dictionary(uniqueKeysWithValues: unresolved.map { ($0, AppError.unauthorized) })
        if !unresolved.isEmpty {
            PlozzLog.app.error("Library discovery is missing \(unresolved.count) authorized account providers")
        }
        for outcome in outcomes {
            switch outcome {
            case let .libraries(libs): libraries.append(contentsOf: libs)
            case let .unreachable(accountID, error):
                unreachable.insert(accountID)
                failures[accountID] = error
                if error == .serverUnreachable,
                   let resolved = accounts.first(where: { $0.account.id == accountID }),
                   let cached = LibraryInventoryStore.shared.load(for: resolved) {
                    libraries += cached.map { Self.aggregated($0, from: resolved) }
                }
            }
        }
        return LibraryDiscovery(libraries: libraries, unreachableAccountIDs: unreachable, failures: failures)
    }

    private enum AccountLibraryOutcome: Sendable {
        case libraries([AggregatedLibrary])
        case unreachable(String, AppError)
    }

    private static func libraryOutcome(from resolved: ResolvedAccount) async -> AccountLibraryOutcome {
        do {
            let libs = try await libraryInventory(from: resolved)
            return .libraries(libs.map { aggregated($0, from: resolved) })
        } catch {
            PlozzLog.app.error("Aggregation: failed to list libraries for account \(resolved.account.id)")
            return .unreachable(resolved.account.id, (error as? AppError) ?? .unknown(""))
        }
    }

    private static func libraryInventory(from resolved: ResolvedAccount) async throws -> [MediaLibrary] {
        try await LibraryInventoryStore.shared.refresh(for: resolved) {
            try await resolved.provider.libraries()
        }
    }

    // MARK: - Unmerged (per-library) content

    /// Disabling library merging leaves Continue Watching and Watchlist global. Keep the full
    /// library inventory even when a library contributes no shelves.
    public struct UnmergedContent: Equatable, Sendable {
        public var continueWatching: [MediaItem]
        public var latest: [MediaItem]
        public var recentlyAddedCandidates: [MediaItem]?
        public var watchlist: [MediaItem]
        public var libraries: [AggregatedLibrary]
        public var librarySections: [HomeLibrarySectionGroup]
        public var serverRows: [HomeServerRow]
        public var collectionRows: [HomeCollectionRow]

        public init(
            continueWatching: [MediaItem] = [],
            latest: [MediaItem] = [],
            watchlist: [MediaItem] = [],
            libraries: [AggregatedLibrary] = [],
            librarySections: [HomeLibrarySectionGroup] = [],
            serverRows: [HomeServerRow] = [],
            collectionRows: [HomeCollectionRow] = [],
            recentlyAddedCandidates: [MediaItem]? = nil
        ) {
            self.continueWatching = continueWatching
            self.latest = latest
            self.watchlist = watchlist
            self.libraries = libraries
            self.librarySections = librarySections
            self.serverRows = serverRows
            self.collectionRows = collectionRows
            self.recentlyAddedCandidates = recentlyAddedCandidates
        }

        public var isEmpty: Bool {
            continueWatching.isEmpty && latest.isEmpty && watchlist.isEmpty
                && libraries.isEmpty && librarySections.isEmpty && serverRows.isEmpty && collectionRows.isEmpty
        }
    }

    /// Queue opted-in shelves as each inventory arrives. Do not duplicate global Continue
    /// Watching within library blocks.
    public func unmergedContent(
        from accounts: [ResolvedAccount],
        policy: ContinueWatchingPolicy = .default,
        continueWatchingLimit: Int? = nil,
        latestLimit: Int = 20,
        watchlistLimit: Int = 10_000,
        perLibraryLimit: Int = 20,
        visibility: HomeLibraryVisibility = .default,
        homeLoad: HomeLoadLibraryInventory? = nil,
        releaseRows: UpcomingHomeReleases = .init([]),
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        onContinueWatching: @escaping @Sendable (String, [MediaItem]) async -> Void = { _, _ in },
        onProgress: @escaping @Sendable (Progress) async -> Void = { _ in }
    ) async -> UnmergedContent {
        await Self.loadContent(
            from: accounts, plan: self, policy: policy,
            continueWatchingLimit: continueWatchingLimit ?? policy.rowLimit,
            latestLimit: latestLimit, watchlistLimit: watchlistLimit,
            perLibraryLimit: perLibraryLimit, visibility: visibility, homeLoad: homeLoad, releaseRows: releaseRows,
            identitySources: identitySources,
            onContinueWatching: onContinueWatching, onProgress: onProgress
        ).content
    }

    // MARK: - Per-account loading

    private struct AccountContent: Sendable {
        var continueWatching: [MediaItem] = []
        var latest: [MediaItem] = []
        var recentlyAddedCandidates: [MediaItem]?
        var watchlist: [MediaItem] = []
        var libraries: [AggregatedLibrary] = []
        var completed: Set<HomeRowKind> = []
        var failures: [HomeRowKind: AppError] = [:]
        var continueWatchingDiagnostic: LibraryLoadDiagnostic?

        func isReady(_ row: HomeRowKind, progressive: Bool) -> Bool {
            guard completed.contains(row) else { return false }
            if row == .watchlist || completed.contains(.libraries) { return true }
            // Progressive feeds use inventory failures to revoke access. Ordinary rows
            // need inventory only to exclude music by library ID.
            guard !progressive else { return false }
            switch row {
            case .continueWatching:
                return !continueWatching.contains { $0.libraryID != nil }
            case .recentlyAdded:
                return !latest.contains { $0.libraryID != nil }
                    && recentlyAddedCandidates?.contains { $0.libraryID != nil } != true
            case .watchlist, .libraries:
                return true
            }
        }
    }

    /// Limit launch-time network and decode work without leaving most accounts queued behind
    /// one sleeping server.
    private static let accountFanoutLimit = 5

    private static func loadPerAccount<T: Sendable>(
        _ accounts: [ResolvedAccount],
        maxConcurrentAccounts: Int = accountFanoutLimit,
        operation: @escaping @Sendable (ResolvedAccount) async -> T
    ) async -> [T] {
        guard !accounts.isEmpty else { return [] }
        let concurrency = max(1, min(maxConcurrentAccounts, accounts.count))
        return await withTaskGroup(of: (Int, T).self) { group in
            var nextIndex = 0
            for _ in 0..<concurrency {
                let index = nextIndex
                nextIndex += 1
                let resolved = accounts[index]
                group.addTask { (index, await operation(resolved)) }
            }

            var byIndex: [Int: T] = [:]
            while let (index, value) = await group.next() {
                byIndex[index] = value
                if nextIndex < accounts.count, !Task.isCancelled {
                    let queuedIndex = nextIndex
                    nextIndex += 1
                    let resolved = accounts[queuedIndex]
                    group.addTask { (queuedIndex, await operation(resolved)) }
                }
            }
            return accounts.indices.compactMap { byIndex[$0] }
        }
    }

    /// Bound concurrent work while preserving input order. Stop admitting work on cancellation.
    private static func loadBounded<Element: Sendable, T: Sendable>(
        _ elements: [Element],
        maxConcurrent: Int = accountFanoutLimit,
        operation: @escaping @Sendable (Element) async -> T
    ) async -> [T] {
        guard !elements.isEmpty else { return [] }
        let concurrency = max(1, min(maxConcurrent, elements.count))
        return await withTaskGroup(of: (Int, T).self) { group in
            var nextIndex = 0
            for _ in 0..<concurrency {
                let index = nextIndex
                nextIndex += 1
                let element = elements[index]
                group.addTask { (index, await operation(element)) }
            }

            var byIndex: [Int: T] = [:]
            while let (index, value) = await group.next() {
                byIndex[index] = value
                if nextIndex < elements.count, !Task.isCancelled {
                    let queuedIndex = nextIndex
                    nextIndex += 1
                    let element = elements[queuedIndex]
                    group.addTask { (queuedIndex, await operation(element)) }
                }
            }
            return elements.indices.compactMap { byIndex[$0] }
        }
    }

    private enum Feed: CaseIterable, Sendable {
        case latest, continueWatching, watchlist

        var row: HomeRowKind {
            switch self {
            case .continueWatching: .continueWatching
            case .latest: .recentlyAdded
            case .watchlist: .watchlist
            }
        }
    }

    private enum RequestLane: Hashable, Sendable {
        case global(HomeRowKind)
        case libraryRows
        case customRows
        case inventoryRows
        case snapshotRows
    }

    private struct ServerBatchKey: Hashable {
        let accountIndex: Int
        let libraryID: String?
        let isAccountWideHistory: Bool
    }

    private enum Request: Sendable {
        case libraries(Int, LibraryInventoryStore.Publication?)
        case feed(Int, Feed, libraryIDs: [String]?)
        case library(Int, AggregatedLibrary, LibraryHomeRowKind)
        case server(Int, [HomeServerRowDefinition])
        case collection(CollectionSection, [HomeGlobalRow: Result<[MediaItem], AppError>], snapshotOnly: Bool)

        var lane: RequestLane {
            switch self {
            case .libraries: .global(.libraries)
            case .feed(_, let feed, _): .global(feed.row)
            case .library, .server: .libraryRows
            case .collection(_, _, true): .snapshotRows
            case .collection(let definition, _, false): definition.query.isDefault ? .customRows : .inventoryRows
            }
        }

        var inventoryKey: [HomeContentSource]? {
            guard case let .collection(definition, _, false) = self, !definition.query.isDefault else { return nil }
            return definition.sources
        }
    }

    private struct FeedItems: Sendable {
        let items: [MediaItem]
        var recentlyAddedCandidates: [MediaItem]? = nil
    }

    private enum Response: Sendable {
        case libraries(Int, Result<[MediaLibrary], AppError>)
        case feed(Int, Feed, Result<FeedItems, AppError>, LibraryLoadDiagnostic?)
        case library(String, LibraryHomeRowKind, Result<[LibrarySection], AppError>)
        case server([HomeRowID: Result<HomeRowPreview, AppError>])
        case collection(HomeCollectionRow, inventory: HomeContentPager? = nil)
    }

    private struct LibraryContent {
        let library: AggregatedLibrary
        var loadingRows: Set<LibraryHomeRowKind>
        var sections: [LibraryHomeRowKind: [LibrarySection]] = [:]
        var failures: [LibraryHomeRowKind: AppError] = [:]

        var group: HomeLibrarySectionGroup {
            HomeLibrarySectionGroup(
                library: library,
                sections: LibraryHomeRowKind.allCases.flatMap { sections[$0] ?? [] },
                loadingRows: loadingRows,
                failures: failures
            )
        }
    }

    private actor SeriesIdentities {
        private var tasks: [String: Task<[String: [String: String]], Never>] = [:]

        func resolve(_ items: [MediaItem], provider: any MediaProvider) async -> [String: [String: String]] {
            let seriesIDs = Set(items.filter { $0.kind == .episode }.compactMap(\.seriesID))
            let missing = seriesIDs.filter { tasks[$0] == nil }
            if !missing.isEmpty, !Task.isCancelled {
                let pendingItems = items.filter { $0.seriesID.map(missing.contains) ?? false }
                let task = Task { await seriesProviderIDs(for: pendingItems, provider: provider) }
                for id in missing { tasks[id] = task }
            }
            var result: [String: [String: String]] = [:]
            for id in seriesIDs {
                guard !Task.isCancelled else { return [:] }
                if let ids = await tasks[id]?.value[id] { result[id] = ids }
            }
            return result
        }

        func cancel() {
            for task in tasks.values { task.cancel() }
        }
    }

    private static func loadContent(
        from accounts: [ResolvedAccount],
        plan: HomeAggregator,
        policy: ContinueWatchingPolicy,
        continueWatchingLimit: Int,
        latestLimit: Int,
        watchlistLimit: Int,
        perLibraryLimit: Int?,
        visibility: HomeLibraryVisibility,
        homeLoad: HomeLoadLibraryInventory?,
        releaseRows: UpcomingHomeReleases,
        forceLibraryScoping: Bool = false,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        onContinueWatching: @escaping @Sendable (String, [MediaItem]) async -> Void,
        onProgress: @escaping @Sendable (Progress) async -> Void
    ) async -> Progress {
        guard !accounts.isEmpty else { return Progress(content: .init(), loadingRows: [], failures: [:]) }
        let clock = ContinuousClock()
        let started = clock.now
        let serverInfo = accounts.sourceServerInfo()
        let rows = plan.globalRows ?? Set(HomeRowKind.allCases)
        let progressive = plan.globalRows != nil
        let preparedLibraries = await homeLoad?.take(for: accounts) ?? [:]
        let seriesIdentities = accounts.map { _ in SeriesIdentities() }
        let trackerFeeds = accounts.map { TrackerHistoryFeed(account: $0) }
        let scopedDiscoveryAccounts = Set(accounts.indices.filter { index in
            forceLibraryScoping || visibility.disabledKeys.contains {
                $0.hasPrefix("\(accounts[index].account.id):")
            }
        })

        return await withTaskCancellationHandler {
            await withTaskGroup(of: (RequestLane, Response).self) { group in
                let collectionSession = HomeContentPageLoader.Session(
                    accounts: accounts, visibility: visibility, cachesPages: true,
                    homeSnapshot: { _ in throw AppError.notFound }
                )
                let expandedSession = HomeContentPageLoader.Session(
                    accounts: accounts, visibility: visibility, cachesPages: true, expandsRecentlyAdded: true,
                    identitySources: identitySources, homeSnapshot: { _ in throw AppError.notFound }
                )
                var requests: [Request] = []
                var perAccount = accounts.map { _ in AccountContent() }
                for index in accounts.indices {
                    if rows.contains(.libraries) || (rows.contains(.recentlyAdded) && scopedDiscoveryAccounts.contains(index)) {
                        requests.append(.libraries(index, preparedLibraries[index]))
                    } else {
                        perAccount[index].completed.insert(.libraries)
                    }
                }
                for index in accounts.indices {
                    for feed in Feed.allCases where rows.contains(feed.row) {
                        if progressive && accounts[index].provider.kind == .subsonic {
                            perAccount[index].completed.insert(feed.row)
                            continue
                        }
                        if feed == .latest && scopedDiscoveryAccounts.contains(index) { continue }
                        requests.append(.feed(index, feed, libraryIDs: nil))
                    }
                }
                var running: [RequestLane: Int] = [:]
                var perLibrary: [String: LibraryContent] = [:]
                let definitions = plan.includesServerRows
                    ? HomeServerRow.plannedDefinitions(accounts: accounts, visibility: visibility) : []
                var serverRows: [HomeRowID: HomeServerRow] = [:]
                let collectionDefinitions = progressive ? [] : HomeCollectionRow.plannedDefinitions(accounts: accounts, visibility: visibility)
                var collectionRows: [String: HomeCollectionRow] = [:]
                var savedInventories: [[HomeContentSource]: (pager: HomeContentPager, count: Int)] = [:]
                var inventoryBudget = 8_000
                let prioritized = collectionDefinitions.sorted { !$0.scansLibrary && $1.scansLibrary }
                var pendingCollections = prioritized.map { definition in
                    collectionRows[definition.id] = .init(definition: definition, isLoading: true)
                    let sources = definition.availableSources(accounts: accounts, visibility: visibility)
                    let dependencies = sources.compactMap { source -> HomeGlobalRow? in
                        guard definition.query.isDefault || !source.expandsForSavedQuery(in: accounts) else { return nil }
                        return source.home
                    }
                    return (definition: definition, dependencies: Set(dependencies), snapshotOnly: dependencies.count == sources.count)
                }
                let neededSnapshots = Set(pendingCollections.flatMap(\.dependencies))
                var snapshots: [HomeGlobalRow: Result<[MediaItem], AppError>] = [:]
                func supply(_ kind: HomeGlobalRow, _ items: @autoclosure () -> [MediaItem], failure: AppError? = nil) {
                    guard neededSnapshots.contains(kind) else { return }
                    let items = items()
                    if items.isEmpty, let failure { snapshots[kind] = .failure(failure) }
                    else { snapshots[kind] = .success(items) }
                }
                func queueReadyCollections() {
                    pendingCollections.removeAll { entry in
                        guard entry.dependencies.allSatisfy({ snapshots[$0] != nil }) else { return false }
                        requests.append(.collection(entry.definition, snapshots, snapshotOnly: entry.snapshotOnly))
                        return true
                    }
                }
                supply(.comingSoon, releaseRows.comingSoon.map(\.item))
                supply(.upcoming, releaseRows.releases(including: visibility.upcomingCategories(for: .global(.upcoming))).map(\.item))
                var serverBatches: [ServerBatchKey: [HomeServerRowDefinition]] = [:]
                var batchOrder: [ServerBatchKey] = []
                for definition in definitions {
                    guard let index = accounts.firstIndex(where: { $0.account.id == definition.accountID }) else {
                        continue
                    }
                    serverRows[definition.id] = .init(definition: definition, isLoading: true)
                    let key = ServerBatchKey(
                        accountIndex: index, libraryID: definition.section.libraryID,
                        isAccountWideHistory: definition.section.isAccountWideHistory
                    )
                    if serverBatches[key] == nil { batchOrder.append(key) }
                    serverBatches[key, default: []].append(definition)
                }
                for key in batchOrder {
                    if let batch = serverBatches[key] {
                        requests.append(.server(key.accountIndex, batch))
                    }
                }
                queueReadyCollections()
                var publishedRows = Set(HomeRowKind.allCases).subtracting(rows)
                var content = UnmergedContent()
                var failures: [HomeRowKind: AppError] = [:]
                var inventories: [String: [MediaLibrary]] = [:]
                var sourceFailures: [HomeRowKind: [String: AppError]] = [:]
                var deniedDiscoveryAccounts = Set<String>()
                var sourceHistory: [String: [MediaItem]]?
                func progress() -> Progress {
                    Progress(
                        content: content, loadingRows: rows.subtracting(publishedRows), failures: failures,
                        continueWatchingDiagnostic: publishedRows.contains(.continueWatching)
                            ? perAccount.first { $0.failures[.continueWatching] != nil }?.continueWatchingDiagnostic
                            : nil, sourceHistory: sourceHistory, inventories: inventories, sourceFailures: sourceFailures
                    )
                }

                func enqueueAvailable() {
                    while !Task.isCancelled, let index = requests.firstIndex(where: {
                        switch $0.lane {
                        case .inventoryRows, .customRows, .snapshotRows: running[$0.lane, default: 0] < 1
                        case .libraryRows: running[.libraryRows, default: 0] < 3
                        case .global: running[$0.lane, default: 0] < accountFanoutLimit
                        }
                    }) {
                        let request = requests.remove(at: index)
                        let lane = request.lane
                        let inventory = request.inventoryKey.flatMap { savedInventories.removeValue(forKey: $0) }
                        inventoryBudget += inventory?.count ?? 0
                        running[lane, default: 0] += 1
                        group.addTask(priority: lane == .inventoryRows ? .utility : nil) {
                            let response = await perform(
                                request, accounts: accounts, policy: policy, plan: plan,
                                continueWatchingLimit: continueWatchingLimit,
                                latestLimit: latestLimit, perLibraryLimit: perLibraryLimit ?? 20,
                                visibility: visibility,
                                seriesIdentities: seriesIdentities,
                                trackerFeeds: trackerFeeds,
                                collectionSession: collectionSession, expandedSession: expandedSession,
                                inventory: inventory?.pager, identitySources: identitySources,
                                onContinueWatching: onContinueWatching
                            )
                            return (lane, response)
                        }
                    }
                }

                enqueueAvailable()
                while let (lane, response) = await group.next() {
                    running[lane, default: 0] -= 1
                    guard !Task.isCancelled else {
                        group.cancelAll()
                        break
                    }
                    let previousDenialCount = deniedDiscoveryAccounts.count
                    var changedRows = Set<HomeRowKind>()
                    switch response {
                    case let .libraries(index, result):
                        perAccount[index].completed.insert(.libraries)
                        changedRows.insert(.libraries)
                        let id = accounts[index].account.id
                        switch result {
                        case let .success(libraries):
                            inventories[id] = libraries
                            let resolved = accounts[index]
                            let tagged = libraries.map { aggregated($0, from: resolved) }
                            perAccount[index].libraries = tagged
                            let visible = tagged.filter {
                                !$0.library.isMusic && visibility.isVisibleOnHome($0.key)
                            }
                            if rows.contains(.recentlyAdded), scopedDiscoveryAccounts.contains(index),
                               !perAccount[index].completed.contains(.recentlyAdded) {
                                let ids = visible.filter { !$0.library.isServerCollectionDirectory }.map(\.library.id)
                                if progressive && ids.isEmpty {
                                    perAccount[index].completed.insert(.recentlyAdded)
                                    changedRows.insert(.recentlyAdded)
                                } else {
                                    requests.append(.feed(index, .latest, libraryIDs: ids))
                                }
                            }
                            if perLibraryLimit != nil {
                                for library in visible where perLibrary[library.key] == nil {
                                    let kinds = visibility.requestedRowKinds(for: library)
                                    guard !kinds.isEmpty else { continue }
                                    perLibrary[library.key] = LibraryContent(
                                        library: library, loadingRows: Set(kinds)
                                    )
                                    for kind in kinds {
                                        requests.append(.library(index, library, kind))
                                    }
                                }
                            }
                        case let .failure(error):
                            if error.deniesLibraryAccess { deniedDiscoveryAccounts.insert(id) }
                            sourceFailures[.libraries, default: [:]][id] = error
                            perAccount[index].failures[.libraries] = error
                            if rows.contains(.recentlyAdded), scopedDiscoveryAccounts.contains(index) {
                                perAccount[index].completed.insert(.recentlyAdded)
                                perAccount[index].failures[.recentlyAdded] = error
                                changedRows.insert(.recentlyAdded)
                                sourceFailures[.recentlyAdded, default: [:]][id] = error
                            }
                        }
                    case let .feed(index, feed, result, diagnostic):
                        changedRows.insert(feed.row)
                        perAccount[index].completed.insert(feed.row)
                        if feed == .continueWatching {
                            perAccount[index].continueWatchingDiagnostic = diagnostic
                        }
                        switch result {
                        case let .success(payload):
                            switch feed {
                            case .continueWatching: perAccount[index].continueWatching = payload.items
                            case .latest:
                                perAccount[index].latest = payload.items
                                perAccount[index].recentlyAddedCandidates = payload.recentlyAddedCandidates
                            case .watchlist: perAccount[index].watchlist = payload.items
                            }
                        case let .failure(error):
                            if feed != .watchlist, error.deniesLibraryAccess {
                                deniedDiscoveryAccounts.insert(accounts[index].account.id)
                            }
                            perAccount[index].failures[feed.row] = error
                            sourceFailures[feed.row, default: [:]][accounts[index].account.id] = error
                        }
                    case let .library(key, kind, result):
                        perLibrary[key]?.loadingRows.remove(kind)
                        switch result {
                        case let .success(sections): perLibrary[key]?.sections[kind] = sections
                        case let .failure(error): perLibrary[key]?.failures[kind] = error
                        }
                        PlozzLog.boot(
                            "HomeAgg.libraryRow kind=\(kind.rawValue) ms=\(elapsedMS(from: started, to: clock.now))")
                    case let .server(results):
                        for (id, result) in results {
                            serverRows[id]?.isLoading = false
                            switch result {
                            case let .success(preview):
                                serverRows[id]?.items = preview.items
                                serverRows[id]?.hasMore = preview.hasMore
                                serverRows[id]?.browseID = preview.browseID
                            case let .failure(error): serverRows[id]?.failure = error
                            }
                        }
                    case let .collection(row, inventory):
                        collectionRows[row.definition.id] = row
                        if let inventory, requests.contains(where: { $0.inventoryKey == inventory.sources }) {
                            let count = row.sourceItems.values.reduce(0) { $0 + max(1, $1.count) }
                            if count <= inventoryBudget {
                                savedInventories[inventory.sources] = (inventory, count)
                                inventoryBudget -= count
                            }
                        }
                    }
                    // Refill before publication so drawing a completed row
                    // cannot stall pending requests.
                    enqueueAvailable()

                    // Ordinary global feeds publish only when every source has answered.
                    // A successful partial answer cannot change any visible row yet.
                    if !progressive, case let .feed(_, feed, .success, _) = response,
                       !perAccount.allSatisfy({ $0.isReady(feed.row, progressive: false) }) {
                        continue
                    }

                    let merging = PerformanceDiagnostics.shared.begin(
                        .homeMerge, metrics: .init(accounts: accounts.count)
                    )
                    content.libraries = perAccount.flatMap(\.libraries).filter { !$0.library.isMusic }
                    let previousSnapshotCount = snapshots.count
                    if !progressive { sourceHistory = nil }
                    if rows.contains(.recentlyAdded), previousDenialCount != deniedDiscoveryAccounts.count {
                        publishedRows.remove(.recentlyAdded)
                    }
                    for row in HomeRowKind.allCases where rows.contains(row) && !publishedRows.contains(row) {
                        let ready = perAccount.allSatisfy { $0.isReady(row, progressive: progressive) }
                        guard ready || (progressive && changedRows.contains(row)) else { continue }
                        if ready { publishedRows.insert(row) }
                        failures[row] = perAccount.compactMap { $0.failures[row] }.first
                        let groups = perAccount.map { account -> [MediaItem] in
                            if progressive && account.failures.values.contains(where: \.deniesLibraryAccess) { return [] }
                            let music = Set(account.libraries.filter(\.library.isMusic).map(\.library.id))
                            switch row {
                            case .continueWatching:
                                return policy.curated(
                                    account.continueWatching.filter {
                                        $0.libraryID.map { !music.contains($0) } ?? true
                                    })
                            case .recentlyAdded:
                                return account.latest.filter {
                                    $0.sourceAccountID.map(deniedDiscoveryAccounts.contains) != true
                                        && ($0.libraryID.map { !music.contains($0) } ?? true)
                                }
                            case .watchlist: return account.watchlist
                            case .libraries: return []
                            }
                        }
                        switch row {
                        case .continueWatching:
                            logContinueWatchingCuration(perAccount.map(\.continueWatching), curated: groups)
                            logContinueWatchingMergeInputs(groups)
                            let history = accounts.indices.map { index in
                                let id = accounts[index].account.id
                                let feed = perAccount[index]
                                // A faster peer's response cannot prove this server's feed is empty.
                                if accounts[index].provider.trackerWatchHistory?.enabled != true,
                                   !feed.failures.values.contains(where: \.deniesLibraryAccess),
                                   !feed.completed.contains(.continueWatching) || feed.failures[.continueWatching] != nil {
                                    return plan.previousHistory[id] ?? []
                                }
                                return groups[index]
                            }
                            sourceHistory = Dictionary(uniqueKeysWithValues: zip(accounts.map(\.account.id), history))
                            let trackerOnly = accounts.contains { $0.provider.trackerWatchHistory?.enabled == true }
                            content.continueWatching = Array(sortedByRecency(mergedHistory(
                                interleave(history), origin: trackerOnly ? ContinueWatchingOrigin() : plan.historyOrigin,
                                serverInfo: { serverInfo[$0] }, identitySources: { trackerOnly ? [] : identitySources($0) }
                            )).prefix(max(0, continueWatchingLimit)))
                            supply(.continueWatching, content.continueWatching, failure: failures[row])
                            PlozzLog.app.info(
                                "Home history accounts=\(accounts.count) returned=\(perAccount.reduce(0) { $0 + $1.continueWatching.count }) curated=\(groups.reduce(0) { $0 + $1.count }) visible=\(content.continueWatching.count) failedAccounts=\(perAccount.filter { $0.failures[.continueWatching] != nil }.count)"
                            )
                        case .recentlyAdded:
                            func accessibleSources(_ item: MediaItem) -> [MediaSourceRef] {
                                let sources = identitySources(item)
                                return deniedDiscoveryAccounts.isEmpty ? sources
                                    : sources.filter { !deniedDiscoveryAccounts.contains($0.accountID) }
                            }
                            content.latest = mergedRow(
                                from: groups, limit: latestLimit,
                                serverInfo: { serverInfo[$0] }, identitySources: accessibleSources
                            )
                            let candidates = perAccount.map { account in
                                if progressive && account.failures.values.contains(where: \.deniesLibraryAccess) {
                                    return [MediaItem]()
                                }
                                let music = Set(account.libraries.filter(\.library.isMusic).map(\.library.id))
                                return (account.recentlyAddedCandidates ?? account.latest).filter {
                                    $0.sourceAccountID.map(deniedDiscoveryAccounts.contains) != true
                                        && ($0.libraryID.map { !music.contains($0) } ?? true)
                                }
                            }
                            content.recentlyAddedCandidates = mergedRow(
                                from: candidates,
                                limit: HomeRecentlyAddedPolicy.requestLimit(
                                    latestLimit < .max ? latestLimit + 1 : latestLimit,
                                    hideWatched: visibility.hideWatchedRecentlyAdded
                                ),
                                serverInfo: { serverInfo[$0] }, identitySources: accessibleSources
                            )
                            supply(.recentlyAdded, HomeRecentlyAddedPolicy.items(
                                content.recentlyAddedCandidates ?? content.latest,
                                hideWatched: visibility.hideWatchedRecentlyAdded, limit: .max
                            ), failure: failures[row])
                        case .watchlist:
                            content.watchlist = mergedRow(
                                from: groups, limit: watchlistLimit,
                                serverInfo: { serverInfo[$0] }, identitySources: identitySources
                            )
                            supply(.watchlist, content.watchlist, failure: failures[row])
                        case .libraries: break
                        }
                        PlozzLog.boot(
                            "HomeAgg.rowReady row=\(row.rawValue) ms=\(elapsedMS(from: started, to: clock.now))")
                    }
                    content.librarySections = content.libraries.compactMap {
                        guard let group = perLibrary[$0.key]?.group else { return nil }
                        let explicitlySelected = group.sections.contains { section in
                            visibility.rowCustomization?.shown.contains(
                                .library(key: group.library.key, section: section.id)
                            ) == true
                        }
                        guard !group.isEmpty || explicitlySelected else { return nil }
                        return group
                    }
                    content.serverRows = definitions.compactMap { serverRows[$0.id] }
                    content.collectionRows = collectionDefinitions.compactMap { collectionRows[$0.id] }
                    if snapshots.count != previousSnapshotCount {
                        queueReadyCollections()
                        enqueueAvailable()
                    }
                    merging?.finish(.succeeded, metrics: .init(
                        items: content.continueWatching.count + content.latest.count + content.watchlist.count,
                        rows: content.librarySections.reduce(0) { $0 + $1.sections.count } + content.serverRows.count
                    ))
                    guard !Task.isCancelled else {
                        group.cancelAll()
                        break
                    }
                    await onProgress(progress())
                }
                PlozzLog.boot("HomeAgg.fanout accounts=\(accounts.count) ms=\(elapsedMS(from: started, to: clock.now))")
                return progress()
            }
        } onCancel: {
            Task {
                for identities in seriesIdentities { await identities.cancel() }
            }
        }
    }

    private static func perform(
        _ request: Request,
        accounts: [ResolvedAccount],
        policy: ContinueWatchingPolicy,
        plan: HomeAggregator,
        continueWatchingLimit: Int,
        latestLimit: Int,
        perLibraryLimit: Int,
        visibility: HomeLibraryVisibility,
        seriesIdentities: [SeriesIdentities],
        trackerFeeds: [TrackerHistoryFeed],
        collectionSession: HomeContentPageLoader.Session,
        expandedSession: HomeContentPageLoader.Session,
        inventory: HomeContentPager?,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        onContinueWatching: @escaping @Sendable (String, [MediaItem]) async -> Void
    ) async -> Response {
        let previewRequestLimit = perLibraryLimit < .max ? perLibraryLimit + 1 : perLibraryLimit
        switch request {
        case let .libraries(index, prepared):
            let resolved = accounts[index]
            return .libraries(index, await fetch("libraries", from: resolved) {
                if let libraries = prepared?.currentLibraries { return libraries }
                return try await libraryInventory(from: resolved)
            })
        case let .feed(index, feed, libraryIDs):
            let resolved = accounts[index]
            let provider = resolved.provider
            let operation: @Sendable () async -> Result<FeedItems, AppError> = {
                await fetch(feed.row.rawValue, from: resolved) {
                    let history = provider.trackerWatchHistory
                    let revision = await history?.revision
                    let items: [MediaItem]
                    var candidates: [MediaItem]?
                    switch feed {
                    case .continueWatching:
                        if provider.trackerWatchHistory?.enabled == true {
                            let preview: (@Sendable ([MediaItem], Date) async -> Void)?
                            if let receive = plan.onLeadingTrackerItems {
                                preview = { items, bound in await receive(index, items, bound) }
                            } else {
                                preview = nil
                            }
                            items = try await trackerFeeds[index].rankedItems(
                                visibility.trackerContinueWatchingShelf(for: resolved),
                                excluding: visibility.excludedLibraryIDs(for: resolved.account.id),
                                limit: continueWatchingLimit, preview: preview
                            )
                        } else if visibility.mergesNextUpRows {
                            items = try await provider.homeContinueWatching(
                                limit: continueWatchingLimit, inLibraries: nil, separateNextUp: false
                            )
                        } else if let row = visibility.rowCustomization?.availableServerRows.first(where: {
                            $0.accountID == resolved.account.id && $0.section.kind == .continueWatching
                                && $0.section.isAccountWideHistory
                        }) {
                            items = try await provider.serverHomeItems(
                                section: row.section, limit: continueWatchingLimit,
                                excludingLibraryIDs: []
                            )
                        } else {
                            items = try await provider.homeContinueWatching(
                                limit: continueWatchingLimit, inLibraries: nil,
                                separateNextUp: provider.kind == .mediaShare
                                    || visibility.separatesNextUp
                                    || visibility.rowCustomization?.resolvedDefaults?
                                        .fallbackAccountIDs.contains(resolved.account.id) == true
                            )
                        }
                        try Task.checkCancellation()
                        guard await history?.revision == revision else { throw CancellationError() }
                        let playable = items.filter {
                            $0.kind == .movie || $0.kind == .episode || $0.kind == .video
                        }
                        await onContinueWatching(
                            resolved.account.id,
                            policy.curated(playable.map { $0.taggingSource(resolved.account.id) })
                        )
                    case .latest:
                        let latest = try await provider.latest(
                            limit: HomeRecentlyAddedPolicy.requestLimit(
                                latestLimit < .max ? latestLimit + 1 : latestLimit,
                                hideWatched: visibility.hideWatchedRecentlyAdded
                            ), inLibraries: libraryIDs
                        )
                        items = Array(latest.prefix(latestLimit))
                        candidates = visibility.hideWatchedRecentlyAdded
                            ? try await provider.recentlyAddedWatchState(latest) : latest
                    case .watchlist:
                        items = try await (provider as? any WatchlistProviding)?.watchlist() ?? []
                    }
                    try Task.checkCancellation()
                    let ids: Set<String> = [resolved.account.id]
                    func admitted(_ item: MediaItem) -> Bool {
                        guard item.belongsToHomeAccounts(ids, allowingUntagged: true) else { return false }
                        if let libraryIDs, feed == .latest {
                            return libraryIDs.contains { provider.contains(item, inLibrary: $0) }
                        }
                        return true
                    }
                    let accepted = plan.globalRows == nil ? items : items.filter(admitted)
                    let acceptedCandidates = plan.globalRows == nil ? candidates : candidates?.filter(admitted)
                    let identities = feed == .watchlist || (feed == .continueWatching && history?.enabled == true)
                        ? [:]
                        : await seriesIdentities[index].resolve(acceptedCandidates ?? accepted, provider: provider)
                    guard await history?.revision == revision else { throw CancellationError() }
                    return FeedItems(
                        items: stampSeriesProviderIDs(identities, onto: accepted).map {
                            $0.taggingSource(resolved.account.id)
                        },
                        recentlyAddedCandidates: acceptedCandidates.map {
                            stampSeriesProviderIDs(identities, onto: $0).map { $0.taggingSource(resolved.account.id) }
                        }
                    )
                }
            }
            guard feed == .continueWatching else {
                return .feed(index, feed, await operation(), nil)
            }
            let captured = await HTTPResponseDiagnostics.capture {
                try await HTTPResponseDiagnostics.$route.withValue(.continueWatching) {
                    try await operation().get()
                }
            }
            let result = captured.result.mapError { ($0 as? AppError) ?? .unknown("") }
            if let receive = plan.onLeadingTrackerItems {
                switch result {
                case .success(let payload): await receive(index, payload.items, nil)
                case .failure(.rateLimited): await receive(index, [], nil)
                case .failure: await receive(index, nil, nil)
                }
            }
            var diagnostic: LibraryLoadDiagnostic?
            if case let .failure(error) = result, error != .cancelled {
                diagnostic = .init(provider: provider.kind, operation: .homeContinueWatching, failures: [
                    .init(
                        section: .continueWatching, error: error, responses: captured.responses,
                        paging: captured.paging, transport: captured.transport, http: captured.http
                    )
                ])
                if let diagnostic {
                    LibraryDiagnosticJournal.shared.record(diagnostic)
                    PlozzLog.app.error("Home Continue Watching failed: \(diagnostic.supportText)")
                }
            }
            return .feed(index, feed, result, diagnostic)
        case let .library(index, library, kind):
            let resolved = accounts[index]
            return .library(library.key, kind, await fetch(kind.rawValue, from: resolved) {
                var prepared = try await librarySections(
                    for: library, kind: kind, provider: resolved.provider, visibility: visibility,
                    limit: perLibraryLimit, tracker: trackerFeeds[index]
                )
                for index in prepared.indices {
                    prepared[index].items = try await plan.prepareCovers(prepared[index].items)
                }
                return prepared
            })
        case let .collection(definition, snapshots, _):
            do {
                let sources = definition.availableSources(accounts: accounts, visibility: visibility)
                let verifiedHistory = sources.contains(where: \.isHistoryFeed)
                    && accounts.contains { $0.provider.trackerWatchHistory?.enabled == true }
                let expanded: Set<HomeContentSource> = definition.query.isDefault ? [] : Set(sources.filter {
                    $0.expandsForSavedQuery(in: accounts)
                })
                let reuse = inventory?.sources == sources ? inventory : nil
                if reuse != nil {
                    if !expanded.isEmpty { try await expandedSession.validateScope() }
                    if expanded.count < sources.count { try await collectionSession.validateScope() }
                }
                let pager = reuse ?? HomeContentPager(
                    sources: sources, serverInfo: accounts.sourceServerInfo(),
                    identitySources: { verifiedHistory ? [] : identitySources($0) }
                ) { source, start, limit in
                    if expanded.contains(source) {
                        return try await expandedSession.load(source, start: start, limit: limit)
                    }
                    if let kind = source.home {
                        guard let snapshot = snapshots[kind] else { throw AppError.notFound }
                        return .prefix(try snapshot.get(), startIndex: start, limit: limit)
                    }
                    return try await collectionSession.load(source, start: start, limit: limit)
                }
                let result = try await pager.load(
                    limit: previewRequestLimit, query: definition.query, watchlistDates: definition.usesWatchlistDates
                )
                try Task.checkCancellation()
                let failure = definition.sources.compactMap { result.failures[$0.id] }.first
                if failure != nil { PlozzLog.app.error("Some custom Home row sources could not be loaded") }
                var row = HomeCollectionRow(
                    definition: definition, items: Array(result.items.prefix(perLibraryLimit)),
                    failure: failure, hasMore: result.hasMore || result.items.count > perLibraryLimit
                )
                row.sourceItems = definition.query.isDefault
                    ? result.groups.mapValues { Array($0.prefix(perLibraryLimit)) } : result.groups
                row.sourceFailures = result.failures
                row.continuingSources = result.continuingSources
                let share = !definition.query.isDefault && sources == definition.sources && sources.allSatisfy {
                    !$0.isHistoryFeed && !$0.isMDBList && ($0.home == nil || $0.home == .recentlyAdded)
                }
                return .collection(row, inventory: share ? pager : nil)
            } catch {
                let failure = error is CancellationError ? AppError.cancelled : (error as? AppError) ?? .invalidResponse
                PlozzLog.app.error("Could not load custom Home row")
                return .collection(.init(definition: definition, failure: failure))
            }
        case let .server(index, definitions):
            let resolved = accounts[index]
            let batch = await fetch("server-sections", from: resolved, diagnosticOutcome: { results in
                var cancelled = false
                for definition in definitions {
                    guard let result = results[definition.section.id] else { return .failed }
                    if case let .failure(error) = result {
                        guard error == .cancelled else { return .failed }
                        cancelled = true
                    }
                }
                return cancelled ? .cancelled : .succeeded
            }) {
                await resolved.provider.viewerServerHomeContent(
                    sections: definitions.map(\.section),
                    limit: HomeRecentlyAddedPolicy.requestLimit(
                        previewRequestLimit,
                        hideWatched: visibility.hideWatchedRecentlyAdded
                            && definitions.contains { $0.section.kind == .recentlyAdded }
                    ),
                    excludingLibraryIDs: definitions.allSatisfy { $0.section.isAccountWideHistory }
                        ? [] : visibility.excludedLibraryIDs(for: resolved.account.id),
                    trackerExclusions: visibility.excludedLibraryIDs(for: resolved.account.id),
                    traversal: trackerFeeds[index]
                )
            }
            var results: [HomeRowID: Result<HomeRowPreview, AppError>] = [:]
            for definition in definitions {
                let result = batch.flatMap {
                    $0[definition.section.id] ?? .failure(.unknown("Missing server Home section result"))
                }
                if case let .failure(error) = result, error != .cancelled {
                    PlozzLog.app.error("Home server section failed: provider=\(resolved.provider.kind)")
                }
                let scoped = result.map { content in
                    var content = content
                    content.items = content.items.map { item in
                        let tagged = item.taggingSource(resolved.account.id)
                        return tagged.taggingLibrary(item.libraryID ?? definition.section.libraryID)
                    }.filter {
                        (definition.section.isAccountWideHistory
                            || $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled))
                            && (definition.section.kind != .continueWatching || ContinueWatchingPolicy.admits($0))
                    }
                    return content
                }
                switch scoped {
                case let .success(content):
                    do {
                        var preview = HomeRowPreview(
                            content.items, limit: perLibraryLimit,
                            retainsCandidates: visibility.hideWatchedRecentlyAdded
                                && definition.section.kind == .recentlyAdded
                        )
                        preview.browseID = content.browseID
                        preview.items = try await plan.prepareCovers(preview.items)
                        results[definition.id] = .success(preview)
                    } catch is CancellationError {
                        results[definition.id] = .failure(.cancelled)
                    } catch {
                        PlozzLog.app.error("Unable to prepare server collection covers")
                        results[definition.id] = .failure(.invalidResponse)
                    }
                case let .failure(error): results[definition.id] = .failure(error)
                }
            }
            return .server(results)
        }
    }

    package static func librarySections(
        for library: AggregatedLibrary, kind: LibraryHomeRowKind, provider: any MediaProvider,
        visibility: HomeLibraryVisibility, limit: Int, discovering: Bool = false, tracker: TrackerHistoryFeed? = nil
    ) async throws -> [LibrarySection] {
        let requestLimit = limit < .max ? limit + 1 : limit
        let sections: [LibrarySection]
        switch kind {
        case .nextUp:
            let items: [MediaItem]
            if provider.trackerWatchHistory?.enabled == true {
                let feed = tracker ?? TrackerHistoryFeed(provider: provider, accountID: library.accountID)
                items = try await feed.items(.nextUp, inLibraries: [library.library.id], limit: requestLimit)
            } else {
                items = try await provider.homeNextUp(libraryID: library.library.id, limit: requestLimit)
            }
            sections = items.isEmpty ? [] : [
                LibrarySection(id: "nextUp", title: "Next Up", localizedTitle: "Next Up",
                               style: .landscape, items: items, isHomeDefault: true)
            ]
        case .recentlyAdded:
            sections = try await provider.homeRecentSection(
                in: library.library, limit: requestLimit, hideWatched: visibility.hideWatchedRecentlyAdded
            )
        case .hubs:
            sections = try await provider.homeRecommendations(
                in: library, limit: requestLimit, customization: visibility.rowCustomization, discovering: discovering
            )
        }
        try Task.checkCancellation()
        return sections.compactMap { section in
            guard !(kind == .hubs && provider.trackerWatchHistory?.enabled == true && section.isWatchHistory),
                  discovering || visibility.isHomeRowVisible(HomeRowChoice(section: section, library: library)) else { return nil }
            let candidates = section.items.map {
                $0.taggingSource(library.accountID).taggingLibrary(library.library.id)
            }.filter {
                $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled)
                    && (section.id != "continueWatching" || ContinueWatchingPolicy.admits($0))
            }
            let retain = kind == .recentlyAdded && visibility.hideWatchedRecentlyAdded
            let preview = HomeRowPreview(candidates, limit: limit, retainsCandidates: retain)
            var row = section
            row.hasMore = preview.hasMore
            row.items = preview.items
            return row
        }
    }

    private static func fetch<Value: Sendable>(
        _ row: String,
        from resolved: ResolvedAccount,
        diagnosticOutcome: @Sendable (Value) -> PerformanceDiagnostics.Outcome = { _ in .succeeded },
        operation: @Sendable () async throws -> Value
    ) async -> Result<Value, AppError> {
        let clock = ContinuousClock()
        let started = clock.now
        let diagnostic = PerformanceDiagnostics.shared.begin(.homeFetch, provider: resolved.provider.kind)
        defer {
            PlozzLog.boot("HomeAgg.request row=\(row) provider=\(resolved.provider.kind) ms=\(elapsedMS(from: started, to: clock.now))")
        }
        do {
            try Task.checkCancellation()
            let value: Value
            if diagnostic != nil {
                value = try await PerformanceDiagnostics.$provider.withValue(resolved.provider.kind) {
                    try await operation()
                }
            } else {
                value = try await operation()
            }
            diagnostic?.finish(diagnosticOutcome(value))
            return .success(value)
        } catch is CancellationError {
            diagnostic?.finish(.cancelled)
            return .failure(.cancelled)
        } catch {
            let failure = (error as? AppError) ?? .unknown("")
            diagnostic?.finish(failure == .cancelled ? .cancelled : .failed)
            if failure != .cancelled {
                PlozzLog.app.error("Home row failed: row=\(row) provider=\(resolved.provider.kind)")
            }
            return .failure(failure)
        }
    }

    private static func seriesProviderIDs(
        for items: [MediaItem],
        provider: any MediaProvider
    ) async -> [String: [String: String]] {
        var seen = Set<String>()
        let seriesIDs = items.compactMap { item -> String? in
            guard item.kind == .episode,
                  let seriesID = item.seriesID,
                  seen.insert(seriesID).inserted else { return nil }
            return seriesID
        }
        guard !seriesIDs.isEmpty else { return [:] }
        if let batchProvider = provider as? any SeriesIdentityProviding {
            do {
                let resolved = try await batchProvider.seriesProviderIDs(for: seriesIDs)
                return resolved.filter { seen.contains($0.key) }
            } catch is CancellationError {
                return [:]
            } catch let error as AppError where error == .cancelled {
                return [:]
            } catch {
                PlozzLog.networking.error(
                    "Home series identity batch failed; retrying individual details: \(String(describing: error))"
                )
            }
        }
        let resolved: [(String, [String: String])] = await loadBounded(
            seriesIDs,
            maxConcurrent: 4
        ) { seriesID in
            let ids = (try? await provider.item(id: seriesID))?.providerIDs ?? [:]
            return (seriesID, ids)
        }
        return Dictionary(uniqueKeysWithValues: resolved)
    }

    private static func stampSeriesProviderIDs(
        _ resolved: [String: [String: String]],
        onto items: [MediaItem]
    ) -> [MediaItem] {
        return items.map { item in
            guard let seriesID = item.seriesID,
                  let sourceIDs = resolved[seriesID] else { return item }
            var copy = item
            copy.providerIDs.mergeSeriesProviderIDs(from: sourceIDs)
            return copy
        }
    }

    private static func aggregated(_ library: MediaLibrary, from resolved: ResolvedAccount) -> AggregatedLibrary {
        AggregatedLibrary(library: library, account: resolved.account)
    }

    private static func logContinueWatchingCuration(_ raw: [[MediaItem]], curated: [[MediaItem]]) {
        guard ContinueWatchingDiagnostics.isEnabled else { return }
        let keptIDs = Set(curated.flatMap { $0 }.map(\.id))
        let dropped = raw.flatMap { $0 }.filter { !keptIDs.contains($0.id) }
        guard !dropped.isEmpty else { return }
        var line = "curation dropped=\(dropped.count) reason=stale-next-up"
        for item in dropped {
            let age = item.lastPlayedAt.map { Int(Date().timeIntervalSince($0) / 86_400) }
            line += "\n  DROPPED id=\(item.id) title=\"\(item.title)\" "
                + "resume=\(item.resumePosition.map { String(format: "%.0f", $0) } ?? "nil") "
                + "ageDays=\(age.map(String.init) ?? "nil")"
        }
        ContinueWatchingDiagnostics.emit(line)
    }

    private static func logContinueWatchingMergeInputs(_ groups: [[MediaItem]]) {
        let all = groups.flatMap { $0 }
        FanoutDiagnostics.emit("CWDUP begin items=\(all.count) episodes=\(all.filter { $0.kind == .episode }.count)")
        for item in all where item.kind == .episode {
            let identities = MediaItemIdentity.identities(for: item)
            var parts: [String] = ["CWDUP"]
            parts.append("acct=" + (item.sourceAccountID ?? "nil"))
            parts.append("parent=" + (item.parentTitle ?? "nil"))
            parts.append("s=" + (item.seasonNumber.map(String.init) ?? "nil"))
            parts.append("e=" + (item.episodeNumber.map(String.init) ?? "nil"))
            parts.append("key=" + (MediaItemMerger.episodeTitleKey(for: item) ?? "nil"))
            parts.append("idents=" + String(identities.count))
            parts.append("seriesID=" + (item.seriesID ?? "nil"))
            parts.append("first=" + (identities.first.map { "\($0)" } ?? "none"))
            FanoutDiagnostics.emit(parts.joined(separator: " "))
        }
    }

    private static func mergedRow(
        from groups: [[MediaItem]],
        limit: Int,
        serverInfo: (String) -> SourceServerInfo?,
        identitySources: (MediaItem) -> [MediaSourceRef] = { _ in [] }
    ) -> [MediaItem] {
        guard limit > 0 else { return [] }
        let merged = MediaItemMerger.merge(
            Self.interleave(groups),
            serverInfo: serverInfo,
            identitySources: identitySources
        )
        guard merged.count > limit else { return merged }
        return Array(merged.prefix(limit))
    }

    /// Only origin feed rows establish membership. Index and peer matches can supply playable
    /// copies but cannot restore an absent origin.
    public static func mergedHistory(
        _ items: [MediaItem], origin: ContinueWatchingOrigin,
        serverInfo: (String) -> SourceServerInfo?,
        identitySources: (MediaItem) -> [MediaSourceRef],
        previousContributors: [MediaItem]? = nil
    ) -> [MediaItem] {
        let rows = MediaItemMerger.merge(items, serverInfo: serverInfo, identitySources: identitySources)
        guard !rows.isEmpty else { return [] }
        let contributors = previousContributors ?? items
        let corroborated = origin.corroborating(contributors)
        let bySource = Dictionary(contributors.compactMap { item in
            item.sourceAccountID.map { (MediaItemSourceIdentity(accountID: $0, itemID: item.id), item) }
        }, uniquingKeysWith: { first, _ in first })
        let result = rows.compactMap { row -> MediaItem? in
            guard let owner = corroborated.account(for: row, identitySources: identitySources) else {
                if row.isServerWatchHistoryMember || row.sources.isEmpty { return row }
                let confirmed = row.sources.contains {
                    bySource[.init(accountID: $0.accountID, itemID: $0.itemID)]?.isServerWatchHistoryMember == true
                }
                return confirmed ? ContinueWatchingPolicy.serverMember(row) : row
            }
            let ownID = row.sourceAccountID == owner ? row.id : nil
            let ids = [ownID].compactMap { $0 } + row.sources.filter { $0.accountID == owner }.map(\.itemID)
            guard var actual = ids.lazy.compactMap({ bySource[.init(accountID: owner, itemID: $0)] }).first else { return nil }
            actual.sources = row.sources.sorted { $0.accountID == owner && $1.accountID != owner }
            actual.additionalSourceAccountIDs = row.allSourceAccountIDs.filter { $0 != owner }
            actual.rejectedSourceIDs = row.rejectedSourceIDs
            actual.isMergedTitle = row.isMergedTitle
            actual.usesPlaybackOriginForHistory = true
            return actual
        }
        return result.filter(ContinueWatchingPolicy.admits)
    }

    /// Use each card's own recency, never a neighboring show's. Keep ties stable and
    /// untimestamped suggestions last in incoming order.
    public static func sortedByRecency(_ items: [MediaItem]) -> [MediaItem] {
        func newer(_ lhs: MediaItem, _ rhs: MediaItem) -> Bool {
            guard let left = lhs.lastPlayedAt else { return false }
            guard let right = rhs.lastPlayedAt else { return true }
            return left > right
        }
        for i in items.indices.dropFirst() where newer(items[i], items[i - 1]) {
            return items.sorted(by: newer)
        }
        return items
    }

    // MARK: - Merge

    public static func interleave<T>(_ groups: [[T]]) -> [T] {
        HomeContentPager.interleave(groups)
    }

    private static func elapsedMS(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        let comps = (end - start).components
        return Int(comps.seconds * 1000 + comps.attoseconds / 1_000_000_000_000_000)
    }
}
