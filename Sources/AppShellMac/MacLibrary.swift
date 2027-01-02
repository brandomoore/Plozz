#if os(macOS)
import CoreModels
import CoreNetworking
import CoreSecureStore
import FeatureAuthCore
import FeatureLiveTVCore
import FeatureMusicCore
import HeroKit
import HomeBrowseKit
import IPTVGuideRuntime
import MediaTransportCore
import MetadataKit
import ProviderIPTV
import ProviderJellyfin
import ProviderPlex
import ProviderShare
import ProviderSilo
import ProviderSubsonic
import ShareRuntimeCore
import SwiftUI
import TrackerRuntime

@MainActor
final class MacShares {
    let catalog: ShareCatalogCoordinator
    let transport: MediaShareTransportComposition
    let resolver: MediaTransportNetworkFileResolver
    let artwork = MacShareArtworkLifecycle()
    private var revision: UInt64 = 0
    var root: MacLibrary? {
        get { artwork.root }
        set { artwork.root = newValue }
    }

    init(store: AccountStore, metadata: MacMetadataRuntime? = nil) {
        catalog = ShareCatalogCoordinator(artworkCacheLifecycle: artwork,
                                          metadataComposition: metadata?.shareComposition ?? .init(),
                                          initialWorkScope: .paused)
        metadata?.catalog = catalog
        transport = .make(accountStore: store)
        resolver = transport.makeResolver(coordinator: catalog)
        var reporter = ShareScanReporter.noop
        reporter.scanChangedCatalog = { [weak self] id in
            Task { @MainActor in
                guard let root = self?.root, let owner = root.source(id), owner.authorized else { return }
                owner.catalogRevision = UUID()
                root.revision = UUID()
            }
        }
        Task { [catalog, reporter] in await catalog.configure(reporter: reporter) }
    }

    func scope(_ scope: MediaShareWorkScope) {
        revision += 1
        artwork.activate(scope)
        Task { [catalog, revision] in
            await catalog.setAutomaticWorkScope(scope, revision: revision)
        }
    }

    func retire(_ account: Account, removed: Bool) {
        artwork.retire(accountID: account.id, revision: account.credentialRevision)
        Task { [transport, catalog] in
            await transport.resolverRegistry.retire(accountID: account.id, credentialRevision: account.credentialRevision)
            if removed { await catalog.invalidate(accountKey: account.id) }
        }
    }
}

@MainActor @Observable
final class MacLibrary {
    let account: Account
    let plexGrant: MacPlexGrant?
    // A Plex Home viewer can use their cloud watchlist without a share on this server.
    var hasServerGrant: Bool {
        guard let plexGrant else { return true }
        return plexGrant.serverToken != nil
    }
    var resolvedAccount: ResolvedAccount {
        ResolvedAccount(account: plexGrant?.source ?? account, provider: provider,
                        plexHomeUserID: plexGrant?.user.id, credentialRevision: account.credentialRevision)
    }
    private let store: AccountStore
    var plexAccountToken: String? { store.plexAccountToken(for: account.id) }
    let shares: MacShares?
    var authorized: Bool {
        guard active, let current = store.sessionAccounts().first(where: { $0.id == account.id }) else { return false }
        return current.connectionScopeKey == (plexGrant?.source ?? account).connectionScopeKey && store.token(for: account.id) != nil
    }
    let provider: any MediaProvider
    let viewer: MacViewer
    var sourceName: String {
        sourceDisplayName(enrolledName: discoveredSource?.name)
    }
    func sourceDisplayName(enrolledName: String?) -> String {
        guard active, let profile = viewer.sourceProfile(), profile.id == profileID else {
            return enrolledName ?? account.server.name
        }
        return profile.sourceDisplayName(for: account, enrolledName: enrolledName)
    }
    var sourceLabel: String { "\(sourceName) · \(account.userName)" }
    var trackers: MacTrackerRuntime? { viewer.trackers }
    var universal: MacTrackerRuntime? {
        guard let trackers, trackers.runtimeFeatureFlags.isEnabled(.universalWatchlist) else { return nil }
        return trackers
    }
    private let activationID = UUID().uuidString
    var profileID: String { viewer.profileID }
    var home: HomeLibraryVisibilityModel { viewer.home }
    var editHomeRequested = false
    var watchlistBrowse: WatchlistBrowseModel { viewer.watchlistBrowse }
    var cards: CardStyleSettingsModel { viewer.cards }
    var hero: HeroSettingsModel { viewer.hero }
    let randomRolls = HeroRandomRollStore()
    let shelves = MacHomeShelves()
    let customRowRequests = ConcurrencyLimiter(limit: 3)
    let rowBrowsers = NSHashTable<HomeRowBrowseModel>.weakObjects()
    var playback: PlaybackSettingsModel { viewer.playback }
    var subtitles: SubtitleStyleModel { viewer.subtitles }
    let resolver = ManagedAuthenticatedHTTPResolver()
    let artwork: MacArtworkCache
    var musicHistoryRevision = 0
    @ObservationIgnored private var lastMusicLanding: (key: String, model: MusicLandingViewModel)?

