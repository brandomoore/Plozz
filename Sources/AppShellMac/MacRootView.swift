#if os(macOS)
import AppKit
import CloudSyncRuntime
import Combine
import CoreModels
import CoreNetworking
import CoreSecureStore
import CrashReporting
import DownloadRuntime
import EnginePlozzigenMac
import EngineTransport
import FeatureAuthCore
import FeatureLiveTVCore
import FeatureMusicCore
import FeatureSearchCore
import HeroKit
import HomeBrowseKit
import HomeWidgetRuntime
import IPTVGuideRuntime
import MediaTransportCore
import MetadataKit
import PlaybackSelectionKit
import ProviderIPTV
import ProviderJellyfin
import ProviderPlex
import ProviderShare
import ProviderSilo
import ProviderSubsonic
import SeerService
import SharedRendering
import ShareRuntimeCore
import SwiftUI
import TrackerRuntime
import TrackerSettingsUI
import UniformTypeIdentifiers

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
                                    credentialRevision: account.credentialRevision, trackerWatchHistory: history,
                                    http: http, hybridEngineEnabled: true,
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

@MainActor @Observable
public final class MacSession {
    @ObservationIgnored private var shares: MacShares?
    private(set) var store: AccountStore?
    let profiles: ProfileStore
    let metadata: MacMetadataRuntime
    private let defaults: UserDefaults
    private let checkpoints: ProfileSetupCheckpointStore
    let mediaLinks = MacMediaLinks()
    let voice = MacVoiceRequests()
    let setupInvitations = MacSetupInvitations()
    @ObservationIgnored lazy var releaseNotes = ReleaseNotesModel.shared
    let diagnosticSharing: CrashReportingSettingsModel
    let crashReporter = CrashReportingController()
    let homeWidgets: HomeWidgetPublisher
    let downloadNotifications: DownloadNotificationNavigation
    @ObservationIgnored var downloadNotificationGeneration: UUID?
    let cloud: MacCloudSync
    let plexHome = MacPlexHome()
    @ObservationIgnored private var localState: DurableLocalStateStore?
    private(set) var roster: [Profile] = []
    private(set) var profileID = ProfileStore.defaultProfileID
    private(set) var accounts: [Account] = []
    struct Selection: Equatable {
        let from: Profile?
        let target: Profile
        let membership: [String]?
        let preferredAccount: String?
        let parentalPIN: ParentalPIN?
        let parentalRevision: ProfileLockRevision?
        let fromChooser: Bool
    }
    struct UnlockRequest: Identifiable {
        let id = UUID()
        let selection: Selection
        let parental: Bool
        var profile: Profile { selection.target }
    }
    var unlockRequest: UnlockRequest?
    private var unlockedProfile: Profile?
    var needsUnlock: Bool {
        viewer == nil && selectableProfiles.contains { $0.id == profileID && $0.lock != nil }
    }
    var selectableProfiles: [Profile] { roster.filter(Self.supports) }
    let portraits = MacProfilePortraits()
    var switchingProfile: Bool { unlockRequest != nil || plexHome.pending != nil }
    var activeProfile: Profile? { roster.first { $0.id == profileID } }
    var canManageProfiles: Bool {
        guard viewer != nil, !switchingProfile, let profile = activeProfile,
              profile.plexHomeUserID == nil, profile.plexHomeUserBindings?.isEmpty != false,
              profile.plexHomeImportIdentity == nil else { return false }
        if !profile.isKids { return true }
        do {
            return ProfilesModel.canEditRestrictedSettings(of: profile, parentalPIN: try profiles.householdPIN(in: roster))
        } catch { return false }
    }
    var canOpenFile: Bool { canManageProfiles && !choosingServer }
    var canManageSync: Bool { canManageProfiles && activeProfile?.isKids == false && !choosingServer }

    private func hasCurrentMembership(_ ids: [String], visible: [Account]) -> Bool {
        let removed = RemovedAccountsStore(defaults: defaults).removedIDs
        let local = Set(visible.map(\.id)).subtracting(removed)
        return Set(ids).intersection(local) == Set(accounts.map(\.id))
    }
    private(set) var library: MacLibrary? {
        didSet { if library !== oldValue { PlaybackFileWarmer.shared.discard() } }
    }
    private(set) var player: MacPlayer?
    fileprivate var windowVideo: MacPlayer? {
        guard livePlayback?.coordinator.isEnabled != true,
              let video = player ?? cinema.player, !video.isMusic, !video.failed else { return nil }
        return video
    }
    @ObservationIgnored private var playbackOwner: (accountID: String, activation: String)?
    let versionChoice = PlaybackVersionChoiceModel()
    let cinema = MacCinemaPreviews()
    let resumeChoice = MacResumeChoice()
    let ambient = MacAmbientPlayback()
    let externalPlayer: ExternalPlayerSettingsModel
    private(set) var livePlayback: MacLivePlayback?
    var failure: LocalizedStringResource?
    var importing = false
    @ObservationIgnored private var shareSetupMembership: Result<[String]?, Error>?
    enum ServerSheet { case browser, settings }
    var serverSheet: ServerSheet? {
        didSet {
            guard serverSheet != oldValue else { return }
            shareSetupMembership = choosingServer ? Result { try profiles.readActiveAccountIDs(forProfile: profileID) } : nil
        }
    }
    var choosingServer: Bool {
        get { serverSheet != nil }
        set {
            if !newValue { serverSheet = nil }
            else if serverSheet == nil { serverSheet = .browser }
        }
    }
    var initialProvider: ProviderKind?
    private(set) var viewer: MacViewer?
    var trackers: MacTrackerRuntime? { viewer?.trackers }
    private let trackerFactory: (@MainActor (String?) -> TrackerServices)?
    private let discoveryConfiguration: MacDiscovery.Configuration?
    private let trackerDirectory: URL?
    var needsSetup: Bool { viewer?.step != nil }
    var appearance: ThemeSettingsModel? { viewer?.appearance }

    var linkContext: MediaLinkInbox.Context {
        let ready = viewer != nil && !needsSetup && !switchingProfile && !choosingServer &&
            !importing && !busy && player?.isLive != true && musicPanel == nil
        let scope = !switchingProfile ? library.map {
            MediaLinkRequest.Scope(authorization: $0.contextID, identity: $0.profileID,
                                   hiddenLibraries: $0.home.visibility.disabledKeys)
        } : nil
        return .init(viewer: unlockRequest?.profile.id ?? plexHome.pending?.selection.target.id ?? viewer?.profileID,
                     scope: scope, ready: ready)
    }

    func authorizesLinks(to root: MacLibrary) -> Bool {
        guard library === root, root.authorized, let store, viewer === root.viewer else { return false }
        do {
            try validate(profiles.readProfiles())
            let ids = try profiles.readActiveAccountIDs(forProfile: profileID) ?? []
            return hasCurrentMembership(ids, visible: store.sessionAccounts())
        } catch { return false }
    }

    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private var closingMusicReports = false
    struct MusicReturn: Identifiable {
        let id = UUID()
        let position: TimeInterval
        let volume: Double
        let owner: MacLibrary
    }

    private struct MusicCursor {
        var revision = UUID()
        var index = 0
        var panel: MusicPanel?
        var navigation: MacMusicRoute?
        var suspended: MusicReturn?
        var preparing: MacLibrary?
        var owner: MacLibrary?
        var details: MusicTrack?
        var finished = false
    }

    private var musicCursor = MusicCursor()
    var musicPlayer: MusicPlayerSettingsModel? { viewer?.musicPlayer }
    enum MusicPanel { case artwork, queue, lyrics }
    let musicSkip = MacMusicSkipState()
    var musicPanel: MusicPanel? {
        get { musicCursor.panel }
        set {
            // Minimizing hides the player without changing the viewer's panel choice.
            if let newValue { viewer?.opensMusicWithLyrics = newValue == .lyrics }
            musicCursor.panel = newValue
        }
    }
    func showNowPlaying() {
        musicCursor.panel = viewer?.opensMusicWithLyrics == true ? .lyrics : .artwork
    }
    var musicNavigation: MacMusicRoute? {
        get { musicCursor.navigation }
        set { musicCursor.navigation = newValue }
    }
    var playingMusicSectionID: String? {
        guard queueOccurrences.indices.contains(queueIndex) else { return nil }
        let occurrence = queueOccurrences[queueIndex]
        return musicSections.first { $0.value.contains(occurrence) }?.key
    }
    var allowsLyricsFallback: Bool {
        defaults.object(forKey: MusicLyricsPreference.storageKey) as? Bool ?? MusicLyricsPreference.defaultEnabled
    }
    @ObservationIgnored fileprivate weak var windowObserver: MacPlaybackWindow.WindowObserver?
    var playbackWindow: NSWindow? { windowObserver?.window }
    fileprivate private(set) var loadingVideoSize: CGSize? {
        didSet {
            guard loadingVideoSize != oldValue, windowVideo == nil else { return }
            windowObserver?.follow(nil, locked: viewer?.locksVideoWindow ?? true, loading: loadingVideoSize)
        }
    }
    fileprivate var usesVideoWindow: Bool { windowVideo != nil || loadingVideoSize != nil }
    var preparingMusic: Bool { musicCursor.preparing != nil }
    var musicFinished: Bool { musicCursor.finished }
    private(set) var musicOrder = MusicQueueOrder() {
        didSet { musicCursor.revision = UUID() }
    }
    var musicQueueRevision: UUID { musicCursor.revision }
    private var musicSections: [String: Set<Int>] = [:]
    var queue: [MusicTrack] { musicOrder.tracks }
    var queueOccurrences: [Int] { musicOrder.occurrences }
    var queueShuffled: Bool { musicOrder.isShuffled }
    var queueIndex: Int { musicCursor.index }
    var playingTrack: MusicTrack? {
        guard musicLibrariesAvailable else { return nil }
        return musicCursor.details ?? queue[queueIndex]
    }
    var repeatMode: MusicRepeatMode = .off {
        didSet { if repeatMode != oldValue { refreshMusicCommands() } }
    }
    let publishesSystemPlayback: Bool
    @ObservationIgnored private var volume: Double = 1
    private let playlistDirectory: URL?
    private let liveTVStorage: (any SecureStoring)?
    var liveBuffer: LivePlaybackBuffer {
        didSet { LivePlaybackBufferStore(defaults: defaults).save(liveBuffer) }
    }
    @ObservationIgnored private var episode: MediaItem?
    @ObservationIgnored private var playingDownload: MacDownloads?
    private let offline: MacOfflineMode
    var offlineMode: Bool { offline.enabled }
    private(set) var videoPlaylist: VideoPlaylistPlaybackContext?
    @ObservationIgnored private var episodeQuality: StreamingQuality = .original
    var busy = false

    private let homeCacheDirectory: URL?
    public convenience init() {
        self.init(defaults: .standard, homeCacheDirectory: HomeContentStore.defaultDirectory(), publishesSystemPlayback: true,
                  trackerDirectory: URL.applicationSupportDirectory.appendingPathComponent("PlozzMediaState", isDirectory: true),
                  trackerFactory: { TrackerServices(namespace: $0, music: true) }, metadata: .live(), discovery: .production,
                  downloadNotifications: .shared, homeWidgetStore: .shared)
    }

    init(defaults: UserDefaults, initialVolume: Double = 1, localState: DurableLocalStateStore? = nil,
         playlistDirectory: URL? = nil, liveTVStorage: (any SecureStoring)? = nil, homeCacheDirectory: URL? = nil,
         publishesSystemPlayback: Bool = false,
         trackerDirectory: URL? = nil, trackerFactory: (@MainActor (String?) -> TrackerServices)? = nil,
         metadata: MacMetadataRuntime? = nil, discovery: MacDiscovery.Configuration? = nil,
         downloadNotifications: DownloadNotificationNavigation? = nil, homeWidgetStore: HomeWidgetStore? = nil) {
        homeWidgets = HomeWidgetPublisher(store: homeWidgetStore)
        diagnosticSharing = CrashReportingSettingsModel(store: CrashReportingSettingsStore(defaults: defaults))
        self.downloadNotifications = downloadNotifications ?? DownloadNotificationNavigation()
        self.metadata = metadata ?? MacMetadataRuntime(defaults: defaults)
        discoveryConfiguration = discovery
        self.publishesSystemPlayback = publishesSystemPlayback
        externalPlayer = ExternalPlayerSettingsModel(defaults: defaults)
        self.trackerFactory = trackerFactory
        self.trackerDirectory = trackerDirectory
        offline = MacOfflineMode(defaults: defaults)
        cloud = MacCloudSync(defaults: defaults, directory: trackerDirectory)
        self.homeCacheDirectory = homeCacheDirectory
        self.defaults = defaults
        self.liveTVStorage = liveTVStorage
        liveBuffer = LivePlaybackBufferStore(defaults: defaults).load()
        self.localState = localState
        self.playlistDirectory = playlistDirectory
        volume = initialVolume
        profiles = ProfileStore(defaults: defaults)
        checkpoints = ProfileSetupCheckpointStore(defaults: defaults)
    }

    func searchHistory(for root: MacLibrary) -> (audience: RecentSearchStore.Audience, store: RecentSearchStore)? {
        guard library === root, root.active, viewer?.profileID == root.profileID, profileID == root.profileID,
              !switchingProfile, let profile = roster.first(where: { $0.id == profileID }) else { return nil }
        let accounts = root.customRowAccounts
        guard !accounts.isEmpty else { return nil }
        let seer = root.searchDiscovery?.seer
        let audience = RecentSearchStore.Audience(accounts: accounts, hiddenLibraries: root.home.visibility.disabledKeys,
                                                  kids: profile.isKids, offline: offlineMode,
                                                  discover: seer != nil, server: seer?.serverIdentity,
                                                  user: seer?.requestIdentity.userID)
        let namespace = root.viewer.namespace
        return (audience, RecentSearchStore(namespace: namespace, audience: audience, accounts: accounts, defaults: defaults))
    }

    func recordSearchSelection(_ selection: RecentSearchResult, in store: RecentSearchStore) {
        do {
            try store.record(selection)
        } catch {
            PlozzLog.app.error("Could not save local search selection.")
            failure = "Couldn’t save recent searches."
        }
    }

    func restore() {
        guard store == nil else { return }
        do { localState = try DurableLocalStateStoreFactory.userIndependent() }
        catch { failure = "Couldn’t open download storage." }
        restore(using: { try DefaultAccountStoreFactory.make() })
    }

    func restore(using makeStore: () throws -> AccountStore) {
        guard store == nil else { return }
        defer { homeWidgets.authorize(homeWidgetScope) }
        do {
            let store = try makeStore()
            self.store = store
            roster = try profiles.readProfiles()
            try validateHousehold(roster)
            if roster.isEmpty {
                guard try store.confirmedSyncAccounts().isEmpty, try profiles.householdPIN(in: roster) == nil else {
                    throw AppError.accessRestricted
                }
                roster = profiles.migrateLegacyIfNeeded(defaultName: "Me", defaultActiveAccountIDs: [])
                guard roster.count == 1, roster.first?.id == ProfileStore.defaultProfileID,
                      try profiles.readProfiles() == roster else { throw AppError.invalidResponse }
                profiles.setActiveAccountIDs([], forProfile: ProfileStore.defaultProfileID)
            }
            try prepareHouseholdMemberships(using: store)
            try cloud.attach(to: self, store: store, profiles: profiles)
            roster = try profiles.readProfiles()
            guard !selectableProfiles.isEmpty else { throw AppError.accessRestricted }
            let remembered = profiles.activeProfileID(in: roster)
            profileID = remembered ?? roster.first?.id ?? ProfileStore.defaultProfileID
            if remembered == nil && roster.count > 1 { return }
            guard selectableProfiles.contains(where: { $0.id == profileID }) else { return }
            if roster.count > 1, try profiles.readActiveAccountIDs(forProfile: profileID) == nil,
               try requiresExplicitMembership(roster) { return }
            try activate(profileID, restoring: true, fromChooser: true)
        } catch {
            store = nil
            // Restoration validates local membership before any provider request.
            PlozzLog.auth.error("Mac account or profile restoration failed.")
            failure = "Couldn’t open your accounts."
        }
    }

    static func supports(_ profile: Profile) -> Bool {
        guard !profile.needsSetup, profile.pendingSyncedDeletion != true,
              !profile.playsAsPINProtectedPlexUser || profile.plexHomeUserID != nil || profile.plexHomeUserBindings?.isEmpty == false,
              (profile.plexHomeUserID == nil) == (profile.plexHomeUserAccountID == nil) else { return false }
        return true
    }

    private func validateHousehold(_ current: [Profile]) throws {
        guard Set(current.map(\.id)).count == current.count,
              current.dropFirst().allSatisfy({ $0.parentalPIN == nil }) else { throw AppError.accessRestricted }
    }

    func requiresExplicitMembership(_ current: [Profile]) throws -> Bool {
        try profiles.householdPIN(in: current) != nil || current.contains {
            !Self.supports($0) || $0.isLocked || $0.isKids || $0.plexHomeUserID != nil ||
                $0.plexHomeUserBindings?.isEmpty == false || $0.plexHomeImportIdentity != nil || !$0.pendingIdentityAccountIDs.isEmpty
        }
    }

    func validate(_ current: [Profile]) throws {
        try validateHousehold(current)
        guard viewer?.profileID == profileID, !switchingProfile,
              profiles.activeProfileID(in: current) == profileID,
              let active = current.first(where: { $0.id == profileID }), Self.supports(active),
              active == roster.first(where: { $0.id == profileID }) else { throw AppError.accessRestricted }
    }

