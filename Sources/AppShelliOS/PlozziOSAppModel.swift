#if os(iOS)
import AniListService
import AppRuntime
import CoreModels
import CoreNetworking
import CoreSecureStore
import CoreUI
import CrashReporting
import EnginePlozzigen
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

    /// One scoped detail-snapshot cache per profile/account identity, memoized for
    /// the app's lifetime. The iOS detail pages previously used
    /// `DetailSnapshotCache.ephemeral`, so nothing they loaded was restored: every
    /// visit rebuilt the page instead of painting the cached hero/seasons.
    @ObservationIgnored private let detailCacheFactory = DetailSnapshotCacheFactory()
    @ObservationIgnored private var recentDetailArtwork: (scope: String, replay: ArtworkBitmapReplay)?
    let detailSchedules = PlozziOSDetailScheduleReplay()
    let homeWidgets: PlozziOSHomeWidgetPublisher

    /// The cache for the active profile and its current servers. Switching profile
    /// or Plex Home user switches scope, so one household member never restores
    /// another's cached page.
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

    /// Resolve the active viewer once, so validation and both caches use the same identity.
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

    /// A manual switch hasn't changed the viewer yet. Keep the outgoing tabs
    /// behind the picker, but never use this to authorize content or a new shell.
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

    /// Call only after a user-requested playlist/free-channel setup succeeds.
    /// Records admission and reveals Live TV without changing the current destination.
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

    /// Every screen of the post-sign-in first-run sequence, in order.
    ///
    /// One enum drives the whole flow so it can live in a SINGLE presentation:
    /// the Plex-user and library steps used to be their own sheets, so handing
    /// off between them dismissed to Home and re-presented. Outside first run
    /// those two screens still present individually (adding a server later is
    /// not a flow), which is why the model only populates this while first-run
    /// setup is actually running.
    enum FirstRunStep: String, Identifiable, CaseIterable {
        case plexUser
        case libraries
        case confirmProfile
        case seerr
        case theme

        var id: Self { self }

        /// Drives the direction of the in-flow transition.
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
        return NavigationRailPlan.browsableLibraries(settings.navigation.contentLibraries).filter {
            accountIDs.contains($0.accountID)
                && settings.homeVisibility.isEnabled($0.key)
                && !$0.isRetiredCollectionShortcut
                && (downloadedLibraries?.contains($0.accountID + "|" + $0.library.id) ?? true)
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
    /// Generic durable title identity for Plozz-owned profile state.
    let mediaAliasLedger: MediaAliasLedgerModel
    let transientStatusPresenter = TransientStatusPresenter()
    let universalWatchlist: WatchlistModel
    let runtimeFeatureFlags: RuntimeFeatureFlags
    /// Cross-device Sync & Setup (feature-flagged; OFF by default).
    let syncSetup: SyncSetupService

    /// CloudKit "Stage 1" auto-sync of the NON-SECRET household config across this
    /// Apple ID's devices, multiplexed with the durable media identity/state channel
    /// onto the SAME `CKSyncEngine` (Apple permits exactly one active engine per
    /// private database — see `CloudConfigSyncService`'s multiplexing doc comment).
    /// Lazily built so its config<->apply closures can capture `self`. Gated on
    /// `SyncSetupFeatureFlag`; a no-op until enabled. See
    /// `PlozziOSAppModel+CloudSync`.
    @ObservationIgnored
    private(set) lazy var cloudSync: CloudConfigSyncService? = Self.makeCloudSync(for: self)

    #if DEBUG
    /// Replaces only the remote request in hosted tests; local erasure and the
    /// profile/parental authorization checks still execute in the real entry point.
    @ObservationIgnored
    var cloudServerErasureForTesting: (@MainActor @Sendable () async -> CloudSyncRecoveryResult)?
    #endif

    @ObservationIgnored
    private(set) lazy var liveTVPortableSync: LiveTVPortableSyncBridge? =
        Self.makeLiveTVPortableSync(profiles: profiles)
    @ObservationIgnored
    var liveTVPortableSyncLifecycle: LiveTVPortableSyncLifecycle?

    /// Debounces bursts of local config edits into a single cloud publish.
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

    /// A same-Apple-ID device is asking to be set up; drives a one-tap source-side
    /// confirmation before any credential is pushed (nil = no pending offer).
    var pendingSyncSetupOffer: SyncPairingRendezvous?

    /// Servers synced from other devices that this device isn't signed into yet — shown
    /// so the user can sign in / pair to use them here (parity with tvOS).
    var pendingSyncedServerCandidates: [SyncedAccountDescriptor] = []
    var pendingSyncedServers: [SyncedAccountDescriptor] {
        accountsProviders.scopedSetupDescriptors(pendingSyncedServerCandidates)
    }

    /// A newly-synced server from another device, queued for a one-time "set it up
    /// here?" prompt (nil = nothing to prompt). Nudged only once per server; drives the
    /// root alert. Parity with tvOS `cloudSyncUI.pendingServerPrompt`.
    var pendingSyncedServerPrompt: SyncedAccountDescriptor?

    /// Offers the user declined this session, so they aren't re-prompted.
    @ObservationIgnored
    var dismissedSyncSetupOfferKeys: Set<String> = []

    /// Observable CloudKit sync status for the Sync & Setup page.
    let cloudSyncStatus = CloudSyncStatus()
    let initialSetupRestoration = InitialSetupRestoration()

    /// Persist a setup received over pairing: create accounts from the descriptors,
    /// store their transferred tokens in the Keychain, and refresh providers so the
    /// device is immediately signed in (no native sign-in needed).
    ///
    /// - Parameter restrictToAccountID: when set (a per-server "set up with other
    ///   device" request), ONLY that account is applied and no profiles/settings are
    ///   imported — even if the source sent the whole household (e.g. an older source,
    ///   or a manual QR/code pairing that couldn't carry the request). This makes the
    ///   receiver the source of truth for its own intent, so a single-server request
    ///   can never silently sign the device into servers it didn't ask for.
    @discardableResult
    func applyReceivedSetup(
        _ received: SyncSetupService.ReceivedSetup,
        restrictToAccountID: String? = nil
    ) -> SyncSetupService.ApplyOutcome {
        // Captured BEFORE markFirstRunProfileSetupComplete below: whether this
        // receiver had already completed setup (used to guard its own default
        // profile from being clobbered by the incoming default).
        let receiverWasConfigured = profiles.firstRunProfileSetupComplete
        var pendingStore = PendingSyncedServersStore()
        received.retainPendingServers(in: &pendingStore, restrictToAccountID: restrictToAccountID)
        // Per-server request → never import profiles (the user only wanted one server).
        let incomingProfiles = restrictToAccountID == nil ? received.config.profiles.map(\.profile) : []
        if !incomingProfiles.isEmpty {
            profiles.importProfiles(incomingProfiles)
        }
        // Reinstall each transferred profile's per-profile settings under the
        // matching namespace on this device (default profile → nil namespace). Skipped
        // entirely for a per-server request (no profiles come along).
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
        // Household-wide, so not gated on any per-account authorization — it rides
        // the bundle the user already approved.
        if let seerr = received.secrets?.seerr {
            Self.installSeerrSecretIfAbsent(seerr)
            if restrictToAccountID == nil, let url = URL(string: seerr.baseURL) {
                do {
                    try Self.seerrAccountConnectionStore().importLegacyIfAbsent(
                        SeerConnection(baseURL: url, apiKey: seerr.apiKey), profiles: incomingProfiles
                    )
                } catch { PlozzLog.auth.error("Seerr legacy pairing could not restore profile connections") }
            }
            // The service cached its config at init; reload so a connection that
            // arrived with this pairing is live now, not after the next launch.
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
        // Track credentialed accounts we ATTEMPT (expected to sign in without a tap)
        // vs those that actually persisted, so the caller can gate success and
        // surface any that failed. Intentional skips (device-local SSH key, no URL)
        // are NOT counted as expected — they were never going to work here.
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
                // Media share: rebuild the account + reinstall its credential envelope.
                guard let baseURL = desc.candidateBaseURLs.first else {
                    PlozzLog.auth.error("Sync setup: share \(desc.id) has no reachable URL — skipping (re-add it on this device)")
                    continue
                }
                guard let envelope = try? MediaShareCredentialCodec.decodeVersioned(share.credentialEnvelope) else {
                    PlozzLog.auth.error("Sync setup: share \(desc.id) credential envelope failed to decode — skipping")
                    continue
                }
                if case .generatedKey = envelope.authentication {
                    // Defense in depth: an older sender may still ship a generated-key
                    // envelope whose SSH key never travelled. Don't claim success —
                    // leave it for manual re-add (not counted as an expected success).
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
        // Transactional gate: if we were meant to sign accounts in but NONE stuck,
        // don't declare setup complete — leave the device in onboarding so the
        // caller can show an error and the user can retry. Profiles already imported
        // are harmless and idempotent on retry.
        if outcome.isTotalCredentialFailure {
            reloadAccountsAndCrashContext()
            PlozzLog.auth.error("Sync setup: all \(expected) credentialed account(s) failed to persist — not completing setup")
            return outcome
        }
        // Apply each transferred profile's explicit server membership (which
        // accounts it watches). Filter to accounts present in this transfer, and
        // don't clobber a configured receiver's own default-profile choice — the
        // same guard importProfiles uses so a "bring my setup here" transfer never
        // rewrites an existing device's default.
        let receivedAccountIDs = Set(received.config.accounts.map(\.id))
        for (pid, ids) in (restrictToAccountID == nil ? received.config.profileMemberships : [:]) {
            guard profiles.profiles.contains(where: { $0.id == pid }) else { continue }
            if pid == ProfileStore.defaultProfileID, receiverWasConfigured { continue }
            let usable = ids.filter { receivedAccountIDs.contains($0) }
            profiles.setActiveAccountIDs(usable, for: pid)
        }
        // Mirror the tvOS receiver: complete first-run so the app never bounces
        // back to onboarding, refresh providers + identity index, and republish
        // presence.
        profiles.markFirstRunProfileSetupComplete()
        reloadAccountsAndCrashContext()
        identityIndex.warmIdentityIndex()
        // Rebuild the active profile's settings model so freshly-applied
        // preferences take effect immediately.
        selectProfile(profiles.activeProfileID)
        // Pairing is an explicit consent to share this household, so turn on
        // cross-device CloudKit sync (idempotent; a no-op if already on).
        setSyncSetupEnabled(true)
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
    /// Household-wide metadata provider roles/order override (mirrors tvOS `AppState`).
    /// App-wide like the enrichment pipeline itself, so created once.
    let metadataProviderSettingsModel = MetadataProviderSettingsModel()
    /// Household-wide metadata/artwork cache byte budgets. Device-level, created once.
    let cacheBudgetSettingsModel = CacheBudgetSettingsModel()
    /// Household-wide optional user-supplied TMDB API key (bring-your-own-key). Stored
    /// in the same `com.plozz.app.household` Keychain service as tvOS so the key matches
    /// across platforms.
    let tmdbUserKeyModel: TMDBUserKeyModel
    let shareScanStatus: ShareScanStatusModel
    let seerService: SeerService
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
    /// Drives the app to a named screen for an automated capture run. Inert unless
    /// the capture environment seeded this launch — see ``PlozziOSScreenshotSeed``.
    let screenshotDirector = PlozziOSScreenshotDirector()
    /// A pairing invite captured from a Sync & Setup universal link
    /// (`https://plozz.app/pair#…`). The invite type selects receiving from a TV
    /// or the existing send flow; either direction requires its own confirmation.
    var pendingPairingInvite: String?
    @ObservationIgnored
    private(set) var plexHomeUsers: PlexHomeUsersModel!
    @ObservationIgnored
    private(set) lazy var mediaItemActionHandler: any MediaItemActionHandling =
        MediaItemActionCoordinator(
            providerResolver: { [unowned self] accountID in
                accountID.flatMap {
                    self.accountsProviders.provider(forAccountID: $0)
                } ?? self.accountsProviders.primaryProvider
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
            // Downloads are an iOS/iPadOS capability, so only this shell supplies
            // them; tvOS omits both closures and the catalog offers no download
            // actions there. Reads the registry synchronously (it's already loaded
            // in memory) so the menu can be built without awaiting.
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
            makeWatchlistFailureFeedback: { [unowned self] in self.makeLibraryActionFeedback(onCompletion: .error) }
        )

    /// Internal (not private) so the KeychainSync extension in another file can read
    /// tokens / add accounts for iCloud-Keychain auto-connect.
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
        // Forced when the profile we'd restore is locked, so its content never
        // renders behind the PIN prompt — the unlock then runs through the
        // ordinary `selectProfile(_:)` gate with the picker behind it.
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
        let traktService = TraktServiceFactory.make(namespace: trackerNamespace)
        let simklService = SimklServiceFactory.make(namespace: trackerNamespace)
        let wetrakrService = WetrakrServiceFactory.make(namespace: trackerNamespace)
        let anilistService = AniListServiceFactory.make(namespace: trackerNamespace)
        let malService = MALServiceFactory.make(namespace: trackerNamespace)
        self.accountStore = accountStore
        self.profiles = profiles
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
        // A Kids Profile with no mapped Seerr user would otherwise request as the
        // unrestricted admin. Wired as a live closure so it always reflects the
        // CURRENT profile — see `SeerService.refusesAdminRequests`.
        seerService.refusesAdminRequests = { [weak profiles] in
            guard let profiles else { return false }
            return profiles.activeProfile.isKids && profiles.enforcesKidsRestrictions
        }
        self.traktService = traktService
        self.simklService = simklService
        self.wetrakrService = wetrakrService
        self.mdbListService = MDBListServiceFactory.make(namespace: trackerNamespace)
        self.publicMetaDBService = PublicMetaDBService(namespace: trackerNamespace)
        self.ratingsProvider = RatingsServiceFactory.make()
        self.anilistService = anilistService
        self.malService = malService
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
                // UIDevice.name is a generic model name on iOS 16+ without a special
                // entitlement, so recover the owner-given name from the host name
                // ("Brando's iPad" → host "Brandos-iPad") the same way tvOS does.
                // Non-blocking: never reads ProcessInfo.hostName on the main thread
                // (that reverse-DNS call hangs launch + prompts for local network).
                DeviceDisplayName.current(fallback: UIDevice.current.name)
            },
            isConfigured: { !accountsProviders.accounts.isEmpty },
            configProvider: {
                let memberships = try profiles.confirmedAccountMemberships()
                return .init(
                    accounts: accountsProviders.accounts,
                    profiles: profiles.profiles,
                    profileSettings: profiles.profiles.map { p in
                        ProfileSettingsSnapshot(
                            profileID: p.id,
                            entries: ProfileSettingsTransfer.capture(
                                namespace: p.settingsNamespace(isDefault: profiles.isDefault(p))
                            )
                        )
                    },
                    // Carry each profile's EXPLICIT server-membership choice (only
                    // profiles that chose one; a profile that never chose is absent,
                    // preserving the unset/empty/subset tri-state on the receiver).
                    profileMemberships: memberships
                )
            },
            secretsProvider: { [accountsProviders, accountStore] in
                PlozziOSAppModel.buildSecretsBundle(accounts: accountsProviders.accounts, accountStore: accountStore)
            }
        )
        // Keep the non-secret presence beacon fresh for same-Apple-ID devices.
        self.syncSetup.publishPresence()
        self.plexHomeUsers = PlexHomeUsersModel(
            accountsProviders: accountsProviders,
            profilesModel: profiles,
            runtimeFeatureFlags: runtimeFeatureFlags,
            switchProfile: { [weak self] profileID in
                self?.selectProfile(profileID)
            },
            // Same seam as tvOS: watching as someone else changes whose library,
            // watch state and watchlist this is, without moving the profile or
            // the account set, so nothing else asks anything to reload.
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
        }
        // Self-heal any stale server names (shared path with tvOS).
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
        // Ordered: the import reads whatever credentials the trackers hold, so
        // it must not start until they point at THIS profile — otherwise it
        // writes the previous profile's watchlist into this one.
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

        // Bring up CloudKit config auto-sync (no-op unless the Sync & Setup flag is
        // on) and start observing local config changes to publish them.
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

    /// Set setup and navigation intent before publishing admission so the root
    /// can mount the right destination without an intermediate Home screen.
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
            providerForAccountID: {
                accountsProviders.provider(forAccountID: $0)
            },
            authenticatedHTTPResolver: authenticatedHTTPResolver
        )
        guard !Task.isCancelled else { return nil }

        // A session grant belongs to one player; even a short TTL outlives a stop.
        if let source, !source.isCacheable { return source }
        // Other signed playback URLs can expire, so positive entries stay short-lived.
        // Negative entries use an even shorter TTL so a newly-added trailer appears
        // without requiring an app restart.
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
            // UIKit documents background-task expiration handlers as main-thread
            // callbacks. Run inline so the assertion is ended in that callback,
            // rather than relying on another task that may not be scheduled.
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

    /// Media-share account ids signed in on this device. Scopes the Settings
    /// status header so a removed share's late scanner event can't leave a ghost
    /// row. Deliberately NOT the busy states themselves: the header does that
    /// (high-frequency) lookup in its own body so progress ticks can't invalidate
    /// the whole Settings page.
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

    /// Handle an incoming URL (custom scheme or universal link). Returns true if it
    /// was a recognized Sync & Setup pairing link and has been captured for
    /// presentation via `pendingPairingInvite`.
    @discardableResult
    func handleIncomingURL(_ url: URL) -> Bool {
        guard SyncPairingInvite.decode(url.absoluteString) != nil
            || SyncSetupSourceInvite.decode(url.absoluteString) != nil else { return false }
        // Following a pairing link sends this household's servers, profiles and
        // credentials to the device that produced it, and that device opens in a
        // grown-up profile — so it's withheld inside an enforced Kids Profile.
        guard !managementRequiresParentalPIN else { return false }
        pendingPairingInvite = url.absoluteString
        return true
    }

    /// Debug-only: clear all accounts + profiles so the app returns to the
    /// first-run / onboarding empty state (used to test Sync & Setup receive).
    @discardableResult
    func resetToFirstRunForDebugging(afterSyncErasure: Bool = false) -> Bool {
        do {
            try accountStore.clearAll()
        } catch {
            PlozzLog.auth.error("First-run reset could not remove every account")
            accountError = .diagnostic(error.localizedDescription)
            return false
        }
        // Clear cross-device sync state too, so a debug reset is a truly clean slate
        // for re-testing "new server from another device": pull each account's
        // iCloud-Keychain portable credential (stops auto-connect) and wipe the
        // pending/ignored/prompted bookkeeping for synced servers.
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
        // Bypass the lock gate deliberately: this is the debug "reset to first
        // run" path and it has just wiped the profiles back to a pristine default.
        performSelectProfile(profiles.activeProfileID)
        return true
    }

    /// Everything guarding entry to a profile, in ONE observable property.
    ///
    /// These four are only ever meaningful together — an error without a pending
    /// switch is nonsense, and "the launch picker is satisfied" is the same
    /// question as "did a gated switch complete" — and this model is already over
    /// the observable-fan-out ceiling, so the feature is one property rather than
    /// four. The read-only accessors below keep the call sites reading plainly.
    private(set) var gate = ProfileGate()

    /// The state guarding entry to a profile. See `gate`.
    struct ProfileGate {
        /// A profile waiting on its PIN before it can be opened, or `nil`.
        var lockedSwitch: ParentalSwitchRequest?
        /// A switch out of a Kids Profile, held until the Parental PIN is entered.
        var parentalSwitch: ParentalSwitchRequest?
        /// The enforced Kids Profile the device was moved OUT of without anyone
        /// asking — a local or synced deletion re-points the active profile on
        /// its own. Held until the Parental PIN clears it; see the tvOS twin.
        var parentalFallThrough: Profile?
        /// Whether the launch picker has been satisfied by a switch that actually
        /// completed. See `performSelectProfile`.
        var didCompleteLaunchSelection = false
        var inlinePlexPINRequest: PlexHomeUsersModel.PlexPINRequest?
    }

    /// `PlozziOSRootView` presents the profile-lock PIN screen off this.
    var lockedSwitch: ParentalSwitchRequest? { gate.lockedSwitch }
    /// `PlozziOSRootView` presents the Parental PIN screen off this.
    var parentalSwitch: ParentalSwitchRequest? { gate.parentalSwitch }
    var parentalFallThrough: Profile? { gate.parentalFallThrough }
    var didCompleteLaunchProfileSelection: Bool { gate.didCompleteLaunchSelection }

    /// Whether profile management (add/edit) must be withheld right now: the
    /// household policy plus the fall-through hold.
    var managementRequiresParentalPIN: Bool {
        profiles.managementRequiresParentalPIN || gate.parentalFallThrough != nil
    }
    /// Where a newly created profile is in its setup sequence.
    ///
    /// An explicit sequence rather than a handful of overlapping optionals: the
    /// steps are ordered, only one is ever on screen, and "which comes next" is a
    /// single `switch` instead of an invariant spread across five booleans.
    typealias ProfileOnboardingStep = ProfileSetupCheckpoint
    private let profileSetupCheckpoints: ProfileSetupCheckpointStore

    /// Which screen puts the setup sequence on screen.
    ///
    /// Settings owns setup while its sheet is visible; otherwise the root does.
    /// New-profile creation first dismisses Settings so activation can rebuild
    /// the profile-scoped shell without discarding the setup presenter.
    enum ProfileOnboardingOrigin {
        case settings
        case launch
    }

    /// Settings retains the creation request until its sheet finishes dismissing.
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

    /// The exact request owned by an on-screen Plex user chooser, not another modal.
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

    /// DERIVED from what's actually on screen rather than recorded when the flow
    /// starts. A stored origin has to be written by whoever begins the sequence,
    /// and the resume path — which can begin it too, from either place — had no
    /// way to know which it was; it guessed `.launch`, so resuming an unfinished
    /// profile from Settings asked the covered root to present and the cover
    /// silently never appeared, with the step left set so nothing retried.
    var profileOnboardingOrigin: ProfileOnboardingOrigin {
        isSettingsPresented ? .settings : .launch
    }

    /// Whether `origin` should present the sequence right now.
    func isPresentingProfileOnboarding(from origin: ProfileOnboardingOrigin) -> Bool {
        profileOnboardingStep != nil && profileOnboardingOrigin == origin
    }

    /// The setup step currently being presented, if any.
    private(set) var profileOnboardingStep: ProfileOnboardingStep?
    @ObservationIgnored private(set) var profileSetupVisit = UUID()
    /// The profile being set up. Held by ID, not by value: the record changes
    /// underneath us as each step writes to it.
    private(set) var profileOnboardingID: String?
    /// Additional identity being added from this profile's "Watching as" page.
    private var pendingAdditionalUser: (serverKey: String, profileID: String)?

    /// The profile the sequence is currently about, read live.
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
        // Never allow an outstanding Plex roster lookup to reopen a dismissed step.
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

    /// Re-presents setup for a profile that never finished it.
    ///
    /// The gate is PERSISTED, so quitting mid-setup leaves it set — and a profile
    /// stuck behind it never imports a watchlist at all, silently and forever.
    /// Resuming asks the question that was never answered: importing anyway is
    /// the leak the gate exists to prevent, and clearing it without asking is the
    /// same thing by another route.
    func resumeProfileOnboardingIfNeeded(manualICloudSetup: Bool = false) {
        // Creation claims the ID before switching, then yields for navigation.
        // Its switch also schedules a resume; that must not take over the flow
        // before creation publishes the first step.
        guard !mustChooseProfile, !requiresLaunchProfileSelection || didCompleteLaunchProfileSelection,
              !activeProfileNeedsUnlock, parentalSwitch == nil, lockedSwitch == nil,
              profileOnboardingStep == nil, profileOnboardingID == nil,
              pendingFirstRunStep == nil, plexHomeUsers.pendingPlexUserSelection == nil,
              plexHomeUsers.pendingPlexPINRequest == nil,
              pendingLibrarySelection == nil else { return }
        let checkpoint = profileSetupCheckpoints.firstUnfinished(for: profiles.activeProfileID)
        guard profiles.activeProfile.needsSetup || checkpoint != nil || manualICloudSetup else { return }
        profileOnboardingID = profiles.activeProfileID
        // A progress marker is not authority to skip an outstanding membership decision.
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

    /// Advances to the next setup step, releasing the watchlist import when the
    /// server/identity step is finished.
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
            // Only NOW — with this profile's servers and identity settled — is an
            // import meaningful. Until `finishSetup` clears the gate the profile
            // holds every server it inherited, and importing against that pulls
            // the household's aggregate watchlist into it.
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

    /// Dismissal pauses the sequence; only deliberate forward navigation finishes a step.
    func cancelProfileOnboarding() {
        guard let step = profileOnboardingStep else { return }
        pauseProfileSetup(from: step, generation: profiles.selectionGeneration)
    }

    /// The Plex account this profile has just enabled and not yet picked a user
    /// on. The Libraries screen presents the picker from this.
    ///
    /// Read from the PROFILE, not from memory: the question has to outlive a
    /// relaunch, because the enabled-but-unidentified server does. See
    /// `Profile.accountsAwaitingIdentity`.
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

    /// The import stays gated by the persisted question even when a profile
    /// picker or unlock screen must come first.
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

    /// Re-reads everything scoped to the Plex identity after "watching as"
    /// changes. See `AppState.refreshForPlexIdentityChange()` — the shells keep
    /// this in step deliberately.
    func refreshForPlexIdentityChange() {
        accountsProviders.reloadAccounts()
        transitionDownloads(to: profiles.activeProfileID)
        Task { [weak self] in
            await self?.ensureTrackersScopedToActiveProfile()
            await self?.prepareUniversalWatchlist()
        }
    }

    /// Clears the question once a user is chosen.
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
        // The import was deferred while this was outstanding; with the answer in
        // it can finally run, against the identity that was just chosen.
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

    /// Whether the profile that is already active is locked and unproven — the
    /// backstop for paths that make a profile active without going through
    /// `selectProfile(_:)` (a synced deletion re-pointing at `profiles.first`).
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

    /// Switches to `id`, unless its lock needs proof for this activation — in which case
    /// the PIN prompt is raised and nothing is re-scoped until it's satisfied.
    ///
    /// The lock rides the synced profile record, so a profile locked on the Apple
    /// TV arrives here locked too; without this gate it would open with one tap
    /// and the lock would be worthless.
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

    /// Presentation only. Don't start a Home-bound animation that a PIN or live Plex check
    /// would immediately reverse. An enabled binding can require verification even without a lock badge.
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
        // May you leave? Walking out of a Kids Profile needs the household
        // Parental PIN, and is checked before the target's own lock — same order
        // as tvOS, from the same shared policy on `ProfilesModel`.
        // The hold wins over `activeProfile`: after an involuntary fall-through
        // the active profile is already the grown-up one, so asking it whether we
        // may leave a Kids Profile answers "there is no Kids Profile here".
        if profiles.requiresParentalPIN(
            switchingFrom: gate.parentalFallThrough ?? profiles.activeProfile,
            to: target
        ) {
            gate.parentalSwitch = ParentalSwitchRequest(target: target)
            return
        }
        continueSelect(target)
    }

    /// The switch past the parental gate, still subject to the target's own lock.
    private func continueSelect(_ target: Profile) {
        if target.isLocked,
           target.id != profiles.activeProfileID || !profiles.isProfileUnlocked(target.id) {
            gate.lockedSwitch = ParentalSwitchRequest(target: target)
            return
        }
        performSelectProfile(target.id)
    }

    /// Checks `pin` against the household Parental PIN and lets the held switch
    /// continue. Deliberately not remembered for the run — see the tvOS twin.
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

    /// Abandons a held switch, leaving the child where they were.
    func cancelParentalSwitch() {
        plexOnboardingSelection = nil
        // Deliberately does NOT clear `parentalFallThrough`: cancelling a switch
        // the child never asked for must not hand them the profile they were
        // dropped into.
        gate.parentalSwitch = nil
    }

    /// Checks `pin` against the pending profile's lock, completing the held-back
    /// switch on a match.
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

    /// Abandons a pending unlock, leaving the active profile untouched.
    func cancelProfileLockPrompt() {
        plexOnboardingSelection = nil
        gate.lockedSwitch = nil
    }

    /// Sets or clears a profile's PIN gate, dropping any unlock credit the
    /// previous PIN granted.
    func setLock(_ lock: ProfileLock?, forProfile id: String) {
        guard var profile = profiles.profiles.first(where: { $0.id == id }) else { return }
        profile.replaceLock(with: lock)
        profiles.update(profile)
        // Drop any unlock the OLD PIN granted, then re-grant it when a new PIN
        // was just chosen: whoever typed it demonstrably knows it.
        profiles.forgetProfileUnlock(id)
        if lock != nil { profiles.noteProfileUnlocked(id) }
    }

    /// Whether a profile's PIN has been proved since the last profile change.
    func isUnlockedThisRun(_ id: String) -> Bool {
        profiles.isProfileUnlocked(id)
    }

    /// Records that a profile's PIN was proved outside `submitProfileLockPIN` —
    /// e.g. to edit it. Knowing the PIN is knowing the PIN.
    func noteUnlocked(_ id: String) {
        profiles.noteProfileUnlocked(id)
    }

    /// Marks a profile as restricted, or lifts the restriction.
    func setKidsProfile(_ isKids: Bool, forProfile id: String) {
        guard var profile = profiles.profiles.first(where: { $0.id == id }) else { return }
        profile.isKids = isKids
        profiles.update(profile)
    }

    /// Forces the profile picker with no way past it.
    ///
    /// The iOS counterpart of tvOS's non-cancelable `isChoosingProfile`. The PIN
    /// cover alone isn't a gate: it has a Cancel button, and cancelling it while
    /// a locked profile is already active simply reveals that profile. The picker
    /// behind it is what makes cancelling harmless — there's nothing to cancel
    /// *into*.
    private(set) var mustChooseProfile = false

    /// Raises the PIN gate if the profile that just became active is locked and
    /// unproven this run.
    ///
    /// `selectProfile(_:)` gates the deliberate route, but the store also
    /// re-points `activeProfileID` on its own — deleting the active profile falls
    /// through to whichever is left, and a deletion arriving over sync does the
    /// same with no user action at all. Landing that way skipped the gate
    /// entirely, so deleting a profile could drop you straight inside a locked
    /// one. The prompt has no "cancel into the profile" path: dismissing it
    /// returns to the picker.
    /// - Returns: `true` when the gate was raised, meaning the caller must NOT
    ///   go on to scope this profile in — applying its Plex identity or importing
    ///   its watchlist before anyone has proved the PIN is most of what the lock
    ///   is supposed to withhold.
    /// - Parameter leaving: the profile that was active before the fall-through,
    ///   when the caller knows it. A deleted Kids Profile drops the device into
    ///   whatever profile is left — a route out of the child's profile that never
    ///   passes `selectProfile`'s parental gate. The lock check below can't catch
    ///   it, because the whole point of the Parental PIN is that grown-up
    ///   profiles no longer need individual locks.
    @discardableResult
    func enforceActiveProfileLock(leaving outgoing: Profile? = nil) -> Bool {
        if let outgoing,
           profiles.requiresParentalPIN(switchingFrom: outgoing, to: profiles.activeProfile) {
            // Held for the whole episode, not just this call: `activeProfile` is
            // already the grown-up, so every predicate derived from it would
            // stand aside — including the picker's Add/Edit gate.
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
        // `select` NO-OPS for an id this device doesn't have — a peer can delete
        // a profile between the picker rendering and the tap, which is exactly
        // the fall-through case. Releasing the hold and lifting the forced picker
        // on a switch that never happened would leave the child in the grown-up
        // profile the gate exists to withhold, so everything below is conditional
        // on the switch having actually landed.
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
        // Past both gates, so the hold has done its job. Released here rather
        // than on PIN success so that switching into another Kids Profile (which
        // needs no PIN) also releases it.
        gate.parentalFallThrough = nil
        // The launch picker is satisfied by an ACTUAL switch, never by the tap
        // that merely asked for one: tapping a locked profile only raises its
        // PIN, so marking completion at the tap let a cancel fall straight
        // through into the profile the lock was protecting.
        gate.didCompleteLaunchSelection = true
        // Reached only past the lock gate, so this is where the forced picker
        // lifts: a profile has been chosen and proved.
        mustChooseProfile = false
        // Switching INTO a profile that never finished setup — abandoned here, or
        // created on another device and synced across — asks the question again
        // rather than leaving it permanently unable to import. Deferred by a
        // runloop turn for the same reason creation is: this can run from inside
        // a sheet that has to close first.
        if onboarding == nil {
            Task { @MainActor in
                await Task.yield()
                resumeProfileOnboardingIfNeeded()
            }
        }
        refreshActiveProfileConfiguration(deferPlexIdentity: onboarding != nil && lock?.matchesPlexPIN != true)
        onboarding?.onActivated()
    }

    func refreshActiveProfileSettings() {
        settings = PlozziOSSettingsModel(
            namespace: profiles.activeNamespace,
            retainingLocalSettingsFrom: settings,
            allowsDiscovery: { [profiles] in !profiles.activeProfile.isKids },
            isSeerrConfigured: { [seerService] in seerService.isConfigured }
        )
        seriesTrackStore = SeriesTrackPreferenceStore(
            namespace: profiles.activeNamespace
        )
        versionPreferences = VersionPreferenceStore(
            namespace: profiles.activeNamespace
        )
    }

    /// Reapply settings and reconcile sources without granting a new profile
    /// activation or discarding an unchanged Plex authentication in progress.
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
        // Ordered: the import reads whatever credentials the trackers hold, so
        // it must not start until they point at THIS profile — otherwise it
        // writes the previous profile's watchlist into this one.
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

    /// Re-points every tracker at the active profile's namespace.
    ///
    /// `async` rather than fire-and-forget: each `setActiveProfile` suspends, so
    /// a detached Task flipped the namespaces one at a time with real suspension
    /// points between them — long enough for the watchlist import to read a
    /// tracker still pointing at the previous profile and write its watchlist
    /// into the new one. See the matching note in `AppState`.
    /// The namespace every tracker is currently pointed at, once scoped.
    /// `.some(nil)` is a real value — the default profile uses a `nil` namespace.
    private var trackerScopedNamespace: String??

    /// See `UniversalWatchlistHost.ensureTrackersScopedToActiveProfile()`.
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
            // Drop the previous profile's catalog, consent and ratings even when
            // reconnecting the new profile's tracker has to wait for network.
            if publicMetaDBService.profileNamespace != namespace {
                trackerScopedNamespace = nil
                publicMetaDBService.selectProfile(namespace: namespace)
            }
            return
        }
        trackerProfileGeneration &+= 1
        let generation = trackerProfileGeneration
        if !trackersAreScopedToActiveProfile { trackerScopedNamespace = nil }
        guard generation == trackerProfileGeneration else { return }
        publicMetaDBService.selectProfile(namespace: namespace)
        await traktService.setActiveProfile(namespace: namespace)
        guard generation == trackerProfileGeneration else { return }
        await simklService.setActiveProfile(namespace: namespace)
        guard generation == trackerProfileGeneration else { return }
        await wetrakrService.setActiveProfile(namespace: namespace)
        guard generation == trackerProfileGeneration else { return }
        await mdbListService.setActiveProfile(namespace: namespace)
        guard generation == trackerProfileGeneration else { return }
        await publicMetaDBService.refreshStatus()
        guard generation == trackerProfileGeneration else { return }
        await anilistService.setActiveProfile(namespace: namespace)
        guard generation == trackerProfileGeneration else { return }
        await malService.setActiveProfile(namespace: namespace)
        guard generation == trackerProfileGeneration else { return }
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

    private func makeTrackerHistoryImport(
        _ tracker: any TrackerHistoryReading, purpose: TrackerHistoryImportSession.Purpose = .enrollment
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

    // History controllers are process-wide: one iPad window resigning active
    // must not stop sync while another is still foregrounded.
    private func refreshTrackerHistoryAdmission() {
        let allowed = applicationIsActive && !isOfflineMode && !isChangingOfflineMode
        guard allowed != accountsProviders.trackerHistorySyncIsForeground else { return }
        accountsProviders.setTrackerHistorySyncForeground(allowed)
        if allowed { Task { await synchronizeTrackerHistoryOnForeground() } }
    }

    func synchronizeTrackerHistoryOnForeground() async {
        guard accountsProviders.trackerHistorySyncIsForeground,
              trackersAreScopedToActiveProfile, allowsHomeContentAccess else { return }
        let scope = accountsProviders.watchMutationServerScope
        for tracker in historySyncReaders {
            guard !Task.isCancelled, accountsProviders.trackerHistorySyncIsForeground,
                  trackersAreScopedToActiveProfile, allowsHomeContentAccess,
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

    /// Kept by the presentation across teardown/episode handoff, never rebuilt
    /// from whichever profile is visible when a delayed callback arrives.
    struct PlaybackSession: Sendable {
        let profileID: String
        let namespace: String?
        let serverAuthorization: String
        let serverScope: WatchMutationServerScope
        let primaryAccountID: String?
        let initialSnapshot: IdentityIndexSnapshot
        let reconciler: WatchStateReconciler
        let downloads: PlozziOSDownloadsModel
        let scrobbler: PlozziOSTrackerScrobbler
        let trackerConnectionID: String?
        let mdbListAdmission: String?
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
            scrobbler: PlozziOSTrackerScrobbler(
                trakt: traktService.playbackScrobbler(),
                simkl: SimklServiceFactory.make(namespace: namespace).scrobbler,
                wetrakr: wetrakrService.playbackScrobbler(),
                anilist: AniListServiceFactory.make(namespace: namespace).scrobbler,
                mal: MALServiceFactory.make(namespace: namespace).scrobbler,
                mdbList: mdbListService.playbackScrobbler()
            ),
            trackerConnectionID: publicMetaDBService.profileNamespace == namespace
                ? publicMetaDBService.playbackConnectionID : nil,
            mdbListAdmission: mdbListService.historyActivationID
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
            mutation.trackerEdit = mdbListService.historyEdit(item: result.item, watched: true, at: result.reportedAt)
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
        guard session.trackerConnectionID != nil || session.mdbListAdmission != nil else { return }
        Task {
            await session.reconciler.reportPlaybackSample(sample, serverScope: session.serverScope,
                                                           publicMetaDB: session.trackerConnectionID,
                                                           mdbList: session.mdbListAdmission)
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
            // The eager identity index's known servers for this title. Without
            // it the fan-out only covers the item's own `sources`, so a title
            // reached from a Home row that only one server populated never gets
            // marked played on the OTHER servers that also have it — silent,
            // invisible data loss. tvOS has always passed this.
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

    /// Broadcast completion never owns an ordinary playback/resume session.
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
        let trakt = TraktServiceFactory.make(namespace: namespace).scrobbler
        let simkl = SimklServiceFactory.make(namespace: namespace).scrobbler
        let wetrakr = WetrakrServiceFactory.make(namespace: namespace).playbackScrobbler()
        let anilist = AniListServiceFactory.make(namespace: namespace).scrobbler
        let mal = MALServiceFactory.make(namespace: namespace).scrobbler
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
            applyTrakt: { intent in
                try await trakt.scrobbleResult(
                    item: intent.makeScrobbleItem(),
                    progress: intent.progress,
                    event: intent.playbackEvent
                )
            },
            applySimkl: { intent in
                try await simkl.scrobbleResult(
                    item: intent.makeScrobbleItem(),
                    progress: intent.progress,
                    event: .stop
                )
            },
            applyAniList: { intent in
                try await anilist.scrobbleResult(
                    item: intent.makeScrobbleItem(),
                    progress: intent.progress,
                    event: .stop
                )
            },
            applyMAL: { intent in
                try await mal.scrobbleResult(
                    item: intent.makeScrobbleItem(),
                    progress: intent.progress,
                    event: .stop
                )
            },
            trackerPlaybackAdmissions: {
                TrackerPlaybackAdmissions.capture(trakt: trakt, simkl: simkl, wetrakr: wetrakr, anilist: anilist, mal: mal)
            },
            wetrakrAccountIdentity: { wetrakr.accountIdentity },
            applyWetrakr: { intent, capturedAt, key, identity in
                try await wetrakr.recordWatch(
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
            },
            indexedSeriesSources: {
                [identitySnapshotStore = identityIndex.identitySnapshotStore]
                originSeries in
                identitySnapshotStore.current.sources(for: originSeries)
                    .filter { $0.kind == .series }
            },
            indexedSources: {
                [identitySnapshotStore = identityIndex.identitySnapshotStore]
                identities, kind, anchorTitle, anchorYear, rejectedSourceIDs in
                identitySnapshotStore.current.sources(
                    forIdentities: identities,
                    kind: kind,
                    anchorTitle: anchorTitle,
                    anchorYear: anchorYear,
                    rejectedSourceIDs: rejectedSourceIDs
                )
            },
            indexedAccountIDs: {
                [identitySnapshotStore = identityIndex.identitySnapshotStore] in
                identitySnapshotStore.current.indexedAccountIDs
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
            onTrackerHistoryChanged: { [weak self] in
                Task { @MainActor in
                    guard let self, self.profiles.activeProfileID == profileID else { return }
                    self.accountsProviders.trackerWatchHistory.requestRefresh()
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
        // Read current preferences at download preparation time, not a settings
        // model that a same-profile cloud update can replace.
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
                    let playback = try await provider.playbackInfo(
                        for: source.itemID,
                        mediaSourceID: source.mediaSourceID,
                        forceTranscode: source.quality != .original
                    )
                    if case .constrained(let constraint) = source.quality {
                        let streamURL: URL
                        if case .authenticatedHTTP(let locator) =
                            playback.playbackSource {
                            streamURL = try await authenticatedHTTPResolver.resolve(
                                locator
                            )
                        } else if let legacyURL = playback.streamURL {
                            streamURL = legacyURL
                        } else {
                            throw MediaTransportError.unsupportedCapability(
                                "This server did not provide an offline rendition."
                            )
                        }
                        guard
                              var components = URLComponents(
                                url: streamURL,
                                resolvingAgainstBaseURL: false
                              ) else {
                            throw MediaTransportError.unsupportedCapability(
                                "This server did not provide an offline rendition."
                            )
                        }
                        var items = components.queryItems ?? []
                        func setQueryItem(_ name: String, _ value: String) {
                            items.removeAll {
                                $0.name.caseInsensitiveCompare(name) == .orderedSame
                            }
                            items.append(URLQueryItem(name: name, value: value))
                        }
                        switch source.provider {
                        case .plex:
                            let audioStreamID = playback.audioTracks.first {
                                track in
                                source.preferredAudioLanguages.contains {
                                    preferred in
                                    Self.languagesMatch(
                                        preferred,
                                        track.language
                                    )
                                }
                            }?.id
                                ?? playback.audioTracks.first {
                                    $0.isDefault
                                }?.id
                                ?? playback.audioTracks.first?.id
                            let textSubtitleStreamID = playback.subtitleTracks
                                .first {
                                    $0.isDefault && !$0.isImageBasedSubtitle
                                }?.id
                                ?? playback.subtitleTracks.first {
                                    !$0.isImageBasedSubtitle
                                }?.id
                            guard let constrainedURL =
                                    PlexOfflineTranscodeURLBuilder.makeURL(
                                        from: streamURL,
                                        maximumVideoBitrateBps:
                                            constraint.maximumVideoBitrateBps,
                                        maximumHeight: constraint.maximumHeight,
                                        audioStreamID: audioStreamID,
                                        textSubtitleStreamID:
                                            textSubtitleStreamID,
                                        includesTextSubtitle:
                                            source.includesTextSubtitleTracks,
                                        includesAllAudioTracks:
                                            source.includesAllAudioTracks
                                    ) else {
                                throw MediaTransportError.unsupportedCapability(
                                    "This Plex server did not provide a compatible offline rendition."
                                )
                            }
                            return try await PlexOfflineDownloadQueue.prepare(
                                progressiveURL: constrainedURL,
                                source: source,
                                expectedDuration: playback.item.runtime,
                                expectedAudioLanguages: source.includesAllAudioTracks
                                    ? playback.audioTracks.map(\.language) : nil,
                                updateSource: updateSource,
                                updatePreparationProgress:
                                    updatePreparationProgress
                            )
                        case .jellyfin, .emby:
                            if let audioStreamID = playback.audioTracks.first(
                                where: { track in
                                    source.preferredAudioLanguages.contains {
                                        Self.languagesMatch(
                                            $0,
                                            track.language
                                        )
                                    }
                                }
                            )?.id {
                                setQueryItem(
                                    "AudioStreamIndex",
                                    String(audioStreamID)
                                )
                            }
                            setQueryItem(
                                "VideoBitrate",
                                String(constraint.maximumVideoBitrateBps)
                            )
                            setQueryItem(
                                "MaxHeight",
                                String(constraint.maximumHeight)
                            )
                        default:
                            throw MediaTransportError.unsupportedCapability(
                                "This server cannot create reduced-quality downloads."
                            )
                        }

                        components.queryItems = items
                        guard let constrainedURL = components.url else {
                            throw MediaTransportError.unsupportedCapability(
                                "The offline rendition URL was invalid."
                            )
                        }
                        return .init(
                            url: constrainedURL,
                            expectedDuration: playback.item.runtime,
                            cleanupURL: nil
                        )
                    }
                    guard case .authenticatedHTTP(let locator) =
                            playback.downloadableOriginalSource,
                          locator.deliveryMode == .directFile else {
                        throw MediaTransportError.unsupportedCapability(
                            "managed background download requires a direct file"
                        )
                    }
                    return .init(
                        url: try await authenticatedHTTPResolver.resolve(locator),
                        expectedDuration: playback.item.runtime,
                        cleanupURL: nil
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

    nonisolated private static func languagesMatch(
        _ preferred: String,
        _ candidate: String?
    ) -> Bool {
        LanguageMatch.matches(preferred, candidate)
    }

    private func applyCosmetics(_ draft: ProfileDraft, name: String, to profile: inout Profile) {
        profile.name = name
        profile.avatarSymbol = draft.avatarSymbol
        profile.colorIndex = draft.colorIndex
        draft.applyAvatar(to: &profile)
    }

    /// Creates or updates a profile from a shared `ProfileEditorView` draft —
    /// the single draft-based persistence path shared with tvOS. Cosmetic fields
    /// (name, avatar symbol/emoji/photo, colours) are written through; every
    /// non-cosmetic field (linked account, Plex Home bindings, Seerr identity,
    /// active-account subset) is preserved. A new profile starts without
    /// sources, is selected, and is handed to source setup.
    /// Settings-origin creation waits for the entire Settings sheet to dismiss:
    /// activating another profile rebuilds its presentation shell.
    /// - Parameter isKids: whether a NEWLY created profile is a Kids Profile.
    ///   Ignored when editing, where the flag is owned by the profile's own
    ///   settings page. Matches the tvOS picker, which has always been able to
    ///   create one directly.
    func saveProfile(_ draft: ProfileDraft, isKids: Bool = false) {
        let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let id = draft.id {
            guard var profile = profiles.profiles.first(where: { $0.id == id }) else {
                return
            }
            // Cosmetics from the editor…
            applyCosmetics(draft, name: trimmed, to: &profile)
            // …plus the preserved non-cosmetic fields the draft carried through
            // unchanged, so an edit never wipes Plex Home bindings / linked
            // accounts. Membership (`activeAccountIDs`) is intentionally NOT
            // touched here — the editor sends it empty to mean "leave alone."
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
            // Claimed BEFORE the switch: `performSelectProfile` schedules a
            // deferred resume, and this new profile does need setup, so without
            // the claim already in place that resume would take the flow over and
            // present it from the wrong place. See `resumeProfileOnboardingIfNeeded`.
            profileOnboardingID = created.id
            performSelectProfile(created.id)
            // Let navigation react to the profile switch before requesting setup.
            // Modal creation calls this only after Settings' onDismiss;
            // a runloop yield alone cannot wait for that dismissal.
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
            // Deleting the active profile falls the selection through to whatever
            // is left, which can be a LOCKED profile — a route into it that never
            // passes `selectProfile`'s gate. Stop here if so: re-scoping,
            // re-pointing the Plex identity and importing that profile's
            // watchlist is most of what the lock is meant to withhold, and doing
            // it first would mean the PIN only hid a profile that was already
            // open behind it.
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
        // Ordered: the import reads whatever credentials the trackers hold, so
        // it must not start until they point at THIS profile — otherwise it
        // writes the previous profile's watchlist into this one.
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
        // Keep server-bound profile mappings so reconnecting the same endpoint
        // restores them. A different endpoint is blocked until each is relinked.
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
        // Noted BEFORE the reload below, which schedules a watchlist import: the
        // whole point is that the import waits for the answer, and a note taken
        // after it has already been scheduled is too late.
        if enabled {
            noteServerAwaitingIdentity(accountID, profileID: profileID)
        } else {
            // Switched back off — there's nothing left to be anyone on, and an
            // unanswerable question would gate the import forever.
            resolveIdentityPrompt(for: accountID)
        }
        if profiles.activeProfileID == profileID {
            // The account set drives what's on screen, so this stays synchronous.
            heroTrailerCache.removeAll()
            accountsProviders.refreshActiveAccountSelection()
            identityIndex.reset()
            // Everything else is bookkeeping, and it was running in the same
            // turn as the toggle — blocking the main actor long enough that the
            // switch's own animation dropped frames and the expanding card
            // appeared to jump. Yield first so the UI settles, then catch up.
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
                // A (re)added server clears any household-removal tombstone for it.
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
            // Mirrors schedulePlexUserSelection: this drain path bypasses it,
            // so it has to enter the flow itself or the step would present as a
            // bare sheet outside the cover.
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
        // A dismissed add-user sheet must not make a later unrelated sign-in
        // auto-select itself for this profile.
        pendingAdditionalUser = nil
    }

    func completeLibrarySelection() {
        guard plexHomeUsers.pendingPlexPINRequest == nil else { return }
        if profileOnboardingStep == .source {
            guard isConnectingFirstProfileSource, let selection = pendingLibrarySelection,
                  permitsSourceSetup(generation: selection.profileGeneration) else { return }
            pendingLibrarySelection = nil
            appliesPlexIdentityAfterLibrarySelection = false
            // SMB roots can be turned off here. If none remain and a source
            // is required, dismiss Libraries back to the provider choices.
            guard allowsStandalonePlayback || !accountsProviders.activeAccountIDs.isDisjoint(with: selection.accountIDs) else { return }
            advanceProfileOnboarding(from: .source)
            return
        }
        pendingLibrarySelection = nil
        if beginsFirstRunAfterLibrarySelection {
            beginsFirstRunAfterLibrarySelection = false
            // Already inside the flow cover, so advance in place. Going through
            // scheduleFirstRunStep would yield a runloop turn to let a sheet
            // dismiss first — which is exactly the gap that flashed Home.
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
            // The "who are you here?" question is persisted and gates the
            // watchlist import. With the account gone nothing can ask it, so an
            // entry left behind would defer every future import forever. Cleared
            // BEFORE the reload, which is what re-triggers preparation. See
            // `withdrawIdentityQuestions(forAccount:)`.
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
            // Drop this device's iCloud-Keychain portable credential for the account,
            // so a deleted server doesn't silently auto-reconnect on the next launch
            // (and isn't re-offered to the user's other devices). Without this, sync's
            // auto-connect immediately re-adds the account the user just removed.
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
            // Nothing to choose from. Previously this just meant no sheet
            // appeared; now the flow is already on screen, so it has to be moved
            // on or it would sit on a step that can never complete.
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

    /// Move to `step` within the already-presented flow. Unlike
    /// `scheduleFirstRunStep` this never yields, because nothing has to be
    /// dismissed first — the cover is already on screen.
    private func advanceFirstRunStep(to step: FirstRunStep) {
        guard !profiles.firstRunProfileSetupComplete else { return }
        pendingFirstRunStep = step
    }

    private func scheduleFirstRunStep(_ step: FirstRunStep) {
        // Don't start (or re-start) first-run onboarding if the household is already
        // set up — e.g. profiles arrived via sync on a fresh device. Guards against a
        // "use profiles?"/theme prompt when the user already has profiles.
        guard !profiles.firstRunProfileSetupComplete else { return }
        Task {
            await Task.yield()
            pendingFirstRunStep = step
        }
    }

    /// Dismiss any queued first-run onboarding step once the household is known to be
    /// already set up (e.g. profiles arrived via sync after a race queued the step).
    /// Lives here (not the CloudSync extension) so it can touch `private(set)` state.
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
            // First run renders this step inside the flow cover; the standalone
            // sheet stays for the later add-a-server case.
            if selection.isFirstRun { pendingFirstRunStep = .plexUser }
        }
    }

    private func scheduleLibrarySelection(
        accountIDs: [String],
        beginsFirstRun: Bool = false
    ) {
        guard !accountIDs.isEmpty else {
            // Same dead-end guard as presentLibrarySelection: don't strand a
            // presented flow on a step with nothing in it.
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

#if os(iOS)
private enum PlexOfflineDownloadQueue {
    static func prepare(
        progressiveURL: URL,
        source: ManagedHTTPDownloadSource,
        expectedDuration: TimeInterval?,
        expectedAudioLanguages: [String?]?,
        updateSource: @escaping PlozziOSBackgroundHTTPDownloadEngine.SourceUpdater,
        updatePreparationProgress:
            @escaping PlozziOSBackgroundHTTPDownloadEngine.PreparationProgressUpdater
    ) async throws -> PlozziOSBackgroundHTTPDownloadEngine.Resolution {
        guard let rootURL =
                PlexOfflineTranscodeURLBuilder.makeDownloadQueueURL(
                    from: progressiveURL
                ) else {
            throw PlexOfflineDownloadQueueError.invalidRequest
        }

        let reference: ManagedHTTPPreparationReference
        if let existing = source.preparationReference {
            reference = existing
        } else {
            let queueResponse = try await send(
                QueueResponse.self,
                to: rootURL,
                method: "POST"
            )
            guard let queueID =
                    queueResponse.MediaContainer.DownloadQueue.first?.id else {
                throw PlexOfflineDownloadQueueError.invalidResponse
            }
            let addURL = try makeAddURL(
                rootURL: rootURL,
                progressiveURL: progressiveURL,
                queueID: queueID,
                source: source
            )
            let addResponse = try await send(
                AddResponse.self,
                to: addURL,
                method: "POST"
            )
            guard let itemID =
                    addResponse.MediaContainer.AddedQueueItems.first?.id
                    ?? addResponse.MediaContainer.DownloadQueueItem.first?.id
            else {
                throw PlexOfflineDownloadQueueError.invalidResponse
            }
            reference = ManagedHTTPPreparationReference(
                queueIdentifier: String(queueID),
                itemIdentifier: String(itemID)
            )
            try await updateSource(
                ManagedHTTPDownloadSource(
                    provider: source.provider,
                    accountID: source.accountID,
                    itemID: source.itemID,
                    mediaSourceID: source.mediaSourceID,
                    quality: source.quality,
                    includesAllAudioTracks:
                        source.includesAllAudioTracks,
                    includesTextSubtitleTracks:
                        source.includesTextSubtitleTracks,
                    preferredAudioLanguages:
                        source.preferredAudioLanguages,
                    preparationReference: reference
                )
            )
        }

        while true {
            try Task.checkCancellation()
            let itemsURL = try endpoint(
                rootURL: rootURL,
                path: [
                    reference.queueIdentifier,
                    "items"
                ]
            )
            let response = try await send(
                ItemsResponse.self,
                to: itemsURL,
                method: "GET"
            )
            guard let item = response.MediaContainer.DownloadQueueItem.first(
                where: {
                    String($0.id) == reference.itemIdentifier
                }
            ) else {
                await discard(
                    rootURL: rootURL,
                    reference: reference,
                    source: source,
                    updateSource: updateSource
                )
                throw PlexOfflineDownloadQueueError.missingItem
            }
            if item.TranscodeSession?.error == true {
                await discard(
                    rootURL: rootURL,
                    reference: reference,
                    source: source,
                    updateSource: updateSource
                )
                throw PlexOfflineDownloadQueueError.serverFailure
            }
            await updatePreparationProgress(
                item.TranscodeSession?.progress.map {
                    min(1, max(0, $0 / 100))
                }
            )
            switch item.status.lowercased() {
            case "available":
                await updatePreparationProgress(1)
                let mediaURL = try endpoint(
                    rootURL: rootURL,
                    path: [
                        reference.queueIdentifier,
                        "item",
                        reference.itemIdentifier,
                        "media"
                    ]
                )
                let cleanupURL = try endpoint(
                    rootURL: rootURL,
                    path: [
                        reference.queueIdentifier,
                        "items",
                        reference.itemIdentifier
                    ]
                )
                return .init(
                    url: mediaURL,
                    expectedDuration: expectedDuration,
                    cleanupURL: cleanupURL,
                    expectedAudioLanguages: expectedAudioLanguages
                )
            case "failed", "error", "cancelled", "expired":
                await discard(
                    rootURL: rootURL,
                    reference: reference,
                    source: source,
                    updateSource: updateSource
                )
                throw PlexOfflineDownloadQueueError.serverFailure
            case "waiting", "pending", "processing", "transcoding",
                 "preparing", "queued":
                try await Task.sleep(nanoseconds: 2_000_000_000)
            default:
                throw PlexOfflineDownloadQueueError.invalidStatus(
                    item.status
                )
            }
        }
    }

    private static func makeAddURL(
        rootURL: URL,
        progressiveURL: URL,
        queueID: Int,
        source: ManagedHTTPDownloadSource
    ) throws -> URL {
        let progressiveItems = URLComponents(
            url: progressiveURL,
            resolvingAgainstBaseURL: false
        )?.queryItems ?? []
        func value(_ name: String) -> String? {
            progressiveItems.first {
                $0.name.caseInsensitiveCompare(name) == .orderedSame
            }?.value
        }
        let metadataPath =
            value("path") ?? "/library/metadata/\(source.itemID)"
        let sessionID = UUID().uuidString.lowercased()
        var queryItems = [
            URLQueryItem(name: "keys", value: metadataPath),
            URLQueryItem(name: "path", value: metadataPath),
            URLQueryItem(name: "directPlay", value: "0"),
            URLQueryItem(name: "directStream", value: "0"),
            URLQueryItem(name: "directStreamAudio", value: "1"),
            URLQueryItem(name: "protocol", value: "http"),
            URLQueryItem(name: "fastSeek", value: "1"),
            URLQueryItem(name: "session", value: sessionID),
            URLQueryItem(
                name: "mediaIndex",
                value: value("mediaIndex") ?? "0"
            ),
            URLQueryItem(
                name: "partIndex",
                value: value("partIndex") ?? "0"
            ),
            URLQueryItem(name: "mediaBufferSize", value: "50000"),
            URLQueryItem(name: "hasMDE", value: "1"),
            URLQueryItem(name: "subtitleSize", value: "0"),
            URLQueryItem(name: "videoQuality", value: "100"),
            URLQueryItem(
                name: "videoResolution",
                value: value("videoResolution")
            ),
            URLQueryItem(
                name: "maxVideoBitrate",
                value: value("maxVideoBitrate")
            ),
            URLQueryItem(name: "audioBoost", value: "0"),
            URLQueryItem(name: "autoAdjustSubtitle", value: "0"),
            URLQueryItem(
                name: "advancedSubtitles",
                value: source.includesTextSubtitleTracks ? "text" : "none"
            ),
            URLQueryItem(name: "copyts", value: "1"),
            URLQueryItem(
                name: "X-Plex-Client-Profile-Name",
                value: "Generic"
            ),
            URLQueryItem(
                name: "X-Plex-Client-Profile-Extra",
                value: PlexOfflineTranscodeURLBuilder.downloadQueueProfile(
                    includesAllAudioTracks: source.includesAllAudioTracks
                )
            )
        ]
        if !source.includesAllAudioTracks, let audioStreamID = value("audioStreamID") {
            queryItems.append(
                URLQueryItem(name: "audioStreamID", value: audioStreamID)
            )
        }
        if source.includesTextSubtitleTracks,
           let subtitleStreamID = value("subtitleStreamID") {
            queryItems.append(
                URLQueryItem(
                    name: "subtitleStreamID",
                    value: subtitleStreamID
                )
            )
            queryItems.append(
                URLQueryItem(name: "subtitles", value: "auto")
            )
        } else {
            queryItems.append(
                URLQueryItem(name: "subtitles", value: "none")
            )
        }
        return try endpoint(
            rootURL: rootURL,
            path: [String(queueID), "add"],
            queryItems: queryItems
        )
    }

    private static func discard(
        rootURL: URL,
        reference: ManagedHTTPPreparationReference,
        source: ManagedHTTPDownloadSource,
        updateSource: @escaping PlozziOSBackgroundHTTPDownloadEngine.SourceUpdater
    ) async {
        if let url = try? endpoint(
            rootURL: rootURL,
            path: [
                reference.queueIdentifier,
                "items",
                reference.itemIdentifier
            ]
        ) {
            var request = URLRequest(
                url: url,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 20
            )
            request.httpMethod = "DELETE"
            _ = try? await OfflineNetworkSession.shared.data(for: request)
        }
        do {
            try await updateSource(
                ManagedHTTPDownloadSource(
                    provider: source.provider,
                    accountID: source.accountID,
                    itemID: source.itemID,
                    mediaSourceID: source.mediaSourceID,
                    quality: source.quality,
                    includesAllAudioTracks: source.includesAllAudioTracks,
                    includesTextSubtitleTracks:
                        source.includesTextSubtitleTracks,
                    preferredAudioLanguages:
                        source.preferredAudioLanguages
                )
            )
        } catch {
            PlozzLog.networking.error("Unable to persist cleared offline preparation")
        }
    }

    private static func endpoint(
        rootURL: URL,
        path: [String],
        queryItems: [URLQueryItem] = []
    ) throws -> URL {
        guard var components = URLComponents(
            url: rootURL,
            resolvingAgainstBaseURL: false
        ) else {
            throw PlexOfflineDownloadQueueError.invalidRequest
        }
        components.path += "/" + path.joined(separator: "/")
        components.queryItems = (components.queryItems ?? []) + queryItems
        guard let url = components.url else {
            throw PlexOfflineDownloadQueueError.invalidRequest
        }
        return url
    }

    private static func send<Response: Decodable>(
        _ type: Response.Type,
        to url: URL,
        method: String
    ) async throws -> Response {
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 30
        )
        request.httpMethod = method
        request.setValue(
            "application/json",
            forHTTPHeaderField: "Accept"
        )
        request.setValue(
            "1.0.0",
            forHTTPHeaderField: "X-Plex-Pms-Api-Version"
        )
        let (data, response) = try await OfflineNetworkSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw PlexOfflineDownloadQueueError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw PlexOfflineDownloadQueueError.rejected(
                status: httpResponse.statusCode
            )
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw PlexOfflineDownloadQueueError.invalidResponse
        }
    }

    private struct QueueResponse: Decodable {
        struct Container: Decodable {
            struct Queue: Decodable {
                let id: Int
            }
            let DownloadQueue: [Queue]
        }
        let MediaContainer: Container
    }

    private struct AddResponse: Decodable {
        struct Container: Decodable {
            struct Item: Decodable {
                let id: Int
            }
            let AddedQueueItems: [Item]
            let DownloadQueueItem: [Item]

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(
                    keyedBy: CodingKeys.self
                )
                AddedQueueItems = try container.decodeIfPresent(
                    [Item].self,
                    forKey: .AddedQueueItems
                ) ?? []
                DownloadQueueItem = try container.decodeIfPresent(
                    [Item].self,
                    forKey: .DownloadQueueItem
                ) ?? []
            }

            private enum CodingKeys: String, CodingKey {
                case AddedQueueItems
                case DownloadQueueItem
            }
        }
        let MediaContainer: Container
    }

    private struct ItemsResponse: Decodable {
        struct Container: Decodable {
            struct Item: Decodable {
                struct Session: Decodable {
                    let progress: Double?
                    let error: Bool?
                }
                let id: Int
                let status: String
                let TranscodeSession: Session?
            }
            let DownloadQueueItem: [Item]
        }
        let MediaContainer: Container
    }
}

private enum PlexOfflineDownloadQueueError: LocalizedError {
    case invalidRequest
    case invalidResponse
    case rejected(status: Int)
    case missingItem
    case serverFailure
    case invalidStatus(String)

    var errorDescription: String? { // l10n:content — LocalizedError protocol requires resolved text
        let resource: LocalizedStringResource
        switch self {
        case .invalidRequest:
            resource = "Plex could not build the offline download request."
        case .invalidResponse:
            resource = "Plex returned an invalid offline download response."
        case let .rejected(status):
            resource = "Plex rejected offline download preparation with HTTP \(status)."
        case .missingItem:
            resource = "Plex removed the prepared download before it could be transferred."
        case .serverFailure:
            resource = "Plex could not prepare this offline rendition."
        case let .invalidStatus(status):
            resource = "Plex returned an unknown offline download status: \(status)."
        }
        return String(localized: resource) // l10n:content — LocalizedError requires resolved text.
    }
}
#endif