    func musicLanding(for section: MediaLibrary) -> MusicLandingViewModel {
        let context = MusicContext(accounts: [resolvedAccount], visibleLibraryIDs: [account.id: [section.id]],
                                   profileID: profileID)
        if let lastMusicLanding, lastMusicLanding.key == context.landingCacheKey { return lastMusicLanding.model }
        // Keep only this viewer's latest landing in memory: cover URLs can contain server credentials.
        let model = MusicLandingViewModel(context: context)
        lastMusicLanding = (context.landingCacheKey, model)
        return model
    }

    var libraries: [MediaLibrary] = []
    var liveTV: ServerLiveTVAvailability? {
        didSet {
            initialLineup = nil
            if liveTV?.supportsPlayback != true {
                livePreview = nil
                discoveredSource = nil
                liveAuthorizationID = UUID().uuidString
            }
        }
    }
    @ObservationIgnored lazy var liveCatalog = MacLiveCatalog(root: self, preferences: viewer.liveTVPreferences)
    private(set) var liveAuthorizationID = UUID().uuidString
    private(set) var livePreview: ServerLiveTVCatalogSnapshot?
    private var discoveredSource: LiveTVServerSource?
    @ObservationIgnored private var initialLineup: (discovery: ServerLiveTVDiscovery, received: ContinuousClock.Instant)?
    private(set) var liveTVHidden = false
    private(set) var liveTVDiscoveryFailed = false
    private(set) var liveTVRevision = UUID()
    var liveTVChoices: [MacLibrary] {
        ([self] + additional).filter { $0.active && ($0.liveTVHidden || $0.liveTV?.supportsPlayback == true) }
    }
    var liveTVAccounts: [MacLibrary] {
        liveTVChoices.filter { !$0.liveTVHidden }
    }

    func showLiveTV(_ enabled: Bool, on owner: MacLibrary) throws {
        guard source(owner.account.id) === owner, owner.authorized, owner.provider is any ServerLiveTVProviding
        else { throw AppError.accessRestricted }
        var configuration = try viewer.liveTVSources.load()
        if let index = configuration.servers.firstIndex(where: { $0.accountID == owner.account.id }) {
            configuration.servers[index].isEnabled = enabled
        } else {
            configuration.servers.append(.init(id: LiveTVServerEnrollmentCoordinator.sourceID(accountID: owner.account.id),
                                               name: owner.account.server.name, accountID: owner.account.id, isEnabled: enabled))
        }
        do {
            try viewer.liveTVSources.save(configuration)
        } catch {
            // A failed write can still have committed the more restrictive suppression marker.
            owner.liveTV = nil
            liveTVRevision = UUID()
            throw error
        }
        owner.liveTVHidden = !enabled
        owner.liveTV = nil
        liveTVRevision = UUID()
    }

    func liveTVProvider() throws -> any ServerLiveTVProviding {
        guard let source = provider as? any ServerLiveTVProviding else { throw AppError.accessRestricted }
        _ = try liveSource()
        return source
    }

    func liveSource() throws -> LiveTVServerSource {
        guard authorized, !liveTVHidden, try !viewer.liveTVSuppression.suppressedAccountIDs().contains(account.id)
        else { throw AppError.accessRestricted }
        if let stored = try viewer.liveTVSources.load().servers.first(where: { $0.accountID == account.id }) {
            guard stored.isEnabled else { throw AppError.accessRestricted }
            return stored
        }
        return implicitLiveSource
    }

    private var implicitLiveSource: LiveTVServerSource {
        .init(id: LiveTVServerEnrollmentCoordinator.sourceID(accountID: account.id),
              name: account.server.name, accountID: account.id)
    }

    func reconcileLiveTVSources() {
        guard active else { return }
        let candidates = ([self] + additional).filter { $0.active && $0.provider is any ServerLiveTVProviding }
        do {
            let sources = try viewer.liveTVSources.load().servers
            let suppressed = try viewer.liveTVSuppression.suppressedAccountIDs()
            var changed = false
            for owner in candidates {
                let source = sources.first { $0.accountID == owner.account.id } ?? owner.implicitLiveSource
                let hidden = !source.isEnabled || suppressed.contains(owner.account.id)
                // Our own save posts the same notification. Don't cancel the discovery it just started.
                guard hidden != owner.liveTVHidden || owner.discoveredSource.map({ $0 != source }) == true else { continue }
                owner.liveTVHidden = hidden
                owner.liveTV = nil
                changed = true
            }
            if changed { retryLiveTVDiscovery() }
        } catch {
            for owner in candidates { owner.liveTV = nil }
            liveTVDiscoveryFailed = true
            liveTVRevision = UUID()
            PlozzLog.playback.error("Couldn’t recheck Live TV source preferences.")
        }
    }

