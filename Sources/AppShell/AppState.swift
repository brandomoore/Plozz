import Foundation
import CryptoKit
import Observation
import AppRuntime
import MetadataKit
import CoreModels
import CoreNetworking
import CoreSecureStore
import CoreUI
import FeatureAuth
import FeatureDiscovery
import FeatureDiscoveryCore
import FeatureMusic
import FeatureLiveTV
import FeatureLiveTVCore
import FeatureProfiles
import FeatureSyncSetup
import FeatureSyncCloud
import FeatureWatchlistCore
import MediaTransportCore
import MediaDownloads
import MediaTransportFTP
import MediaTransportHTTP
import MediaTransportSMB
import MediaTransportWebDAV
import MediaTransportSFTP
import MediaTransportNFS
import ProviderJellyfin
import ProviderSilo
import ProviderPlex
import ProviderShare
import EnginePlozzigen
import RatingsService
import TraktService
import SeerService
import SimklService
import WetrakrService
import MDBListService
import PublicMetaDBService
import LastFmService
import AniListService
import MALService
import TopShelfKit
import UIKit

@MainActor
@Observable
public final class AppState {
    public private(set) var state: SessionState = .launching
    @ObservationIgnored public lazy var guidePreparation = LiveTVGuidePreparationModel { [weak self] id in
        guard let self, !self.profileFlow.isChoosingProfile, !self.profileFlow.isForegroundLocked,
              self.profileFlow.pendingLockedProfile == nil, self.profileFlow.pendingParentalSwitch == nil,
              !self.profileFlow.activeProfileAwaitsUnlock,
              self.plexHomeUsers.pendingPlexPINRequest == nil,
              !self.accountsProviders.activeProfileAwaitsIdentity else { return nil }
        return self.accountsProviders.liveTVProviderResolver()(id)
    }
    @ObservationIgnored public lazy var liveTVAlternateAddresses = accountsProviders.makeLiveTVAlternateAddressesModel()

    @ObservationIgnored public lazy var extraGuides = accountsProviders.makeExtraGuidesModel { [weak self] id in
        self?.guidePreparation.start(accountID: id, refresh: true)
    }

    private static func seerrAccountConnectionStore() -> SeerAccountConnectionStore {
        SeerAccountConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
    }

    private static func currentSeerrProfiles() -> [String: SeerProfileConnections]? {
        do { return try seerrAccountConnectionStore().exportAPIKeys() }
        catch {
            PlozzLog.auth.error("Seerr pairing could not read profile connections")
            return nil
        }
    }
    private let appAdmission: AppAdmissionModel
    private let setupCheckpoints: ProfileSetupCheckpointStore
    @ObservationIgnored private(set) var onboardingVisit = UUID()
    @ObservationIgnored private var accountSetupOriginProfileID: String?
    @ObservationIgnored private var firstProfileSource: (id: String, generation: Int)?
    @ObservationIgnored private var reviewingStagedPlexVisit: UUID?

    var isConnectingFirstProfileSource: Bool {
        guard let firstProfileSource else { return false }
        return firstProfileSource.id == profilesModel.activeProfileID
            && firstProfileSource.generation == profilesModel.selectionGeneration
            && profileFlow.pendingSetupProfile?.id == firstProfileSource.id
    }

    var isChoosingSetupPlexIdentity: Bool {
        guard isConnectingFirstProfileSource else { return false }
        switch state {
        case .onboarding(.selectPlexUser, _): return true
        case let .onboarding(.authenticating(server), _): return server.provider == .plex
        default: return false
        }
    }

    var presentsAccountSetupOverApp: Bool {
        switch state {
        case .onboarding(_, canReturnToApp: true), .failed(_, canReturnToApp: true):
            return accountSetupOriginProfileID == profilesModel.activeProfileID
                && profileFlow.pendingSetupProfile == nil
        default: return false
        }
    }

    var rootPresentationState: SessionState {
        presentsAccountSetupOverApp ? .ready : state
    }

    public static var isStandalonePlaybackAvailable: Bool {
        true
    }

    public var admissionContext: AppAdmissionContext {
        appAdmission.context(
            hasMediaAccounts: !accountsProviders.accounts.isEmpty,
            standalonePlaybackAvailable: Self.isStandalonePlaybackAvailable
        )
    }

    public var canEnterApp: Bool { admissionContext.canEnterApp }
    var isLiveTVProfileAuthorized: Bool { isActiveProfileAuthorized }

    @ObservationIgnored lazy var topShelfPublication = TopShelfPublication(
        displayOwner: { [weak self] in self?.topShelfDisplayOwner },
        retainedOwners: { [weak self] in self?.topShelfRetainedOwners },
        viewer: { [weak self] in self?.topShelfViewer }
    )

    /// A browsing lock suspends credentials without changing which viewer owns Top Shelf.
    var topShelfDisplayOwner: Data? {
        let selected = accountsProviders.activeAccountIDs
        let accounts = accountsProviders.navigationAccounts.sorted { $0.id < $1.id }
        guard accountsProviders.hasResolvedAccounts, !accountsProviders.activeProfileAwaitsIdentity,
              !selected.isEmpty, Set(accounts.map(\.id)) == selected else { return nil }
        return Self.shelfOwner(profile: profilesModel.activeProfile, accounts: accounts,
                               trackerScope: accountsProviders.trackerWatchHistory.exportScope)
    }

    private var topShelfRetainedOwners: Set<Data>? {
        guard accountsProviders.hasResolvedAccounts, profilesModel.sourceMembershipsPrepared,
              profilesModel.unconfirmedAccountSelectionProfileIDs.isEmpty else { return nil }
        let accounts = accountsProviders.accounts.sorted { $0.id < $1.id }
        return Set(profilesModel.profiles.compactMap { profile in
            let selected = Set(accountsProviders.activeAccountIDs(forProfile: profile.id))
            guard !selected.isEmpty else { return nil }
            let trackerScope = accountsProviders.trackerWatchHistory(forProfileID: profile.id)?.exportScope
            return Self.shelfOwner(profile: profile, accounts: accounts.filter { selected.contains($0.id) },
                                   trackerScope: trackerScope)
        })
    }

    private static func shelfOwner(profile: Profile, accounts: [Account], trackerScope: String?) -> Data {
        let scope = WatchMutationServerScope(profile: profile, accounts: accounts)
        let identity = scope.persistenceKey + accounts.map { $0.credentialRevision.rawValue.uuidString }.joined()
        return Data(SHA256.hash(data: Data((identity + (trackerScope.map { "|tracker:\($0)" } ?? "")).utf8)))
    }

    var topShelfViewer: TopShelfPublication.Viewer? {
        guard isActiveProfileAuthorized, accountsProviders.hasResolvedAccounts,
              plexHomeUsers.plexReauthentication == nil, plexHomeUsers.pendingPlexUserSelection == nil
        else { return nil }
        let profileID = profilesModel.activeProfileID
        let selected = accountsProviders.activeAccountIDs
        guard !selected.isEmpty, selected == Set(accountsProviders.activeAccountIDs(forProfile: profileID))
        else { return nil }
        // Plex token resolution is not observable. Read the generation even while tokens
        // are pending so publication can resume.
        let generation = plexHomeUsers.plexIdentityGeneration
        let resolved = accountsProviders.resolvedActiveAccounts.map(\.account)
        // Home can render a partial account set, but exporting cached or household titles
        // while a viewer credential is missing risks showing another user's library.
        guard Set(resolved.map(\.id)) == selected else { return nil }
        return .init(homeScope: HomeRuntimeScope.homeScopeKey(
            profileID: profileID, accounts: resolved, plexIdentityGeneration: generation,
            signInGeneration: accountsProviders.activeSignInGeneration
        ), accountIDs: selected)
    }

    func lockBrowsingForForegroundIfNeeded() {
        if !profileFlow.isForegroundLocked {
            guard case .ready = rootPresentationState else { return }
        }
        profileFlow.lockForForegroundIfNeeded()
    }

    var isActiveProfileAuthorized: Bool {
        guard canEnterApp, case .ready = state else { return false }
        return !profileFlow.isChoosingProfile
            && !profileFlow.isForegroundLocked
            && profileFlow.pendingLockedProfile == nil
            && profileFlow.pendingParentalSwitch == nil
            && profileFlow.pendingIdentityAccountID == nil
            && profileFlow.pendingSetupProfile == nil
            && profileFlow.pendingLockOfferProfile == nil
            && !profileFlow.isPickingAppearanceForNewProfile
            && !profileFlow.hasResumableSetup
            && plexHomeUsers.pendingPlexPINRequest == nil
            && !profileFlow.activeProfileAwaitsUnlock
            && !accountsProviders.activeProfileAwaitsIdentity
    }
    public var allowsStandalonePlayback: Bool { admissionContext.explicitStandaloneChoice }
    public var pendingStandaloneLiveTVEntry: Bool { appAdmission.pendingLiveTVEntry }

    @discardableResult
    public func consumeStandaloneLiveTVEntryIntent() -> Bool {
        appAdmission.consumeLiveTVEntryIntent()
    }

    /// Record standalone admission only after playlist or free-channel setup requested by the
    /// viewer succeeds.
    @discardableResult
    public func recordSuccessfulIPTVSetup() -> Bool {
        let accepted = appAdmission.recordStandaloneChoice(isAvailable: Self.isStandalonePlaybackAvailable)
        if accepted { profileSettings.navigationStyleModel.showsLiveTV = true }
        return accepted
    }

    public private(set) var pendingOnboardingProvider: ProviderKind?
    @ObservationIgnored public private(set) var pendingIPTVPlaylist: LiveTVPlaylistSource?
    @ObservationIgnored public private(set) var pendingIPTVAccount: Account?
    private var pendingAdditionalUser: (serverKey: String, profileID: String)?

    /// Passing a binding through Home invalidates the navigation stack on unrelated updates.
    /// Keep the request observable only at the consuming leaf.
    @ObservationIgnored public private(set) lazy var pendingPlay = PendingPlayRequest(
        currentScope: { [weak self] home in
            guard let scope = self?.mediaLinkScope, scope.home == home else { return nil }
            return scope
        },
        isAuthorized: { [weak self] in self?.isActiveProfileAuthorized == true }
    )

    var mediaLinkScope: PendingPlayRequest.Scope? {
        guard isActiveProfileAuthorized, accountsProviders.hasResolvedAccounts,
              plexHomeUsers.plexReauthentication == nil, plexHomeUsers.pendingPlexUserSelection == nil,
              !accountsProviders.homeAccounts.isEmpty,
              Set(accountsProviders.homeAccounts.map(\.account.id)).isSubset(of:
                accountsProviders.activeAccountIDs(forProfile: profilesModel.activeProfileID)
              ) else { return nil }
        let home = HomeRuntimeScope.homeScopeKey(
            profileID: profilesModel.activeProfileID, accounts: accountsProviders.homeAccounts.map(\.account),
            plexIdentityGeneration: plexHomeUsers.plexIdentityGeneration,
            signInGeneration: accountsProviders.activeSignInGeneration
        )
        return .init(home: home, authorization: accountsProviders.liveTVAuthorizationID,
                     hiddenLibraries: profileSettings.homeLibraryVisibilityModel.visibility.disabledKeys)
    }

    public let screenshotDirector = ScreenshotDirector()

    public let profileSettings: ProfileSettingsModel

    /// Crash reporting consent belongs to the app on this device, not to the active profile.
    public let crashReportingModel = CrashReportingSettingsModel()

    public let metadataProviderSettingsModel = MetadataProviderSettingsModel()

    public let cacheBudgetSettingsModel = CacheBudgetSettingsModel()

    public let tmdbUserKeyModel: TMDBUserKeyModel

    public let profilesModel: ProfilesModel
    @ObservationIgnored
    public private(set) lazy var familyGuidance = FamilyGuidanceService(
        accounts: accountsProviders, profiles: profilesModel, plexHome: plexHomeUsers
    )
    public let mediaAliasLedger: MediaAliasLedgerModel
    public let transientStatusPresenter = TransientStatusPresenter()
    public let universalWatchlist: WatchlistModel
    public let runtimeFeatureFlags: RuntimeFeatureFlags
    @ObservationIgnored
    public var universalWatchlistReconciler: WatchlistReconciler?
    @ObservationIgnored
    public var universalWatchlistMutationStore: DurableWatchlistMutationStore?
    @ObservationIgnored
    public var universalWatchlistNativeView: NativeWatchlistView = .empty
    @ObservationIgnored
    public private(set) lazy var universalWatchlistAnimeBridge = AnimeIDBridgeStore(
        directoryURL: Self.universalWatchlistStorageDirectory()
    )
    @ObservationIgnored
    public var universalWatchlistNativeViewStore:
        (any NativeWatchlistViewStoring)?
    @ObservationIgnored
    public var universalWatchlistNativeViewLoaded = false
    @ObservationIgnored
    public var universalWatchlistDestinationIDs:
        Set<WatchlistDestinationID> = []
    @ObservationIgnored
    public var universalWatchlistRefreshGeneration: UInt64 = 0
    @ObservationIgnored
    public var nativeWatchlistRefreshInFlight: WatchlistReconciler?
    @ObservationIgnored
    public var universalWatchlistProfileID: String?
    @ObservationIgnored
    public var universalWatchlistRetryScheduler: WatchlistRetryScheduler?
    @ObservationIgnored
    public var universalWatchlistShouldResumeAuthentication = false
    @ObservationIgnored
    public var universalWatchlistIdentityUpdateTask: Task<Void, Never>?

    /// Share one player across tab rebuilds and stop it on profile changes so the previous
    /// viewer's audio cannot keep playing.
    public let audioController = AudioPlaybackController()

    public private(set) var pendingLibrarySelectionAccountIDs: [String] = []

    private struct PendingOnboardingContinuation {
        var isFirstRun: Bool
        var applyPlexIdentity: Bool
    }
    private var pendingOnboardingContinuation: PendingOnboardingContinuation?

    /// All servers added in one Plex sign-in share the same Home roster and must receive the
    /// same viewer binding.
    private var pendingPlexUserApplyToAccountIDs: [String] = []

    public let ratingsProvider: any ExternalRatingsProviding

    let trackers: TrackerServices
    public let traktService: TraktService

    public let simklService: SimklService
    public let wetrakrService: WetrakrService
    public let mdbListService: MDBListService
    public let publicMetaDBService: PublicMetaDBService

    public let seerService: SeerService

    public let anilistService: AniListService

    public let malService: MALService

    public let lastfmService: LastFmService