    private func activate(_ id: String, preferring accountID: String? = nil, verified: UnlockRequest? = nil,
                          resolved: MacPlexHome.Switch? = nil, restoring: Bool = false, fromChooser: Bool = false) throws {
        guard let store, player == nil else { throw AppError.accessRestricted }
        var current = try profiles.readProfiles()
        try validateHousehold(current)
        guard let targetIndex = current.firstIndex(where: { $0.id == id }), Self.supports(current[targetIndex]) else {
            throw AppError.accessRestricted
        }
        var target = current[targetIndex]
        let membership = try profiles.readActiveAccountIDs(forProfile: id)
        if membership == nil, target.excludesLegacySourceInheritance != true, try requiresExplicitMembership(current) {
            throw AppError.accessRestricted
        }
        let pin = try profiles.householdPIN(in: current)
        let remembered = profiles.activeProfileID(in: current)
        let from = current.first { $0.id == remembered }
        let selection = Selection(from: from, target: target, membership: membership, preferredAccount: accountID,
                                  parentalPIN: pin, parentalRevision: current.first?.effectiveParentalPINRevision,
                                  fromChooser: verified?.selection.fromChooser ?? resolved?.selection.fromChooser ?? fromChooser)
        if let verified {
            guard unlockRequest?.id == verified.id, selection == verified.selection else { throw AppError.accessRestricted }
        }
        if let resolved {
            guard plexHome.pending === resolved, selection == resolved.selection else { throw AppError.accessRestricted }
        }
        // An absent selection in a protected household must not silently fall through to an adult.
        let heldChild = roster.first { $0.id == profileID && $0.isKids }
        let outgoing = heldChild ?? from ?? current.first(where: \.isKids)
        if let outgoing, ProfilesModel.requiresParentalPIN(switchingFrom: outgoing, to: target, parentalPIN: pin),
           verified == nil, resolved == nil {
            unlockRequest = UnlockRequest(selection: selection, parental: true)
            return
        }
        let hasProfileGrant = verified.map { !$0.parental } ?? false
        let alreadyUnlocked = unlockedProfile?.id == id && unlockedProfile?.lock == target.lock &&
            unlockedProfile?.effectiveLockRevision == target.effectiveLockRevision
        if target.isLocked && !hasProfileGrant && !alreadyUnlocked && resolved == nil {
            unlockRequest = UnlockRequest(selection: selection, parental: false)
            return
        }
        let ids = membership ?? []
        let stored = try store.confirmedSyncAccounts()
        let removed = RemovedAccountsStore(defaults: defaults).removedIDs
        var seen = Set<String>()
        var members = ids.filter { !removed.contains($0) && seen.insert($0).inserted }
            .compactMap { key in stored.first { $0.id == key } }
        if let accountID {
            guard let index = members.firstIndex(where: { $0.id == accountID }) else { throw AppError.accessRestricted }
            members.insert(members.remove(at: index), at: 0)
        }
        if accountID == nil, let index = members.firstIndex(where: { store.token(for: $0.id) != nil }), index != 0 {
            members.insert(members.remove(at: index), at: 0)
        }
        let mapped = members.filter {
            target.homeUserBinding(forPlexAccount: $0.id) != nil || ($0.server.provider == .plex &&
                (target.pendingIdentityAccountIDs.contains($0.id) || target.plexHomeImportIdentity?.ownerUserID == $0.userID))
        }
        // A Plex Home binding can arrive before its server sign-in. Keep the
        // validated household available to sync without opening an owner session.
        if restoring, target.playsAsPINProtectedPlexUser, mapped.isEmpty {
            PlozzLog.auth.info("Mac Plex Home profile awaiting server sign-in; showing profile picker")
            return
        }
        guard mapped.allSatisfy({ $0.server.provider == .plex }),
              !target.playsAsPINProtectedPlexUser || !mapped.isEmpty,
              target.plexHomeImportIdentity.map({ origin in
                  mapped.contains { $0.userID == origin.ownerUserID } || members.isEmpty
              }) ?? true else { throw AppError.accessRestricted }
        if !mapped.isEmpty, resolved == nil {
            plexHome.pending = .init(selection: selection, members: members)
            unlockRequest = nil
            return
        }
        let grants = resolved?.grants ?? [:]
        guard resolved == nil || resolved?.members == members else { throw AppError.accessRestricted }
        for source in mapped {
            let imported = target.plexHomeImportIdentity.flatMap { $0.ownerUserID == source.userID ? $0.homeUserID : nil }
            let expected = target.homeUserBinding(forPlexAccount: source.id)?.homeUserID ?? imported ?? resolved?.selections[source.id]
            guard let grant = grants[source.id], grant.source == source, grant.user.id == expected else {
                throw AppError.accessRestricted
            }
            if target.homeUserBinding(forPlexAccount: source.id) == nil {
                target = target.settingHomeUserBinding(grant.user.profileBinding, forPlexAccount: source.id)
            }
            target.resolveAccountAwaitingIdentity(source.id)
        }
        for source in members where source.server.provider != .plex { target.resolveAccountAwaitingIdentity(source.id) }
        if current[targetIndex] != target {
            current[targetIndex] = target
            profiles.saveProfiles(current)
            guard try profiles.readProfiles() == current else { throw AppError.invalidResponse }
        }
        let viewer = MacViewer(profileID: id, defaults: defaults, liveTVStorage: liveTVStorage,
                               ownsRoot: profiles.rootNamespaceOwnerID().map { $0 == id },
                               sourceProfile: { [weak self] in self?.activeProfile })
        viewer.hero.setDiscoveryPolicy { [kids = target.isKids] in !kids }
        viewer.navigation.setDiscoveryPolicy { [kids = target.isKids] in !kids }
        let shareIDs = Set(members.filter { $0.server.provider == .mediaShare }.map(\.id))
        if !shareIDs.isEmpty, shares == nil { shares = MacShares(store: store, metadata: metadata) }
        let next = try members.first.map {
            try MacLibrary(account: $0, store: store, profileID: id, localState: localState,
                           playlistDirectory: playlistDirectory, viewer: viewer, shares: shares, plexGrant: grants[$0.id],
                           artworkMemory: metadata.artworkMemory)
        }
        next?.include(members.dropFirst(), store: store, profileID: id, localState: localState,
                      playlistDirectory: playlistDirectory, grants: grants)
        if !grants.values.contains(where: { $0.serverToken == nil }) {
            next?.feeds.cacheDirectory = homeCacheDirectory
        }
        if let next, let localState, !target.isKids, !grants.values.contains(where: { $0.user.isRestricted }) {
            for owner in [next] + next.additional where owner.hasServerGrant {
                do {
                    try owner.enableDownloads(profileID: id, store: localState) { [weak self, weak next, weak owner] in
                        guard let self, let next, let owner, self.authorizesLinks(to: next),
                              next.source(owner.account.id) === owner, let profile = self.activeProfile,
                              !profile.isKids, !self.needsUnlock else { return false }
                        guard owner.provider.kind == .plex else { return true }
                        let binding = profile.homeUserBinding(forPlexAccount: owner.account.id)
                        return binding?.homeUserID == owner.plexGrant?.user.id &&
                            (owner.plexGrant == nil || owner.plexGrant?.user.pinRequirementVerified == true)
                    }
                    owner.downloads?.session = self
                } catch { failure = "Couldn’t open downloads for this profile." }
            }
        }
        cancelPreparation()
        closePlayer()
        resetMusicQueue()
        trackers?.retire()
        self.viewer?.discovery?.seer.retireProfile()
        let replacingViewer = library != nil
        if self.viewer != nil { setupInvitations.cancel() }
        library?.deactivate()
        roster = current
        unlockedProfile = target.lock == nil ? nil : target
        profileID = id
        accounts = members.map { grants[$0.id]?.viewerAccount ?? $0 }
        profiles.setActiveProfileID(id)
        profiles.markProfileUsed(id, at: Date())
        if let accountID { profiles.setActiveAccountIDs([accountID] + ids.filter { $0 != accountID }, forProfile: id) }
        library = next
        shares?.root = next
        shares?.scope(offlineMode ? .paused : .init(profileID: id, accountKeys: shareIDs))
        let saved = checkpoints.firstUnfinished(for: id)
        let unfinished = saved != nil || !profiles.firstRunProfileSetupComplete()
        let step: ProfileSetupCheckpoint?
        if !unfinished || !grants.isEmpty || (target.isKids && pin != nil) { step = nil }
        else if saved == .lockOffer && (next != nil || membership == []) { step = .lockOffer }
        else if saved == .details && id != ProfileStore.defaultProfileID { step = .details }
        else if next != nil { step = saved == .theme ? .theme : .libraries }
        else if saved == .theme && membership == [] { step = .theme }
        else { step = .source }
        viewer.step = step
        self.viewer = viewer
        unlockRequest = nil
        plexHome.pending = nil
        if !target.isKids, let discoveryConfiguration, let next {
            viewer.discovery = MacDiscovery(session: self, root: next, profile: target, configuration: discoveryConfiguration)
            viewer.hero.setSeerrConnection { [weak next] in next?.releaseRequests != nil }
        }
        if let step { checkpoints.recordReached(step, for: id) }
        else { configureTrackers(viewer) }
        if replacingViewer { homeWidgets.authorize(homeWidgetScope) }
        cloud.viewerChanged()
    }

    private func configureTrackers(_ viewer: MacViewer) {
        guard let trackerFactory, self.viewer === viewer, activeProfile?.isKids != true else { return }
        do {
            let model = try ProfilesModel(preparingForLaunch: profiles)
            let runtime = try MacTrackerRuntime(
                viewer: viewer, root: library, profiles: model, services: trackerFactory(viewer.namespace),
                store: localState, directory: trackerDirectory, cloud: cloud
            ) { [weak self, weak viewer] in
                guard let self, let viewer, self.viewer === viewer, viewer.step == nil,
                      !switchingProfile, profileID == viewer.profileID, let store else { return false }
                do {
                    try validate(profiles.readProfiles())
                    let ids = try profiles.readActiveAccountIDs(forProfile: profileID) ?? []
                    return hasCurrentMembership(ids, visible: store.sessionAccounts())
                } catch { return false }
            }
            if let library {
                for owner in [library] + library.additional {
                    if let grant = owner.plexGrant { runtime.plexDiscoverTokens.setToken(grant.discoverToken, for: owner.account.id) }
                }
            }
            viewer.trackers = runtime
        } catch {
            failure = "Couldn’t open tracker settings for this profile."
        }
    }

    func saveProfile(_ original: Profile, name: String, symbol: String) throws {
        let change: MacAvatarChoice? = original.avatarSymbol == symbol ? nil : .symbol(symbol, color: original.colorIndex)
        try saveProfile(original, name: name, avatar: change)
    }

