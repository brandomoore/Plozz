import CoreModels
import Foundation

@MainActor
enum HomeRowBrowseFactory {
    struct HistoryScope {
        let trackerOnly: Bool
        let isCurrent: @MainActor @Sendable () -> Bool
        let routeIsCurrent: @MainActor () -> Bool

        @MainActor init(accounts: [ResolvedAccount], scopeIsCurrent: @escaping @MainActor () -> Bool) {
            let histories = accounts.compactMap { $0.provider.trackerWatchHistory }
            let revisions = histories.map(\.revision)
            let modes = histories.map(\.enabled)
            trackerOnly = modes.contains(true)
            isCurrent = { scopeIsCurrent() && histories.map(\.revision) == revisions }
            routeIsCurrent = {
                // Observe revisions even when the history mode is unchanged.
                guard scopeIsCurrent() else { return false }
                return histories.map(\.revision) == revisions || histories.map(\.enabled) == modes
            }
        }
    }

    static func make(
        _ row: HomePresentationRow, accounts: [ResolvedAccount], visibility: HomeLibraryVisibility,
        libraries: [AggregatedLibrary] = [],
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef] = { _ in [] },
        snapshotProvider: (@MainActor () -> [MediaItem]?)? = nil,
        pendingWatchMutations: @escaping @Sendable () async -> [WatchMutation] = { [] },
        recommendationScope: HomeRecommendationScope? = nil,
        homeSnapshot: @escaping HomeContentPageLoader.HomeSnapshot = { _ in throw AppError.notFound },
        allowHiddenSource: Bool = false,
        isCurrent scopeIsCurrent: @escaping @MainActor () -> Bool
    ) -> HomeRowBrowseModel {
        let history = HistoryScope(accounts: accounts, scopeIsCurrent: scopeIsCurrent)
        let trackerOnly = history.trackerOnly
        let isCurrent = history.isCurrent
        func renewable(_ model: HomeRowBrowseModel) -> HomeRowBrowseModel {
            model.rebuildForHistoryChange = {
                guard history.routeIsCurrent(), !isCurrent() else { return nil }
                return make(row, accounts: accounts, visibility: visibility, libraries: libraries,
                            identitySources: identitySources, snapshotProvider: snapshotProvider,
                            pendingWatchMutations: pendingWatchMutations, recommendationScope: recommendationScope,
                            homeSnapshot: homeSnapshot, allowHiddenSource: allowHiddenSource, isCurrent: scopeIsCurrent)
            }
            return model
        }
        if let section = row.choice.collectionSection {
            let definition = section.presented(accounts: accounts, visibility: visibility)
            let sources = definition.availableSources(accounts: accounts, visibility: visibility)
            let readsList = sources.contains(where: \.isMDBList)
            let listContext = recommendationScope?.mdbListHome
            let showsCatalog = readsList && sources.contains(where: \.includesUnavailableTitles)
                && listContext?.allowsDiscovery() == true
            let verifiedHistory = trackerOnly && sources.contains(where: \.isHistoryFeed)
            let recent: HomeRowBrowseModel? = sources.contains(where: { $0.home == .recentlyAdded }) ? make(
                .init(choice: .init(id: .global(.recentlyAdded), title: "", isProviderDefault: false),
                      source: .home(.init(kind: .recentlyAdded, items: []))),
                accounts: accounts, visibility: visibility, libraries: libraries,
                identitySources: identitySources, recommendationScope: recommendationScope,
                allowHiddenSource: true, isCurrent: isCurrent
            ) : nil
            func pager(expanded: Bool) -> HomeContentPager {
                let session = HomeContentPageLoader.Session(
                    accounts: accounts, visibility: visibility, recommendationScope: recommendationScope,
                    expandsRecentlyAdded: expanded, identitySources: identitySources, homeSnapshot: homeSnapshot
                )
                return HomeContentPager(
                    sources: sources, serverInfo: accounts.sourceServerInfo(),
                    identitySources: { verifiedHistory ? [] : identitySources($0) }
                ) { source, start, limit in
                    if !expanded, source.home == .recentlyAdded, let recent {
                        return try await recent.page(start: start, limit: limit)
                    }
                    return try await session.load(source, start: start, limit: limit)
                }
            }
            let admitted = !sources.isEmpty && visibility.isHomeRowVisible(row.choice)
            let preview: [MediaItem]
            if sources == section.sources, !verifiedHistory,
               case let .library(shelf) = row.source,
               !readsList || showsCatalog || shelf.section.items.allSatisfy(\.locallyValidatedPlayableSource) {
                preview = shelf.section.items
            } else {
                // A merged preview cannot be attributed to just the remaining sources.
                preview = []
            }
            return renewable(HomeRowBrowseModel(
                title: definition.title, localizedTitle: definition.localizedTitle, style: .poster,
                snapshot: preview, contentPager: pager(expanded: false),
                expandedContentPager: sources.contains { $0.expandsForSavedQuery(in: accounts) } ? pager(expanded: true) : nil,
                watchlistDates: definition.usesWatchlistDates,
                query: definition.query, trackerOnly: trackerOnly, isCurrent: {
                    admitted && isCurrent() && (!readsList || (listContext?.isCurrent() == true
                        && (!showsCatalog || listContext?.allowsDiscovery() == true)))
                }
            ))
        }
        var loaders: [HomeRowBrowseModel.PageLoader] = []
        var completeShelves: [Int: HomeRowBrowseModel.ShelfLoader] = [:]
        var snapshot: [MediaItem] = []
        var title = row.choice.title
        var localizedTitle = row.choice.localizedTitle
        var titleSuffix: String?
        var style: LibrarySection.Style = .poster
        var mergesSources = false
        var isRecentlyAdded = false
        var watchlistDates = false
        var isContinueWatching = false
        var isNextUp = false

        let isWatchHistory = row.isWatchHistoryRow
        func append(
            accountID: String, libraryID: String? = nil, history: Bool = false,
            recentlyAdded: Bool = false, feed: HomeContentSource.Feed? = nil,
            snapshotLoader: HomeRowBrowseModel.ShelfLoader? = nil,
            fetch: @escaping @Sendable (any MediaProvider, Int, Int) async throws -> HomeRowPage
        ) {
            @Sendable func admit(_ items: [MediaItem], provider: any MediaProvider) async throws -> [MediaItem] {
                let items = recentlyAdded && visibility.hideWatchedRecentlyAdded
                    ? try await provider.recentlyAddedWatchState(items) : items
                let pending = isWatchHistory && provider.trackerWatchHistory?.enabled != true ? await pendingWatchMutations() : []
                let overlay = HomeViewModel.PendingHistory(pending)
                return items.map { $0.taggingSource(accountID).taggingLibrary($0.libraryID ?? libraryID) }
                    .filter { (history || $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled)) && !overlay.dismisses($0) }
            }
            let provider = accounts.first(where: { $0.account.id == accountID })?.provider
            var full = snapshotLoader
            if recentlyAdded, let feed, let libraryID, visibility.isEnabled("\(accountID):\(libraryID)") {
                full = (provider as? any HomeGroupedRecentShelfProviding)?.completeRecentShelf(in: libraryID, feed: feed)
            }
            if let fetchAll = full, let provider {
                completeShelves[loaders.count] = {
                    guard recommendationScope?.isActive != false else { throw CancellationError() }
                    return try await HomeRecommendationScope.$current.withValue(recommendationScope) {
                        try await admit(fetchAll(), provider: provider)
                    }
                }
            }
            loaders.append { start, limit in
                guard let account = accounts.first(where: { $0.account.id == accountID }) else {
                    throw AppError.notFound
                }
                guard recommendationScope?.isActive != false else { throw CancellationError() }
                let page = try await HomeRecommendationScope.$current.withValue(recommendationScope) {
                    try await fetch(account.provider, start, limit)
                }
                let items = try await admit(page.items, provider: account.provider)
                return HomeRowPage(items: items, nextOffset: page.nextOffset)
            }
        }

        switch row.source {
        case .home(let home):
            snapshot = home.items
            isContinueWatching = home.kind == .continueWatching
            if trackerOnly, isContinueWatching {
                let session = HomeContentPageLoader.Session(accounts: accounts, visibility: visibility,
                    recommendationScope: recommendationScope, identitySources: identitySources, homeSnapshot: homeSnapshot)
                loaders.append { start, limit in
                    try await session.load(.init(home: .continueWatching), start: start, limit: limit)
                }
            }
            watchlistDates = home.kind == .watchlist
            if home.kind == .recentlyAdded {
                style = .poster.forMediaGroup(snapshot)
                mergesSources = true
                isRecentlyAdded = true
                for account in accounts {
                    let hasDisabledLibraries = visibility.disabledKeys.contains { $0.hasPrefix(account.account.id + ":") }
                    let known = libraries.filter { $0.accountID == account.account.id }
                    @Sendable func allowedLibraries() async throws -> [String]? {
                        if !known.isEmpty {
                            return known.filter { !$0.library.isMusic && visibility.isEnabled($0.key) }.map(\.library.id)
                        }
                        let discovered = try await account.provider.libraries()
                        return discovered.isEmpty && !hasDisabledLibraries ? nil : discovered.filter {
                            !$0.isMusic && visibility.isEnabled("\(account.account.id):\($0.id)")
                        }.map(\.id)
                    }
                    @Sendable func scoped(_ items: [MediaItem], to libraries: [String]?) -> [MediaItem] {
                        guard let libraries else { return items }
                        let allowed = Set(libraries)
                        return items.filter { $0.libraryID.map(allowed.contains) ?? true }
                    }
                    var full: HomeRowBrowseModel.ShelfLoader?
                    if let native = account.provider as? any HomeLatestSnapshotProviding {
                        full = {
                            let allowed = try await allowedLibraries()
                            if allowed?.isEmpty == true { return [] }
                            return try await scoped(native.latestSnapshot(inLibraries: allowed), to: allowed)
                        }
                    }
                    append(accountID: account.account.id, recentlyAdded: true, snapshotLoader: full) {
                        provider, start, limit in
                        let allowed = try await allowedLibraries()
                        if allowed?.isEmpty == true { return .init(items: [], nextOffset: nil) }
                        let page = try await provider.homeRowPage(
                            .latest(libraryIDs: allowed), startIndex: start, limit: limit
                        )
                        return .init(items: scoped(page.items, to: allowed), nextOffset: page.nextOffset)
                    }
                }
            }
        case .library(let libraryRow):
            let section = libraryRow.section
            isContinueWatching = section.id == "continueWatching"
                || row.choice.serverRow?.section.kind == .continueWatching
            isNextUp = section.id == "nextUp" || row.choice.serverRow?.section.kind == .nextUp
            // Collection-cover shape reflects its artwork and cover preference,
            // not the special presentation of a history or collection-member rail.
            if CollectionCoverLayout.isCollectionGroup(section.items) {
                style = section.style
            } else if section.id != "continueWatching" {
                // The Home rail's explicit shape does not change its destination grid.
                style = .poster.forMediaGroup(section.items)
            }
            title = section.title
            localizedTitle = section.localizedTitle
            titleSuffix = section.localizedTitleSuffix
            snapshot = section.items
            if let server = row.choice.serverRow {
                isRecentlyAdded = server.section.kind == .recentlyAdded
                let excluded = visibility.excludedLibraryIDs(for: server.accountID)
                let feed = accounts.first { $0.account.id == server.accountID }.map {
                    TrackerHistoryFeed(provider: $0.provider, accountID: server.accountID)
                }
                append(accountID: server.accountID, libraryID: server.section.libraryID,
                       history: server.section.isAccountWideHistory,
                       recentlyAdded: isRecentlyAdded, feed: .server(server.section)) { provider, start, limit in
                    try await provider.viewerHomeRowPage(
                        .server(
                            server.section, excludedLibraryIDs: server.section.isAccountWideHistory ? [] : excluded,
                            anchorIDs: section.items.map(\.id), browseID: section.browseID
                        ),
                        accountID: server.accountID, startIndex: start, limit: limit, trackerExclusions: excluded,
                        traversal: feed ?? TrackerHistoryFeed(provider: provider, accountID: server.accountID)
                    )
                }
            } else if let library = row.choice.library {
                if section.id == LibraryHomeRowKind.recentlyAdded.rawValue {
                    isRecentlyAdded = true
                    append(accountID: library.accountID, libraryID: library.library.id, recentlyAdded: true,
                           feed: .recommendation(sectionID: section.id, kind: library.library.kind)) {
                        provider, start, limit in
                        try await provider.libraryRecentlyAddedPage(
                            in: library.library.id, kind: library.library.kind, startIndex: start, limit: limit
                        )
                    }
                } else if section.id == LibraryHomeRowKind.nextUp.rawValue {
                    let feed = accounts.first { $0.account.id == library.accountID }.map {
                        TrackerHistoryFeed(provider: $0.provider, accountID: library.accountID)
                    }
                    append(accountID: library.accountID, libraryID: library.library.id) { provider, start, limit in
                        try await provider.viewerHomeRowPage(
                            .nextUp(libraryID: library.library.id), accountID: library.accountID, startIndex: start, limit: limit,
                            trackerExclusions: visibility.excludedLibraryIDs(for: library.accountID),
                            traversal: feed ?? TrackerHistoryFeed(provider: provider, accountID: library.accountID)
                        )
                    }
                } else if trackerOnly, section.id == "continueWatching",
                          let account = accounts.first(where: { $0.account.id == library.accountID }) {
                    let feed = TrackerHistoryFeed(provider: account.provider, accountID: library.accountID)
                    append(accountID: library.accountID, libraryID: library.library.id) { _, start, limit in
                        let rows = try await feed.items(.resume, inLibraries: [library.library.id])
                        return .prefix(rows, startIndex: start, limit: limit)
                    }
                } else if let browseID = section.browseID {
                    append(accountID: library.accountID, libraryID: library.library.id) { provider, start, limit in
                        try await provider.homeRowPage(
                            .recommendation(
                                libraryID: library.library.id, kind: library.library.kind, browseID: browseID,
                                anchorIDs: section.items.map(\.id)
                            ),
                            startIndex: start, limit: limit
                        )
                    }
                }
            }
        case let .releases(releases):
            snapshot = releases.map(\.item)
            style = .landscape
        case .liveTV:
            break
        }
        let mergeSources = mergesSources
        let hidesWatched = isRecentlyAdded && visibility.hideWatchedRecentlyAdded
        let curatesProgress = isContinueWatching
        let verifiedPagingOnly = trackerOnly && (isContinueWatching || isNextUp)
        if verifiedPagingOnly { snapshot = [] }
        if curatesProgress { snapshot = snapshot.filter(ContinueWatchingPolicy.admits) }
        let serverInfo = accounts.sourceServerInfo()
        if let sourceAccount = row.choice.serverRow?.accountID ?? row.choice.library?.accountID,
           !loaders.isEmpty, !accounts.contains(where: { $0.account.id == sourceAccount }) {
            snapshot = []
        }
        let isAdmitted = (allowHiddenSource || visibility.isHomeRowVisible(row.choice))
            && row.choice.library.map { visibility.isEnabled($0.key) } != false
        return renewable(HomeRowBrowseModel(
            title: title, localizedTitle: localizedTitle, titleSuffix: titleSuffix,
            style: style,
            snapshot: snapshot, loaders: loaders, completeShelves: completeShelves,
            snapshotProvider: verifiedPagingOnly ? nil : snapshotProvider,
            watchlistDates: watchlistDates, preservesNextUpSuggestions: isContinueWatching || isNextUp,
            trackerOnly: trackerOnly, isCurrent: { isAdmitted && isCurrent() }
        ) { groups in
            let items = mergeSources ? MediaItemMerger.merge(
                HomeAggregator.interleave(groups), serverInfo: { serverInfo[$0] },
                identitySources: { verifiedPagingOnly ? [] : identitySources($0) }
            ) : groups.flatMap { $0 }
            return items.filter {
                (!hidesWatched || !HomeRecentlyAddedPolicy.isWatched($0))
                    && (!curatesProgress || ContinueWatchingPolicy.admits($0))
            }
        })
    }
}