    func guideDiscovery(refresh: Bool) async throws -> ServerLiveTVDiscovery {
        let source = try liveTVProvider()
        let initial = initialLineup
        initialLineup = nil
        if refresh { return try await source.discoverLiveTV(forceRefresh: true) }
        guard let liveTV, liveTV.supportsPlayback else { throw AppError.accessRestricted }
        if let initial, initial.received.duration(to: .now) < .seconds(60) { return initial.discovery }
        return ServerLiveTVDiscovery(liveTV)
    }

    func discoverLiveTV() async {
        let candidates = ([self] + additional).filter { $0.active && $0.provider is any ServerLiveTVProviding }
        guard !candidates.isEmpty, !Task.isCancelled else { return }
        let revision = liveTVRevision
        liveTVDiscoveryFailed = false
        do {
            let hidden = try viewer.hiddenLiveTVAccounts()
            for owner in candidates {
                owner.liveTVHidden = hidden.contains(owner.account.id)
                if owner.liveTVHidden || !owner.authorized { owner.liveTV = nil }
            }
        } catch {
            for owner in candidates { owner.liveTV = nil }
            liveTVDiscoveryFailed = true
            PlozzLog.playback.error("Couldn’t load Live TV source preferences.")
            return
        }
        let sources = candidates.filter { !$0.liveTVHidden && $0.liveTV == nil && $0.authorized }
        guard !sources.isEmpty else { return }
        let owners = Dictionary(uniqueKeysWithValues: sources.map { ($0.account.id, $0) })
        let preferences = viewer.liveTVPreferences
        struct Lineup: Sendable {
            let discovery: ServerLiveTVDiscovery
            let preview: ServerLiveTVCatalogSnapshot?
            let source: LiveTVServerSource
        }
        let result = await Fanout.run(sources: sources.map(\.account.id), fetch: { id -> Result<(String, Lineup), AppError> in
            guard !Task.isCancelled, let owner = owners[id] else { return .failure(.unauthorized) }
            do {
                let source = try await owner.liveSource()
                guard let provider = owner.provider as? any ServerLiveTVProviding else { return .failure(.accessRestricted) }
                let discovery = try await provider.discoverLiveTV(forceRefresh: false)
                var preview: ServerLiveTVCatalogSnapshot?
                if discovery.availability.supportsPlayback, let channels = discovery.channels {
                    do {
                        let selected = try HomeLiveTVCatalogProjection.serverPreview(
                            channels, source: source, preferences: preferences.load()
                        )
                        preview = .init(channels: selected, supportsGuide: discovery.availability.supportsGuide)
                    } catch is LiveTVPreferencesStoreError {
                        // Keep the guide reachable for recovery, but publish no unfiltered Home preview.
                        PlozzLog.playback.error("Couldn’t read Live TV channel preferences.")
                    }
                }
                return .success((id, Lineup(discovery: discovery, preview: preview, source: source)))
            } catch {
                if !Task.isCancelled { PlozzLog.playback.error("Couldn’t check server Live TV availability.") }
                return .failure((error as? AppError) ?? .invalidResponse)
            }
        }, merge: { Dictionary(uniqueKeysWithValues: $0) }, onProgress: { result in
            await MainActor.run {
                guard !Task.isCancelled, self.active, revision == self.liveTVRevision else { return }
                for (id, lineup) in result.value {
                    guard let owner = owners[id], owner.liveTV == nil, self.source(id) === owner else { continue }
                    do {
                        guard try owner.liveSource() == lineup.source else { throw AppError.accessRestricted }
                        let discovery = lineup.discovery
                        owner.liveTV = discovery.availability
                        owner.discoveredSource = lineup.source
                        owner.livePreview = lineup.preview
                        // Hand off one guide window at most. Never retain a large IPTV catalog on Home.
                        if discovery.availability.supportsPlayback, let channels = discovery.channels, channels.count <= 2_000 {
                            owner.initialLineup = (discovery, .now)
                        }
                    } catch {
                        self.liveTVDiscoveryFailed = true
                        PlozzLog.playback.error("Live TV access changed during discovery.")
                    }
                }
            }
        })
        guard !Task.isCancelled, active, revision == liveTVRevision else { return }
        if !result.failures.isEmpty { liveTVDiscoveryFailed = true }
    }

    func retryLiveTVDiscovery() {
        liveTVRevision = UUID()
    }
    let feeds = MacHomeFeeds()
    let upcoming: UpcomingFeedModel
    var releaseRequests: MacHomeReleaseRequests? {
        viewer.discovery?.releaseRequests
    }
    let homePresentation: LibraryPresentationSettingsModel
    var recent: [MediaItem] {
        get { feeds.recent }
        set { feeds.recent = newValue }
    }
    /// Continue Watching as shown: without the shows the viewer dropped.
    var continuing: [MediaItem] {
        get {
            let dropped = DroppedShowsModel.shared
            guard dropped.hasDroppedShows else { return feeds.continuing }
            return feeds.continuing.filter { !dropped.isDropped($0) }
        }
        set { feeds.continuing = newValue }
    }