    @ObservationIgnored
    public private(set) lazy var mediaItemActionHandler: any MediaItemActionHandling =
        MediaItemActionCoordinator(
            providerResolver: { [unowned self] accountID in
                guard let accountID else { return self.accountsProviders.primaryProvider }
                return self.accountsProviders.provider(forAccountID: accountID)
            },
            providerCapabilityResolver: { [unowned self] accountID in
                let provider = accountID.flatMap { id in
                    self.accountsProviders.homeAccounts.first {
                        $0.account.id == id
                    }?.provider
                } ?? self.accountsProviders.homeAccounts.first?.provider
                guard let provider else { return nil }
                return (
                    provider is WatchStateProviding,
                    provider is WatchlistProviding,
                    provider is MetadataRefreshing
                )
            },
            additionalSources: { [unowned self] item in
                self.identityIndex.identitySnapshot.sourceRefs(for: item)
            },
            primaryAccountID: { [unowned self] in
                self.accountsProviders.primaryActiveAccount?.id
            },
            crossServerWatchSyncEnabled: { [unowned self] in
                self.profileSettings.playbackModel.settings.syncWatchAcrossServers
            },
            trackerOnlyWatchHistory: { [unowned self] in self.profileSettings.playbackModel.settings.trackerOnlyWatchHistory },
            trackerHistory: { [unowned self] in self.accountsProviders.trackerWatchHistory },
            activeNamespace: { [unowned self] in self.profilesModel.activeNamespace },
            refreshGeneration: { [weak self] account, library in
                guard let self, isActiveProfileAuthorized, accountsProviders.hasResolvedAccounts,
                      accountsProviders.activeAccountIDs.contains(account),
                      LibraryMatchScope(accountIDs: nil, disabledKeys: profileSettings.homeLibraryVisibilityModel.visibility.disabledKeys)
                        .allows(accountID: account, libraryID: library) else { return nil }
                return profilesModel.selectionGeneration
            },
            scopedHistoryOutbox: { [weak self] namespace in
                guard let self, isActiveProfileAuthorized, accountsProviders.hasResolvedAccounts,
                      profilesModel.activeNamespace == namespace else { return nil }
                let scope = accountsProviders.watchMutationServerScope
                guard accountsProviders.isCurrentWatchMutationServerScope(scope, isPlexIdentityResolved: plexHomeUsers.hasResolvedWatchMutationIdentity) else { return nil }
                return (scope, watchReconciler)
            },
            enqueueWatchMutation: { [unowned self] mutation in
                self.enqueueWatchMutation(mutation)
            },
            trackerHistoryEdits: { [unowned self] in self.trackers.historyEdits(item: $0, watched: $1, at: $2) },
            universalWatchlistEnabled: { [unowned self] in
                self.runtimeFeatureFlags.isEnabled(.universalWatchlist)
            },
            watchlistMembership: { [unowned self] item in
                self.universalWatchlistMembership(item)
            },
            watchlistMembershipRevision: { [unowned self] in
                self.universalWatchlistMembershipRevision
            },
            performUniversalWatchlist: { [unowned self] adding, item in
                await self.performUniversalWatchlist(
                    adding: adding,
                    item: item
                )
            },
            presentUniversalWatchlistFeedback: {
                [unowned self] icon, text in
                self.transientStatusPresenter.present(
                    icon: icon,
                    text: text
                )
            },
            beginUniversalWatchlistFanOut: {
                [unowned self] adding, item in
                self.beginUniversalWatchlistFanOut(
                    adding: adding,
                    item: item
                )
            },
            watchlistProviderChange: { [unowned self] accountID in
                self.watchlistProviderChange(for: accountID)
            },
            resolveDurableWatchlist: { [unowned self] items in
                self.resolvedUniversalWatchlistItems(candidates: items)
            },
            durableWatchlistPresentationReady: { [unowned self] in
                self.isUniversalWatchlistPresentationReady
            },
            durableWatchlistLoadingTarget: { [unowned self] in
                self.universalWatchlistLoadingTargetCount
            },
            rehydratePersistedArtworkItems: { [unowned self] items in
                self.rehydratedPersistedArtwork(items)
            },
            seedLegacyUniversalWatchlist: { [weak self] _ in
                try? await self?.seedLegacyUniversalWatchlist()
            },
            droppedShows: .shared
        )

    /// Keep one reconciler per profile so switching away and back cannot start competing
    /// writers for the same durable outbox.
    @ObservationIgnored
    private var watchReconcilers: [String: WatchStateReconciler] = [:]
    @ObservationIgnored private var watchRetryIsActive = true
    @ObservationIgnored private lazy var watchOutboxConnectivity = WatchOutboxConnectivity { [weak self] in
        self?.retryWatchOutboxIfAllowed()
    }
    @ObservationIgnored
    private var trackerProfileGeneration: UInt64 = 0
    public var watchReconciler: WatchStateReconciler {
        _ = watchOutboxConnectivity
        let profileID = profilesModel.activeProfileID
        if let existing = watchReconcilers[profileID] { return existing }
        let created = makeWatchReconciler(profileID: profileID)
        watchReconcilers[profileID] = created
        return created
    }

    @ObservationIgnored
    private var offlineDownloadRegistries: [String: DownloadedMediaRegistry] = [:]
    @ObservationIgnored
    private let downloadStorageLocator: any DownloadStorageLocating =
        PlatformDownloadStorageLocator()

    public var offlinePlaybackResolver: (any OfflinePlaybackResolving)? {
        guard let durableLocalStateStore else { return nil }
        let profileID = profilesModel.activeProfileID
        let registry: DownloadedMediaRegistry
        if let existing = offlineDownloadRegistries[profileID] {
            registry = existing
        } else {
            let store: any DownloadedMediaStoring
            do {
                store = try DurableDownloadedMediaStore(
                    store: durableLocalStateStore,
                    profileID: profileID,
                    onLoadFailure: {
                        PlozzLog.app.error(
                            "Durable download catalog unavailable; preserving corrupt state"
                        )
                    }
                )
            } catch {
                PlozzLog.app.error(
                    "Durable download catalog address invalid; using memory only"
                )
                store = InMemoryDownloadedMediaStore()
            }
            registry = DownloadedMediaRegistry(store: store)
            offlineDownloadRegistries[profileID] = registry
        }
        return RegistryOfflinePlaybackResolver(
            registry: registry,
            storage: downloadStorageLocator
        )
    }

    private func makeWatchReconciler(
        profileID: String
    ) -> WatchStateReconciler {
        let profile = profilesModel.profiles.first { $0.id == profileID }
            ?? profilesModel.activeProfile
        let trackerNamespace = profile.settingsNamespace(
            isDefault: profilesModel.isDefault(profile)
        )
        let store: any WatchMutationStoring
        if let durableLocalStateStore {
            do {
                store = try DurableWatchMutationStore(
                    store: durableLocalStateStore,
                    profileID: profileID,
                    onLoadFailure: {
                        PlozzLog.app.error(
                            "Durable watch outbox unavailable; preserving corrupt state"
                        )
                    }
                )
            } catch {
                PlozzLog.app.error(
                    "Durable watch outbox address invalid; using memory only"
                )
                store = InMemoryWatchMutationStore()
            }
        } else {
            store = InMemoryWatchMutationStore()
        }
        let applier = AppShellWatchMutationApplier(
            trackers: VideoTrackerDelivery(namespace: trackerNamespace), services: trackers,
            index: identityIndex.identitySnapshotStore,
            isActive: { [weak self] in
                await MainActor.run {
                    self?.profilesModel.activeProfileID == profileID
                }
            },
            validateServerScope: { [weak self] scope in
                try await MainActor.run {
                    guard let self else { throw WatchMutationServerScopeError.unavailable }
                    try self.accountsProviders.requireWatchMutationServerScope(
                        scope, isPlexIdentityResolved: self.plexHomeUsers.hasResolvedWatchMutationIdentity
                    )
                }
            },
            resolveProvider: { [weak self] accountID in
                await MainActor.run {
                    guard let self, self.profilesModel.activeProfileID == profileID
                    else { return nil }
                    return self.accountsProviders.provider(
                        forWatchMutationAccountID: accountID,
                        isPlexIdentityResolved: self.plexHomeUsers.hasResolvedWatchMutationIdentity
                    )
                }
            },
            allAccountIDs: { [weak self] in
                // Probe only accounts the index warms. Inactive accounts are
                // outside this profile and would keep expansion inconclusive.
                await MainActor.run {
                    guard let self, self.profilesModel.activeProfileID == profileID else { return [] }
                    if let scope = WatchMutationDeliveryAuthorization.current?.serverScope {
                        do {
                            try self.accountsProviders.requireWatchMutationServerScope(
                                scope, isPlexIdentityResolved: self.plexHomeUsers.hasResolvedWatchMutationIdentity
                            )
                            return scope.accounts.map(\.accountID)
                        } catch { return [] }
                    }
                    return self.accountsProviders.homeAccounts.map(\.account.id)
                }
            }
        )
        return WatchStateReconciler(
            store: store,
            applier: applier,
            permitsSourceHistory: { [store = PlaybackSettingsStore(namespace: trackerNamespace)] in
                !store.load().trackerOnlyWatchHistory
            },
            onPersistenceFailure: {
                PlozzLog.app.error("Durable watch outbox write failed")
            },
            onServerStateApplied: { [weak self] mutation in
                Task { @MainActor in
                    guard let self, self.profilesModel.activeProfileID == profileID else { return }
                    if let scope = mutation.serverScope {
                        do {
                            try self.accountsProviders.requireWatchMutationServerScope(
                                scope, isPlexIdentityResolved: self.plexHomeUsers.hasResolvedWatchMutationIdentity
                            )
                        } catch { return }
                    }
                    mutation.postConfirmedWatchRefresh()
                }
            },
            onTrackerHistoryChanged: { [weak self] trackers in
                Task { @MainActor in
                    guard let self, self.profilesModel.activeProfileID == profileID else { return }
                    self.accountsProviders.trackerWatchHistory.requestRefresh(afterWriting: trackers)
                }
            },
            automaticRetryAllowed: { [weak self] in
                await MainActor.run {
                    guard let self else { return false }
                    return self.watchRetryIsActive && self.isActiveProfileAuthorized
                        && self.profilesModel.activeProfileID == profileID
                        && self.watchOutboxConnectivity.isConnected
                }
            }
        )
    }

    public func drainWatchOutbox() {
        let reconciler = watchReconciler
        Task { await reconciler.drain() }
    }

