#if os(iOS)
import AniListService
import AppRuntime
import CoreModels
import CoreNetworking
import CoreSecureStore
import CoreUI
import CrashReporting
import EnginePlozzigen
import EngineTransport
import FeatureAuthCore
import FeatureHomeCore
import FeatureLiveTVCore
import FeatureProfiles
import FeatureSettings
import FeatureSyncSetup
import FeatureSyncCloud
import FeatureWatchlistCore
import Foundation
import MALService
import MediaDownloads
import MediaTransportCore
import MetadataKit
import Observation
import ProviderJellyfin
import ProviderPlex
import ProviderSilo
import ProviderShare
import SeerService
import SimklService
import WetrakrService
import MDBListService
import PublicMetaDBService
import RatingsService
import TraktService
import UIKit

@MainActor
@Observable
final class PlozziOSAppModel {

    @ObservationIgnored private let detailCacheFactory = DetailSnapshotCacheFactory()
    @ObservationIgnored private var recentDetailArtwork: (scope: String, replay: ArtworkBitmapReplay)?
    let detailSchedules = PlozziOSDetailScheduleReplay()
    let homeWidgets: PlozziOSHomeWidgetPublisher

    var detailSnapshotCache: DetailSnapshotCache {
        detailCacheFactory.cache(for: detailCacheScope)
    }

    var detailArtworkReplay: ArtworkBitmapReplay {
        detailArtworkReplay(for: detailCacheScope.digest)
    }

    private func detailArtworkReplay(for scope: String) -> ArtworkBitmapReplay {
        if let recentDetailArtwork, recentDetailArtwork.scope == scope { return recentDetailArtwork.replay }
        let replay = ArtworkBitmapReplay()
        recentDetailArtwork = (scope, replay)
        return replay
    }

    var detailArtworkScopeID: String { detailCacheScope.digest }

    func detailRevisitResources(for expectedScope: String) -> (snapshots: DetailSnapshotCache, replay: ArtworkBitmapReplay)? {
        let scope = detailCacheScope
        guard scope.digest == expectedScope else { return nil }
        return (detailCacheFactory.cache(for: scope), detailArtworkReplay(for: scope.digest))
    }

    private var detailCacheScope: DetailSnapshotCacheScope {
        let accounts = accountsProviders.homeAccounts.map(\.account)
        let profile = profiles.activeProfile
        let material = profile.plexPlaybackIdentityKey(for: accounts)
            + "|" + accounts.map(\.connectionScopeKey).sorted().joined(separator: "|")
        return DetailSnapshotCacheScope(profileID: profiles.activeProfileID, identityMaterial: material)
    }

    let music: PlozziOSMusicRuntime? = AppReleaseChannel.current.isBeta ? PlozziOSMusicRuntime() : nil
    private let appAdmission: AppAdmissionModel
    let offlineMode: PlozziOSOfflineModeModel
    var isOfflineModeAvailable: Bool {
        runtimeFeatureFlags.isEnabled(.offlineMode) && OfflineMode.shared.isAvailable
    }
    var isOfflineMode: Bool { offlineMode.isEnabled }
    var isChangingOfflineMode: Bool { offlineMode.isChanging }
    var offlineModeGeneration: Int { offlineMode.generation }
    @ObservationIgnored lazy var guidePreparation = LiveTVGuidePreparationModel { [weak self] id in
        guard let self, !self.mustChooseProfile, !self.activeProfileNeedsUnlock,
              self.lockedSwitch == nil, self.parentalSwitch == nil,
              self.plexHomeUsers.pendingPlexPINRequest == nil,
              !self.accountsProviders.activeProfileAwaitsIdentity else { return nil }
        return self.accountsProviders.liveTVProviderResolver()(id)
    }
    @ObservationIgnored lazy var liveTVAlternateAddresses = accountsProviders.makeLiveTVAlternateAddressesModel()

    static var isStandalonePlaybackAvailable: Bool {
        true
    }

    var admissionContext: AppAdmissionContext {
        appAdmission.context(
            hasMediaAccounts: !accountsProviders.accounts.isEmpty,
            standalonePlaybackAvailable: Self.isStandalonePlaybackAvailable
        )
    }

    var canEnterApp: Bool { admissionContext.canEnterApp }
    var isLiveTVProfileAuthorized: Bool { isActiveProfileAuthorized && !isOfflineMode }

    func permitsSourceSetup(generation: Int) -> Bool {
        profiles.selectionGeneration == generation && !mustChooseProfile && !activeProfileNeedsUnlock
            && lockedSwitch == nil && parentalSwitch == nil && !managementRequiresParentalPIN
            && plexHomeUsers.pendingPlexPINRequest == nil
    }

    var liveTVAdmissionDiagnostic: String { // l10n:content - diagnostic log fields, never display copy.
        guard HandoffDiagnostics.isEnabled else { return "" }
        return "canEnter=\(canEnterApp) chooseProfile=\(mustChooseProfile)"
            + " launchSelectionPending=\(requiresLaunchProfileSelection && !didCompleteLaunchProfileSelection)"
            + " lockedSwitch=\(lockedSwitch != nil) parentalSwitch=\(parentalSwitch != nil)"
            + " identitySelection=\(pendingIdentityAccount != nil) librarySelection=\(pendingLibrarySelection != nil)"
            + " firstRun=\(pendingFirstRunStep != nil) profileOnboarding=\(profileOnboardingStep != nil)"
            + " plexPIN=\(plexHomeUsers.pendingPlexPINRequest != nil) needsUnlock=\(activeProfileNeedsUnlock)"
            + " identityPending=\(profiles.activeProfile.awaitsIdentity(amongAccounts: accountsProviders.activeAccountIDs))"
            + " actionableIdentityPending=\(accountsProviders.activeProfileAwaitsIdentity)"
    }

    var isActiveProfileAuthorized: Bool {
        return canEnterApp && !mustChooseProfile
            && (!requiresLaunchProfileSelection || didCompleteLaunchProfileSelection)
            && lockedSwitch == nil && parentalSwitch == nil
            && pendingIdentityAccount == nil && pendingLibrarySelection == nil
            && pendingFirstRunStep == nil && profileOnboardingStep == nil
            && plexHomeUsers.pendingPlexPINRequest == nil
            && !activeProfileNeedsUnlock
            && !accountsProviders.activeProfileAwaitsIdentity
    }

    var allowsHomeContentAccess: Bool {
        isActiveProfileAuthorized && !profiles.activeProfile.needsSetup
    }

    /// Pending PIN entry can preserve the outgoing tabs, but it cannot authorize content or a
    /// new shell.
    var isAwaitingOtherProfilePIN: Bool {
        guard !mustChooseProfile, let request = parentalSwitch ?? lockedSwitch else { return false }
        return request.target.id != profiles.activeProfileID
    }
    var allowsHomeContentLoading: Bool { allowsHomeContentAccess && !isSettingsPresented }
    var allowsStandalonePlayback: Bool { admissionContext.explicitStandaloneChoice }
    var pendingStandaloneLiveTVEntry: Bool { appAdmission.pendingLiveTVEntry }

    @discardableResult
    func consumeStandaloneLiveTVEntryIntent() -> Bool {
        appAdmission.consumeLiveTVEntryIntent()
    }

    /// Record standalone admission only after playlist or free-channel setup requested by the
    /// viewer succeeds.
    @discardableResult
    func recordSuccessfulIPTVSetup() -> Bool {
        let accepted = appAdmission.recordStandaloneChoice(isAvailable: Self.isStandalonePlaybackAvailable)
        if accepted { settings.navigation.showsLiveTV = true }
        return accepted
    }

    private struct HeroTrailerCacheEntry {
        let source: HeroTrailerSource?
        let expiresAt: Date
    }

    struct PendingLibrarySelection: Identifiable {
        let id = UUID()
        let accountIDs: [String]
        let profileGeneration: Int
    }

    enum FirstRunStep: String, Identifiable, CaseIterable {
        case plexUser
        case libraries
        case confirmProfile
        case seerr
        case theme

        var id: Self { self }

        var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
    }

    let accountsProviders: AccountsProvidersModel
    private let navigationLibraryDiscovery = NavigationLibraryDiscovery()
    private var homeSignInRecovery = HomeSignInRecovery()

    private struct HomeSignInRecovery {
        var scope: String?
        var dismissedAccountIDs: Set<String> = []

        mutating func finishDiscovery(scope: String, failures: [String: AppError]) {
            if self.scope == scope {
                dismissedAccountIDs.formIntersection(failures.compactMap { id, error in
                    if case .profilePINRequired = error { return id }
                    return error.requiresSignIn ? id : nil
                })
            } else {
                dismissedAccountIDs.removeAll()
                self.scope = scope
            }
        }
    }

    struct HomeSignInNotice: Equatable {
        let scope: String
        let accountID: String
        let sourceName: String
        let provider: ProviderKind
        let profilePINOnly: Bool

        var title: LocalizedStringResource {
            if profilePINOnly { return "Unlock your Silo profile" }
            return "Sign in to \(sourceName) again"
        }
    }

    var homeSignInNotice: HomeSignInNotice? {
        let failures = settings.discoveredLibraries.failures
        guard !failures.isEmpty, !isOfflineMode, !isChangingOfflineMode,
              offlineMode.hasNetworkConnection != false,
              allowsHomeContentLoading, !profiles.activeProfile.isKids, !managementRequiresParentalPIN,
              plexHomeUsers.pendingPlexUserSelection == nil, let scope = homeSignInRecovery.scope,
              scope == navigationLibrariesScopeKey,
              let account = accountsProviders.navigationAccounts.first(where: { account in
                  guard let failure = failures[account.id], !homeSignInRecovery.dismissedAccountIDs.contains(account.id)
                  else { return false }
                  return (failure.requiresSignIn && account.server.provider.supportsAccountReauthentication)
                      || accountsProviders.profileUnlockAccount(for: failure)?.id == account.id
              }), let failure = failures[account.id]
        else { return nil }
        return HomeSignInNotice(scope: scope, accountID: account.id,
                                sourceName: profiles.activeProfile.sourceDisplayName(for: account),
                                provider: account.server.provider, profilePINOnly: !failure.requiresSignIn)
    }

    func dismissHomeSignIn(_ notice: HomeSignInNotice) {
        guard homeSignInNotice == notice else { return }
        homeSignInRecovery.dismissedAccountIDs.insert(notice.accountID)
    }

    func openHomeSignIn(_ notice: HomeSignInNotice, using router: ManagedProviderSetupRouter) {
        guard homeSignInNotice == notice, router.reauthenticationAccount == nil,
              let account = accountsProviders.navigationAccounts.first(where: { $0.id == notice.accountID })
        else { return }
        if notice.profilePINOnly { router.unlockProfile(account) }
        else { router.reauthenticationAccount = account }
    }

    var ratingDiscovery: RatingDiscovery {
        RatingDiscovery(
            scope: navigationLibrariesScopeKey,
            accounts: isActiveProfileAuthorized && !isOfflineMode ? accountsProviders.homeAccounts : [],
            disabledLibraries: settings.homeVisibility.visibility.disabledKeys,
            online: isOfflineMode ? [] : RatingsServiceConfig.resolved().availableRatingSources
        )
    }

    var navigationLibrariesScopeKey: String {
        let credentials = accounts.map(\.connectionScopeKey).sorted().joined(separator: "|")
        let active = accountsProviders.activeAccountIDs.sorted().joined(separator: ",")
        return "\(profiles.activeProfileID)#\(credentials)#\(active)#\(plexHomeUsers.plexIdentityGeneration)#\(offlineModeGeneration)#\(accountsProviders.activeSignInGeneration)"
    }

    var visibleNavigationLibraries: [AggregatedLibrary] {
        let accountIDs = Set(accountsProviders.navigationAccounts.map(\.id))
        let downloadedLibraries: Set<String>? = isOfflineMode ? Set(downloads.playableRecords.compactMap { record in
            guard let accountID = record.snapshot.sourceAccountID
                ?? record.managedHTTPSource?.accountID ?? record.directShareSource?.accountID else { return nil }
            let libraryID = record.snapshot.libraryID
                ?? (record.snapshot.kind == .movie ? "offline.movies" : "offline.series")
            return accountID + "|" + libraryID
        }) : nil
        let included = NavigationRailPlan.includedLibraries(settings.navigation.contentLibraries, accountIDs: accountIDs,
                                                            visibility: settings.homeVisibility.visibility)
        return NavigationRailPlan.browsableLibraries(included).filter {
            downloadedLibraries?.contains($0.accountID + "|" + $0.library.id) ?? true
        }
    }

    @discardableResult
    func refreshNavigationLibraries() async -> Bool {
        guard !Task.isCancelled else { return false }
        let scope = navigationLibrariesScopeKey
        let currentSettings = settings
        let accountIDs = Set(accountsProviders.navigationAccounts.map(\.id))
        let accounts = accountsProviders.homeAccounts
        let cached = HomeAggregator.cachedLibraries(from: accounts)
        currentSettings.discoveredLibraries.seed(
            libraries: cached.libraries, cachedAccountIDs: cached.accountIDs, accountIDs: accountIDs
        )
        let request = currentSettings.discoveredLibraries.beginRefresh(
            accountIDs: accountIDs.subtracting(cached.accountIDs)
        )
        defer { currentSettings.discoveredLibraries.cancelRefresh(request) }
        guard let discovered = await navigationLibraryDiscovery.refresh(
            from: accounts,
            expectedAccountIDs: accountIDs,
            navigation: currentSettings.navigation,
            isCurrent: { self.settings === currentSettings && self.navigationLibrariesScopeKey == scope }
        ) else { return false }
        currentSettings.discoveredLibraries.finishRefresh(
            with: discovered.libraries,
            unreachableAccountIDs: discovered.unreachableAccountIDs,
            failures: discovered.failures,
            request: request
        )
        homeSignInRecovery.finishDiscovery(scope: scope, failures: discovered.failures)
        return true
    }

    let profiles: ProfilesModel
    @ObservationIgnored
    private(set) lazy var familyGuidance = FamilyGuidanceService(
        accounts: accountsProviders, profiles: profiles, plexHome: plexHomeUsers
    )
    let mediaAliasLedger: MediaAliasLedgerModel
    let transientStatusPresenter = TransientStatusPresenter()
    let universalWatchlist: WatchlistModel
    let runtimeFeatureFlags: RuntimeFeatureFlags
    let syncSetup: SyncSetupService

    @ObservationIgnored
    private(set) lazy var cloudSync: CloudConfigSyncService? = Self.makeCloudSync(for: self)

    #if DEBUG
    @ObservationIgnored
    var cloudServerErasureForTesting: (@MainActor @Sendable () async -> CloudSyncRecoveryResult)?
    #endif

    @ObservationIgnored
    private(set) lazy var liveTVPortableSync: LiveTVPortableSyncBridge? =
        Self.makeLiveTVPortableSync(profiles: profiles)
    @ObservationIgnored
    var liveTVPortableSyncLifecycle: LiveTVPortableSyncLifecycle?

    @ObservationIgnored
    var cloudPublishTask: Task<Void, Never>?

    @ObservationIgnored
    lazy var portableCredentialPublisher = Self.makePortableCredentialPublisher()

    @ObservationIgnored
    lazy var providerCredentialSync = ProviderCredentialSync(
        accounts: accountStore,
        enabled: { SyncSetupFeatureFlag().allowsAutomaticSync && !OfflineMode.shared.isEnabled },
        canRestore: { [weak self] in
            guard let self, !managementRequiresParentalPIN else { return false }
            return (try? accountsProviders.prepareSourceRegistration()) != nil
        },
        didRestore: { [weak self] in
            guard let self else { return }
            reloadAccountsAndCrashContext()
            clearFirstRunStepIfHouseholdSetUp()
            refreshPendingSyncedServers()
        },
        onProgress: { [weak self] in self?.initialSetupRestoration.recordProgress() })

    /// A shared Apple ID is not consent to transfer credentials. Confirm the request on the
    /// sending device first.
    var pendingSyncSetupOffer: SyncPairingRendezvous?

    var pendingSyncedServerCandidates: [SyncedAccountDescriptor] = []
    var pendingSyncedServers: [SyncedAccountDescriptor] {
        accountsProviders.scopedSetupDescriptors(pendingSyncedServerCandidates)
    }

    var pendingSyncedServerPrompt: SyncedAccountDescriptor?

    @ObservationIgnored
    var dismissedSyncSetupOfferKeys: Set<String> = []

    let cloudSyncStatus = CloudSyncStatus()
    let initialSetupRestoration = InitialSetupRestoration()

