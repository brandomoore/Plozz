#if os(macOS)
import CoreModels
import CoreNetworking
import EnginePlozzigenMac
import FeatureWatchlistCore
import Foundation
import ProviderPlex
import TrackerRuntime

/// Bound to one unlocked activation, not just a profile ID. A switch back to
/// the same profile must not make callbacks from an old window valid again.
@MainActor
final class MacTrackerRuntime: TrackerHistoryHost, UniversalWatchlistHost, WatchlistAccountsProviding {
    let services: TrackerServices
    let profiles: ProfilesModel
    let playback: PlaybackSettingsModel
    let historyRuntime = TrackerHistoryRuntime()
    let runtimeFeatureFlags: RuntimeFeatureFlags
    let universalWatchlist: WatchlistModel
    let mediaAliasLedger: MediaAliasLedgerModel
    let universalWatchlistStorageDirectory: URL?
    let plexDiscoverTokens = PlexDiscoverTokenBox()
    let plexWatchlistIdentityGeneration = 0
    var universalWatchlistReconciler: WatchlistReconciler?
    var universalWatchlistMutationStore: DurableWatchlistMutationStore?
    var universalWatchlistNativeView: NativeWatchlistView = .empty
    lazy var universalWatchlistAnimeBridge = AnimeIDBridgeStore(directoryURL: universalWatchlistStorageDirectory)
    var universalWatchlistNativeViewStore: (any NativeWatchlistViewStoring)?
    var universalWatchlistNativeViewLoaded = false
    var universalWatchlistDestinationIDs: Set<WatchlistDestinationID> = []
    var universalWatchlistRefreshGeneration: UInt64 = 0
    var nativeWatchlistRefreshInFlight: WatchlistReconciler?
    var universalWatchlistProfileID: String?
    var universalWatchlistRetryScheduler: WatchlistRetryScheduler?
    var universalWatchlistShouldResumeAuthentication = true
    var universalWatchlistIdentityUpdateTask: Task<Void, Never>?

    private let store: DurableLocalStateStore?
    private let outbox: any WatchMutationStoring
    private let isCurrent: @MainActor () -> Bool
    private weak var root: MacLibrary?
    private var retired = false
    private var loader: TrackerWatchHistoryLoader?
    private var preparation: Task<Void, Never>?
    private var foregroundCheck: Task<Void, Never>?
    private var ready = false
    private(set) var reports: Task<Void, Never>?
    private lazy var connectivity = WatchOutboxConnectivity { [weak self] in self?.retry() }
    private let metadata: MetadataProviderSettingsStore
    private let transient: Bool
    private weak var cloud: MacCloudSync?
    lazy var delivery = VideoTrackerDelivery(services: services)
    lazy var identityIndex = IdentityIndexModel(
        activeAccounts: { [weak self] in self?.resolvedActiveAccounts ?? [] },
        namespace: { [weak self] in self?.playback.namespace },
        onPublish: { [weak self] in
            guard let self, authorized else { return }
            universalWatchlistIdentityDidUpdate()
            retry()
            checkHistory()
        },
        isWarmingAllowed: { [weak self] in self?.authorized == true },
        persistenceStore: transient ? InMemoryIdentityIndexStore() : nil
    )
    lazy var reconciler = makeReconciler()

