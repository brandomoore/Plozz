#if os(macOS)
import CoreModels
import Foundation

/// Layout and name changes redraw existing results without restarting a traversal.
struct MacCustomRowRequest: Hashable {
    let owner: ObjectIdentifier
    let revision: UUID
    let snapshot: UUID?
    let libraries: [String]
    let disabled: Set<String>
    let sources: [HomeContentSource]
    let query: HomeContentQuery
    let hidesWatched: Bool
    let mergesNextUp: Bool

    @MainActor
    init(library: MacLibrary, section: CollectionSection) {
        owner = ObjectIdentifier(library)
        revision = library.revision
        snapshot = section.sources.contains { $0.home == .continueWatching || $0.home == .recentlyAdded }
            ? library.customRowSnapshotRevision : nil
        libraries = library.homeLibraries.map(\.key)
        disabled = library.home.visibility.disabledKeys
        sources = section.sources
        query = section.query
        hidesWatched = library.home.visibility.hideWatchedRecentlyAdded
        mergesNextUp = library.home.visibility.mergesNextUpRows
    }
}

extension MacLibrary {
    var customRowAccounts: [ResolvedAccount] {
        guard active else { return [] }
        return ([self] + additional).compactMap { owner in
            guard owner.provider.kind != .subsonic, owner.authorized else { return nil }
            return ResolvedAccount(account: owner.account, provider: owner.provider)
        }
    }

    func supportsCustomRowSource(_ source: HomeContentSource, accounts: [ResolvedAccount]) -> Bool {
        guard active, source.isAvailable(accounts: accounts, visibility: home.visibility) else { return false }
        switch source.feed {
        case .home(.continueWatching), .home(.recentlyAdded): return true
        case .home(.watchlist): return accounts.contains { $0.provider is any WatchlistProviding }
        case .home(.upcoming), .home(.comingSoon), .server: return false
        default: break
        }
        guard let account = accounts.first(where: source.matches),
              let owner = self.source(account.account.id) else { return false }
        let capabilities = (account.provider as? any CapabilityReporting)?.capabilities ?? .videoOnly
        if source.libraryID == nil, case .collection = source.feed {
            return capabilities.contains(.personalCollections)
        }
        guard let entry = owner.accountLibraries.first(where: { $0.library.id == source.libraryID }),
              home.isVisibleOnHome(entry), !entry.library.isMusic, !entry.isRetiredCollectionShortcut,
              entry.library.kind != .collection, entry.library.kind != .playlist else { return false }
        switch source.feed {
        case .collection, .playlist:
            guard entry.library.kind == .movie || entry.library.kind == .series else { return false }
            return capabilities.contains(source.collection == nil ? .videoPlaylists : .libraryCollections)
        case .library(let kind): return kind == entry.library.kind
        case .recommendation(let id, let kind):
            let row = LibraryHomeRowKind(rawValue: id) ?? .hubs
            return kind == entry.library.kind && LibraryHomeRowKind.available(for: entry).contains(row)
        case .home, .server: return false
        }
    }

    func customRowSources(for section: CollectionSection) -> [HomeContentSource] {
        let accounts = customRowAccounts
        return section.sources.filter { supportsCustomRowSource($0, accounts: accounts) }
    }

    func customRowPager(for section: CollectionSection, expanded: Bool = false) throws -> MacCustomRowPager {
        try MacCustomRowPager(library: self, section: section, expanded: expanded)
    }

    func customRowPage(for section: CollectionSection, limit: Int) async throws -> (items: [MediaItem], partial: Bool) {
        let page = try await customRowPager(for: section).loadNext(limit: limit)
        return (page.items, page.partial)
    }
}

/// A single preview or See All traversal. The shared pager owns source cursors,
/// interleaving and deduplication; pages returned to the grid are cumulative.
@MainActor
final class MacCustomRowPager {
    private let scope: Scope
    private let pager: HomeContentPager
    private let session: HomeContentPageLoader.Session
    private var failedSources = Set<HomeContentSource.ID>()
    private var continuing: Set<HomeContentSource.ID>
    var canRetry: Bool { !failedSources.isEmpty || !scope.incompleteSnapshots.isEmpty }
    private var sorted: [MediaItem]?
    private var displayed = 0

    fileprivate init(library: MacLibrary, section: CollectionSection, expanded: Bool) throws {
        let scope = try Scope(library: library, section: section)
        self.scope = scope
        continuing = Set(scope.sources.map(\.id))
        let session = HomeContentPageLoader.Session(
            accounts: scope.accounts, visibility: scope.visibility, cachesPages: !section.query.isDefault,
            expandsRecentlyAdded: expanded || !section.query.isDefault,
            homeSnapshot: { try await scope.snapshot($0) }
        )
        self.session = session
        let requests = library.customRowRequests
        pager = HomeContentPager(sources: scope.sources, serverInfo: scope.accounts.sourceServerInfo()) { source, start, limit in
            let load: @Sendable () async throws -> HomeRowPage = {
                try await scope.check(source)
                return try await session.load(source, start: start, limit: limit)
            }
            if source.home != nil && section.query.isDefault && !expanded { return try await load() }
            return try await requests.runUnlessCancelled(load)
        }
    }