    func saveProfile(_ original: Profile, name: String, avatar: MacAvatarChoice?) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var current = try profiles.readProfiles()
        try validate(current)
        guard !trimmed.isEmpty, original.id == profileID, canManageProfiles, !needsUnlock,
              try library?.authorized ?? (profiles.readActiveAccountIDs(forProfile: profileID) == []),
              let index = current.firstIndex(of: original) else { throw AppError.accessRestricted }
        if case .photo(let photo) = avatar {
            guard store != nil, let owner = library?.source(photo.id), owner.authorized,
                  owner.account.connectionScopeKey == photo.account.connectionScopeKey,
                  MacAvatarPhoto.eligible(owner.account),
                  ProfilePhotoSource.isCachedPhotoURL(photo.url.absoluteString),
                  (try? ProfilePhotoCache.shared.read(photo.url, for: .init(accountID: photo.id))) != nil else {
                throw AppError.accessRestricted
            }
            let membership = try profiles.readActiveAccountIDs(forProfile: profileID)
            if membership == nil, try requiresExplicitMembership(current) { throw AppError.accessRestricted }
            guard membership?.contains(photo.id) == true else { throw AppError.accessRestricted }
        }
        current[index].name = trimmed
        avatar?.apply(to: &current[index])
        profiles.saveProfiles(current)
        roster = try profiles.readProfiles()
        guard roster == current else { throw AppError.invalidResponse }
    }

    func moveSetup(_ owner: MacViewer, to step: ProfileSetupCheckpoint?) throws {
        guard viewer === owner, owner.profileID == profileID, owner.step != nil, !needsUnlock,
              step != .details || profileID != ProfileStore.defaultProfileID,
              unlockRequest == nil, player == nil, !choosingServer else { throw AppError.accessRestricted }
        let current = try profiles.readProfiles()
        try validate(current)
        guard current == roster, profiles.activeProfileID(in: current) == profileID else { throw AppError.accessRestricted }
        let membership = try profiles.readActiveAccountIDs(forProfile: profileID)
        if let library {
            guard library.authorized, membership?.contains(library.account.id) == true else { throw AppError.accessRestricted }
        } else {
            guard membership == [], step != .libraries else { throw AppError.accessRestricted }
        }
        if let step {
            checkpoints.recordReached(step, for: profileID)
            owner.step = step
            return
        }
        guard owner.step == .lockOffer else { throw AppError.accessRestricted }
        profiles.setFirstRunProfileSetupComplete(true)
        guard profiles.firstRunProfileSetupComplete() else { throw AppError.invalidResponse }
        checkpoints.clear(for: profileID)
        owner.step = nil
        configureTrackers(owner)
        cloud.setupCompleted(profileID: profileID)
    }

    func select(profile: String, account: String? = nil, fromChooser: Bool = false) {
        if downloadNotifications.pending?.target.profileID != profile { downloadNotifications.cancelPending() }
        if viewer != nil || switchingProfile {
            setupInvitations.cancel()
            mediaLinks.cancel()
        }
        plexHome.pending = nil
        unlockRequest = nil
        do { try activate(profile, preferring: account, fromChooser: fromChooser) }
        catch {
            downloadNotifications.cancelPending()
            failure = (error as? AppError)?.userMessage ?? "Couldn’t switch libraries."
        }
    }

    func cancelProfileUnlock() {
        setupInvitations.cancel()
        unlockRequest = nil
        mediaLinks.cancel()
        downloadNotifications.cancelPending()
    }

    func cancelPlexSwitch() {
        plexHome.pending = nil
        mediaLinks.cancel()
        downloadNotifications.cancelPending()
    }

    private func validatePlexSwitch(_ request: MacPlexHome.Switch) throws -> AccountStore {
        try Task.checkCancellation()
        guard let store, plexHome.pending === request else { throw CancellationError() }
        let current = try profiles.readProfiles()
        try validateHousehold(current)
        let from = profiles.activeProfileID(in: current)
        let ids = Set(request.selection.membership ?? []).subtracting(RemovedAccountsStore(defaults: defaults).removedIDs)
        let members = try store.confirmedSyncAccounts().filter { ids.contains($0.id) }
        guard current.contains(request.selection.target),
              current.first(where: { $0.id == from }) == request.selection.from,
              Set(members) == Set(request.members),
              try profiles.readActiveAccountIDs(forProfile: request.selection.target.id) == request.selection.membership,
              try profiles.householdPIN(in: current) == request.selection.parentalPIN,
              current.first?.effectiveParentalPINRevision == request.selection.parentalRevision else {
            cancelPlexSwitch()
            throw AppError.accessRestricted
        }
        return store
    }

    func reconnectPlex(_ login: UserSession, account: Account, request: MacPlexHome.Switch) throws {
        let store = try validatePlexSwitch(request)
        guard request.rejectedAccount == account, request.members.contains(account),
              !offlineMode, player == nil else { throw AppError.accessRestricted }
        try store.replaceAuthenticatedSession(login, expected: account)
        cloud.signedIn([account])
        // The new credential invalidates the old activation and all of its PIN approvals.
        retireViewer()
        select(profile: request.selection.target.id, account: request.selection.preferredAccount,
               fromChooser: request.selection.fromChooser)
    }

    func advancePlexSwitch(_ request: MacPlexHome.Switch, challenge: Account?, pin: String) async throws -> Account? {
        let store = try validatePlexSwitch(request)
        if let next = try await plexHome.advance(request, store: store, challenge: challenge, pin: pin.isEmpty ? nil : pin) {
            return next
        }
        try Task.checkCancellation()
        try activate(request.selection.target.id, preferring: request.selection.preferredAccount, resolved: request)
        return nil
    }

    func unlock(_ request: UnlockRequest, pin: String) async throws {
        guard unlockRequest?.id == request.id else { throw AppError.accessRestricted }
        if request.parental {
            guard let verifier = request.selection.parentalPIN,
                  await Task.detached(operation: { verifier.matches(pin: pin) }).value else { throw AppError.accessRestricted }
        } else {
            guard let lock = request.profile.lock, await lock.matchesOffMainActor(pin: pin) else { throw AppError.accessRestricted }
        }
        try Task.checkCancellation()
        guard unlockRequest?.id == request.id else { throw CancellationError() }
        try activate(request.profile.id, preferring: request.selection.preferredAccount, verified: request)
    }

    func lockCurrentProfile() {
        cancelPlexSwitch()
        unlockRequest = nil
        guard unlockedProfile != nil || accounts.contains(where: { library?.source($0.id)?.plexGrant != nil }) else { return }
        retireViewer()
    }

    private func retireViewer() {
        setupInvitations.cancel()
        homeWidgets.authorize(nil)
        viewer?.discovery?.seer.retireProfile()
        trackers?.retire()
        cancelPreparation()
        closePlayer()
        resetMusicQueue()
        library?.deactivate()
        library = nil
        shares?.scope(.paused)
        viewer = nil
        accounts = []
        unlockedProfile = nil
        choosingServer = false
    }

    func suspendCloudViewer() {
        cancelPlexSwitch()
        unlockRequest = nil
        importing = false
        retireViewer()
    }

    /// Apply settings without replacing the playing session. A changed authorization
    /// must instead retire the old providers before any new PIN prompt appears.
    func reconcileCloudHousehold(_ model: ProfilesModel, changedSettings: Set<String>) throws {
        guard let store else { throw AppError.unauthorized }
        let old = activeProfile
        let current = try profiles.readProfiles()
        try validateHousehold(current)
        guard current == model.profiles else { throw AppError.accessRestricted }
        let target = current.first { $0.id == profileID }
        let sourceIDs = try profiles.readActiveAccountIDs(forProfile: profileID) ?? []
        let stored = try store.confirmedSyncAccounts()
        let removed = RemovedAccountsStore(defaults: defaults).removedIDs
        let sources = stored.filter { sourceIDs.contains($0.id) && !removed.contains($0.id) }
        let previous = accounts.compactMap { library?.source($0.id)?.resolvedAccount.account }
        let securityChanged = target == nil || target?.pendingSyncedDeletion == true || old?.lock != target?.lock ||
            old?.effectiveLockRevision != target?.effectiveLockRevision || old?.isKids != target?.isKids ||
            old?.plexHomeImportIdentity != target?.plexHomeImportIdentity || old?.plexHomeUserID != target?.plexHomeUserID ||
            old?.plexHomeUserAccountID != target?.plexHomeUserAccountID ||
            old?.plexHomeUserBindings != target?.plexHomeUserBindings || old?.needsSetup != target?.needsSetup ||
            old?.pendingIdentityAccountIDs != target?.pendingIdentityAccountIDs ||
            roster.first?.effectiveParentalPINRevision != current.first?.effectiveParentalPINRevision
        roster = current
        if securityChanged || Set(previous) != Set(sources) || viewer?.namespace != model.activeNamespace {
            let wasOpen = viewer != nil
            suspendCloudViewer()
            if target == nil {
                if old?.isKids == true, model.parentalPIN != nil { profiles.setActiveProfileID(nil) }
                profileID = model.activeProfileID
                return
            }
            guard wasOpen, let target, Self.supports(target), !target.needsSetup,
                  model.activeProfileID == target.id else { return }
            try activate(target.id)
        } else if changedSettings.contains(profileID) {
            viewer?.refreshSyncedSettings()
            library?.revision = UUID()
        }
    }

    func finishCloudSetup() {
        guard let store else { return }
        if roster.count > 1 || !store.loadAccounts().isEmpty || !cloud.pending.isEmpty {
            profiles.setFirstRunProfileSetupComplete(true)
            checkpoints.clear(for: profileID)
            if roster.count > 1 {
                suspendCloudViewer()
            } else if let viewer, viewer.step != nil {
                viewer.step = nil
                configureTrackers(viewer)
            }
        }
    }

    func restartAfterCloudErasure(_ ids: [String]) throws {
        for id in ids { checkpoints.clear(for: id) }
        roster = try profiles.readProfiles()
        guard roster.count == 1, let profile = roster.first, profile.id == ProfileStore.defaultProfileID else {
            throw AppError.invalidResponse
        }
        profiles.setActiveAccountIDs([], forProfile: profile.id)
        try activate(profile.id)
    }

    func setProfilePIN(_ pin: String?, currentPIN: String? = nil) async throws {
        guard let viewer, player == nil, !needsUnlock, canManageProfiles else { throw AppError.accessRestricted }
        let original = unlockedProfile
        if let original {
            guard let currentPIN, let lock = original.lock, await lock.matchesOffMainActor(pin: currentPIN) else {
                throw AppError.accessRestricted
            }
        } else if pin == nil || currentPIN != nil { throw AppError.accessRestricted }
        let lock: ProfileLock?
        if let pin {
            guard let replacement = await Task.detached(operation: { ProfileLock.make(pin: pin) }).value else {
                throw AppError.accessRestricted
            }
            lock = replacement
        } else { lock = nil }
        try Task.checkCancellation()
        guard self.viewer === viewer, player == nil else { throw AppError.accessRestricted }
        var current = try profiles.readProfiles()
        try validate(current)
        guard let index = current.firstIndex(where: { $0.id == profileID }), current[index].lock == original?.lock,
              original == nil || current[index].effectiveLockRevision == original?.effectiveLockRevision else {
            throw AppError.accessRestricted
        }
        for profile in current {
            guard try profiles.readActiveAccountIDs(forProfile: profile.id) != nil else { throw AppError.accessRestricted }
        }
        current[index].replaceLock(with: lock)
        profiles.saveProfiles(current)
        let confirmed = try profiles.readProfiles()
        guard let locked = confirmed.first(where: { $0.id == profileID }), locked.lock == lock,
              locked.effectiveLockRevision == current[index].effectiveLockRevision else {
            throw AppError.accessRestricted
        }
        roster = confirmed
        unlockedProfile = lock == nil ? nil : locked
        if locked.isLocked { homeWidgets.authorize(nil) }
    }

    func addProfile(named name: String, sourceIDs: Set<String>? = nil, kids: Bool = false) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, player == nil, canManageProfiles else { return }
        do {
            let model = try managementModel()
            let selected = sourceIDs ?? Set(accounts.prefix(1).map(\.id))
            let ids = accounts.map(\.id).filter(selected.contains)
            guard ids.count == selected.count else { throw AppError.accessRestricted }
            let profile = model.add(name: name, activeAccountIDs: ids, avatarPhotoDeclined: false, isKidsProfile: kids ? true : nil)
            try model.confirmPersistedProfile(profile)
            checkpoints.recordReached(.details, for: profile.id)
            try activate(profile.id)
        } catch { failure = "Couldn’t add this profile." }
    }

    func validateManagementAccess() throws {
        guard player == nil, !busy, canManageProfiles, let store else { throw AppError.accessRestricted }
        let current = try profiles.readProfiles()
        try validate(current)
        guard current == roster,
              hasCurrentMembership(try profiles.readActiveAccountIDs(forProfile: profileID) ?? [], visible: store.loadAccounts()),
              accounts.allSatisfy({ library?.source($0.id)?.authorized == true }) else { throw AppError.accessRestricted }
    }

    func managementModel() throws -> ProfilesModel {
        try validateManagementAccess()
        let model = try ProfilesModel(preparingForLaunch: profiles)
        guard !model.managementRequiresParentalPIN else { throw AppError.accessRestricted }
        roster = model.profiles
        return model
    }

    func setParentalPIN(_ pin: String?, currentPIN: String?) async throws {
        let model = try managementModel()
        guard !model.activeProfile.isKids, let viewer else { throw AppError.accessRestricted }
        let original = model.parentalPIN
        if let original {
            guard let currentPIN, await Task.detached(operation: { original.matches(pin: currentPIN) }).value
            else { throw AppError.accessRestricted }
        } else if currentPIN != nil || pin == nil { throw AppError.accessRestricted }
        let replacement = await Task.detached { pin.flatMap { ParentalPIN.make(pin: $0) } }.value
        try Task.checkCancellation()
        guard self.viewer === viewer, pin == nil || replacement != nil, try managementModel().parentalPIN == original else {
            throw AppError.accessRestricted
        }
        for profile in roster {
            guard try profiles.readActiveAccountIDs(forProfile: profile.id) != nil else { throw AppError.accessRestricted }
        }
        guard model.setParentalPIN(replacement), let anchor = model.profiles.first else { throw AppError.invalidResponse }
        try model.confirmPersistedProfile(anchor)
        roster = model.profiles
    }

    func libraryAccess(for profile: Profile) -> HomeLibraryVisibilityModel {
        if let viewer, viewer.profileID == profile.id { return viewer.home }
        return HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(
            defaults: defaults, namespace: profile.settingsNamespace(
                isDefault: profile.id == (profiles.rootNamespaceOwnerID() ?? ProfileStore.defaultProfileID)
            )
        ))
    }

    func finishProfileEdit(_ model: ProfilesModel, reactivate: Bool, removedID: String? = nil) throws {
        try validateHousehold(model.profiles)
        roster = model.profiles
        if let removedID {
            checkpoints.clear(for: removedID)
            cloud.removeMedia(profileID: removedID)
        }
        cloud.schedulePublish()
        guard reactivate else { cloud.viewerChanged(); return }
        if removedID == profileID {
            suspendCloudViewer()
            profileID = model.activeProfileID
        }
        do { try activate(profileID) }
        catch {
            suspendCloudViewer()
            throw error
        }
    }

    func addPlexProfile(_ user: PlexHomeUser, from source: Account) throws {
        let model = try managementModel()
        guard source.server.provider == .plex, accounts.contains(source), user.pinRequirementVerified == true,
              !user.id.isEmpty, !user.isAdmin else { throw AppError.accessRestricted }
        let origin = PlexHomeImportIdentity(ownerUserID: source.userID, homeUserID: user.id)
        let matches = model.profiles.filter { $0.homeUserBinding(forPlexAccount: source.id)?.homeUserID == user.id }
        guard matches.count <= 1 else { throw AppError.accessRestricted }
        if let profile = matches.first {
            try activate(profile.id)
            return
        }
        let profile = model.add(name: user.name, activeAccountIDs: [source.id], plexHomeUserID: user.id,
                                plexHomeUserName: user.name, plexHomeUserAccountID: source.id,
                                plexHomeUserRequiresPIN: user.requiresPIN,
                                plexHomeUserBindings: [source.id: user.profileBinding],
                                isKidsProfile: user.isRestricted, plexHomeImportIdentity: origin)
        try model.confirmPersistedProfile(profile)
        roster = model.profiles
        try activate(profile.id)
    }

    func connect(_ session: UserSession) throws {
        try connectServers([session])
    }

    func signIn(to server: SyncedAccountDescriptor) {
        guard canManageSync, player == nil, !busy, !cloud.status.isRecovering,
              cloud.pending.contains(server) else { return }
        initialProvider = server.provider
        cloud.suggestedServer = server.sanitizingURLs()
        choosingServer = true
    }

    func connectServers(_ sessions: [UserSession]) throws {
        let store = try connectionStore()
        guard let first = sessions.first,
              sessions.count == 1 || (sessions.allSatisfy({ $0.server.provider == .plex && $0.userID == first.userID })
                  && Set(sessions.map(\.server.id)).count == sessions.count) else { throw AppError.invalidResponse }
        if let requested = cloud.suggestedServer {
            guard cloud.pending.contains(requested), sessions.contains(where: {
                $0.server.provider == requested.provider && $0.server.id == requested.serverID && $0.userID == requested.userID
            }) else { throw AppError.accessRestricted }
        }
        let added = try sessions.map { try store.registerAuthenticatedSession($0).account }
        try attach(added)
    }

    private func connectionStore() throws -> AccountStore {
        guard let store, player == nil, choosingServer, !needsUnlock, canManageProfiles,
              viewer?.profileID == profileID else { throw AppError.unauthorized }
        let current = try profiles.readProfiles()
        try validate(current)
        let membership = try profiles.readActiveAccountIDs(forProfile: profileID) ?? []
        guard current == roster, profiles.activeProfileID(in: current) == profileID,
              hasCurrentMembership(membership, visible: store.loadAccounts()) else {
            throw AppError.accessRestricted
        }
        return store
    }

    func connectShare(_ prepare: (MediaShareAccountConfigurationService) throws -> PreparedMediaShareAccount) throws {
        let store = try connectionStore()
        // The local account intersection misses changes to synced, not-yet-connected sources.
        guard let shareSetupMembership,
              try shareSetupMembership.get() == profiles.readActiveAccountIDs(forProfile: profileID)
        else { throw AppError.accessRestricted }
        let service = MediaShareAccountConfigurationService(accountStore: store)
        let prepared = try prepare(service)
        if let previous = prepared.previousAccount,
           !accounts.contains(where: { $0.connectionScopeKey == previous.connectionScopeKey }) {
            throw AppError.accessRestricted
        }
        try service.persist(prepared)
        if let previous = prepared.previousAccount { shares?.retire(previous, removed: false) }
        try attach([prepared.account])
    }

    private func attach(_ added: [Account]) throws {
        let ids = added.map(\.id)
        let existing = try profiles.readActiveAccountIDs(forProfile: profileID) ?? accounts.map(\.id)
        let membership = ids + existing.filter { !ids.contains($0) }
        profiles.setActiveAccountIDs(membership, forProfile: profileID)
        guard try profiles.readActiveAccountIDs(forProfile: profileID) == membership else { throw AppError.invalidResponse }
        if needsSetup { checkpoints.recordReached(.libraries, for: profileID) }
        cloud.signedIn(added)
        try activate(profileID)
        choosingServer = false
    }

    func disconnect(everywhere: Bool = false) {
        guard let library, let store, player == nil, canManageProfiles,
              !everywhere || (cloud.enabled && canManageSync && !cloud.status.isRecovering) else { return }
        cancelPreparation()
        do {
            try validate(profiles.readProfiles())
            try store.remove(id: library.account.id)
            homeWidgets.authorize(nil)
            cloud.signedOut(library.account, everywhere: everywhere)
            trackers?.retire()
            viewer?.trackers = nil
            resetMusicQueue()
            if library.account.server.provider == .mediaShare { shares?.retire(library.account, removed: true) }
            library.deactivate()
            self.library = nil
            for profile in roster where everywhere || !cloud.enabled {
                if let ids = try profiles.readActiveAccountIDs(forProfile: profile.id) {
                    profiles.setActiveAccountIDs(ids.filter { $0 != library.account.id }, forProfile: profile.id)
                }
            }
            try activate(profileID)
        } catch { failure = "Couldn’t remove this account." }
    }

    func cancelPreparation() {
        guard let preparing else { return }
        mediaLinks.finishPreparation()
        cinema.cancel()
        preparing.cancel()
        versionChoice.cancel()
        if let prompt = resumeChoice.prompt { resumeChoice.choose(nil, id: prompt.id) }
        // A pending song lookup owns no tuner or video lease. Keep the
        // outgoing player's report chain rather than waiting on that lookup.
        if !preparingMusic {
            closing = preparing
            closingMusicReports = false
        }

        self.preparing = nil
        loadingVideoSize = nil
        musicCursor.preparing = nil
        busy = false
        if player == nil {
            if musicCursor.suspended == nil { resetMusicQueue() }
            episode = nil
        }
    }

    func setOfflineMode(_ enabled: Bool) {
        guard OfflineMode.shared.isAvailable, enabled != offlineMode, player == nil, !busy,
              !enabled || (library?.downloadSources.contains(where: \.available) == true && !switchingProfile) else { return }
        cancelPreparation()
        resetMusicQueue()
        mediaLinks.cancel()
        setupInvitations.cancel()
        if enabled { homeWidgets.authorize(nil) }
        offline.set(enabled, sources: library?.downloadSources ?? [])
        let ids = Set(accounts.filter { $0.server.provider == .mediaShare }.map(\.id))
        shares?.scope(enabled ? .paused : .init(profileID: profileID, accountKeys: ids))
        library?.revision = UUID()
        cloud.viewerChanged()
    }

    var spoilers: SpoilerSettings { viewer?.spoilers.settings ?? .default }

    func play(_ item: MediaItem, version: MediaVersion? = nil, quality: StreamingQuality? = nil, restart: Bool = false,
              playlistOrigin: VideoPlaylistPlaybackOrigin? = nil) {
        if offlineMode {
            guard let downloads = library?.source(item.sourceAccountID)?.downloads else {
                failure = "This title isn’t downloaded."
                return
            }
            Task {
                guard let saved = await downloads.playable(itemID: version?.sourceItemID ?? item.id,
                                                          version: version?.id ?? item.selectedVersionID) else {
                    if downloads.available { failure = "This title isn’t downloaded." }
                    return
                }
                if offlineMode { await downloads.play(saved, session: self, restart: restart) }
            }
            return
        }
        var playlist: VideoPlaylistPlaybackContext?
        if let origin = playlistOrigin, origin.containsSelection(item) {
            guard let owner = library?.source(origin.accountID), owner.authorized,
                  !origin.playlistID.isEmpty, origin.index >= 0, origin.index < origin.totalCount,
                  MacPlayerShelves.belongs(origin.item, to: origin.accountID) else {
                failure = AppError.accessRestricted.userMessage
                return
            }
            playlist = VideoPlaylistPlaybackContext(origin: origin, provider: owner.provider)
        }
        if playlist == nil, version == nil, !mediaLinks.ownsResumeDecision, item.hasMultipleSources,
           item.sources.contains(where: { $0.kind == item.kind || $0.kind == nil }),
           !item.explicitSourceSelection, !item.explicitVersionSelection, item.editionOpeningSource == nil,
           !item.isExtra, !item.isTrailer, [.movie, .episode, .video].contains(item.kind) {
            guard let library, unlockRequest == nil, !switchingProfile, authorizesLinks(to: library),
                  let selected = library.mergedPlayItem(item) else {
                failure = AppError.accessRestricted.userMessage
                return
            }
            playVideo(selected, quality: quality, restart: restart, playlist: nil, mergedScope: library.discoveryScope)
        } else {
            playVideo(item, version: version, quality: quality, restart: restart, playlist: playlist)
        }
    }

    private func playVideo(_ item: MediaItem, version: MediaVersion? = nil, quality override: StreamingQuality? = nil,
                           restart: Bool = false, continuation: MacPlayer.StreamContinuation? = nil,
                           playlist: VideoPlaylistPlaybackContext?, slot: Int? = nil, replacing current: MacPlayer? = nil,
                           initialPresentation: Bool = true, mergedScope: LibraryMatchScope? = nil) {
        guard !busy || musicCursor.preparing != nil, !switchingProfile,
              player === current || (current == nil && player?.isMusic == true) else { return }
        guard let viewer, let owner = library?.source(item.sourceAccountID) else { failure = AppError.accessRestricted.userMessage; return }
        guard item.locallyValidatedPlayableSource, !item.opensExternalSource else {
            failure = "Title unavailable"
            return
        }
        let streaming = owner.streamingOptions(for: item, quality: override)
        let quality = streaming.quality
        let isCurrent: @MainActor () -> Bool = { [weak self, weak owner] in
            guard let self, let owner, let root = self.library, self.viewer === viewer,
                  root.source(owner.account.id) === owner, owner.authorized,
                  self.unlockRequest == nil, !self.switchingProfile else { return false }
            guard let mergedScope else { return true }
            return root.discoveryScope == mergedScope && self.authorizesLinks(to: root)
        }
        suspendMusic()
        let opened = item.taggingSource(owner.account.id)
        var versionItem = opened
        if current == nil, viewer.locksVideoWindow, externalPlayer.settings.player == .builtIn,
           owner.authorized, isCurrent(), opened.effectiveDiscPlayback(default: viewer.playback.settings.discPlayback) != .openMenu {
            let selected = version ?? opened.selectedVersion ?? (opened.versions.count == 1 ? opened.versions.first : nil)
            if selected?.isExternalSource != true,
               selected?.sourceAccountID == nil || selected?.sourceAccountID == owner.account.id {
                let singleFile = opened.versions.count <= 1 && (selected == nil || selected?.id == opened.versions.first?.id)
                let matching = opened.versions.first { $0.id == selected?.id && $0.sourceAccountID == selected?.sourceAccountID }
                let fallback = matching?.sourceMetadata ?? (singleFile ? opened.mediaInfo : nil)
                loadingVideoSize = MacPlayer.videoSize(for: selected, metadata: selected?.sourceMetadata ?? fallback)
                    ?? MacPlayer.videoSize(for: matching, metadata: singleFile ? opened.mediaInfo : nil)
            }
        }
        prepare(title: item.title, accountID: item.sourceAccountID, selectedItem: item,
                replacing: current, replacingStream: continuation != nil, isCurrent: isCurrent,
                configureVideo: { player, owner, request in
            self.episode = item.kind == .episode && !item.isExtra && !item.isTrailer ? item : nil
            self.episodeQuality = quality
            if let slot { playlist?.advance(to: slot) }
            self.videoPlaylist = playlist
            player.streamContinuation = continuation
            self.configureUpNext(player, item: versionItem, owner: owner)
            self.configureStreamMenu(for: player, item: versionItem, quality: quality, owner: owner, request: request)
        }) { library in
            guard item.sourceAccountID == nil || item.sourceAccountID == library.account.id,
                  version?.isExternalSource != true,
                  version?.sourceAccountID == nil || version?.sourceAccountID == library.account.id else {
                throw AppError.accessRestricted
            }

            let id: String
            let source: String?
            var resume = item.resumePosition
            if let version {
                id = version.sourceItemID ?? item.id
                source = version.playbackMediaSourceID
                versionItem = PlayerVersionSelection.selecting(version.id, in: opened) ?? opened.selectingVersion(source)
                if viewer.versionPreferences.shouldRememberVersion(for: opened) {
                    viewer.versionPreferences.rememberVersion(version, forTitle: DetailPlaybackSelection.versionPreferenceKey(for: opened))
                }
            } else if continuation != nil {
                // A quality change keeps the negotiated file, including the server default.
                id = opened.id
                source = opened.selectedVersionID
            } else if !item.isExtra, !item.isTrailer, [.movie, .episode].contains(item.kind), library.supportsVersionSelection {
                let selected = try await self.versionChoice.prepare(
                    opened, provider: library.provider, settings: viewer.playback, preferences: viewer.versionPreferences,
                    isCurrent: isCurrent
                )
                try self.mediaLinks.checkPreparation(in: self, source: library)
                guard isCurrent(), selected.sourceAccountID == library.account.id, !selected.opensExternalSource,
                      selected.locallyValidatedPlayableSource else { throw AppError.accessRestricted }
                id = selected.id
                source = selected.selectedVersionID
                versionItem = selected
                // File selection can re-project the peer's progress over the merged Home position.
                if mergedScope == nil { resume = selected.resumePosition }
                else { versionItem.resumePosition = resume }
            } else {
                id = item.id
                source = nil
            }
            let freshPlay = initialPresentation && continuation == nil && current == nil && slot == nil
            var fromBeginning = restart
            if freshPlay, !self.mediaLinks.ownsResumeDecision, !item.isTrailer, !item.isExtra,
               versionItem.effectiveDiscPlayback(default: viewer.playback.settings.discPlayback) != .openMenu,
               let resume, resume.isFinite,
               viewer.playback.settings.shouldAskBeforeResuming(at: resume, fromBeginning: restart) {
                fromBeginning = try await self.resumeChoice.startOver(at: resume)
                try Task.checkCancellation()
                guard isCurrent() else { throw AppError.accessRestricted }
            }
            if freshPlay {
                try await self.cinema.run(before: versionItem, startPosition: fromBeginning ? 0 : resume ?? 0,
                                          session: self, volume: self.volume)
                try self.mediaLinks.checkPreparation(in: self, source: library)
            }
            let memory = viewer.trackMemory(accountID: library.account.id)
            let policy = viewer.audioPolicy.resolvedPolicy(settings: viewer.playback.settings)
            let continuing = continuation?.audio
            let original = continuing == nil && library.provider.kind != .mediaShare
                ? await memory.resolvedOriginalAudioLanguage(for: versionItem, policy: policy)
                : ContentClassifier.originalAudioLanguage(for: versionItem)
            try self.mediaLinks.checkPreparation(in: self, source: library)
            guard isCurrent() else { throw AppError.accessRestricted }
            let languages = continuing?.language.map { [$0] }
                ?? memory.preferredAudioLanguages(for: versionItem, policy: policy, originalLanguage: original)
            // A merged rewatch must negotiate zero, not the selected server's default offset.
            let startPosition = fromBeginning ? 0 : continuation?.position
                ?? resume.map { library.playback.settings.resumeRewindInterval.applied(to: $0) }
                ?? (mergedScope == nil ? nil : 0)
            var request: PlaybackRequest
            if let provider = library.provider as? any StreamingQualityProviding {
                var options = streaming
                memory.configureAudio(in: &options, for: versionItem, languages: languages, continuing: continuing)
                if let continuation {
                    continuation.configureSubtitles(in: &options)
                } else {
                    viewer.subtitleSelection(for: versionItem, remembered: memory.rememberedSubtitle(for: versionItem))?
                        .configure(&options)
                }
                options.startPosition = startPosition
                request = try await AutomaticPlaybackRecovery.resolve(
                    item: version == nil && continuation == nil ? versionItem : nil,
                    sourceID: source, mode: viewer.playback.settings.versionSelectionMode,
                    provider: provider, profileID: viewer.profileID, capabilities: .detected(), isCurrent: isCurrent
                ) { candidate in
                    try await provider.playbackInfo(for: id, mediaSourceID: candidate, forceTranscode: false, streaming: options)
                }
                if let selected = request.item.selectedVersionID { versionItem.selectedVersionID = selected }
            } else {
                guard quality == .original else { throw AppError.invalidResponse }
                request = try await library.provider.playbackInfo(for: id, mediaSourceID: source, forceTranscode: false)
            }
            if mergedScope != nil, let startPosition {
                request.startPosition = startPosition
            } else if !streaming.requiresConversionPolicy {
                request.startPosition = library.playback.settings.resumeRewindInterval.applied(to: request.startPosition)
            }
            if request.item.id == versionItem.id, request.item.kind == versionItem.kind {
                request.item.seriesID = request.item.seriesID ?? versionItem.seriesID
                request.item.providerIDs.merge(versionItem.providerIDs) { existing, _ in existing }
                request.item.originalLanguage = request.item.originalLanguage ?? versionItem.originalLanguage
                if request.item.genres.isEmpty { request.item.genres = versionItem.genres }
                if request.item.tags.isEmpty { request.item.tags = versionItem.tags }
            }
            request.preferredAudioLanguages = continuing?.language.map { [$0] }
                ?? memory.preferredAudioLanguages(for: request.item, policy: policy,
                                                  originalLanguage: ContentClassifier.originalAudioLanguage(for: request.item) ?? original)
            request.videoUpscaling = ContentClassifier.videoUpscaling(viewer.playback.settings.videoUpscaling, for: request.item)
            memory.resolveAudioTrack(in: &request, continuing: continuing)
            if let continuation { request.startPosition = continuation.position }
            if fromBeginning || item.isTrailer || item.isExtra { request.startPosition = 0 }
            if item.isTrailer || item.isExtra { request.suppressOrdinaryWatchReporting = true }
            return .video(request)
        }
    }

    private func configureStreamMenu(for player: MacPlayer, item: MediaItem, quality: StreamingQuality,
                                     owner: MacLibrary, request: PlaybackRequest) {
        guard [.movie, .episode, .video].contains(item.kind), !item.isExtra, !item.isTrailer,
              item.sourceAccountID == owner.account.id, request.item.id == item.id else { return }
        let versions = owner.supportsVersionSelection && item.kind != .video ? PlayerVersionSelection.versions(for: item) : []
        let support = (owner.provider as? any StreamingQualityProviding)?.streamingQualitySupport
        guard versions.count > 1 || support != nil else { return }
        let sourceID: String?
        if case .authenticatedHTTP(let locator) = request.playbackSource {
            sourceID = locator.mediaSourceID ?? item.selectedVersionID
        } else {
            sourceID = item.selectedVersionID
        }
        let current = versions.first { PlayerVersionSelection.isSelected($0, item: item, mediaSourceID: sourceID) }?.id
        player.streamMenu = .init(versions: versions, selectedID: current, support: support, quality: quality, hideText: { [weak self] in
            self?.spoilers.shouldHideText(for: item) ?? true
        }) { [weak self, weak player, weak owner] change in
            guard let self, let player, self.player === player, !self.busy,
                  let owner, self.library?.source(owner.account.id) === owner, owner.authorized,
                  let continuation = player.continuationForStreamChange() else { return }
            let playlist = self.videoPlaylist
            switch change {
            case .version(let id):
                guard id != current, let version = versions.first(where: { $0.id == id }),
                      let target = PlayerVersionSelection.selecting(id, in: item),
                      target.sourceAccountID == owner.account.id, target.locallyValidatedPlayableSource,
                      !target.opensExternalSource else { return }
                self.stopPlayer()
                self.playVideo(target, version: version, quality: quality, continuation: continuation, playlist: playlist)
            case .quality(let choice):
                guard choice != quality, let support, support.validationMessage(for: choice) == nil else { return }
                self.stopPlayer()
                self.playVideo(item.selectingVersion(sourceID), quality: choice, continuation: continuation, playlist: playlist)
            }
        }
    }

    func finished(_ finished: MacPlayer) {
        guard player === finished else { return }
        if finished.isMusic {
            if !musicFinished { advance(.ended) }
            return
        }
        let current = episode
        let download = playingDownload
        let playlist = videoPlaylist
        closePlayer()
        if let playlist {
            if viewer?.playback.settings.autoPlayNextPlaylistItem == true,
               playlist.currentIndex + 1 < playlist.totalCount {
                preparePlaylistSlot(playlist.currentIndex + 1, in: playlist, from: nil)
            }
            return
        }
        guard let current, let library = library?.source(current.sourceAccountID),
              library.playback.settings.autoPlayNextEpisode else { return }
        busy = true
        let previous = closing
        preparing = Task {
            do {
                await previous?.value
                try Task.checkCancellation()
                if let download {
                    let next = await download.next(after: current)
                    try Task.checkCancellation()
                    busy = false
                    preparing = nil
                    if let next { await download.play(next, session: self) }
                    return
                }
                let next = try await library.followingEpisode(after: current)
                try Task.checkCancellation()
                guard self.library?.source(library.account.id) === library else { return }
                busy = false
                preparing = nil
                if let next, next.kind == .episode, !next.isMetadataOnlyEpisode, next.locallyValidatedPlayableSource, !next.opensExternalSource {
                    playVideo(next.taggingSource(library.account.id), quality: episodeQuality, playlist: nil, initialPresentation: false)
                }
            } catch {
                guard !Task.isCancelled else { return }
                busy = false
                preparing = nil
                failure = "Couldn’t load the next episode."
            }
        }
    }

    func playPlaylistSlot(_ index: Int, in playlist: VideoPlaylistPlaybackContext, from current: MacPlayer) {
        guard videoPlaylist === playlist, current.canChangeStream else { return }
        preparePlaylistSlot(index, in: playlist, from: current)
    }

    private func preparePlaylistSlot(_ index: Int, in playlist: VideoPlaylistPlaybackContext, from current: MacPlayer?) {
        guard !busy, player === current,
              index >= 0, index < playlist.totalCount, index != playlist.currentIndex,
              let owner = library?.source(playlist.accountID), owner.authorized, owner.profileID == profileID else { return }
        let quality = episodeQuality
        let previous = closing
        busy = true
        preparing = Task {
            do {
                await previous?.value
                try Task.checkCancellation()
                let item = try await playlist.item(at: index)
                try Task.checkCancellation()
                guard player === current, library?.source(playlist.accountID) === owner, owner.authorized,
                      owner.profileID == profileID, unlockRequest == nil else { throw AppError.accessRestricted }
                guard let item, MacPlayerShelves.belongs(item, to: playlist.accountID),
                      [.movie, .episode, .video].contains(item.kind), item.locallyValidatedPlayableSource,
                      !item.isMetadataOnlyEpisode, !item.opensExternalSource, !item.isUpcomingUnaired else {
                    throw AppError.notFound
                }
                busy = false
                preparing = nil
                playVideo(item, quality: quality, playlist: playlist, slot: index, replacing: current)
            } catch {
                guard !Task.isCancelled else { return }
                busy = false
                preparing = nil
                failure = (error as? AppError)?.userMessage ?? "Couldn’t load the playlist."
            }
        }
    }

    func recheckLiveTVAccess() {
        library?.reconcileLiveTVSources()
        guard let livePlayback else { return }
        livePlayback.coordinator.validateAuthorization()
        if livePlayback.coordinator.panes.contains(where: { $0.preparation.current != nil }) {
            livePlayback.synchronize()
        } else {
            closePlayer()
            failure = AppError.accessRestricted.userMessage
        }
    }

    func adoptLivePlayer(_ next: MacPlayer, from owner: MacLibrary, in playback: MacLivePlayback) {
        guard livePlayback === playback, let player, next !== player else { return }
        volume = player.volume
        player.volume = 0
        player.pointerOverControls = false
        if publishesSystemPlayback { player.resignSystemPlayback() }
        present(next, selectedItem: nil, owner: owner)
        next.reveal()
    }

    func tune(_ route: HomeLiveTVRoute) {
        guard !busy || musicCursor.preparing != nil, !switchingProfile, !offlineMode else { return }
        guard let catalog = library?.liveCatalog,
              let (owner, channel) = try? catalog.resolve(route) else {
            failure = AppError.accessRestricted.userMessage
            return
        }
        suspendMusic()
        let live = MacLivePlayback(session: self, catalog: catalog)
        prepare(title: channel.name, accountID: owner.account.id, live: live, isCurrent: {
            (try? catalog.resolve(route).0) === owner
        }) { library in
            guard library === owner else { throw AppError.accessRestricted }
            return try await live.open(route)
        }
    }

    private func resetMusicQueue() {
        musicOrder = MusicQueueOrder()
        musicSections = [:]
        musicCursor = MusicCursor()
    }

    // Keep only the authorized queue and position. Never retain a player or
    // stream URL that could resume transport when the video surface disappears.
    private func suspendMusic() {
        musicPanel = nil
        if let owner = musicCursor.preparing {
            if musicLibrariesAvailable, owner.authorized {
                let saved = musicCursor.suspended
                musicCursor.suspended = MusicReturn(position: saved?.position ?? 0, volume: saved?.volume ?? volume, owner: owner)
            }
            cancelPreparation()
            return
        }
        guard let player, player.isMusic else { return }
        if let position = player.musicResumePosition, musicLibrariesAvailable,
           let owner = library?.source(queue[queueIndex].sourceAccountID), owner.authorized {
            musicCursor.suspended = MusicReturn(position: position, volume: player.volume, owner: owner)
        }
        stopPlayer()
    }

    var musicReturn: MusicReturn? {
        guard player == nil, !busy, unlockRequest == nil, let suspendedMusic = musicCursor.suspended,
              musicLibrariesAvailable else { return nil }
        return suspendedMusic
    }

    func resumeMusic(_ id: UUID) {
        guard player == nil, !busy, unlockRequest == nil, let suspended = musicCursor.suspended, suspended.id == id else { return }
        guard musicLibrariesAvailable else {
            resetMusicQueue()
            failure = AppError.accessRestricted.userMessage
            return
        }
        prepareMusic(owner: suspended.owner, position: suspended.position)
    }

    func discardMusic(_ id: UUID) {
        guard musicReturn?.id == id else { return }
        resetMusicQueue()
    }

    func playTracks(_ tracks: [MusicTrack], startingAt index: Int, shuffled: Bool = false,
                    from scope: MacMusicScope? = nil, replaceCurrent: Bool = false) {
        guard tracks.indices.contains(index) else { return }
        var sections: [String: Set<Int>] = [:]
        if let scope {
            guard scope.isCurrent(in: self), tracks.allSatisfy({ $0.sourceAccountID == scope.accountID }) else {
                failure = AppError.accessRestricted.userMessage
                return
            }
            sections[scope.section.id] = Set(tracks.indices)
        }
        if !shuffled, !replaceCurrent, let player, player.isMusic, !player.failed, !musicFinished, !busy,
           !switchingProfile, let current = playingTrack, current.isSameQueueEntry(as: tracks[index]),
           musicCursor.owner?.authorized == true {
            showNowPlaying()
            return
        }
        let order = MusicQueueOrder(tracks, shuffled: shuffled)
        startMusic(order, at: shuffled ? 0 : index, sections: sections)
    }

    private func startMusic(_ order: MusicQueueOrder, at index: Int, sections: [String: Set<Int>],
                            travel: MusicSkipDirection? = nil, position: TimeInterval? = nil) {
        let tracks = order.tracks
        guard let library, tracks.indices.contains(index), !busy || preparingMusic, !switchingProfile,
              player == nil || player?.isMusic == true else { return }
        let ownerID = tracks[index].sourceAccountID ?? library.account.id
        guard let owner = library.source(ownerID), owner.authorized, owner.profileID == profileID, viewer === owner.viewer,
              musicLibrariesAvailable(sections, in: library, owner: owner),
              tracks.allSatisfy({ !$0.id.isEmpty && ($0.sourceAccountID ?? library.account.id) == ownerID }) else {
            failure = AppError.accessRestricted.userMessage
            return
        }
        let panel = musicPanel
        // Stopping the outgoing decoder can synchronously deliver a final clock update.
        // Keep the authorized queue and its presentation mounted through that handoff.
        if player != nil { stopPlayer(replacingSong: true) }
        else if preparingMusic { cancelPreparation() }
        musicOrder = order
        musicSections = sections
        musicCursor = MusicCursor(index: index, panel: panel, owner: owner)
        if let travel { musicSkip.record(travel) }
        prepareMusic(owner: owner, position: position)
    }

    private func prepareMusic(owner: MacLibrary, position: TimeInterval? = nil) {
        let tracks = queue
        let index = queueIndex
        let track = tracks[index]
        musicCursor.preparing = owner
        prepare(title: track.title, accountID: owner.account.id) { library in
            guard owner === library, self.musicLibrariesAvailable, !self.switchingProfile else {
                throw AppError.accessRestricted
            }
            guard let music = library.provider as? any MusicProvider else { throw AppError.invalidResponse }
            var request = try await music.audioPlaybackInfo(for: track.id, queueContext: tracks.map(\.id))
            try Task.checkCancellation()
            guard request.track.id == track.id, request.track.sourceAccountID.map({ $0 == owner.account.id }) ?? true else {
                throw AppError.invalidResponse
            }
            if let position { request.startPosition = position }
            request.queue = tracks
            request.queueIndex = index
            return .audio(request)
        }
    }

    enum QueuePosition { case next, last }

    private func musicLibrariesAvailable(_ sections: [String: Set<Int>], in library: MacLibrary, owner: MacLibrary) -> Bool {
        sections.keys.allSatisfy { id in
            library.home.isEnabled("\(owner.account.id):\(id)") && owner.libraries.contains { $0.id == id && $0.isMusic }
        }
    }

    var musicLibrariesAvailable: Bool {
        guard queue.indices.contains(queueIndex), let library, let owner = library.source(queue[queueIndex].sourceAccountID),
              owner === musicCursor.owner, viewer === owner.viewer, owner.profileID == profileID else { return false }
        if let suspended = musicCursor.suspended, suspended.owner !== owner || !owner.authorized { return false }
        return musicLibrariesAvailable(musicSections, in: library, owner: owner)
    }

    func retireUnavailableMusic() {
        guard !queue.isEmpty, !musicLibrariesAvailable else { return }
        if musicCursor.suspended != nil {
            if musicCursor.preparing != nil { cancelPreparation() }
            resetMusicQueue()
            return
        }
        cancelPreparation()
        closePlayer()
    }

    func canQueueMusic(from accountID: String) -> Bool {
        guard player?.isMusic == true, !busy, !switchingProfile, musicLibrariesAvailable else { return false }
        return (queue[queueIndex].sourceAccountID ?? library?.account.id) == accountID
    }

    func enqueue(_ tracks: [MusicTrack], at position: QueuePosition, from scope: MacMusicScope, for current: MacPlayer) {
        guard !tracks.isEmpty, player === current, canQueueMusic(from: scope.accountID) else { return }
        guard scope.isCurrent(in: self), tracks.allSatisfy({ !$0.id.isEmpty && $0.sourceAccountID == scope.accountID }) else {
            failure = AppError.accessRestricted.userMessage
            return
        }
        let start = position == .next ? queueIndex + 1 : queue.count
        musicOrder.insert(tracks, after: queueIndex, playNext: position == .next)
        musicSections[scope.section.id, default: []].formUnion(queueOccurrences[start..<(start + tracks.count)])
        refreshMusicCommands()
    }

    enum MusicQueueEdit {
        case play(Int)
        case move(Int, by: Int)
        case clearHistory, clearUpNext, shuffle
    }

    func editQueue(_ edit: MusicQueueEdit, for current: MacPlayer) {
        guard player === current, current.isMusic, !busy, !switchingProfile,
              musicLibrariesAvailable, let library,
              library.source(queue[queueIndex].sourceAccountID)?.authorized == true else { return }
        switch edit {
        case .play(let id):
            guard let index = musicOrder.occurrences.firstIndex(of: id), index != queueIndex || musicFinished else { return }
            startMusic(musicOrder, at: index, sections: musicSections, travel: index < queueIndex ? .backward : .forward)
        case .move(let id, let delta):
            guard let index = musicOrder.occurrences.firstIndex(of: id), index > queueIndex else { return }
            let offset = index - queueIndex - 1
            _ = musicOrder.moveUpNext(after: queueIndex, fromOffset: offset, toOffset: offset + delta)
        case .clearHistory:
            musicOrder.clearHistory(before: queueIndex)
            musicCursor.index = 0
            retainQueuedSections()
        case .clearUpNext:
            musicOrder.clearUpNext(after: queueIndex)
            retainQueuedSections()
        case .shuffle:
            musicCursor.index = musicOrder.toggleShuffle(keeping: queueIndex)
        }
        refreshMusicCommands()
    }

    func musicStep(_ command: MusicTransportCommand) -> MusicQueueOrder.Step? {
        musicOrder.step(command, at: queueIndex, repeatMode: repeatMode,
                        restartPrevious: command == .previous && !musicFinished && player?.restartsSongOnPrevious == true)
    }

    func refreshMusicCommands() {
        guard publishesSystemPlayback, let player, player.isMusic, musicLibrariesAvailable else { return }
        @MainActor func action(_ command: MusicTransportCommand) -> (@MainActor @Sendable () -> Void)? {
            guard musicStep(command) != nil else { return nil }
            return { [weak self, weak player] in
                guard let self, let player, self.player === player else { return }
                self.advance(command)
            }
        }
        player.setSystemTrackCommands(next: action(.next), previous: action(.previous))
    }

    private func retainQueuedSections() {
        let remaining = Set(queueOccurrences)
        musicSections = musicSections.compactMapValues { ids in
            let retained = ids.intersection(remaining)
            return retained.isEmpty ? nil : retained
        }
    }

    func toggleMusic(_ current: MacPlayer) {
        guard player === current, current.isMusic, !busy, !switchingProfile, musicLibrariesAvailable,
              musicCursor.owner?.authorized == true else { return }
        if musicFinished || current.failed {
            startMusic(musicOrder, at: queueIndex, sections: musicSections)
        } else {
            current.toggle()
        }
    }

    func seekMusic(to position: TimeInterval, for current: MacPlayer) {
        guard player === current, current.isMusic, position.isFinite, position >= 0, !busy,
              !switchingProfile, musicLibrariesAvailable, musicCursor.owner?.authorized == true else { return }
        if musicFinished {
            startMusic(musicOrder, at: queueIndex, sections: musicSections, position: position)
        } else {
            current.seek(position)
        }
    }

    func advance(_ command: MusicTransportCommand) {
        guard let player, player.isMusic, musicCursor.suspended == nil, !busy, !switchingProfile,
              command != .ended || !musicFinished else { return }
        guard musicLibrariesAvailable else { retireUnavailableMusic(); return }
        guard library?.source(queue[queueIndex].sourceAccountID)?.authorized == true else {
            closePlayer()
            failure = AppError.accessRestricted.userMessage
            return
        }
        let travel: MusicSkipDirection = command == .previous ? .backward : .forward
        switch musicStep(command) {
        case .restart:
            if player.seek(0) != nil { musicSkip.record(travel) }
            else { startMusic(musicOrder, at: queueIndex, sections: musicSections, travel: travel) }
        case .play(let index):
            startMusic(musicOrder, at: index, sections: musicSections, travel: travel)
        case .reshuffle:
            var order = musicOrder
            order.reshuffle(avoiding: queueIndex)
            startMusic(order, at: 0, sections: musicSections, travel: travel)
        case .finish:
            // End the reporting session once, but keep the final occurrence and
            // edited queue visible until the listener replays or closes them.
            musicCursor.finished = true
            closing = player.stop()
            closingMusicReports = true
        case nil: break
        }
    }

    func switchVideo(to item: MediaItem, from current: MacPlayer) {
        guard player === current, current.canChangeStream, !busy else { return }
        guard let accountID = item.sourceAccountID, let owner = library?.source(accountID),
              owner.authorized, owner.profileID == profileID, item.locallyValidatedPlayableSource,
              !item.opensExternalSource, !item.isMetadataOnlyEpisode else {
            failure = AppError.accessRestricted.userMessage
            return
        }
        let sameSeries = episode?.seriesID != nil && episode?.seriesID == item.seriesID
            && library?.source(episode?.sourceAccountID) === owner
        let quality = sameSeries ? episodeQuality : nil
        playVideo(item, quality: quality, playlist: nil, replacing: current)
    }

    func acceptsPlaybackCommands(for player: MacPlayer) -> Bool {
        guard self.player === player, !busy, !switchingProfile else { return false }
        if player.isMusic && !musicLibrariesAvailable { return false }
        guard let playbackOwner else { return true }
        guard let owner = library?.source(playbackOwner.accountID) else { return false }
        return owner.contextID == playbackOwner.activation && owner.authorized && profileID == owner.profileID
    }

    private func present(_ player: MacPlayer, selectedItem: MediaItem?, owner: MacLibrary? = nil) {
        if let trackers, let owner {
            player.onPlaybackReport = trackers.reporter(for: owner)
            let permitsSource = player.permitsPlaybackReport
            player.permitsPlaybackReport = { [weak trackers, weak owner] in
                trackers?.authorized == true && owner?.authorized == true && permitsSource()
            }
        }
        if let item = selectedItem, item.kind == .episode, let model = viewer?.spoilers {
            player.episodeTitle = { model.settings.title(for: item) }
        }
        if !player.isMusic {
            player.deviceDefaults = defaults
            player.preferences = viewer?.playback
            if let viewer {
                let memory = viewer.trackMemory(accountID: owner?.account.id ?? selectedItem?.sourceAccountID)
                player.configureTrackMemory(memory) { item in
                    viewer.subtitleSelection(for: item, remembered: memory.rememberedSubtitle(for: item))
                }
            }
            if let owner, let root = library {
                player.onVideoStart = { [weak self, weak root, weak owner] item in
                    guard let self, let root, let owner, self.library === root, self.unlockRequest == nil,
                          self.viewer === root.viewer, root.source(owner.account.id) === owner, owner.authorized else { return }
                    root.feeds.recordPlayback(item, owner: owner)
                }
            }
            if let item = selectedItem, let viewer {
                player.category = ContentClassifier.subtitleCategory(for: item)
                player.panelContent = MacPlaybackPanel(item: item, owner: owner, session: self, player: player,
                                                       spoilers: viewer.spoilers)
            }
        }
        if player.isMusic, let suspended = musicCursor.suspended {
            volume = suspended.volume
            musicCursor.suspended = nil
        }
        player.volume = volume
        if player.isMusic, let owner {
            player.onMusicStopReport = { [weak self, weak owner] progress in
                guard let self, let owner, self.library?.source(owner.account.id) === owner,
                      owner.profileID == self.profileID, owner.authorized else { return }
                do { _ = try await owner.provider.recordCompletedMusicPlay(progress, event: .stop) }
                catch { PlozzLog.playback.error("Couldn’t record the completed music play.") }
                guard self.library?.source(owner.account.id) === owner, owner.profileID == self.profileID,
                      owner.authorized else { return }
                owner.musicHistoryRevision &+= 1
            }
        }
        playbackOwner = owner.map { ($0.account.id, $0.contextID) }
        if publishesSystemPlayback {
            player.enableSystemPlayback { [weak self, weak player] in
                guard let player else { return false }
                return self?.acceptsPlaybackCommands(for: player) == true
            }
            player.setSystemMedia(track: player.isMusic ? playingTrack : nil)
        }
        if !player.isMusic, livePlayback?.coordinator.isEnabled != true, !player.failed {
            player.awaitingWindowFit = windowObserver != nil && (viewer?.locksVideoWindow ?? true)
            windowObserver?.follow(player, locked: viewer?.locksVideoWindow ?? true, loading: nil)
        }
        self.player = player
        refreshMusicCommands()
    }

    private func prepare(title: String, accountID: String? = nil, selectedItem: MediaItem? = nil, // l10n:content — media title
                         live: MacLivePlayback? = nil,
                         replacing current: MacPlayer? = nil,
                         replacingStream: Bool = false,
                         isCurrent: @escaping @MainActor () -> Bool = { true },
                         configureVideo: (@MainActor (MacPlayer, MacLibrary, PlaybackRequest) -> Void)? = nil,
                         negotiate: @escaping @MainActor (MacLibrary) async throws -> MacPlaybackRequest) {
        guard player === current, !busy else { return }
        guard let library = library?.source(accountID) else { failure = AppError.accessRestricted.userMessage; return }
        busy = true
        // The outgoing audio decoder stopped synchronously. Order the server
        // reports, but don't block the next song on their network round trip.
        let previousReports = preparingMusic && closingMusicReports ? closing : nil
        let previous = previousReports == nil ? closing : nil
        preparing = Task {
            defer {
                if !Task.isCancelled {
                    self.mediaLinks.finishPreparation()
                    loadingVideoSize = nil
                    busy = false
                    preparing = nil
                    musicCursor.preparing = nil
                }
                // A successful stream change stays in the player. Refresh Home only on exit.
                if replacingStream, player == nil, self.library?.source(library.account.id) === library {
                    self.library?.revision = UUID()
                }
            }
            var pending: MacPlaybackRequest?
            do {
                await previous?.value
                try mediaLinks.checkPreparation(in: self, source: library)
                guard library.authorized, isCurrent() else { throw AppError.unauthorized }
                let request = try await negotiate(library)
                pending = request
                try mediaLinks.checkPreparation(in: self, source: library)
                guard isCurrent() else { throw AppError.accessRestricted }
                // Keep the current player, drawer and slot intact through the version sheet.
                if let current {
                    guard player === current, current.canChangeStream, self.library?.source(library.account.id) === library,
                          library.authorized, self.unlockRequest == nil else { throw AppError.accessRestricted }
                    stopPlayer()
                    await closing?.value
                    try mediaLinks.checkPreparation(in: self, source: library)
                }
                if request.playbackSource?.requiresNetworkFileResolver == true || library.provider.kind == .mediaShare {
                    guard case .video(let video) = request else { throw AppError.invalidResponse }
                    let player = try sharePlayer(for: video, title: title, owner: library)
                    configureVideo?(player, library, video)
                    present(player, selectedItem: selectedItem, owner: library)
                    return
                }
                let url: URL
                if let live {
                    guard let resolved = live.coordinator.audiblePane?.preparation.current?.resolvedURL else {
                        throw AppError.accessRestricted
                    }
                    url = resolved
                } else {
                    switch request.playbackSource {
                    case .authenticatedHTTP(let locator): url = try await library.resolver.resolve(locator)
                    case .publicURL(let source): url = source.url
                    case nil:
                        guard let stream = request.streamURL else { throw AppError.invalidResponse }
                        url = stream
                    default: throw AppError.invalidResponse
                    }
                }
                try Task.checkCancellation()
                guard self.library?.source(library.account.id) === library, library.authorized, isCurrent() else {
                    throw AppError.unauthorized
                }
                if case .audio(let audio) = request {
                    guard musicLibrariesAvailable, !switchingProfile else { throw AppError.accessRestricted }
                    musicCursor.details = queue[queueIndex].fillingMusicDetails(from: audio.track)
                }
                try mediaLinks.checkPreparation(in: self, source: library)
                if current == nil, !replacingStream, let selectedItem, case .video(let video) = request,
                   try await MacExternalPlayer.launch(item: selectedItem, request: video, url: url, library: library,
                                                      model: externalPlayer, isCurrent: {
                       isCurrent() && self.player == nil
                   }) {
                    await request.release(on: library.provider)
                    return
                }
                try mediaLinks.checkPreparation(in: self, source: library)
                if case .video = request { PlaybackFileWarmer.shared.playbackWillOpen(url) }
                let player = try MacPlayer(url: url, title: title, request: request, provider: library.provider,
                                           settings: library.playback.settings, subtitles: library.subtitles,
                                           previousMusicReports: previousReports) { [weak owner = library] locator in
                    guard let owner, owner.authorized else { throw AppError.unauthorized }
                    let url = try await owner.resolver.resolve(locator)
                    guard owner.authorized else { throw AppError.unauthorized }
                    return url
                }
                if let live {
                    livePlayback = live
                    player.liveBuffer = liveBuffer
                    live.attachPrimary(player)
                }
                if case .video(let video) = request { configureVideo?(player, library, video) }
                present(player, selectedItem: selectedItem, owner: library)
            } catch {
                if let pending { await pending.release(on: library.provider) }
                if !Task.isCancelled {
                    if player == nil {
                        episode = nil
                        if musicCursor.suspended == nil || !musicLibrariesAvailable { resetMusicQueue() }
                    }
                    guard !(error is CancellationError), (error as? AppError) != .cancelled else { return }
                    failure = (error as? StreamingQualityError)?.userMessage
                        ?? (error as? LiveTVPlaybackPreparationError)?.userDescription
                        ?? (error as? AppError)?.userMessage ?? "Couldn’t prepare playback."
                }
            }
        }
    }

    func open(_ url: URL, title: String? = nil) { // l10n:content — file name
        guard canOpenFile else { failure = AppError.accessRestricted.userMessage; return }
        openLocal(url, title: title, playback: nil)
    }

    func openDownload(_ playback: MacDownloadPlayback) {
        guard !switchingProfile, !choosingServer, !needsUnlock, activeProfile?.isKids == false,
              let owner = playback.downloads.owner, library?.source(owner.account.id) === owner,
              let url = playback.request.streamURL, url.isFileURL else {
            failure = AppError.accessRestricted.userMessage
            return
        }
        openLocal(url, title: playback.request.item.title, playback: playback)
    }

    private func openLocal(_ url: URL, title: String?, playback: MacDownloadPlayback?) { // l10n:content — file or download name
        guard url.isFileURL, !busy || musicCursor.preparing != nil, player == nil || player?.isMusic == true else { return }
        suspendMusic()
        do {
            var video = playback?.request
            if var request = video, let viewer {
                let memory = viewer.trackMemory(accountID: request.item.sourceAccountID)
                request.preferredAudioLanguages = memory.preferredAudioLanguages(
                    for: request.item, policy: viewer.audioPolicy.resolvedPolicy(settings: viewer.playback.settings),
                    originalLanguage: ContentClassifier.originalAudioLanguage(for: request.item))
                memory.resolveAudioTrack(in: &request)
                video = request
            }
            let player = try MacPlayer(url: url, title: title ?? url.deletingPathExtension().lastPathComponent,
                                       request: video.map(MacPlaybackRequest.video), provider: playback?.downloads.offline,
                                       settings: viewer?.playback.settings ?? .default, subtitles: viewer?.subtitles)
            present(player, selectedItem: video?.item)
            if let download = playback?.downloads, let owner = download.owner, let item = video?.item {
                playingDownload = download
                episode = item.kind == .episode ? item : nil
                player.onPlaybackReport = trackers?.reporter(for: owner, downloaded: true)
                player.permitsPlaybackReport = { [weak download] in download?.available == true }
            }
        }
        catch { failure = "Couldn’t open the player." }
    }

    func closePlayer() {
        if cinema.player != nil { cancelPreparation(); return }
        guard let player else {
            if musicCursor.preparing != nil { cancelPreparation() }
            if musicCursor.suspended != nil { resetMusicQueue() }
            return
        }
        if busy { cancelPreparation() }
        stopPlayer()
        if let library, let stopped = closing, !player.isMusic, !player.isLive {
            Task {
                await stopped.value
                if self.library === library { library.revision = UUID() }
            }
        }
    }

    private func stopPlayer(replacingSong: Bool = false) {
        guard let player else { return }
        videoPlaylist = nil
        volume = player.volume
        episode = nil
        playingDownload = nil
        if player.isMusic && musicCursor.suspended == nil && !replacingSong { resetMusicQueue() }
        closing = livePlayback?.stop() ?? player.stop()
        livePlayback = nil
        closingMusicReports = player.isMusic
        self.player = nil
        playbackOwner = nil
    }
}