    init(viewer: MacViewer, root: MacLibrary?, profiles: ProfilesModel, services: TrackerServices,
         store: DurableLocalStateStore?, directory: URL?, flags: RuntimeFeatureFlags = .buildDefault,
         cloud: MacCloudSync? = nil,
         isCurrent: @escaping @MainActor () -> Bool) throws {
        self.root = root
        self.profiles = profiles
        self.services = services
        self.store = store
        self.isCurrent = isCurrent
        self.runtimeFeatureFlags = flags
        self.playback = viewer.playback
        metadata = MetadataProviderSettingsStore(defaults: viewer.defaults, namespace: viewer.namespace)
        transient = directory == nil
        universalWatchlistStorageDirectory = directory?.appendingPathComponent("Watchlist", isDirectory: true)
        self.cloud = cloud
        universalWatchlist = cloud?.watchlist ?? WatchlistModel(storageDirectory: universalWatchlistStorageDirectory)
        mediaAliasLedger = cloud?.aliases ?? MediaAliasLedgerModel(storageDirectory: directory?.appendingPathComponent("Aliases", isDirectory: true))
        if let store {
            outbox = try DurableWatchMutationStore(store: store, profileID: viewer.profileID) {
                PlozzLog.app.error("Mac watch outbox unavailable; preserving corrupt state")
            }
        } else {
            outbox = InMemoryWatchMutationStore()
        }
        guard profiles.activeProfileID == viewer.profileID,
              services.historyReaders.allSatisfy({ $0.historySyncNamespace == viewer.namespace }) else {
            throw AppError.accessRestricted
        }
        for reader in services.historyReaders { bindTrackerHistorySync(reader, store: store) }
        if let store {
            services.bindHistoryExports(store: store) { [weak self] in
                guard let self, authorized, !trackerWatchHistory.enabled else { throw TrackerHistoryError.scopeChanged }
                return exportSource()
            }
        }
        services.publicMetaDB.resolveEpisodeIdentity = { [weak self] content in
            guard let self, authorized else { throw CancellationError() }
            let settings = metadata.load()
            return try await PublicMetaDBCatalogResolver.episodeIdentity(content, metadataSettings: settings) { [weak self] in
                self?.authorized == true && self?.metadata.load() == settings
            }
        }
        trackerWatchHistory.libraryIndex = identityIndex.identitySnapshotStore
        loader = TrackerWatchHistoryLoader(readers: services.historyReaders) { [weak self] in
            guard let self else { return nil }
            return (trackerWatchHistory, playback.namespace, authorized, trackerHistorySyncIsForeground)
        }
    }

    var authorized: Bool { !retired && isCurrent() && !OfflineMode.shared.isEnabled }
    var historyProfile: Profile { profiles.activeProfile }
    var trackerWatchHistory: TrackerWatchHistory { playback.trackerWatchHistory }
    var accountsProviders: MacTrackerRuntime { self }
    var accounts: [Account] { resolvedActiveAccounts.map(\.account) }
    var homeAccounts: [ResolvedAccount] { resolvedActiveAccounts }
    var credentialRevision: @MainActor (Account) -> CredentialRevision {
        { [weak self] account in self?.root?.source(account.id)?.account.credentialRevision ?? account.credentialRevision }
    }
    var resolvedActiveAccounts: [ResolvedAccount] {
        guard authorized, let root else { return [] }
        return ([root] + root.additional).filter(\.authorized).map(\.resolvedAccount)
    }
    var watchMutationServerScope: WatchMutationServerScope { .init(profile: historyProfile, accounts: accounts) }
    var trackerWatchlistDestinations: [any WatchlistDestination] { services.destinations }
    var trackersAreScopedToActiveProfile: Bool { authorized }
    var activeProfileAwaitsUnlock: Bool { !authorized }
    // Each activation constructs a registry for just that viewer.
    func ensureTrackersScopedToActiveProfile() async {}
    func scheduleCloudPublish() { cloud?.schedulePublish() }

    func isCurrentWatchMutationServerScope(_ scope: WatchMutationServerScope?, isPlexIdentityResolved: (String) -> Bool) -> Bool {
        guard authorized, let scope, scope.profileID == profiles.activeProfileID else { return false }
        let current = watchMutationServerScope
        return scope.accounts.allSatisfy {
            current.accounts.contains($0) && ($0.providerKind != .plex || isPlexIdentityResolved($0.accountID))
        }
    }

    private func hasResolvedPlexIdentity(_ id: String) -> Bool {
        guard let owner = root?.source(id), owner.authorized, owner.provider.kind == .plex else { return false }
        return historyProfile.homeUserBinding(forPlexAccount: id)?.homeUserID == owner.plexGrant?.user.id
    }

    private func permitsDelivery(_ scope: WatchMutationServerScope) -> Bool {
        isCurrentWatchMutationServerScope(scope, isPlexIdentityResolved: hasResolvedPlexIdentity)
    }

    func provider(forAccountID id: String) -> (any MediaProvider)? {
        guard authorized, let owner = root?.source(id), owner.authorized else { return nil }
        if let scope = WatchMutationDeliveryAuthorization.current?.serverScope {
            guard permitsDelivery(scope),
                  scope.accounts.contains(where: { $0.accountID == id }) else { return nil }
        }
        return owner.provider
    }

