#if os(macOS)
import CoreModels
import CryptoKit
import Foundation
import HeroKit
import HomeBrowseKit
import Observation

extension MacLibrary {
    var serverFeedAccounts: [ResolvedAccount] {
        customRowAccounts.filter { source($0.account.id)?.hasServerGrant == true }
    }
}

@MainActor @Observable
final class MacHomeFeeds {
    var recent: [MediaItem] = []
    var continuing: [MediaItem] = []
    private var confirmedRequest: MacLibrary.HomeRequest?
    private var confirmedTracker: String?
    private var confirmedHistory: [MediaItem]?
    private(set) var accessDenied = false

    func confirmedWatching(in root: MacLibrary) -> [MediaItem]? {
        guard !refreshing, root.active, confirmedRequest == root.homeRequest,
              confirmedTracker == root.playback.trackerWatchHistory.exportScope else { return nil }
        return confirmedHistory
    }

    private(set) var watchlist: [MediaItem]?
    private(set) var watchlistFailed = false
    @ObservationIgnored private var watchlistRevision: UUID?
    private(set) var rowFailures: [HomeRowKind: AppError] = [:]
    private(set) var snapshotRevision = UUID()
    var releaseRevision = UUID()
    private(set) var mdbListRevision = UUID()
    private(set) var nextMDBListRefresh: Date?

    func noteMDBListLoad(now: Date = Date()) {
        if nextMDBListRefresh == nil {
            nextMDBListRefresh = now.addingTimeInterval(MDBListHomeContext.refreshInterval)
        }
    }

    func refreshMDBListsIfDue(at deadline: Date, now: Date = Date()) {
        guard deadline == nextMDBListRefresh, deadline <= now else { return }
        nextMDBListRefresh = nil
        mdbListRevision = UUID()
    }

    private(set) var loadingRows = Set<HomeRowKind>()
    private(set) var heroMutations: [MediaItemMutation] = []
    private(set) var heroFreshness: HeroFreshnessSnapshot?
    let heroRefresh = HeroFreshnessRefreshDriver()
    @ObservationIgnored private var exposureStore: HomeContentStore?
    @ObservationIgnored private var preparedRevision: Int?

    func prepareExposureHistory(in root: MacLibrary) async {
        let revision = heroRefresh.revision
        guard root.active, preparedRevision != revision else { return }
        let store = HomeContentStore(namespace: root.viewer.namespace, directory: cacheDirectory)
        let history = await HomeContentPrewarmer.shared.exposureHistory(for: store)
        guard root.active, !Task.isCancelled, preparedRevision != revision, heroRefresh.revision == revision else { return }
        preparedRevision = revision
        exposureStore = store
        let seed = heroFreshness?.sessionSeed ?? .random(in: .min ... .max)
        heroFreshness = HeroFreshnessSnapshot(history: history, sessionSeed: seed)
    }

    func recordExposure(_ item: MediaItem) async {
        guard let exposureStore else { return }
        await HomeContentPrewarmer.shared.recordExposure(item, in: exposureStore)
    }

    private var generation: UUID?
    var refreshing: Bool { generation != nil }
    @ObservationIgnored var cacheDirectory: URL?
    @ObservationIgnored private var previousHistory: [String: [MediaItem]] = [:]
    @ObservationIgnored private var lastVisibility: HomeLibraryVisibility?

    func invalidateHistory() {
        confirmedHistory = nil
        generation = nil
        heroMutations = []
        previousHistory = [:]
        continuing = []
        recent = []
    }

    func updateWatchlist(from runtime: MacTrackerRuntime) {
        guard runtime.authorized, runtime.isUniversalWatchlistPresentationReady else { return }
        let items = runtime.resolvedUniversalWatchlistItems(candidates: recent + continuing)
        watchlist = runtime.rehydratedPersistedArtwork(items)
        watchlistFailed = runtime.universalWatchlistNativeView.bucketsByDestinationID.values.contains(where: \.isStale)
    }