    var homeHistory: [MediaItem]? {
        guard homeRequest.history, feeds.refreshing || !continuing.isEmpty ||
                (loaded && feeds.rowFailures[.continueWatching] == nil) else { return nil }
        return continuing
    }
    var failure: LocalizedStringResource?
    var loaded = false
    var revision = UUID() {
        didSet {
            invalidateWatchlist()
            for owner in additional { owner.invalidateWatchlist() }
        }
    }
    var catalogRevision = UUID()
    private var metadataUpdates: [String: (time: ContinuousClock.Instant, mutation: MediaItemMutation)] = [:]

    func recordRefresh(_ mutation: MediaItemMutation) {
        guard let fresh = mutation.refreshedMetadata, fresh.sourceAccountID == account.id else { return }
        metadataUpdates[fresh.id] = (.now, mutation)
    }

    func refreshedItem(_ item: MediaItem, since snapshot: ContinuousClock.Instant) -> MediaItem {
        guard let id = item.sourceAccountID, let owner = source(id), let update = owner.metadataUpdates[item.id],
              snapshot < update.time, discoveryScope.allows(accountID: id, libraryID: item.libraryID)
        else { return item }
        return update.mutation.applied(to: item)
    }
    private(set) var active = true
    private(set) var additional: [MacLibrary] = []
    private(set) var unavailableSource = false

    func include(_ accounts: ArraySlice<Account>, store: AccountStore, profileID: String, localState: DurableLocalStateStore?,
                 playlistDirectory: URL? = nil, grants: [String: MacPlexGrant] = [:]) {
        for account in accounts where source(account.id) == nil {
            do {
                additional.append(try MacLibrary(account: account, store: store, profileID: profileID, localState: localState,
                                                 playlistDirectory: playlistDirectory, viewer: viewer, shares: shares,
                                                 plexGrant: grants[account.id], artworkMemory: artwork.memory))
            } catch { unavailableSource = true }
        }
    }

    func source(_ id: String?) -> MacLibrary? {
        guard active else { return nil }
        if id == nil || id == account.id { return self }
        return additional.first { $0.active && $0.account.id == id }
    }