    /// Enforce single-server scope at the receiver. Older senders may send the entire
    /// household, including unrelated profiles, settings and credentials.
    @discardableResult
    func applyReceivedSetup(
        _ received: SyncSetupService.ReceivedSetup,
        restrictToAccountID: String? = nil
    ) -> SyncSetupService.ApplyOutcome {
        let receiverWasConfigured = profiles.firstRunProfileSetupComplete
        var pendingStore = PendingSyncedServersStore()
        received.retainPendingServers(in: &pendingStore, restrictToAccountID: restrictToAccountID)
        let incomingProfiles = restrictToAccountID == nil ? received.config.profiles.map(\.profile) : []
        if !incomingProfiles.isEmpty {
            profiles.importProfiles(incomingProfiles)
        }
        for snap in (restrictToAccountID == nil ? received.config.profileSettings : []) {
            guard let profile = profiles.profiles.first(where: { $0.id == snap.profileID }) else { continue }
            ProfileSettingsTransfer.apply(
                snap.entries,
                namespace: profile.settingsNamespace(isDefault: profiles.isDefault(profile))
            )
        }
        let descByID = Dictionary(received.config.accounts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let secretByID = Dictionary((received.secrets?.accounts ?? []).map { ($0.accountID, $0) }, uniquingKeysWith: { a, _ in a })
        let shareByID = Dictionary((received.secrets?.shares ?? []).map { ($0.accountID, $0) }, uniquingKeysWith: { a, _ in a })
        if let seerr = received.secrets?.seerr {
            Self.installSeerrSecretIfAbsent(seerr)
            if restrictToAccountID == nil, let url = URL(string: seerr.baseURL) {
                do {
                    try Self.seerrAccountConnectionStore().importLegacyIfAbsent(
                        SeerConnection(baseURL: url, apiKey: seerr.apiKey), profiles: incomingProfiles
                    )
                } catch { PlozzLog.auth.error("Seerr legacy pairing could not restore profile connections") }
            }
            Task { [seerService] in await seerService.reloadConnection() }
        }
        if restrictToAccountID == nil, let seerrProfiles = received.secrets?.seerrProfiles {
            do {
                try Self.seerrAccountConnectionStore().importAPIKeysIfAbsent(
                    seerrProfiles, allowedProfiles: Set(incomingProfiles.map(\.id))
                )
                Task { [seerService] in await seerService.reloadConnection() }
            } catch { PlozzLog.auth.error("Seerr pairing could not restore profile connections") }
        }
        // Count only attempted sign-ins. Missing URLs and device-local SSH keys require
        // manual setup, not a failed credential retry.
        var expected = 0, added = 0
        var failedAccountIDs: [String] = []
        for auth in received.application.authorizedAuthorizations
        where restrictToAccountID == nil || auth.id == restrictToAccountID {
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
                    try accountStore.add(account, token: secret.token)
                    added += 1
                } catch {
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
                    PlozzLog.auth.error("Sync setup: share \(desc.id) uses a device-local SSH key — skipping (re-add it on this device)")
                    continue
                }
                expected += 1
                let server = MediaServer(id: desc.serverID, name: desc.serverName, baseURL: baseURL,
                                         provider: .mediaShare,
                                         connectionURLs: desc.candidateBaseURLs.isEmpty ? nil : desc.candidateBaseURLs,
                                         mediaShareLibraryConfiguration: desc.mediaShareLibraryConfiguration)
                let account = Account(id: desc.id, server: server, userID: desc.userID, userName: desc.userName,
                                      avatarURL: desc.avatarURL, deviceID: accountStore.deviceID())
                do {
                    try accountsProviders.prepareSourceRegistration()
                    try accountStore.addMediaShare(account, credential: envelope, generatedPrivateKey: nil)
                    added += 1
                } catch {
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
            reloadAccountsAndCrashContext()
            PlozzLog.auth.error("Sync setup: all \(expected) credentialed account(s) failed to persist — not completing setup")
            return outcome
        }
        profiles.applySetupMemberships(from: received.config, receiverWasConfigured: receiverWasConfigured,
                                       restrictToAccountID: restrictToAccountID)
        profiles.markFirstRunProfileSetupComplete()
        reloadAccountsAndCrashContext()
        identityIndex.warmIdentityIndex()
        selectProfile(profiles.activeProfileID)
        if syncSetup.finishFirstSetup() { startCloudSyncIfEnabled() }
        else { scheduleCloudPublish() }
        refreshPendingSyncedServers()
        PlozzLog.auth.info("Sync setup applied: added \(added)/\(expected) account(s), \(incomingProfiles.count) profile(s), \(failedAccountIDs.count) failed")
        return outcome
    }
    let authenticatedHTTPResolver: ManagedAuthenticatedHTTPResolver
    let mediaShareRuntime: DefaultMediaShareRuntime

    @ObservationIgnored
    private lazy var mediaShareWorkScope = MediaShareWorkScopeController(
        snapshot: { [weak self] in
            guard let self else { return .paused }
            return .resolve(
                profileID: profiles.activeProfileID,
                isProfileAuthorized: isActiveProfileAuthorized && !isOfflineMode,
                activeAccountIDs: accountsProviders.activeAccountIDs,
                accounts: accountsProviders.accounts,
                visibility: settings.homeVisibility.visibility
            )
        },
        apply: { [runtime = mediaShareRuntime] scope, revision in
            await runtime.setAutomaticWorkScope(scope, revision: revision)
        }
    )
    let metadataProviderSettingsModel = MetadataProviderSettingsModel()
    let cacheBudgetSettingsModel = CacheBudgetSettingsModel()
    let tmdbUserKeyModel: TMDBUserKeyModel
    let shareScanStatus: ShareScanStatusModel
    let seerService: SeerService
    let trackers: TrackerServices
    let traktService: TraktService
    let simklService: SimklService
    let wetrakrService: WetrakrService
    let mdbListService: MDBListService
    let publicMetaDBService: PublicMetaDBService
    let ratingsProvider: any ExternalRatingsProviding
    let anilistService: AniListService
    let malService: MALService
    let crashReporting: CrashReportingSettingsModel
    let crashReportingController: CrashReportingController
    var appLanguage: AppLanguageSettingsModel { settings.appLanguage }
    private(set) var requiresLaunchProfileSelection: Bool
    private(set) var settings: PlozziOSSettingsModel
    @ObservationIgnored
    private(set) var applicationIsActive = true
    @ObservationIgnored
    private var downloadProfileGeneration = 0
    @ObservationIgnored
    private var sceneSessionIDs: [String: UUID] = [:]
    @ObservationIgnored
    private var sceneNotificationTokens: [NSObjectProtocol] = []
    @ObservationIgnored
    private lazy var applicationLifecycle = ApplicationSceneLifecycle(
        initiallyActive: applicationIsActive,
        makeSuspensionLease: { expiration in
            Self.makeSuspensionLease(expiration: expiration)
        },
        operation: { [weak self] transition in
            await self?.applyApplicationActivity(transition)
        },
        expirationOperation: { [weak self] transition in
            guard let self else { return }
            PlozzLog.boot(
                "ios.lifecycle suspension lease expired revision=\(transition.revision)"
            )
            await self.applyApplicationActivity(transition)
        }
    )
    private(set) var seriesTrackStore: SeriesTrackPreferenceStore
    private(set) var versionPreferences: VersionPreferenceStore
    private(set) var downloads: PlozziOSDownloadsModel
    var pendingDownloadSelection: MediaItem?
    private(set) var pendingLibrarySelection: PendingLibrarySelection?
    private(set) var pendingFirstRunStep: FirstRunStep?
    let screenshotDirector = PlozziOSScreenshotDirector()
    /// A pairing link chooses the direction, not permission to send or receive credentials.
    var pendingPairingInvite: String?
    @ObservationIgnored
    private(set) var plexHomeUsers: PlexHomeUsersModel!
    @ObservationIgnored
    private(set) lazy var mediaItemActionHandler: any MediaItemActionHandling =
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
            additionalSources: { [weak self] item in
                self?.identityIndex.identitySnapshot.sourceRefs(for: item) ?? []
            },
            primaryAccountID: { [unowned self] in
                self.accountsProviders.primaryActiveAccount?.id
            },
            crossServerWatchSyncEnabled: { [unowned self] in
                self.settings.playback.settings.syncWatchAcrossServers
            },
            trackerOnlyWatchHistory: { [unowned self] in self.settings.playback.settings.trackerOnlyWatchHistory },
            trackerHistory: { [unowned self] in self.accountsProviders.trackerWatchHistory },
            activeNamespace: { [unowned self] in self.profiles.activeNamespace },
            refreshGeneration: { [weak self] account, library in
                guard let self, !isOfflineMode, allowsHomeContentAccess, accountsProviders.hasResolvedAccounts,
                      accountsProviders.activeAccountIDs.contains(account),
                      LibraryMatchScope(accountIDs: nil, disabledKeys: settings.homeVisibility.visibility.disabledKeys)
                        .allows(accountID: account, libraryID: library) else { return nil }
                return profiles.selectionGeneration
            },
            scopedHistoryOutbox: { [weak self] namespace in
                guard let self, !isOfflineMode, allowsHomeContentAccess, accountsProviders.hasResolvedAccounts,
                      profiles.activeNamespace == namespace else { return nil }
                let scope = accountsProviders.watchMutationServerScope
                guard accountsProviders.isCurrentWatchMutationServerScope(scope, isPlexIdentityResolved: plexHomeUsers.hasResolvedWatchMutationIdentity) else { return nil }
                return (scope, watchReconciler)
            },
            enqueueWatchMutation: { [unowned self] mutation in
                self.applyWatchMutation(mutation, confirmsUserAction: true)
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
                let resolved = self.resolvedUniversalWatchlistItems(candidates: items)
                return self.isOfflineMode ? resolved.compactMap(self.downloads.offlineWatchlistItem) : resolved
            },
            durableWatchlistPresentationReady: { [unowned self] in
                self.isOfflineMode || self.isUniversalWatchlistPresentationReady
            },
            durableWatchlistLoadingTarget: { [unowned self] in
                self.isOfflineMode ? nil : self.universalWatchlistLoadingTargetCount
            },
            rehydratePersistedArtworkItems: { [unowned self] items in
                self.isOfflineMode ? items.compactMap(self.downloads.offlineWatchlistItem) : self.rehydratedPersistedArtwork(items)
            },
            seedLegacyUniversalWatchlist: { [weak self] _ in
                try? await self?.seedLegacyUniversalWatchlist()
            },
            downloadState: { [unowned self] item in
                .some(self.downloads.cachedRecord(forSelectedVersionOf: item)?.menuState)
            },
            performDownloadAction: { [unowned self] action, item in
                let profileID = self.profiles.activeProfileID
                Task {
                    guard self.profiles.activeProfileID == profileID else { return }
                    await self.performDownloadMenuAction(action, on: item)
                }
            },
            makeActionConfirmation: { [unowned self] in self.makeLibraryActionFeedback() },
            makeWatchlistFailureFeedback: { [unowned self] in self.makeLibraryActionFeedback(onCompletion: .error) },
            droppedShows: .shared
        )

    let accountStore: AccountPersisting
    private let durableLocalStateStore: DurableLocalStateStore?
    private let mediaShareAccountService: MediaShareAccountService
    private let mediaShareConfigurationService: MediaShareAccountConfigurationService
    private let mediaShareRescanService: MediaShareRescanService
    @ObservationIgnored private var trackerProfileGeneration: UInt64 = 0
    @ObservationIgnored private var plexUserSelectionGeneration: UInt64 = 0
    @ObservationIgnored private var appliesPlexIdentityAfterLibrarySelection = false
    @ObservationIgnored private var beginsFirstRunAfterLibrarySelection = false
    @ObservationIgnored private var isManagedServerPresentationActive = false
    @ObservationIgnored
    private var queuedPlexUserSelection: PlexHomeUsersModel.PendingPlexUserSelection?
    @ObservationIgnored private var queuedLibraryAccountIDs: [String]?
    @ObservationIgnored private var queuedLibraryProfileGeneration: Int?
    @ObservationIgnored private var queuedLibrarySelectionBeginsFirstRun = false
    @ObservationIgnored private var postAddPresentationGeneration: UInt64 = 0
    @ObservationIgnored private var watchReconcilers: [String: WatchStateReconciler] = [:]
    @ObservationIgnored private lazy var watchOutboxConnectivity = WatchOutboxConnectivity { [weak self] in
        self?.retryWatchOutboxIfAllowed()
    }
    @ObservationIgnored var universalWatchlistReconciler: WatchlistReconciler?
    @ObservationIgnored var universalWatchlistMutationStore: DurableWatchlistMutationStore?
    @ObservationIgnored var universalWatchlistNativeView: NativeWatchlistView = .empty
    @ObservationIgnored
    private(set) lazy var universalWatchlistAnimeBridge = AnimeIDBridgeStore(
        directoryURL: Self.universalWatchlistStorageDirectory()
    )
    @ObservationIgnored var universalWatchlistNativeViewStore:
        (any NativeWatchlistViewStoring)?
    @ObservationIgnored var universalWatchlistDestinationIDs:
        Set<WatchlistDestinationID> = []
    @ObservationIgnored var universalWatchlistRefreshGeneration: UInt64 = 0
    @ObservationIgnored var nativeWatchlistRefreshInFlight: WatchlistReconciler?
    @ObservationIgnored var universalWatchlistNativeViewLoaded = false
    @ObservationIgnored var universalWatchlistProfileID: String?
    @ObservationIgnored var universalWatchlistRetryScheduler:
        WatchlistRetryScheduler?
    @ObservationIgnored var universalWatchlistShouldResumeAuthentication = false
    @ObservationIgnored var universalWatchlistIdentityUpdateTask:
        Task<Void, Never>?
    @ObservationIgnored private var heroTrailerCache: [String: HeroTrailerCacheEntry] = [:]
    @ObservationIgnored
    private(set) lazy var identityIndex = IdentityIndexModel(
        activeAccounts: { [weak self] in
            self?.accountsProviders.homeAccounts ?? []
        },
        namespace: { [weak self] in
            self?.profiles.activeNamespace
        },
        onPublish: { [weak self] in
            self?.drainWatchOutbox()
            self?.universalWatchlistIdentityDidUpdate()
            Task { await self?.synchronizeTrackerHistoryOnForeground() }
        },
        isWarmingAllowed: { [weak self] in
            self?.profiles.activeProfile.needsSetup == false
        }
    )

    private var watchReconciler: WatchStateReconciler {
        _ = watchOutboxConnectivity
        let profileID = profiles.activeProfileID
        if let existing = watchReconcilers[profileID] {
            return existing
        }
        let reconciler = makeWatchReconciler(profileID: profileID)
        watchReconcilers[profileID] = reconciler
        return reconciler
    }

    enum AccountErrorMessage {
        case copy(LocalizedStringResource)
        case diagnostic(String)
    }

    var accountError: AccountErrorMessage?