    func retire() {
        nextMDBListRefresh = nil
        confirmedHistory = nil
        generation = nil
        exposureStore = nil
        heroFreshness = nil
        previousHistory = [:]
        recent = []
        continuing = []
        watchlist = nil
        watchlistRevision = nil
        watchlistFailed = false
    }

    func loadWatchlist(in root: MacLibrary) async {
        let revision = root.revision
        guard root.active, !Task.isCancelled else { return }
        if watchlistRevision == revision, ([root] + root.additional).allSatisfy(\.authorized) { return }
        watchlistRevision = nil
        do {
            let result = try await root.combinedWatchlist()
            guard root.active, !Task.isCancelled, revision == root.revision else { return }
            watchlist = result.value
            watchlistFailed = !result.failures.isEmpty
            if !watchlistFailed { watchlistRevision = revision }
        } catch {
            guard root.active, !Task.isCancelled, revision == root.revision else { return }
            watchlist = nil
            watchlistFailed = true
        }
    }

    func recordPlayback(_ item: MediaItem, owner: MacLibrary) {
        let account = owner.resolvedAccount
        let scope = WatchMutationServerScope(profileID: owner.profileID, resolvedAccounts: [account])
        guard let identity = scope.accounts.first, !item.isExtra else { return }
        ContinueWatchingOrigin.record(item.taggingSource(owner.account.id), viewer: identity,
                                       namespace: owner.viewer.namespace, defaults: owner.viewer.defaults)
    }

    private func aggregator(_ rows: Set<HomeRowKind>, accounts: [ResolvedAccount], viewer: MacViewer) -> HomeAggregator {
        var loader = HomeAggregator(globalRows: rows)
        if rows.contains(.continueWatching), accounts.count > 1 {
            loader.historyOrigin = ContinueWatchingOrigin(namespace: viewer.namespace, accounts: accounts, defaults: viewer.defaults)
        }
        return loader
    }

    func snapshot(_ kind: HomeRowKind, in root: MacLibrary, visibility: HomeLibraryVisibility) async throws -> FanoutResult<[MediaItem]> {
        let accounts = root.serverFeedAccounts
        let revision = root.revision
        let result = await aggregator([kind], accounts: accounts, viewer: root.viewer)
            .feeds(from: accounts, visibility: visibility)
        let mutations = kind == .continueWatching ? await root.trackers?.pendingHomeMutations() ?? [] : []
        try Task.checkCancellation()
        guard root.active, root.revision == revision, accounts.allSatisfy({ root.source($0.account.id)?.authorized == true })
        else { throw AppError.accessRestricted }
        let items = kind == .continueWatching ? reconciled(result.content.continueWatching, with: mutations)
            : result.content.recentlyAddedCandidates ?? result.content.latest
        return FanoutResult(value: items, failures: result.sourceFailures[kind] ?? [:], pending: [])
    }

    private func reconciled(_ items: [MediaItem], with mutations: [WatchMutation]) -> [MediaItem] {
        guard !mutations.isEmpty else { return items }
        let history = HomePendingHistory(mutations)
        return HomeAggregator.sortedByRecency(items.compactMap(history.resume).filter(ContinueWatchingPolicy.admits))
    }