struct MacTitleActions: ViewModifier {
    @Environment(MacSession.self) private var session

    func body(content: Content) -> some View {
        content
            .environment(\.mdbListService, session.switchingProfile || session.offlineMode ? nil : session.library?.activeMDBList)
            .environment(session.viewer?.detailPage)
            .environment(session.viewer?.spoilers)
    }
}

extension View {
    func macMediaPreferences(_ viewer: MacViewer?) -> some View {
        let watch = viewer?.watchStatus
        return environment(\.plozzShowsContentRatings, viewer?.contentRatings.showsRatings ?? ContentRatingSettingsStore.defaultShowsRatings)
            .environment(\.macCardScale, (viewer?.density.density ?? .default).scale)
            .environment(\.plozzWatchStatusIndicator, watch?.indicator ?? .default)
            .environment(\.plozzWatchIndicatorColor, watch?.color ?? .default)
            .environment(\.plozzShowsUnwatchedEpisodeCount, watch?.showsUnwatchedEpisodeCount
                         ?? WatchStatusIndicatorSettingsStore.defaultShowsUnwatchedEpisodeCount)
            .environment(\.plozzEpisodeCountBadgeStyle, watch?.episodeCountStyle ?? .default)
            .environment(\.plozzShowsProgressBars, watch?.showsProgressBars ?? WatchStatusIndicatorSettingsStore.defaultShowsProgressBars)
    }
}