    init(
        appAdmissionStore: any AppAdmissionStoring = AppAdmissionStore(),
        accountStore suppliedAccountStore: AccountStore? = nil,
        profileStore: (any ProfilePersisting)? = nil,
        profilesModel: ProfilesModel? = nil,
        profileSetupCheckpoints: ProfileSetupCheckpointStore = .init(),
        seerService suppliedSeerService: SeerService? = nil,
        appLanguage: AppLanguageSettingsModel? = nil,
        homeWidgetStore: HomeWidgetStore? = .shared,
        runtimeFeatureFlags: RuntimeFeatureFlags = .buildDefault
    ) {
        self.homeWidgets = PlozziOSHomeWidgetPublisher(store: homeWidgetStore)
        self.profileSetupCheckpoints = profileSetupCheckpoints
        let offlineAvailable = runtimeFeatureFlags.isEnabled(.offlineMode) && OfflineMode.shared.isAvailable
        let offline = offlineAvailable && UserDefaults.standard.bool(forKey: OfflineMode.preferenceKey)
        self.offlineMode = PlozziOSOfflineModeModel(isEnabled: offline, monitorsConnectivity: offlineAvailable)
        OfflineMode.shared.setEnabled(offline)
        let appAdmission = AppAdmissionModel(store: appAdmissionStore)
        self.appAdmission = appAdmission
        let authenticatedHTTPResolver = ManagedAuthenticatedHTTPResolver()
        let accountStore: AccountStore
        var launchErrors: [String] = []
        if let suppliedAccountStore {
            accountStore = suppliedAccountStore
        } else {
            do {
                accountStore = try DefaultAccountStoreFactory.make()
            } catch {
                accountStore = DefaultAccountStoreFactory.makeCredentialOnlyFallback()
                launchErrors.append(
                    "Network-share credential storage is unavailable: \(error.localizedDescription)"
                )
            }
        }
        let mediaShareRuntime = DefaultMediaShareRuntime.make(
            accountStore: accountStore,
            artworkCacheLifecycle: PlozziOSMediaShareArtworkCacheLifecycle(),
            sourcePreparer: PlozzigenNetworkFileStreamProber.preparePlaybackSource
        )
        ArtworkImageCache.shared.configure(
            networkFileService: mediaShareRuntime.artworkNetworkFileService
        )
        let durableLocalStateStore: DurableLocalStateStore?
        do {
            durableLocalStateStore = try DurableLocalStateStoreFactory.userIndependent()
        } catch {
            durableLocalStateStore = nil
            launchErrors.append(
                "Local network-share library storage is unavailable: \(error.localizedDescription)"
            )
        }
        let registry = ManagedProviderRegistry.make(
            siloCredentials: accountStore as? any RotatingCredentialStoring, durableStore: durableLocalStateStore,
            cellularOnlyPath: offlineMode.cellularOnlyPath
        )
        mediaShareRuntime.registerProvider(
            into: registry,
            durableLocalStateStore: durableLocalStateStore
        )
        let profiles = profilesModel ?? ProfilesModel(
            store: profileStore ?? ProfileStore(
                secureStore: KeychainStore(service: "com.plozz.app.household")
            )
        )
        let requiresLaunchProfileSelection =
            profiles.activeProfile.isLocked
            || profiles.profiles.count > 1
        let accountsProviders = AccountsProvidersModel(
            accountStore: accountStore,
            registry: registry,
            profilesModel: profiles
        )
        if offline { accountsProviders.localProviders = [:] }
        let shareScanStatus = ShareScanStatusModel()
        let seerService = suppliedSeerService ?? SeerServiceFactory.make(
            connectionStore: HouseholdSeerConnectionStore(
                secureStore: KeychainStore(service: "com.plozz.app.household")
            )
        )
        let trackerNamespace = profiles.activeNamespace
        TraktSharedRefreshBootstrap.install()
        let trackers = TrackerServices(namespace: trackerNamespace, music: false)
        self.trackers = trackers
        self.accountStore = accountStore
        self.profiles = profiles
        DroppedShowsModel.shared.bind(profiles: profiles)
        self.accountsProviders = accountsProviders
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.mediaShareRuntime = mediaShareRuntime
        let tmdbKeyRuntime = mediaShareRuntime
        self.tmdbUserKeyModel = TMDBUserKeyModel(
            store: TMDBUserKeyStore(secureStore: KeychainStore(service: "com.plozz.app.household")),
            validator: { token in await tmdbKeyRuntime.validateTMDBUserKey(token) },
            onCredentialSuperseded: { token in await tmdbKeyRuntime.invalidateTMDBCredential(forToken: token) }
        )
        self.shareScanStatus = shareScanStatus
        self.durableLocalStateStore = durableLocalStateStore
        let aliasStorageDirectory = Self.isRunningUnitTests
            ? nil
            : Self.mediaAliasStorageDirectory()
        self.mediaAliasLedger = MediaAliasLedgerModel(
            durableStore: aliasStorageDirectory == nil ? nil : durableLocalStateStore,
            storageDirectory: aliasStorageDirectory
        )
        self.runtimeFeatureFlags = runtimeFeatureFlags
        self.universalWatchlist = WatchlistModel(
            storageDirectory: Self.isRunningUnitTests
                ? nil
                : Self.universalWatchlistStorageDirectory()
        )
        self.seerService = seerService
        // Recheck the active profile on every request so an unmapped restricted Kids
        // profile cannot inherit Seerr admin access.
        seerService.refusesAdminRequests = { [weak profiles] in
            guard let profiles else { return false }
            return profiles.activeProfile.isKids && profiles.enforcesKidsRestrictions
        }
        self.traktService = trackers.trakt
        self.simklService = trackers.simkl
        self.wetrakrService = trackers.wetrakr
        self.mdbListService = trackers.mdbList
        self.publicMetaDBService = trackers.publicMetaDB
        self.ratingsProvider = RatingsServiceFactory.make()
        self.anilistService = trackers.anilist
        self.malService = trackers.mal
        self.crashReporting = CrashReportingSettingsModel()
        self.crashReportingController = CrashReportingController()
        self.requiresLaunchProfileSelection = requiresLaunchProfileSelection
        AppLanguageSettingsStore.migrateSharedLanguage(for: profiles)
        let initialSettings = PlozziOSSettingsModel(
            namespace: profiles.activeNamespace,
            appLanguage: appLanguage,
            allowsDiscovery: { !profiles.activeProfile.isKids },
            isSeerrConfigured: { seerService.isConfigured }
        )
        self.settings = initialSettings
        self.seriesTrackStore = SeriesTrackPreferenceStore(
            namespace: profiles.activeNamespace
        )
        self.versionPreferences = VersionPreferenceStore(
            namespace: profiles.activeNamespace
        )
        self.downloads = Self.makeDownloadsModel(
            namespace: profiles.activeProfileID,
            durableStore: durableLocalStateStore,
            mediaShareRuntime: mediaShareRuntime,
            accountsProviders: accountsProviders,
            settingsNamespace: profiles.activeNamespace,
            appLanguage: initialSettings.appLanguage,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            statusPresenter: transientStatusPresenter
        )
        self.pendingLibrarySelection = nil
        self.pendingFirstRunStep =
            appAdmission.context(
                hasMediaAccounts: !accountsProviders.accounts.isEmpty,
                standalonePlaybackAvailable: Self.isStandalonePlaybackAvailable
            ).canEnterApp
                && !profiles.firstRunProfileSetupComplete
            ? .confirmProfile
            : nil
        self.mediaShareAccountService = MediaShareAccountService(runtime: mediaShareRuntime)
        self.mediaShareConfigurationService = MediaShareAccountConfigurationService(
            accountStore: accountStore
        )
        self.mediaShareRescanService = MediaShareRescanService(
            accountsProviders: accountsProviders
        )
        self.syncSetup = SyncSetupService(
            deviceID: { accountStore.deviceID() },
            deviceName: {
                // iOS may expose only the device model without an entitlement.
                // Host-name lookup can block on reverse DNS and must stay off the
                // main thread.
                DeviceDisplayName.current(fallback: UIDevice.current.name)
            },
            isConfigured: { !accountsProviders.accounts.isEmpty },
            configProvider: {
                try .household(accounts: accountsProviders.accounts, profiles: profiles)
            },
            secretsProvider: { [accountsProviders, accountStore] in
                PlozziOSAppModel.buildSecretsBundle(accounts: accountsProviders.accounts, accountStore: accountStore)
            }
        )
        self.syncSetup.publishPresence()
        self.plexHomeUsers = PlexHomeUsersModel(
            accountsProviders: accountsProviders,
            profilesModel: profiles,
            runtimeFeatureFlags: runtimeFeatureFlags,
            switchProfile: { [weak self] profileID in
                self?.selectProfile(profileID)
            },
            // A Plex Home switch changes the library and watch history without changing
            // the Plozz profile or account set.
            onIdentityChanged: { [weak self] in
                self?.refreshForPlexIdentityChange()
            }
        )
        accountsProviders.activePlaybackSettings = { [weak self] in self?.settings.playback }
        accountsProviders.trackerLibraryIndex = identityIndex.identitySnapshotStore
        accountsProviders.tokenResolver = { [weak self] accountID in
            self?.plexHomeUsers.resolvedToken(for: accountID)
        }
        accountsProviders.onLocalAccountAuthentication = { [weak self] accountID in
            guard let self else { return }
            providerCredentialSync.didAuthenticateLocally(accountID: accountID)
            plexHomeUsers.recoverViewerSelectionAfterSignIn(accountID: accountID)
        }
        accountsProviders.onAccountsInvalidated = { [weak self] in
            self?.mediaItemActionHandler.invalidateAccountCaches()
            self?.universalWatchlistProfileID = nil
            self?.universalWatchlistRetryScheduler = nil
            self?.universalWatchlistShouldResumeAuthentication = true
            Task { await self?.prepareUniversalWatchlist() }
        }
        accountsProviders.onActiveAccountsChanged = { [weak self] _, _ in
            self?.plexHomeUsers.activeAccountsDidChange()
            self?.refreshOfflineProviders()
            self?.restoreHomeLayout()
        }
        accountsProviders.credentialRevision = { [weak self] account in
            self?.plexHomeUsers.effectiveCredentialRevision(for: account)
                ?? account.credentialRevision
        }
        accountsProviders.cloudTokenResolver = { [weak self] account, revision in
            guard let self else { throw CancellationError() }
            return try await self.plexHomeUsers.resolveCloudToken(for: account, expectedRevision: revision)
        }
        accountsProviders.configureAuthenticatedArtwork()
        accountsProviders.configureAuthenticatedHTTP(authenticatedHTTPResolver)
        do {
            try accountStore.recoverCredentialMutations()
        } catch {
            PlozzLog.auth.error(
                "Credential recovery failed; incomplete shares remain hidden"
            )
            launchErrors.append(
                "An interrupted network-share update could not be recovered."
            )
        }
        accountError = launchErrors.isEmpty ? nil : .diagnostic(launchErrors.joined(separator: "\n"))
        accountsProviders.reloadAccounts()
        refreshOfflineProviders()
        if plexHomeUsers.restoreAutomaticSignInAtLaunch() {
            self.requiresLaunchProfileSelection = false
            restoreHomeLayout()
        }
        accountsProviders.refreshServerNames()
        accountsProviders.refreshProfilePhotos()
        if canEnterApp,
           !profiles.firstRunProfileSetupComplete {
            pendingFirstRunStep = .confirmProfile
        }
        if !isOfflineMode { identityIndex.warmIdentityIndex() }
        let scanReporter = shareScanStatus.reporter()
        Task { await mediaShareRuntime.configure(reporter: scanReporter) }
        if !self.requiresLaunchProfileSelection {
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }
        drainWatchOutbox()
        Task { @MainActor in
            await updateTrackersForActiveProfile()
            await prepareUniversalWatchlist()
        }
        applyCrashReportingPreference()
        seerService.configureProfiles(
            store: suppliedSeerService != nil || Self.isRunningUnitTests
                ? InMemorySeerAccountConnectionStore()
                : SeerAccountConnectionStore(secureStore: KeychainStore(service: "com.plozz.app.household")),
            profiles: profiles.profilesForSync,
            current: { [profiles] in profiles.activeProfile }
        )
        SeerProfileAuthentication.configure(
            service: seerService, profiles: profiles, accounts: accountsProviders, plex: plexHomeUsers
        )
        Task {
            guard !isOfflineMode else { return }
            await seerService.refreshStatus()
        }

        for tracker in historySyncReaders {
            accountsProviders.bindTrackerHistorySync(tracker, store: durableLocalStateStore)
        }
        accountsProviders.bindTrackerWatchHistory(historySyncReaders) { [weak self] in
            guard let self else { return false }
            return trackersAreScopedToActiveProfile && allowsHomeContentAccess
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
            return self.trackersAreScopedToActiveProfile && self.allowsHomeContentAccess
                && !self.profiles.activeProfile.isKids && self.profiles.activeNamespace == self.mdbListService.namespace
        }
        self.mdbListService.onConnectionChanged = { [weak self] in
            Task { await self?.trackerWatchlistRegistrationChanged() }
        }
        self.mdbListService.makeHistoryExport = { [weak self] in
            guard let self, let store = self.durableLocalStateStore else { throw TrackerHistorySyncError.unavailable }
            let source = self.accountsProviders.makeTrackerHistoryExportSource(
                reconciler: self.watchReconciler,
                isPlexIdentityResolved: { [weak self] in self?.plexHomeUsers.hasResolvedWatchMutationIdentity(forAccountID: $0) ?? false },
                isAuthorized: { [weak self] in
                    guard let self else { return false }
                    return !self.isOfflineMode && self.mdbListService.permitsTracking()
                }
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
                    return !self.isOfflineMode && self.allowsHomeContentAccess && !self.profiles.activeProfile.isKids
                        && self.accountsProviders.liveTVAuthorizationID == scope
                        && self.metadataProviderSettingsModel.settings == metadata
                }
            )
        }
        prepareMediaAliasLedger()
        startCloudSyncIfEnabled()
        observeApplicationScenes()
        mediaShareWorkScope.start()
    }

    func setOfflineMode(_ enabled: Bool) async {
        guard !enabled || isOfflineModeAvailable else {
            PlozzLog.app.error("Offline Mode activation refused: feature flag disabled")
            return
        }
        guard enabled != isOfflineMode, !isChangingOfflineMode else { return }
        offlineMode.isChanging = true
        refreshTrackerHistoryAdmission()
        defer {
            offlineMode.isChanging = false
            refreshTrackerHistoryAdmission()
        }
        OfflineMode.shared.setEnabled(enabled)
        offlineMode.isEnabled = enabled
        offlineMode.generation &+= 1
        UserDefaults.standard.set(enabled, forKey: OfflineMode.preferenceKey)
        pendingDownloadSelection = nil
        for account in accounts { guidePreparation.cancel(accountID: account.id) }
        identityIndex.reset()
        if enabled {
            trackerProfileGeneration &+= 1
            accountsProviders.localProviders = [:]
            providerCredentialSync.cancel()
            cloudPublishTask?.cancel()
            portableCredentialPublisher.cancelPendingPublication()
            await cloudSync?.deactivateAndCancel()
            await mediaShareWorkScope.synchronize()
            await downloads.suspendForOfflineMode()
            await OfflineNetworkSession.cancelRequests()
        } else {
            accountsProviders.localProviders = nil
            plexHomeUsers.beginExplicitProfileActivation()
            startCloudSyncIfEnabled()
        }
        refreshOfflineProviders()
        accountsProviders.registry.invalidateCache()
        plexHomeUsers.retryPlexPINRequirement()
        plexHomeUsers.ensurePlexIdentityForActiveProfile()
        await transitionDownloads(to: profiles.activeProfileID).value
        applyCrashReportingPreference()
        if !enabled {
            accountsProviders.refreshServerNames()
            accountsProviders.refreshProfilePhotos()
            identityIndex.warmIdentityIndex()
            await ensureTrackersScopedToActiveProfile()
            retryWatchOutboxIfAllowed()
            await prepareUniversalWatchlist()
        }
    }

    private func refreshOfflineProviders() {
        guard isOfflineMode else { return }
        offlineMode.generation &+= 1
        let profileID = profiles.activeProfileID
        let generation = offlineModeGeneration
        accountsProviders.localProviders = Dictionary(uniqueKeysWithValues:
            accountsProviders.accounts.compactMap { account in
                guard let userID = accountsProviders.downloadUserID(for: account.id, profileID: profileID) else {
                    return nil
                }
                let libraries = settings.navigation.contentLibraries.filter { $0.accountID == account.id }.map(\.library)
                let provider = downloads.offlineProvider(account: account, libraries: libraries) { [weak self] in
                    try await MainActor.run {
                        guard let self, self.isOfflineMode, self.offlineModeGeneration == generation,
                              self.profiles.activeProfileID == profileID, self.isActiveProfileAuthorized,
                              self.accountsProviders.activeAccountIDs.contains(account.id),
                              self.accountsProviders.downloadUserID(for: account.id, profileID: profileID) == userID,
                              self.accountsProviders.accounts.contains(account)
                        else { throw AppError.unauthorized }
                    }
                }
                return provider.map { (account.id, $0) }
            }
        )
    }

    var accounts: [Account] {
        accountsProviders.accounts
    }

    /// Set navigation intent before publishing admission or the root can briefly show Home
    /// instead of setup.
    @discardableResult
    func enterStandalonePlayback() -> Bool {
        guard Self.isStandalonePlaybackAvailable,
              pendingFirstRunStep == nil,
              pendingLibrarySelection == nil,
              plexHomeUsers.pendingPlexUserSelection == nil,
              !isManagedServerPresentationActive else { return false }
        if !profiles.firstRunProfileSetupComplete {
            pendingFirstRunStep = .confirmProfile
        }
        return appAdmission.enterStandalonePlayback(isAvailable: Self.isStandalonePlaybackAvailable)
    }

    var crashReportContext: CrashReportContext {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "Unknown"
        let build = info?["CFBundleVersion"] as? String ?? "Unknown"
        let providers = Set(accounts.map(\.server.provider.displayName)).sorted()
        return CrashReportContext.make(
            bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.thatcube.Plozz",
            version: version,
            build: build,
            providers: providers,
            environment: AppReleaseChannel.current.crashReportEnvironment
        )
    }

    func applyCrashReportingPreference() {
        crashReportingController.setScreen(CrashReportScreen(context: MainThreadStallProbe.context))
        CommunityInsights.shared.observeSettings { [weak self] in
            self.map {
                .init(defaults: .standard, namespace: $0.settings.namespace,
                      downloads: PlozziOSDownloadPreferences.insights(profileID: $0.profiles.activeProfileID))
            }
        }
        crashReportingController.apply(
            enabled: crashReporting.isEnabled && !isOfflineMode,
            context: crashReportContext
        )
    }

    private func reloadAccountsAndCrashContext() {
        heroTrailerCache.removeAll()
        accountsProviders.reloadAccounts()
        applyCrashReportingPreference()
    }

    func provider(for item: MediaItem) -> (any MediaProvider)? {
        if let accountID = item.sourceAccountID {
            return accountsProviders.provider(forAccountID: accountID)
        }
        return accountsProviders.primaryProvider
    }

    func heroTrailerResolver() -> HeroTrailerResolving {
        { [weak self] item in
            await self?.resolveHeroTrailer(for: item)
        }
    }

    private func resolveHeroTrailer(for item: MediaItem) async -> HeroTrailerSource? {
        guard !isOfflineMode else { return nil }
        let cacheKey = "\(item.sourceAccountID ?? "_"):\(item.id)"
        let now = Date()
        if let cached = heroTrailerCache[cacheKey], cached.expiresAt > now {
            return cached.source
        }

        let source = await FastHeroTrailerResolver.resolve(
            item: item,
            identitySources: identityIndex.identitySourcesProvider(item),
            providerForAccountID: { [weak self] in
                self?.accountsProviders.provider(forAccountID: $0)
            },
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            networkFileResolver: mediaShareRuntime.networkFileResolver
        )
        guard !Task.isCancelled else { return nil }

        if let source, !source.isCacheable { return source }
        let ttl: TimeInterval = source == nil ? 120 : 600
        heroTrailerCache[cacheKey] = HeroTrailerCacheEntry(
            source: source,
            expiresAt: now.addingTimeInterval(ttl)
        )
        if heroTrailerCache.count > 64 {
            heroTrailerCache = heroTrailerCache.filter { $0.value.expiresAt > now }
            if heroTrailerCache.count > 64,
               let oldest = heroTrailerCache.min(by: {
                   $0.value.expiresAt < $1.value.expiresAt
               })?.key {
                heroTrailerCache[oldest] = nil
            }
        }
        return source
    }

    func rescanShare(accountID: String) {
        mediaShareRescanService.rescan(accountID: accountID)
    }

    private func observeApplicationScenes() {
        guard sceneNotificationTokens.isEmpty else { return }
        for name in [
            UIScene.didActivateNotification,
            UIScene.willDeactivateNotification,
            UIScene.didEnterBackgroundNotification,
            UIScene.didDisconnectNotification
        ] {
            sceneNotificationTokens.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] notification in
                MainActor.assumeIsolated {
                    self?.refreshApplicationScenes(notification: notification)
                }
            })
        }
        refreshApplicationScenes(notification: nil)
    }

    private func refreshApplicationScenes(notification: Notification?) {
        let changedScene = notification?.object as? UIScene
        let changedID = changedScene?.session.persistentIdentifier
        var scenes: [UUID: Bool] = [:]
        var connected = Set<String>()
        for scene in UIApplication.shared.connectedScenes {
            let sessionID = scene.session.persistentIdentifier
            if sessionID == changedID,
               notification?.name == UIScene.didDisconnectNotification { continue }
            connected.insert(sessionID)
            let id = sceneSessionIDs[sessionID] ?? UUID()
            sceneSessionIDs[sessionID] = id
            if sessionID == changedID {
                scenes[id] = notification?.name == UIScene.didActivateNotification
            } else {
                scenes[id] = scene.activationState == .foregroundActive
            }
        }
        sceneSessionIDs = sceneSessionIDs.filter { connected.contains($0.key) }
        if let transition = applicationLifecycle.replaceScenes(scenes) {
            applicationIsActive = transition.isActive
            refreshTrackerHistoryAdmission()
            if !transition.isActive { portableCredentialPublisher.cancelPendingPublication() }
            if transition.isActive {
                retryWatchOutboxIfAllowed()
                Task {
                    guard applicationIsActive, allowsHomeContentAccess, !isChangingOfflineMode else { return }
                    await refreshWatchlistOnRevisit()
                }
            }
        }
    }

    private func applyApplicationActivity(
        _ transition: ApplicationActivityTransition
    ) async {
        let downloads = downloads
        async let mediaShareTransition: Void =
            mediaShareRuntime.setBackgroundWorkAllowed(
                transition.isActive,
                revision: transition.revision
            )
        async let downloadTransition: Void =
            downloads.setApplicationActive(
                transition.isActive,
                revision: transition.revision
            )
        async let storageTransition: Void =
            ApplicationStorageLifecycle.shared.setApplicationActive(
                transition.isActive,
                revision: transition.revision
            )
        _ = await (mediaShareTransition, downloadTransition, storageTransition)
    }

    private static func makeSuspensionLease(
        expiration: @escaping @MainActor @Sendable () -> Void
    ) -> ApplicationLifecycleLease? {
        let lease = ApplicationLifecycleLease(expiration: expiration)
        let identifier = UIApplication.shared.beginBackgroundTask(
            withName: "Plozz suspension safety"
        ) {
            // UIKit expires background tasks on the main thread. End the assertion
            // inline because another scheduled task may never run.
            MainActor.assumeIsolated {
                lease.expire()
            }
        }
        guard identifier != .invalid else {
            lease.end()
            return nil
        }
        lease.installEndAction {
            UIApplication.shared.endBackgroundTask(identifier)
        }
        return lease
    }

    var mediaShareAccountIDs: Set<String> {
        Set(
            accountsProviders.accounts
                .filter { $0.server.provider == .mediaShare }
                .map(\.id)
        )
    }

    var deviceID: String {
        accountStore.deviceID()
    }

    @discardableResult
    func handleIncomingURL(_ url: URL) -> Bool {
        guard SyncPairingInvite.decode(url.absoluteString) != nil
            || SyncSetupSourceInvite.decode(url.absoluteString) != nil else { return false }
        guard !managementRequiresParentalPIN else { return false }
        pendingPairingInvite = url.absoluteString
        return true
    }

    @discardableResult
    func resetToFirstRunForDebugging(afterSyncErasure: Bool = false) -> Bool {
        do {
            try accountStore.clearAll()
        } catch {
            PlozzLog.auth.error("First-run reset could not remove every account")
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
        for account in accountsProviders.accounts { removePortableCredential(account.id) }
        var pendingSynced = PendingSyncedServersStore()
        pendingSynced.removeAll()
        var removedSynced = RemovedAccountsStore()
        removedSynced.removeAll()
        HouseholdDevicesStore().removeAll()
        pendingSyncedServerCandidates = []
        pendingSyncedServerPrompt = nil
        accountsProviders.reloadAccounts()
        guard accountsProviders.accounts.isEmpty else { return false }
        do {
            try LiveTVLastSeenStore.erase(
                profileIDs: profiles.profiles.map(\.id), secureStore: LiveTVSourceStorage.catalogSecrets()
            )
        } catch {
            PlozzLog.app.error("First-run reset could not erase Live TV last-seen rows")
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
        plexHomeUsers.resetAllForDebug()
        let resetProfileIDs = profiles.profiles.map(\.id)
        do {
            if afterSyncErasure { try profiles.resetToPristineDefaultAfterSyncErasure() }
            else { profiles.resetToPristineDefaultForDebugging() }
        } catch {
            PlozzLog.sync.error("First-run reset could not remove every profile")
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
        for id in resetProfileIDs { profileSetupCheckpoints.clear(for: id) }
        profileOnboardingStep = nil
        profileOnboardingID = nil
        resetLiveTVPortableSync()
        if accountsProviders.accounts.isEmpty { appAdmission.resetForDebugging() }
        pendingLibrarySelection = nil
        pendingFirstRunStep = nil
        pendingPairingInvite = nil
        performSelectProfile(profiles.activeProfileID)
        return true
    }

    private(set) var gate = ProfileGate()

    struct ProfileGate {
        var lockedSwitch: ParentalSwitchRequest?
        var parentalSwitch: ParentalSwitchRequest?
        /// Local or synced deletion can move a child into an adult profile without a switch
        /// request. Retain the outgoing Kids restrictions until an authorized switch lands.
        var parentalFallThrough: Profile?
        var didCompleteLaunchSelection = false
        var inlinePlexPINRequest: PlexHomeUsersModel.PlexPINRequest?
    }

    var lockedSwitch: ParentalSwitchRequest? { gate.lockedSwitch }
    var parentalSwitch: ParentalSwitchRequest? { gate.parentalSwitch }
    var parentalFallThrough: Profile? { gate.parentalFallThrough }
    var didCompleteLaunchProfileSelection: Bool { gate.didCompleteLaunchSelection }

    var managementRequiresParentalPIN: Bool {
        profiles.managementRequiresParentalPIN || gate.parentalFallThrough != nil
    }
    typealias ProfileOnboardingStep = ProfileSetupCheckpoint
    private let profileSetupCheckpoints: ProfileSetupCheckpointStore

    enum ProfileOnboardingOrigin {
        case settings
        case launch
    }

    @MainActor
    @Observable
    fileprivate final class SettingsSheetState {
        var isPresented = false
        var pendingProfileCreation: (draft: ProfileDraft, isKids: Bool)?
    }

    private let settingsSheet = SettingsSheetState()

    var isSettingsPresented: Bool { settingsSheet.isPresented }
    var hasPendingProfileCreation: Bool { settingsSheet.pendingProfileCreation != nil }

    func completePendingProfileCreation() {
        guard !isSettingsPresented, let pending = settingsSheet.pendingProfileCreation else { return }
        settingsSheet.pendingProfileCreation = nil
        saveProfile(pending.draft, isKids: pending.isKids)
    }

    var inlinePlexPINRequest: PlexHomeUsersModel.PlexPINRequest? {
        get { gate.inlinePlexPINRequest }
        set { gate.inlinePlexPINRequest = newValue }
    }

    var plexPINRequestForAppPresentation: PlexHomeUsersModel.PlexPINRequest? {
        guard plexHomeUsers.pendingPlexUserSelection == nil, pendingLibrarySelection == nil else { return nil }
        let request = plexHomeUsers.pendingPlexPINRequest
        return request == inlinePlexPINRequest ? nil : request
    }

    func noteSettingsPresented(_ presented: Bool) {
        settingsSheet.isPresented = presented
    }

    /// Resume may start under Settings. Derive the presenter from the visible sheet because
    /// SwiftUI drops presentations from the covered root.
    var profileOnboardingOrigin: ProfileOnboardingOrigin {
        isSettingsPresented ? .settings : .launch
    }

    func isPresentingProfileOnboarding(from origin: ProfileOnboardingOrigin) -> Bool {
        profileOnboardingStep != nil && profileOnboardingOrigin == origin
    }

    private(set) var profileOnboardingStep: ProfileOnboardingStep?
    @ObservationIgnored private(set) var profileSetupVisit = UUID()
    private(set) var profileOnboardingID: String?
    private var pendingAdditionalUser: (serverKey: String, profileID: String)?

    var profileBeingOnboarded: Profile? {
        guard let profileOnboardingID else { return nil }
        return profiles.profiles.first { $0.id == profileOnboardingID }
    }

    var profileSetupOwnsSourcePresentation: Bool {
        profileOnboardingStep == .source || profileOnboardingStep == .libraries
    }

    private var isConnectingFirstProfileSource: Bool {
        profileOnboardingStep == .source && profileOnboardingID == profiles.activeProfileID
    }

    private var initialProfileOnboardingStep: ProfileOnboardingStep {
        profiles.activeProfile.needsSetup && profiles.sourceMembershipsPrepared
            && !profiles.unconfirmedAccountSelectionProfileIDs.contains(profiles.activeProfileID)
            && profiles.storedActiveAccountIDs(for: profiles.activeProfileID) == []
            && permitsSourceSetup(generation: profiles.selectionGeneration) ? .source : .libraries
    }

    private func showProfileSetupStep(_ step: ProfileOnboardingStep) {
        guard let id = profileOnboardingID, id == profiles.activeProfileID else { return }
        profileSetupCheckpoints.recordReached(step, for: id)
        profileSetupVisit = UUID()
        profileOnboardingStep = step
    }

    var canRevisitSource: Bool {
        permitsSourceSetup(generation: profiles.selectionGeneration) && profiles.sourceMembershipsPrepared
            && !profiles.unconfirmedAccountSelectionProfileIDs.contains(profiles.activeProfileID)
            && profiles.storedActiveAccountIDs(for: profiles.activeProfileID) != nil
    }

    var connectedSetupAccounts: [Account] {
        guard canRevisitSource, let id = profileOnboardingID, id == profiles.activeProfileID,
              let reached = profileSetupCheckpoints.firstUnfinished(for: id),
              reached != .source && reached != .details else { return [] }
        return accountsProviders.navigationAccounts
    }

    private var needsRequiredSetupSource: Bool {
        canRevisitSource && !allowsStandalonePlayback && profiles.storedActiveAccountIDs(for: profiles.activeProfileID) == []
    }

    func ownsProfileSetupStep(_ step: ProfileOnboardingStep, generation: Int) -> Bool {
        profileOnboardingStep == step && profileOnboardingID == profiles.activeProfileID
            && generation == profiles.selectionGeneration && !mustChooseProfile && !activeProfileNeedsUnlock
            && lockedSwitch == nil && parentalSwitch == nil
    }

    private func canNavigateProfileSetup(_ step: ProfileOnboardingStep, generation: Int) -> Bool {
        ownsProfileSetupStep(step, generation: generation) && !isManagedServerPresentationActive
            && plexHomeUsers.pendingPlexUserSelection == nil && plexHomeUsers.pendingPlexPINRequest == nil
    }

    func skipProfileSource(generation: Int) {
        guard canNavigateProfileSetup(.source, generation: generation), pendingLibrarySelection == nil,
              allowsStandalonePlayback, permitsSourceSetup(generation: generation) else { return }
        clearProfileSetupDetour()
        advanceProfileOnboarding(from: .source)
    }

    func revisitProfileLibraries(generation: Int) {
        guard canNavigateProfileSetup(.source, generation: generation), pendingLibrarySelection == nil,
              !connectedSetupAccounts.isEmpty else { return }
        showProfileSetupStep(.libraries)
    }

    var stagedSetupPlexAccounts: [Account] {
        guard isConnectingFirstProfileSource, canRevisitSource, let id = profileOnboardingID else { return [] }
        let revisions = profileSetupCheckpoints.stagedPlexAccounts(for: id)
        let staged = accountsProviders.accounts.filter {
            $0.server.provider == .plex && revisions[$0.id] == $0.credentialRevision.rawValue.uuidString
        }
        return staged.count == revisions.count ? staged : []
    }

    @discardableResult
    func resumeStagedSetupPlex(generation: Int) -> Bool {
        guard canNavigateProfileSetup(.source, generation: generation), canRevisitSource,
              pendingLibrarySelection == nil, let id = profileOnboardingID else { return false }
        let revisions = profileSetupCheckpoints.stagedPlexAccounts(for: id)
        guard !revisions.isEmpty else { return false }
        let accounts = plexHomeUsers.stagedSetupAccounts(matching: revisions, for: id)
        guard !accounts.isEmpty else {
            profileSetupCheckpoints.clearStagedPlexAccounts(for: id)
            accountError = .copy(AppError.unauthorized.userMessage)
            return false
        }
        accountError = nil
        preparePostSignInOnboarding(for: accounts, beginsFirstRun: false, restoringPlexChoice: true)
        return true
    }

    func leaveSetupPlexSelection(_ requestID: UUID, generation: Int, close: Bool) {
        guard let step = profileOnboardingStep, profileSetupOwnsSourcePresentation,
              ownsProfileSetupStep(step, generation: generation), permitsSourceSetup(generation: generation),
              plexHomeUsers.pendingPlexUserSelection?.id == requestID else { return }
        clearProfileSetupDetour()
        if close { pauseProfileSetup(from: step, generation: generation) }
    }

    func goBackInProfileSetup(from step: ProfileOnboardingStep, generation: Int) {
        guard canNavigateProfileSetup(step, generation: generation) else { return }
        if pendingLibrarySelection != nil {
            clearProfileSetupDetour()
            return
        }
        switch step {
        case .details: return
        case .source:
            guard permitsSourceSetup(generation: generation) else { return }
            clearProfileSetupDetour()
            showProfileSetupStep(.details)
        case .libraries:
            if canRevisitSource { showProfileSetupStep(.source) }
            else if permitsSourceSetup(generation: generation) { showProfileSetupStep(.details) }
        case .seerr:
            showProfileSetupStep(canRevisitSource && accountsProviders.navigationAccounts.isEmpty ? .source : .libraries)
        case .theme, .navigation: showProfileSetupStep(.seerr)
        case .lockOffer: showProfileSetupStep(.theme)
        }
    }

    func saveSetupDetails(_ draft: ProfileDraft, generation: Int, continuing: Bool) {
        guard canNavigateProfileSetup(.details, generation: generation),
              permitsSourceSetup(generation: generation), draft.id == profileOnboardingID,
              var profile = profileBeingOnboarded else { return }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        applyCosmetics(draft, name: name, to: &profile)
        profiles.update(profile)
        if continuing { showProfileSetupStep(canRevisitSource ? .source : .libraries) }
    }

    private func clearProfileSetupDetour() {
        plexUserSelectionGeneration &+= 1
        postAddPresentationGeneration &+= 1
        plexHomeUsers.clearUserSelection()
        pendingLibrarySelection = nil
        appliesPlexIdentityAfterLibrarySelection = false
    }

    func pauseProfileSetup(from step: ProfileOnboardingStep, generation: Int) {
        guard canNavigateProfileSetup(step, generation: generation) else { return }
        clearProfileSetupDetour()
        profileOnboardingStep = nil
        profileOnboardingID = nil
        mustChooseProfile = true
    }

    /// An unfinished setup blocks imports across launches. Resume the unanswered identity step
    /// rather than clearing it or importing the inherited household list.
    func resumeProfileOnboardingIfNeeded(manualICloudSetup: Bool = false) {
        guard !mustChooseProfile, !requiresLaunchProfileSelection || didCompleteLaunchProfileSelection,
              !activeProfileNeedsUnlock, parentalSwitch == nil, lockedSwitch == nil,
              profileOnboardingStep == nil, profileOnboardingID == nil,
              pendingFirstRunStep == nil, plexHomeUsers.pendingPlexUserSelection == nil,
              plexHomeUsers.pendingPlexPINRequest == nil,
              pendingLibrarySelection == nil else { return }
        let checkpoint = profileSetupCheckpoints.firstUnfinished(for: profiles.activeProfileID)
        guard profiles.activeProfile.needsSetup || checkpoint != nil || manualICloudSetup else { return }
        profileOnboardingID = profiles.activeProfileID
        if canRevisitSource, !profileSetupCheckpoints.stagedPlexAccounts(for: profiles.activeProfileID).isEmpty {
            showProfileSetupStep(.source)
            resumeStagedSetupPlex(generation: profiles.selectionGeneration)
        } else if checkpoint != nil, needsRequiredSetupSource {
            showProfileSetupStep(.source)
        } else if profiles.activeProfile.needsSetup || checkpoint == nil {
            showProfileSetupStep(initialProfileOnboardingStep)
        } else if let checkpoint {
            showProfileSetupStep(checkpoint == .navigation ? .theme : checkpoint)
        }
    }

    func advanceProfileOnboarding() {
        guard let step = profileOnboardingStep, step != .source, step != .details,
              canNavigateProfileSetup(step, generation: profiles.selectionGeneration), pendingLibrarySelection == nil else { return }
        if step == .libraries, needsRequiredSetupSource {
            showProfileSetupStep(.source)
            return
        }
        advanceProfileOnboarding(from: step)
    }

    private func advanceProfileOnboarding(from step: ProfileOnboardingStep) {
        guard profileOnboardingStep == step, let id = profileOnboardingID, id == profiles.activeProfileID else { return }
        if step == .libraries || step == .source {
            profileSetupCheckpoints.clearStagedPlexAccounts(for: id)
            if profiles.finishSetup(for: id) {
                identityIndex.warmIdentityIndex()
                Task { @MainActor in
                    await updateTrackersForActiveProfile()
                    await prepareUniversalWatchlist()
                }
            }
        }
        switch step {
        case .details: return
        case .source, .libraries: showProfileSetupStep(.seerr)
        case .seerr: showProfileSetupStep(.theme)
        case .theme, .navigation: showProfileSetupStep(.lockOffer)
        case .lockOffer:
            profileSetupCheckpoints.clear(for: id)
            profileOnboardingStep = nil
            profileOnboardingID = nil
            if id == profiles.activeProfileID, profiles.profiles.contains(where: { $0.id == id }) {
                initialSetupRestoration.completeManualSetup(for: id)
                continueManualICloudSetupIfReady()
            }
        }
    }

    /// Dismissing setup pauses it; only deliberate forward navigation completes a step.
    func cancelProfileOnboarding() {
        guard let step = profileOnboardingStep else { return }
        pauseProfileSetup(from: step, generation: profiles.selectionGeneration)
    }

    var pendingIdentityAccount: Account? {
        accountsProviders.pendingIdentityAccount
    }

    private func noteServerAwaitingIdentity(_ accountID: String, profileID: String) {
        guard let account = accounts.first(where: { $0.id == accountID }),
              var profile = profiles.profiles.first(where: { $0.id == profileID }),
              ProfileServerIdentityPolicy.shouldAsk(
                  provider: account.server.provider,
                  hasExistingBinding: profile.homeUserBinding(forPlexAccount: accountID) != nil
              ),
              profile.noteAccountAwaitingIdentity(accountID)
        else { return }
        profiles.update(profile)
    }

    struct ServerIdentityQuestion: Identifiable {
        struct ID: Hashable {
            let profileID: String
            let accountID: String
        }
        let id: ID
        let account: Account
    }

    var presentableIdentityQuestion: ServerIdentityQuestion? {
        guard canEnterApp, !mustChooseProfile,
              !requiresLaunchProfileSelection || didCompleteLaunchProfileSelection,
              lockedSwitch == nil, parentalSwitch == nil, !activeProfileNeedsUnlock,
              !profiles.activeProfile.needsSetup, pendingFirstRunStep == nil, profileOnboardingStep == nil,
              pendingLibrarySelection == nil, plexHomeUsers.pendingPlexUserSelection == nil,
              !isManagedServerPresentationActive, plexPINRequestForAppPresentation == nil,
              let account = pendingIdentityAccount else { return nil }
        return .init(id: .init(profileID: profiles.activeProfileID, accountID: account.id), account: account)
    }

    func declineIdentityPrompt(_ question: ServerIdentityQuestion) {
        guard presentableIdentityQuestion?.id == question.id, inlinePlexPINRequest == nil else { return }
        applyIdentityAnswer(for: question.account.id) { $0.declineAccountWatchlist(question.account.id) }
    }

    func refreshForPlexIdentityChange() {
        accountsProviders.reloadAccounts()
        transitionDownloads(to: profiles.activeProfileID)
        Task { [weak self] in
            await self?.ensureTrackersScopedToActiveProfile()
            await self?.prepareUniversalWatchlist()
        }
    }

    func resolveIdentityPrompt(for accountID: String) {
        applyIdentityAnswer(for: accountID) {
            $0.resolveAccountAwaitingIdentity(accountID)
        }
    }

    private func applyIdentityAnswer(
        for accountID: String,
        _ apply: (inout Profile) -> Bool
    ) {
        let profileID = profiles.activeProfileID
        guard var profile = profiles.profiles.first(where: { $0.id == profileID }),
              apply(&profile)
        else { return }
        profiles.update(profile)
        guard !profile.needsSetup, profiles.actionableIdentityAccountIDs(
            forProfile: profile.id,
            importAccountIDs: ProfileServerIdentityPolicy
                .importPlexAccountIDs(
                    in: NativeWatchlistAccounts.resolve(
                        profiles: profiles,
                        accountsProviders: accountsProviders
                    )
                )
        ).isEmpty else { return }
        Task { @MainActor in
            await updateTrackersForActiveProfile()
            await prepareUniversalWatchlist()
        }
    }

    var activeProfileNeedsUnlock: Bool {
        let active = profiles.activeProfile
        return active.isLocked && !profiles.isProfileUnlocked(active.id)
            && !plexHomeUsers.isAutomaticallySignedIn(active)
    }

    func setAutomaticallySignIn(_ enabled: Bool) {
        plexHomeUsers.setAutomaticallySignIn(
            enabled,
            profileIsUnlocked: !activeProfileNeedsUnlock && !mustChooseProfile
        )
    }

    @ObservationIgnored
    private var plexOnboardingSelection: (id: String, onActivated: @MainActor () -> Void)?

    func selectProfileForPlexOnboarding(_ id: String, onActivated: @escaping @MainActor () -> Void) {
        plexOnboardingSelection = (id, onActivated)
        requestProfileSelection(id)
    }

    func selectProfile(_ id: String) {
        plexOnboardingSelection = nil
        requestProfileSelection(id)
    }

    /// This only gates animation. Even a binding without a lock badge may require live Plex
    /// verification.
    func canStartHomeFlightOnTap(for target: Profile) -> Bool {
        !target.isLocked
            && !profiles.requiresParentalPIN(switchingFrom: gate.parentalFallThrough ?? profiles.activeProfile, to: target)
            && !accountsProviders.activeAccountIDs(forProfile: target.id).contains {
                target.homeUserBinding(forPlexAccount: $0) != nil
            }
    }

    private func requestProfileSelection(_ id: String) {
        guard let target = profiles.profiles.first(where: { $0.id == id }) else {
            performSelectProfile(id)
            return
        }
        if profiles.requiresParentalPIN(
            switchingFrom: gate.parentalFallThrough ?? profiles.activeProfile,
            to: target
        ) {
            gate.parentalSwitch = ParentalSwitchRequest(target: target)
            return
        }
        continueSelect(target)
    }

    private func continueSelect(_ target: Profile) {
        if target.isLocked,
           target.id != profiles.activeProfileID || !profiles.isProfileUnlocked(target.id) {
            gate.lockedSwitch = ParentalSwitchRequest(target: target)
            return
        }
        performSelectProfile(target.id)
    }

    @discardableResult
    func submitParentalPIN(_ pin: String) -> Bool {
        guard let target = gate.parentalSwitch?.target else { return false }
        guard profiles.matchesParentalPIN(pin) else {
            gate.parentalSwitch?.error = ProfileLockCopy.incorrectPIN
            return false
        }
        gate.parentalSwitch = nil
        continueSelect(target)
        return true
    }

    func cancelParentalSwitch() {
        plexOnboardingSelection = nil
        // Cancelling must not release a child into the profile selected by an involuntary
        // fall-through.
        gate.parentalSwitch = nil
    }

    @discardableResult
    func submitProfileLockPIN(_ pin: String) async -> Bool {
        guard let request = gate.lockedSwitch, let lock = request.target.lock else { return false }
        let selection = profiles.selectionGeneration
        let matches = await lock.matchesOffMainActor(pin: pin)
        guard !Task.isCancelled, gate.lockedSwitch?.id == request.id,
              profiles.selectionGeneration == selection else { return false }
        guard profiles.profiles.first(where: { $0.id == request.target.id })?.lock == lock else {
            gate.lockedSwitch?.error = ProfileLockCopy.profileChanged
            return false
        }
        guard matches else {
            gate.lockedSwitch?.error = ProfileLockCopy.incorrectPIN
            return false
        }
        gate.lockedSwitch = nil
        if lock.matchesPlexPIN {
            plexHomeUsers.prefillPlexPIN(pin, forProfile: request.target.id)
        }
        performSelectProfile(request.target.id, unlocking: lock)
        return true
    }

    func cancelProfileLockPrompt() {
        plexOnboardingSelection = nil
        gate.lockedSwitch = nil
    }

    func setLock(_ lock: ProfileLock?, forProfile id: String) {
        guard var profile = profiles.profiles.first(where: { $0.id == id }) else { return }
        profile.replaceLock(with: lock)
        profiles.update(profile)
        profiles.forgetProfileUnlock(id)
        if lock != nil { profiles.noteProfileUnlocked(id) }
    }

    func isUnlockedThisRun(_ id: String) -> Bool {
        profiles.isProfileUnlocked(id)
    }

    func noteUnlocked(_ id: String) {
        profiles.noteProfileUnlocked(id)
    }

    func setKidsProfile(_ isKids: Bool, forProfile id: String) {
        guard var profile = profiles.profiles.first(where: { $0.id == id }) else { return }
        profile.isKids = isKids
        profiles.update(profile)
    }

    /// A PIN prompt can be cancelled. Keep the forced picker underneath it so dismissal cannot
    /// reveal a locked profile.
    private(set) var mustChooseProfile = false

    /// Deletion can bypass normal selection. If this raises a gate, do not scope Plex or import
    /// a watchlist until both exit and entry are authorized.
    @discardableResult
    func enforceActiveProfileLock(leaving outgoing: Profile? = nil) -> Bool {
        if let outgoing,
           profiles.requiresParentalPIN(switchingFrom: outgoing, to: profiles.activeProfile) {
            gate.parentalFallThrough = outgoing
            mustChooseProfile = true
            gate.parentalSwitch = ParentalSwitchRequest(target: profiles.activeProfile)
            return true
        }
        guard activeProfileNeedsUnlock else { return false }
        mustChooseProfile = true
        gate.lockedSwitch = ParentalSwitchRequest(target: profiles.activeProfile)
        return true
    }

    func performSelectProfile(_ id: String, unlocking lock: ProfileLock? = nil) {
        let onboarding = plexOnboardingSelection?.id == id ? plexOnboardingSelection : nil
        plexOnboardingSelection = nil
        universalWatchlistRetryScheduler = nil
        profiles.select(id)
        // A peer can delete the tapped profile before selection. A no-op must not lift the
        // forced picker or release parental restrictions.
        guard profiles.activeProfileID == id else { return }
        if let previous = profileOnboardingID, previous != id {
            profileOnboardingID = nil
            profileOnboardingStep = nil
            if onboarding != nil, profiles.activeProfile.needsSetup {
                profileOnboardingID = id
                showProfileSetupStep(.libraries)
            }
        }
        if let lock, profiles.activeProfile.lock == lock { profiles.noteProfileUnlocked(id) }
        TouchFeedback.shared.invalidatePendingConfirmations()
        plexHomeUsers.beginExplicitProfileActivation()
        gate.parentalFallThrough = nil
        gate.didCompleteLaunchSelection = true
        mustChooseProfile = false
        if onboarding == nil {
            Task { @MainActor in
                await Task.yield()
                resumeProfileOnboardingIfNeeded()
            }
        }
        refreshActiveProfileConfiguration(deferPlexIdentity: onboarding != nil && lock?.matchesPlexPIN != true)
        onboarding?.onActivated()
    }

    private func restoreHomeLayout() {
        guard allowsHomeContentAccess, !isOfflineMode, settings.homeVisibility.rowPreset == .matchServer else { return }
        settings.homeVisibility.restoreServerDefaults(accounts: accountsProviders.homeAccounts)
    }

    func refreshActiveProfileSettings() {
        settings = PlozziOSSettingsModel(
            namespace: profiles.activeNamespace,
            retainingLocalSettingsFrom: settings,
            allowsDiscovery: { [profiles] in !profiles.activeProfile.isKids },
            isSeerrConfigured: { [seerService] in seerService.isConfigured }
        )
        restoreHomeLayout()
        seriesTrackStore = SeriesTrackPreferenceStore(
            namespace: profiles.activeNamespace
        )
        versionPreferences = VersionPreferenceStore(
            namespace: profiles.activeNamespace
        )
    }

    /// A configuration refresh is not a new activation and must preserve unchanged Plex
    /// authentication in progress.
    func refreshActiveProfileConfiguration() {
        refreshActiveProfileConfiguration(deferPlexIdentity: false)
    }

    private func refreshActiveProfileConfiguration(deferPlexIdentity: Bool) {
        refreshActiveProfileSettings()
        transitionDownloads(to: profiles.activeProfileID)
        reloadAccountsAndCrashContext()
        if !deferPlexIdentity { plexHomeUsers.ensurePlexIdentityForActiveProfile() }
        identityIndex.reset()
        if !isOfflineMode { identityIndex.warmIdentityIndex() }
        drainWatchOutbox()
        Task { @MainActor in
            await updateTrackersForActiveProfile()
            await prepareUniversalWatchlist()
        }

        seerService.synchronizeProfile()
        Task { await seerService.setActiveProfile(namespace: profiles.activeNamespace) }
    }

    @discardableResult
    private func transitionDownloads(to profileID: String) -> Task<Void, Never> {
        if isOfflineMode { accountsProviders.localProviders = [:] }
        pendingDownloadSelection = nil
        let outgoing = downloads
        outgoing.beginProfileTransition()
        downloads = PlozziOSDownloadsModel(
            initializationError: "Switching download profiles."
        )
        downloadProfileGeneration &+= 1
        let generation = downloadProfileGeneration
        return Task { @MainActor [weak self] in
            await outgoing.quiesceForProfileSwitch()
            guard let self,
                  self.downloadProfileGeneration == generation,
                  self.profiles.activeProfileID == profileID else {
                return
            }
            self.downloads = Self.makeDownloadsModel(
                namespace: profileID,
                durableStore: self.durableLocalStateStore,
                mediaShareRuntime: self.mediaShareRuntime,
                accountsProviders: self.accountsProviders,
                settingsNamespace: self.profiles.activeNamespace,
                appLanguage: self.appLanguage,
                startsActive: self.applicationIsActive,
                authenticatedHTTPResolver: self.authenticatedHTTPResolver,
                statusPresenter: self.transientStatusPresenter
            )
            self.refreshOfflineProviders()
        }
    }

    /// Nil means unscoped; .some(nil) means the default profile. Await all tracker switches
    /// before importing to avoid copying the previous viewer's watchlist.
    private var trackerScopedNamespace: String??

    var trackersAreScopedToActiveProfile: Bool {
        guard let scoped = trackerScopedNamespace else { return false }
        return scoped == profiles.activeNamespace
    }

    func ensureTrackersScopedToActiveProfile() async {
        guard !trackersAreScopedToActiveProfile else { return }
        await updateTrackersForActiveProfile()
    }

    private func updateTrackersForActiveProfile() async {
        let namespace = profiles.activeNamespace
        guard !isOfflineMode else {
            if publicMetaDBService.profileNamespace != namespace {
                trackerScopedNamespace = nil
                publicMetaDBService.selectProfile(namespace: namespace)
            }
            return
        }
        trackerProfileGeneration &+= 1
        let generation = trackerProfileGeneration
        if !trackersAreScopedToActiveProfile { trackerScopedNamespace = nil }
        guard await trackers.selectProfile(namespace: namespace, isCurrent: { generation == trackerProfileGeneration }) else { return }
        trackerScopedNamespace = .some(namespace)
        Task { await self.synchronizeTrackerHistoryOnForeground() }
    }

    private func makeLibraryActionFeedback(
        onCompletion event: TouchFeedback.Event = .confirmation
    ) -> @MainActor @Sendable () -> Void {
        let profileID = profiles.activeProfileID
        return TouchFeedback.shared.acknowledgeAction(onCompletion: event) { [weak self] in
            self?.profiles.activeProfileID == profileID
        }
    }

    private func applyWatchMutation(
        _ mutation: WatchMutation,
        confirmsUserAction: Bool = false
    ) {
        let confirmation = confirmsUserAction && mutation.played != nil ? makeLibraryActionFeedback() : nil
        let reconciler = watchReconciler
        let mutation = reconciler.preparingSourceDelivery(mutation.bindingServerScope(accountsProviders.watchMutationServerScope))
        let capturedDownloads = downloads
        Task {
            await reconciler.enqueue(mutation) {
                Task { @MainActor in
                    await capturedDownloads.applyWatchMutation(mutation)
                    confirmation?()
                }
            }
            await reconciler.drain()
        }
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

    func makeTrackerHistoryImport(_ tracker: any TrackerHistoryReading) -> TrackerHistoryImportSession {
        makeTrackerHistoryImport(tracker, purpose: .enrollment)
    }

    private func makeTrackerHistoryImport(
        _ tracker: any TrackerHistoryReading, purpose: TrackerHistoryImportSession.Purpose
    ) -> TrackerHistoryImportSession {
        return accountsProviders.makeTrackerHistoryImportSession(
            tracker: tracker, purpose: purpose, reconciler: watchReconciler, syncStore: durableLocalStateStore,
            index: { [identityIndex] in identityIndex.identitySnapshotStore.current },
            isPlexIdentityResolved: { [weak self] in self?.plexHomeUsers.hasResolvedWatchMutationIdentity(forAccountID: $0) ?? false },
            isAuthorized: { [weak self] in
                guard let self else { return false }
                return !self.isOfflineMode && self.trackersAreScopedToActiveProfile && self.allowsHomeContentAccess
            }
        )
    }

    // History sync is process-wide. One iPad window resigning active does not mean the app is
    // in the background.
    private func refreshTrackerHistoryAdmission() {
        let allowed = applicationIsActive && !isOfflineMode && !isChangingOfflineMode
        guard allowed != accountsProviders.trackerHistorySyncIsForeground else { return }
        accountsProviders.setTrackerHistorySyncForeground(allowed)
        if allowed { Task { await synchronizeTrackerHistoryOnForeground() } }
    }

    func synchronizeTrackerHistoryOnForeground() async {
        guard accountsProviders.trackerHistorySyncIsForeground,
              trackersAreScopedToActiveProfile, allowsHomeContentAccess else { return }
        await accountsProviders.checkTrackerHistory(
            readers: historySyncReaders, index: identityIndex.identitySnapshotStore,
            isAuthorized: { trackersAreScopedToActiveProfile && allowsHomeContentAccess }, makeSession: makeTrackerHistoryImport
        )
    }

    private var historySyncReaders: [any TrackerHistorySyncReading] {
        trackers.historyReaders
    }

    /// Retain the launching viewer across teardown and episode handoff. Delayed playback
    /// callbacks must not inherit the visible profile.
    struct PlaybackSession: Sendable {
        let profileID: String
        let namespace: String?
        let serverAuthorization: String
        let serverScope: WatchMutationServerScope
        let primaryAccountID: String?
        let initialSnapshot: IdentityIndexSnapshot
        let reconciler: WatchStateReconciler
        let downloads: PlozziOSDownloadsModel
        let scrobbler: VideoTrackerDelivery
        let trackerTargets: TrackerPlaybackTargets
    }

    func makePlaybackSession() -> PlaybackSession {
        let namespace = profiles.activeNamespace
        return PlaybackSession(
            profileID: profiles.activeProfileID,
            namespace: namespace,
            serverAuthorization: accountsProviders.liveTVAuthorizationID,
            serverScope: accountsProviders.watchMutationServerScope,
            primaryAccountID: accountsProviders.primaryActiveAccount?.id,
            initialSnapshot: identityIndex.identitySnapshotStore.current,
            reconciler: watchReconciler,
            downloads: downloads,
            scrobbler: VideoTrackerDelivery(namespace: namespace, trakt: traktService, wetrakr: wetrakrService, mdbList: mdbListService),
            trackerTargets: trackers.playbackTargets(namespace: namespace)
        )
    }

    func externalPlaybackContext() -> ExternalPlaybackContext {
        ExternalPlaybackContext(
            profileID: profiles.activeProfileID,
            authorizationID: accountsProviders.liveTVAuthorizationID,
            accounts: accountsProviders.resolvedActiveAccounts,
            isAuthorized: isActiveProfileAuthorized,
            resolver: authenticatedHTTPResolver,
            offlineResolver: downloads.offlineResolver,
            networkFileResolver: mediaShareRuntime.networkFileResolver
        )
    }

    func finishExternalPlayback(_ result: ExternalPlaybackCompletion) async throws {
        guard isActiveProfileAuthorized else { throw CancellationError() }
        guard var mutation = WatchMutationFactory.playbackStop(
                item: result.item, position: result.position, watchedPercent: result.watchedPercent,
                primaryAccountID: result.item.sourceAccountID,
                additionalSources: identityIndex.identitySnapshotStore.current.sourceRefs(for: result.item),
                crossServerSync: settings.playback.settings.syncWatchAcrossServers,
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
        guard !result.trackerOnlyWatchHistory, !settings.playback.settings.trackerOnlyWatchHistory else { return }
        if let viewer = mutation.serverScope?.accounts.first(where: { $0.accountID == result.item.sourceAccountID }) {
            ContinueWatchingOrigin.record(result.item, viewer: viewer, namespace: profiles.activeNamespace, now: result.reportedAt)
        }
        await downloads.applyWatchMutation(mutation)
        publishPlaybackMutation(mutation, item: result.item, watchedPercent: result.watchedPercent)
    }

    func isCurrentPlaybackSession(_ session: PlaybackSession) -> Bool {
        profiles.activeProfileID == session.profileID
            && accountsProviders.liveTVAuthorizationID == session.serverAuthorization
            && accountsProviders.watchMutationServerScope == session.serverScope
    }

    func reportTrackerPlayback(_ sample: TrackerPlaybackSample, session: PlaybackSession) {
        guard !session.trackerTargets.isEmpty else { return }
        Task {
            if await session.trackerTargets.enqueue(sample, scope: session.serverScope, on: session.reconciler) {
                await session.reconciler.drain()
            }
        }
    }

    private func playbackSources(for item: MediaItem, session: PlaybackSession) -> [MediaSourceRef] {
        let snapshot = isCurrentPlaybackSession(session)
            ? identityIndex.identitySnapshotStore.current
            : session.initialSnapshot
        return snapshot.sourceRefs(for: item)
    }

    func beginPlayback(for item: MediaItem, session: PlaybackSession) {
        guard let accountID = item.sourceAccountID
            ?? session.primaryAccountID else {
            return
        }
        let reconciler = session.reconciler
        if isCurrentPlaybackSession(session), !settings.playback.settings.trackerOnlyWatchHistory,
           let viewer = session.serverScope.accounts.first(where: { $0.accountID == accountID }) {
            ContinueWatchingOrigin.record(item.taggingSource(accountID), viewer: viewer, namespace: session.namespace)
        }
        Task {
            await reconciler.beginLiveSession(
                accountID: accountID,
                itemID: item.id,
                serverScope: session.serverScope
            )
        }
    }

    func checkpointPlayback(
        for item: MediaItem,
        session: PlaybackSession,
        position: TimeInterval,
        watchedPercent: Double
    ) {
        guard let mutation = WatchMutationFactory.playbackStop(
            item: item,
            position: position,
            watchedPercent: watchedPercent,
            primaryAccountID: session.primaryAccountID,
            additionalSources: playbackSources(for: item, session: session),
            crossServerSync: PlaybackSettingsStore.currentSyncAcrossServers(namespace: session.namespace)
        )?.bindingServerScope(session.serverScope) else {
            return
        }
        let reconciler = session.reconciler
        let capturedDownloads = session.downloads
        let admitted = reconciler.preparingSourceDelivery(mutation)
        Task {
            await reconciler.enqueue(admitted) {
                Task { await capturedDownloads.applyWatchMutation(admitted) }
            }
            await reconciler.drain()
        }
    }

    func finishPlayback(
        for item: MediaItem,
        session: PlaybackSession,
        position: TimeInterval,
        watchedPercent: Double
    ) {
        let accountID = item.sourceAccountID
            ?? session.primaryAccountID
        let mutation = WatchMutationFactory.playbackStop(
            item: item,
            position: position,
            watchedPercent: watchedPercent,
            primaryAccountID: session.primaryAccountID,
            additionalSources: playbackSources(for: item, session: session),
            crossServerSync: PlaybackSettingsStore.currentSyncAcrossServers(namespace: session.namespace)
        )?.bindingServerScope(session.serverScope)
        if isCurrentPlaybackSession(session) {
            publishPlaybackMutation(
                mutation,
                item: item,
                watchedPercent: watchedPercent
            )
        }
        let reconciler = session.reconciler
        let capturedDownloads = session.downloads
        let admitted = mutation.map { reconciler.preparingSourceDelivery($0) }
        Task {
            await reconciler.finishLiveSession(
                accountID: accountID, itemID: item.id, mutation: admitted, serverScope: session.serverScope
            ) {
                if let admitted {
                    Task { await capturedDownloads.applyWatchMutation(admitted) }
                }
            }
        }
    }

    /// A broadcast completion does not own the library item's normal resume session.
    func completeLibraryChannelPlayback(for item: MediaItem, authorizationID: UUID) throws {
        try Task.checkCancellation()
        let profileID = profiles.activeProfileID
        let namespace = profiles.activeNamespace
        guard isLiveTVProfileAuthorized,
              LibraryChannelHistorySettings.shared(namespace: namespace).authorizationID == authorizationID,
              let accountID = item.sourceAccountID,
              accountsProviders.resolvedActiveAccounts.contains(where: { $0.account.id == accountID })
        else { throw LibraryChannelError.authorizationChanged }
        let accountAuthorization = accountsProviders.liveTVAuthorizationID
        guard let completion = WatchMutationFactory.libraryChannelCompletion(
            item: item,
            accountID: accountID,
            additionalSources: identityIndex.identitySourcesProvider(item),
            crossServerSync: settings.playback.settings.syncWatchAcrossServers
        ) else { throw LibraryChannelError.mediaChanged }
        let mutation = completion.requiringAuthorization(owner: self) { @MainActor owner in
            owner.isLiveTVProfileAuthorized
                && owner.profiles.activeProfileID == profileID
                && owner.profiles.activeNamespace == namespace
                && owner.accountsProviders.liveTVAuthorizationID == accountAuthorization
                && LibraryChannelHistorySettings.shared(namespace: namespace).authorizationID == authorizationID
                && owner.accountsProviders.resolvedActiveAccounts.contains { $0.account.id == accountID }
        }
        let admitted = watchReconciler.preparingSourceDelivery(mutation)
        publishPlaybackMutation(admitted, item: item, watchedPercent: 100)
        applyWatchMutation(admitted)
    }

    private func publishPlaybackMutation(
        _ mutation: WatchMutation?,
        item: MediaItem,
        watchedPercent: Double
    ) {
        if mutation?.played == true { DroppedShowsModel.shared.noteEpisodeWatched(item) }
        guard let mutation, !mutation.targets.isEmpty, !settings.playback.settings.trackerOnlyWatchHistory else { return }
        let targets = mutation.effectiveOptimisticTargets
        guard !targets.isEmpty else { return }
        var itemIDs = Set(targets.map(\.itemID))
        itemIDs.insert(item.id)
        MediaItemMutation(
            itemIDs: itemIDs,
            scopedItemIDs: Set(targets.map(\.id)),
            played: mutation.played,
            resumePosition: mutation.resumePosition,
            playedPercentage: mutation.played == true
                ? 1
                : max(0, min(1, watchedPercent / 100)),
            item: item
        ).post()
    }

    private func drainWatchOutbox() {
        guard !isOfflineMode else { return }
        let reconciler = watchReconciler
        Task { await reconciler.drain() }
    }

    func retryWatchOutboxIfAllowed() {
        guard applicationIsActive, isActiveProfileAuthorized,
              watchOutboxConnectivity.isConnected else { return }
        drainWatchOutbox()
    }

    func pendingWatchMutations() async -> [WatchMutation] {
        let profileID = profiles.activeProfileID
        let pending = await watchReconciler.snapshot().pending
        guard profiles.activeProfileID == profileID else { return [] }
        return pending.filter {
            accountsProviders.isCurrentWatchMutationServerScope(
                $0.serverScope, isPlexIdentityResolved: plexHomeUsers.hasResolvedWatchMutationIdentity
            )
        }
    }

    func appliedWatchRecency() async -> [String: AppliedResumeRecord] {
        let profileID = profiles.activeProfileID
        let recency = await watchReconciler.snapshot().appliedRecency
        guard profiles.activeProfileID == profileID else { return [:] }
        return recency.filter {
            accountsProviders.isCurrentWatchMutationServerScope(
                $0.value.serverScope, isPlexIdentityResolved: plexHomeUsers.hasResolvedWatchMutationIdentity
            )
        }
    }

    private func makeWatchReconciler(profileID: String) -> WatchStateReconciler {
        let profile = profiles.profiles.first { $0.id == profileID } ?? profiles.activeProfile
        let namespace = profile.settingsNamespace(isDefault: profiles.isDefault(profile))
        let store: any WatchMutationStoring
        if let durableLocalStateStore {
            do {
                store = try DurableWatchMutationStore(
                    store: durableLocalStateStore,
                    profileID: profileID,
                    onLoadFailure: {
                        PlozzLog.app.error(
                            "iOS durable watch outbox unavailable; preserving corrupt state"
                        )
                    }
                )
            } catch {
                PlozzLog.app.error(
                    "iOS durable watch outbox address invalid; using memory only"
                )
                store = InMemoryWatchMutationStore()
            }
        } else {
            store = InMemoryWatchMutationStore()
        }
        let applier = AppShellWatchMutationApplier(
            trackers: VideoTrackerDelivery(namespace: namespace), services: trackers,
            index: identityIndex.identitySnapshotStore,
            isActive: { [weak self] in
                await MainActor.run {
                    self?.profiles.activeProfileID == profileID && self?.isOfflineMode == false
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
                    guard let self, self.profiles.activeProfileID == profileID else { return nil }
                    return self.accountsProviders.provider(
                        forWatchMutationAccountID: accountID,
                        isPlexIdentityResolved: self.plexHomeUsers.hasResolvedWatchMutationIdentity
                    )
                }
            },
            allAccountIDs: { [weak self] in
                await MainActor.run {
                    guard let self, self.profiles.activeProfileID == profileID else { return [] }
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
            permitsSourceHistory: { [store = PlaybackSettingsStore(namespace: namespace)] in
                !store.load().trackerOnlyWatchHistory
            },
            onPersistenceFailure: {
                PlozzLog.app.error("iOS durable watch outbox write failed")
            },
            onServerStateApplied: { [weak self] mutation in
                Task { @MainActor in
                    guard let self, self.profiles.activeProfileID == profileID else { return }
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
                    guard let self, self.profiles.activeProfileID == profileID else { return }
                    self.accountsProviders.trackerWatchHistory.requestRefresh(afterWriting: trackers)
                }
            },
            automaticRetryAllowed: { [weak self] in
                await MainActor.run {
                    guard let self else { return false }
                    return !self.isOfflineMode && self.applicationIsActive && self.isActiveProfileAuthorized
                        && self.profiles.activeProfileID == profileID
                        && self.watchOutboxConnectivity.isConnected
                }
            }
        )
    }

    private static func makeDownloadsModel(
        namespace: String,
        durableStore: DurableLocalStateStore?,
        mediaShareRuntime: DefaultMediaShareRuntime,
        accountsProviders: AccountsProvidersModel,
        settingsNamespace: String?,
        appLanguage: AppLanguageSettingsModel,
        startsActive: Bool = true,
        authenticatedHTTPResolver: ManagedAuthenticatedHTTPResolver,
        statusPresenter: TransientStatusPresenter
    ) -> PlozziOSDownloadsModel {
        guard let durableStore else {
            return PlozziOSDownloadsModel(
                profileID: namespace,
                initializationError: "Durable download storage is unavailable."
            )
        }
        let playbackStore = PlaybackSettingsStore(namespace: settingsNamespace)
        let audioPolicyStore = AudioPolicyStore(namespace: settingsNamespace)
        let artworkStore = ArtworkSettingsStore(namespace: settingsNamespace)
        do {
            let model = PlozziOSDownloadsModel(
                profileID: namespace,
                registry: DownloadedMediaRegistry(
                    store: try DurableDownloadedMediaStore(store: durableStore, profileID: namespace),
                    permitsSourceHistory: { !playbackStore.load().trackerOnlyWatchHistory }
                ),
                storage: PlatformDownloadStorageLocator(subdirectory: "PlozzDownloads/\(namespace)"),
                networkFileResolver: mediaShareRuntime.networkFileResolver,
                providerKind: { accountID in
                    accountsProviders.accounts.first {
                        $0.id == accountID
                    }?.server.provider
                },
                sourceUserID: { accountID in
                    accountsProviders.downloadUserID(for: accountID, profileID: namespace)
                },
                trackerWatchHistory: { accountsProviders.trackerWatchHistory(forProfileID: namespace) },
                preferredAudioLanguages: { item in
                    let playbackSettings = playbackStore.load()
                    let policy = audioPolicyStore.resolvedPolicy(
                        settings: playbackSettings
                    )
                    return AudioLanguagePolicy.preferredAudioLanguages(
                        remembered: nil,
                        preference: policy.effectivePreference(
                            for: ContentClassifier.audioCategory(for: item)
                        ),
                        originalLanguage:
                            ContentClassifier.originalAudioLanguage(for: item),
                        deviceLanguage: LanguageMatch.deviceLanguageCode
                    )
                },
                artworkPolicy: {
                    PlozziOSDownloadArtwork.policy(settings: artworkStore.load(), appLanguage: appLanguage)
                },
                startsActive: startsActive,
                resolveArtworkItem: { record in
                    guard let accountID = record.snapshot.sourceAccountID
                        ?? record.managedHTTPSource?.accountID
                        ?? record.directShareSource?.accountID,
                          let itemID = record.snapshot.sourceItemID ?? record.managedHTTPSource?.itemID,
                          let provider = accountsProviders.provider(forAccountID: accountID) else { return nil }
                    return try await provider.item(id: itemID).taggingSource(accountID)
                },
                loadLogoArtwork: { item, policy in
                    try await PlozziOSDownloadArtwork.load(for: item, policy: policy, role: .logo) { @MainActor account, id in
                        guard !OfflineMode.shared.isEnabled,
                              let viewer = accountsProviders.downloadUserID(for: account, profileID: namespace),
                              let provider = accountsProviders.provider(forAccountID: account) else { throw CancellationError() }
                        let parent: MediaItem?
                        do {
                            parent = try await provider.item(id: id).taggingSource(account)
                        } catch AppError.notFound {
                            parent = nil
                        }
                        try Task.checkCancellation()
                        guard !OfflineMode.shared.isEnabled,
                              accountsProviders.downloadUserID(for: account, profileID: namespace) == viewer else {
                            throw CancellationError()
                        }
                        return parent
                    }
                },
                managedURLResolver: {
                    source,
                    sourceUserID,
                    updateSource,
                    updatePreparationProgress in
                    let provider: (any MediaProvider)? = await MainActor.run {
                        guard accountsProviders.accounts.first(where: {
                            $0.id == source.accountID
                        })?.server.provider == source.provider else {
                            return nil
                        }
                        return accountsProviders.provider(
                            forAccountID: source.accountID
                        )
                    }
                    guard let provider else {
                        throw MediaTransportError.authentication(
                            reason: "inactive managed download account"
                        )
                    }
                    if source.provider == .emby, source.includesAllAudioTracks,
                       source.quality != .original {
                        guard let sourceUserID else { throw CancellationError() }
                        let authorize: @Sendable () async throws -> Void = {
                            try Task.checkCancellation()
                            let permitted = await MainActor.run {
                                !OfflineMode.shared.isEnabled
                                    && accountsProviders.downloadUserID(
                                        for: source.accountID, profileID: namespace
                                    ) == sourceUserID
                            }
                            guard permitted else { throw CancellationError() }
                        }
                        return try await EmbyOfflineAudioDownload.prepare(
                            source: source, authorize: authorize,
                            provider: {
                                try await authorize()
                                let current = await MainActor.run {
                                    accountsProviders.provider(forAccountID: source.accountID) as? JellyfinProvider
                                }
                                guard let current, current.kind == .emby else { throw AppError.unauthorized }
                                return current
                            },
                            resolve: { try await authenticatedHTTPResolver.resolve($0) },
                            updateSource: updateSource
                        )
                    }
                    if let silo = provider as? SiloProvider {
                        do {
                            return try await SiloOfflineDownload.prepare(
                                provider: silo, source: source, updateSource: updateSource)
                        } catch let error as AppError {
                            throw PlozziOSDownloadError.nativeServer(error.userMessage)
                        }
                    }
                    return try await ManagedDownloadResolution.prepare(
                        source: source, provider: provider, resolve: { try await authenticatedHTTPResolver.resolve($0) },
                        updateSource: updateSource, updatePreparationProgress: updatePreparationProgress
                    )
                },
                saveSubtitles: { record, destination, policy in
                    guard let accountID = record.managedHTTPSource?.accountID ?? record.directShareSource?.accountID,
                          let userID = record.snapshot.sourceUserID else { throw CancellationError() }
                    let authorize: @Sendable () async throws -> Void = {
                        try Task.checkCancellation()
                        let authorized = await MainActor.run {
                            !OfflineMode.shared.isEnabled
                                && accountsProviders.downloadUserID(for: accountID, profileID: namespace) == userID
                        }
                        guard authorized else { throw CancellationError() }
                    }
                    try await authorize()
                    let provider = await MainActor.run { accountsProviders.provider(forAccountID: accountID) }
                    guard let provider else { throw AppError.unauthorized }
                    return try await PlozziOSOfflineSubtitles.save(
                        record: record, destination: destination, policy: policy, provider: provider,
                        authorize: authorize, resolve: { try await authenticatedHTTPResolver.resolve($0) }
                    )
                },
                managedRemoval: { source in
                    guard source.provider == .silo, let saved = source.preparationReference,
                          saved.queueIdentifier.hasPrefix("silo:"),
                          let revision = Int(saved.queueIdentifier.dropFirst(5)) else { throw AppError.invalidResponse }
                    let provider = await MainActor.run {
                        accountsProviders.provider(forAccountID: source.accountID) as? SiloProvider
                    }
                    guard let provider else { throw AppError.unauthorized }
                    try await provider.removeDownload(.init(id: saved.itemIdentifier, revision: revision))
                },
                managedCompletion: { source, timestamp in
                    guard source.provider == .silo, let saved = source.preparationReference,
                          saved.queueIdentifier.hasPrefix("silo:"),
                          let revision = Int(saved.queueIdentifier.dropFirst(5)) else { throw AppError.invalidResponse }
                    let provider = await MainActor.run {
                        accountsProviders.provider(forAccountID: source.accountID) as? SiloProvider
                    }
                    guard let provider else { throw AppError.unauthorized }
                    try await provider.reportDownload(.init(id: saved.itemIdentifier, revision: revision),
                                                      status: "completed", at: timestamp)
                }
            )
            model.statusPresenter = statusPresenter
            return model
        } catch {
            return PlozziOSDownloadsModel(
                profileID: namespace,
                initializationError: error.localizedDescription
            )
        }
    }

    private func applyCosmetics(_ draft: ProfileDraft, name: String, to profile: inout Profile) {
        profile.name = name
        profile.avatarSymbol = draft.avatarSymbol
        profile.colorIndex = draft.colorIndex
        draft.applyAvatar(to: &profile)
    }

    func saveProfile(_ draft: ProfileDraft, isKids: Bool = false) {
        let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let id = draft.id {
            guard var profile = profiles.profiles.first(where: { $0.id == id }) else {
                return
            }
            applyCosmetics(draft, name: trimmed, to: &profile)
            // The editor sends empty membership to mean unchanged, not to disable every
            // account.
            profile.linkedAccountID = draft.linkedAccountID
            profile.plexHomeUserID = draft.plexHomeUserID
            profile.plexHomeUserName = draft.plexHomeUserName
            profile.plexHomeUserAccountID = draft.plexHomeUserAccountID
            profile.plexHomeUserRequiresPIN = draft.plexHomeUserRequiresPIN
            profile.plexHomeUserAvatarURL = draft.plexHomeUserAvatarURL
            profile.plexHomeUserBindings = draft.plexHomeUserBindings
            profiles.update(profile)
        } else {
            if isSettingsPresented {
                settingsSheet.pendingProfileCreation = (draft, isKids)
                return
            }
            let created = profiles.addAwaitingSetup(
                draft,
                isKids: isKids
            )
            guard (try? profiles.confirmPersistedProfile(created)) != nil else {
                accountError = .copy("Couldn’t save this profile. Try again.")
                return
            }
            // Claim setup before switching because the switch schedules a competing
            // resume of the same unfinished profile.
            profileOnboardingID = created.id
            performSelectProfile(created.id)
            // A yield lets navigation settle but cannot guarantee dismissal. Modal
            // creation must wait for Settings' onDismiss first.
            Task { @MainActor in
                await Task.yield()
                guard profileOnboardingID == created.id, profiles.activeProfileID == created.id else { return }
                showProfileSetupStep(initialProfileOnboardingStep)
            }
        }
    }

    func removeProfile(_ id: String) {
        universalWatchlistRetryScheduler = nil
        let previousActiveProfileID = profiles.activeProfileID
        let outgoingProfile = profiles.activeProfile
        removeMediaAliases(forProfileID: id)
        profiles.remove(id)
        if !profiles.profiles.contains(where: { $0.id == id }) { profileSetupCheckpoints.clear(for: id) }
        watchReconcilers[id] = nil
        if profiles.activeProfileID != previousActiveProfileID {
            if enforceActiveProfileLock(leaving: outgoingProfile) {
                reloadAccountsAndCrashContext()
                return
            }
            settings = PlozziOSSettingsModel(
                namespace: profiles.activeNamespace,
                allowsDiscovery: { [profiles] in !profiles.activeProfile.isKids },
                isSeerrConfigured: { [seerService] in seerService.isConfigured }
            )
            seriesTrackStore = SeriesTrackPreferenceStore(
                namespace: profiles.activeNamespace
            )
            versionPreferences = VersionPreferenceStore(
                namespace: profiles.activeNamespace
            )
            transitionDownloads(to: profiles.activeProfileID)
        }
        reloadAccountsAndCrashContext()
        if profiles.activeProfileID != previousActiveProfileID {
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }
        identityIndex.reset()
        identityIndex.warmIdentityIndex()
        drainWatchOutbox()
        Task { @MainActor in
            await updateTrackersForActiveProfile()
            await prepareUniversalWatchlist()
        }
        seerService.synchronizeProfile()
        Task { await seerService.setActiveProfile(namespace: profiles.activeNamespace) }
    }

    var activeSeerrRequestIdentity: SeerRequestIdentity {
        seerService.requestIdentity
    }

    var activeSeerrRequestActingName: String? {
        let identity = activeSeerrRequestIdentity
        guard identity.userID != nil,
              !identity.requiresRelink(to: seerService.serverIdentity) else {
            return nil
        }
        return seerService.requestAccountName
    }

    func setSeerrUser(_ user: SeerUser?, for profileID: String) {
        guard let profile = profiles.profiles.first(where: { $0.id == profileID }) else {
            return
        }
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
        profiles.update(
            profile.settingSeerrUser(
                id: user?.id,
                name: user?.name,
                avatarURL: user?.avatarURL?.absoluteString,
                serverIdentity: user?.serverIdentity
            )
        )
    }

    func disconnectSeerr() {
        seerService.disconnect()
    }

    func activeAccountIDs(for profileID: String) -> Set<String> {
        if profiles.activeProfileID == profileID {
            return accountsProviders.activeAccountIDs
        }
        return Set(accountsProviders.activeAccountIDs(forProfile: profileID))
    }

    func setAccount(_ accountID: String, enabled: Bool, for profileID: String) {
        do {
            try profiles.updateSourceMemberships(
                adding: enabled ? [accountID] : [], removing: enabled ? [] : [accountID], for: profileID
            )
        } catch {
            accountError = .diagnostic(error.localizedDescription)
            return
        }
        watchReconcilers[profileID] = nil
        if enabled {
            noteServerAwaitingIdentity(accountID, profileID: profileID)
        } else {
            resolveIdentityPrompt(for: accountID)
        }
        if profiles.activeProfileID == profileID {
            heroTrailerCache.removeAll()
            accountsProviders.refreshActiveAccountSelection()
            identityIndex.reset()
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.profiles.activeProfileID == profileID else { return }
                self.identityIndex.warmIdentityIndex()
                self.drainWatchOutbox()
            }
        }
    }

    @discardableResult
    func persist(_ sessions: [UserSession], activateIPTVAccount: Bool = false) -> Bool {
        guard let first = sessions.first else { return false }
        do {
            try accountsProviders.beginSourceAuthentication()
            let isFirstRun = try !isConnectingFirstProfileSource && accountsProviders.beginsFirstRun(adding: first.server.provider)
            var addedAccounts: [Account] = []
            var addedLiveTV = false
            var guideAccountIDs: [String] = []
            for session in sessions {
                let registration = try accountStore.registerAuthenticatedSession(session)
                let account = registration.account
                clearRemovalTombstone(for: account.id)
                accountsProviders.didAuthenticateLocally(accountID: account.id)
                if account.server.provider != .iptv || registration.previousAccount == nil || activateIPTVAccount {
                    try accountsProviders.connectAuthenticatedSource(account)
                    if account.server.provider == .iptv {
                        addedLiveTV = true
                        guideAccountIDs.append(account.id)
                    }
                }
                if !addedAccounts.contains(where: { $0.id == account.id }) {
                    addedAccounts.append(account)
                }
            }
            let completesAdditionalIdentity = pendingAdditionalUser.map { pending in
                addedAccounts.contains {
                    $0.server.provider.usesMediaBrowserAPI
                        && $0.server.identityKey == pending.serverKey
                }
            } ?? false
            accountError = nil
            if addedLiveTV { settings.navigation.showsLiveTV = true }
            reloadAccountsAndCrashContext()
            if completesAdditionalIdentity { pendingAdditionalUser = nil }
            for id in guideAccountIDs { guidePreparation.start(accountID: id) }
            identityIndex.warmIdentityIndex()
            if isFirstRun, let account = addedAccounts.first, account.server.provider != .plex {
                profiles.seedDefaultProfileIdentity(
                    name: account.userName,
                    avatarImageURL: account.avatarURL?.absoluteString,
                    photoSource: account.server.provider.suppliesProfilePhoto ? .init(accountID: account.id) : nil
                )
            }
            if !completesAdditionalIdentity {
                preparePostSignInOnboarding(
                    for: addedAccounts,
                    beginsFirstRun: isFirstRun && !addedAccounts.isEmpty
                )
            }
            return true
        } catch {
            PlozzLog.auth.error("Unable to save authenticated accounts")
            reloadAccountsAndCrashContext()
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
    }

    func beginAddingUser(on server: MediaServer) {
        pendingAdditionalUser = (
            serverKey: server.identityKey,
            profileID: profiles.activeProfileID
        )
        beginManagedServerPresentation()
    }

    @discardableResult
    func selectPlexUserDuringOnboarding(
        _ user: PlexHomeUser, addAllProfiles: Bool, profileChoices: [String: String] = [:]
    ) -> Bool {
        let setupOwner = profileSetupOwnsSourcePresentation ? profileOnboardingID : nil
        guard let pending = plexHomeUsers.pendingPlexUserSelection else { return false }
        if isConnectingFirstProfileSource, let setupOwner {
            let refs = profileSetupCheckpoints.stagedPlexAccounts(for: setupOwner)
            guard canRevisitSource,
                  Set(plexHomeUsers.stagedSetupAccounts(matching: refs, for: setupOwner).map(\.id)) == Set(pending.applyToAccountIDs)
            else { return false }
        }
        guard plexHomeUsers.selectOnboardingUser(user, addAllProfiles: addAllProfiles, profileChoices: profileChoices),
              let profileID = plexHomeUsers.importedOnboardingProfileID(for: user) else { return false }
        selectProfileForPlexOnboarding(profileID) { [weak self] in
            guard let self, plexHomeUsers.pendingPlexUserSelection?.id == pending.id,
                  plexHomeUsers.importedOnboardingProfileID(for: user) == profiles.activeProfileID else { return }
            if let setupOwner { profileSetupCheckpoints.clearStagedPlexAccounts(for: setupOwner) }
            finishPlexUserOnboarding(pending)
        }
        return true
    }

    func importPlexHomeProfilesDuringOnboarding(profileChoices: [String: String] = [:]) -> PlexHomeProfileImportResult {
        plexHomeUsers.importOnboardingProfiles(profileChoices: profileChoices)
    }

    private func finishPlexUserOnboarding(_ pending: PlexHomeUsersModel.PendingPlexUserSelection) {
        appliesPlexIdentityAfterLibrarySelection = true
        plexHomeUsers.clearUserSelection()
        if !pending.isFirstRun, profiles.activeProfile.needsSetup, !isConnectingFirstProfileSource {
            appliesPlexIdentityAfterLibrarySelection = false
            resumeProfileOnboardingIfNeeded()
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
            return
        }
        scheduleLibrarySelection(
            accountIDs: pending.applyToAccountIDs,
            beginsFirstRun: pending.isFirstRun
        )
    }

    func cancelPlexUserSelectionDuringOnboarding() {
        guard plexHomeUsers.pendingPlexUserSelection != nil else { return }
        plexHomeUsers.clearUserSelection()
        if pendingFirstRunStep == .plexUser { pendingFirstRunStep = nil }
    }

    func beginManagedServerPresentation() {
        plexHomeUsers.clearUserSelection()
        postAddPresentationGeneration &+= 1
        plexUserSelectionGeneration &+= 1
        queuedPlexUserSelection = nil
        queuedLibraryAccountIDs = nil
        queuedLibrarySelectionBeginsFirstRun = false
        isManagedServerPresentationActive = true
    }

    func finishManagedServerPresentation() {
        isManagedServerPresentationActive = false
        if let selection = queuedPlexUserSelection {
            queuedPlexUserSelection = nil
            if plexHomeUsers.presentPreparedUserSelection(selection), selection.isFirstRun { pendingFirstRunStep = .plexUser }
        } else if let accountIDs = queuedLibraryAccountIDs {
            let beginsFirstRun = queuedLibrarySelectionBeginsFirstRun
            queuedLibraryAccountIDs = nil
            queuedLibrarySelectionBeginsFirstRun = false
            if queuedLibraryProfileGeneration == profiles.selectionGeneration {
                scheduleLibrarySelection(accountIDs: accountIDs, beginsFirstRun: beginsFirstRun)
            }
            queuedLibraryProfileGeneration = nil
        }
        pendingAdditionalUser = nil
    }

    func completeLibrarySelection() {
        guard plexHomeUsers.pendingPlexPINRequest == nil else { return }
        if profileOnboardingStep == .source {
            guard isConnectingFirstProfileSource, let selection = pendingLibrarySelection,
                  permitsSourceSetup(generation: selection.profileGeneration) else { return }
            pendingLibrarySelection = nil
            appliesPlexIdentityAfterLibrarySelection = false
            guard allowsStandalonePlayback || !accountsProviders.activeAccountIDs.isDisjoint(with: selection.accountIDs) else { return }
            advanceProfileOnboarding(from: .source)
            return
        }
        pendingLibrarySelection = nil
        if beginsFirstRunAfterLibrarySelection {
            beginsFirstRunAfterLibrarySelection = false
            advanceFirstRunStep(to: .confirmProfile)
        } else if appliesPlexIdentityAfterLibrarySelection {
            appliesPlexIdentityAfterLibrarySelection = false
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }
    }

    func confirmFirstRunProfile() {
        advanceFirstRunStep(to: accounts.isEmpty && allowsStandalonePlayback ? .theme : .seerr)
    }

    func completeFirstRunSeerrSetup() {
        advanceFirstRunStep(to: .theme)
    }

    func finishFirstRunThemeSelection() {
        profiles.markFirstRunProfileSetupComplete()
        identityIndex.warmIdentityIndex()
        pendingFirstRunStep = nil
        if appliesPlexIdentityAfterLibrarySelection {
            appliesPlexIdentityAfterLibrarySelection = false
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }
        initialSetupRestoration.completeManualSetup(for: profiles.activeProfileID)
        continueManualICloudSetupIfReady()
    }

    private func preparePostSignInOnboarding(
        for accounts: [Account],
        beginsFirstRun: Bool,
        restoringPlexChoice: Bool = false
    ) {
        plexUserSelectionGeneration &+= 1
        let generation = plexUserSelectionGeneration
        let plexAccounts = accounts.filter { $0.server.provider == .plex }
        let setupOwner = profileSetupOwnsSourcePresentation && canRevisitSource ? profileOnboardingID : nil
        guard let first = plexAccounts.first else {
            scheduleLibrarySelection(
                accountIDs: accounts.map(\.id),
                beginsFirstRun: beginsFirstRun
            )
            return
        }
        let intent: PlexHomeUsersModel.OnboardingIntent = isConnectingFirstProfileSource ? .profileSetup
            : isManagedServerPresentationActive ? .addSource : .restoreConnections
        let request = plexHomeUsers.beginOnboarding(accountIDs: plexAccounts.map(\.id), intent: intent)
        Task {
            do {
                let route = try await plexHomeUsers.prepareOnboarding(
                    request, isFirstRun: beginsFirstRun, requiresHomeSelection: restoringPlexChoice
                )
                guard generation == plexUserSelectionGeneration, plexHomeUsers.ownsOnboardingRequest(request) else { return }
                switch route {
                case .restored:
                    if let setupOwner {
                        profileSetupCheckpoints.clearStagedPlexAccounts(for: setupOwner)
                        scheduleLibrarySelection(accountIDs: plexAccounts.map(\.id))
                    }
                    plexHomeUsers.ensurePlexIdentityForActiveProfile()
                case .choose(let selection):
                    if let setupOwner {
                        let refs = Dictionary(uniqueKeysWithValues: accountsProviders.accounts.compactMap { account in
                            selection.applyToAccountIDs.contains(account.id)
                                ? (account.id, account.credentialRevision.rawValue.uuidString) : nil
                        })
                        profileSetupCheckpoints.stagePlexAccounts(refs, for: setupOwner)
                    }
                    schedulePlexUserSelection(selection)
                case .libraries(let ids):
                    if let setupOwner { profileSetupCheckpoints.clearStagedPlexAccounts(for: setupOwner) }
                    if beginsFirstRun {
                        profiles.seedDefaultProfileIdentity(name: first.userName, avatarImageURL: first.avatarURL?.absoluteString,
                                                            photoSource: .init(accountID: first.id))
                    }
                    scheduleLibrarySelection(accountIDs: ids, beginsFirstRun: beginsFirstRun)
                }
            } catch is CancellationError {
                return
            } catch {
                guard generation == plexUserSelectionGeneration, plexHomeUsers.ownsOnboardingRequest(request) else { return }
                accountError = .copy((error as? AppError ?? .serverUnreachable).userMessage)
            }
        }
    }

    func removeAccount(id: String) {
        let removedAccount = accountsProviders.accounts.first { $0.id == id }
        let shareAccountKey = mediaShareAccountService.mediaShareAccountKey(
            for: removedAccount
        )
        plexHomeUsers.preserveLegacyOrigins(beforeRemoving: [id])
        do {
            try accountStore.remove(id: id)
            plexHomeUsers.forgetAccount(id)
            // Withdraw persisted identity questions before reload starts import
            // preparation. A removed account can never answer them.
            profiles.withdrawIdentityQuestions(forAccount: id)
            reloadAccountsAndCrashContext()
            identityIndex.reset()
            identityIndex.warmIdentityIndex()
            guard !accountsProviders.accounts.contains(where: { $0.id == id }) else {
                return
            }
            if let removedAccount {
                mediaShareAccountService.retireCredential(for: removedAccount)
            }
            if let shareAccountKey {
                mediaShareAccountService.invalidate(shareAccountKey: shareAccountKey)
            }
            // Leaving the portable credential in iCloud Keychain lets auto-connect
            // restore a deliberately removed server.
            removePortableCredential(id)
            var pending = PendingSyncedServersStore()
            pending.ignore(id)
            accountError = nil
        } catch {
            accountError = .diagnostic(error.localizedDescription)
        }
    }

    @discardableResult
    func addNFSShare(
        host: String,
        port: Int?,
        exportPath: String,
        subpath: String = "",
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) -> Bool {
        do {
            let prepared = try mediaShareConfigurationService.prepareNFS(
                host: host,
                port: port,
                exportPath: exportPath,
                subpath: subpath,
                displayName: displayName,
                libraryConfiguration: libraryConfiguration
            )
            try accountsProviders.registerMediaShare(prepared, using: mediaShareConfigurationService)
            reloadAccountsAndCrashContext()
            identityIndex.warmIdentityIndex()
            preparePostShareOnboarding(prepared)
            accountError = nil
            return true
        } catch {
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func addSMBShare(
        host: String,
        port: Int?,
        share: String,
        username: String,
        password: String,
        displayName: String,
        subpath: String = "",
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) -> Bool {
        do {
            let prepared = try mediaShareConfigurationService.prepareSMB(
                host: host,
                port: port,
                share: share,
                username: username,
                password: password,
                displayName: displayName,
                subpath: subpath,
                libraryConfiguration: libraryConfiguration
            )
            try accountsProviders.registerMediaShare(prepared, using: mediaShareConfigurationService)
            reloadAccountsAndCrashContext()
            identityIndex.warmIdentityIndex()
            preparePostShareOnboarding(prepared)
            accountError = nil
            return true
        } catch {
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func addWebDAVShare(
        baseURL: URL,
        auth: MediaShareWebDAVAuth,
        trustPin: SHA256Fingerprint?,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) -> Bool {
        do {
            let prepared = try mediaShareConfigurationService.prepareWebDAV(
                baseURL: baseURL,
                auth: auth,
                trustPin: trustPin,
                displayName: displayName,
                libraryConfiguration: libraryConfiguration
            )
            try accountsProviders.registerMediaShare(prepared, using: mediaShareConfigurationService)
            reloadAccountsAndCrashContext()
            identityIndex.warmIdentityIndex()
            preparePostShareOnboarding(prepared)
            accountError = nil
            return true
        } catch {
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func addSFTPShare(
        host: String,
        port: Int?,
        path: String,
        username: String,
        password: String,
        hostKeyPin: SHA256Fingerprint,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) -> Bool {
        do {
            let prepared = try mediaShareConfigurationService.prepareSFTP(
                host: host,
                port: port,
                path: path,
                username: username,
                password: password,
                hostKeyPin: hostKeyPin,
                displayName: displayName,
                libraryConfiguration: libraryConfiguration
            )
            try accountsProviders.registerMediaShare(prepared, using: mediaShareConfigurationService)
            reloadAccountsAndCrashContext()
            identityIndex.warmIdentityIndex()
            preparePostShareOnboarding(prepared)
            accountError = nil
            return true
        } catch {
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
    }

    @discardableResult
    func addFTPShare(
        baseURL: URL,
        auth: MediaShareFTPAuth,
        displayName: String,
        libraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) -> Bool {
        do {
            let prepared = try mediaShareConfigurationService.prepareFTP(
                baseURL: baseURL,
                auth: auth,
                displayName: displayName,
                libraryConfiguration: libraryConfiguration
            )
            try accountsProviders.registerMediaShare(prepared, using: mediaShareConfigurationService)
            reloadAccountsAndCrashContext()
            identityIndex.warmIdentityIndex()
            preparePostShareOnboarding(prepared)
            accountError = nil
            return true
        } catch {
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
    }

    private func presentLibrarySelection(accountIDs: [String]) {
        let activeIDs = accountsProviders.activeAccountIDs
        let available = accountIDs.filter(activeIDs.contains)
        guard !available.isEmpty else {
            let wasFirstRun = beginsFirstRunAfterLibrarySelection
            beginsFirstRunAfterLibrarySelection = false
            appliesPlexIdentityAfterLibrarySelection = false
            if wasFirstRun { advanceFirstRunStep(to: .confirmProfile) }
            return
        }
        pendingLibrarySelection = PendingLibrarySelection(accountIDs: available, profileGeneration: profiles.selectionGeneration)
        if isConnectingFirstProfileSource {
            profileSetupCheckpoints.recordReached(.libraries, for: profiles.activeProfileID)
        }
        if beginsFirstRunAfterLibrarySelection { pendingFirstRunStep = .libraries }
        plexHomeUsers.ensurePlexIdentityForActiveProfile()
    }

    private func preparePostShareOnboarding(
        _ prepared: PreparedMediaShareAccount
    ) {
        guard prepared.previousAccount == nil || isConnectingFirstProfileSource else { return }
        let beginsFirstRun = !isConnectingFirstProfileSource && accountsProviders.accounts.count == 1
            && !profiles.firstRunProfileSetupComplete
        if beginsFirstRun {
            profiles.seedDefaultProfileIdentity(
                name: prepared.session.userName,
                avatarImageURL: prepared.session.avatarURL?.absoluteString
            )
        }

        scheduleLibrarySelection(
            accountIDs: [prepared.account.id],
            beginsFirstRun: beginsFirstRun
        )
    }

    private func advanceFirstRunStep(to step: FirstRunStep) {
        guard !profiles.firstRunProfileSetupComplete else { return }
        pendingFirstRunStep = step
    }

    private func scheduleFirstRunStep(_ step: FirstRunStep) {
        guard !profiles.firstRunProfileSetupComplete else { return }
        Task {
            await Task.yield()
            pendingFirstRunStep = step
        }
    }

    func clearFirstRunStepIfHouseholdSetUp() {
        if pendingFirstRunStep != nil, profiles.firstRunProfileSetupComplete {
            pendingFirstRunStep = nil
        }
    }

    private func schedulePlexUserSelection(
        _ selection: PlexHomeUsersModel.PendingPlexUserSelection
    ) {
        if isManagedServerPresentationActive {
            queuedPlexUserSelection = selection
        } else {
            guard plexHomeUsers.presentPreparedUserSelection(selection) else { return }
            if selection.isFirstRun { pendingFirstRunStep = .plexUser }
        }
    }

    private func scheduleLibrarySelection(
        accountIDs: [String],
        beginsFirstRun: Bool = false
    ) {
        guard !accountIDs.isEmpty else {
            if beginsFirstRun { advanceFirstRunStep(to: .confirmProfile) }
            return
        }
        beginsFirstRunAfterLibrarySelection = beginsFirstRun
        postAddPresentationGeneration &+= 1
        let generation = postAddPresentationGeneration
        let profileGeneration = profiles.selectionGeneration
        if isManagedServerPresentationActive {
            queuedLibraryAccountIDs = accountIDs
            queuedLibraryProfileGeneration = profileGeneration
            queuedLibrarySelectionBeginsFirstRun = beginsFirstRun
            return
        }
        Task {
            await Task.yield()
            guard generation == postAddPresentationGeneration, profiles.selectionGeneration == profileGeneration else { return }
            presentLibrarySelection(accountIDs: accountIDs)
        }
    }
}

private struct PlozziOSMediaShareArtworkCacheLifecycle:
    ShareLocalArtworkCacheLifecycle
{
    func setPreferredAccountKeys(_ accountKeys: Set<String>, revision: UInt64) async {
        await ArtworkImageCache.shared.setPreferredNetworkArtworkAccounts(
            accountKeys,
            revision: revision
        )
    }

    func setBackgroundWorkAllowed(_ allowed: Bool, revision: UInt64) async {
        await ArtworkImageCache.shared.setBackgroundWorkAllowed(
            allowed,
            revision: revision
        )
    }

    func purge(accountID: String) async {
        await ArtworkImageCache.shared.purgeNetworkArtwork(accountID: accountID)
    }

    func purge(accountID: String, credentialRevision: CredentialRevision) async {
        await ArtworkImageCache.shared.purgeNetworkArtwork(
            accountID: accountID,
            credentialRevision: credentialRevision
        )
    }
}
#endif