    func start() async {
        guard authorized else { return }
        _ = connectivity
        await withTaskGroup(of: Void.self) { group in
            for page in services.pages {
                group.addTask { [weak self] in
                    guard !Task.isCancelled, let self, await authorized else { return }
                    await services.refresh(page)
                }
            }
        }
        guard !Task.isCancelled, authorized else { return }
        ready = true
        identityIndex.warmIdentityIndex()
        retry()
        checkHistory()
        await prepareWatchlist()
    }

    func foreground(_ active: Bool) {
        setTrackerHistorySyncForeground(active && authorized)
        if trackerHistorySyncIsForeground {
            retry()
            checkHistory()
            if ready {
                Task { [weak self] in await self?.refreshWatchlistOnRevisit() }
            }
        } else {
            foregroundCheck?.cancel()
        }
    }

    func connectionsChanged() async {
        guard authorized, ready else { return }
        checkHistory()
        retry()
        await trackerWatchlistConnectionsChanged(services.destinations)
    }

    func retire() {
        retired = true
        plexDiscoverTokens.removeAll()
        foreground(false)
        preparation?.cancel()
        universalWatchlistIdentityUpdateTask?.cancel()
        universalWatchlistRefreshGeneration &+= 1
        if let scheduler = universalWatchlistRetryScheduler { Task { await scheduler.cancel() } }
        identityIndex.reset()
        loader = nil
        services.cancelPairing()
    }

    private func retry() {
        guard ready, authorized, trackerHistorySyncIsForeground else { return }
        Task { [weak self] in
            guard let self, authorized else { return }
            await reconciler.drain()
        }
    }

    func makeSession(_ reader: any TrackerHistorySyncReading) -> TrackerHistoryImportSession {
        makeTrackerHistoryImportSession(
            tracker: reader, reconciler: reconciler, syncStore: store,
            index: { [index = identityIndex.identitySnapshotStore] in index.current },
            isPlexIdentityResolved: { [weak self] in self?.hasResolvedPlexIdentity($0) == true },
            isAuthorized: { [weak self] in self?.authorized == true }
        )
    }

    private func checkHistory() {
        guard ready, authorized, trackerHistorySyncIsForeground, !trackerWatchHistory.enabled, foregroundCheck == nil else { return }
        foregroundCheck = Task { [weak self] in
            guard let self else { return }
            defer { foregroundCheck = nil }
            await checkTrackerHistory(readers: services.historyReaders, index: identityIndex.identitySnapshotStore,
                                      isAuthorized: { self.authorized }, makeSession: makeSession)
        }
    }

    private func exportSource() -> TrackerServerHistorySource {
        let scope = watchMutationServerScope
        return TrackerServerHistorySource(
            scope: scope, accounts: accounts.map { .init(account: $0) },
            resolveProvider: { [weak self] id in
                guard let provider = self?.provider(forAccountID: id) else { throw TrackerHistoryError.scopeChanged }
                return provider
            },
            isAuthorized: { [weak self] in
                self?.authorized == true && self?.trackerWatchHistory.enabled == false && self?.watchMutationServerScope == scope
            },
            isPlaying: { [reconciler] in await reconciler.isLiveSession(accountID: $0, itemID: $1, serverScope: scope) }
        )
    }