public struct MacRootView: View {
    public static let defaultWindowSize = CGSize(width: 1240, height: 800)

    @State private var session: MacSession
    @State private var musicDock = MacMusicDockGeometry()

    public init() { self.init(session: MacSession()) }

    public init(session: MacSession) {
        _session = State(initialValue: session)
    }

    private var browser: some View {
        ZStack {
            if session.cloud.service != nil && session.cloud.restoration.phase != .hidden {
                MacCloudRestoration(cloud: session.cloud)
            } else if session.cloud.needsChoice && session.needsSetup && session.canManageSync {
                MacCloudOnboarding(cloud: session.cloud)
            } else if let library = session.library {
                Group {
                    if let viewer = session.viewer, session.needsSetup, let profile = session.roster.first(where: { $0.id == session.profileID }) {
                        MacFirstRun(viewer: viewer, profile: profile)
                    } else if session.offlineMode {
                        MacOfflineBrowser(library: library)
                    } else {
                        MacBrowser(library: library)
                            .task(id: library.viewer.discovery?.mediaRequestServers, priority: .utility) {
                                guard let discovery = library.viewer.discovery else { return }
                                await discovery.seer.refreshRequestServers(discovery.mediaRequestServers) { [weak discovery] in
                                    discovery?.mediaRequestServers
                                }
                            }
                            .preference(key: SidebarWindowControls.self, value: true)
                            .modifier(MacAmbientScope(session: session, library: library))
                            .modifier(MacLiveGuideLifecycle(library: library))
                            .modifier(MacHomeReleaseLifecycle(library: library))
                            .id(ObjectIdentifier(library))
                    }
                }
                    .task(id: library.homeRequest) { if !session.offlineMode { await library.refresh() } }
                    .task(id: library.serverHomeRequest) {
                        if !session.offlineMode { await library.shelves.loadServerRows(for: library) }
                    }
                    .onChange(of: session.musicLibrariesAvailable) { session.retireUnavailableMusic() }
                    .background { MacDownloadObservers(library: library) }
                    .id(ObjectIdentifier(library))
                    .disabled(session.player?.isMusic == false || session.musicPanel != nil || (session.busy && !session.preparingMusic))
                    .accessibilityHidden(session.player?.isMusic == false || session.musicPanel != nil)
            } else if let viewer = session.viewer, session.needsSetup, let profile = session.roster.first(where: { $0.id == session.profileID }) {
                MacFirstRun(viewer: viewer, profile: profile)
                    .disabled(session.player != nil)
                    .accessibilityHidden(session.player != nil)
            } else {
                MacWelcome()
            }
        }
    }

