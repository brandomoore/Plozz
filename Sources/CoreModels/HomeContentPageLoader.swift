import Foundation

public struct HomeRowLayoutSample: Sendable {
    public let items: [MediaItem]
    public let nativeStyle: CollectionSection.CardStyle
    public let releases: [UpcomingRelease]
    public private(set) var upcoming: UpcomingHomeReleases?

    public init(upcoming: UpcomingHomeReleases, including categories: Set<UpcomingHomeCategory>) {
        self.init(releases: Array(upcoming.releases(including: categories).prefix(8)))
        self.upcoming = upcoming
    }

    public init(items: [MediaItem], nativeStyle: CollectionSection.CardStyle) {
        self.items = items
        self.nativeStyle = nativeStyle
        self.releases = []
    }

    public init(releases: [UpcomingRelease]) {
        self.items = releases.map(\.item)
        self.nativeStyle = .poster
        self.releases = releases
    }
}

@MainActor
public protocol HomeContentSnapshotProviding: Sendable {
    var recommendationScope: HomeRecommendationScope? { get }
    var mdbListHome: MDBListHomeContext? { get }
    func contentSnapshot(for kind: HomeGlobalRow, visibility: HomeLibraryVisibility) throws -> [MediaItem]
    func layoutSample(for id: HomeRowID, visibility: HomeLibraryVisibility) -> HomeRowLayoutSample?
}

public extension HomeContentSnapshotProviding {
    var recommendationScope: HomeRecommendationScope? { nil }
    var mdbListHome: MDBListHomeContext? { recommendationScope?.mdbListHome }
    func layoutSample(for id: HomeRowID, visibility: HomeLibraryVisibility) -> HomeRowLayoutSample? { nil }
}

public enum HomeContentPageLoader {
    public typealias HomeSnapshot = @Sendable (HomeGlobalRow) async throws -> [MediaItem]