    func refresh(_ root: MacLibrary) async {
        guard root.active, !Task.isCancelled else { return }
        root.home.prepareRowDay()
        let id = UUID()
        generation = id
        defer { if generation == id { generation = nil } }
        let request = root.homeRequest
        confirmedHistory = nil
        let tracker = root.playback.trackerWatchHistory.exportScope
        let history = root.playback.trackerWatchHistory
        let refresh = history.enabled ? history.diagnosticRefresh : nil
        let start = ContinuousClock.now
        let revision = history.revision
        var reportedHistory = false
        defer {
            if let refresh, !reportedHistory {
                LibraryDiagnosticJournal.shared.recordContinuing(
                    generation != id || history.revision != revision ? .superseded : .cancelled,
                    refresh: refresh, since: start
                )
            }
        }
        let visibility = root.home.visibility
        let owners = [root] + root.additional
        let authorizedOwners = owners.filter(\.authorized)
        let completeRoster = authorizedOwners.count == owners.count && !root.unavailableSource
        let accounts = authorizedOwners.filter(\.hasServerGrant).map(\.resolvedAccount)
        if !completeRoster {
            let allowed = Set(accounts.map(\.account.id))
            for owner in owners where !allowed.contains(owner.account.id) { owner.libraries = [] }
            previousHistory = previousHistory.filter { allowed.contains($0.key) }
            continuing.removeAll { !$0.belongsToHomeAccounts(allowed) }
            recent.removeAll { !$0.belongsToHomeAccounts(allowed) }
        }
        let store = completeRoster && !root.playback.trackerWatchHistory.enabled
            ? launchStore(root, accounts: accounts, request: request) : nil
        root.failure = nil
        var rows: Set<HomeRowKind> = [.libraries]
        if request.history { rows.insert(.continueWatching) }
        else { continuing = []; previousHistory = [:] }
        if request.recent { rows.insert(.recentlyAdded) }
        else { recent = [] }
        var loader = aggregator(rows, accounts: accounts, viewer: root.viewer)
        loadingRows = root.loaded ? [] : rows
        defer { if generation == id { loadingRows = [] } }
        if root.hero.effectiveSettings.isActive, heroFreshness == nil {
            await prepareExposureHistory(in: root)
            guard isCurrent(id, root, request) else { return }
        }
        if lastVisibility == visibility { loader.previousHistory = previousHistory }
        if !root.loaded, let store {
            let cached = await HomeContentPrewarmer.shared.rows(from: store)
            guard isCurrent(id, root, request), owners.allSatisfy(\.authorized) else { return }
            if let cached { restore(cached, in: root, accounts: accounts, request: request) }
        }
        let result = await loader.feeds(from: accounts, visibility: visibility) {
            [weak self, weak root] update in
            guard let self, let root else { return }
            await self.publish(update, id: id, root: root, request: request, visibility: visibility)
        }
        guard isCurrent(id, root, request) else { return }
        let authorized = completeRoster && owners.allSatisfy(\.authorized)
        let denied = result.sourceFailures.values.contains { $0.values.contains(where: \.deniesLibraryAccess) }
        accessDenied = denied || !authorized
        if !accessDenied, !history.isRecentPreview, request.history, result.sourceFailures[.continueWatching]?.isEmpty != false,
           result.failures[.continueWatching] == nil, result.sourceHistory != nil {
            confirmedTracker = tracker
            confirmedRequest = request
            confirmedHistory = continuing
        }
        rowFailures = result.failures
        if let refresh {
            reportedHistory = true
            LibraryDiagnosticJournal.shared.recordContinuing(.home(
                revision: revision, accounts: accounts.count, continuing: continuing.count,
                failed: accessDenied || result.failures[.continueWatching] != nil || result.sourceFailures[.continueWatching]?.isEmpty == false
            ), refresh: refresh, since: start)
        }
        if !authorized || !result.failures.isEmpty { root.failure = "Some server rows couldn’t load." }
        if accessDenied || result.sourceHistory == nil { previousHistory = [:] }
        snapshotRevision = UUID()
        root.loaded = true
        guard let store else { return }
        if denied || !authorized {
            await HomeContentPrewarmer.shared.replaceRows(nil, in: store)
        } else if result.failures.isEmpty {
            let content = HomeContent(latest: result.content.latest, libraries: result.content.libraries,
                                      recentlyAddedCandidates: result.content.recentlyAddedCandidates)
            await HomeContentPrewarmer.shared.replaceRows(content, in: store)
        }
    }

    private func isCurrent(_ id: UUID, _ root: MacLibrary, _ request: MacLibrary.HomeRequest) -> Bool {
        !Task.isCancelled && generation == id && root.active && root.homeRequest == request
    }