    private var content: some View {
        let covered = session.player?.isMusic == false || session.livePlayback != nil || session.cinema.player != nil
        return ZStack {
            browser
                .allowsHitTesting(!covered)
                .accessibilityHidden(covered)
                // AppKit tracks tooltips even on disabled, transparent scroll views.
                // Keep navigation mounted, but move its tracking regions outside the window.
                .visualEffect { view, proxy in
                    view.offset(y: covered ? proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom : 0)
                }
            if session.musicLibrariesAvailable, session.unlockRequest == nil,
               session.player?.isMusic == true || session.preparingMusic {
                MacMusicPresentation(dock: musicDock).ignoresSafeArea()
            }
            if let clip = session.cinema.player {
                MacCinemaPresentation(session: session, clip: clip)
                    .id(ObjectIdentifier(clip))
                    .ignoresSafeArea()
            } else if session.busy && !session.preparingMusic && session.versionChoice.prompt == nil && session.resumeChoice.prompt == nil {
                VStack {
                    ProgressView()
                    Button("Cancel", action: session.cancelPreparation)
                }
                .padding(24)
                .background(.regularMaterial, in: .rect(cornerRadius: 18))
            }
            if let live = session.livePlayback {
                MacLiveWorkspace(playback: live)
                    .environment(\.macSubtitleEditor, MacPlayerSubtitleProvider(appearance: session.appearance))
                    .id(ObjectIdentifier(live))
                    .ignoresSafeArea()
            } else if let player = session.player, !player.isMusic {
                MacPlayerView(player: player, close: session.closePlayer, ended: { [weak player] in
                    if let player { session.finished(player) }
                })
                    .overlay(alignment: .topLeading) {
                        MacPlaybackDiagnostics(player: player)
                    }
                    .environment(\.macSubtitleEditor, MacPlayerSubtitleProvider(appearance: session.appearance))
                    .sheet(item: Bindable(player).editingQuality) { quality in
                        if let menu = player.streamMenu, let support = menu.support {
                            MacCustomQualityEditor(quality: quality, support: support) { menu.select(.quality($0)) }
                                .macAppearance(session.appearance)
                        }
                    }
                    .id(ObjectIdentifier(player))
                    .ignoresSafeArea()
            }
            MacMediaLinkPresentation(session: session)
        }
        .modifier(MacTitleActions())
        .environment(session)
        .safeAreaInset(edge: .top) {
            if session.offlineMode && (session.library == nil || session.needsSetup) {
                Button("Go Online") { session.setOfflineMode(false) }.padding(8)
            }
        }
        .environment(\.familyGuidanceProvider, session.switchingProfile ? nil : session.library)
        .environment(\.musicDockGeometry, musicDock)
        .background {
            if session.publishesSystemPlayback, let player = session.player {
                MacSystemMediaUpdates(session: session, player: player)
                    .environment(session)
                    .id(ObjectIdentifier(player))
            }
        }
        .macMediaPreferences(session.viewer)
        .focusedSceneValue(\.macSession, session)
        .task(id: session.offlineMode ? nil : session.trackers.map(ObjectIdentifier.init)) {
            guard let trackers = session.trackers else { return }
            trackers.foreground(NSApp.isActive && !session.offlineMode)
            guard !session.offlineMode else { return }
            await trackers.start()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Refresh changes made outside this process once, not while rendering each card.
            _ = session.store?.loadAccounts()
            session.portraits.requestRefresh()
            session.trackers?.foreground(!session.switchingProfile)
            Task { await session.cloud.foreground() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            session.trackers?.foreground(false)
        }
        .onChange(of: session.switchingProfile) {
            session.trackers?.foreground(NSApp.isActive && !session.switchingProfile)
            session.cloud.viewerChanged()
        }
        .modifier(MacSyncLifecycle(session: session))
        .task(id: session.trackers?.services.historyReaders.map(\.historyConnectionID)) {
            await session.trackers?.connectionsChanged()
        }
        .onChange(of: session.viewer?.playback.trackerWatchHistory.revision) {
            session.library?.feeds.invalidateHistory()
            session.library?.revision = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistDidChange)) { _ in
            if let runtime = session.library?.universal { session.library?.feeds.updateWatchlist(from: runtime) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mdbListCatalogDidChange)) { _ in
            if let library = session.library, library.activeMDBList != nil { library.revision = UUID() }
        }
    }

    public var body: some View {
        content.task(id: session.player == nil) {
            if session.player == nil { session.restore() }
        }
        .onChange(of: session.diagnosticContext, initial: true) { session.applyDiagnosticSharing() }
        .task(id: MacProfilePortraits.Scope(session)) {
            await session.portraits.load(session)
        }
        .onOpenURL { session.receiveURL($0) }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            if let url = activity.webpageURL { session.setupInvitations.receive(url, in: session) }
        }
        .background {
            if session.homeWidgets.store != nil { MacWidgetPublication(session: session) }
        }
        .onChange(of: session.downloadNotificationContext, initial: true) {
            session.advanceDownloadNotification()
        }
        .onChange(of: session.mediaLinks.active ? session.linkContext : nil) { _, _ in
            session.mediaLinks.update(in: session)
        }
        .onDisappear { session.cancelPreparation(); session.closePlayer(); session.lockCurrentProfile() }
        .modifier(MacStartupReleaseNotes(session: session))
        .modifier(MacResumePrompt(choice: session.resumeChoice))
        .sheet(isPresented: Binding(
            get: { session.versionChoice.prompt != nil },
            set: { if !$0 && session.versionChoice.prompt != nil { session.cancelPreparation() } }
        )) {
            MacVersionChoice(session: session)
                .macAppearance(session.appearance)
                .macAppearancePreferences(session.viewer)
                .interactiveDismissDisabled()
        }
        .sheet(item: Binding(get: {
            session.unlockRequest.flatMap { $0.selection.fromChooser ? nil : $0 }
        }, set: { request in
            if request == nil, session.unlockRequest?.selection.fromChooser == false { session.cancelProfileUnlock() }
        })) { request in
            MacProfilePIN(request: request).id(request.id).environment(session)
        }
        .sheet(item: Binding(get: {
            session.plexHome.pending.flatMap { $0.selection.fromChooser ? nil : $0 }
        }, set: { request in
            if request == nil, session.plexHome.pending?.selection.fromChooser == false { session.cancelPlexSwitch() }
        })) { request in
            MacPlexUnlock(session: session, request: request).id(request.id).macAppearance(session.appearance)
        }
        .fileImporter(isPresented: $session.importing, allowedContentTypes: [.movie, .audio, .data]) { result in
            switch result {
            case .success(let url): session.open(url)
            case .failure: session.failure = "Couldn’t open this file."
            }
        }
        .macServerSheet(session, in: .browser)
        .alert(Text(verbatim: "Plozz"), isPresented: Binding(get: { session.failure != nil }, set: { if !$0 { session.failure = nil } })) {
            Button("OK") { session.failure = nil }
        } message: {
            if let failure = session.failure { Text(failure) }
        }
        .macAppearance(session.appearance)
        .macAppearancePreferences(session.viewer)
        .macAppLanguage(session.viewer?.appLanguage)
        .backgroundPreferenceValue(SidebarWindowControls.self) { sidebar in
            MacPlaybackWindow(session: session, sidebarControls: sidebar,
                              video: session.windowVideo, locked: session.viewer?.locksVideoWindow ?? true,
                              loading: session.loadingVideoSize,
                              hideBrowserToolbar: session.player?.isMusic == false || musicDock.presented != nil)
        }
        .windowToolbarFullScreenVisibility(.onHover)
        // A portrait or ultrawide video may not fit on screen at the browser's minimum size.
        .frame(minWidth: session.usesVideoWindow ? 340 : 760, minHeight: session.usesVideoWindow ? 300 : 480)
    }
}

private struct SidebarWindowControls: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct MacPlaybackWindow: NSViewRepresentable {
    let session: MacSession
    let sidebarControls: Bool
    let video: MacPlayer?
    let locked: Bool
    let loading: CGSize?
    let hideBrowserToolbar: Bool

    func makeNSView(context: Context) -> WindowObserver {
        let view = WindowObserver()
        view.session = session
        return view
    }

    func updateNSView(_ view: WindowObserver, context: Context) {
        view.reduceMotion = context.environment.accessibilityReduceMotion
        view.sidebarControls = sidebarControls
        view.hideBrowserToolbar = hideBrowserToolbar
        view.follow(video, locked: locked, loading: video == nil ? loading : nil)
    }

    final class WindowObserver: NSView {
        var reduceMotion = false
        private weak var hiddenToolbar: NSToolbar?
        private var videoID: ObjectIdentifier?
        private var loadingSize: CGSize?
        private var sizes: AnyCancellable?
        private var browserFrame: CGRect?
        private var locked = false
        private var ratio: CGFloat?
        private var enteringFullScreen = false
        private var transition: (link: CADisplayLink, start: CGRect, end: CGRect, time: CFTimeInterval)?

        func follow(_ player: MacPlayer?, locked: Bool, loading: CGSize?) {
            let id = player.map(ObjectIdentifier.init)
            guard id != videoID || self.locked != locked || loadingSize != loading else { return }
            let opening = videoID == nil
            let initial = player?.initialVideoSize ?? loading ?? loadingSize
            loadingSize = loading
            if videoID != nil && self.locked { cancelResize() }
            self.locked = locked
            videoID = id
            ratio = nil
            sizes = nil
            guard (player != nil || loading != nil), locked else {
                Task { @MainActor [weak self, weak player] in
                    player?.awaitingWindowFit = false
                    self?.updateAspect()
                }
                return
            }
            if let initial {
                ratio = initial.width / initial.height
                updateAspect(immediate: opening)
            }
            guard let player else { return }
            var receivedDisplay = false
            sizes = player.videoPresentationSizes.sink { [weak self, weak player] geometry in
                guard let self, videoID == id else { return }
                let hasDisplay = geometry.display.width > 0 && geometry.display.height > 0
                defer {
                    if hasDisplay || geometry.ready { player?.awaitingWindowFit = false }
                    if hasDisplay { receivedDisplay = true }
                }
                // A probe can fill a missing size, but must not override known display geometry.
                guard hasDisplay || ratio == nil else { return }
                let size = hasDisplay ? geometry.display : geometry.probe
                guard size.width > 0, size.height > 0 else { return }
                let aspect = size.width / size.height
                guard aspect.isFinite, aspect > 0, aspect != ratio else { return }
                ratio = aspect
                updateAspect(immediate: !receivedDisplay)
            }
        }

        @objc private func willEnterFullScreen() {
            cancelResize()
            enteringFullScreen = true
            if browserFrame != nil { window?.resizeIncrements = .init(width: 1, height: 1) }
        }

        @objc private func didExitFullScreen() {
            enteringFullScreen = false
            updateChrome()
            updateAspect()
        }

        private func updateAspect(immediate: Bool = false) {
            guard let window, !enteringFullScreen, !window.styleMask.contains(.fullScreen) else { return }
            guard videoID != nil || loadingSize != nil, locked else {
                guard let browserFrame else { return }
                window.resizeIncrements = .init(width: 1, height: 1)
                if videoID == nil && loadingSize == nil {
                    self.browserFrame = nil
                    resize(window, to: window.constrainFrameRect(browserFrame, to: window.screen))
                }
                return
            }
            guard let ratio, let screen = window.screen else { return }
            let frame = window.frame
            let available = screen.visibleFrame
            let minimum = max(window.minSize.width, window.minSize.height * ratio)
            let maximum = min(available.width, available.height * ratio)
            guard minimum <= maximum else {
                if browserFrame != nil { window.resizeIncrements = .init(width: 1, height: 1) }
                return
            }
            // The previous episode may still be restoring the browser window.
            if browserFrame == nil { browserFrame = transition?.end ?? frame }
            let width = min(maximum, max(minimum, frame.width))
            let height = width / ratio
            let target = CGRect(x: min(max(available.minX, frame.midX - width / 2), available.maxX - width),
                                y: min(max(available.minY, frame.midY - height / 2), available.maxY - height),
                                width: width, height: height)
            window.aspectRatio = CGSize(width: ratio, height: 1)
            resize(window, to: target, immediate: immediate)
        }

        private func resize(_ window: NSWindow, to target: CGRect, immediate: Bool = false) {
            cancelResize()
            let start = window.frame
            guard start != target else { return }
            guard !immediate, !reduceMotion, window.isVisible, !window.inLiveResize, !window.isMiniaturized else {
                window.setFrame(target, display: true)
                return
            }
            // A decoder correction or immediate close must supersede an in-flight resize.
            let link = displayLink(target: self, selector: #selector(stepResize(_:)))
            transition = (link, start, target, CACurrentMediaTime())
            link.add(to: .main, forMode: .common)
        }

        @objc private func cancelResize() {
            transition?.link.invalidate()
            transition = nil
        }

        @objc private func stepResize(_ link: CADisplayLink) {
            guard let window, let (_, start, end, time) = transition else { return cancelResize() }
            let t = max(0, (link.targetTimestamp - time) / 0.22)
            guard t < 1, !reduceMotion else {
                cancelResize()
                window.setFrame(end, display: true)
                return
            }
            let progress = t * t * (3 - 2 * t)
            func interpolate(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * progress }
            window.setFrame(CGRect(x: interpolate(start.minX, end.minX), y: interpolate(start.minY, end.minY),
                                   width: interpolate(start.width, end.width), height: interpolate(start.height, end.height)),
                            display: true)
        }

        weak var session: MacSession?
        var sidebarControls = false {
            didSet {
                if oldValue != sidebarControls { Task { @MainActor [weak self] in self?.updateChrome() } }
            }
        }
        var hideBrowserToolbar = false {
            didSet {
                // SwiftUI reconciles the split view's toolbar at the end of its view update.
                if oldValue != hideBrowserToolbar { Task { @MainActor [weak self] in self?.updateChrome() } }
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            cancelResize()
            if browserFrame != nil {
                window?.resizeIncrements = .init(width: 1, height: 1)
                browserFrame = nil
            }
            enteringFullScreen = false
            restoreToolbar()
            if sidebarControls { setTitlebarButtonsHidden(false) }
            NotificationCenter.default.removeObserver(self)
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            session?.windowObserver = self
            guard let window else { return }
            for name in [NSWindow.willMoveNotification, NSWindow.willStartLiveResizeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(cancelResize), name: name, object: window)
            }
            NotificationCenter.default.addObserver(self, selector: #selector(willEnterFullScreen),
                                                   name: NSWindow.willEnterFullScreenNotification, object: window)
            NotificationCenter.default.addObserver(self, selector: #selector(didExitFullScreen),
                                                   name: NSWindow.didExitFullScreenNotification, object: window)
            updateChrome()
            updateAspect()
        }

        @objc private func updateChrome() {
            guard let window else { return }
            // SwiftUI's .toolbar(.hidden) hides the entire titlebar in a Window scene,
            // including the traffic lights. Hide only the browser's NSToolbar.
            if !hideBrowserToolbar {
                restoreToolbar()
            } else if let toolbar = window.toolbar, toolbar.isVisible {
                hiddenToolbar = toolbar
                toolbar.isVisible = false
            }
            setTitlebarButtonsHidden(sidebarControls && !hideBrowserToolbar)
        }

        private func setTitlebarButtonsHidden(_ hidden: Bool) {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(kind), button.isHidden != hidden { button.isHidden = hidden }
            }
        }