    /// Pins snapshot feeds and recommendation identity for one preview/browse
    /// traversal. A later Home refresh creates a new session.
    public actor Session {
        private let accounts: [ResolvedAccount]
        private let trackerFeeds: [String: TrackerHistoryFeed]
        private var historyRevisions: [UInt64?]?
        private let visibility: HomeLibraryVisibility
        private let homeSnapshot: HomeSnapshot
        private let recommendationScope: HomeRecommendationScope?
        private let mdbListHome: MDBListHomeContext?
        private let refreshRecommendations: Bool
        private let expandsRecentlyAdded: Bool
        private let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
        private var snapshots: [HomeGlobalRow: [MediaItem]] = [:]
        private var recommendations: [HomeContentSource.ID: LibrarySection] = [:]
        private struct RecommendationKey: Hashable {
            let accountID: String
            let libraryID: String
            let kind: MediaItemKind
        }
        private struct RecommendationCatalog {
            let gate = ConcurrencyLimiter(limit: 1)
            var shelves: [LibrarySection]?
            var needsRefresh = false
        }
        private var recommendationCatalogs: [RecommendationKey: RecommendationCatalog] = [:]
        private struct PageKey: Hashable { let source: HomeContentSource.ID; let start: Int; let limit: Int }
        private var pages: [PageKey: HomeRowPage] = [:]
        private var inventories: [HomeContentSource.ID: HomeRowInventory] = [:]
        private var inventoryGates: [HomeContentSource.ID: ConcurrencyLimiter] = [:]
        private let cachesPages: Bool

        public init(
            accounts: [ResolvedAccount], visibility: HomeLibraryVisibility, cachesPages: Bool = false,
            recommendationScope: HomeRecommendationScope? = HomeRecommendationScope.current,
            refreshRecommendations: Bool = false,
            expandsRecentlyAdded: Bool = false,
            identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
            mdbListHome: MDBListHomeContext? = nil,
            homeSnapshot: @escaping HomeSnapshot
        ) {
            self.accounts = accounts
            self.trackerFeeds = Dictionary(uniqueKeysWithValues: accounts.map {
                ($0.account.id, TrackerHistoryFeed(provider: $0.provider, accountID: $0.account.id))
            })
            self.visibility = visibility
            self.homeSnapshot = homeSnapshot
            self.recommendationScope = recommendationScope
            self.mdbListHome = mdbListHome ?? recommendationScope?.mdbListHome
            self.refreshRecommendations = refreshRecommendations
            self.cachesPages = cachesPages
            self.expandsRecentlyAdded = expandsRecentlyAdded
            self.identitySources = identitySources
        }

        public func load(_ source: HomeContentSource, start: Int, limit: Int) async throws -> HomeRowPage {
            guard recommendationScope?.isActive != false else { throw CancellationError() }
            let accounts = accounts
            let revisions = await MainActor.run { accounts.map { $0.provider.trackerWatchHistory?.revision } }
            guard historyRevisions == nil || historyRevisions == revisions else { throw CancellationError() }
            historyRevisions = revisions
            let page = try await HomeRecommendationScope.$current.withValue(recommendationScope) {
                try await loadScoped(source, start: start, limit: limit)
            }
            try Task.checkCancellation()
            guard recommendationScope?.isActive != false,
                  await MainActor.run(body: { accounts.map { $0.provider.trackerWatchHistory?.revision } }) == revisions
            else { throw CancellationError() }
            return page
        }

        private func loadScoped(_ source: HomeContentSource, start: Int, limit: Int) async throws -> HomeRowPage {
            guard start >= 0, limit > 0, limit <= source.inventoryPageLimit, start < Int.max - limit else {
                throw AppError.invalidResponse
            }
            guard source.isAvailable(accounts: accounts, visibility: visibility) else { throw AppError.notFound }
            try Task.checkCancellation()
            let key = PageKey(source: source.id, start: start, limit: limit)
            if let page = pages[key] { return page }
            if let account = accounts.first(where: source.matches),
               let load = inventoryLoader(for: source, provider: account.provider) {
                let gate = inventoryGates[source.id] ?? ConcurrencyLimiter(limit: 1)
                inventoryGates[source.id] = gate
                let inventory = try await gate.runUnlessCancelled {
                    try await self.inventory(source.id, load: load)
                }
                let page = try await HomeContentPageLoader.admit(
                    inventory.page(start, limit), source: source, start: start,
                    account: account, visibility: visibility
                )
                try Task.checkCancellation()
                if cachesPages { pages[key] = page }
                return page
            }
            if case let .recommendation(id, kind) = source.feed,
               id != LibraryHomeRowKind.recentlyAdded.rawValue, id != LibraryHomeRowKind.nextUp.rawValue,
               !(source.isHistoryFeed && accounts.first(where: source.matches)?.provider.trackerWatchHistory?.enabled == true),
               recommendations[source.id] == nil {
                guard let account = accounts.first(where: source.matches), let library = source.libraryID else {
                    throw AppError.notFound
                }
                let catalogKey = RecommendationKey(accountID: account.account.id, libraryID: library, kind: kind)
                let catalog = recommendationCatalogs[catalogKey] ?? RecommendationCatalog(needsRefresh: refreshRecommendations)
                recommendationCatalogs[catalogKey] = catalog
                let shelves = try await catalog.gate.runUnlessCancelled {
                    try await self.recommendationCatalog(catalogKey, provider: account.provider)
                }
                try Task.checkCancellation()
                guard let shelf = shelves.first(where: { $0.id == id }) else {
                    recommendationCatalogs[catalogKey]?.shelves = nil
                    recommendationCatalogs[catalogKey]?.needsRefresh = true
                    throw AppError.notFound
                }
                recommendations[source.id] = shelf
            }
            let page = try await HomeContentPageLoader.load(
                source, start: start, limit: limit, accounts: accounts, visibility: visibility,
                recommendation: recommendations[source.id], trackerFeeds: trackerFeeds, mdbListHome: mdbListHome,
                homeSnapshot: { try await self.snapshot($0) }
            )
            try Task.checkCancellation()
            // List membership is cached by the service. Ownership and the
            // per-row availability filter must not leak between rows.
            if cachesPages && !source.isMDBList { pages[key] = page }
            return page
        }

        private func inventoryLoader(for source: HomeContentSource, provider: any MediaProvider)
            -> (@Sendable () async throws -> HomeRowInventory)? {
            if provider.trackerWatchHistory?.enabled == true, source.isHistoryFeed { return nil }
            if expandsRecentlyAdded, let load = source.recentInventoryLoader(for: provider) {
                return load
            }
            return (provider as? any HomeRowInventoryProviding)?.homeRowInventoryLoader(for: source)
        }

        private func inventory(_ id: HomeContentSource.ID, load: @Sendable () async throws -> HomeRowInventory)
            async throws -> HomeRowInventory {
            if let cached = inventories[id] { return cached }
            let result = try await load()
            try Task.checkCancellation()
            guard recommendationScope?.isActive != false else { throw CancellationError() }
            inventories[id] = result
            return result
        }

        private func recommendationCatalog(
            _ key: RecommendationKey, provider: any MediaProvider
        ) async throws -> [LibrarySection] {
            if let shelves = recommendationCatalogs[key]?.shelves { return shelves }
            let shelves = try await HomeRecommendationScope.$refreshRequested.withValue(
                recommendationCatalogs[key]?.needsRefresh == true
            ) {
                try await provider.homeHubs(
                    libraryID: key.libraryID, kind: key.kind, limit: 20, includeUnpromoted: true
                )
            }
            try Task.checkCancellation()
            recommendationCatalogs[key]?.shelves = shelves
            recommendationCatalogs[key]?.needsRefresh = false
            return shelves
        }

        /// A combined feed may have returned a usable subset while an owner was offline.
        package func invalidateSnapshots(_ kinds: Set<HomeGlobalRow>) {
            for kind in kinds { snapshots[kind] = nil }
        }

        private func snapshot(_ kind: HomeGlobalRow) async throws -> [MediaItem] {
            if let items = snapshots[kind] { return items }
            let items = kind == .recentlyAdded && expandsRecentlyAdded
                ? try await completeRecentlyAdded() : try await homeSnapshot(kind)
            try Task.checkCancellation()
            snapshots[kind] = items
            return items
        }

        private func completeRecentlyAdded() async throws -> [MediaItem] {
            var groups: [[MediaItem]] = []
            for account in accounts {
                try Task.checkCancellation()
                let discovered = try await account.provider.libraries()
                let hasDisabled = visibility.disabledKeys.contains { $0.hasPrefix(account.account.id + ":") }
                let allowed = discovered.isEmpty && !hasDisabled ? nil : discovered.filter {
                    !$0.isMusic && visibility.isEnabled("\(account.account.id):\($0.id)")
                }.map(\.id)
                if allowed?.isEmpty == true { continue }
                let allowedIDs = allowed.map(Set.init)
                var items: [MediaItem] = []
                var seen = Set<String>()
                var offset: Int? = 0
                let shelf = try await (account.provider as? any HomeLatestSnapshotProviding)?
                    .latestSnapshot(inLibraries: allowed)
                while let start = offset {
                    try Task.checkCancellation()
                    guard recommendationScope?.isActive != false else { throw CancellationError() }
                    let page: HomeRowPage
                    if let shelf {
                        page = .prefix(shelf, startIndex: start, limit: PageRequest.defaultLimit)
                    } else {
                        page = try await account.provider.homeRowPage(
                            .latest(libraryIDs: allowed), startIndex: start, limit: PageRequest.defaultLimit
                        )
                    }
                    guard page.nextOffset.map({ $0 > start }) ?? true,
                          page.items.count <= PageRequest.defaultLimit else { throw AppError.invalidResponse }
                    let fresh = page.items.filter { seen.insert($0.stablePresentationID).inserted }
                    guard page.items.isEmpty || !fresh.isEmpty || page.nextOffset == nil else {
                        throw AppError.invalidResponse
                    }
                    let candidates = visibility.hideWatchedRecentlyAdded
                        ? try await account.provider.recentlyAddedWatchState(fresh) : fresh
                    items += candidates.map { $0.taggingSource(account.account.id) }.filter {
                        ($0.isPersonalVideo || [.movie, .series, .season, .episode].contains($0.kind))
                            && ($0.libraryID.map { allowedIDs?.contains($0) ?? true } ?? true)
                            && $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled)
                            && (!visibility.hideWatchedRecentlyAdded || !HomeRecentlyAddedPolicy.isWatched($0))
                    }
                    offset = page.nextOffset
                }
                groups.append(items)
            }
            try Task.checkCancellation()
            let serverInfo = accounts.sourceServerInfo()
            return MediaItemMerger.merge(
                HomeContentPager.interleave(groups), serverInfo: { serverInfo[$0] }, identitySources: identitySources
            )
        }
    }

    public static func load(
        _ source: HomeContentSource, start: Int, limit: Int,
        accounts: [ResolvedAccount], visibility: HomeLibraryVisibility,
        recommendation: LibrarySection? = nil, trackerFeeds: [String: TrackerHistoryFeed] = [:],
        mdbListHome: MDBListHomeContext? = nil,
        homeSnapshot: HomeSnapshot
    ) async throws -> HomeRowPage {
        try Task.checkCancellation()
        guard start >= 0, limit > 0, limit <= source.inventoryPageLimit, start < Int.max - limit else {
            throw AppError.invalidResponse
        }
        guard source.isAvailable(accounts: accounts, visibility: visibility) else { throw AppError.notFound }
        if let list = source.mdbList {
            let scope = HomeRecommendationScope.current
            var context = mdbListHome ?? scope?.mdbListHome
            if context == nil { context = try await scope?.pendingMDBListHome?() }
            guard let context else { throw AppError.unauthorized }
            return try await context.page(
                list, start: start, limit: limit, includesUnavailableTitles: source.includesUnavailableTitles,
                accounts: accounts, visibility: visibility
            )
        }
        if let home = source.home {
            if home == .continueWatching, accounts.contains(where: { $0.provider.trackerWatchHistory?.enabled == true }) {
                var candidates: [MediaItem] = []
                for account in accounts {
                    guard account.provider.trackerWatchHistory?.enabled == true else { continue }
                    let feed = trackerFeeds[account.account.id] ?? TrackerHistoryFeed(provider: account.provider, accountID: account.account.id)
                    let items = try await feed.items(visibility.trackerContinueWatchingShelf(for: account),
                                                     excluding: visibility.excludedLibraryIDs(for: account.account.id))
                    candidates += items.map { $0.taggingSource(account.account.id) }
                }
                let info = accounts.sourceServerInfo()
                let merged = MediaItemMerger.merge(candidates, serverInfo: { info[$0] }).sorted {
                    ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast)
                }
                return .prefix(merged, startIndex: start, limit: limit)
            }
            return .prefix(try await homeSnapshot(home), startIndex: start, limit: limit)
        }
        guard let account = accounts.first(where: source.matches) else { throw AppError.notFound }
        let provider = account.provider
        let request = PageRequest(startIndex: start, limit: limit)
        let page: HomeRowPage
        func checked(_ result: MediaPage) throws -> HomeRowPage {
            guard result.startIndex == start, result.items.count <= limit else { throw AppError.invalidResponse }
            return try HomeRowPage(result)
        }
        switch source.feed {
        case let .collection(id):
            page = try checked(await provider.collectionMembers(of: id, page: request))
        case let .playlist(id):
            page = try checked(await provider.videoPlaylistMembers(of: id, page: request))
        case let .library(kind):
            guard let library = source.libraryID else { throw AppError.invalidResponse }
            page = try checked(await provider.items(in: library, kind: kind, page: request))
        case let .recommendation(id, kind):
            guard let library = source.libraryID else { throw AppError.invalidResponse }
            if id == LibraryHomeRowKind.recentlyAdded.rawValue {
                page = try await provider.libraryRecentlyAddedPage(in: library, kind: kind, startIndex: start, limit: limit)
            } else if id == "continueWatching", provider.trackerWatchHistory?.enabled == true {
                let feed = trackerFeeds[account.account.id] ?? TrackerHistoryFeed(provider: provider, accountID: account.account.id)
                page = try await .prefix(feed.items(.resume, inLibraries: [library]), startIndex: start, limit: limit)
            } else if id == LibraryHomeRowKind.nextUp.rawValue {
                page = try await provider.viewerHomeRowPage(
                    .nextUp(libraryID: library), accountID: account.account.id, startIndex: start, limit: limit,
                    trackerExclusions: visibility.excludedLibraryIDs(for: account.account.id),
                    traversal: trackerFeeds[account.account.id] ?? TrackerHistoryFeed(provider: provider, accountID: account.account.id)
                )
            } else {
                if let recommendation,
                   recommendation.browseID == nil || recommendation.items.count > start + limit {
                    page = .prefix(recommendation.items, startIndex: start, limit: limit)
                } else if let recommendation, let browseID = recommendation.browseID {
                    page = try await provider.homeRowPage(
                        .recommendation(libraryID: library, kind: kind, browseID: browseID,
                                        anchorIDs: recommendation.items.map(\.id)), startIndex: start, limit: limit
                    )
                } else {
                    let shelves = try await provider.homeHubs(
                        libraryID: library, kind: kind, limit: start + limit + 1, includeUnpromoted: true
                    )
                    guard let shelf = shelves.first(where: { $0.id == id }) else { throw AppError.notFound }
                    page = .prefix(shelf.items, startIndex: start, limit: limit)
                }
            }
        case let .server(section):
            let excluded = visibility.excludedLibraryIDs(for: account.account.id)
            page = try await provider.viewerHomeRowPage(
                .server(section, excludedLibraryIDs: section.isAccountWideHistory ? [] : excluded, anchorIDs: []),
                accountID: account.account.id, startIndex: start, limit: limit, trackerExclusions: excluded,
                traversal: trackerFeeds[account.account.id] ?? TrackerHistoryFeed(provider: provider, accountID: account.account.id)
            )
        case .home, .mdbList, .publicMDBList:
            throw AppError.invalidResponse
        }
        return try await admit(page, source: source, start: start, account: account, visibility: visibility)
    }

    private static func admit(_ page: HomeRowPage, source: HomeContentSource, start: Int,
                              account: ResolvedAccount, visibility: HomeLibraryVisibility) async throws -> HomeRowPage {
        try Task.checkCancellation()
        guard page.nextOffset.map({ $0 > start }) ?? true,
              page.items.allSatisfy({ !$0.id.isEmpty }) else { throw AppError.invalidResponse }
        let isRecentlyAdded: Bool
        let isHistory: Bool
        switch source.feed {
        case let .recommendation(id, _):
            isRecentlyAdded = id == LibraryHomeRowKind.recentlyAdded.rawValue
            isHistory = false
        case let .server(section):
            isRecentlyAdded = section.kind == .recentlyAdded
            isHistory = section.isAccountWideHistory
        default: isRecentlyAdded = false; isHistory = false
        }
        let candidates = isRecentlyAdded && visibility.hideWatchedRecentlyAdded
            ? try await account.provider.recentlyAddedWatchState(page.items) : page.items
        let items = candidates.map {
            $0.taggingSource(account.account.id).taggingLibrary($0.libraryID ?? source.libraryID)
        }.filter {
            let supported = source.collection != nil ? [.movie, .series] : [MediaItemKind.movie, .series, .season, .episode]
            return ($0.isPersonalVideo || supported.contains($0.kind))
                && (isHistory || $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled))
                && (!isRecentlyAdded || !visibility.hideWatchedRecentlyAdded || !HomeRecentlyAddedPolicy.isWatched($0))
        }
        var admitted = HomeRowPage(items: items, nextOffset: page.nextOffset, totalCountHint: page.totalCountHint)
        admitted.allowsParallelShelfPages = page.allowsParallelShelfPages
        return admitted
    }
}