    func loadNext(limit: Int, retry: Bool = false) async throws -> (items: [MediaItem], hasMore: Bool, partial: Bool) {
        guard (1...PageRequest.defaultLimit).contains(limit) else { throw AppError.invalidResponse }
        try scope.check()
        if scope.section.query.isDefault {
            let recovering = (retry || continuing.isEmpty) && canRetry
            let refresh = recovering ? scope.incompleteSnapshots : []
            let requested = recovering ? failedSources.union(refresh.map { HomeContentSource(home: $0).id }) : continuing
            if !refresh.isEmpty { await session.invalidateSnapshots(refresh) }
            let result = try await pager.loadNext(limit: limit, from: requested, refreshing: refresh)
            try scope.check()
            failedSources.subtract(requested)
            failedSources.formUnion(result.failures.keys)
            continuing = result.continuingSources.subtracting(failedSources)
            if result.items.isEmpty, continuing.isEmpty,
               let failure = scope.sources.compactMap({ result.failures[$0.id] }).first {
                throw failure
            }
            return (result.items, !continuing.isEmpty, scope.sources.count != scope.section.sources.count || canRetry)
        }
        // Sorts and filters need complete membership, never a sorted prefix.
        let items: [MediaItem]
        if let sorted {
            items = sorted
        } else {
            do {
                items = try await pager.load(limit: limit, query: scope.section.query,
                                             watchlistDates: scope.section.usesWatchlistDates).items
            } catch AppError.cancelled { throw CancellationError() }
            try scope.check()
            sorted = items
        }
        displayed = min(items.count, displayed + limit)
        return (Array(items.prefix(displayed)), displayed < items.count, false)
    }

    @MainActor
    private final class Scope {
        let library: MacLibrary
        let section: CollectionSection
        let accounts: [ResolvedAccount]
        let visibility: HomeLibraryVisibility
        let sources: [HomeContentSource]
        let revision: UUID
        let snapshotRevision: UUID?
        var incompleteSnapshots = Set<HomeGlobalRow>()

        init(library: MacLibrary, section: CollectionSection) throws {
            try Task.checkCancellation()
            let accounts = library.customRowAccounts
            guard !accounts.isEmpty else { throw AppError.unauthorized }
            let sources = section.sources.filter { library.supportsCustomRowSource($0, accounts: accounts) }
            guard !sources.isEmpty, section.query.isDefault || sources.count == section.sources.count else {
                throw AppError.notFound
            }
            self.library = library
            self.section = section
            self.accounts = accounts
            self.sources = sources
            visibility = library.home.visibility
            revision = library.revision
            snapshotRevision = sources.contains { $0.home == .continueWatching || $0.home == .recentlyAdded }
                ? library.customRowSnapshotRevision : nil
        }

        func check(_ source: HomeContentSource? = nil) throws {
            try Task.checkCancellation()
            let current = library.home.visibility
            let choice = HomeRowChoice(collectionSection: section)
            let saved = visibility.collectionSections.first { $0.id == section.id }
            let latest = current.collectionSections.first { $0.id == section.id }
            guard library.active, library.revision == revision,
                  snapshotRevision == nil || snapshotRevision == library.customRowSnapshotRevision,
                  current.disabledKeys == visibility.disabledKeys,
                  current.hideWatchedRecentlyAdded == visibility.hideWatchedRecentlyAdded,
                  current.separatesNextUp == visibility.separatesNextUp,
                  current.mergesNextUpRows == visibility.mergesNextUpRows,
                  current.isHomeRowVisible(choice) == visibility.isHomeRowVisible(choice),
                  latest?.sources == saved?.sources, latest?.query == saved?.query else { throw CancellationError() }
            let selected = source.map { [$0] } ?? sources
            guard selected.allSatisfy({ library.supportsCustomRowSource($0, accounts: accounts) }) else {
                throw AppError.accessRestricted
            }
            for account in accounts where selected.contains(where: { $0.home != nil || $0.matches(account) }) {
                guard library.source(account.account.id)?.authorized == true else { throw AppError.unauthorized }
            }
        }

        func snapshot(_ kind: HomeGlobalRow) async throws -> [MediaItem] {
            let items: [MediaItem]
            let failure: AppError?
            switch kind {
            case .continueWatching where library.homeRequest.history && !incompleteSnapshots.contains(kind):
                items = library.continuing
                failure = library.homeSnapshotFailures[kind]
            case .recentlyAdded where library.homeRequest.recent && !incompleteSnapshots.contains(kind):
                items = library.recent
                failure = library.homeSnapshotFailures[kind]
            case .continueWatching:
                // An unsaved draft can reference feeds that Home isn't loading.
                let result = try await library.historySnapshot(visibility)
                items = result.value.sorted { ($0.lastPlayedAt ?? .distantPast) > ($1.lastPlayedAt ?? .distantPast) }
                failure = result.failures.values.first
            case .recentlyAdded:
                let result = try await library.recentSnapshot(visibility)
                items = result.value
                failure = result.failures.values.first
            case .watchlist:
                let result = try await library.combinedWatchlist()
                items = result.value
                failure = result.failures.values.first
            case .comingSoon, .upcoming: throw AppError.notFound
            }
            try check()
            if let failure {
                if failure == .cancelled { throw CancellationError() }
                incompleteSnapshots.insert(kind)
                if items.isEmpty || !section.query.isDefault { throw failure }
            } else { incompleteSnapshots.remove(kind) }
            let ids = Set(accounts.map(\.account.id))
            guard items.allSatisfy({ item in
                item.sourceAccountID.map(ids.contains) == true
                    && item.additionalSourceAccountIDs.allSatisfy(ids.contains)
                    && item.sources.allSatisfy { ids.contains($0.accountID) }
                    && item.artworkSourceAccountIDsByURL.values.allSatisfy(ids.contains)
            }) else { throw AppError.unauthorized }
            guard kind == .recentlyAdded else { return items }
            return HomeRecentlyAddedPolicy.items(
                items.filter { $0.isVisibleOnHome(isLibraryVisible: visibility.isEnabled) },
                hideWatched: visibility.hideWatchedRecentlyAdded, limit: .max
            )
        }
    }
}
#endif