    private func publish(_ update: HomeAggregator.Progress, id: UUID, root: MacLibrary, request: MacLibrary.HomeRequest,
                         visibility: HomeLibraryVisibility) async {
        guard isCurrent(id, root, request) else { return }
        let mutations = await root.trackers?.pendingHomeMutations() ?? []
        guard isCurrent(id, root, request) else { return }
        heroMutations = mutations.sorted { $0.capturedAt < $1.capturedAt }.compactMap(MediaItemMutation.init(watchMutation:))
        loadingRows.formIntersection(update.loadingRows)
        let denied = Set(update.sourceFailures.values.flatMap { $0.compactMap { $0.value.deniesLibraryAccess ? $0.key : nil } })
        if !denied.isEmpty { accessDenied = true }
        var allowed = Set<String>()
        for owner in [root] + root.additional {
            let key = owner.account.id
            guard owner.hasServerGrant, !denied.contains(key), owner.authorized else { owner.libraries = []; continue }
            allowed.insert(key)
            if let libraries = update.inventories[key] {
                if owner.libraries != libraries { owner.libraries = libraries }
            } else if update.sourceFailures[.libraries]?[key] != nil { owner.libraries = [] }
        }
        if request.history {
            if update.sourceHistory != nil || !update.loadingRows.contains(.continueWatching) {
                previousHistory = update.sourceHistory?.filter { allowed.contains($0.key) } ?? [:]
                lastVisibility = visibility
                let items = update.content.continueWatching.filter { $0.belongsToHomeAccounts(allowed) }
                continuing = reconciled(items, with: mutations)
                if update.sourceHistory != nil, !root.playback.trackerWatchHistory.isRecentPreview {
                    DroppedShowsModel.shared.noteServerWatches(items)
                }
            } else if !denied.isEmpty {
                previousHistory = previousHistory.filter { allowed.contains($0.key) }
                continuing.removeAll { !$0.belongsToHomeAccounts(allowed) }
            }
        }
        let candidates = update.content.recentlyAddedCandidates ?? update.content.latest
        if request.recent, !candidates.isEmpty || !update.loadingRows.contains(.recentlyAdded) || !denied.isEmpty {
            recent = candidates.filter { $0.belongsToHomeAccounts(allowed) }
        }
    }

    private func launchStore(_ root: MacLibrary, accounts: [ResolvedAccount], request: MacLibrary.HomeRequest) -> HomeContentStore? {
        guard let cacheDirectory, !accounts.isEmpty else { return nil }
        let scope = accounts.map(LibraryInventoryStore.shared.scope) + [String(request.hideWatched)] + request.disabled.sorted()
        let key = scope.map { "\($0.utf8.count):\($0)" }.joined()
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return HomeContentStore(namespace: root.viewer.namespace, directory: cacheDirectory, validationScope: digest)
    }

    private func restore(_ content: HomeContent, in root: MacLibrary, accounts: [ResolvedAccount], request: MacLibrary.HomeRequest) {
        let providers = Dictionary(uniqueKeysWithValues: accounts.map { ($0.account.id, $0.provider) })
        let allowed = Set(providers.keys)
        for owner in [root] + root.additional where owner.libraries.isEmpty {
            owner.libraries = content.libraries.filter { $0.accountID == owner.account.id }.map { entry in
                var library = entry.library
                if let url = library.imageURL, owner.provider.ownsPersistedImageURL(url) {
                    library.imageURL = owner.provider.reauthenticatedImageURL(url, maxWidth: 400)
                }
                return library
            }
        }
        if request.recent {
            recent = (content.recentlyAddedCandidates ?? content.latest).filter {
                $0.belongsToHomeAccounts(allowed) && $0.isVisibleOnHome(isLibraryVisible: root.home.isEnabled)
            }.map { $0.restoringArtwork(using: providers) }
        }
    }
}
#endif