        private func restoreToolbar() {
            hiddenToolbar?.isVisible = true
            hiddenToolbar = nil
        }
    }
}

struct MacVersionChoice: View {
    let session: MacSession
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette

    var body: some View {
        if let prompt = session.versionChoice.prompt {
            MacProviderSheet(
                title: prompt.needsIntroduction ? Text("How should versions be selected?") : Text("Choose a version"),
                height: prompt.needsIntroduction ? 168 : 234, width: 500, onCancel: session.cancelPreparation
            ) {
                if prompt.needsIntroduction {
                    ForEach(PlaybackVersionSelectionMode.allCases, id: \.self) { mode in
                        Button {
                            session.versionChoice.chooseMode(mode, promptID: prompt.id)
                        } label: {
                            Text(mode.title).frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                    }
                } else {
                    let protected = session.spoilers.shouldHideText(for: prompt.item)
                    if !protected {
                        Text(verbatim: prompt.item.title).font(.headline)
                    }
                    ForEach(Array(prompt.versions.enumerated()), id: \.element.id) { index, version in
                        let facts = protected ? nil : MediaVersion.PickerPresentation(version, locale: locale)
                        Button {
                            session.versionChoice.chooseVersion(version.id, promptID: prompt.id)
                        } label: {
                            HStack {
                                versionLabel(facts, version: version, index: index)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if prompt.selectedVersionID == version.id {
                                    Image(systemName: "checkmark").accessibilityHidden(true)
                                }
                            }.padding(.vertical, 4).contentShape(.rect)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityAddTraits(prompt.selectedVersionID == version.id ? .isSelected : [])
                    }
                }
            } actions: {
                if prompt.needsIntroduction { AutomaticVersionInfoButton() }
            }
            .tint(palette.primaryText)
        }
    }

    @ViewBuilder
    private func versionLabel(_ facts: MediaVersion.PickerPresentation?, version: MediaVersion, index: Int) -> some View {
        if session.viewer?.playback.settings.useServerVersionFormatting == true, let text = facts?.serverDescription {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading) {
                if let summary = facts?.summaryWithoutBadges {
                    Text(verbatim: summary).font(.headline)
                } else {
                    Text("Version \(index + 1)").font(.headline)
                }
                if let facts {
                    if let name = facts.releaseName {
                        Text(verbatim: name).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).help(name)
                    }
                    MacHeroBadges(ratings: [], familyGuidanceAge: nil, formats: facts.badges)
                        .environment(\.versionBadgeColors, true)
                } else {
                    let details = [version.resolutionLabel, version.hdrLabel, version.bitrateLabel].compactMap { $0 }
                    if !details.isEmpty {
                        Text(verbatim: details.joined(separator: " · ")).foregroundStyle(.secondary).font(.subheadline)
                    }
                }
            }
        }
    }
}

private struct MacPINInsertionPoint: NSViewRepresentable {
    let color: Color

    func makeNSView(context: Context) -> NSTextInsertionIndicator {
        let indicator = NSTextInsertionIndicator()
        indicator.automaticModeOptions = []
        indicator.displayMode = .automatic
        return indicator
    }

    func updateNSView(_ indicator: NSTextInsertionIndicator, context: Context) {
        indicator.color = NSColor(color)
    }
}

struct MacPINField: View {
    static let slotHeight: CGFloat = 44
    let label: LocalizedStringResource
    @Binding var pin: String
    let variableLength: Bool
    let initialFocus: Bool
    let onComplete: (() -> Void)?
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.labelsVisibility) private var labelsVisibility
    @Environment(\.themePalette) private var palette

    init(_ label: LocalizedStringResource, pin: Binding<String>, variableLength: Bool = false,
         initialFocus: Bool = true, onComplete: (() -> Void)? = nil) {
        self.label = label
        _pin = pin
        self.variableLength = variableLength
        self.initialFocus = initialFocus
        self.onComplete = onComplete
    }

    var body: some View {
        let count = variableLength ? max(ProfileLock.pinLength, pin.count) : ProfileLock.pinLength
        let segmented = count <= 8
        VStack(spacing: 6) {
            if labelsVisibility != .hidden {
                Text(label).font(.subheadline).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            // One native secure editor keeps paste, deletion, tab order and VoiceOver intact.
            SecureField(text: $pin, prompt: Text(verbatim: "")) { Text(label) }
                .labelsHidden()
                .textFieldStyle(.plain)
                .foregroundStyle(segmented ? Color.clear : palette.primaryText)
                .tint(segmented ? Color.clear : palette.accent)
                .focusEffectDisabled(segmented)
                .focused($focused)
                // Keep the native editor hit-testable while suppressing AppKit's
                // fallback insertion color, which can ignore a clear tint.
                .opacity(segmented ? 0.02 : 1)
                .onChange(of: pin) { previous, value in
                    guard !variableLength else { return }
                    if value.count > ProfileLock.pinLength || !value.allSatisfy({ $0.isASCII && $0.isNumber }) {
                        pin = previous
                    } else if isEnabled, ProfileLock.isValidPIN(value) {
                        onComplete?()
                    }
                }
                .padding(.horizontal, 10)
                .frame(width: segmented ? CGFloat(count) * 46 - 8 : 220, height: Self.slotHeight)
                .background {
                    if !segmented { RoundedRectangle(cornerRadius: 10).fill(palette.fill) }
                }
                .overlay {
                    if segmented {
                        HStack(spacing: 8) {
                            ForEach(0..<count, id: \.self) { index in
                                let active = focused && index == min(pin.count, count - 1)
                                let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
                                shape.fill(palette.fill)
                                    .overlay {
                                        shape.strokeBorder(active ? palette.primaryText : palette.secondaryText.opacity(0.36),
                                                           lineWidth: active ? 2 : 1)
                                    }
                                    .overlay {
                                        if index < pin.count { Circle().fill(palette.primaryText).frame(width: 10, height: 10) }
                                        if active {
                                            MacPINInsertionPoint(color: palette.primaryText)
                                                .frame(width: 2, height: 22)
                                                .offset(x: index < pin.count ? 10 : 0)
                                        }
                                    }
                                    .frame(width: 38, height: Self.slotHeight)
                            }
                        }
                        .environment(\.layoutDirection, .leftToRight)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                    }
                }
                .contentShape(.rect)
                .onTapGesture { focused = true }
        }
        .task(id: isEnabled) {
            guard initialFocus, isEnabled else { return }
            // Let AppKit attach the secure editor to the window's key view loop.
            await Task.yield()
            if !Task.isCancelled { focused = true }
        }
    }
}

struct MacProfilePIN: View {
    let request: MacSession.UnlockRequest?
    var chooser: MacChooserPrompt?
    var editing = false
    var removing = false
    var parental = false
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var currentPIN = ""
    @State private var confirmation = ""
    @State private var failed = false
    @State private var submitting = false

    var body: some View {
        if let chooser, let request {
            chooser.page(form, submitting: submitting) {
                if session.unlockRequest?.id == request.id { session.cancelProfileUnlock() }
            }
        } else {
            form.macSheetSurface()
        }
    }

    private var form: some View {
        VStack(spacing: 16) {
            if let chooser {
                chooser.identity.accessibilityAddTraits(.isHeader)
                if request?.parental == true { Text(KidsProfileCopy.parentalPIN).foregroundStyle(.secondary) }
            } else if let request {
                MacProfileAvatar(profile: request.profile, size: 88, photo: session.portraits[request.profile])
                VStack(spacing: 4) {
                    Text(verbatim: request.profile.name).font(.title2.bold()).lineLimit(2)
                    if request.parental { Text(KidsProfileCopy.parentalPIN).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.center)
            }
            else if parental { Text(KidsProfileCopy.parentalPIN).font(.title2) }
            else if removing { Text(ProfileLockCopy.delete).font(.title2) }
            else if editing { Text(ProfileLockCopy.editPIN).font(.title2) }
            else { Text(ProfileLockCopy.createTitle).font(.title2) }
            if editing { MacPINField("Current PIN", pin: $currentPIN) }
            if request != nil {
                MacPINField("4-digit PIN", pin: $pin) {
                    failed = false
                    submitting = true
                }
                .disabled(submitting)
            } else if !removing {
                MacPINField(editing ? "New 4-digit PIN" : "4-digit PIN", pin: $pin, initialFocus: !editing)
                MacPINField("Confirm PIN", pin: $confirmation, initialFocus: false)
            }
            if failed { Text(request == nil ? "Couldn’t update the PIN." : "Couldn’t unlock this profile.") }
            if request == nil {
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(submitting)
                    Button(removing ? "Remove" : "Save", role: removing ? .destructive : nil) { submitting = true }
                        .keyboardShortcut(.defaultAction)
                        .disabled(submitting || (editing && !ProfileLock.isValidPIN(currentPIN)) ||
                                  (!removing && (!ProfileLock.isValidPIN(pin) || pin != confirmation)))
                }
                .macPageControl()
            }
        }
        .textFieldStyle(.roundedBorder).controlSize(.regular)
        .padding(24).frame(width: 360)
        .overlay(alignment: .topLeading) {
            if chooser == nil, request != nil {
                MacSheetNavigationButton(back: false) { dismiss() }.padding(16).disabled(submitting)
            }
        }
        .interactiveDismissDisabled(submitting)
        .task(id: submitting) {
            guard submitting else { return }
            defer { submitting = false; pin = ""; confirmation = ""; currentPIN = "" }
            do {
                if let request { try await session.unlock(request, pin: pin) }
                else {
                    if parental {
                        try await session.setParentalPIN(removing ? nil : pin, currentPIN: editing ? currentPIN : nil)
                    } else {
                        try await session.setProfilePIN(removing ? nil : pin, currentPIN: editing ? currentPIN : nil)
                    }
                    dismiss()
                }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}


extension FocusedValues {
    @Entry var macSession: MacSession?
    @Entry var macHomeActions: MacHomeActions?
}

public struct MacMediaCommands: Commands {
    @FocusedValue(\.macSession) private var session
    @FocusedValue(\.macHomeActions) private var home
    private let windowSession: MacSession?

    public init(windowSession: MacSession?) { self.windowSession = windowSession }

    public var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open File…") { session?.importing = true }
                .keyboardShortcut("o")
                .disabled(session?.canOpenFile != true || session?.player?.isMusic == false || session?.busy == true)
        }
        CommandGroup(after: .toolbar) {
            if let viewer = windowSession?.viewer {
                Toggle("Lock Window to Video Aspect Ratio", isOn: Bindable(viewer).locksVideoWindow)
            }
            if let home {
                Divider()
                home
            }
        }
        CommandMenu("Playback") {
            Group {
                Button("Play/Pause") {
                    if let player = session?.player, player.isMusic { session?.toggleMusic(player) }
                    else { session?.player?.toggle() }
                }
                if session?.player?.isMusic != true {
                    Button("Jump back") { session?.player?.skipBackward() }
                        .disabled(session?.player?.isLive == true)
                    Button("Jump forward") { session?.player?.skipForward() }
                        .disabled(session?.player?.isLive == true)
                }
                Divider()
                if session?.player?.isMusic == true {
                    Button("Now Playing") { session?.showNowPlaying() }
                        .keyboardShortcut("n", modifiers: [.option, .command])
                    Button("Lyrics") { session?.musicPanel = .lyrics }
                        .keyboardShortcut("l", modifiers: [.option, .command])
                    if session?.musicPanel != nil {
                        Button("Queue") { session?.musicPanel = .queue }
                            .keyboardShortcut("u", modifiers: [.option, .command])
                    }
                }
                Button("Toggle Full Screen") {
                    if session?.player?.isMusic == true { session?.toggleMusicFullscreen() }
                    else { session?.player?.toggleFullscreen() }
                }
                Button("Close player") { session?.closePlayer() }
            }.disabled(session?.player == nil)
        }
    }
}

@MainActor
public protocol MacSoftwareUpdating: AnyObject, Observable {
    var canCheck: Bool { get }
    var automatic: Bool { get }
    var installs: Bool { get }
    var lastChecked: Date? { get }
    func check()
    func setAutomatic(_ enabled: Bool)
    func setInstalls(_ enabled: Bool)
}

public struct MacSoftwareUpdateSettings: View {
    public static let checkTitle: LocalizedStringResource = "Check for Updates…"
    static let automaticTitle: LocalizedStringResource = "Automatically check for updates"
    static let installTitle: LocalizedStringResource = "Automatically download and install updates"
    let updates: any MacSoftwareUpdating

    public var body: some View {
        Form {
            MacSettingsSection(title: "Software Updates", systemImage: "arrow.triangle.2.circlepath") {
                Toggle(Self.automaticTitle, isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                    .macSetting("mac-update-checks")
                Toggle(isOn: Binding(get: { updates.automatic && updates.installs }, set: updates.setInstalls)) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Self.installTitle)
                        Text("Updates install when you quit Plozz.").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .disabled(!updates.automatic)
                .opacity(updates.automatic ? 1 : 0.55)
                .macSetting("mac-update-install")
                LabeledContent {
                    Button(Self.checkTitle, action: updates.check)
                        .disabled(!updates.canCheck)
                } label: {
                    if let date = updates.lastChecked {
                        Text("Last checked: \(date, format: .dateTime.month().day().hour().minute())")
                    } else {
                        Text("Last checked: Never")
                    }
                }
                .macSetting("mac-update-now")
            }
        }
    }
}

public struct MacPlaybackSettings: View {
    let session: MacSession
    let updates: (any MacSoftwareUpdating)?
    enum Page: String {
        case general
        case appearance, libraries, playback, subtitles, trackers, trailersAndMusic, liveTV, downloads
        case navigation, ratingsAndSpoilers, editHome, libraryPresentation, detail, musicPlayer
        case profiles, sync, language, metadata, support, about, seerr

        var title: Text {
            switch self {
            case .general: Text("General")
            case .support: Text("Help & Diagnostics")
            case .about: Text("About")
            case .metadata: Text("Metadata Providers")
            case .libraryPresentation: Text(SettingsCopy.libraries)
            case .musicPlayer: Text("Music player")
            case .profiles: Text("Profiles")
            case .seerr: Text(verbatim: "Seerr")
            default: Text(ProfileSettingsCategory(rawValue: rawValue)?.localizedTitle ?? "iCloud Sync")
            }
        }

        var icon: String {
            switch self {
            case .general: "gearshape"
            case .support: SettingsSearchPage.diagnostics.symbol
            case .about: "info.circle"
            case .metadata: SettingsSearchPage.metadata.symbol
            case .libraryPresentation: "books.vertical"
            case .musicPlayer: "music.note"
            case .profiles: SettingsSearchPage.profiles.symbol
            case .seerr: SettingsSearchPage.seerr.symbol
            default: ProfileSettingsCategory(rawValue: rawValue)?.symbol ?? SettingsSearchPage.sync.symbol
            }
        }
    }

    struct SidebarGroup: Identifiable {
        let title: LocalizedStringResource
        let pages: [Page]
        var id: String { title.key }
    }

    private let initialPage: Page

    public init(session: MacSession, updates: (any MacSoftwareUpdating)? = nil) {
        self.init(session: session, page: .appearance, updates: updates)
    }

    init(session: MacSession, page: Page, updates: (any MacSoftwareUpdating)? = nil) {
        self.session = session
        self.updates = updates
        initialPage = page
    }

    private func isAvailable(_ page: Page) -> Bool {
        switch page {
        case .general: updates != nil && !session.switchingProfile && !session.needsUnlock && session.activeProfile?.isKids != true
        case .appearance, .playback: true
        case .navigation: !session.switchingProfile && (MacNavigationSettings.canEdit(session) || session.viewer?.discovery?.authorized == true)
        case .support, .about: session.viewer != nil && !session.switchingProfile && session.activeProfile?.isKids == false
        case .downloads: session.library?.downloadSources.isEmpty == false && !session.switchingProfile
        case .editHome: session.library != nil && session.canManageProfiles
        case .libraries: session.store != nil && session.canManageProfiles
        case .trailersAndMusic, .libraryPresentation: session.library != nil && !session.switchingProfile
        case .musicPlayer: session.musicPlayer != nil && session.library?.hasMusicLibrary == true && !session.switchingProfile
        case .liveTV: session.canManageProfiles && (session.library?.liveTVChoices.isEmpty == false ||
            session.library?.liveTVDiscoveryFailed == true)
        case .ratingsAndSpoilers, .detail, .subtitles, .language: session.viewer != nil && !session.switchingProfile
        case .trackers: session.trackers != nil && !session.switchingProfile
        case .profiles: (session.canManageProfiles && session.activeProfile?.isKids == false) || session.canEditOwnPlexAppearance
        case .metadata: MacMetadataSettings.canEdit(session)
        case .seerr: !session.switchingProfile && session.viewer?.discovery?.authorized == true
        case .sync: session.canManageSync
        }
    }

    var sidebarGroups: [SidebarGroup] {
        let kids = session.activeProfile?.isKids == true
        var groups = ProfileSettingsCategory.Section.allCases.map { section in
            let categories = section.categories(isKids: kids, showsParentalControls: kids && !session.canManageProfiles)
            var pages = categories.compactMap { Page(rawValue: $0.rawValue) }
            if section == .personalization {
                pages += [.libraryPresentation, .musicPlayer]
            }
            return SidebarGroup(title: section.title, pages: pages.filter(isAvailable))
        }
        groups.append(SidebarGroup(title: SettingsCopy.everyone, pages: [.general, .profiles, .sync, .metadata].filter(isAvailable)))
        if isAvailable(.support) { groups.append(SidebarGroup(title: "About", pages: [.support, .about])) }
        return groups.filter { !$0.pages.isEmpty }
    }

