import Foundation
import CryptoKit
import Observation
import AppRuntime
import CoreModels
import CoreNetworking
import CoreSecureStore
import CoreUI
import FeatureAuth
import FeatureDiscovery
import FeatureDiscoveryCore
import FeatureMusic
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

/// The app's composition root and single source of truth for session state.
///
/// Owns the **multi-account** model: it persists a list of `Account`s through
/// `AccountStore` (token per account in the Keychain), drives the
/// `SessionStateMachine`, and resolves the right `MediaProvider` per account via
/// a `ProviderRegistry`. `RootView` observes `state` and renders exactly one
/// screen per case.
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

    /// Browsing locks suspend credentials, but don't select another shelf owner.
    var topShelfDisplayOwner: Data? {
        let selected = accountsProviders.activeAccountIDs
        let accounts = accountsProviders.navigationAccounts.sorted { $0.id < $1.id }
        guard accountsProviders.hasResolvedAccounts, !accountsProviders.activeProfileAwaitsIdentity,
              !selected.isEmpty, Set(accounts.map(\.id)) == selected else { return nil }
        return Self.shelfOwner(profile: profilesModel.activeProfile, accounts: accounts,
                               trackerScope: accountsProviders.trackerWatchHistory.exportScope)
    }

    /// Retire caches for deleted profiles, changed server identities and removed
    /// credentials. An unresolved roster isn't evidence that a viewer was deleted.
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
        // Observe the signal even when the effective Plex tokens (not observable)
        // are still pending, so their eventual resolution reopens publication.
        let generation = plexHomeUsers.plexIdentityGeneration
        let resolved = accountsProviders.resolvedActiveAccounts.map(\.account)
        // Home can temporarily render a partial account set while a credential is
        // unavailable. Do not export cached titles or fall back to a household account.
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

    /// Call only after a user-requested playlist/free-channel setup succeeds.
    /// Records admission and reveals Live TV without changing the current destination.
    @discardableResult
    public func recordSuccessfulIPTVSetup() -> Bool {
        let accepted = appAdmission.recordStandaloneChoice(isAvailable: Self.isStandalonePlaybackAvailable)
        if accepted { profileSettings.navigationStyleModel.showsLiveTV = true }
        return accepted
    }

    /// Provider chosen for the add-account flow currently in progress, so that
    /// cancelling Quick Connect returns to *that* provider's server picker
    /// rather than the provider chooser. `nil` starts the flow at the chooser.
    public private(set) var pendingOnboardingProvider: ProviderKind?
    @ObservationIgnored public private(set) var pendingIPTVPlaylist: LiveTVPlaylistSource?
    @ObservationIgnored public private(set) var pendingIPTVAccount: Account?
    /// Additional server identity being added from a profile's "Watching as"
    /// page. Carries enough context to select the new account after persistence.
    private var pendingAdditionalUser: (serverKey: String, profileID: String)?

    /// A Top Shelf deep link (`plozz://item/<id>`) waiting to be opened.
    ///
    /// Deliberately a **separate observable object handed down by reference**
    /// rather than a property here threaded down as a `Binding`. A view that
    /// stores such a binding is invalidated whenever its source publishes: on
    /// device that re-ran `HomeTab.body` 1,619 times in 50 seconds while the
    /// value never left `nil`, rebuilding the navigation stack and every pushed
    /// detail page each time, until the watchdog killed the app. A `let`
    /// reference is stable, so only the one leaf view that actually reads
    /// ``PendingPlayRequest/itemID`` takes the invalidation.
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

    /// Drives the app to a named screen for an automated capture run. Held by
    /// reference for the same reason as ``pendingPlay``: only the leaf that
    /// reads it should be invalidated when it changes. Inert outside DEBUG.
    public let screenshotDirector = ScreenshotDirector()

    /// Per-profile settings facet. Owns the settings sub-models rebuilt when the
    /// active profile changes so switching profiles swaps the active
    /// theme/spoiler/caption/diagnostics state cleanly. Views depend on this
    /// narrow collaborator (`appState.profileSettings.themeModel`) rather than
    /// widening `AppState`'s observable surface. When the caller injects models
    /// (tests), they're used as-is and not rebuilt.
    public let profileSettings: ProfileSettingsModel

    /// Opt-in, off-by-default consent for sending anonymised crash reports.
    /// Deliberately **app-wide** (created once, never rebuilt per profile) and
    /// stored under an un-namespaced key — crash reporting is a device/app-level
    /// choice, not a per-profile persona. See `CrashReportingSettings`.
    public let crashReportingModel = CrashReportingSettingsModel()

    /// Household-wide (Step 6) user override of the metadata provider roles/order.
    /// App-wide like the enrichment pipeline itself (a share and its scan are
    /// household-global), so created once and stored under an un-namespaced key.
    public let metadataProviderSettingsModel = MetadataProviderSettingsModel()

    /// Household-wide (Step 6) metadata/artwork cache byte budgets. Device-level,
    /// created once.
    public let cacheBudgetSettingsModel = CacheBudgetSettingsModel()

    /// Household-wide (Step 9) optional user-supplied TMDB API key (bring-your-own-key).
    /// Created once and stored in the household Keychain; drives the Settings opt-in,
    /// verify, and remove flow. App-wide like the provider settings it rides on.
    public let tmdbUserKeyModel: TMDBUserKeyModel

    /// The household's profiles + active selection. Owned at the app level and
    /// layered on top of the multi-account core.
    public let profilesModel: ProfilesModel
    @ObservationIgnored
    public private(set) lazy var familyGuidance = FamilyGuidanceService(
        accounts: accountsProviders, profiles: profilesModel, plexHome: plexHomeUsers
    )
    /// Generic durable title identity for Plozz-owned profile state.
    public let mediaAliasLedger: MediaAliasLedgerModel
    public let transientStatusPresenter = TransientStatusPresenter()
    /// Profile-scoped, local-first universal Watchlist source of truth.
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

    /// The app-scoped audio playback engine. Created **once** and shared across
    /// profile switches so there's only ever a single `AVQueuePlayer` — otherwise
    /// switching profiles (which rebuilds the tab subtree) would spin up a second
    /// controller and leave the previous profile's track audibly playing. Stopped
    /// on profile switch so a new profile starts silent.
    public let audioController = AudioPlaybackController()

    /// Accounts just added in the current add flow whose libraries the
    /// "choose your libraries" step should offer. `RootView` renders that step
    /// from this; empty when none is pending.
    public private(set) var pendingLibrarySelectionAccountIDs: [String] = []

    /// How to continue onboarding once the library step is confirmed. Carries the
    /// first-run decision (profile-setup detour vs. straight to the app) and
    /// whether a freshly-picked Plex identity still needs applying afterward.
    private struct PendingOnboardingContinuation {
        var isFirstRun: Bool
        var applyPlexIdentity: Bool
    }
    private var pendingOnboardingContinuation: PendingOnboardingContinuation?

    /// When a multi-server Plex sign-in needs a Home-user pick, the chosen
    /// binding is applied to every one of these newly-added Plex accounts (they
    /// share the same Home users). Empty for single-account / Jellyfin adds.
    private var pendingPlexUserApplyToAccountIDs: [String] = []

    /// Provider-agnostic external-ratings enrichment (IMDb/RT/Metacritic via
    /// OMDb when a key is configured; otherwise a no-op). Injected into item
    /// detail so ratings are fetched async without blocking the screen.
    public let ratingsProvider: any ExternalRatingsProviding

    /// Trakt sync: owns the connection lifecycle for Settings and exposes the
    /// scrobbler the player uses to sync watches to the user's Trakt history.
    /// A no-op when no Trakt client credentials are configured.
    public let traktService: TraktService

    /// Simkl sync: device-code OAuth + history scrobble. Mirrors Trakt's pattern.
    public let simklService: SimklService
    public let wetrakrService: WetrakrService
    public let mdbListService: MDBListService
    public let publicMetaDBService: PublicMetaDBService

    /// Seerr (Overseerr / Jellyseerr) discovery: backs the Home hero's featured
    /// seam (`trending`) and the Settings connect flow. Inert until the user
    /// saves a server URL + API key.
    public let seerService: SeerService

    /// AniList sync: token-entry OAuth + GraphQL list update (anime only).
    public let anilistService: AniListService

    /// MyAnimeList sync: device-code OAuth + list update (anime only).
    public let malService: MALService

    /// Last.fm music scrobbling: on-device desktop-auth poll + track.scrobble.
    /// User-scoped (not tied to a media provider); its scrobbler is fanned into
    /// the audio controller so listening in Plozz shows up on the user's Last.fm.
    public let lastfmService: LastFmService

    /// The handler behind every card's press-and-hold context menu. Lazily
    /// created so it can capture `self`; resolves the owning provider per item
    /// and performs watched-state (and future) actions against the server.
    @ObservationIgnored
    public private(set) lazy var mediaItemActionHandler: any MediaItemActionHandling =
        MediaItemActionCoordinator(
            providerResolver: { [unowned self] accountID in
                accountID.flatMap { self.accountsProviders.provider(forAccountID: $0) }
                    ?? self.accountsProviders.primaryProvider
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
            trackerHistoryEdit: { [unowned self] in self.mdbListService.historyEdit(item: $0, watched: $1, at: $2) },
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
            }
        )

    /// Durable cross-server watch-state outbox + reconciler. Persists each watch
    /// mutation's intent to disk before the network call and drains it on launch /
    /// foreground / reachability so a watch made while a server was asleep (or the
    /// app offline) still converges every server + Trakt. One reconciler is retained
    /// per profile so a returning profile never creates a competing writer.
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

    /// Per-profile offline-download registries (durable, non-evictable), created
    /// lazily and kept per profile so switching profiles never crosses catalogs —
    /// the same isolation discipline as `watchReconcilers`.
    @ObservationIgnored
    private var offlineDownloadRegistries: [String: DownloadedMediaRegistry] = [:]
    @ObservationIgnored
    private let downloadStorageLocator: any DownloadStorageLocating =
        PlatformDownloadStorageLocator()

    /// The offline-playback resolver for the active profile, injected into the
    /// player so a completed download plays from disk. `nil` when durable state is
    /// unavailable (the player then behaves exactly as if offline never existed).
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

    /// Builds the reconciler with profile-scoped durable state and an applier that
    /// resolves providers / tracker scrobblers live on the main actor.
    private func makeWatchReconciler(
        profileID: String
    ) -> WatchStateReconciler {
        let profile = profilesModel.profiles.first { $0.id == profileID }
            ?? profilesModel.activeProfile
        let trackerNamespace = profile.settingsNamespace(
            isDefault: profilesModel.isDefault(profile)
        )
        let boundTraktScrobbler = TraktServiceFactory.make(
            namespace: trackerNamespace
        ).scrobbler
        let boundSimklScrobbler = SimklServiceFactory.make(
            namespace: trackerNamespace
        ).scrobbler
        let boundWetrakrScrobbler = WetrakrServiceFactory.make(
            namespace: trackerNamespace
        ).playbackScrobbler()
        let boundAniListScrobbler = AniListServiceFactory.make(
            namespace: trackerNamespace
        ).scrobbler
        let boundMALScrobbler = MALServiceFactory.make(
            namespace: trackerNamespace
        ).scrobbler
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
            applyTrakt: { intent in
                try await boundTraktScrobbler.scrobbleResult(
                    item: intent.makeScrobbleItem(),
                    progress: intent.progress,
                    event: intent.playbackEvent
                )
            },
            applySimkl: { intent in
                try await boundSimklScrobbler.scrobbleResult(
                    item: intent.makeScrobbleItem(),
                    progress: intent.progress,
                    event: .stop
                )
            },
            applyAniList: { intent in
                try await boundAniListScrobbler.scrobbleResult(
                    item: intent.makeScrobbleItem(),
                    progress: intent.progress,
                    event: .stop
                )
            },
            applyMAL: { intent in
                try await boundMALScrobbler.scrobbleResult(
                    item: intent.makeScrobbleItem(),
                    progress: intent.progress,
                    event: .stop
                )
            },
            trackerPlaybackAdmissions: {
                TrackerPlaybackAdmissions.capture(trakt: boundTraktScrobbler, simkl: boundSimklScrobbler,
                    wetrakr: boundWetrakrScrobbler, anilist: boundAniListScrobbler, mal: boundMALScrobbler)
            },
            wetrakrAccountIdentity: { boundWetrakrScrobbler.accountIdentity },
            applyWetrakr: { intent, capturedAt, key, identity in
                try await boundWetrakrScrobbler.recordWatch(
                    item: intent.makeScrobbleItem(), capturedAt: capturedAt,
                    idempotencyKey: key, expectedAccountIdentity: identity
                )
            },
            applyTrackerPlayback: { [publicMetaDBService, mdbListService] delivery in
                switch delivery.trackerID {
                case "publicmetadb": try await publicMetaDBService.reportPlayback(delivery)
                case "mdblist": try await mdbListService.reportPlayback(delivery)
                default: throw TrackerPlaybackDeliveryError.unsupportedIdentity
                }
            },
            applyTrackerEdit: { [mdbListService] in try await mdbListService.applyHistoryEdit($0) },
            allAccountIDs: { [weak self] in
                // The set the identity index actually warms and that Home/Search
                // fan out over — `homeAccounts` (the active accounts, with the
                // primary fallback). Using *all* signed-in accounts here would list
                // inactive accounts the index never warms, so `notYetIndexed` could
                // never empty (expansion perpetually "inconclusive" until the retry
                // cap) and episode expansion would probe servers outside the active
                // profile. Scope must match what gets indexed.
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
            },
            indexedSeriesSources: { [identitySnapshotStore = identityIndex.identitySnapshotStore] originSeries in
                identitySnapshotStore.current.sources(for: originSeries).filter { $0.kind == .series }
            },
            indexedSources: { [identitySnapshotStore = identityIndex.identitySnapshotStore] identities, kind, anchorTitle, anchorYear, rejectedSourceIDs in
                identitySnapshotStore.current.sources(
                    forIdentities: identities,
                    kind: kind,
                    anchorTitle: anchorTitle,
                    anchorYear: anchorYear,
                    rejectedSourceIDs: rejectedSourceIDs
                )
            },
            indexedAccountIDs: { [identitySnapshotStore = identityIndex.identitySnapshotStore] in
                identitySnapshotStore.current.indexedAccountIDs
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
            onTrackerHistoryChanged: { [weak self] in
                Task { @MainActor in
                    guard let self, self.profilesModel.activeProfileID == profileID else { return }
                    self.accountsProviders.trackerWatchHistory.requestRefresh()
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

    /// Drains the watch-state outbox. Safe to call repeatedly (no-op when empty);
    /// invoked on launch, on foreground, and after a watch mutation is enqueued.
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
        let scope = accountsProviders.watchMutationServerScope
        for tracker in historySyncReaders {
            guard !Task.isCancelled, accountsProviders.trackerHistorySyncIsForeground,
                  trackersAreScopedToActiveProfile, isActiveProfileAuthorized,
                  accountsProviders.watchMutationServerScope == scope else { return }
            guard tracker.historySyncIdentity?.allowsForegroundChecks == true else { continue }
            let session = makeTrackerHistoryImport(tracker)
            defer { session.cancel() }
            guard let grant = session.ongoingSync?.grant,
                  Set(grant.scope.accounts.map(\.accountID)).isSubset(
                    of: identityIndex.identitySnapshotStore.current.indexedAccountIDs
                  ) else { continue }
            await session.ongoingSync?.synchronize(manual: false)
        }
    }

    private var historySyncReaders: [any TrackerHistorySyncReading] {
        [publicMetaDBService, traktService, wetrakrService, mdbListService, simklService, anilistService, malService]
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

    /// The outbox's not-yet-confirmed mutations, so the Home Continue Watching row
    /// can reflect in-app plays the servers haven't recorded yet (r8-cw-outbox-patch).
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

    /// Recently-applied in-progress resume writes (keyed by `"accountID:itemID"`),
    /// so Home's Continue Watching overlay can clamp a server's drain-time timestamp
    /// inflation back down to the play's real time — the offline-drained-Plex-resume
    /// re-float fix. Short-lived (see ``WatchStateReconciler`` `resumeRecencyTTL`).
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

    /// Records a watch mutation's intent durably (stale-suppressed + coalesced) and
    /// immediately attempts to drain it. The single entry point the action
    /// coordinator and player use so every watch fans out to all servers + Trakt and
    /// survives relaunch.
    public func enqueueWatchMutation(_ mutation: WatchMutation) {
        let reconciler = watchReconciler
        let mutation = reconciler.preparingSourceDelivery(mutation.bindingServerScope(accountsProviders.watchMutationServerScope))
        Task {
            await reconciler.enqueue(mutation)
            await reconciler.drain()
        }
    }

    /// Capture before playback starts, never after the player's asynchronous stop.
    /// The outbox belongs to the launching viewer even if another profile now
    /// occupies the same server account (for example a different Plex Home user).
    func makePlaybackWatchBridge() -> WatchOutboxBridge {
        let reconciler = watchReconciler
        let profileID = profilesModel.activeProfileID
        let namespace = profilesModel.activeNamespace
        let serverAuthorization = accountsProviders.liveTVAuthorizationID
        let serverScope = accountsProviders.watchMutationServerScope
        let initialSnapshot = identityIndex.identitySnapshotStore.current
        let trackerConnectionID = publicMetaDBService.playbackConnectionID
        let mdbListAdmission = mdbListService.historyActivationID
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
                guard trackerConnectionID != nil || mdbListAdmission != nil else { return }
                Task {
                    await reconciler.reportPlaybackSample(sample, serverScope: serverScope,
                                                          publicMetaDB: trackerConnectionID, mdbList: mdbListAdmission)
                }
            },
            endWithoutProgress: { accountID, itemID in
                Task {
                    await reconciler.finishLiveSession(
                        accountID: accountID, itemID: itemID, mutation: nil, serverScope: serverScope
                    )
                }
            }
        )
    }

    /// Queues the final convergence mutation before ending the live session, so
    /// an old progress checkpoint cannot drain over the just-finished episode.
    /// Synchronous shell actions only; ordinary player callbacks use their captured
    /// `makePlaybackWatchBridge()` instead of resolving the current viewer here.
    public func finishLiveWatchSession(accountID: String?, itemID: String, watchedPercent: Double, mutation: WatchMutation?, item: MediaItem? = nil) {
        let reconciler = watchReconciler
        let mutation = mutation.map { reconciler.preparingSourceDelivery($0.bindingServerScope(accountsProviders.watchMutationServerScope)) }
        // (a) Index state captured at the moment of stop — the value the fan-out
        // actually saw. If crossServer=0 here, the index never warmed a union for
        // any title, so the stop's targets could only be origin-only.
        FanoutDiagnostics.emit(FanoutDiagnostics.indexStateLine(identityIndex.identitySnapshotStore.current, phase: "stop-index"))
        publishOptimisticWatchState(itemID: itemID, mutation: mutation, watchedPercent: watchedPercent, item: item)
        Task {
            await reconciler.finishLiveSession(accountID: accountID, itemID: itemID, mutation: mutation)
        }
    }

    /// Optimistically reflect the just-ended playback across every visible surface
    /// the instant the player dismisses, so the user never sees a stale card after
    /// Back. The id set is every server's own item id in the shared source of truth
    /// (the mutation's `targets`, already unioned from the eager identity index when
    /// the stop mutation was built) plus the played item id itself. Routed through
    /// the same optimistic ``MediaItemMutation`` path press-and-hold "Mark watched"
    /// uses, so Home/Detail/Search all update immediately. Purely additive: it never
    /// blocks or replaces the durable fan-out enqueued alongside.
    ///
    /// Two cases:
    ///  - **Finish** (`played == true`): flip the watched badge everywhere and clear
    ///    the resume bar (`resumePosition 0`, `playedPercentage 1`).
    ///  - **Partial watch** (a resume position, no `played`): surface the new resume
    ///    position + fraction so the detail "Resume" affordance and the row tile's
    ///    progress bar update in place — the "watched 4 min, pressed Back, page still
    ///    looks untouched" bug. `watchedPercent` (0...100) becomes the `0...1`
    ///    fraction `PosterCardView` reads.
    private func publishOptimisticWatchState(itemID: String, mutation: WatchMutation?, watchedPercent: Double, item: MediaItem? = nil) {
        guard let mutation, !mutation.targets.isEmpty,
              !profileSettings.playbackModel.settings.trackerOnlyWatchHistory else { return }
        var ids = Set(mutation.targets.map(\.itemID))
        ids.insert(itemID)
        // Account-scope the optimistic post to the exact (account,item) copies the
        // fan-out targeted. Without this the bare `itemID` set would false-match a
        // different title that happens to share a Plex ratingKey on another server,
        // flipping the wrong card's badge / resume bar / recency.
        let scoped = Set(mutation.targets.map(\.id))
        if mutation.played == true {
            MediaItemMutation(itemIDs: ids, scopedItemIDs: scoped, played: true, resumePosition: 0, playedPercentage: 1, item: item).post()
        } else if let resume = mutation.resumePosition {
            let fraction = max(0, min(watchedPercent / 100, 1))
            MediaItemMutation(itemIDs: ids, scopedItemIDs: scoped, resumePosition: resume, playedPercentage: fraction, item: item).post()
        }
    }

    // MARK: - Eager identity index (single source of truth for cross-server sources)

    /// The eager cross-server identity index, extracted into its own
    /// single-responsibility facet. Owns the `identity → sources` index, its warm
    /// lifecycle, the persisted store, and the observed `identitySnapshot`. Depends
    /// on `AppState` only through injected closures (active accounts, active
    /// namespace, and a post-publish outbox re-drain). Lazily built so it can
    /// capture `self` for those closures, mirroring `mediaItemActionHandler`.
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

    /// Coordinates non-critical post-launch background work until Home's
    /// initial live rows settle (or a bounded fallback timer expires).
    @ObservationIgnored public let startupBackgroundWorkGate: StartupBackgroundWorkGate
    @ObservationIgnored private var isBootstrapping = false
    @ObservationIgnored private nonisolated(unsafe) var deferredBootstrapTasks: [Task<Void, Never>] = []

    /// App-lifetime main-thread responsiveness probe (dev-only; nil unless
    /// `PLZXMEM=1`). Held so it lives as long as the app state.
    @ObservationIgnored
    private var perfHitchProbeTask: Task<Void, Never>?
    @ObservationIgnored
    private var perfMemorySamplerTask: Task<Void, Never>?

    private var machine = SessionStateMachine()

    /// The accounts + providers hub — owns the account store, provider registry,
    /// signed-in `accounts`, the active-account subset, and all provider
    /// resolution. The Plex-home-user / media-share / profile-flow / household
    /// concerns sit downstream of this hub. Its Plex-override token/credential
    /// seams and media-share preferred-keys hook are wired in `init`.
    public let accountsProviders: AccountsProvidersModel

    /// Cross-device Sync & Setup (feature-flagged; OFF by default).
    public let syncSetup: SyncSetupService

    /// CloudKit "Stage 1" auto-sync of the NON-SECRET household config (server
    /// descriptors, profiles, per-profile settings + membership) across one Apple
    /// ID's devices, multiplexed with the durable media identity/state channel onto
    /// the SAME `CKSyncEngine` (Apple permits exactly one active engine per private
    /// database — see `CloudConfigSyncService`'s multiplexing doc comment). Lazily
    /// built so its config<->apply closures can capture `self`. Gated at runtime on
    /// `SyncSetupFeatureFlag`; a no-op until enabled. `nil` only if no writable
    /// state location can be resolved. See `AppState+CloudSync`.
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

    /// Debounces bursts of local config edits into a single cloud publish.
    @ObservationIgnored
    var cloudPublishTask: Task<Void, Never>?

    /// Suppresses automatic offers while the user owns a device-setup flow.
    @ObservationIgnored
    var isPresentingSyncSetup = false

    /// Rendezvous offers the user declined this session, so they aren't re-prompted.
    @ObservationIgnored
    var dismissedSyncSetupOfferKeys: Set<String> = []

    /// Repeating check that surfaces a same-Apple-ID device asking to be set up, so the
    /// TV prompts promptly while it's open (iCloud rendezvous delivery is best-effort).
    @ObservationIgnored
    var syncSetupOfferPollTask: Task<Void, Never>?

    /// Observable CloudKit sync status for the iCloud Sync settings page.
    public let cloudSyncStatus = CloudSyncStatus()
    public let initialSetupRestoration = InitialSetupRestoration()

    /// Observable facet for the CloudKit "needs sign-in" server UI, kept off
    /// `AppState` itself so its @Observable mutable-property budget stays flat.
    public let cloudSyncUI = CloudSyncUIModel()

    /// Persist a setup received over pairing: import profiles, create accounts from
    /// the descriptors, store their transferred tokens in the Keychain, refresh
    /// providers, and enter the app — so the device is fully set up and signed in
    /// with no typing.
    @MainActor
    @discardableResult
    public func applyReceivedSetup(_ received: SyncSetupService.ReceivedSetup) -> SyncSetupService.ApplyOutcome {
        let store = accountsProviders.accountStore
        // Captured BEFORE markFirstRunProfileSetupComplete: guards the receiver's
        // own default-profile membership from being clobbered by the incoming one.
        let receiverWasConfigured = profilesModel.firstRunProfileSetupComplete
        var pendingStore = PendingSyncedServersStore()
        received.retainPendingServers(in: &pendingStore)

        // 1. Import profiles (merge by id; existing ids preserved).
        let incomingProfiles = received.config.profiles.map(\.profile)
        if !incomingProfiles.isEmpty {
            profilesModel.importProfiles(incomingProfiles)
        }
        // Reinstall each transferred profile's per-profile settings under the
        // matching namespace on this device (default profile → nil namespace).
        for snap in received.config.profileSettings {
            guard let profile = profilesModel.profiles.first(where: { $0.id == snap.profileID }) else { continue }
            ProfileSettingsTransfer.apply(
                snap.entries,
                namespace: profile.settingsNamespace(isDefault: profilesModel.isDefault(profile))
            )
        }

        // 2. Create accounts from descriptors + transferred credentials. Managed
        // accounts (Jellyfin/Plex/Emby) restore from a bearer token; media shares
        // (WebDAV/SMB/NFS/SFTP/FTP) restore from their credential envelope. Track
        // attempted-vs-persisted so we can gate completion and report failures.
        let descByID = Dictionary(received.config.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let secretByID = Dictionary((received.secrets?.accounts ?? []).map { ($0.accountID, $0) }, uniquingKeysWith: { a, _ in a })
        let shareByID = Dictionary((received.secrets?.shares ?? []).map { ($0.accountID, $0) }, uniquingKeysWith: { a, _ in a })
        // The household Seerr connection isn't tied to any one account, so it isn't
        // gated on an authorization — it travels with the bundle the user approved.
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
            // The service cached its config at init; reload so a connection that
            // arrived with this pairing is live now, not after the next launch.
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
                    // The SSH key never travelled — don't restore a share that can't
                    // authenticate; the user re-adds it here (not counted as expected).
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
        // Transactional gate: if credentialed accounts were expected but NONE stuck,
        // don't complete setup — surface the failure and let the user retry.
        if outcome.isTotalCredentialFailure {
            apply(.accountsChanged(accountsProviders.accounts))
            PlozzLog.auth.error("Sync setup: all \(expected) credentialed account(s) failed to persist — not completing setup")
            return outcome
        }

        // 3. Apply each transferred profile's explicit server membership (filter to
        // accounts present in the transfer; don't clobber a configured receiver's
        // own default-profile choice).
        let receivedAccountIDs = Set(received.config.accounts.map(\.id))
        for (pid, ids) in received.config.profileMemberships {
            guard profilesModel.profiles.contains(where: { $0.id == pid }) else { continue }
            if pid == ProfileStore.defaultProfileID, receiverWasConfigured { continue }
            let usable = ids.filter { receivedAccountIDs.contains($0) }
            profilesModel.setActiveAccountIDs(usable, for: pid)
        }

        // 4. Complete first-run and enter the app.
        profilesModel.markFirstRunProfileSetupComplete()
        accountsProviders.refreshActiveAccountSelection()
        rebuildSettingsModels()
        apply(.accountsChanged(accountsProviders.accounts))
        // Pairing is an explicit consent to share this household, so turn on
        // cross-device CloudKit sync (idempotent; a no-op if already on).
        setSyncSetupEnabled(true)
        // Signing in via pairing may clear some pending "needs sign-in" servers.
        refreshPendingSyncedServers()
        return outcome
    }

    /// The Plex Home users ("Who's watching?") facet — owns per-account Plex
    /// token overrides, the PIN-prompt state, `plexIdentityGeneration`, and the
    /// profile↔Home-user switching. It resolves the accounts hub's token/credential
    /// seams. Lazily built so it can capture `self` for the PIN-cancel
    /// `switchProfile` fallback, mirroring `identityIndex`.
    @ObservationIgnored
    public private(set) lazy var plexHomeUsers: PlexHomeUsersModel = PlexHomeUsersModel(
        accountsProviders: accountsProviders,
        profilesModel: profilesModel,
        runtimeFeatureFlags: runtimeFeatureFlags,
        switchProfile: { [weak self] id in self?.profileFlow.switchProfile(to: id) },
        // Watching as someone else changes whose library, watch state and
        // watchlist this is — but neither the profile nor the account set moves,
        // so nothing else asks anything to reload.
        onIdentityChanged: { [weak self] in self?.refreshForPlexIdentityChange() }
    )

    /// The profile-flow + household facet — owns the launch-picker state and the
    /// profile switch/create/edit/remove + household-membership orchestration. The
    /// Plex facet's PIN-cancel fallback (above) wires into its `switchProfile`.
    /// Lazily built so it can capture `self` for the tracker-rescope and
    /// watch-reconciler-discard closures (those domains still live on `AppState`).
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

    /// The media-share runtime facet — owns the share runtime/coordinator, its
    /// network-file resolver, the account-lifecycle service, the app-wide scan
    /// status, the active-share set, and the "Scan now" entry point. Built in
    /// `init` once the accounts hub exists (it depends into the hub for rescans).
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
    /// Optional tvOS system-user seam (default app-owned no-op). See
    /// `SystemProfileBridging`.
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
        // The accounts + providers hub. Its Plex-override token/credential seams
        // and media-share preferred-keys hook are wired below, once `self` is
        // fully initialized (phase 2).
        self.accountsProviders = AccountsProvidersModel(
            accountStore: resolvedAccountStore,
            registry: resolvedRegistry,
            profilesModel: resolvedProfilesModel
        )
        // The media-share runtime facet, built once the hub exists (it depends
        // into the hub for the rescan path). Owns the runtime, account service,
        // scan status, and the scan-reporter wiring.
        self.mediaShare = MediaShareRuntimeFacet(
            runtime: resolvedRuntime,
            accountsProviders: self.accountsProviders
        )
        // Step 9: the household TMDB BYOK key model. Reads/writes the same
        // household-global Keychain item the media-share pipeline reads for its
        // provider config, and drives verification + credential-change invalidation
        // through the media-share facet.
        let tmdbKeyMediaShare = self.mediaShare
        self.tmdbUserKeyModel = TMDBUserKeyModel(
            store: TMDBUserKeyStore(secureStore: KeychainStore(service: "com.plozz.app.household")),
            validator: { token in await tmdbKeyMediaShare.validateTMDBUserKey(token) },
            onCredentialSuperseded: { token in await tmdbKeyMediaShare.invalidateTMDBCredential(forToken: token) }
        )
        self.systemBridge = systemBridge ?? Self.makeDefaultSystemBridge()

        // Cross-device Sync & Setup facade. Captures locals (not self) so it can be
        // initialized here in phase 1, before any self-capturing closures.
        let syncAccounts = self.accountsProviders
        let syncProfiles = resolvedProfilesModel
        let syncStore = resolvedAccountStore
        self.syncSetup = SyncSetupService(
            deviceID: { syncStore.deviceID() },
            deviceName: {
                // UIDevice.name is a generic model name on tvOS 16+ without a special
                // entitlement, so recover the owner-given name from the host name
                // ("Brando TV" → host "brando-tv") — shared with iOS. Non-blocking:
                // never reads ProcessInfo.hostName on the main thread (see
                // DeviceDisplayName — that reverse-DNS call hangs launch + prompts LAN).
                DeviceDisplayName.current(
                    fallback: UIDevice.current.name.isEmpty ? "Apple TV" : UIDevice.current.name
                )
            },
            isConfigured: { !syncAccounts.accounts.isEmpty },
            configProvider: {
                let memberships = try syncProfiles.confirmedAccountMemberships()
                return .init(
                    accounts: syncAccounts.accounts,
                    profiles: syncProfiles.profiles,
                    profileSettings: syncProfiles.profiles.map { p in
                        ProfileSettingsSnapshot(
                            profileID: p.id,
                            entries: ProfileSettingsTransfer.capture(
                                namespace: p.settingsNamespace(isDefault: syncProfiles.isDefault(p))
                            )
                        )
                    },
                    // Carry each profile's EXPLICIT server-membership choice (absent
                    // when a profile never chose — preserves the tri-state).
                    profileMemberships: memberships
                )
            },
            secretsProvider: {
                var accts: [AccountSecret] = []
                var shares: [ShareSecret] = []
                for account in syncAccounts.accounts {
                    guard account.server.provider.permitsCredentialTransfer else { continue }
                    if account.server.provider == .mediaShare {
                        if let envelope = try? syncStore.mediaShareCredential(for: account.id) {
                            if case .generatedKey = envelope.authentication {
                                // SSH key is device-local (Keychain) and never
                                // travels; don't advertise a share that couldn't
                                // authenticate on the other device.
                                PlozzLog.auth.info("Sync setup: skipping generated-key SFTP share \(account.id) — key is device-local")
                            } else if let encoded = try? MediaShareCredentialCodec.encode(envelope) {
                                shares.append(ShareSecret(accountID: account.id, credentialEnvelope: encoded))
                            }
                        }
                        continue
                    }
                    guard let token = syncStore.token(for: account.id) else { continue }
                    accts.append(AccountSecret(
                        accountID: account.id,
                        provider: account.server.provider,
                        token: token,
                        deviceID: account.deviceID,
                        trustedOrigin: LocalAuthorization.origin(of: account.server.baseURL)
                    ))
                }
                return SyncSecretsBundle(
                    accounts: accts,
                    shares: shares,
                    seerrProfiles: Self.currentSeerrProfiles()
                )
            }
        )

        // If the caller supplied any settings model, treat them all as injected
        // (test path) and don't rebuild them on profile switch. Otherwise build
        // them scoped to the active profile's namespace. Ownership of the
        // per-profile settings sub-models + this rebuild lifecycle lives in
        // `ProfileSettingsModel`.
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
        // Seed Trakt with the active profile's namespace so its scrobbler and the
        // Settings connection model read that profile's own Trakt tokens.
        TraktSharedRefreshBootstrap.install()
        self.traktService = traktService ?? TraktServiceFactory.make(namespace: ns)
        // Seed other trackers with the same profile namespace.
        self.simklService = simklService ?? SimklServiceFactory.make(namespace: ns)
        self.wetrakrService = wetrakrService ?? WetrakrServiceFactory.make(namespace: ns)
        self.mdbListService = mdbListService ?? MDBListServiceFactory.make(namespace: ns)
        self.publicMetaDBService = PublicMetaDBService(namespace: ns)
        self.ratingsProvider = ratingsProvider ?? RatingsServiceFactory.make()
        // Seerr uses ONE shared household connection (user-independent Keychain);
        // profiles differ only by which Seerr user they request as (per request).
        self.seerService = resolvedSeerService
        // A Kids Profile with no mapped Seerr user would otherwise request as the
        // unrestricted admin. Live closure so it always reflects the CURRENT
        // profile — see `SeerService.refusesAdminRequests`.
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
        self.anilistService = anilistService ?? AniListServiceFactory.make(namespace: ns)
        self.malService = malService ?? MALServiceFactory.make(namespace: ns)
        // Last.fm is user-scoped like the trackers; seed it with the active
        // profile's namespace so each profile links its own Last.fm account.
        self.lastfmService = lastfmService ?? LastFmServiceFactory.make(namespace: ns)

        // Fan the Last.fm scrobbler into the audio controller's reporting seam.
        // The scrobbler is a stable handle (never rebuilt on profile switch — only
        // its token store's namespace changes), so capturing it once here is safe
        // across profile changes. It runs alongside the provider-bound reporter;
        // the scrobbler itself applies Last.fm's own eligibility rule and no-ops
        // when Last.fm is unconfigured/disconnected.
        let lastfmScrobbler = self.lastfmService.scrobbler
        self.audioController.scrobbleObserver = { track, event, position, duration in
            await lastfmScrobbler.handle(
                track: track, event: event, position: position, duration: duration
            )
        }

        accountsProviders.configureAuthenticatedArtwork()
        if let defaultAuthenticatedHTTPResolver { accountsProviders.configureAuthenticatedHTTP(defaultAuthenticatedHTTPResolver) }

        // Wire the accounts hub's Plex-override token/credential seams and its
        // media-share preferred-keys hook now that `self` is fully initialized.
        // These keep Plex-home-user and media-share state out of the hub while
        // preserving exact resolution behavior.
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
            // During launch bootstrap, `prepareMediaAliasLedger()` owns the
            // single initial `prepareUniversalWatchlist()` call.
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

    /// The household Keychain store backing the shared Seerr connection. One
    /// definition so the read/write/transfer paths can't drift on service or key.
    @MainActor
    private static func seerrConnectionStore() -> HouseholdSeerConnectionStore {
        HouseholdSeerConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
    }

    /// This device's Seerr connection as a transferable secret, or nil if Seerr
    /// isn't set up here. The API key is a credential, so it rides ONLY the sealed
    /// pairing channel — never a CloudKit record.
    @MainActor
    static func currentSeerrSecret() -> SeerrSecret? {
        guard let connection = seerrConnectionStore().load() else { return nil }
        return SeerrSecret(baseURL: connection.baseURL.absoluteString, apiKey: connection.apiKey)
    }

    /// Install a Seerr connection received from a paired device. Never clobbers a
    /// connection this device already has — the local one may be the reachable URL
    /// for this network, and a pairing shouldn't silently repoint it.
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

    /// Builds the shared-household `SeerService`. The connection (URL + admin key)
    /// is persisted via the **user-independent household Keychain** (same store as
    /// the profile set) so every Apple TV system user shares one Seerr connection;
    /// the acting Seerr user is per-profile and applied per request.
    @MainActor
    private static func makeDefaultSeerService() -> SeerService {
        #if canImport(Security)
        let store = HouseholdSeerConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household"))
        return SeerServiceFactory.make(connectionStore: store)
        #else
        return SeerServiceFactory.make()
        #endif
    }

    /// Builds the household profiles model, backing the shared profile set with
    /// the user-independent Keychain on Apple platforms so every Apple TV system
    /// user sees the same profiles (the active selection stays per-user).
    private static func makeDefaultProfilesModel() -> ProfilesModel {
        #if canImport(Security)
        return ProfilesModel(store: ProfileStore(secureStore: KeychainStore(service: "com.plozz.app.household")))
        #else
        return ProfilesModel()
        #endif
    }

    /// Selects the tvOS system-user bridge when TVServices is available, so the
    /// launch picker can honor each Apple TV user's remembered profile; falls
    /// back to the app-owned no-op elsewhere (tests/previews/non-tvOS).
    private static func makeDefaultSystemBridge() -> SystemProfileBridging {
        #if canImport(TVServices)
        return TVSystemProfileBridge()
        #else
        return AppOwnedProfileBridge()
        #endif
    }

    /// Registers the providers this build links. Jellyfin/Emby/Plex are each a
    /// single `register(kind, …)` line; the media-share provider is registered
    /// by the runtime, which owns the transport composition and coordinator.
    private static func makeDefaultRegistry(
        runtime: any MediaShareRuntime,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        durableLocalStateStore: DurableLocalStateStore?,
        siloCredentials: (any RotatingCredentialStoring)?
    ) -> ProviderRegistry {
        let registry = ProviderRegistry()
        ManagedProviderRegistry.registerIPTV(into: registry, durableStore: durableLocalStateStore)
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
                hybridEngineEnabled: HybridPlayback.enabled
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

    /// Restores stored accounts and applies this device's startup sign-in policy.
    public func bootstrap() {
        // Dev-only: start the main-thread responsiveness probe (no-op unless
        // PLZXMEM=1) so we can measure whether background share scans stall the UI.
        if perfHitchProbeTask == nil {
            perfHitchProbeTask = BrowseDiagnostics.startMainThreadHitchProbe()
        }
        if perfMemorySamplerTask == nil {
            perfMemorySamplerTask = BrowseDiagnostics.startSampler(label: "app")
        }
        do {
            try accountsProviders.accountStore.recoverCredentialMutations()
        } catch {
            PlozzLog.auth.error("Credential recovery failed; incomplete shares remain hidden")
        }
        isBootstrapping = true
        accountsProviders.reloadAccounts()
        isBootstrapping = false
        deferredBootstrapTasks.forEach { $0.cancel() }
        deferredBootstrapTasks.removeAll()
        startupBackgroundWorkGate.armFallbackTimerIfNeeded()
        // Self-heal any stale server names (older accounts stored the placeholder
        // provider name instead of the server's real name). Deferred until Home's
        // initial live rows settle (or the fallback timer fires).
        deferredBootstrapTasks.append(Task(priority: .utility) { @MainActor [weak self] in
            guard let self else { return }
            await self.startupBackgroundWorkGate.waitUntilReleased()
            guard !Task.isCancelled else { return }
            self.accountsProviders.refreshServerNames()
        })
        accountsProviders.refreshProfilePhotos()
        PlozzLog.boot("bootstrap accountsProviders.accounts=\(accountsProviders.accounts.count) activeIDs=\(accountsProviders.activeAccountIDs.count)")
        // Only a trusted automatic sign-in skips the normal profile/PIN gates.
        // A remembered selection alone sets the picker's focus, not permission.
        profileFlow.prepareLaunchPicker()
        if allowsStandalonePlayback,
           accountsProviders.accounts.isEmpty,
           !profilesModel.firstRunProfileSetupComplete {
            apply(.standalonePlaybackRequested(needsProfileSetup: true))
        } else {
            apply(.restored(accountsProviders.accounts))
        }
        // Honor a remembered/auto-landed profile's Plex Home-user mapping at
        // launch. When the picker is shown, the switch happens once the user
        // picks instead.
        if !profileFlow.isChoosingProfile {
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }

        SeerProfileAuthentication.configure(
            service: self.seerService, profiles: profilesModel,
            accounts: accountsProviders, plex: plexHomeUsers
        )
        // The reachability probe waits until Home's initial live rows settle
        // (or the startup fallback expires) so it does not compete with Home.
        deferredBootstrapTasks.append(Task(priority: .utility) { @MainActor [weak self, seerService] in
            guard let self else { return }
            await self.startupBackgroundWorkGate.waitUntilReleased()
            guard !Task.isCancelled else { return }
            await seerService.refreshStatus()
        })

        // Bring up CloudKit config auto-sync (no-op unless the Sync & Setup flag is
        // on) and start observing local config changes to publish them.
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
        startCloudSyncIfEnabled()
    }

    /// Whether the environment permits remembering the selected profile for the
    /// current Apple TV system user (see `SystemProfileBridging`). Wired in
    /// Phase 1: combined with `ProfilesModel.hasRememberedSelection`, it lets the
    /// launch picker auto-skip for a system user who already chose a profile.
    public var mayRememberProfileSelection: Bool { systemBridge.mayRememberProfileSelection }

    public var lastServerStore: LastServerStoring { UserDefaultsLastServerStore() }

    /// Maps a household **profile** to a Seerr user (or clears the mapping when
    /// `user` is `nil`, reverting to requesting as admin). Non-secret metadata,
    /// persisted on the profile — mirrors `setPlexHomeUserForActiveProfile`, but
    /// operates on any profile by id so the Settings list can map every member.
    /// No re-probe needed: the acting user is read per-request from the active
    /// profile, so a mapping change takes effect on the next request.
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

    /// Explicit, device-wide opt-in; never inferred from imported sources.
    /// Profile confirmation and all existing access gates remain in place.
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

    /// Media and legacy Top Shelf links wait for an authorized viewer.
    public func handle(url: URL) {
        if ExternalPlaybackRuntime.shared.receive(url) { return }
        // The DEBUG capture rig shares the URL scheme with public links.
        if screenshotDirector.handle(url: url) { return }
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
            mutation.trackerEdit = mdbListService.historyEdit(item: result.item, watched: true, at: result.reportedAt)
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
        // Remember which provider's flow we're in so a later cancel returns to
        // this picker instead of the chooser.
        pendingOnboardingProvider = server.provider
        apply(.serverSelected(server))
    }

    /// Starts the ordinary add-account flow from inside profile setup's
    /// "Watching as" page.
    ///
    /// The old callback called `selectServer` directly while the session machine
    /// was `.ready`. `serverSelected` is intentionally illegal from `.ready`, so
    /// the reducer ignored it and the button did exactly nothing. Enter the
    /// add-account state first, then jump straight to credentials for
    /// Jellyfin/Emby. Plex stays on the provider step, seeded to `.plex`, because
    /// its account link flow resolves the server after authentication.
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

    /// Persists a freshly-authenticated account and advances the machine.
    ///
    /// On a brand-new install (no prior accounts and the one-time first-run
    /// setup not yet done) this seeds the always-present default profile from
    /// the sign-in identity and detours through the profile confirm step;
    /// otherwise it enters the app directly.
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

    /// Shared onboarding tail once an account has been persisted: retire the old
    /// credential revision if it actually rotated, refresh state, and hand off to
    /// the library-selection / first-run continuation. Kept separate so the SMB
    /// (token) and WebDAV (credential-envelope) persistence paths converge here.
    private func finalizeAddedAccount(
        session: UserSession,
        account: Account,
        previousAccount: Account?,
        isFirstRun: Bool
    ) {
        let completesAdditionalIdentity =
            (account.server.provider.usesMediaBrowserAPI || account.server.provider == .silo)
                && pendingAdditionalUser?.serverKey == account.server.identityKey
        // Tear down the OLD credential revision's transport sessions only when the
        // store actually moved to a new revision (a real credential change). An
        // identical re-add is a no-op that keeps the existing revision, so read the
        // persisted revision back rather than trusting the freshly-minted one.
        if let previousAccount,
           let persisted = accountsProviders.accountStore.loadAccounts().first(where: { $0.id == account.id }),
           previousAccount.credentialRevision != persisted.credentialRevision {
            mediaShare.accountService.retireCredential(for: previousAccount)
        }
        // A (re)added server clears any household-removal tombstone for it, so its
        // descriptor syncs again and peers stop treating it as removed.
        clearRemovalTombstone(for: account.id)
        accountsProviders.didAuthenticateLocally(accountID: account.id)
        accountsProviders.reloadAccounts()
        if completesAdditionalIdentity { pendingAdditionalUser = nil }
        // Flow finished — next add-account starts at the chooser.
        pendingOnboardingProvider = nil
        pendingIPTVPlaylist = nil
        pendingIPTVAccount = nil
        if completesAdditionalIdentity {
            // "Add Another User" is an identity change on an existing server,
            // not a new-server onboarding. The existing Libraries screen will
            // refresh for the newly selected account; return directly to the
            // still-mounted Watching as page.
            pendingLibrarySelectionAccountIDs = []
            pendingPlexUserApplyToAccountIDs = []
            apply(.accountAuthenticated)
            return
        }
        pendingLibrarySelectionAccountIDs = [account.id]
        pendingPlexUserApplyToAccountIDs = session.server.provider == .plex ? [account.id] : []
        finishAuthentication(session: session, isFirstRun: isFirstRun)
    }

    /// Batch sibling of `didAuthenticate` for a multi-server Plex sign-in: adds
    /// one account per selected server, then runs the onboarding continuation a
    /// single time so the library step / profile setup happen once for the whole
    /// batch. The first server drives the identity used downstream.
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

    /// An empty profile must choose its own Plex viewer even for a known server.
    /// Ordinary reauthentication restores the existing connections unchanged.
    private func finishAuthentication(session: UserSession, isFirstRun: Bool) {
        let isFirstRun = isFirstRun && !isConnectingFirstProfileSource
        // A media share exposes exactly one browsable "library" (its root
        // folder), so the "choose your libraries" opt-out step is pure friction —
        // there's nothing to choose between. Skip straight past it (the single
        // library stays visible by default) while still doing the first-run
        // profile seeding the step would have done.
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

    /// Enters the "choose your libraries" step. On first run this also seeds the
    /// always-present default profile from the signed-in identity so the later
    /// confirm screen shows who's watching. `applyPlexIdentity` records whether a
    /// freshly-picked Plex Home user should be reconciled again on completion.
    /// The library step owns initial authentication before it can discover libraries.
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
        // Providers with a single implicit library (media shares) skip the
        // "choose your libraries" screen and go straight to the continuation.
        if skipSelectionStep {
            confirmLibrarySelection()
        } else {
            apply(.librarySelectionRequired)
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }
    }

    /// Completes the "choose your libraries" step and continues onboarding: a
    /// first-ever account detours through the profile confirm step, a later add
    /// drops straight into the app (applying any freshly-picked Plex identity).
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
        // The library step authenticates the selected viewer before discovery.
        beginLibrarySelection(
            isFirstRun: pending.isFirstRun,
            seedName: user.name,
            seedAvatar: user.avatarURL?.absoluteString,
            applyPlexIdentity: !pending.isFirstRun,
            seedIdentity: false
        )
    }

    /// Completes the one-time first-run profile confirm step and continues to the
    /// one-time theme picker. Marks the setup done so re-adding a server later
    /// never re-runs it.
    public func confirmFirstRunProfile() {
        profilesModel.markFirstRunProfileSetupComplete()
        identityIndex.warmIdentityIndex()
        apply(accountsProviders.accounts.isEmpty && allowsStandalonePlayback
            ? .standaloneProfileConfirmed
            : .profileConfirmed)
    }

    /// Completes the first profile's Seerr connection/acting-user step.
    public func completeFirstRunSeerrSetup() {
        apply(.seerrSelected)
    }

    /// Completes the one-time first-run theme picker and advances to navigation.
    public func finishThemeSelection() {
        apply(.themeSelected)
    }

    /// Completes appearance setup and reconciles the selected identity.
    public func finishNavigationSelection() {
        profileFlow.completeAppearanceSetup(for: profilesModel.activeProfileID)
        apply(.navigationSelected)
        plexHomeUsers.ensurePlexIdentityForActiveProfile()
        initialSetupRestoration.completeManualSetup(for: profilesModel.activeProfileID)
        continueManualICloudSetupIfReady()
    }

    /// Sets or clears (`nil`) a profile's PIN gate.
    ///
    /// Takes an already-derived `ProfileLock` — the raw PIN is turned into a
    /// salted verifier in the entry view and never reaches this layer, so it
    /// can't be logged or persisted by accident on the way through.
    ///
    /// Also drops any "already unlocked this run" credit for the profile: after
    /// changing or removing a PIN, the next open should be judged against the new
    /// state rather than an unlock the old one granted.
    public func setLock(_ lock: ProfileLock?, forProfile id: String) {
        guard var profile = profilesModel.profiles.first(where: { $0.id == id }) else { return }
        profile.replaceLock(with: lock)
        profilesModel.update(profile)
        // Drop any unlock the OLD PIN granted, then re-grant it when a new PIN
        // was just chosen: whoever typed it demonstrably knows it, and asking for
        // it back a second later would be theatre.
        profileFlow.forgetUnlock(for: id)
        if lock != nil { profileFlow.noteUnlocked(id) }
    }

    /// Creates a profile from the picker and switches into it for setup.
    /// - Returns: the created profile so the caller can run setup on it.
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
        // The source receipt needs only published display metadata. Opening its
        // chooser and committing a viewer both revalidate the actual credentials.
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

    /// Marks a profile's setup finished, releasing its watchlist import.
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

    /// Marks a profile as restricted, or lifts the restriction.
    public func setKidsProfile(_ isKids: Bool, forProfile id: String) {
        guard var profile = profilesModel.profiles.first(where: { $0.id == id }) else { return }
        profile.isKids = isKids
        profilesModel.update(profile)
    }

    /// Dismisses the one-time appearance flow shown after creating a profile and
    /// applies the active profile's Plex identity. Guarded so Continue and the
    /// cover binding cannot complete it twice.
    public func finishNewProfileAppearanceSelection() {
        guard profileFlow.finishPickingAppearanceForNewProfile() else { return }
        plexHomeUsers.ensurePlexIdentityForActiveProfile()
    }

    /// Completes a Plex sign-in started from the provider chooser.
    ///
    /// The Plex PIN-link flow resolves the chosen server inside the provider
    /// picker. Keep that picker onscreen while the account and Home users resolve,
    /// then transition directly to the real next step; materialising the generic
    /// `.authenticating` page here produced two rapid full-page transitions.
    public func didAuthenticatePlex(_ session: UserSession) {
        didAuthenticate(session)
    }

    /// Persist a newly-configured local media share as an account. Builds a
    /// synthetic `MediaServer` (`smb://host[:port]/share`) + `UserSession` whose
    /// `accessToken` carries the SMB password (Keychain-backed like any other
    /// account) and runs it through the normal authenticated-account path, so a
    /// share joins the multi-account list and the library-selection step exactly
    /// like Plex/Jellyfin. There's no network round-trip — the share is validated
    /// lazily when its library is first scanned.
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

    /// The stable identity for a media share, used as BOTH the `MediaServer.id`
    /// and (via `didAuthenticate`) the `Account.id`, so re-adding the same share
    /// — e.g. to update its password — updates the existing account in place
    /// instead of creating a duplicate.
    ///
    /// Identity = host + non-default port + share + exact selected subpath + user.
    /// Host, share, and username are case-folded because SMB treats those values as
    /// case-insensitive; the subpath keeps its case for Samba shares backed by a
    /// case-sensitive filesystem. An empty username folds to `guest`.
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

    /// The credential a WebDAV share is being added with. Mirrors the vault's
    /// `MediaShareAuthentication` cases WebDAV permits, kept as a small onboarding
    /// input type so the UI (Phase 3) doesn't depend on FeatureAuth internals.
    public typealias WebDAVShareAuth = MediaShareWebDAVAuth

    /// Stable identity for a WebDAV share. Unlike SMB, WebDAV paths are
    /// case-sensitive and http vs https are genuinely different origins, so both
    /// the scheme and the exact-case path are part of the identity; the host is
    /// folded (DNS is case-insensitive) and the port is explicit. The principal
    /// distinguishes different users on the same URL.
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

    /// Secret-safe persistence failure identity for device diagnostics. Never
    /// includes URLs, account ids, usernames, or credential values.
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

    /// Adds (or updates in place) a WebDAV media share. Persists through the
    /// credential-envelope path — NOT the SMB token path — because a single
    /// access-token string can't carry a bearer token plus a TLS leaf pin, and
    /// `AccountStore`'s legacy token path is SMB-only. The credential bytes live
    /// only in the vault; the account record stays secret-free.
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

    /// The default share name when the user leaves the nickname blank: the last
    /// meaningful path component (the folder/share they picked) with the transport
    /// label appended, e.g. "Media (SFTP)" or "appledemo (WebDAV)". Far more
    /// readable than the raw `host/path`, and the transport suffix disambiguates
    /// the same folder added over two protocols. Falls back to the host when the
    /// path is the root.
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

    /// Stable identity for a filesystem media share whose paths are case-sensitive
    /// (NFS/SFTP/FTP run over POSIX servers, unlike SMB). Scheme, host (folded —
    /// DNS is case-insensitive), explicit port, exact-case path, and principal all
    /// participate so `sftp://h/a` and `sftp://h/b`, or two different users on one
    /// server, are distinct accounts, while re-adding the same share updates it in
    /// place. No default-port folding: NFS/SFTP/FTP have no http-style implicit
    /// default that changes the origin.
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

    /// Adds (or updates in place) an NFS export as a media share. NFS is
    /// credential-free (`AUTH_UNIX`, no password), so the vault stores
    /// `.noCredentials`; the export path is the share root.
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

    /// Adds (or updates in place) an SFTP media share. Password auth (SSH requires
    /// a username); the vault mandates a host-key pin, captured during onboarding
    /// and passed here.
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

    /// Adds (or updates in place) an FTP/FTPS media share. `baseURL` carries the
    /// real scheme (`ftp` plaintext / `ftps` implicit TLS); a TLS pin requires
    /// `ftps`.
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

    /// Begins adding another account from inside the signed-in app.
    public func addAccount(
        provider: ProviderKind? = nil, playlist: LiveTVPlaylistSource? = nil, iptvAccount: Account? = nil
    ) {
        if let iptvAccount, !accountsProviders.navigationAccounts.contains(iptvAccount) { return }
        plexHomeUsers.clearUserSelection()
        if case .ready = state { accountSetupOriginProfileID = profilesModel.activeProfileID }
        // A fresh add-account flow always starts at the provider chooser.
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
            // This auth screen was opened from Watching as, not from the server
            // picker. The Libraries navigation stack remains mounted underneath;
            // remove the overlay and return straight to it.
            pendingAdditionalUser = nil
            pendingOnboardingProvider = nil
            pendingLibrarySelectionAccountIDs = []
            pendingOnboardingContinuation = nil
            pendingPlexUserApplyToAccountIDs = []
            apply(.cancelOnboardingToApp)
            return
        }
        // Stepping back from Quick Connect keeps the provider so we land on that
        // provider's server list; any other cancel backs out to the chooser.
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

    /// Removes one account; the last removal onboards only server-only installs.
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
        // The "who are you here?" question is persisted and gates the watchlist
        // import. With the account gone nothing can ask it, so an entry left
        // behind would defer every future import forever. See
        // `withdrawIdentityQuestions(forAccount:)`.
        if profilesModel.withdrawIdentityQuestions(forAccount: id) {
            universalWatchlistRetryScheduler = nil
            Task { await prepareUniversalWatchlist() }
        }
        apply(.accountsChanged(accountsProviders.accounts))
    }

    /// Signs out of the primary active account (the one Settings currently shows).
    public func signOut() {
        if let account = accountsProviders.primaryActiveAccount {
            removeAccount(id: account.id)
        }
    }

    /// Removes every media account without revoking standalone admission.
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
            // Same reason as single-account removal: the identity question is
            // persisted and gates the import, and with the account gone nothing
            // can ask it. Omitted here, signing out of everything left every
            // future import deferred forever.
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

    /// Debug-only: wipes everything that gates the first-run experience —
    /// accounts, profiles (collapsed to a single pristine default), the
    /// first-run flag, and the recent-servers list — so the next server add
    /// reproduces a genuine first run. Surfaced from a DEBUG-only Settings row.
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

    /// Rebuilds the settings models scoped to the active profile's
    /// namespace. Delegates to `profileSettings`; a no-op there when settings
    /// models were injected (tests).
    func rebuildSettingsModels() {
        seerService.synchronizeProfile()
        HandoffDiagnostics.emit(
            "profile REBUILD active=" + profilesModel.activeProfileID
                + " ns=" + (profilesModel.activeNamespace ?? "ROOT")
        )
        profileSettings.rebuild(namespace: profilesModel.activeNamespace)
    }

    /// Repoints Trakt (and its shared scrobbler) at the active profile's own
    /// connection so each household profile scrobbles to its own Trakt account.
    /// Also repoints Simkl, AniList, and MAL. Fire-and-forget: the status refresh
    /// is async and best-effort.
    /// Re-points every tracker at the active profile's namespace.
    ///
    /// `async` rather than fire-and-forget on purpose. Each `setActiveProfile`
    /// suspends (it re-reads the namespaced token and refreshes status over the
    /// network), so when this spawned its own detached `Task` the namespaces
    /// flipped one at a time with real suspension points between them — and the
    /// universal watchlist import, spawned moments later, could read a tracker
    /// that still pointed at the PROFILE YOU JUST LEFT and write its watchlist
    /// into the new profile's store. Callers that care about that ordering now
    /// await this before preparing the watchlist.
    /// The namespace every tracker is currently pointed at, once scoped.
    /// `.some(nil)` is a real value — the default profile uses a `nil` namespace.
    private let trackerScope = TrackerViewerScope()

    /// The profile AND Plex identity the index was last flushed for. See
    /// `updateTraktForActiveProfile()` — re-scoping to the SAME viewer must not
    /// throw the library index away, but switching Plex user must.
    @ObservationIgnored private var indexScopeKey: String?

    /// See `UniversalWatchlistHost.ensureTrackersScopedToActiveProfile()`.
    public var trackersAreScopedToActiveProfile: Bool {
        // Scoped by the Plex identity as well as the profile. Switching
        // "watching as" changes who the app is reading for without changing the
        // profile, so a namespace-only check reported "already scoped" and
        // returned — leaving Home, Continue Watching and the watchlist showing
        // the PREVIOUS user's world until the viewer switched profiles away and
        // back, which is the only thing that moved the namespace.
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
        // Only a real change of WHO IS WATCHING invalidates the library index.
        // This runs on every profile-flow event and on every watchlist prepare,
        // and flushing the index cancels the library scan that was filling it —
        // so re-scoping trackers to the identity that is already active
        // destroyed the scan and started it over, indefinitely. The scan takes
        // minutes; the events arrive far more often than that, so it never once
        // finished, and every title in the library kept resolving to no owned
        // copy.
        //
        // Keyed by the profile AND the Plex identity, because switching "watching
        // as" changes which library and watch state the index should hold
        // WITHOUT changing the profile — gating on the profile alone left Home
        // and the watchlist showing the previous user's world until the viewer
        // switched profiles away and back. `plexIdentityGeneration` bumps on
        // exactly that event, which is why the watchlist reconciler is keyed by
        // it too.
        //
        // Tracker re-scoping itself is cheap and idempotent, so it still runs
        // unconditionally below; it is only the index flush that is gated.
        let indexScope = "\(ns ?? "")#\(plexHomeUsers.plexIdentityGeneration)"
        let viewerChanged = indexScopeKey != indexScope
        if viewerChanged {
            indexScopeKey = indexScope
            // Emptying the index is only half of it. `reset()` is deliberately
            // pure — it must leave the snapshot empty so an in-flight scan from
            // the PREVIOUS viewer can't repopulate it — which means nothing
            // refills it unless the caller asks. The usual trigger
            // (`.task(id: accounts)`) doesn't re-fire when the account set is
            // unchanged, and switching Plex user doesn't change it, so without
            // this the index stayed empty until something else happened to move
            // the accounts.
            identityIndex.reset()
        }
        guard generation == trackerProfileGeneration else { return }
        publicMetaDBService.selectProfile(namespace: ns)
        await traktService.setActiveProfile(namespace: ns)
        guard generation == trackerProfileGeneration else { return }
        await simklService.setActiveProfile(namespace: ns)
        guard generation == trackerProfileGeneration else { return }
        await wetrakrService.setActiveProfile(namespace: ns)
        guard generation == trackerProfileGeneration else { return }
        await mdbListService.setActiveProfile(namespace: ns)
        guard generation == trackerProfileGeneration else { return }
        await publicMetaDBService.refreshStatus()
        guard generation == trackerProfileGeneration else { return }
        await seerService.setActiveProfile(namespace: ns)
        guard generation == trackerProfileGeneration else { return }
        await anilistService.setActiveProfile(namespace: ns)
        guard generation == trackerProfileGeneration else { return }
        await malService.setActiveProfile(namespace: ns)
        guard generation == trackerProfileGeneration else { return }
        await lastfmService.setActiveProfile(namespace: ns)
        guard generation == trackerProfileGeneration else { return }
        trackerScope.namespace = .some(ns)
        trackerScope.identityGeneration = identityGeneration
        if changedViewer { accountsProviders.trackerWatchHistory.requestRefresh() }
        Task { await self.synchronizeTrackerHistoryOnForeground() }
        // Refill what the reset emptied, now that the trackers are actually
        // scoped to this viewer. Last, not inline with the reset: an index warmed
        // before the re-scope finished would be built for whoever was watching a
        // moment ago.
        if viewerChanged { identityIndex.warmIdentityIndex(force: true) }
    }

    /// Re-reads everything scoped to the Plex identity after "watching as"
    /// changes.
    ///
    /// The token override is installed synchronously, so the providers already
    /// answer as the new user; what was missing was anyone asking them again.
    /// Invalidating the account caches is what makes Home and Continue Watching
    /// re-aggregate, and the watchlist prepare re-reads the native list and
    /// rebuilds its reconciler against the new identity.
    private func refreshForPlexIdentityChange() {
        // Rebuilds the providers against the new token, which is what makes Home
        // and Continue Watching re-aggregate as the person now watching.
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