    func makeMDBListHistoryImport() -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(mdbListService)
    }

    func makeMDBListHistoryTransfer() -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(mdbListService, purpose: .transfer)
    }

    func makeWetrakrHistoryImport() -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(wetrakrService)
    }

    func makeSimklHistoryImport() -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(simklService)
    }

    func makeTraktHistoryImport() -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(traktService)
    }

    func makePublicMetaDBHistoryImport() -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(publicMetaDBService)
    }

    func makeAniListHistoryImport() -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(anilistService)
    }

    func makeMALHistoryImport() -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(malService)
    }

    private func makeTrackerHistoryImport(
        _ tracker: any TrackerHistoryReading, purpose: TrackerHistoryImportSession.Purpose = .enrollment
    ) -> TrackerHistoryImportSession {
        return accountsProviders.makeTrackerHistoryImportSession(
            tracker: tracker, purpose: purpose, reconciler: watchReconciler, syncStore: durableLocalStateStore,
            index: { [identityIndex] in identityIndex.identitySnapshotStore.current },
            isPlexIdentityResolved: { [weak self] in self?.plexHomeUsers.hasResolvedWatchMutationIdentity(forAccountID: $0) ?? false },
            isAuthorized: { [weak self] in
                guard let self else { return false }
                return self.isActiveProfileAuthorized
            }
        )
    }

    func synchronizeTrackerHistoryOnForeground() async {
        guard accountsProviders.trackerHistorySyncIsForeground,
              trackersAreScopedToActiveProfile, isActiveProfileAuthorized else { return }
        await accountsProviders.checkTrackerHistory(
            readers: historySyncReaders, index: identityIndex.identitySnapshotStore,
            isAuthorized: { trackersAreScopedToActiveProfile && isActiveProfileAuthorized },
            makeSession: { makeTrackerHistoryImport($0) }
        )
    }

    private var historySyncReaders: [any TrackerHistorySyncReading] {
        trackers.historyReaders
    }

    func setWatchRetryActive(_ active: Bool) {
        watchRetryIsActive = active
        if active { retryWatchOutboxIfAllowed() }
    }

    func retryWatchOutboxIfAllowed() {
        guard watchRetryIsActive, isActiveProfileAuthorized,
              watchOutboxConnectivity.isConnected else { return }
        drainWatchOutbox()
    }

    public func pendingWatchMutations() async -> [WatchMutation] {
        let profileID = profilesModel.activeProfileID
        let pending = await watchReconciler.snapshot().pending
        guard profilesModel.activeProfileID == profileID else { return [] }
        return pending.filter {
            accountsProviders.isCurrentWatchMutationServerScope(
                $0.serverScope, isPlexIdentityResolved: plexHomeUsers.hasResolvedWatchMutationIdentity
            )
        }
    }

    public func appliedWatchRecency() async -> [String: AppliedResumeRecord] {
        let profileID = profilesModel.activeProfileID
        let recency = await watchReconciler.snapshot().appliedRecency
        guard profilesModel.activeProfileID == profileID else { return [:] }
        return recency.filter {
            accountsProviders.isCurrentWatchMutationServerScope(
                $0.value.serverScope, isPlexIdentityResolved: plexHomeUsers.hasResolvedWatchMutationIdentity
            )
        }
    }

    public func enqueueWatchMutation(_ mutation: WatchMutation) {
        let reconciler = watchReconciler
        let mutation = reconciler.preparingSourceDelivery(mutation.bindingServerScope(accountsProviders.watchMutationServerScope))
        Task {
            await reconciler.enqueue(mutation)
            await reconciler.drain()
        }
    }

    /// Bind the outbox before playback. A delayed stop still belongs to the launching viewer,
    /// even if another Plex Home user now shares the account.
    func makePlaybackWatchBridge() -> WatchOutboxBridge {
        let reconciler = watchReconciler
        let profileID = profilesModel.activeProfileID
        let namespace = profilesModel.activeNamespace
        let serverAuthorization = accountsProviders.liveTVAuthorizationID
        let serverScope = accountsProviders.watchMutationServerScope
        let initialSnapshot = identityIndex.identitySnapshotStore.current
        let trackerTargets = trackers.playbackTargets(namespace: namespace)
        let isCurrent: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.profilesModel.activeProfileID == profileID
                && self.accountsProviders.liveTVAuthorizationID == serverAuthorization
                && self.accountsProviders.watchMutationServerScope == serverScope
        }
        return WatchOutboxBridge(
            beginLiveSession: { accountID, item in
                if isCurrent(), !PlaybackSettingsStore(namespace: namespace).load().trackerOnlyWatchHistory,
                   let viewer = serverScope.accounts.first(where: { $0.accountID == accountID }) {
                    ContinueWatchingOrigin.record(item, viewer: viewer, namespace: namespace)
                }
                Task {
                    await reconciler.beginLiveSession(accountID: accountID, itemID: item.id, serverScope: serverScope)
                }
            },
            finishPlayback: { [weak self] accountID, itemID, percent, mutation, item in
                let mutation = mutation.map { reconciler.preparingSourceDelivery($0.bindingServerScope(serverScope)) }
                if isCurrent() {
                    self?.publishOptimisticWatchState(
                        itemID: itemID, mutation: mutation, watchedPercent: percent, item: item
                    )
                }
                Task {
                    await reconciler.finishLiveSession(
                        accountID: accountID, itemID: itemID, mutation: mutation, serverScope: serverScope
                    )
                }
            },
            checkpoint: { mutation in
                let mutation = reconciler.preparingSourceDelivery(mutation.bindingServerScope(serverScope))
                Task {
                    await reconciler.enqueue(mutation)
                    await reconciler.drain()
                }
            },
            crossServerSync: {
                PlaybackSettingsStore.currentSyncAcrossServers(namespace: namespace)
            },
            identitySources: { [weak self] item in
                let snapshot = isCurrent()
                    ? self?.identityIndex.identitySnapshotStore.current ?? initialSnapshot
                    : initialSnapshot
                return snapshot.sourceRefs(for: item)
            },
            trackerPlayback: { sample in
                guard !trackerTargets.isEmpty else { return }
                Task {
                    if await trackerTargets.enqueue(sample, scope: serverScope, on: reconciler) { await reconciler.drain() }
                }
            },
            endWithoutProgress: { accountID, itemID, kind in
                Task {
                    await reconciler.finishLiveSession(
                        accountID: accountID, itemID: itemID, mutation: nil, serverScope: serverScope
                    )
                    if isCurrent() {
                        MediaItemMutation.postContinueWatchingRefresh(accountID: accountID, itemID: itemID, kind: kind)
                    }
                }
            }
        )
    }

    /// Queue the final position before releasing the live session or an older checkpoint can
    /// overwrite it. Asynchronous callbacks need the launch-time bridge.
    public func finishLiveWatchSession(accountID: String?, itemID: String, watchedPercent: Double, mutation: WatchMutation?, item: MediaItem? = nil) {
        let reconciler = watchReconciler
        let mutation = mutation.map { reconciler.preparingSourceDelivery($0.bindingServerScope(accountsProviders.watchMutationServerScope)) }
        FanoutDiagnostics.emit(FanoutDiagnostics.indexStateLine(identityIndex.identitySnapshotStore.current, phase: "stop-index"))
        publishOptimisticWatchState(itemID: itemID, mutation: mutation, watchedPercent: watchedPercent, item: item)
        Task {
            await reconciler.finishLiveSession(accountID: accountID, itemID: itemID, mutation: mutation)
        }
    }

    /// Playback reports 0–100; cards expect a 0–1 fraction. A finished play has zero resume
    /// position but full progress.
    private func publishOptimisticWatchState(itemID: String, mutation: WatchMutation?, watchedPercent: Double, item: MediaItem? = nil) {
        if mutation?.played == true, let item { DroppedShowsModel.shared.noteEpisodeWatched(item) }
        guard let mutation, !mutation.targets.isEmpty,
              !profileSettings.playbackModel.settings.trackerOnlyWatchHistory else { return }
        var ids = Set(mutation.targets.map(\.itemID))
        ids.insert(itemID)
        let scoped = Set(mutation.targets.map(\.id))
        if mutation.played == true {
            MediaItemMutation(itemIDs: ids, scopedItemIDs: scoped, played: true, resumePosition: 0, playedPercentage: 1, item: item).post()
        } else if let resume = mutation.resumePosition {
            let fraction = max(0, min(watchedPercent / 100, 1))
            MediaItemMutation(itemIDs: ids, scopedItemIDs: scoped, resumePosition: resume, playedPercentage: fraction, item: item).post()
        }
    }

    // MARK: - Eager identity index (single source of truth for cross-server sources)

    @ObservationIgnored
    public private(set) lazy var identityIndex: IdentityIndexModel = IdentityIndexModel(
        activeAccounts: { [weak self] in self?.accountsProviders.homeAccounts ?? [] },
        namespace: { [weak self] in self?.profilesModel.activeNamespace },
        onPublish: { [weak self] in
            self?.drainWatchOutbox()
            self?.universalWatchlistIdentityDidUpdate()
            Task { await self?.synchronizeTrackerHistoryOnForeground() }
        },
        isWarmingAllowed: { [weak self] in
            self?.profilesModel.activeProfile.needsSetup == false
        }
    )

    @ObservationIgnored public let startupBackgroundWorkGate: StartupBackgroundWorkGate
    @ObservationIgnored private var isBootstrapping = false
    @ObservationIgnored private nonisolated(unsafe) var deferredBootstrapTasks: [Task<Void, Never>] = []

    @ObservationIgnored
    private var perfHitchProbeTask: Task<Void, Never>?
    @ObservationIgnored
    private var perfMemorySamplerTask: Task<Void, Never>?

    private var machine = SessionStateMachine()

    public let accountsProviders: AccountsProvidersModel

    public let syncSetup: SyncSetupService

    /// Household configuration and media state share one CKSyncEngine per private database.
    /// Pairing secrets stay out of CloudKit records.
    @ObservationIgnored
    public private(set) lazy var cloudSync: CloudConfigSyncService? = Self.makeCloudSync(for: self)

    @ObservationIgnored
    lazy var providerCredentialSync = ProviderCredentialSync(
        accounts: accountsProviders.accountStore,
        canRestore: { [weak self] in
            guard let self, !profileFlow.managementRequiresParentalPIN else { return false }
            return (try? accountsProviders.prepareSourceRegistration()) != nil
        },
        didRestore: { [weak self] in
            guard let self else { return }
            accountsProviders.reloadAccounts()
            apply(.accountsChanged(accountsProviders.accounts))
            refreshPendingSyncedServers()
        },
        onProgress: { [weak self] in self?.initialSetupRestoration.recordProgress() })

    @ObservationIgnored
    public private(set) lazy var liveTVPortableSync: LiveTVPortableSyncBridge? =
        Self.makeLiveTVPortableSync(profiles: profilesModel)
    @ObservationIgnored
    var liveTVPortableSyncLifecycle: LiveTVPortableSyncLifecycle?

    @ObservationIgnored
    var cloudPublishTask: Task<Void, Never>?

    @ObservationIgnored
    var launchCloudTask: Task<Void, Never>?

    @ObservationIgnored
    var isPresentingSyncSetup = false

    @ObservationIgnored
    var dismissedSyncSetupOfferKeys: Set<String> = []

    @ObservationIgnored
    var syncSetupOfferPollTask: Task<Void, Never>?

    public let cloudSyncStatus = CloudSyncStatus()
    public let initialSetupRestoration = InitialSetupRestoration()

    public let cloudSyncUI = CloudSyncUIModel()

    @MainActor
    @discardableResult
    public func applyReceivedSetup(_ received: SyncSetupService.ReceivedSetup) -> SyncSetupService.ApplyOutcome {
        let store = accountsProviders.accountStore
        let receiverWasConfigured = profilesModel.firstRunProfileSetupComplete
        var pendingStore = PendingSyncedServersStore()
        received.retainPendingServers(in: &pendingStore)

        let incomingProfiles = received.config.profiles.map(\.profile)
        if !incomingProfiles.isEmpty {
            profilesModel.importProfiles(incomingProfiles)
        }
        for snap in received.config.profileSettings {
            guard let profile = profilesModel.profiles.first(where: { $0.id == snap.profileID }) else { continue }
            ProfileSettingsTransfer.apply(
                snap.entries,
                namespace: profile.settingsNamespace(isDefault: profilesModel.isDefault(profile))
            )
        }

        let descByID = Dictionary(received.config.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let secretByID = Dictionary((received.secrets?.accounts ?? []).map { ($0.accountID, $0) }, uniquingKeysWith: { a, _ in a })
        let shareByID = Dictionary((received.secrets?.shares ?? []).map { ($0.accountID, $0) }, uniquingKeysWith: { a, _ in a })
        if let seerr = received.secrets?.seerr {
            Self.installSeerrSecretIfAbsent(seerr)
            if let url = URL(string: seerr.baseURL) {
                do {
                    try Self.seerrAccountConnectionStore().importLegacyIfAbsent(
                        SeerConnection(baseURL: url, apiKey: seerr.apiKey),
                        profiles: received.config.profiles.map(\.profile)
                    )
                } catch { PlozzLog.auth.error("Seerr legacy pairing could not restore profile connections") }
            }
            Task { [seerService] in await seerService.reloadConnection() }
        }
        if let seerrProfiles = received.secrets?.seerrProfiles {
            do {
                try Self.seerrAccountConnectionStore().importAPIKeysIfAbsent(
                    seerrProfiles, allowedProfiles: Set(received.config.profiles.map(\.profile.id))
                )
                Task { [seerService] in await seerService.reloadConnection() }
            } catch { PlozzLog.auth.error("Seerr pairing could not restore profile connections") }
        }
        var expected = 0, added = 0
        var failedAccountIDs: [String] = []
        for auth in received.application.authorizedAuthorizations {
            guard let desc = descByID[auth.id] else { continue }
            if let secret = secretByID[auth.id], secret.provider.permitsCredentialTransfer {
                expected += 1
                let baseURL = desc.candidateBaseURLs.first ?? URL(string: secret.trustedOrigin) ?? URL(string: "https://localhost")!
                let server = MediaServer(id: desc.serverID, name: desc.serverName, baseURL: baseURL,
                                         provider: desc.provider,
                                         connectionURLs: desc.candidateBaseURLs.isEmpty ? nil : desc.candidateBaseURLs)
                let account = Account(id: desc.id, server: server, userID: desc.userID, userName: desc.userName,
                                      avatarURL: desc.avatarURL, deviceID: secret.deviceID)
                do {
                    try accountsProviders.prepareSourceRegistration()
                    try store.add(account, token: secret.token)
                    added += 1
                }
                catch {
                    failedAccountIDs.append(desc.id)
                    PlozzLog.auth.error("Sync setup: failed to add transferred account \(desc.id): \(error.localizedDescription)")
                }
            } else if let share = shareByID[auth.id] {
                guard let baseURL = desc.candidateBaseURLs.first else {
                    PlozzLog.auth.error("Sync setup: share \(desc.id) has no reachable URL — skipping (re-add it on this device)")
                    continue
                }
                guard let envelope = try? MediaShareCredentialCodec.decodeVersioned(share.credentialEnvelope) else {
                    PlozzLog.auth.error("Sync setup: share \(desc.id) credential envelope failed to decode — skipping")
                    continue
                }
                if case .generatedKey = envelope.authentication {
                    // Generated SSH keys stay on the source device. A share
                    // that requires one must be added locally and does not
                    // count as an attempted restore.
                    PlozzLog.auth.error("Sync setup: share \(desc.id) uses a device-local SSH key — skipping (re-add it on this device)")
                    continue
                }
                expected += 1
                let server = MediaServer(id: desc.serverID, name: desc.serverName, baseURL: baseURL,
                                         provider: .mediaShare,
                                         connectionURLs: desc.candidateBaseURLs.isEmpty ? nil : desc.candidateBaseURLs,
                                         mediaShareLibraryConfiguration: desc.mediaShareLibraryConfiguration)
                let account = Account(id: desc.id, server: server, userID: desc.userID, userName: desc.userName,
                                      avatarURL: desc.avatarURL, deviceID: store.deviceID())
                do {
                    try accountsProviders.prepareSourceRegistration()
                    try store.addMediaShare(account, credential: envelope, generatedPrivateKey: nil)
                    added += 1
                }
                catch {
                    failedAccountIDs.append(desc.id)
                    PlozzLog.auth.error("Sync setup: failed to add transferred share \(desc.id): \(error.localizedDescription)")
                }
            }
        }
        let outcome = SyncSetupService.ApplyOutcome(
            expectedCredentialed: expected, addedCredentialed: added,
            failedAccountIDs: failedAccountIDs, importedProfiles: incomingProfiles.count
        )
        accountsProviders.reloadAccounts()
        if outcome.isTotalCredentialFailure {
            apply(.accountsChanged(accountsProviders.accounts))
            PlozzLog.auth.error("Sync setup: all \(expected) credentialed account(s) failed to persist — not completing setup")
            return outcome
        }

        profilesModel.applySetupMemberships(from: received.config, receiverWasConfigured: receiverWasConfigured)

        profilesModel.markFirstRunProfileSetupComplete()
        accountsProviders.refreshActiveAccountSelection()
        rebuildSettingsModels()
        apply(.accountsChanged(accountsProviders.accounts))
        setSyncSetupEnabled(true)
        refreshPendingSyncedServers()
        return outcome
    }

    @ObservationIgnored
    public private(set) lazy var plexHomeUsers: PlexHomeUsersModel = PlexHomeUsersModel(
        accountsProviders: accountsProviders,
        profilesModel: profilesModel,
        runtimeFeatureFlags: runtimeFeatureFlags,
        switchProfile: { [weak self] id in self?.profileFlow.switchProfile(to: id) },
        onIdentityChanged: { [weak self] in self?.refreshForPlexIdentityChange() }
    )

    @ObservationIgnored
    public private(set) lazy var profileFlow: ProfileFlowModel = ProfileFlowModel(
        profilesModel: profilesModel,
        accountsProviders: accountsProviders,
        plexHomeUsers: plexHomeUsers,
        profileSettings: profileSettings,
        audioController: audioController,
        setupCheckpoints: setupCheckpoints,
        updateTrackersForActiveProfile: { [weak self] in await self?.updateTraktForActiveProfile() },
        discardWatchReconciler: { [weak self] id in self?.watchReconcilers[id] = nil },
        removeMediaAliases: { [weak self] id in self?.removeMediaAliases(forProfileID: id) },
        activateUniversalWatchlist: { [weak self] in
            self?.universalWatchlistRetryScheduler = nil
            Task { await self?.prepareUniversalWatchlist() }
        }
    )
    public let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving

    public let mediaShare: MediaShareRuntimeFacet

    @ObservationIgnored
    private lazy var mediaShareWorkScope = MediaShareWorkScopeController(
        snapshot: { [weak self] in
            guard let self else { return .paused }
            return .resolve(
                profileID: profilesModel.activeProfileID,
                isProfileAuthorized: isActiveProfileAuthorized,
                activeAccountIDs: accountsProviders.activeAccountIDs,
                accounts: accountsProviders.accounts,
                visibility: profileSettings.homeLibraryVisibilityModel.visibility
            )
        },
        apply: { [runtime = mediaShare.runtime] scope, revision in
            await runtime.setAutomaticWorkScope(scope, revision: revision)
        }
    )
    private let durableLocalStateStore: DurableLocalStateStore?
    private let systemBridge: SystemProfileBridging


    public init(
        accountStore: AccountPersisting? = nil,
        registry: ProviderRegistry? = nil,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? = nil,
        mediaShareRuntime: (any MediaShareRuntime)? = nil,
        durableLocalStateStore: DurableLocalStateStore? = nil,
        profilesModel: ProfilesModel? = nil,
        systemBridge: SystemProfileBridging? = nil,
        subtitleBehaviorModel: SubtitleBehaviorModel? = nil,
        subtitleStyleModel: SubtitleStyleModel? = nil,
        spoilerModel: SpoilerSettingsModel? = nil,
        playbackModel: PlaybackSettingsModel? = nil,
        themeModel: ThemeSettingsModel? = nil,
        themeMusicModel: ThemeMusicSettingsModel? = nil,
        diagnosticsModel: DiagnosticsSettingsModel? = nil,
        musicPlayerModel: MusicPlayerSettingsModel? = nil,
        homeLibraryVisibilityModel: HomeLibraryVisibilityModel? = nil,
        uiDensityModel: UIDensitySettingsModel? = nil,
        cardStyleModel: CardStyleSettingsModel? = nil,
        watchStatusIndicatorModel: WatchStatusIndicatorSettingsModel? = nil,
        navigationStyleModel: NavigationStyleSettingsModel? = nil,
        transparencyModel: TransparencyPreferenceModel? = nil,
        nightShiftModel: NightShiftSettingsModel? = nil,
        ratingsProvider: (any ExternalRatingsProviding)? = nil,
        traktService: TraktService? = nil,
        simklService: SimklService? = nil,
        wetrakrService: WetrakrService? = nil,
        mdbListService: MDBListService? = nil,
        seerService: SeerService? = nil,
        anilistService: AniListService? = nil,
        malService: MALService? = nil,
        lastfmService: LastFmService? = nil,
        runtimeFeatureFlags: RuntimeFeatureFlags = .buildDefault,
        appAdmissionStore: any AppAdmissionStoring = AppAdmissionStore(),
        setupCheckpoints: ProfileSetupCheckpointStore = .init(),
        startupBackgroundWorkGate: StartupBackgroundWorkGate? = nil
    ) {
        self.setupCheckpoints = setupCheckpoints
        self.startupBackgroundWorkGate = startupBackgroundWorkGate ?? StartupBackgroundWorkGate()
        self.appAdmission = AppAdmissionModel(store: appAdmissionStore)
        let resolvedAccountStore = accountStore ?? Self.makeDefaultAccountStore()
        let resolvedDurableLocalStateStore: DurableLocalStateStore?
        if let durableLocalStateStore {
            resolvedDurableLocalStateStore = durableLocalStateStore
        } else if accountStore == nil {
            do {
                resolvedDurableLocalStateStore =
                    try DurableLocalStateStoreFactory.userIndependent()
            } catch {
                PlozzLog.app.error(
                    "Durable local media state unavailable for this launch"
                )
                resolvedDurableLocalStateStore = nil
            }
        } else {
            resolvedDurableLocalStateStore = nil
        }
        self.durableLocalStateStore = resolvedDurableLocalStateStore
        let aliasStorageDirectory = Self.isRunningUnitTests
            ? nil
            : Self.mediaAliasStorageDirectory()
        self.mediaAliasLedger = MediaAliasLedgerModel(
            durableStore: aliasStorageDirectory == nil ? nil : resolvedDurableLocalStateStore,
            storageDirectory: aliasStorageDirectory
        )
        self.runtimeFeatureFlags = runtimeFeatureFlags
        self.universalWatchlist = WatchlistModel(
            storageDirectory: Self.isRunningUnitTests
                ? nil
                : Self.universalWatchlistStorageDirectory()
        )
        let resolvedRuntime: any MediaShareRuntime = mediaShareRuntime
            ?? AppShellMediaShareRuntimeFactory.make(accountStore: resolvedAccountStore)
        let defaultAuthenticatedHTTPResolver: ManagedAuthenticatedHTTPResolver?
        let resolvedAuthenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
        if let authenticatedHTTPResolver {
            self.authenticatedHTTPResolver = authenticatedHTTPResolver
            resolvedAuthenticatedHTTPResolver = authenticatedHTTPResolver
            defaultAuthenticatedHTTPResolver = nil
        } else {
            let resolver = ManagedAuthenticatedHTTPResolver()
            self.authenticatedHTTPResolver = resolver
            resolvedAuthenticatedHTTPResolver = resolver
            defaultAuthenticatedHTTPResolver = resolver
        }
        let resolvedRegistry = registry ?? Self.makeDefaultRegistry(
            runtime: resolvedRuntime,
            authenticatedHTTPResolver: resolvedAuthenticatedHTTPResolver,
            durableLocalStateStore: resolvedDurableLocalStateStore,
            siloCredentials: resolvedAccountStore as? any RotatingCredentialStoring
        )
        let resolvedProfilesModel = profilesModel ?? Self.makeDefaultProfilesModel()
        self.profilesModel = resolvedProfilesModel
        DroppedShowsModel.shared.bind(profiles: resolvedProfilesModel)
        self.accountsProviders = AccountsProvidersModel(
            accountStore: resolvedAccountStore,
            registry: resolvedRegistry,
            profilesModel: resolvedProfilesModel
        )
        self.mediaShare = MediaShareRuntimeFacet(
            runtime: resolvedRuntime,
            accountsProviders: self.accountsProviders
        )
        let tmdbKeyMediaShare = self.mediaShare
        self.tmdbUserKeyModel = TMDBUserKeyModel(
            store: TMDBUserKeyStore(secureStore: KeychainStore(service: "com.plozz.app.household")),
            validator: { token in await tmdbKeyMediaShare.validateTMDBUserKey(token) },
            onCredentialSuperseded: { token in await tmdbKeyMediaShare.invalidateTMDBCredential(forToken: token) }
        )
        LiveTVChannelLogoRuntime.configure()
        self.systemBridge = systemBridge ?? Self.makeDefaultSystemBridge()

        let syncAccounts = self.accountsProviders
        let syncProfiles = resolvedProfilesModel
        let syncStore = resolvedAccountStore
        self.syncSetup = SyncSetupService(
            deviceID: { syncStore.deviceID() },
            deviceName: {
                // Without the device-name entitlement tvOS may return only the
                // model. Never resolve the host name on the main thread; reverse
                // DNS can block launch.
                DeviceDisplayName.current(
                    fallback: UIDevice.current.name.isEmpty ? "Apple TV" : UIDevice.current.name
                )
            },
            isConfigured: { !syncAccounts.accounts.isEmpty },
            configProvider: {
                try .household(accounts: syncAccounts.accounts, profiles: syncProfiles)
            },
            secretsProvider: {
                var bundle = SyncSecretsBundle.portable(accounts: syncAccounts.accounts, store: syncStore)
                bundle.seerrProfiles = Self.currentSeerrProfiles()
                return bundle
            }
        )

        let ns = (profilesModel ?? self.profilesModel).activeNamespace
        let resolvedSeerService = seerService ?? Self.makeDefaultSeerService()
        self.profileSettings = ProfileSettingsModel(
            namespace: ns,
            allowsDiscovery: { !resolvedProfilesModel.activeProfile.isKids },
            isSeerrConfigured: { resolvedSeerService.isConfigured },
            subtitleBehaviorModel: subtitleBehaviorModel,
            subtitleStyleModel: subtitleStyleModel,
            spoilerModel: spoilerModel,
            playbackModel: playbackModel,
            themeModel: themeModel,
            themeMusicModel: themeMusicModel,
            diagnosticsModel: diagnosticsModel,
            musicPlayerModel: musicPlayerModel,
            homeLibraryVisibilityModel: homeLibraryVisibilityModel,
            uiDensityModel: uiDensityModel,
            cardStyleModel: cardStyleModel,
            watchStatusIndicatorModel: watchStatusIndicatorModel,
            navigationStyleModel: navigationStyleModel,
            transparencyModel: transparencyModel,
            nightShiftModel: nightShiftModel
        )
        TraktSharedRefreshBootstrap.install()
        let musicTracker = lastfmService ?? LastFmServiceFactory.make(namespace: ns)
        let trackers = TrackerServices(namespace: ns, music: true, trakt: traktService, simkl: simklService,
                                       wetrakr: wetrakrService, mdbList: mdbListService,
                                       anilist: anilistService, mal: malService, lastfm: musicTracker)
        self.trackers = trackers
        self.traktService = trackers.trakt
        self.simklService = trackers.simkl
        self.wetrakrService = trackers.wetrakr
        self.mdbListService = trackers.mdbList
        self.publicMetaDBService = trackers.publicMetaDB
        self.ratingsProvider = ratingsProvider ?? RatingsServiceFactory.make()
        self.seerService = resolvedSeerService
        // Check the active profile on each request so an unmapped restricted Kids profile
        // cannot fall back to Seerr admin privileges.
        self.seerService.refusesAdminRequests = { [weak resolvedProfilesModel] in
            guard let profiles = resolvedProfilesModel else { return false }
            return profiles.activeProfile.isKids && profiles.enforcesKidsRestrictions
        }
        self.seerService.configureProfiles(
            store: seerService == nil
                ? SeerAccountConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
                : InMemorySeerAccountConnectionStore(),
            profiles: resolvedProfilesModel.profilesForSync,
            current: { [resolvedProfilesModel] in resolvedProfilesModel.activeProfile }
        )
        self.anilistService = trackers.anilist
        self.malService = trackers.mal
        self.lastfmService = musicTracker

        // The Last.fm scrobbler survives profile changes; its token namespace changes in
        // place.
        let lastfmScrobbler = self.lastfmService.scrobbler
        self.audioController.scrobbleObserver = { track, event, position, duration in
            await lastfmScrobbler.handle(
                track: track, event: event, position: position, duration: duration
            )
        }

        accountsProviders.configureAuthenticatedArtwork()
        if let defaultAuthenticatedHTTPResolver { accountsProviders.configureAuthenticatedHTTP(defaultAuthenticatedHTTPResolver) }

        accountsProviders.activePlaybackSettings = { [weak self] in self?.profileSettings.playbackModel }
        accountsProviders.trackerLibraryIndex = identityIndex.identitySnapshotStore
        accountsProviders.tokenResolver = { [weak self] accountID in
            self?.plexHomeUsers.resolvedToken(for: accountID)
        }
        accountsProviders.credentialRevision = { [weak self] account in
            self?.plexHomeUsers.effectiveCredentialRevision(for: account) ?? account.credentialRevision
        }
        accountsProviders.cloudTokenResolver = { [weak self] account, revision in
            guard let self else { throw CancellationError() }
            return try await self.plexHomeUsers.resolveCloudToken(for: account, expectedRevision: revision)
        }
        accountsProviders.onLocalAccountAuthentication = { [weak self] accountID in
            self?.providerCredentialSync.didAuthenticateLocally(accountID: accountID)
            self?.plexHomeUsers.recoverViewerSelectionAfterSignIn(accountID: accountID)
        }
        accountsProviders.onAccountsInvalidated = { [weak self] in
            self?.mediaItemActionHandler.invalidateAccountCaches()
            self?.universalWatchlistProfileID = nil
            self?.universalWatchlistRetryScheduler = nil
            self?.universalWatchlistShouldResumeAuthentication = true
            if self?.isBootstrapping != true {
                Task { await self?.prepareUniversalWatchlist() }
            }
        }
        accountsProviders.onActiveAccountsChanged = { [weak self] resolved, accounts in
            self?.plexHomeUsers.activeAccountsDidChange()
            self?.mediaShare.setActiveShareAccounts(resolved, accounts: accounts)
        }
        mediaShareWorkScope.start()
    }

    private static func makeDefaultAccountStore() -> AccountPersisting {
        do {
            return try DefaultAccountStoreFactory.make()
        } catch {
            reportMediaSharePersistenceFailure(
                error,
                operation: "credential-infrastructure-init"
            )
            return DefaultAccountStoreFactory.makeCredentialOnlyFallback()
        }
    }

    @MainActor
    private static func seerrConnectionStore() -> HouseholdSeerConnectionStore {
        HouseholdSeerConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
    }

    /// The Seerr API key travels only through sealed pairing, never in CloudKit configuration.
    @MainActor
    static func currentSeerrSecret() -> SeerrSecret? {
        guard let connection = seerrConnectionStore().load() else { return nil }
        return SeerrSecret(baseURL: connection.baseURL.absoluteString, apiKey: connection.apiKey)
    }

    /// Preserve a local Seerr connection because its URL may be the only one reachable from
    /// this network.
    @MainActor
    static func installSeerrSecretIfAbsent(_ secret: SeerrSecret) {
        let store = seerrConnectionStore()
        guard store.load() == nil else { return }
        guard let url = URL(string: secret.baseURL) else { return }
        do {
            try store.save(SeerConnection(baseURL: url, apiKey: secret.apiKey))
            PlozzLog.auth.info("Sync setup: installed shared Seerr connection from pairing")
        } catch {
            PlozzLog.auth.error("Sync setup: Seerr install failed: \(error.localizedDescription)")
        }
    }

    @MainActor
    private static func makeDefaultSeerService() -> SeerService {
        #if canImport(Security)
        let store = HouseholdSeerConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
        return SeerServiceFactory.make(connectionStore: store)
        #else
        return SeerServiceFactory.make()
        #endif
    }

    /// Apple TV system users share the household profile set, but each keeps a separate active
    /// selection.
    private static func makeDefaultProfilesModel() -> ProfilesModel {
        #if canImport(Security)
        return ProfilesModel(store: ProfileStore(secureStore: KeychainStore(service: "com.plozz.app.household")))
        #else
        return ProfilesModel()
        #endif
    }

    private static func makeDefaultSystemBridge() -> SystemProfileBridging {
        #if canImport(TVServices)
        return TVSystemProfileBridge()
        #else
        return AppOwnedProfileBridge()
        #endif
    }

    private static func makeDefaultRegistry(
        runtime: any MediaShareRuntime,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        durableLocalStateStore: DurableLocalStateStore?,
        siloCredentials: (any RotatingCredentialStoring)?
    ) -> ProviderRegistry {
        let registry = ProviderRegistry()
        ManagedProviderRegistry.registerIPTV(
            into: registry, durableStore: durableLocalStateStore
        )
        registry.register(.silo) { context in
            guard let siloCredentials else { throw AppError.unauthorized }
            return try SiloProvider(context: context, credentials: siloCredentials)
        }
        registry.register(.jellyfin) { context in
            JellyfinProvider(
                session: context.session,
                accountID: context.accountID,
                credentialRevision: context.credentialRevision,
                localMediaContext: context.localMediaContext, trackerWatchHistory: context.trackerWatchHistory,
                durableStore: durableLocalStateStore,
                interactiveHTTP: URLSessionHTTPClient(session: .plozzInteractive),
                hybridEngineEnabled: HybridPlayback.enabled,
                catalogSchedule: SeriesScheduleResolver.catalogEpisodes
            )
        }
        ManagedProviderRegistry.registerEmby(
            into: registry, hybridEngineEnabled: HybridPlayback.enabled,
            authenticatedStreamProber: PlozzigenAuthenticatedHTTPStreamProber(resolver: authenticatedHTTPResolver)
        )
        registry.register(.plex) { context in
            PlexProvider(
                session: context.session,
                accountID: context.accountID,
                credentialRevision: context.credentialRevision,
                cloudTokenResolver: context.cloudTokenResolver,
                localMediaContext: context.localMediaContext,
                trackerWatchHistory: context.trackerWatchHistory,
                durableStore: durableLocalStateStore,
                interactiveHTTP: URLSessionHTTPClient(session: .plozzInteractive),
                hybridEngineEnabled: HybridPlayback.enabled,
                connectionRefresh: PlexProvider.connectionRefresh(for: context.session)
            )
        }
        runtime.registerProvider(
            into: registry,
            durableLocalStateStore: durableLocalStateStore
        )
        return registry
    }

    @concurrent
    private static func prepareAccounts(_ store: any AccountPersisting) async {
        recoverAccounts(store)
        guard !Task.isCancelled else { return }
        _ = store.loadAccounts()
    }

    private nonisolated static func recoverAccounts(_ store: any AccountPersisting) {
        do {
            try store.recoverCredentialMutations()
        } catch {
            PlozzLog.auth.error("Credential recovery failed; incomplete shares remain hidden")
        }
    }

    func bootstrapForLaunch() async {
        guard case .launching = state, !Task.isCancelled else { return }
        let namespace = profilesModel.activeNamespace
        await Self.prepareAccounts(accountsProviders.accountStore)
        guard case .launching = state, !Task.isCancelled,
              namespace == profilesModel.activeNamespace else { return }
        finishBootstrap(usePreparedSession: true)
    }

    public func bootstrap() {
        Self.recoverAccounts(accountsProviders.accountStore)
        finishBootstrap(usePreparedSession: false)
    }

    private func finishBootstrap(usePreparedSession: Bool) {
        if perfHitchProbeTask == nil {
            perfHitchProbeTask = BrowseDiagnostics.startMainThreadHitchProbe()
        }
        if perfMemorySamplerTask == nil {
            perfMemorySamplerTask = BrowseDiagnostics.startSampler(label: "app")
        }
        isBootstrapping = true
        accountsProviders.reloadAccounts(usePreparedSession: usePreparedSession)
        isBootstrapping = false
        deferredBootstrapTasks.forEach { $0.cancel() }
        deferredBootstrapTasks.removeAll()
        startupBackgroundWorkGate.armFallbackTimerIfNeeded()
        accountsProviders.applyLaunchExtraGuide(model: extraGuides) { [weak self] in
            self?.guidePreparation.start(accountID: $0, refresh: true)
        }
        deferredBootstrapTasks.append(Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            do { try await self.startupBackgroundWorkGate.waitForLaunchWindow() }
            catch is CancellationError { return }
            catch { PlozzLog.app.error("Server name refresh scheduling failed"); return }
            self.accountsProviders.refreshServerNames()
        })
        accountsProviders.refreshProfilePhotos()
        PlozzLog.boot("bootstrap accountsProviders.accounts=\(accountsProviders.accounts.count) activeIDs=\(accountsProviders.activeAccountIDs.count)")
        // Remembered selection grants picker focus, not permission to bypass the profile or
        // PIN gate.
        profileFlow.prepareLaunchPicker()
        if allowsStandalonePlayback,
           accountsProviders.accounts.isEmpty,
           !profilesModel.firstRunProfileSetupComplete {
            apply(.standalonePlaybackRequested(needsProfileSetup: true))
        } else {
            apply(.restored(accountsProviders.accounts))
        }
        if !profileFlow.isChoosingProfile {
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }

        SeerProfileAuthentication.configure(
            service: self.seerService, profiles: profilesModel,
            accounts: accountsProviders, plex: plexHomeUsers
        )
        deferredBootstrapTasks.append(Task(priority: .utility) { @MainActor [weak self, seerService] in
            guard let self else { return }
            do { try await self.startupBackgroundWorkGate.waitForLaunchWindow() }
            catch is CancellationError { return }
            catch { PlozzLog.app.error("Server status refresh scheduling failed"); return }
            await seerService.refreshStatus()
        })

        for tracker in historySyncReaders {
            accountsProviders.bindTrackerHistorySync(tracker, store: durableLocalStateStore)
        }
        accountsProviders.bindTrackerWatchHistory(historySyncReaders) { [weak self] in
            guard let self else { return false }
            return trackersAreScopedToActiveProfile && isActiveProfileAuthorized
        }
        self.traktService.onConnectionAvailable = { [weak self] in
            Task { await self?.resumeUniversalWatchlistAuthentication() }
        }
        self.wetrakrService.onConnectionChanged = { [weak self] in
            Task {
                guard let self, let destination = self.wetrakrService.watchlistDestination else { return }
                await self.trackerWatchlistConnectionChanged(destination: destination)
            }
        }
        self.mdbListService.trackingViewerScope = { [weak self] in self?.accountsProviders.watchMutationServerScope }
        self.mdbListService.permitsTracking = { [weak self] in
            guard let self else { return false }
            return self.trackersAreScopedToActiveProfile && self.isActiveProfileAuthorized
                && !self.profilesModel.activeProfile.isKids && self.profilesModel.activeNamespace == self.mdbListService.namespace
        }
        self.mdbListService.onConnectionChanged = { [weak self] in
            Task { await self?.trackerWatchlistRegistrationChanged() }
        }
        self.mdbListService.makeHistoryExport = { [weak self] in
            guard let self, let store = self.durableLocalStateStore else { throw TrackerHistorySyncError.unavailable }
            let source = self.accountsProviders.makeTrackerHistoryExportSource(
                reconciler: self.watchReconciler,
                isPlexIdentityResolved: { [weak self] in self?.plexHomeUsers.hasResolvedWatchMutationIdentity(forAccountID: $0) ?? false },
                isAuthorized: self.mdbListService.permitsTracking
            )
            return try self.mdbListService.makeHistoryExportSession(source: source, store: store)
        }
        self.mdbListService.resolveTrackingEpisode = { [weak self] series, season, episode in
            try await self?.publicMetaDBService.resolveEpisodeIdentity?(
                .init(tmdbID: series, mediaType: .tv, season: season, episode: episode)
            )
        }
        self.publicMetaDBService.resolveEpisodeIdentity = { [weak self] content in
            guard let self else { throw CancellationError() }
            let scope = self.accountsProviders.liveTVAuthorizationID
            let metadata = self.metadataProviderSettingsModel.settings
            return try await PublicMetaDBCatalogResolver.episodeIdentity(
                content, metadataSettings: metadata,
                isCurrent: { [weak self] in
                    guard let self else { return false }
                    return self.isActiveProfileAuthorized && !self.profilesModel.activeProfile.isKids
                        && self.accountsProviders.liveTVAuthorizationID == scope
                        && self.metadataProviderSettingsModel.settings == metadata
                }
            )
        }
        prepareMediaAliasLedger()
        startCloudSyncIfEnabled(deferForHome: HardwarePerformanceTier.resolve().isLegacy && isActiveProfileAuthorized)
    }

    public var mayRememberProfileSelection: Bool { systemBridge.mayRememberProfileSelection }

    public var lastServerStore: LastServerStoring { UserDefaultsLastServerStore() }

    public func setSeerrUserForProfile(profileID: String, user: SeerUser?) {
        guard let profile = profilesModel.profiles.first(where: { $0.id == profileID }) else { return }
        if let user {
            guard let userServer = user.serverIdentity,
                  let currentServer = seerService.serverIdentity,
                  userServer == currentServer else {
                PlozzLog.auth.error(
                    "Rejected Seerr profile mapping without matching server provenance"
                )
                return
            }
        }
        let updated = profile.settingSeerrUser(
            id: user?.id,
            name: user?.name,
            avatarURL: user?.avatarURL?.absoluteString,
            serverIdentity: user?.serverIdentity
        )
        profilesModel.update(updated)
    }


    // MARK: Events

    /// Standalone playback requires explicit device-wide consent and does not bypass profile or
    /// access checks.
    @discardableResult
    public func enterStandalonePlayback() -> Bool {
        guard Self.isStandalonePlaybackAvailable else { return false }
        switch state {
        case .onboarding(.selectingServer, _), .ready:
            break
        default:
            return false
        }
        guard appAdmission.enterStandalonePlayback(isAvailable: Self.isStandalonePlaybackAvailable) else {
            return false
        }
        pendingOnboardingProvider = nil
        apply(.standalonePlaybackRequested(
            needsProfileSetup: !profilesModel.firstRunProfileSetupComplete
        ))
        return true
    }

    public func handle(url: URL) {
        if ExternalPlaybackRuntime.shared.receive(url) { return }
        #if DEBUG
        if LiveTVDebugRemote.shared.handle(url: url) { return }
        #endif
        if screenshotDirector.handle(url: url) { return }
        if LiveTVLinkRouter.shared.handle(url: url) { return }
        if let link = MediaDeepLink.parse(url) {
            pendingPlay.enqueue(link, scope: mediaLinkScope)
            return
        }
        guard !MediaDeepLink.hasReservedRoute(url) else { return }
        if let reference = TopShelf.itemReference(from: url) {
            pendingPlay.enqueue(reference)
        }
    }

    func externalPlaybackContext() -> ExternalPlaybackContext {
        ExternalPlaybackContext(
            profileID: profilesModel.activeProfileID,
            authorizationID: accountsProviders.liveTVAuthorizationID,
            accounts: accountsProviders.resolvedActiveAccounts,
            isAuthorized: isActiveProfileAuthorized,
            resolver: authenticatedHTTPResolver,
            matroskaTitle: PlozzigenMatroskaTitle.read(from:)
        )
    }

    func finishExternalPlayback(_ result: ExternalPlaybackCompletion) async throws {
        guard isActiveProfileAuthorized else { throw CancellationError() }
        guard var mutation = WatchMutationFactory.playbackStop(
                item: result.item, position: result.position, watchedPercent: result.watchedPercent,
                primaryAccountID: result.item.sourceAccountID,
                additionalSources: identityIndex.identitySnapshotStore.current.sourceRefs(for: result.item),
                crossServerSync: profileSettings.playbackModel.settings.syncWatchAcrossServers,
                reportTraktProgress: true
              )?.bindingServerScope(accountsProviders.watchMutationServerScope) else { return }
        mutation.id = result.id
        mutation.capturedAt = result.reportedAt
        if mutation.played == true {
            if let edit = mdbListService.historyEdit(item: result.item, watched: true, at: result.reportedAt) {
                mutation.trackerEdits = [edit]
            }
        }
        let identity = externalPlaybackContext().identity
        guard try await result.enqueue(mutation, using: watchReconciler),
              externalPlaybackContext().identity == identity else { return }
        guard !result.trackerOnlyWatchHistory, !profileSettings.playbackModel.settings.trackerOnlyWatchHistory else { return }
        if let viewer = mutation.serverScope?.accounts.first(where: { $0.accountID == result.item.sourceAccountID }) {
            ContinueWatchingOrigin.record(result.item, viewer: viewer, namespace: profilesModel.activeNamespace, now: result.reportedAt)
        }
        publishOptimisticWatchState(
            itemID: result.item.id, mutation: mutation, watchedPercent: result.watchedPercent, item: result.item
        )
    }

    func permitsSourceSetup(generation: Int) -> Bool {
        profilesModel.selectionGeneration == generation && !profileFlow.isChoosingProfile
            && !profileFlow.isForegroundLocked && !profileFlow.activeProfileAwaitsUnlock
            && profileFlow.pendingLockedProfile == nil && profileFlow.pendingParentalSwitch == nil
            && !profileFlow.managementRequiresParentalPIN && plexHomeUsers.pendingPlexPINRequest == nil
    }

    public func selectServer(_ server: MediaServer) {
        pendingOnboardingProvider = server.provider
        apply(.serverSelected(server))
    }

    /// The session rejects server selection from ready. Enter account setup first; Plex
    /// resolves its server only after authentication.
    public func beginAddingUser(on server: MediaServer) {
        pendingAdditionalUser = (
            serverKey: server.identityKey,
            profileID: profilesModel.activeProfileID
        )
        addAccount(provider: server.provider)
        if server.provider.usesMediaBrowserAPI || server.provider == .silo || server.provider == .subsonic {
            apply(.serverSelected(server))
        }
    }

    @discardableResult
    public func didAuthenticate(_ session: UserSession, activateIPTVAccount: Bool = false) -> Bool {
        let isFirstRun: Bool
        let registration: AccountRegistration
        do {
            try accountsProviders.beginSourceAuthentication()
            isFirstRun = try accountsProviders.beginsFirstRun(adding: session.server.provider)
            registration = try accountsProviders.accountStore.registerAuthenticatedSession(session)
            if registration.account.server.provider != .iptv || registration.previousAccount == nil || activateIPTVAccount {
                try accountsProviders.connectAuthenticatedSource(registration.account)
                if registration.account.server.provider == .iptv { profileSettings.navigationStyleModel.showsLiveTV = true }
            }
        } catch {
            PlozzLog.auth.error("Unable to save authenticated account")
            apply(.authenticationFailed(.unknown("")))
            return false
        }
        finalizeAddedAccount(
            session: session,
            account: registration.account,
            previousAccount: registration.previousAccount,
            isFirstRun: isFirstRun
        )
        if registration.account.server.provider == .iptv,
           registration.previousAccount == nil || activateIPTVAccount {
            guidePreparation.start(accountID: registration.account.id)
        }
        return true
    }

    private func finalizeAddedAccount(
        session: UserSession,
        account: Account,
        previousAccount: Account?,
        isFirstRun: Bool
    ) {
        let completesAdditionalIdentity =
            (account.server.provider.usesMediaBrowserAPI || account.server.provider == .silo)
                && pendingAdditionalUser?.serverKey == account.server.identityKey
        // An identical re-add retains the stored revision. Retire sessions only against the
        // persisted change, not a newly minted candidate.
        if let previousAccount,
           let persisted = accountsProviders.accountStore.loadAccounts().first(where: { $0.id == account.id }),
           previousAccount.credentialRevision != persisted.credentialRevision {
            mediaShare.accountService.retireCredential(for: previousAccount)
        }
        clearRemovalTombstone(for: account.id)
        accountsProviders.didAuthenticateLocally(accountID: account.id)
        accountsProviders.reloadAccounts()
        if completesAdditionalIdentity { pendingAdditionalUser = nil }
        pendingOnboardingProvider = nil
        pendingIPTVPlaylist = nil
        pendingIPTVAccount = nil
        if completesAdditionalIdentity {
            pendingLibrarySelectionAccountIDs = []
            pendingPlexUserApplyToAccountIDs = []
            apply(.accountAuthenticated)
            return
        }
        pendingLibrarySelectionAccountIDs = [account.id]
        pendingPlexUserApplyToAccountIDs = session.server.provider == .plex ? [account.id] : []
        finishAuthentication(session: session, isFirstRun: isFirstRun)
    }

    @discardableResult
    public func didAuthenticatePlexMany(_ sessions: [UserSession]) -> Bool {
        guard let first = sessions.first, sessions.allSatisfy({ $0.server.provider == .plex }) else { return false }

        let isFirstRun: Bool
        var addedIDs: [String] = []
        do {
            try accountsProviders.beginSourceAuthentication()
            isFirstRun = try accountsProviders.beginsFirstRun(adding: .plex)
            for session in sessions {
                let registration = try accountsProviders.accountStore.registerAuthenticatedSession(session)
                clearRemovalTombstone(for: registration.account.id)
                accountsProviders.didAuthenticateLocally(accountID: registration.account.id)
                if let previousAccount = registration.previousAccount,
                   previousAccount.credentialRevision != registration.account.credentialRevision {
                    mediaShare.accountService.retireCredential(for: previousAccount)
                }
                if !addedIDs.contains(registration.account.id) {
                    addedIDs.append(registration.account.id)
                }
            }
        } catch {
            PlozzLog.auth.error("Unable to save authenticated Plex accounts")
            accountsProviders.reloadAccounts()
            apply(.authenticationFailed(.unknown("")))
            return false
        }
        accountsProviders.reloadAccounts()
        pendingOnboardingProvider = nil
        guard !addedIDs.isEmpty else {
            apply(.authenticationFailed(.unknown("")))
            return false
        }
        pendingLibrarySelectionAccountIDs = addedIDs
        pendingPlexUserApplyToAccountIDs = addedIDs
        finishAuthentication(session: first, isFirstRun: isFirstRun)
        return true
    }

    /// A profile adding its first source must choose its own Plex viewer even on a known
    /// server. Reauthentication keeps existing bindings.
    private func finishAuthentication(session: UserSession, isFirstRun: Bool) {
        let isFirstRun = isFirstRun && !isConnectingFirstProfileSource
        if session.server.provider == .mediaShare {
            beginLibrarySelection(
                isFirstRun: isFirstRun,
                seedName: session.userName,
                seedAvatar: session.avatarURL?.absoluteString,
                applyPlexIdentity: false,
                skipSelectionStep: true
            )
            return
        }
        if session.server.provider == .plex {
            preparePlexSource(
                accountIDs: pendingPlexUserApplyToAccountIDs,
                isFirstRun: isFirstRun, seedName: session.userName, seedAvatar: session.avatarURL?.absoluteString
            )
        } else {
            beginLibrarySelection(
                isFirstRun: isFirstRun,
                seedName: session.userName,
                seedAvatar: session.avatarURL?.absoluteString,
                applyPlexIdentity: false
            )
        }
    }

    private func preparePlexSource(
        accountIDs: [String], isFirstRun: Bool, seedName: String, seedAvatar: String?, restoring: Bool = false
    ) {
        let owner = isConnectingFirstProfileSource ? firstProfileSource : nil
        let visit = profileFlow.setupVisit
        let pageVisit = onboardingVisit
        let intent: PlexHomeUsersModel.OnboardingIntent = owner != nil ? .profileSetup
            : accountSetupOriginProfileID == profilesModel.activeProfileID ? .addSource : .restoreConnections
        let request = plexHomeUsers.beginOnboarding(accountIDs: accountIDs, intent: intent)
        Task { [weak self] in
            guard let self else { return }
            do {
                let route = try await plexHomeUsers.prepareOnboarding(
                    request, isFirstRun: isFirstRun, requiresHomeSelection: restoring
                )
                guard plexHomeUsers.ownsOnboardingRequest(request) else { throw CancellationError() }
                if let owner {
                    guard profileFlow.ownsSetup(for: owner.id, visit: visit),
                          permitsSourceSetup(generation: owner.generation) else { return }
                }
                switch route {
                case .restored:
                    if let owner { setupCheckpoints.clearStagedPlexAccounts(for: owner.id) }
                    pendingLibrarySelectionAccountIDs = []
                    pendingPlexUserApplyToAccountIDs = []
                    plexHomeUsers.ensurePlexIdentityForActiveProfile()
                    apply(.accountsChanged(accountsProviders.accounts))
                case .choose(let selection):
                    if let owner {
                        let refs: [String: String] = Dictionary(uniqueKeysWithValues: accountsProviders.accounts.compactMap { account in
                            selection.applyToAccountIDs.contains(account.id)
                                ? (account.id, account.credentialRevision.rawValue.uuidString) : nil
                        })
                        guard refs.count == selection.applyToAccountIDs.count,
                              (!restoring || refs == setupCheckpoints.stagedPlexAccounts(for: owner.id)),
                              !validatedPlexAccounts(refs, for: owner.id, visit: visit).isEmpty
                        else { throw AppError.unauthorized }
                        setupCheckpoints.stagePlexAccounts(refs, for: owner.id)
                    }
                    guard plexHomeUsers.presentPreparedUserSelection(selection) else { return }
                    pendingLibrarySelectionAccountIDs = selection.applyToAccountIDs
                    apply(.plexUserSelectionRequired)
                case .libraries(let ids):
                    pendingLibrarySelectionAccountIDs = ids
                    beginLibrarySelection(
                        isFirstRun: isFirstRun, seedName: seedName, seedAvatar: seedAvatar, applyPlexIdentity: false
                    )
                }
            } catch is CancellationError {
                if restoring, let owner, pageVisit == onboardingVisit, isChoosingSetupPlexIdentity,
                   profileFlow.ownsSetup(for: owner.id, visit: visit) {
                    apply(.authenticationFailed(.unauthorized))
                }
                return
            } catch {
                guard plexHomeUsers.ownsOnboardingRequest(request) else { return }
                apply(.authenticationFailed(error as? AppError ?? .serverUnreachable))
            }
        }
    }

    private func beginLibrarySelection(
        isFirstRun: Bool, seedName: String, seedAvatar: String?, applyPlexIdentity: Bool,
        skipSelectionStep: Bool = false, seedIdentity: Bool = true
    ) {
        if isFirstRun && seedIdentity {
            let owner = pendingLibrarySelectionAccountIDs.first.flatMap { id in
                accountsProviders.accounts.first { $0.id == id && $0.server.provider.suppliesProfilePhoto }
            }
            profilesModel.seedDefaultProfileIdentity(name: seedName, avatarImageURL: seedAvatar,
                                                     photoSource: owner.map { .init(accountID: $0.id) })
        }
        pendingOnboardingContinuation = PendingOnboardingContinuation(
            isFirstRun: isFirstRun,
            applyPlexIdentity: applyPlexIdentity
        )
        if isConnectingFirstProfileSource, let firstProfileSource {
            setupCheckpoints.clearStagedPlexAccounts(for: firstProfileSource.id)
            profileFlow.showSetupStep(.libraries, for: firstProfileSource.id)
        }
        if skipSelectionStep {
            confirmLibrarySelection()
        } else {
            apply(.librarySelectionRequired)
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }
    }

    public func confirmLibrarySelection() {
        guard plexHomeUsers.pendingPlexPINRequest == nil else { return }
        let profileSource = isConnectingFirstProfileSource ? firstProfileSource : nil
        if let profileSource {
            guard permitsSourceSetup(generation: profileSource.generation),
                  !pendingLibrarySelectionAccountIDs.isEmpty,
                  Set(pendingLibrarySelectionAccountIDs).isSubset(of: accountsProviders.activeAccountIDs(forProfile: profileSource.id))
            else { return }
        }
        let continuation = pendingOnboardingContinuation
        pendingOnboardingContinuation = nil
        pendingLibrarySelectionAccountIDs = []
        pendingPlexUserApplyToAccountIDs = []
        if let profileSource {
            apply(.accountAuthenticated)
            completeProfileLibrariesInsideSetup(for: profileSource.id)
        } else if continuation?.isFirstRun == true {
            apply(.accountAuthenticatedNeedsProfile)
        } else {
            apply(.accountAuthenticated)
            if continuation?.applyPlexIdentity == true {
                plexHomeUsers.ensurePlexIdentityForActiveProfile()
            }
        }
    }

    @discardableResult
    public func selectPlexUserDuringOnboarding(
        _ user: PlexHomeUser, addAllProfiles: Bool = false, profileChoices: [String: String] = [:]
    ) -> Bool {
        let stageOwner = isConnectingFirstProfileSource ? firstProfileSource?.id : nil
        guard let pending = plexHomeUsers.pendingPlexUserSelection else { return false }
        if let stageOwner {
            let refs = setupCheckpoints.stagedPlexAccounts(for: stageOwner)
            guard Set(validatedPlexAccounts(refs, for: stageOwner, visit: profileFlow.setupVisit).map(\.id))
                    == Set(pending.applyToAccountIDs) else { return false }
        }
        guard plexHomeUsers.selectOnboardingUser(user, addAllProfiles: addAllProfiles, profileChoices: profileChoices),
              let profileID = plexHomeUsers.importedOnboardingProfileID(for: user) else { return false }
        profileFlow.switchProfileForPlexOnboarding(to: profileID) { [weak self] in
            guard let self, plexHomeUsers.pendingPlexUserSelection?.id == pending.id,
                  plexHomeUsers.importedOnboardingProfileID(for: user) == profilesModel.activeProfileID else { return }
            if let stageOwner { setupCheckpoints.clearStagedPlexAccounts(for: stageOwner) }
            finishPlexUserOnboarding(user, pending: pending)
        }
        return true
    }

    public func importPlexHomeProfilesDuringOnboarding(profileChoices: [String: String] = [:]) -> PlexHomeProfileImportResult {
        plexHomeUsers.importOnboardingProfiles(profileChoices: profileChoices)
    }

    private func finishPlexUserOnboarding(
        _ user: PlexHomeUser, pending: PlexHomeUsersModel.PendingPlexUserSelection
    ) {
        plexHomeUsers.clearUserSelection()
        if !pending.isFirstRun, profilesModel.activeProfile.needsSetup, !isConnectingFirstProfileSource {
            pendingLibrarySelectionAccountIDs = []
            pendingPlexUserApplyToAccountIDs = []
            apply(.accountAuthenticated)
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
            profileFlow.resumeSetupIfNeeded()
            return
        }
        beginLibrarySelection(
            isFirstRun: pending.isFirstRun,
            seedName: user.name,
            seedAvatar: user.avatarURL?.absoluteString,
            applyPlexIdentity: !pending.isFirstRun,
            seedIdentity: false
        )
    }

    public func confirmFirstRunProfile() {
        profilesModel.markFirstRunProfileSetupComplete()
        identityIndex.warmIdentityIndex()
        apply(accountsProviders.accounts.isEmpty && allowsStandalonePlayback
            ? .standaloneProfileConfirmed
            : .profileConfirmed)
    }

    public func completeFirstRunSeerrSetup() {
        apply(.seerrSelected)
    }

    public func finishThemeSelection() {
        apply(.themeSelected)
    }

    public func finishNavigationSelection() {
        profileFlow.completeAppearanceSetup(for: profilesModel.activeProfileID)
        apply(.navigationSelected)
        plexHomeUsers.ensurePlexIdentityForActiveProfile()
        initialSetupRestoration.completeManualSetup(for: profilesModel.activeProfileID)
        continueManualICloudSetupIfReady()
    }

    /// Only the derived verifier reaches this layer. Changing a lock revokes prior unlocks;
    /// setting a new PIN proves knowledge of that PIN.
    public func setLock(_ lock: ProfileLock?, forProfile id: String) {
        guard var profile = profilesModel.profiles.first(where: { $0.id == id }) else { return }
        profile.replaceLock(with: lock)
        profilesModel.update(profile)
        profileFlow.forgetUnlock(for: id)
        if lock != nil { profileFlow.noteUnlocked(id) }
    }

    @discardableResult
    public func createProfileForSetup(_ draft: ProfileDraft, isKids: Bool) -> Profile {
        let profile = profileFlow.createProfileForSetup(draft, isKids: isKids)
        beginFirstProfileSourceIfNeeded(for: profile.id)
        return profile
    }

    func beginFirstProfileSourceIfNeeded(for id: String) {
        guard state == .ready, profileFlow.setupStep == .source,
              profileFlow.ownsSetup(for: id, visit: profileFlow.setupVisit),
              profilesModel.sourceMembershipsPrepared,
              !profilesModel.unconfirmedAccountSelectionProfileIDs.contains(id) else { return }
        if !profileFlow.canEditSetupSource {
            profileFlow.showSetupStep(.libraries, for: id)
            return
        }
        let visit = profileFlow.setupVisit
        let refs = setupCheckpoints.stagedPlexAccounts(for: id)
        if !refs.isEmpty {
            let accounts = validatedPlexAccounts(refs, for: id, visit: visit)
            if !accounts.isEmpty {
                if reviewingStagedPlexVisit != visit { resumeStagedPlex(accounts, for: id) }
                return
            }
            setupCheckpoints.clearStagedPlexAccounts(for: id)
        }
        guard accountsProviders.navigationAccounts.isEmpty,
              permitsSourceSetup(generation: profilesModel.selectionGeneration) else { return }
        firstProfileSource = (id, profilesModel.selectionGeneration)
        addAccount()
    }

    func stagedPlexSourceAccounts(for id: String, visit: UUID) -> [Account] {
        // Display metadata suffices for the receipt, not for authorization. Opening the
        // chooser and committing the viewer both require live credentials.
        guard reviewingStagedPlexVisit == visit, profileFlow.ownsSetup(for: id, visit: visit),
              profileFlow.canEditSetupSource else { return [] }
        let refs = setupCheckpoints.stagedPlexAccounts(for: id)
        let accounts = accountsProviders.accounts.filter {
            $0.server.provider == .plex && refs[$0.id] == $0.credentialRevision.rawValue.uuidString
        }
        return accounts.count == refs.count ? accounts : []
    }

    func isReviewingStagedPlexSource(visit: UUID) -> Bool { reviewingStagedPlexVisit == visit }

    private func validatedPlexAccounts(_ refs: [String: String], for id: String, visit: UUID) -> [Account] {
        guard !refs.isEmpty, profileFlow.ownsSetup(for: id, visit: visit), profileFlow.setupStep == .source,
              profileFlow.canEditSetupSource else { return [] }
        return plexHomeUsers.stagedSetupAccounts(matching: refs, for: id)
    }

    private func resumeStagedPlex(_ accounts: [Account], for id: String) {
        guard let first = accounts.first else { return }
        firstProfileSource = (id, profilesModel.selectionGeneration)
        addAccount()
        apply(.serverSelected(first.server))
        let ids = accounts.map(\.id)
        pendingLibrarySelectionAccountIDs = ids
        pendingPlexUserApplyToAccountIDs = ids
        preparePlexSource(accountIDs: ids, isFirstRun: false, seedName: first.userName,
                          seedAvatar: first.avatarURL?.absoluteString, restoring: true)
    }

    func addAnotherSetupSource(for id: String, visit: UUID) {
        guard state == .ready, profileFlow.ownsSetup(for: id, visit: visit), profileFlow.setupStep == .source,
              !accountsProviders.navigationAccounts.isEmpty || !setupCheckpoints.stagedPlexAccounts(for: id).isEmpty,
              permitsSourceSetup(generation: profilesModel.selectionGeneration) else { return }
        firstProfileSource = (id, profilesModel.selectionGeneration)
        addAccount()
    }

    func canSkipFirstProfileSource(generation: Int) -> Bool {
        allowsStandalonePlayback && isConnectingFirstProfileSource
            && accountsProviders.navigationAccounts.isEmpty
            && state == .onboarding(.selectingServer, canReturnToApp: true)
            && permitsSourceSetup(generation: generation)
    }

    func skipFirstProfileSource(generation: Int) {
        guard canSkipFirstProfileSource(generation: generation), let firstProfileSource else { return }
        leaveSetupAuthentication()
        setupCheckpoints.clearStagedPlexAccounts(for: firstProfileSource.id)
        completeProfileLibrariesInsideSetup(for: firstProfileSource.id)
    }

    func saveSetupDetails(_ draft: ProfileDraft, for id: String, visit: UUID) {
        guard draft.id == id, profileFlow.ownsSetup(for: id, visit: visit),
              profileFlow.setupStep == .details, state == .ready else { return }
        profileFlow.updateProfileCosmetics(draft)
        profileFlow.showSetupStep(profileFlow.canEditSetupSource ? .source : .libraries, for: id)
        if !setupCheckpoints.stagedPlexAccounts(for: id).isEmpty { reviewingStagedPlexVisit = profileFlow.setupVisit }
        beginFirstProfileSourceIfNeeded(for: id)
    }

    func advanceProfileSetup(for id: String, visit: UUID) {
        guard profileFlow.ownsSetup(for: id, visit: visit) else { return }
        if isConnectingFirstProfileSource, state == .onboarding(.selectLibraries, canReturnToApp: true) {
            confirmLibrarySelection()
            return
        }
        guard state == .ready else { return }
        switch profileFlow.setupStep {
        case .source:
            if !setupCheckpoints.stagedPlexAccounts(for: id).isEmpty {
                reviewingStagedPlexVisit = nil
                beginFirstProfileSourceIfNeeded(for: id)
                return
            }
            guard profileFlow.canEditSetupSource, !accountsProviders.navigationAccounts.isEmpty else { return }
            profileFlow.showSetupStep(.libraries, for: id)
        case .libraries:
            guard profilesModel.sourceMembershipsPrepared,
                  !profilesModel.unconfirmedAccountSelectionProfileIDs.contains(id) else { return }
            if profilesModel.activeProfile.needsSetup, profileFlow.canEditSetupSource,
               !allowsStandalonePlayback, profilesModel.storedActiveAccountIDs(for: id) == [] {
                profileFlow.showSetupStep(.source, for: id)
                beginFirstProfileSourceIfNeeded(for: id)
                return
            }
            completeProfileLibrariesInsideSetup(for: id)
        case .seerr: profileFlow.showSetupStep(.theme, for: id)
        case .theme: profileFlow.showSetupStep(.navigation, for: id)
        case .navigation: profileFlow.showSetupStep(.lockOffer, for: id)
        case .details, .lockOffer: break
        }
    }

    func backInProfileSetup(for id: String, visit: UUID) {
        guard profileFlow.ownsSetup(for: id, visit: visit) else { return }
        if case .failed = state, !isConnectingFirstProfileSource {
            leaveSetupAuthentication()
            return
        }
        if isConnectingFirstProfileSource {
            if isChoosingSetupPlexIdentity {
                returnToSetupSource(for: id)
                return
            }
            switch state {
            case .failed:
                returnToSetupSource(for: id)
                return
            case .onboarding(.selectingServer, _):
                if !setupCheckpoints.stagedPlexAccounts(for: id).isEmpty {
                    returnToSetupSource(for: id)
                    return
                }
                let returnsToConnectedSource = !accountsProviders.navigationAccounts.isEmpty
                leaveSetupAuthentication()
                if returnsToConnectedSource { return }
            case .onboarding(.selectLibraries, _):
                leaveSetupAuthentication()
            default: return
            }
        }
        guard state == .ready else { return }
        let previous: ProfileSetupCheckpoint
        switch profileFlow.setupStep {
        case .details: closeProfileSetup(for: id, visit: visit); return
        case .source: previous = .details
        case .libraries: previous = profileFlow.canEditSetupSource ? .source : .details
        case .seerr:
            previous = profileFlow.canEditSetupSource && accountsProviders.navigationAccounts.isEmpty ? .source : .libraries
        case .theme: previous = .seerr
        case .navigation: previous = .theme
        case .lockOffer: previous = .navigation
        }
        profileFlow.showSetupStep(previous, for: id)
        beginFirstProfileSourceIfNeeded(for: id)
    }

    private func returnToSetupSource(for id: String) {
        leaveSetupAuthentication()
        if !setupCheckpoints.stagedPlexAccounts(for: id).isEmpty {
            profileFlow.showSetupStep(.source, for: id)
            reviewingStagedPlexVisit = profileFlow.setupVisit
        }
        beginFirstProfileSourceIfNeeded(for: id)
    }

    func closeProfileSetup(for id: String, visit: UUID) {
        guard profileFlow.ownsSetup(for: id, visit: visit) else { return }
        leaveSetupAuthentication()
        profileFlow.pauseSetupAtProfilePicker(for: id, visit: visit)
    }

    private func leaveSetupAuthentication() {
        plexHomeUsers.clearUserSelection()
        pendingAdditionalUser = nil
        pendingOnboardingProvider = nil
        pendingIPTVPlaylist = nil
        pendingIPTVAccount = nil
        pendingLibrarySelectionAccountIDs = []
        pendingOnboardingContinuation = nil
        pendingPlexUserApplyToAccountIDs = []
        switch state {
        case .onboarding(_, canReturnToApp: true): apply(.cancelOnboardingToApp)
        case .failed(_, canReturnToApp: true): apply(.cancelOnboarding)
        default: break
        }
    }

    public func completeProfileSetup(for id: String) {
        profileFlow.completeSetup(for: id)
        if profilesModel.activeProfileID == id { identityIndex.warmIdentityIndex() }
    }

    public func completeProfileLibrariesInsideSetup(for id: String) {
        profileFlow.completeLibrariesInsideSetup(for: id)
        if profilesModel.activeProfileID == id { identityIndex.warmIdentityIndex() }
    }

    func finishProfileSetupFlow(for id: String, visit: UUID, lock: ProfileLock? = nil) {
        guard state == .ready, profileFlow.ownsSetup(for: id, visit: visit),
              profileFlow.setupStep == .lockOffer, !profilesModel.activeProfile.needsSetup else { return }
        if let lock, !profilesModel.activeProfile.isLocked { setLock(lock, forProfile: id) }
        profileFlow.finishSetupFlow(for: id, visit: visit)
        plexHomeUsers.ensurePlexIdentityForActiveProfile()
        initialSetupRestoration.completeManualSetup(for: id)
        continueManualICloudSetupIfReady()
    }

    public func completeProfileAppearanceSetup(for id: String) {
        profileFlow.completeAppearanceSetup(for: id)
    }

    public func setKidsProfile(_ isKids: Bool, forProfile id: String) {
        guard var profile = profilesModel.profiles.first(where: { $0.id == id }) else { return }
        profile.isKids = isKids
        profilesModel.update(profile)
    }

    public func finishNewProfileAppearanceSelection() {
        guard profileFlow.finishPickingAppearanceForNewProfile() else { return }
        plexHomeUsers.ensurePlexIdentityForActiveProfile()
    }

    public func didAuthenticatePlex(_ session: UserSession) {
        didAuthenticate(session)
    }

    public func didConfigureShare(
        host: String,
        port: Int?,
        share: String,
        username: String,
        password: String,
        displayName: String,
        subpath: String = "",
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        let service = MediaShareAccountConfigurationService(
            accountStore: accountsProviders.accountStore
        )
        let prepared: PreparedMediaShareAccount
        do {
            prepared = try service.prepareSMB(
                host: host,
                port: port,
                share: share,
                username: username,
                password: password,
                displayName: displayName,
                subpath: subpath,
                libraryConfiguration: libraryConfiguration
            )
        } catch {
            apply(.authenticationFailed(.unknown("Invalid share address")))
            return
        }
        let isFirstRun =
            accountsProviders.accounts.isEmpty
            && !profilesModel.firstRunProfileSetupComplete
        apply(.serverSelected(prepared.session.server))
        do {
            try accountsProviders.registerMediaShare(prepared, using: service)
        } catch {
            Self.reportMediaSharePersistenceFailure(
                error,
                operation: "media-share-save"
            )
            apply(.authenticationFailed(.unknown("Couldn’t save this SMB share")))
            return
        }
        finalizeAddedAccount(
            session: prepared.session,
            account: prepared.account,
            previousAccount: prepared.previousAccount,
            isFirstRun: isFirstRun
        )
    }

    /// SMB folds host, share and user, but preserve subpath case for Samba on case-sensitive
    /// filesystems. An empty user identifies the guest.
    static func mediaShareServerID(
        host: String,
        port: Int?,
        share: String,
        subpath: String = "",
        username: String
    ) -> String {
        MediaShareAccountConfigurationService.smbID(
            host: host,
            port: port,
            share: share,
            subpath: subpath,
            username: username
        )
    }

    public typealias WebDAVShareAuth = MediaShareWebDAVAuth

    /// WebDAV identities distinguish scheme, port, principal and exact path case. Only the DNS
    /// host is case-insensitive.
    static func webDAVShareID(
        scheme: String,
        host: String,
        port: Int?,
        path: String,
        principal: String
    ) -> String {
        MediaShareAccountConfigurationService.webDAVID(
            scheme: scheme,
            host: host,
            port: port,
            path: path,
            principal: principal
        )
    }

    /// Diagnostics must not include URLs, account IDs, usernames or credentials from the
    /// underlying error.
    static func mediaSharePersistenceDiagnostic(_ error: any Error) -> String {
        if let error = error as? AccountStoreError {
            return "AccountStoreError.\(error)"
        }
        if let error = error as? CredentialMutationJournalError {
            return "CredentialMutationJournalError.\(error)"
        }
        if let error = error as? MediaCredentialError {
            return "MediaCredentialError.\(error)"
        }
        if let error = error as? DurableLocalStateError {
            return "DurableLocalStateError.\(error)"
        }
        #if canImport(Security)
        if let error = error as? KeychainError {
            switch error {
            case .unexpectedStatus(let status):
                return "KeychainError.unexpectedStatus(\(status))"
            case .encodingFailed:
                return "KeychainError.encodingFailed"
            }
        }
        #endif
        return "Error.\(String(reflecting: type(of: error)))"
    }

    private static func reportMediaSharePersistenceFailure(
        _ error: any Error,
        operation: String
    ) {
        let diagnostic = mediaSharePersistenceDiagnostic(error)
        PlozzLog.auth.error(
            "Media-share persistence failed operation=\(operation) error=\(diagnostic)"
        )
        BrowseDiagnostics.emit(
            "mediaSharePersistenceFailed operation=\(operation) error=\(diagnostic)"
        )
    }

    /// A bearer token and TLS pin cannot share the legacy SMB token field. Keep the credential
    /// envelope in the vault, not the account record.
    public func didConfigureWebDAVShare(
        baseURL: URL,
        auth: WebDAVShareAuth,
        trustPin: SHA256Fingerprint? = nil,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        if trustPin != nil, baseURL.scheme?.lowercased() != "https" {
            apply(.authenticationFailed(.unknown("A certificate pin requires HTTPS")))
            return
        }
        let service = MediaShareAccountConfigurationService(
            accountStore: accountsProviders.accountStore
        )
        let prepared: PreparedMediaShareAccount
        do {
            prepared = try service.prepareWebDAV(
                baseURL: baseURL,
                auth: auth,
                trustPin: trustPin,
                displayName: displayName,
                libraryConfiguration: libraryConfiguration
            )
        } catch is MediaShareAccountConfigurationError {
            apply(.authenticationFailed(.unknown("Invalid WebDAV address")))
            return
        } catch {
            apply(.authenticationFailed(.unknown("Invalid WebDAV credentials")))
            return
        }
        let isFirstRun = accountsProviders.accounts.isEmpty && !profilesModel.firstRunProfileSetupComplete
        apply(.serverSelected(prepared.session.server))
        do {
            try accountsProviders.registerMediaShare(prepared, using: service)
        } catch {
            Self.reportMediaSharePersistenceFailure(error, operation: "webdav-save")
            apply(.authenticationFailed(.unknown("Couldn’t save this WebDAV share")))
            return
        }
        finalizeAddedAccount(
            session: prepared.session,
            account: prepared.account,
            previousAccount: prepared.previousAccount,
            isFirstRun: isFirstRun
        )
    }

    // MARK: - NFS / SFTP / FTP media shares (unified onboarding)

    static func defaultShareName(
        path: String,
        host: String,
        transport: MediaShareTransportKind
    ) -> String {
        MediaShareAccountConfigurationService.defaultShareName(
            path: path,
            host: host,
            transport: transport
        )
    }

    static func mediaShareFilesystemID(
        scheme: String,
        host: String,
        port: Int?,
        path: String,
        principal: String
    ) -> String {
        MediaShareAccountConfigurationService.filesystemID(
            scheme: scheme,
            host: host,
            port: port,
            path: path,
            principal: principal
        )
    }

    public func didConfigureNFSShare(
        host: String,
        port: Int?,
        exportPath: String,
        subpath: String = "",
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        let service = MediaShareAccountConfigurationService(
            accountStore: accountsProviders.accountStore
        )
        let prepared: PreparedMediaShareAccount
        do {
            prepared = try service.prepareNFS(
                host: host,
                port: port,
                exportPath: exportPath,
                subpath: subpath,
                displayName: displayName,
                libraryConfiguration: libraryConfiguration
            )
        } catch {
            apply(.authenticationFailed(.unknown("Invalid NFS address")))
            return
        }
        let isFirstRun =
            accountsProviders.accounts.isEmpty
            && !profilesModel.firstRunProfileSetupComplete
        apply(.serverSelected(prepared.session.server))
        do {
            try accountsProviders.registerMediaShare(prepared, using: service)
        } catch {
            Self.reportMediaSharePersistenceFailure(
                error,
                operation: "media-share-save"
            )
            apply(.authenticationFailed(.unknown("Couldn’t save this NFS share")))
            return
        }
        finalizeAddedAccount(
            session: prepared.session,
            account: prepared.account,
            previousAccount: prepared.previousAccount,
            isFirstRun: isFirstRun
        )
    }

    /// SFTP password authentication still requires the host-key pin captured during setup.
    public func didConfigureSFTPShare(
        host: String,
        port: Int?,
        path: String,
        username: String,
        password: String,
        hostKeyPin: SHA256Fingerprint,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        let service = MediaShareAccountConfigurationService(
            accountStore: accountsProviders.accountStore
        )
        let prepared: PreparedMediaShareAccount
        do {
            prepared = try service.prepareSFTP(
                host: host,
                port: port,
                path: path,
                username: username,
                password: password,
                hostKeyPin: hostKeyPin,
                displayName: displayName,
                libraryConfiguration: libraryConfiguration
            )
        } catch {
            apply(.authenticationFailed(.unknown("Invalid SFTP address or credentials")))
            return
        }
        let isFirstRun =
            accountsProviders.accounts.isEmpty
            && !profilesModel.firstRunProfileSetupComplete
        apply(.serverSelected(prepared.session.server))
        do {
            try accountsProviders.registerMediaShare(prepared, using: service)
        } catch {
            Self.reportMediaSharePersistenceFailure(
                error,
                operation: "media-share-save"
            )
            apply(.authenticationFailed(.unknown("Couldn’t save this SFTP share")))
            return
        }
        finalizeAddedAccount(
            session: prepared.session,
            account: prepared.account,
            previousAccount: prepared.previousAccount,
            isFirstRun: isFirstRun
        )
    }

    /// Only implicit TLS on ftps supports a pin here; ftp denotes plaintext.
    public func didConfigureFTPShare(
        baseURL: URL,
        auth: MediaShareFTPAuth,
        trustPin: SHA256Fingerprint? = nil,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        let service = MediaShareAccountConfigurationService(
            accountStore: accountsProviders.accountStore
        )
        let prepared: PreparedMediaShareAccount
        do {
            prepared = try service.prepareFTP(
                baseURL: baseURL,
                auth: auth,
                trustPin: trustPin,
                displayName: displayName,
                libraryConfiguration: libraryConfiguration
            )
        } catch {
            apply(.authenticationFailed(.unknown("Invalid FTP address or credentials")))
            return
        }
        let isFirstRun =
            accountsProviders.accounts.isEmpty
            && !profilesModel.firstRunProfileSetupComplete
        apply(.serverSelected(prepared.session.server))
        do {
            try accountsProviders.registerMediaShare(prepared, using: service)
        } catch {
            Self.reportMediaSharePersistenceFailure(
                error,
                operation: "media-share-save"
            )
            apply(.authenticationFailed(.unknown("Couldn’t save this FTP share")))
            return
        }
        finalizeAddedAccount(
            session: prepared.session,
            account: prepared.account,
            previousAccount: prepared.previousAccount,
            isFirstRun: isFirstRun
        )
    }

    public func addAccount(
        provider: ProviderKind? = nil, playlist: LiveTVPlaylistSource? = nil, iptvAccount: Account? = nil
    ) {
        if let iptvAccount, !accountsProviders.navigationAccounts.contains(iptvAccount) { return }
        plexHomeUsers.clearUserSelection()
        if case .ready = state { accountSetupOriginProfileID = profilesModel.activeProfileID }
        pendingOnboardingProvider = provider
        pendingIPTVPlaylist = playlist
        pendingIPTVAccount = iptvAccount
        apply(.addAccountRequested)
    }

    public func cancelAuthentication() {
        if isConnectingFirstProfileSource, let firstProfileSource,
           state == .onboarding(.selectingServer, canReturnToApp: true) {
            backInProfileSetup(for: firstProfileSource.id, visit: profileFlow.setupVisit)
            return
        }
        plexHomeUsers.clearUserSelection()
        pendingIPTVPlaylist = nil
        pendingIPTVAccount = nil
        if pendingAdditionalUser != nil {
            pendingAdditionalUser = nil
            pendingOnboardingProvider = nil
            pendingLibrarySelectionAccountIDs = []
            pendingOnboardingContinuation = nil
            pendingPlexUserApplyToAccountIDs = []
            apply(.cancelOnboardingToApp)
            return
        }
        let wasAuthenticating: Bool
        if case .onboarding(.authenticating, _) = state {
            wasAuthenticating = true
        } else {
            wasAuthenticating = false
        }
        apply(.cancelOnboarding)
        if case .ready = state {
            pendingAdditionalUser = nil
        }
        if !wasAuthenticating {
            pendingOnboardingProvider = nil
        }
        pendingLibrarySelectionAccountIDs = []
        pendingOnboardingContinuation = nil
        pendingPlexUserApplyToAccountIDs = []
    }

    public func removeAccount(id: String) {
        let removedAccount = accountsProviders.accounts.first { $0.id == id }
        let shareAccountKey = mediaShare.accountService.mediaShareAccountKey(for: removedAccount)
        plexHomeUsers.preserveLegacyOrigins(beforeRemoving: [id])
        do {
            try accountsProviders.accountStore.remove(id: id)
        } catch {
            PlozzLog.auth.error("Account removal failed; account remains signed in")
        }
        accountsProviders.reloadAccounts()
        guard !accountsProviders.accounts.contains(where: { $0.id == id }) else {
            apply(.accountsChanged(accountsProviders.accounts))
            return
        }
        var pending = PendingSyncedServersStore()
        pending.ignore(id)
        if let removedAccount {
            mediaShare.accountService.retireCredential(for: removedAccount)
        }
        if let shareAccountKey {
            mediaShare.scanStatus.removeShare(shareID: shareAccountKey)
            mediaShare.accountService.invalidate(shareAccountKey: shareAccountKey)
        }
        plexHomeUsers.forgetAccount(id)
        // An unanswered identity question persists and blocks watchlist imports. Removing
        // its account leaves nobody able to answer it.
        if profilesModel.withdrawIdentityQuestions(forAccount: id) {
            universalWatchlistRetryScheduler = nil
            Task { await prepareUniversalWatchlist() }
        }
        apply(.accountsChanged(accountsProviders.accounts))
    }

    public func signOut() {
        if let account = accountsProviders.primaryActiveAccount {
            removeAccount(id: account.id)
        }
    }

    public func signOutAll() {
        let removedAccounts = accountsProviders.accounts
        let shareAccountKeys = mediaShare.accountService.mediaShareAccountKeys(in: removedAccounts)
        plexHomeUsers.preserveLegacyOrigins(beforeRemoving: Set(removedAccounts.map(\.id)))
        do {
            try accountsProviders.accountStore.clearAll()
        } catch {
            PlozzLog.auth.error("Sign out all was incomplete; retained accounts remain signed in")
        }
        accountsProviders.reloadAccounts()
        let retainedAccountIDs = Set(accountsProviders.accounts.map(\.id))
        let confirmedRemovedAccounts = removedAccounts.filter {
            !retainedAccountIDs.contains($0.id)
        }
        let confirmedShareAccountKeys = shareAccountKeys.filter {
            !retainedAccountIDs.contains($0)
        }
        confirmedRemovedAccounts.forEach(mediaShare.accountService.retireCredential)
        confirmedShareAccountKeys.forEach {
            mediaShare.scanStatus.removeShare(shareID: $0)
        }
        for accountKey in confirmedShareAccountKeys {
            mediaShare.accountService.invalidate(shareAccountKey: accountKey)
        }
        var releasedIdentityGate = false
        for account in confirmedRemovedAccounts {
            plexHomeUsers.forgetAccount(account.id)
            releasedIdentityGate = profilesModel
                .withdrawIdentityQuestions(forAccount: account.id) || releasedIdentityGate
        }
        if releasedIdentityGate {
            universalWatchlistRetryScheduler = nil
            Task { await prepareUniversalWatchlist() }
        }
        apply(.accountsChanged(accountsProviders.accounts))
    }

    @ObservationIgnored
    var eraseLiveTVLastSeen: ([String]) throws -> Void = { profileIDs in
        try LiveTVLastSeenStore.erase(
            profileIDs: profileIDs, secureStore: LiveTVSourceStorage.catalogSecrets()
        )
    }

    @discardableResult
    public func resetToFirstRunForDebugging(afterSyncErasure: Bool = false) -> Bool {
        let removedAccounts = accountsProviders.accounts
        let shareAccountKeys = mediaShare.accountService.mediaShareAccountKeys(in: removedAccounts)
        do {
            try accountsProviders.accountStore.clearAll()
        } catch {
            PlozzLog.auth.error("First-run reset could not remove every account")
        }
        accountsProviders.reloadAccounts()
        let retainedAccountIDs = Set(accountsProviders.accounts.map(\.id))
        let confirmedRemovedAccounts = removedAccounts.filter {
            !retainedAccountIDs.contains($0.id)
        }
        let confirmedShareAccountKeys = shareAccountKeys.filter {
            !retainedAccountIDs.contains($0)
        }
        confirmedRemovedAccounts.forEach(mediaShare.accountService.retireCredential)
        confirmedShareAccountKeys.forEach {
            mediaShare.scanStatus.removeShare(shareID: $0)
        }
        for accountKey in confirmedShareAccountKeys {
            mediaShare.accountService.invalidate(shareAccountKey: accountKey)
        }
        guard accountsProviders.accounts.isEmpty else {
            apply(.accountsChanged(accountsProviders.accounts))
            return false
        }
        let resetProfileIDs = profilesModel.profiles.map(\.id)
        do {
            try eraseLiveTVLastSeen(resetProfileIDs)
        } catch {
            PlozzLog.app.error("First-run reset could not erase Live TV last-seen rows")
            return false
        }
        plexHomeUsers.resetAllForDebug()
        do {
            if afterSyncErasure { try profilesModel.resetToPristineDefaultAfterSyncErasure() }
            else { profilesModel.resetToPristineDefaultForDebugging() }
        } catch {
            PlozzLog.sync.error("First-run reset could not remove every profile")
            return false
        }
        profileFlow.clearSetupAfterReset(for: resetProfileIDs)
        resetLiveTVPortableSync()
        appAdmission.resetForDebugging()
        var recents = lastServerStore
        recents.recentServers = []
        pendingLibrarySelectionAccountIDs = []
        pendingOnboardingContinuation = nil
        pendingPlexUserApplyToAccountIDs = []
        profileFlow.dismissPicker()
        rebuildSettingsModels()
        apply(.accountsChanged(accountsProviders.accounts))
        return true
    }

    public func retry() {
        let profileID = isConnectingFirstProfileSource ? firstProfileSource?.id : nil
        apply(.retry)
        if let profileID { beginFirstProfileSourceIfNeeded(for: profileID) }
    }

    // MARK: Internals

    func rebuildSettingsModels() {
        seerService.synchronizeProfile()
        HandoffDiagnostics.emit(
            "profile REBUILD active=" + profilesModel.activeProfileID
                + " ns=" + (profilesModel.activeNamespace ?? "ROOT")
        )
        profileSettings.rebuild(namespace: profilesModel.activeNamespace)
    }

    /// Await every tracker switch before importing or a suspended tracker can supply the
    /// previous profile's list. A scoped nil namespace denotes the default profile.
    private let trackerScope = TrackerViewerScope()

    @ObservationIgnored private var indexScopeKey: String?

    public var trackersAreScopedToActiveProfile: Bool {
        guard let scoped = trackerScope.namespace else { return false }
        return scoped == profilesModel.activeNamespace
            && trackerScope.identityGeneration == plexHomeUsers.plexIdentityGeneration
    }

    public func ensureTrackersScopedToActiveProfile() async {
        guard !trackersAreScopedToActiveProfile else { return }
        await updateTraktForActiveProfile()
    }

    private func updateTraktForActiveProfile() async {
        let ns = profilesModel.activeNamespace
        trackerProfileGeneration &+= 1
        let generation = trackerProfileGeneration
        let identityGeneration = plexHomeUsers.plexIdentityGeneration
        let changedViewer = !trackersAreScopedToActiveProfile
        if changedViewer {
            trackerScope.namespace = nil
            accountsProviders.trackerWatchHistory.requestRefresh()
        }
        // Changing Plex Home users changes the viewer without changing profiles. Reset only
        // on viewer changes or repeated preparation cancels the running library scan.
        let indexScope = "\(ns ?? "")#\(plexHomeUsers.plexIdentityGeneration)"
        let viewerChanged = indexScopeKey != indexScope
        let firstScope = indexScopeKey == nil
        if viewerChanged {
            indexScopeKey = indexScope
            // Reset leaves the index empty. Explicitly warm it again because a Plex
            // viewer switch need not change the account set.
            identityIndex.reset()
        }
        guard await trackers.selectProfile(
            namespace: ns, isCurrent: { generation == trackerProfileGeneration },
            afterVideoAccounts: { await seerService.setActiveProfile(namespace: ns) }
        ) else { return }
        trackerScope.namespace = .some(ns)
        trackerScope.identityGeneration = identityGeneration
        if changedViewer { accountsProviders.trackerWatchHistory.requestRefresh() }
        Task { await self.synchronizeTrackerHistoryOnForeground() }
        if viewerChanged {
            if firstScope && HardwarePerformanceTier.resolve().isLegacy {
                deferredBootstrapTasks.append(Task(priority: .utility) { @MainActor [weak self, startupBackgroundWorkGate] in
                    do { try await startupBackgroundWorkGate.waitForLaunchWindow() }
                    catch is CancellationError { return }
                    catch { PlozzLog.app.error("Library index scheduling failed"); return }
                    guard let self, indexScopeKey == indexScope, trackersAreScopedToActiveProfile,
                          isActiveProfileAuthorized else { return }
                    identityIndex.warmIdentityIndex()
                })
            } else {
                identityIndex.warmIdentityIndex(force: true)
            }
        }
    }

    private func refreshForPlexIdentityChange() {
        accountsProviders.reloadAccounts()
        Task { [weak self] in
            await self?.ensureTrackersScopedToActiveProfile()
            await self?.prepareUniversalWatchlist()
        }
    }

    private func apply(_ event: SessionEvent) {
        machine.apply(event, allowsStandalonePlayback: allowsStandalonePlayback)
        if state != machine.state { onboardingVisit = UUID() }
        state = machine.state
        switch state {
        case .onboarding(_, canReturnToApp: true), .failed(_, canReturnToApp: true): break
        default:
            accountSetupOriginProfileID = nil
            firstProfileSource = nil
        }
    }

    public func retryUnconfirmedCredentials() {
        guard accountsProviders.retryUnconfirmedCredentials() else { return }
        apply(.accountsChanged(accountsProviders.accounts))
    }
}