    public var body: some View {
        let canSearch = session.viewer != nil && !session.switchingProfile && !session.needsUnlock
        MacSettingsNavigation(session: session, groups: sidebarGroups, canSearch: canSearch, initialPage: initialPage) { page, target, tracker in
            settings(page, target: target, tracker: tracker)
        }
        .id(session.viewer.map(ObjectIdentifier.init))
        .macServerSheet(session, in: .settings)
        .formStyle(.grouped)
        .disclosureGroupStyle(MacSettingsDisclosureStyle())
        .frame(minWidth: 760, idealWidth: 800, minHeight: session.viewer == nil ? 320 : 480,
               idealHeight: session.viewer == nil ? 360 : 620)
        .environment(session)
        .macMediaPreferences(session.viewer)
        .scrollContentBackground(.hidden)
        .background { MacPageBackground(settings: true) }
        .macContentScheme()
        .macAppearance(session.appearance)
        .macAppearancePreferences(session.viewer)
        .macAppLanguage(session.viewer?.appLanguage)
    }

    @ViewBuilder private func settings(_ page: Page, target: SettingsSearchEntry?, tracker: Binding<SettingsSearchPage?>) -> some View {
        switch page {
        case .general:
            if let updates { MacSoftwareUpdateSettings(updates: updates) }
        case .language:
            if let viewer = session.viewer { Form { MacLanguagePicker(model: viewer.appLanguage) } }
        case .support:
            MacSupportSettings()
        case .about:
            MacAboutSettings(notes: session.releaseNotes)
        case .metadata:
            MacMetadataSettings(session: session)
        case .navigation:
            MacNavigationSettings(session: session)
        case .seerr:
            if let discovery = session.viewer?.discovery, discovery.authorized {
                MacSeerSettings(discovery: discovery)
            }
        case .profiles:
            MacProfilesSettings(session: session)
        case .downloads:
            if let viewer = session.viewer {
                MacDownloadPreferences(settings: viewer.downloadSettings, session: session)
            }
        case .sync:
            MacSyncSettings(session: session)
        case .appearance:
            MacAppearanceSettings(session: session, labelsExpanded: target?.id == "card-labels" || target?.cardCaptionView != nil,
                                  artworkExpanded: target?.id.hasPrefix("artwork-view-") == true)
        case .detail, .ratingsAndSpoilers, .libraryPresentation:
            if let viewer = session.viewer {
                MacScreenPreferences(session: session, viewer: viewer, page: page)
            }
        case .editHome:
            if let library = session.library {
                MacHomeSettings(library: library)
            }
        case .libraries:
            MacSourcesSettings(session: session, searchTarget: target?.id)
        case .liveTV:
            if let library = session.library { MacLiveTVSettings(session: session, library: library) }
        case .trailersAndMusic:
            if let viewer = session.viewer {
                MacAmbientSettings(session: session, background: viewer.heroBackground, theme: viewer.themeMusic)
            }
        case .playback: MacPlayerSettings(session: session, customPlayerExpanded: target?.id == "external-template")
        case .musicPlayer:
            if let model = session.musicPlayer { MacMusicSettings(model: model) }
        case .trackers:
            if let runtime = session.trackers, !session.switchingProfile {
                MacTrackerSettings(runtime: runtime, selected: tracker).id(ObjectIdentifier(runtime))
            }
        case .subtitles:
            if let viewer = session.viewer {
                MacSubtitleSettings(model: viewer.subtitles, supportsLiveTV: session.library?.liveTVAccounts.isEmpty == false,
                                    live: target?.id == "live-subtitle-style",
                                    section: target?.subtitlePage ?? .appearance,
                                    viewer: session.library == nil ? nil : viewer)
                    .id(ObjectIdentifier(viewer))
            }
        }
    }
}

struct MacSettingsSwitchStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        LabeledContent {
            Toggle(configuration)
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(nil)
                .fixedSize()
                .background {
                    // AppKit desaturates even explicitly tinted switches in inactive windows.
                    if enabled && configuration.isOn {
                        Capsule().fill(Color(nsColor: .controlAccentColor))
                    }
                }
        } label: {
            configuration.label
                .accessibilityHidden(true)
                .contentShape(.rect)
                .onTapGesture {
                    if enabled { configuration.isOn.toggle() }
                }
        }
    }
}

struct MacSettingsIconButton: View {
    let title: LocalizedStringResource
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Size the label inside the native bezel, independent of the symbol's bounds.
            Label { Text(title) } icon: { Image(systemName: systemImage) }
                .labelStyle(.iconOnly)
                .frame(width: 16, height: 16)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle)
        .controlSize(.regular)
        .font(.body)
        .help(Text(title))
    }
}

struct MacSettingsRowLabel<Icon: View, Title: View>: View {
    @ViewBuilder let icon: Icon
    @ViewBuilder let title: Title

    var body: some View {
        HStack(spacing: 8) {
            icon.frame(width: 20).accessibilityHidden(true)
            title
        }
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .contentShape(.rect)
    }
}

struct MacSettingsDisclosureStyle: DisclosureGroupStyle {
    var animation: Animation = .smooth(duration: 0.22)
    var collapse: Animation?

    func makeBody(configuration: Configuration) -> some View {
        Header(configuration: configuration,
               animation: configuration.isExpanded ? collapse ?? animation : animation)
        if configuration.isExpanded { configuration.content }
    }

    private struct Header: View {
        let configuration: DisclosureGroupStyleConfiguration
        let animation: Animation
        @Environment(\.layoutDirection) private var direction
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Button {
                withAnimation(reduceMotion ? nil : animation) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                MacSettingsRowLabel {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 0 : (direction == .rightToLeft ? 90 : -90)))
                } title: {
                    configuration.label
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(configuration.isExpanded ? Text("Expanded") : Text("Collapsed"))
        }
    }
}

struct MacSettingsSection<Content: View>: View {
    let title: LocalizedStringResource
    let systemImage: String
    @ViewBuilder let content: Content

    var body: some View {
        Section {
            content.toggleStyle(MacSettingsSwitchStyle())
                .disclosureGroupStyle(MacSettingsDisclosureStyle())
        } header: {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage).accessibilityHidden(true)
            }
            .font(.title3.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
        }
    }
}

struct MacCardLabels: View {
    let cards: CardStyleSettingsModel
    @Binding var expanded: Bool

    var body: some View {
        DisclosureGroup("Card labels", isExpanded: $expanded) {
            ForEach(MacSettingsCatalog.captions, id: \.self) { view in
                MacCaptionPicker(cards: cards, view: view)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
            }
        }
        .macSetting("card-labels")
    }
}

struct MacCaptionPicker: View {
    let cards: CardStyleSettingsModel
    let view: CardCaptionView

    var body: some View {
        Picker(view.displayName, selection: Binding(
            get: { cards.captions.customization(in: view) },
            set: { cards.captions.setOverride($0, for: view) }
        )) {
            ForEach(view.customizationChoices) { choice in Text(choice.displayName).tag(choice) }
        }
        .macSetting("card-label-view-\(view.rawValue)")
    }
}

private struct MacAppearanceSettings: View {
    let session: MacSession
    @State var labelsExpanded: Bool
    let artworkExpanded: Bool

    var body: some View {
        Form {
            if let appearance = session.appearance {
                MacSettingsSection(title: "Theme", systemImage: "circle.lefthalf.filled") {
                    MacThemeControls(model: appearance)
                }
            }
            if let viewer = session.viewer {
                MacSettingsSection(title: "Cards", systemImage: "rectangle.stack") {
                    MacCardAppearanceControls(watch: viewer.watchStatus, density: viewer.density)
                    MacCardLabels(cards: viewer.cards, expanded: $labelsExpanded)
                    MacCardStyleControl(cards: viewer.cards, watchStatus: viewer.watchStatus)
                }
                MacSettingsSection(title: "Liquid Glass", systemImage: "drop") {
                    MacTransparencyControl(model: viewer.transparency)
                }
                MacCircadianSettings(model: viewer.nightShift)
                MacArtworkPreferences(cards: viewer.cards, expanded: artworkExpanded)
            }
            MacSettingsSection(title: "Plozz logo", systemImage: "app") { MacLogoPicker().macSetting("plozz-logo") }
        }
    }
}

private struct MacScreenPreferences: View {
    let session: MacSession
    let viewer: MacViewer
    let page: MacPlaybackSettings.Page

    var body: some View {
        Form {
            if page == .libraryPresentation {
                MacSettingsSection(title: "Card labels", systemImage: "textformat") {
                    ForEach(MacSettingsCatalog.libraryCaptions(session), id: \.self) { view in
                        MacCaptionPicker(cards: viewer.cards, view: view)
                    }
                }
            } else if page == .detail {
                @Bindable var detail = viewer.detailPage
                MacSettingsSection(title: "Header", systemImage: "film") {
                    MacHeaderControls(logo: $detail.settings.logoSize, text: $detail.settings.textSize,
                                      ratings: $detail.settings)
                    if session.library != nil, viewer.hero.allowsDiscovery { MacRelatedControl(preference: viewer.related) }
                }
                MacSettingsSection(title: "TV Shows", systemImage: "tv") {
                    SeasonPickerSetting(selection: $detail.settings.seasonPickerStyle)
                        .macSetting("detail-seasons")
                }
            } else {
                @Bindable var spoilers = viewer.spoilers
                @Bindable var detail = viewer.detailPage
                @Bindable var hero = viewer.hero
                MacSettingsSection(title: "Ratings", systemImage: "star") {
                    if session.library != nil, hero.settings.isEnabled {
                        Toggle("Show on Home", isOn: $hero.settings.showsRatings)
                    }
                    Toggle("Show on details", isOn: $detail.settings.showsHeaderRatings)
                    MacContentRatingToggle(model: viewer.contentRatings)
                        .macSetting("content-ratings")
                    Toggle("Hide ratings until watched", isOn: $spoilers.settings.hideRatingsUntilWatched)
                        .macSetting("hide-ratings")
                }
                MacSettingsSection(title: "Rating sources", systemImage: "list.star") {
                    MacRatingSourceList(settings: $detail.settings, library: session.library)
                }
                MacSettingsSection(title: "Spoilers", systemImage: "eye.slash") {
                    Toggle("Hide spoilers for unwatched episodes", isOn: $spoilers.settings.isEnabled)
                        .macSetting("spoilers")
                    if spoilers.settings.isEnabled {
                        Picker("Episode artwork", selection: $spoilers.settings.mode) {
                            ForEach(SpoilerSettings.Mode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .macSetting("spoiler-treatment")
                    }
                }
            }
        }
    }
}

private struct MacLiveTVSettings: View {
    let session: MacSession
    let library: MacLibrary

    var body: some View {
        Form {
            if session.library === library, session.canManageProfiles {
                MacSettingsSection(title: "Live TV", systemImage: "antenna.radiowaves.left.and.right") {
                    ForEach(library.liveTVChoices, id: \.account.id) { owner in
                        Toggle(isOn: Binding(get: { !owner.liveTVHidden }, set: { enabled in
                            do { try library.showLiveTV(enabled, on: owner) }
                            catch { session.failure = "Couldn’t save Live TV sources." }
                        })) {
                            Text(verbatim: owner.sourceLabel)
                        }.disabled(session.player?.isLive == true || session.busy)
                    }
                    if library.liveTVDiscoveryFailed {
                        LabeledContent("Couldn’t check all sources.") {
                            Button("Retry", action: library.retryLiveTVDiscovery)
                        }
                    }
                    if session.player?.isLive == true {
                        Text("Stop Live TV to change sources.").font(.callout).foregroundStyle(.secondary)
                    }
                    if !library.liveTVAccounts.isEmpty {
                        @Bindable var session = session
                        Picker("Live TV buffer", selection: $session.liveBuffer) {
                            ForEach(LivePlaybackBuffer.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .macSetting("live-buffer")
                        MacLiveGuideControls(library: library)
                    }
                }
            }
        }
    }
}

struct MacSourceNameEditor: View {
    @State var name: String
    let save: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 16) {
            Text("Rename source").font(.title2.bold())
            TextField("Source name", text: $name)
            if failed { Text("Couldn’t update this source. Reopen Sources and try again.") }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try save(cleaned)
                        dismiss()
                    } catch { failed = true }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(cleaned.isEmpty || cleaned.utf8.count > 512)
            }
        }
        .padding(20).frame(width: 400)
    }
}

private struct MacPlayerSettings: View {
    let session: MacSession
    let customPlayerExpanded: Bool

    var body: some View {
        Form {
            if let viewer = session.viewer {
                ForEach(PlaybackFormSection.allCases, id: \.self) { section in
                    MacPlaybackSection(section: section, session: session, viewer: viewer,
                                       customPlayerExpanded: customPlayerExpanded)
                }
                .defaultAppStorage(viewer.defaults)
            } else {
                MacSettingsSection(title: PlaybackFormSection.player.title, systemImage: "play.rectangle") {
                    MacControlsDelay(mode: .whilePlaying).macSetting("auto-hide-delay")
                }
            }
        }
    }
}

private struct MacPlaybackSection: View {
    let section: PlaybackFormSection
    let session: MacSession
    let viewer: MacViewer
    let customPlayerExpanded: Bool

    var body: some View {
        @Bindable var playback = viewer.playback
        let hasLibrary = session.library != nil
        switch section {
        case .autoplay:
            if hasLibrary {
                MacSettingsSection(title: section.title, systemImage: "play.circle") {
                    Toggle("Autoplay next episode", isOn: $playback.settings.autoPlayNextEpisode)
                        .macSetting("autoplay-next-episode")
                    Toggle("Autoplay next playlist item", isOn: $playback.settings.autoPlayNextPlaylistItem)
                        .macSetting("autoplay-next-playlist")
                    Toggle("Show Up Next card", isOn: $playback.settings.showUpNextCard)
                        .macSetting("show-up-next-card")
                    if playback.settings.showUpNextCard {
                        Picker("Show at least", selection: $playback.settings.upNextLeadSeconds) {
                            ForEach(PlaybackSettings.upNextLeadSecondsOptions, id: \.self) {
                                Text("\($0) sec before the end").tag($0)
                            }
                        }.macSetting("up-next-lead")
                    }
                }
            }
        case .skipMarkers:
            if hasLibrary { MacSkipPreferences(playback: playback) }
        case .resuming:
            if hasLibrary {
                MacSettingsSection(title: section.title, systemImage: "gobackward") {
                    Toggle("Ask to resume or start over", isOn: $playback.settings.askBeforeResuming)
                        .macSetting("ask-before-resuming")
                    Picker(selection: $playback.settings.resumeRewindInterval) {
                        ForEach(ResumeRewindInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                    } label: {
                        Text("Rewind on resume")
                        Text(playback.settings.resumeRewindInterval.effectDescription)
                    }
                    .macSetting("resume-rewind")
                }
            }
        case .streaming:
            if let support = session.library?.qualitySupport {
                MacStreamingPreferences(settings: $playback.settings.streaming, support: support)
            }
        case .seeking:
            MacSettingsSection(title: section.title, systemImage: "goforward") {
                Picker("Jump back", selection: $playback.settings.skipBackwardInterval) {
                    ForEach(SkipInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .macSetting("skip-backward")
                Picker("Jump forward", selection: $playback.settings.skipForwardInterval) {
                    ForEach(SkipInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .macSetting("skip-forward")
                Toggle("Seek without pausing", isOn: $playback.settings.seekWithoutPausing)
                    .macSetting("seek-without-pausing")
            }
        case .player:
            MacSettingsSection(title: section.title, systemImage: "play.rectangle") {
                Picker("Auto-hide controls", selection: $playback.settings.controlsAutoHide) {
                    ForEach(PlaybackControlsAutoHide.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .macSetting("auto-hide-controls")
                if playback.settings.controlsAutoHide != .never {
                    MacControlsDelay(mode: playback.settings.controlsAutoHide).macSetting("auto-hide-delay")
                }
            }
            MacSettingsSection(title: "Player tabs", systemImage: "rectangle.stack") {
                ForEach(PlayerOptionalTab.allCases.filter { $0 == .chapters || hasLibrary }, id: \.self) { tab in
                    Toggle(isOn: $playback.settings[dynamicMember: tab.visibilityKeyPath]) {
                        Text(tab.title)
                    }
                    .macSetting(tab.macSearchID)
                }
            }
        case .audio:
            MacSettingsSection(title: section.title, systemImage: "speaker.wave.2") {
                MacAudioPreferences(playback: playback, policy: viewer.audioPolicy, hasLibrary: hasLibrary)
                MacLosslessAudioPreference()
                if hasLibrary {
                    Toggle("Identify songs", isOn: $playback.settings.identifySongs)
                        .macSetting("identify-songs")
                }
            }
        case .video:
            MacVideoPreferences(playback: playback)
        case .versions:
            if let library = session.library,
               library.supportsVersionSelection || library.additional.contains(where: \.supportsVersionSelection) {
                MacSettingsSection(title: section.title, systemImage: "film.stack") {
                    PlaybackVersionPreferencePicker(model: playback).macSetting("version-selection")
                    VersionDisplayPicker(useServerFormatting: $playback.settings.useServerVersionFormatting)
                        .macSetting("version-display")
                    Toggle("Remember series version choices", isOn: $playback.settings.rememberVersionPerSeries)
                        .macSetting("remember-series-version")
                }
            }
        case .discs:
            EmptyView()
        case .advanced:
            if hasLibrary {
                MacSettingsSection(title: section.title, systemImage: "gearshape") {
                    MacExternalPlayerPicker(legacy: playback.settings.externalPlayer, model: session.externalPlayer)
                    MacCustomPlayerEditor(model: session.externalPlayer, expanded: customPlayerExpanded)
                }
            }
        }
    }
}

private struct MacControlsDelay: View {
    let mode: PlaybackControlsAutoHide
    @AppStorage(PlaybackControlsDelay.storageKey) private var seconds = PlaybackControlsInactivity.defaultGrace

    var body: some View {
        let manualDelay = duration(PlaybackControlsDelay.interactionDelay(for: seconds))
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Auto-hide delay") {
                Slider(value: $seconds, in: PlaybackControlsDelay.range, step: PlaybackControlsDelay.sliderStep)
                    .accessibilityLabel("Auto-hide delay")
                    .accessibilityValue(duration(seconds))
                    .accessibilityIdentifier("auto-hide-delay")
                duration(seconds).monospacedDigit().frame(minWidth: 84, alignment: .trailing).accessibilityHidden(true)
            }
            Group {
                if mode == .whilePlayingOrPaused {
                    Text("Applies when you pause or resume. Controls you open stay visible for \(manualDelay).")
                } else {
                    Text("Applies when you resume playback. Controls you open stay visible for \(manualDelay).")
                }
            }
            .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func duration(_ value: Double) -> Text {
        Text(Measurement(value: value, unit: UnitDuration.seconds), format: .measurement(
            width: .wide, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))
        ))
    }
}
#endif