    private func makeReconciler() -> WatchStateReconciler {
        let applier = AppShellWatchMutationApplier(
            trackers: delivery, services: services, index: identityIndex.identitySnapshotStore,
            isActive: { [weak self] in await self?.authorized == true },
            validateServerScope: { [weak self] scope in
                guard await self?.permitsDelivery(scope) == true
                else { throw WatchMutationServerScopeError.unavailable }
            },
            resolveProvider: { [weak self] in await self?.provider(forAccountID: $0) },
            allAccountIDs: { [weak self] in
                await self?.deliveryAccounts() ?? []
            }
        )
        return WatchStateReconciler(
            store: outbox, applier: applier, permitsSourceHistory: { [trackerWatchHistory] in !trackerWatchHistory.enabled },
            onPersistenceFailure: { PlozzLog.app.error("Couldn’t save Mac watch activity") },
            onServerStateApplied: { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.authorized else { return }
                    self.root?.revision = UUID()
                }
            },
            onTrackerHistoryChanged: { [weak self] in
                Task { @MainActor in
                    guard let self, self.authorized else { return }
                    self.trackerWatchHistory.requestRefresh()
                }
            },
            automaticRetryAllowed: { [weak self] in await self?.mayRetry == true }
        )
    }

    private var mayRetry: Bool { authorized && trackerHistorySyncIsForeground && connectivity.isConnected }

    private func deliveryAccounts() -> [String] {
        guard authorized else { return [] }
        guard let scope = WatchMutationDeliveryAuthorization.current?.serverScope else { return accounts.map(\.id) }
        guard permitsDelivery(scope) else { return [] }
        return scope.accounts.map(\.accountID)
    }

    private func updateDownloads(_ mutation: WatchMutation) async {
        guard let root, !retired, isCurrent(), !trackerWatchHistory.enabled else { return }
        for source in root.downloadSources { await source.apply(mutation) }
    }

    func setPlayed(_ played: Bool, item: MediaItem) async throws {
        try await WatchMutationDeliveryAuthorization.check()
        let action: MediaItemAction = played ? .markWatched : .markUnwatched
        guard authorized, let id = item.sourceAccountID, provider(forAccountID: id) != nil,
              !trackerWatchHistory.enabled || MediaItemActionCatalog.supportsTrackerOnlyAction(action, item: item),
              let mutation = WatchMutationFactory.playedToggle(
                item: item, played: played, primaryAccountID: id,
                additionalSources: identityIndex.identitySnapshot.sourceRefs(for: item),
                crossServerSync: playback.settings.syncWatchAcrossServers && !trackerWatchHistory.enabled
              )?.bindingServerScope(watchMutationServerScope) else { throw AppError.accessRestricted }
        guard await reconciler.enqueue(reconciler.preparingSourceDelivery(mutation)) else { throw AppError.invalidResponse }
        await updateDownloads(mutation)
        await reconciler.drain()
    }

    func dismissFromHistory(_ item: MediaItem) async throws {
        try await WatchMutationDeliveryAuthorization.check()
        guard authorized, !trackerWatchHistory.enabled, let id = item.sourceAccountID,
              provider(forAccountID: id) is any ContinueWatchingRemovable,
              let mutation = WatchMutationFactory.removeFromContinueWatching(
                item: item, primaryAccountID: id, additionalSources: identityIndex.identitySnapshot.sourceRefs(for: item),
                crossServerSync: playback.settings.syncWatchAcrossServers
              )?.bindingServerScope(watchMutationServerScope) else { throw AppError.accessRestricted }
        guard await reconciler.enqueue(mutation) else { throw AppError.invalidResponse }
        await updateDownloads(mutation)
        await reconciler.drain()
    }

    private func reportingScope(downloaded: Bool) -> WatchMutationServerScope? {
        guard !retired, isCurrent(), let root, downloaded || !OfflineMode.shared.isEnabled else { return nil }
        return .init(profileID: historyProfile.id, resolvedAccounts: ([root] + root.additional).filter(\.authorized).map(\.resolvedAccount))
    }

    func reporter(for owner: MacLibrary, downloaded: Bool = false) -> MacPlayer.PlaybackReport {
        guard let scope = reportingScope(downloaded: downloaded) else { return { _, _, _ in } }
        let id = owner.account.id
        let sessionID = UUID()
        let video = VideoTrackerDelivery(services: services)
        let admissions = video.admissions
        let targets = services.playbackTargets(namespace: playback.namespace)
        let musicConnection = services.lastfm?.historyConnectionID
        var started: Date?
        return { [weak self, weak owner] request, progress, event in
            guard let self, let owner, owner.authorized, scope == reportingScope(downloaded: downloaded),
                  progress.positionSeconds.isFinite, progress.positionSeconds >= 0 else { return }
            let now = Date()
            if event == .start { started = now }
            guard let started else { return }
            let trackerOnly = trackerWatchHistory.enabled
            let sync = playback.settings.syncWatchAcrossServers && !trackerOnly
            reports = Task { [weak self, previous = reports] in
                await previous?.value
                guard let self, owner.authorized, scope == reportingScope(downloaded: downloaded) else { return }
                switch request {
                case .live: return
                case .audio(let audio):
                    guard let music = services.lastfm, let musicConnection, music.historyConnectionID == musicConnection,
                          music.trackerEnabled else { return }
                    await TrackerActivationStore.$eventDate.withValue(started) {
                        await music.scrobbler.handle(track: audio.track, event: event, position: progress.positionSeconds,
                                                     duration: progress.durationSeconds ?? 0)
                    }
                case .video(let request):
                    let item = request.item.taggingSource(id)
                    guard !request.suppressOrdinaryWatchReporting, !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer,
                          item.kind == .movie || item.kind == .episode else { return }
                    let duration = progress.durationSeconds ?? 0
                    let position = progress.positionSeconds
                    let percent = WatchProgressMath.watchedPercent(position: position, engineDuration: duration, itemRuntime: nil)
                    if event == .start, !downloaded {
                        await reconciler.beginLiveSession(accountID: id, itemID: item.id, serverScope: scope)
                    }
                    guard owner.authorized, scope == reportingScope(downloaded: downloaded) else { return }
                    if event == .progress || event == .stop {
                        if !targets.isEmpty, position > 1, duration.isFinite, duration > 0 {
                            do {
                                let sample = try TrackerPlaybackSample(sessionID: sessionID, startedAt: started, capturedAt: now,
                                                                       item: item, position: position, duration: duration, isFinal: event == .stop)
                                await targets.enqueue(sample, scope: scope, on: reconciler)
                            } catch { PlozzLog.playback.error("Invalid Mac tracker playback sample") }
                        }
                        guard owner.authorized, scope == reportingScope(downloaded: downloaded) else { return }
                        let mutation = WatchMutationFactory.playbackStop(
                            item: item, position: position, watchedPercent: downloaded && event != .stop ? 0 : percent, primaryAccountID: id,
                            additionalSources: identityIndex.identitySnapshot.sourceRefs(for: item),
                            crossServerSync: sync, capturedAt: now
                        )?.bindingServerScope(scope)
                        let admitted = mutation.map { self.reconciler.preparingSourceDelivery($0, trackerOnly: trackerOnly) }
                        if downloaded {
                            // Offline playback has no live server session. Persist while disconnected;
                            // ordinary foreground/connectivity retries own eventual delivery.
                            if let admitted { await reconciler.enqueue(admitted, trackerAdmissions: admissions) }
                            if event == .stop, authorized { await reconciler.drain() }
                        } else if event == .stop {
                            await reconciler.finishLiveSession(accountID: id, itemID: item.id, mutation: admitted,
                                                               serverScope: scope, trackerAdmissions: admissions) { [weak self] in
                                if let admitted { Task { @MainActor in await self?.updateDownloads(admitted) } }
                            }
                        } else {
                            if let admitted, await reconciler.enqueue(admitted, trackerAdmissions: admissions) {
                                await updateDownloads(admitted)
                            }
                            await reconciler.drain()
                        }
                    }
                    guard authorized, owner.authorized, event != .progress else { return }
                    await TrackerActivationStore.$capturedAdmissions.withValue(admissions) {
                        if event == .stop && progress.reachedFinishedThreshold {
                            // The durable stop already owns completions; WeTrakr also closes its live session.
                            await video.endLiveWatch(item: item, progress: percent)
                        } else {
                            await video.scrobble(item: item, progress: percent, event: event)
                        }
                    }
                }
            }
        }
    }

    func prepareWatchlist() async {
        guard authorized, runtimeFeatureFlags.isEnabled(.universalWatchlist) else { return }
        if let preparation { return await preparation.value }
        let task = Task { [weak self] in
            guard let self, authorized else { return }
            await prepareUniversalWatchlist()
            guard authorized else { return }
            root?.feeds.updateWatchlist(from: self)
        }
        preparation = task
        await task.value
        preparation = nil
    }

    func changeWatchlist(_ item: MediaItem) async throws {
        if !isUniversalWatchlistPresentationReady { await prepareWatchlist() }
        guard authorized, isUniversalWatchlistPresentationReady else { throw AppError.accessRestricted }
        let adding = !universalWatchlistMembership(item)
        try await WatchMutationDeliveryAuthorization.check()
        guard authorized, await performUniversalWatchlist(adding: adding, item: item) else { throw AppError.invalidResponse }
        guard authorized else { throw AppError.accessRestricted }
        beginUniversalWatchlistFanOut(adding: adding, item: item)
        root?.feeds.updateWatchlist(from: self)
        root?.revision = UUID()
    }

}
#endif