    func combined(favoritesOnly: Bool = false,
                  onResults: (@MainActor @Sendable ([MediaItem]) -> Void)? = nil,
                  _ fetch: @escaping @Sendable (any MediaProvider, String) async throws -> [MediaItem]) async throws -> FanoutResult<[MediaItem]> {
        guard active else { throw AppError.unauthorized }
        let eligible = ([self] + additional).filter { $0.provider.kind != .subsonic && (!favoritesOnly || $0.supportsFavorites) }
        let sources = eligible.filter(\.authorized)
        let ids = sources.map(\.account.id)
        let providers = Dictionary(uniqueKeysWithValues: sources.map { ($0.account.id, $0.provider) })
        let info = Dictionary(uniqueKeysWithValues: sources.map { library in
            let account = library.account
            return (account.id, SourceServerInfo(providerKind: account.server.provider, serverName: account.server.name,
                                                  accountName: account.userName, serverID: account.server.id))
        })
        let result = await Fanout.run(sources: ids, publication: onResults == nil ? .completeOnly : .progressive, fetch: { id -> Result<[MediaItem], AppError> in
            guard let provider = providers[id] else { return .failure(.unauthorized) }
            do { return .success(try await fetch(provider, id).map { $0.taggingSource(id) }) }
            catch { return .failure((error as? AppError) ?? .invalidResponse) }
        }, merge: { rows in
            let items = favoritesOnly ? HomeContentPager.interleave(rows) : rows.flatMap { $0 }
            return ids.count == 1 ? items : MediaItemMerger.merge(items, serverInfo: { info[$0] })
        }, onProgress: { snapshot in
            guard let onResults, !snapshot.isComplete, !snapshot.value.isEmpty, !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled, self.active, sources.allSatisfy(\.authorized) else { return }
                onResults(snapshot.value)
            }
        })
        try Task.checkCancellation()
        guard active, sources.allSatisfy(\.authorized) else { throw AppError.unauthorized }
        onResults?(result.value)
        var checked = result
        for source in eligible where !ids.contains(source.account.id) {
            checked.failures[source.account.id] = .unauthorized
        }
        return checked
    }
    private(set) var downloads: MacDownloads?

    func enableDownloads(profileID: String, store: DurableLocalStateStore,
                         isCurrent: @escaping @MainActor () -> Bool = { true }) throws {
        guard [.jellyfin, .emby, .plex, .silo, .mediaShare].contains(provider.kind) else { return }
        downloads = try MacDownloads(library: self, profileID: profileID, store: store, isCurrent: isCurrent)
    }

    let supportsEpisodeDismissal: Bool

    init(account: Account, store: AccountStore, http: any HTTPClient = URLSessionHTTPClient(),
         profileID: String = ProfileStore.defaultProfileID, localState: DurableLocalStateStore? = nil,
         playlistDirectory: URL? = nil, viewer: MacViewer? = nil, shares: MacShares? = nil,
         plexGrant: MacPlexGrant? = nil, artworkMemory: MacArtworkMemory? = nil) throws {
        artwork = MacArtworkCache(memory: artworkMemory)
        if let plexGrant {
            guard plexGrant.source == account, account.server.provider == .plex else { throw AppError.accessRestricted }
        }
        self.plexGrant = plexGrant
        let account = plexGrant?.viewerAccount ?? account
        self.account = account
        self.store = store
        self.shares = shares
        supportsEpisodeDismissal = account.server.provider != .jellyfin || localState != nil
        guard viewer == nil || viewer?.profileID == profileID else { throw AppError.accessRestricted }
        self.viewer = viewer ?? MacViewer(profileID: profileID)
        let namespace = self.viewer.namespace
        upcoming = UpcomingFeedModel(defaults: self.viewer.defaults, cache: .shared)
        upcoming.droppedShows = .shared
        DroppedShowsModel.shared.bind { [weak viewer = self.viewer] in viewer?.namespace }
        homePresentation = LibraryPresentationSettingsModel(
            store: LibraryPresentationSettingsStore(defaults: self.viewer.defaults, namespace: namespace)
        )
        let history = self.viewer.playback.trackerWatchHistory
        upcoming.trackerHistory = history
        let session = try plexGrant?.session ?? Self.session(for: account, store: store)
        switch account.server.provider {
        case .mediaShare:
            guard let shares else { throw AppError.invalidResponse }
            let local = LocalMediaContext(accountID: account.id, profileID: profileID,
                                          profileNamespace: namespace, serverUserID: account.userID)
            let factory = try shares.transport.makeSessionFactory(server: account.server, accountID: account.id,
                                                                   credentialRevision: account.credentialRevision)
            provider = ShareProvider(session: session, localMediaContext: local, trackerWatchHistory: history,
                                     credentialRevision: account.credentialRevision,
                                     sessionFactory: factory, catalogCoordinator: shares.catalog, durableLocalStateStore: localState)
        case .jellyfin, .emby:
            let local = LocalMediaContext(accountID: account.id, profileID: profileID,
                                          profileNamespace: namespace, serverUserID: account.userID)
            provider = JellyfinProvider(session: session, accountID: account.id,
                                        credentialRevision: account.credentialRevision, localMediaContext: local,
                                        trackerWatchHistory: history, durableStore: localState, http: http, hybridEngineEnabled: true,
                                        catalogSchedule: SeriesScheduleResolver.catalogEpisodes)
        case .plex:
            provider = PlexProvider(session: session, accountID: account.id,
                                    credentialRevision: account.credentialRevision,
                                    cloudTokenResolver: { plexGrant?.discoverToken ?? store.plexAccountToken(for: account.id) },
                                    trackerWatchHistory: history, http: http, hybridEngineEnabled: true,
                                    connectionRefresh: PlexProvider.connectionRefresh(for: session))
        case .silo:
            let context = ProviderResolutionContext(session: session, accountID: account.id,
                                                    credentialRevision: account.credentialRevision, trackerWatchHistory: history)
            provider = try SiloProvider(context: context, credentials: store, http: http)
        case .subsonic:
            provider = try SubsonicProvider(context: .init(session: session, accountID: account.id,
                                                          credentialRevision: account.credentialRevision))
        case .iptv:
            let local = LocalMediaContext(accountID: account.id, profileID: profileID,
                                          profileNamespace: namespace,
                                          serverUserID: account.userID)
            let context = ProviderResolutionContext(session: session, accountID: account.id,
                                                    credentialRevision: account.credentialRevision, localMediaContext: local,
                                                    trackerWatchHistory: history)
            provider = try IPTVProvider(context: context, durableStore: localState, cacheDirectory: playlistDirectory,
                                        guideIndex: IPTVAccountGuideIndex(context: context))
        }
        resolver.configure { [weak self] _ in
            guard let self, authorized else { throw AppError.unauthorized }
            return .init(provider: provider.kind, accountID: account.id,
                         credentialRevision: account.credentialRevision, baseURL: account.server.baseURL,
                         token: try plexGrant?.session.accessToken ?? Self.session(for: account, store: store).accessToken,
                         resourceResolver: provider as? any ProviderHTTPResourceResolving,
                         originProvider: provider as? any AuthenticatedHTTPOriginProviding,
                         connectionScopeKey: account.connectionScopeKey)
        }
    }

    static func session(for account: Account, store: AccountStore) throws -> UserSession {
        guard let token = store.token(for: account.id),
              store.loadAccounts().contains(where: { $0.connectionScopeKey == account.connectionScopeKey }) else {
            throw AppError.unauthorized
        }
        return account.session(token: account.server.provider == .mediaShare ? "" : token)
    }

    func deactivate() {
        active = false
        metadataUpdates.removeAll()
        lastMusicLanding = nil
        feeds.retire()
        upcoming.retire()
        liveTV = nil
        shelves.retire()
        invalidateWatchlist()
        artwork.invalidate()
        additional.forEach { $0.deactivate() }
        // SwiftUI toolbar items can retain a retired root after its window closes.
        // Don't keep the other accounts' providers and open catalogs alive with it.
        additional.removeAll()
        downloads?.retire()
        if let retiring = provider as? any ProviderTeardown { Task { await retiring.teardown() } }
    }

    var supportsVersionSelection: Bool {
        [.jellyfin, .emby, .plex, .silo, .mediaShare].contains(provider.kind)
    }

    var supportsFavorites: Bool {
        provider is any WatchlistProviding || (universal != nil && provider.kind.supportsVideoHistoryProjection)
    }

    var hasWatchlist: Bool {
        supportsFavorites || additional.contains(where: \.supportsFavorites)
    }

    func combinedWatchlist() async throws -> FanoutResult<[MediaItem]> {
        if let universal {
            if !universal.isUniversalWatchlistPresentationReady { await universal.prepareWatchlist() }
            else if feeds.watchlistFailed { await universal.refreshWatchlistOnRevisit() }
            try Task.checkCancellation()
            guard universal.authorized, universal.isUniversalWatchlistPresentationReady else { throw AppError.accessRestricted }
            let items = universal.resolvedUniversalWatchlistItems(candidates: feeds.recent + feeds.continuing)
            let stale = universal.universalWatchlistNativeView.bucketsByDestinationID.compactMapValues { bucket -> AppError? in
                bucket.isStale ? .serverUnreachable : nil
            }
            return FanoutResult(value: universal.rehydratedPersistedArtwork(items), failures: stale, pending: [])
        }
        var result = try await combined(favoritesOnly: true) { [self] _, id in
            guard let owner = await source(id) else { throw AppError.unauthorized }
            return try await owner.savedItems()
        }
        result.value.sort { ($0.watchlistAddedAt ?? .distantPast) > ($1.watchlistAddedAt ?? .distantPast) }
        return result
    }

    // Home, detail and the sidebar share one provider snapshot per refresh.
    @ObservationIgnored private var savedRequest: Task<[MediaItem], Error>?
    @ObservationIgnored private var savedGeneration = UUID()

    private func invalidateWatchlist() {
        savedRequest?.cancel()
        savedRequest = nil
        savedGeneration = UUID()
        plexMembership = nil
    }

    func savedItems() async throws -> [MediaItem] {
        try Task.checkCancellation()
        guard authorized, let source = provider as? any WatchlistProviding else { throw AppError.accessRestricted }
        let generation = savedGeneration
        let request = savedRequest ?? Task { [id = account.id] in
            try Task.checkCancellation()
            return try await source.watchlist().map { $0.taggingSource(id) }
        }
        savedRequest = request
        let items: [MediaItem]
        do {
            items = try await request.value
        } catch {
            if generation == savedGeneration { invalidateWatchlist() }
            throw error
        }
        try Task.checkCancellation()
        guard authorized, generation == savedGeneration else { throw AppError.unauthorized }
        if provider.kind == .plex, plexMembership == nil {
            plexMembership = Set(items.compactMap { $0.providerIDs["PlexGuid"] })
        }
        return items
    }

    nonisolated static func watchlistCandidate(for item: MediaItem, provider: any MediaProvider) async -> MediaItem? {
        guard !item.locallyValidatedPlayableSource, let plex = provider as? PlexProvider,
              let guid = item.providerIDs["PlexGuid"], !guid.isEmpty,
              let copy = await plex.libraryItem(matchingAnyOf: [guid]), copy.kind == item.kind,
              copy.providerIDs["PlexGuid"] == guid else { return nil }
        return copy
    }

    func permitsCatalogDetail(_ item: MediaItem) -> Bool {
        if let universal, !item.locallyValidatedPlayableSource, item.watchlistAliasID != nil {
            return universal.authorized && universal.universalWatchlistMembership(item)
        }
        return item.sourceAccountID == nil && !item.locallyValidatedPlayableSource && hero.allowsDiscovery
            && item.watchlistAliasID == nil && [.movie, .series].contains(item.kind)
    }

    func detail(for item: MediaItem) async throws -> MediaItem {
        guard authorized, item.sourceAccountID == nil || item.sourceAccountID == account.id else { throw AppError.accessRestricted }
        if !item.locallyValidatedPlayableSource, item.sourceAccountID == nil || (universal != nil && item.watchlistAliasID != nil) {
            guard permitsCatalogDetail(item) else { throw AppError.accessRestricted }
            return item
        }
        let id = await Self.watchlistCandidate(for: item, provider: provider)?.id ?? item.id
        try Task.checkCancellation()
        guard authorized else { throw AppError.accessRestricted }
        let full: MediaItem
        if let share = provider as? ShareProvider, item.kind == .video, !item.isPersonalVideo,
           !item.allowsTitleBasedMetadataMatching, ShareProvider.exactFileRelativePath(for: item) != nil {
            full = try await share.fileBrowserVideo(id: id).taggingSource(account.id)
        } else {
            full = try await provider.item(id: id).taggingSource(account.id)
        }
        try Task.checkCancellation()
        guard authorized, full.kind == item.kind else { throw AppError.invalidResponse }
        if !item.locallyValidatedPlayableSource, provider.kind == .plex {
            guard let guid = item.providerIDs["PlexGuid"], guid == full.providerIDs["PlexGuid"] else { throw AppError.invalidResponse }
        }
        return full
    }

    func playbackInventory(for item: MediaItem) async throws -> MediaItem {
        guard authorized, item.sourceAccountID == nil || item.sourceAccountID == account.id,
              item.locallyValidatedPlayableSource, !item.opensExternalSource,
              [.movie, .episode].contains(item.kind) else { throw AppError.accessRestricted }
        let full = try await provider.playbackItem(id: item.id)
        try Task.checkCancellation()
        guard authorized else { throw AppError.accessRestricted }
        guard full.id == item.id, full.kind == item.kind,
              full.sourceAccountID == nil || full.sourceAccountID == account.id,
              full.locallyValidatedPlayableSource, !full.opensExternalSource else { throw AppError.invalidResponse }
        return full.taggingSource(account.id)
    }

    func heroWatchlistItem(_ item: MediaItem) async throws -> MediaItem {
        let target = item.watchlistSubject
        guard authorized, ownsWatchlistSubject(target), [.movie, .series].contains(target.kind) else {
            throw AppError.accessRestricted
        }
        let title = target.kind == item.kind ? target : try await detail(for: target)
        guard title.id == target.id else { throw AppError.invalidResponse }
        var result = try await resolvingFavorite(title)
        if universal != nil { return result }
        if provider.kind != .plex, savedRequest != nil || home.isGlobalRowEnabled(.watchlist)
            || (hero.effectiveSettings.isActive && hero.effectiveSettings.isEnabled(.watchlist)) {
            result.isFavorite = try await savedItems().contains { $0.id == title.id && $0.kind == title.kind }
        } else if provider.kind != .plex, target.kind == item.kind {
            result = try await detail(for: target)
            guard result.id == target.id else { throw AppError.invalidResponse }
        }
        guard authorized, canToggleFavorite(result) else { throw AppError.accessRestricted }
        return result
    }

    func resolvingFavorite(_ item: MediaItem) async throws -> MediaItem {
        if let universal, [.movie, .series].contains(item.kind) {
            if !universal.isUniversalWatchlistPresentationReady { await universal.prepareWatchlist() }
            guard authorized, universal.authorized, universal.isUniversalWatchlistPresentationReady else { throw AppError.accessRestricted }
            var result = item
            result.isFavorite = universal.universalWatchlistMembership(item)
            return result
        }
        guard provider.kind == .plex, let guid = item.providerIDs["PlexGuid"],
              [.movie, .series].contains(item.kind) else { return item }
        _ = try await savedItems()
        try Task.checkCancellation()
        var result = item
        guard let plexMembership else { throw AppError.invalidResponse }
        result.isFavorite = plexMembership.contains(guid)
        return result
    }

    private var plexMembership: Set<String>?

    private func ownsWatchlistSubject(_ item: MediaItem) -> Bool {
        if item.sourceAccountID == account.id { return true }
        if item.sourceAccountID == nil, !item.locallyValidatedPlayableSource, item.watchlistAliasID == nil {
            return hero.allowsDiscovery && universal?.authorized == true && MediaItemIdentity.hasStrongRetargetIdentity(item)
        }
        return item.sourceAccountID == nil && !item.locallyValidatedPlayableSource && item.watchlistAliasID != nil
            && universal?.universalWatchlistMembership(item) == true
    }

    func canToggleFavorite(_ item: MediaItem) -> Bool {
        guard supportsFavorites else { return false }
        if item.sourceAccountID == nil && !item.locallyValidatedPlayableSource && !ownsWatchlistSubject(item) { return false }
        if let universal { return universal.authorized && [.movie, .series].contains(item.kind) }
        guard provider.kind == .plex else { return true }
        guard let guid = item.providerIDs["PlexGuid"], [.movie, .series].contains(item.kind) else { return false }
        return plexMembership?.contains(guid) == item.isFavorite
    }

    func toggle(_ item: MediaItem, favorite: Bool) async throws {
        guard favorite else { return try await setPlayed(!item.isPlayed, for: item) }
        guard authorized, ownsWatchlistSubject(item) else { throw AppError.unauthorized }
        if let universal, canToggleFavorite(item) {
            try await universal.changeWatchlist(item)
            return
        }
        guard canToggleFavorite(item), let source = provider as? any WatchlistProviding else { throw AppError.accessRestricted }
        try await source.setWatchlisted(!item.isFavorite, item: item)
        guard authorized else { throw AppError.unauthorized }
        revision = UUID()
    }

    func setPlayed(_ played: Bool, for item: MediaItem) async throws {
        guard authorized, item.sourceAccountID == account.id else { throw AppError.unauthorized }
        guard item.locallyValidatedPlayableSource, let source = provider as? any WatchStateProviding else {
            throw AppError.accessRestricted
        }
        if let trackers {
            try await trackers.setPlayed(played, item: item)
            if playback.trackerWatchHistory.enabled { return }
        } else {
            guard !playback.trackerWatchHistory.enabled else { throw AppError.accessRestricted }
            try await source.setPlayed(played, itemID: item.id, kind: item.kind, capturedAt: Date())
        }
        try await WatchMutationDeliveryAuthorization.check()
        guard authorized else { throw AppError.unauthorized }
        if played { DroppedShowsModel.shared.noteEpisodeWatched(item) }
        revision = UUID()
        let mutation = MediaItemMutation(itemIDs: [item.id], scopedItemIDs: ["\(account.id):\(item.id)"],
                                         played: played, resumePosition: 0, playedPercentage: played ? 1 : 0, kind: item.kind)
        for model in rowBrowsers.allObjects where model.scopeIsCurrent {
            await model.applyMutation(mutation)
        }
    }

    var discoveryScope: LibraryMatchScope {
        LibraryMatchScope(accountIDs: nil, disabledKeys: home.visibility.disabledKeys)
    }

    func visibleLibraries(of owner: MacLibrary) -> [MediaLibrary] {
        owner.libraries.filter { home.isEnabled("\(owner.account.id):\($0.id)") }
    }

    struct HomeRequest: Equatable {
        let revision: UUID
        let historyRevision: UInt64
        let history: Bool
        let recent: Bool
        let disabled: Set<String>
        let hideWatched: Bool
        let separateNextUp: Bool
        let mergeNextUp: Bool
        let serverHistory: [HomeServerRowDefinition]
    }

    var customRowSnapshotRevision: UUID { feeds.snapshotRevision }

    var homeRequest: HomeRequest {
        let settings = hero.effectiveSettings
        let visibility = home.visibility
        let feeds = Set(visibility.collectionSections.lazy
            .filter { visibility.isHomeRowVisible(.init(collectionSection: $0)) }
            .flatMap { $0.sources.compactMap(\.home) })
        return HomeRequest(
            revision: revision,
            historyRevision: playback.trackerWatchHistory.revision,
            history: feeds.contains(.continueWatching) || home.isGlobalRowEnabled(.continueWatching)
                || (settings.isActive && settings.isEnabled(.continueWatching)),
            recent: feeds.contains(.recentlyAdded) || home.isGlobalRowEnabled(.recentlyAdded)
                || (settings.isActive && settings.isEnabled(.recentlyAdded)),
            disabled: visibility.disabledKeys, hideWatched: visibility.hideWatchedRecentlyAdded,
            separateNextUp: visibility.separatesNextUp, mergeNextUp: visibility.mergesNextUpRows,
            serverHistory: visibility.mergesNextUpRows ? [] : (visibility.rowCustomization?.availableServerRows ?? [])
                .filter { $0.section.kind == .continueWatching && $0.section.isAccountWideHistory }
        )
    }

    func refresh() async {
        await feeds.refresh(self)
    }

    func followingEpisode(after item: MediaItem) async throws -> MediaItem? {
        guard active, item.kind == .episode, let series = item.seriesID, let season = item.seasonID else { return nil }
        let episodes = try await provider.episodes(inSeason: season, ofSeries: series)
        try Task.checkCancellation()
        guard active, let index = episodes.firstIndex(where: { $0.id == item.id }) else { return nil }
        if index + 1 < episodes.count { return episodes[index + 1] }
        guard let number = item.seasonNumber, number > 0 else { return nil }
        let seasons = try await provider.children(of: series)
        try Task.checkCancellation()
        guard active, let next = seasons.first(where: { $0.kind == .season && $0.seasonNumber == number + 1 }) else { return nil }
        let result = try await provider.episodes(inSeason: next.id, ofSeries: series)
        try Task.checkCancellation()
        return active ? result.first : nil
    }
}

extension MacLibrary: FamilyGuidanceLoading {
    var contextID: String { active ? activationID : "inactive" }

    func loadFamilyGuidance(for item: MediaItem) async throws -> FamilyGuidanceAvailability {
        guard let id = item.sourceAccountID, let owner = source(id), owner.viewer === viewer,
              owner.authorized else { throw AppError.unauthorized }
        func allowed() -> Bool {
            let spoilers = viewer.spoilers.settings
            return source(id) === owner && owner.authorized &&
                (owner.plexGrant?.session.accessToken ?? store.token(for: id)) == owner.provider.session.accessToken
                && !spoilers.shouldHideRatings(for: item) && !spoilers.shouldHideText(for: item)
                && (item.libraryID.map { home.isEnabled("\(id):\($0)") } ?? true)
        }
        guard item.familyGuidanceSummary != nil, allowed() else { throw AppError.accessRestricted }
        return try await FamilyGuidanceRequest.load(item, from: owner.provider, homeUser: owner.plexGrant != nil,
                                                  discoverToken: { owner.plexGrant?.discoverToken }) { _ in allowed() }
    }
}
#endif
