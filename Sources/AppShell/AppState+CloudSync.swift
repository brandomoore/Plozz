import Foundation
import Observation
import AppRuntime
import CoreModels
import CoreUI
import CoreSecureStore
import CoreNetworking
import FeatureSyncSetup
import FeatureSyncCloud
import FeatureWatchlistCore
import FeatureLiveTVCore
import SeerService

// MARK: - CloudSyncUIModel
//
// Small @Observable facet holding the CloudKit "needs sign-in" server UI state,
// kept off AppState so AppState's tracked-mutable-property budget stays flat
// (per the architecture layering guard).
@MainActor
@Observable
public final class CloudSyncUIModel {
    /// Synced servers this device isn't signed into yet ("Needs sign-in").
    public internal(set) var pendingSyncedServers: [SyncedAccountDescriptor] = []
    /// A newly-detected synced server to prompt about (Set Up / Ignore), or nil.
    public var pendingServerPrompt: SyncedAccountDescriptor?
    /// A same-Apple-ID device asking to be set up (it opened its "set up from another
    /// device" screen). Drives a one-tap source-side confirm before this TV pushes its
    /// servers + logins over the local pairing channel. nil = no pending offer.
    public var pendingSyncSetupOffer: SyncPairingRendezvous?
    public init() {}
}

// MARK: - AppState + CloudKit config auto-sync
//
// Wires the pure/engine layers (CoreModels.CloudSyncMirror + FeatureSyncCloud) into
// the app. Two seams:
//   • `currentSyncConfigSnapshot()` — build the NON-SECRET snapshot to publish
//     (descriptors, profiles, per-profile settings + membership). NEVER tokens.
//   • `applyRemoteConfigSnapshot(_:)` — reconcile an incoming merged snapshot into
//     the app's stores, CONFIG-ONLY: it imports/updates the profile roster,
//     settings and membership, but never signs a device in and never touches the
//     Keychain. ProviderCredentialSync owns the separate encrypted sign-in channel.
//
// Everything is gated on the device-wide `SyncSetupFeatureFlag` consent choice and
// is idempotent + loop-safe: applying a remote change leaves the local state equal
// to the mirror, so the observation-driven re-publish it triggers is a no-op.
extension AppState {

    private static let cloudContainerIdentifier = AppInstallation.current.cloudContainerIdentifier

    /// A writable directory for the sync state, robust across platforms. Tries
    /// Application Support (iOS), then Caches (tvOS's reliably-writable area), then
    /// the temporary directory as a last resort — so `cloudSync` is never nil just
    /// because a preferred directory couldn't be created (the bug that left tvOS
    /// unable to activate sync at all).
    static func writableStateDirectory() -> URL? {
        let fm = FileManager.default
        for domain in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory] {
            if let url = try? fm.url(for: domain, in: .userDomainMask, appropriateFor: nil, create: true) {
                return url
            }
        }
        let tmp = fm.temporaryDirectory
        return (try? fm.createDirectory(at: tmp, withIntermediateDirectories: true)) != nil ? tmp : tmp
    }

    static func mediaAliasStorageDirectory() -> URL? {
        writableStateDirectory()?
            .appendingPathComponent("PlozzMediaState", isDirectory: true)
            .appendingPathComponent("AliasLedger", isDirectory: true)
    }

    /// Build the ONE multiplexed service, capturing `self` weakly for the primary
    /// (Config V3) and media-state (`PlozzMediaStateV1`) channels' closures. Apple
    /// permits exactly one active `CKSyncEngine` per private database, so both
    /// channels are configured on this SINGLE `CloudConfigSyncService` instead of
    /// two separate services (see `CloudConfigSyncService`'s multiplexing doc
    /// comment). The enabled-check reads the device-wide flag straight from
    /// `UserDefaults` (thread-safe) so it needs no main-actor hop. Returns `nil`
    /// only if no writable state location exists.
    static func makeCloudSync(for appState: AppState) -> CloudConfigSyncService? {
        TraktSharedRefreshBootstrap.install(containerIdentifier: cloudContainerIdentifier)
        // tvOS restricts persistent storage — .applicationSupportDirectory often
        // can't be created — so fall back to Caches (CKSyncEngine can rebuild its
        // state if it's ever purged). Per-Apple-TV-user (both dirs are partitioned
        // by the runs-as-current-user entitlement), so each system user's engine
        // state stays separate.
        guard let baseDir = Self.writableStateDirectory() else { return nil }
        let syncDir = baseDir.appendingPathComponent("PlozzSync", isDirectory: true)
        let configStateURL = syncDir.appendingPathComponent("cloud-config-v3.json")
        let mediaStateURL = syncDir.appendingPathComponent("cloud-media-state-v1.json")

        let mediaChannel = CloudConfigSyncService.ChannelConfiguration(
            schema: .mediaStateV1,
            stateFileURL: mediaStateURL,
            captureRecords: { [weak appState] fallback in
                guard let appState else { return fallback }
                return await appState.captureMediaStateSyncRecords(fallback: fallback)
            },
            applyRecords: { [weak appState] changes in
                await appState?.applyMediaStateSyncRecords(changes)
            },
            applySnapshot: { [weak appState] snapshot in
                await appState?.applyMediaStateSyncRecords(
                    snapshot.changes, localCaptureDigests: snapshot.localCaptureDigests
                )
            }
        )

        // Tracker sign-ins. Same shared bridge on both shells; the payload is
        // stored in encrypted CloudKit fields; Keychain remains the local store.
        let trackerTokenChannel = CloudConfigSyncService.ChannelConfiguration(
            schema: .trackerTokensV1,
            stateFileURL: syncDir.appendingPathComponent(
                "cloud-tracker-tokens-v1.json"
            ),
            captureRecords: { fallback in
                TrackerTokenSyncBridge.capture(fallback: fallback)
            },
            applyRecords: { changes in
                TrackerTokenSyncBridge.apply(changes)
            },
            onAccountSwitch: {
                await TraktSharedRefreshBootstrap.synchronizeKnownAccounts()
            }
        )

        // A sign-in that arrived from another device is just bytes in the
        // Keychain until the services re-read it, so re-run their status checks.
        NotificationCenter.default.addObserver(
            forName: .plozzTrackerTokensDidChangeRemotely,
            object: nil,
            queue: nil
        ) { [weak appState] _ in
            Task { @MainActor in
                guard let appState else { return }
                await appState.refreshSyncedTrackerSignIns()
            }
        }

        // A local sign-in has nothing to observe it, so the store raises this and
        // the engine publishes it rather than waiting for the next sweep.
        SyncedTokenRegistry.shared.setChangeHandler { [weak appState] in
            Task { await appState?.cloudSync?.publishLocalChanges() }
        }
        Task { await TraktSharedRefreshBootstrap.synchronizeKnownAccounts() }

        var channels = [mediaChannel, trackerTokenChannel]
        channels.append(appState.providerCredentialSync.channel(
            stateFileURL: syncDir.appendingPathComponent("cloud-provider-credentials-v1.sealed")))
        appState.seerService.onConnectionsChanged = { [weak appState] in appState?.scheduleCloudPublish() }
        channels.append(appState.providerCredentialSync.seerChannel(SeerCredentialSync(roster: { [weak appState] in
            guard let profiles = appState?.profilesModel, !profiles.managementRequiresParentalPIN else { return [] }
            return try profiles.confirmedSourceRoster()
        }, restored: { [weak appState] ids in
            guard let appState, ids.contains(appState.profilesModel.activeProfileID) else { return }
            Task {
                guard appState.isActiveProfileAuthorized, ids.contains(appState.profilesModel.activeProfileID) else { return }
                await appState.seerService.reloadConnection()
            }
        }), in: syncDir))
        channels.append(Self.makeLiveTVSyncChannel(
            bridge: appState.liveTVPortableSync,
            stateFileURL: syncDir.appendingPathComponent("cloud-live-tv-state-v1.json")
        ))
        channels.append(Self.makeLiveTVSourceSyncChannel(
            bridge: appState.liveTVPortableSync?.sourceSync,
            stateFileURL: syncDir.appendingPathComponent("cloud-live-tv-sources-v1.sealed")
        ))
        appState.observeLiveTVPortableSync()
        channels.append(DroppedShowSyncChannel.make(
            profiles: { [weak appState] in appState?.profilesModel },
            stateFileURL: syncDir.appendingPathComponent("cloud-dropped-shows-v1.json")
        ))
        NotificationCenter.default.addObserver(forName: .droppedShowsDidChange, object: nil, queue: .main) { [weak appState] _ in
            MainActor.assumeIsolated { appState?.scheduleCloudPublish() }
        }
        return CloudConfigSyncService(.init(
            containerIdentifier: cloudContainerIdentifier,
            stateFileURL: configStateURL,
            isEnabled: { SyncSetupFeatureFlag().allowsAutomaticSync },
            captureRecords: { [weak appState] fallback in
                guard let appState else { return [:] }
                return await appState.captureSyncRecords(fallback: fallback)
            },
            applyRecords: { [weak appState] changes in
                await appState?.applySyncRecords(changes)
            },
            onAccountSwitch: { [weak appState] in
                await appState?.clearRemoteDerivedSyncState()
            },
            status: appState.cloudSyncStatus
        ), channels: channels)
    }

    /// Force an immediate two-way sync (manual "Sync Now").
    public func syncCloudNow() {
        let config = cloudSync
        guard let config else {
            transientStatusPresenter.present(
                icon: "exclamationmark.triangle",
                text: "iCloud sync is unavailable"
            )
            return
        }
        transientStatusPresenter.present(
            icon: "icloud",
            text: "Checking iCloud…"
        )
        Task {
            await config.syncNow()
        }
    }

    /// Lightweight pull when the app comes to the foreground, so config changed on
    /// another device appears promptly (tvOS push is unreliable).
    public func syncCloudOnForeground() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        // The first active scene can arrive before bootstrap. Activation already
        // stages local edits and fetches; don't run a second capture alongside it.
        if case .launching = state, HardwarePerformanceTier.resolve().isLegacy { return }
        accountsProviders.reloadAccounts()
        if launchCloudTask == nil {
            let config = cloudSync
            Task {
                await config?.fetchNow()
                providerCredentialSync.reconcile()
            }
        }
        heartbeatHouseholdPresence()
        checkForSyncSetupOffer()
        startSyncSetupOfferPolling()
    }

    // MARK: Same-Apple-ID rendezvous offer (source side)

    /// Surface a one-tap confirm when another of the user's devices is asking to be set
    /// up (it opened its "set up from another device" screen and published a rendezvous
    /// to iCloud). We never push credentials silently — the single confirm keeps a human
    /// in the loop (matching Apple's "set up new device" pattern) — but it's zero typing:
    /// no code, no QR. Mirrors the iOS source-side behavior so a TV can set up a phone.
    public func checkForSyncSetupOffer() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync,
              !isPresentingSyncSetup,
              cloudSyncUI.pendingSyncSetupOffer == nil else { return }
        let localIDs = Set(accountsProviders.accounts.map(\.id))
        guard !localIDs.isEmpty else { return }   // nothing to give
        // Pairing hands another device this household's servers, profiles and
        // credentials, and the receiver opens in a grown-up profile. That is a
        // grown-up decision, so it isn't offered from inside an enforced Kids
        // Profile.
        guard !profileFlow.managementRequiresParentalPIN else { return }
        guard let offer = syncSetup.discoverRendezvousTargets().first(where: { offer in
            guard !dismissedSyncSetupOfferKeys.contains(Self.syncSetupOfferKey(offer)) else { return false }
            // A per-server request is only fulfillable if THIS device holds that
            // account; otherwise skip it (another device may be able to serve it).
            if let requested = offer.requestedAccountID { return localIDs.contains(requested) }
            return true
        }) else { return }
        cloudSyncUI.pendingSyncSetupOffer = offer
    }

    /// The user closed this offer's flow. Do not discard a newer, unseen request.
    public func declineSyncSetupOffer(_ offer: SyncPairingRendezvous) {
        dismissedSyncSetupOfferKeys.insert(Self.syncSetupOfferKey(offer))
        if cloudSyncUI.pendingSyncSetupOffer == offer {
            cloudSyncUI.pendingSyncSetupOffer = nil
        }
    }

    private static func syncSetupOfferKey(_ offer: SyncPairingRendezvous) -> String {
        offer.deviceID + ":" + offer.publicKeyData.base64EncodedString()
    }

    /// Poll for rendezvous offers every few seconds while the app is open, so the TV
    /// prompts within seconds of the phone opening its "set up from another device"
    /// screen — iCloud KVS delivery to a foreground-idle tvOS app is otherwise
    /// best-effort. Also pulls config changes roughly every 30s so household edits
    /// made elsewhere (e.g. a "Remove Everywhere") converge on an idle, already-open
    /// Apple TV without the user backgrounding the app (tvOS push is unreliable).
    /// Idempotent; guarded on the feature flag each tick.
    func startSyncSetupOfferPolling() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync, syncSetupOfferPollTask == nil else { return }
        syncSetupOfferPollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled else { return }
                tick += 1
                let fetchConfig = tick % 4 == 0   // ~every 32s
                let keepGoing = await MainActor.run { () -> Bool in
                    guard let self, SyncSetupFeatureFlag().allowsAutomaticSync else { return self != nil }
                    self.checkForSyncSetupOffer()
                    if fetchConfig {
                        let config = self.cloudSync
                        Task {
                            await config?.fetchNow()
                        }
                    }
                    return true
                }
                if !keepGoing { return }
            }
        }
    }

    /// Reset a corrupted/divergent sync state: wipe the iCloud zone and re-seed from
    /// THIS device. Other devices re-converge from the clean slate. Local config is
    /// untouched.
    public func resetCloudSync() {
        let config = cloudSync
        Task {
            await CloudSyncRecoveryFeedback.run(.reset, status: cloudSyncStatus, presenter: transientStatusPresenter) {
                guard let config else { return .unavailable }
                return await config.resetAndReseed()
            }
        }
    }

    /// Repair a device stuck not-receiving (stale CKSyncEngine change token):
    /// re-download the whole zone fresh. Non-destructive to the shared cloud data.
    public func redownloadCloudSync() {
        let config = cloudSync
        Task {
            await CloudSyncRecoveryFeedback.run(.reload, status: cloudSyncStatus, presenter: transientStatusPresenter) {
                guard let config else { return .unavailable }
                return await config.redownloadFromCloud()
            }
        }
    }

    public func eraseCloudSyncData() {
        let profileID = profilesModel.activeProfileID
        Task { @MainActor in
            await CloudSyncRecoveryFeedback.run(.erase, status: cloudSyncStatus, presenter: transientStatusPresenter) {
                await self.performCloudSyncErasure(profileID: profileID)
            }
        }
    }

    private func performCloudSyncErasure(profileID: String) async -> CloudSyncRecoveryResult {
        let authorized: @Sendable () async -> Bool = { @MainActor [weak self] in
            guard let self else { return false }
            return self.profilesModel.activeProfileID == profileID
                && !self.profilesModel.activeProfile.isKids
                && !self.profileFlow.managementRequiresParentalPIN
        }
        guard await authorized(), let config = cloudSync else { return .unavailable }
        let result = await config.eraseAllServerData(
            trackerStores: TrackerTokenSyncBridge.erasureStores(profileNamespaces: profilesModel.profiles.map {
                $0.settingsNamespace(isDefault: profilesModel.isDefault($0))
            }),
            authorized: authorized,
            stopSync: { @MainActor in self.setSyncSetupEnabled(false) }
        )
        guard result == .completed else { return result }
        guard await authorized() else { return .interrupted }
        do {
            try providerCredentialSync.eraseLocalState()
            try TrackerTokenSyncBridge.eraseLocalTokens()
            try LiveTVSourceStorage.eraseAllSources()
            try eraseLiveTVLastSeen(profilesModel.profiles.map(\.id))
            for id in profilesModel.profiles.map(\.id) {
                guard await authorized() else { return .interrupted }
                try await mediaAliasLedger.removeProfile(id)
                try universalWatchlist.removeProfile(id)
            }
            guard await authorized() else { return .interrupted }
            resetLiveTVPortableSync()
            var pending = PendingSyncedServersStore()
            pending.removeAll()
            var removed = RemovedAccountsStore()
            removed.removeAll()
            HouseholdDevicesStore().removeAll()
            cloudSyncUI.pendingSyncedServers = []
            cloudSyncUI.pendingServerPrompt = nil
            return resetToFirstRunForDebugging(afterSyncErasure: true) ? .completed : .failed
        } catch {
            PlozzLog.sync.error("iCloud data erased, but local reset failed (code \((error as NSError).code))")
            return .failed
        }
    }

    // MARK: Publish side (V3 flat record capture)

    /// Capture the current canonical, NON-SECRET flat record map this device syncs:
    /// server descriptors, cosmetic profile DTOs, per-profile membership, and one
    /// record per per-profile setting key. Canonical (sorted-key) bytes so a
    /// re-capture after applying a remote change is byte-identical (the anti-clobber
    /// invariant). NEVER tokens; NOT the device-local active-profile selection.
    public func captureSyncRecords(fallback: [SyncRecordID: Data]) -> [SyncRecordID: Data] {
        HouseholdSyncRecords(profiles: profilesModel).capture(
            accounts: accountsProviders.accounts, deviceName: DeviceDisplayName.current(fallback: "Apple TV"),
            kind: "tv", fallback: fallback
        )
    }

    /// Drop local state DERIVED from a previous iCloud account so it is never
    /// re-published into a newly-switched Apple ID (the pending "needs sign-in"
    /// servers came from the old account's sync). This device's OWN signed-in
    /// accounts and local profiles are untouched.
    public func clearRemoteDerivedSyncState() {
        var store = PendingSyncedServersStore()
        store.removeAll()
        var removed = RemovedAccountsStore()
        removed.removeAll()
        refreshPendingSyncedServers()
    }

    // MARK: Apply side (V3 exact apply)

    /// Apply the EXACT local changes the ledger dictated (nil value = delete). CONFIG
    /// ONLY: roster + settings + membership + the pending-server list. Never signs a
    /// device in, never changes credentials. Authorized shares also receive their
    /// non-secret library configuration. Applying exactly these keeps
    /// capture(apply) == record (no clobber).
    public func applySyncRecords(_ changes: SyncLocalChanges) {
        let outgoingProfile = profilesModel.activeProfile
        let outgoingNamespace = profilesModel.activeNamespace
        let outgoingMembership = profilesModel.storedActiveAccountIDs(for: outgoingProfile.id)
        let outgoingAccounts = accountsProviders.accounts
        let applied = HouseholdSyncRecords(profiles: profilesModel).apply(
            changes, currentAccounts: { accountsProviders.accounts },
            removeAccount: { id in
                if cloudSyncUI.pendingServerPrompt?.id == id { cloudSyncUI.pendingServerPrompt = nil }
                if accountsProviders.accounts.contains(where: { $0.id == id }) { removeAccount(id: id) }
            },
            applyShares: accountsProviders.applySyncedMediaShareLibraries,
            removeProfile: removeMediaAliases(forProfileID:)
        )
        // 4. Descriptors → pending "needs sign-in" servers.
        if applied.descriptorsTouched { refreshPendingSyncedServers() }

        // Replacing the settings objects refits every visible Home shelf, even
        // when the only change was another viewer's preference.
        if outgoingProfile != profilesModel.activeProfile
            || outgoingNamespace != profilesModel.activeNamespace
            || outgoingMembership != profilesModel.storedActiveAccountIDs(for: profilesModel.activeProfileID)
            || outgoingAccounts != accountsProviders.accounts
            || applied.settings.contains(profilesModel.activeProfileID) {
            rebuildSettingsModels()
        }
        // A remote change can make a DIFFERENT profile active — a peer deleting
        // the one we were on falls back to `profiles.first` — and it can also
        // deliver a lock onto the profile we're already sitting in. Re-check the
        // gate so neither ends with an unlocked view of a locked profile.
        profileFlow.enforceLockOnActiveProfile(leaving: outgoingProfile)
        PlozzLog.sync.info("CloudSync: applied \(changes.count) exact change(s)")
    }

    // MARK: Pending synced servers

    /// Recompute the pending (needs-sign-in) server list from the synced descriptor
    /// set this device has accumulated, and — on the Apple TV — queue a one-time
    /// prompt for any newly-detected server. Runs after applying config so
    /// `accountsProviders.accounts` reflects this device.
    public func refreshPendingSyncedServers() {
        providerCredentialSync.reconcile()
        let store = PendingSyncedServersStore()
        let localIDs = Set(accountsProviders.accounts.map(\.id))
        // Household-removed (tombstoned) servers are hidden here and never prompted.
        let removedIDs = RemovedAccountsStore().removedIDs
        if let prompt = cloudSyncUI.pendingServerPrompt,
           removedIDs.contains(prompt.id) || localIDs.contains(prompt.id) {
            cloudSyncUI.pendingServerPrompt = nil
        }
        cloudSyncUI.pendingSyncedServers = store.pending(excludingLocal: localIDs)
            .filter { !removedIDs.contains($0.id) }
        // Credentials can arrive after descriptors. Keep fallback sign-in in
        // Settings instead of interrupting automatic setup with an early prompt.
    }

    /// Whether the delete UI should offer the "Everywhere" vs "This device" choice —
    /// simply whether cross-device sync is on. The destructive "Everywhere" action has
    /// its own second confirm, so we don't gate on live device detection (which lags).
    public var offersRemoveEverywhere: Bool { SyncSetupFeatureFlag().isEnabled }

    /// Whether the user has other devices on this iCloud account.
    public var hasOtherHouseholdDevices: Bool {
        !HouseholdDevicesStore().otherDevices(excluding: accountsProviders.accountStore.deviceID()).isEmpty
    }

    /// Register this Apple TV in the household presence registry.
    func heartbeatHouseholdPresence() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        HouseholdDevicesStore().heartbeat(
            deviceID: accountsProviders.accountStore.deviceID(),
            deviceName: DeviceDisplayName.current(fallback: "Apple TV"))
    }

    /// Remove a server from EVERY device on this iCloud account: publish a removal
    /// tombstone so peers sign it out and stop re-publishing it, remove it here, and
    /// push the change now. Reversible by re-adding the server anywhere.
    public func removeAccountEverywhere(id: String) {
        var removed = RemovedAccountsStore()
        removed.markRemoved(id, at: Int(Date().timeIntervalSince1970))
        var pending = PendingSyncedServersStore()
        pending.removeSynced(id)
        removeAccount(id: id)   // local removal (also retires credentials)
        refreshPendingSyncedServers()
        scheduleCloudPublish()  // propagate the tombstone + delete the descriptor
    }

    /// Clear any household-removal tombstone for an account the user just (re)added, so
    /// its descriptor syncs again and peers stop treating it as removed.
    public func clearRemovalTombstone(for id: String) {
        var removed = RemovedAccountsStore()
        guard removed.isRemoved(id) else { return }
        removed.clear(id)
        scheduleCloudPublish()
    }

    /// The user chose to ignore a pending server — keep it listed (deletable) but
    /// stop surfacing it / prompting for it.
    public func ignorePendingSyncedServer(_ id: String) {
        var store = PendingSyncedServersStore()
        store.ignore(id)
        if cloudSyncUI.pendingServerPrompt?.id == id { cloudSyncUI.pendingServerPrompt = nil }
        cloudSyncUI.pendingSyncedServers = store.pending(excludingLocal: Set(accountsProviders.accounts.map(\.id)))
    }

    /// The user dismissed / handled the current prompt.
    public func clearPendingServerPrompt() { cloudSyncUI.pendingServerPrompt = nil }

    // MARK: Lifecycle + change observation

    /// Activate the engine (if enabled) and start observing local config changes.
    func startCloudSyncIfEnabled(deferForHome: Bool = false) {
        TraktSharedRefreshBootstrap.install(containerIdentifier: Self.cloudContainerIdentifier)
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        // Never start a real CloudKit engine inside a unit-test host. xctest runs
        // without the app's iCloud entitlement, so CloudKit traps (SIGTRAP) the
        // moment the container is touched — which kills the whole test process and
        // silently drops every remaining test in the bundle. The flag defaults ON
        // when unset, and a test host's UserDefaults is always unset, so every test
        // that reached `bootstrap()` hit this.
        guard !Self.isRunningUnitTests else { return }
        if initialSetupRestoration.needsRestoration {
            restoreInitialICloudSetup()
            return
        }
        guard let config = cloudSync else {
            PlozzLog.sync.error("CloudSync: no writable state dir — sync unavailable")
            return
        }
        if deferForHome {
            launchCloudTask?.cancel()
            let epoch = SyncSetupFeatureFlag().participationEpoch
            launchCloudTask = Task(priority: .utility) { [weak self, startupBackgroundWorkGate] in
                defer { if !Task.isCancelled { self?.launchCloudTask = nil } }
                do { try await startupBackgroundWorkGate.waitForLaunchWindow() }
                catch is CancellationError { return }
                catch { PlozzLog.sync.error("CloudSync: launch scheduling failed"); return }
                let flag = SyncSetupFeatureFlag()
                guard self != nil, !Task.isCancelled, flag.allowsAutomaticSync, flag.participationEpoch == epoch else { return }
                await config.activate()
                guard !Task.isCancelled, flag.allowsAutomaticSync, flag.participationEpoch == epoch else { return }
                self?.providerCredentialSync.reconcile()
            }
        } else {
            Task { await config.activate() }
        }
        armCloudConfigObservation()
        heartbeatHouseholdPresence()
        checkForSyncSetupOffer()
        startSyncSetupOfferPolling()
    }

    /// Standalone XCTest bundles also lack the entitlement for CloudKit.
    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    /// Re-arming Observation: fires whenever the roster or account set changes,
    /// then schedules a debounced publish and re-arms itself. Catches profile
    /// add/remove/rename/avatar and server add/remove; finer per-setting edits ride
    /// the next roster change or launch publish.
    func armCloudConfigObservation() {
        guard cloudSync != nil else { return }
        withObservationTracking {
            _ = profilesModel.profiles
            _ = accountsProviders.accounts
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.scheduleCloudPublish()
                self?.armCloudConfigObservation()
            }
        }
    }

    /// Coalesce a burst of edits into one publish shortly after they settle.
    public func scheduleCloudPublish() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync,
              cloudSync != nil else {
            return
        }
        let config = cloudSync
        cloudPublishTask?.cancel()
        cloudPublishTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            PlozzLog.sync.info("CloudSync: local config changed — publishing")
            await config?.publishLocalChanges()
            _ = self
        }
    }

    public func completeICloudOnboarding(_ enabled: Bool) {
        guard syncSetup.needsOnboardingChoice else { return }
        if enabled {
            setSyncSetupEnabled(true)
        } else {
            // Nothing has started yet; declining must not touch the cloud household.
            syncSetup.setEnabled(false)
        }
    }

    private func refreshSyncedTrackerSignIns() async {
        await traktService.refreshStatus()
        await simklService.refreshStatus()
        await wetrakrService.refreshStatus()
        await mdbListService.refreshStatus()
        await anilistService.refreshStatus()
        await malService.refreshStatus()
    }

    public func restoreInitialICloudSetup() {
        initialSetupRestoration.start(operation: { [weak self] in
            guard let self, SyncSetupFeatureFlag().allowsAutomaticSync,
                  let config = self.cloudSync else { return false }
            let report = self.initialSetupRestoration.activityReporter()
            let fetched = await config.activate(initialSetupOnly: true, onInitialSetupActivity: { activity in
                await report(activity)
            })
            guard !Task.isCancelled, SyncSetupFeatureFlag().allowsAutomaticSync else { return false }
            report(nil)
            self.providerCredentialSync.reconcile()
            await self.providerCredentialSync.finishPendingRestoration()
            return fetched && !Task.isCancelled && SyncSetupFeatureFlag().allowsAutomaticSync
                && self.providerCredentialSync.isReadyForManualSetup
        }, onRestored: { [weak self] in
            self?.finishInitialICloudSetup()
        })
    }

    public func setUpManuallyAfterICloudRestore() {
        initialSetupRestoration.setUpManually(pause: { [weak self] in
            guard let self else { return }
            providerCredentialSync.cancel()
            cloudPublishTask?.cancel()
            syncSetupOfferPollTask?.cancel()
            syncSetupOfferPollTask = nil
            cloudSyncUI.pendingSyncSetupOffer = nil
            await cloudSync?.deactivateAndCancel()
        }, onReady: { [weak self] in self?.continueManualICloudSetupIfReady() })
    }

    public func continueManualICloudSetupIfReady() {
        guard isActiveProfileAuthorized, !profilesModel.activeProfile.needsSetup,
              initialSetupRestoration.isManualSetupPending,
              initialSetupRestoration.phase == .hidden else { return }
        guard initialSetupRestoration.resumeAfterManualSetup(for: profilesModel.activeProfileID) else {
            profileFlow.resumeSetupIfNeeded(manualICloudSetup: true)
            return
        }
        finishInitialICloudSetup()
    }

    private func finishInitialICloudSetup() {
        startCloudSyncIfEnabled()
        Task { await refreshSyncedTrackerSignIns() }
    }

    /// Turn cross-device Sync & Setup on/off. Enabling activates CloudKit sync and
    /// starts observing; disabling stops publishing but NEVER deletes the shared
    /// cloud config (other devices keep syncing).
    public func setSyncSetupEnabled(_ on: Bool) {
        guard !on || !cloudSyncStatus.isRecovering else {
            PlozzLog.sync.info("iCloud Sync cannot be enabled during recovery")
            return
        }
        if !on, syncSetup.isEnabled {
            do {
                try TrackerTokenSyncBridge.preserveLocalSignInsBeforeDisablingSync()
            } catch {
                PlozzLog.sync.error("Could not preserve local tracker sign-ins; iCloud Sync remains enabled")
                return
            }
        }
        let isInitialSetup = on && syncSetup.needsOnboardingChoice
        syncSetup.setEnabled(on)
        if isInitialSetup { restoreInitialICloudSetup() }
        if !on {
            launchCloudTask?.cancel()
            launchCloudTask = nil
            initialSetupRestoration.cancel()
        }
        let config = cloudSync
        guard let config else { return }
        if on {
            if !isInitialSetup {
                Task {
                    await config.activate()
                    await refreshSyncedTrackerSignIns()
                }
            }
            armCloudConfigObservation()
            scheduleCloudPublish()
            heartbeatHouseholdPresence()
            startSyncSetupOfferPolling()
        } else {
            providerCredentialSync.cancel()
            cloudPublishTask?.cancel()
            HouseholdDevicesStore().remove(deviceID: accountsProviders.accountStore.deviceID())
            syncSetupOfferPollTask?.cancel()
            syncSetupOfferPollTask = nil
            cloudSyncUI.pendingSyncSetupOffer = nil
            Task { await config.deactivate() }
        }
    }

    func prepareMediaAliasLedger() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                // Tracker selection does not depend on alias hydration. Start it
                // before the first row traversal, not in the middle of it.
                let ids = profilesModel.profiles.map(\.id)
                async let aliases: Void = mediaAliasLedger.loadProfiles(ids)
                if HardwarePerformanceTier.resolve().isLegacy && isActiveProfileAuthorized
                    && runtimeFeatureFlags.isEnabled(.universalWatchlist) {
                    await ensureTrackersScopedToActiveProfile()
                }
                try await aliases
                try await self.mediaAliasLedger.activate(
                    profileID: self.profilesModel.activeProfileID
                )
                // Loading the native lists also republishes navigation destinations.
                // Don't rebuild the shell mid-move, or delay first content on an idle Home.
                if runtimeFeatureFlags.isEnabled(.universalWatchlist),
                   startupBackgroundWorkGate.homeNavigation?.isNavigating == true {
                    try await startupBackgroundWorkGate.waitForLaunchWindow()
                }
                await self.prepareUniversalWatchlist()
            } catch is CancellationError where Task.isCancelled {
                return
            } catch {
                PlozzLog.sync.error(
                    "Media aliases: local ledger preparation failed: \(error.localizedDescription)"
                )
            }
            self.armMediaAliasObservation()
            self.armMediaStateSnapshotObservation()
        }
    }

    /// Profile roster/selection changes require activation and one native import.
    /// Ordinary alias/watchlist snapshot mutations are observed separately below;
    /// they must never re-enter preparation or fetch provider watchlists.
    func armMediaAliasObservation() {
        withObservationTracking {
            _ = profilesModel.profiles
            _ = profilesModel.activeProfileID
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                do {
                    try await self.mediaAliasLedger.loadProfiles(
                        self.profilesModel.profiles.map(\.id)
                    )
                    try await self.mediaAliasLedger.activate(
                        profileID: self.profilesModel.activeProfileID
                    )
                    await self.prepareUniversalWatchlist()
                } catch {
                    PlozzLog.sync.error(
                        "Media aliases: profile activation failed: \(error.localizedDescription)"
                    )
                }
                self.scheduleCloudPublish()
                self.armMediaAliasObservation()
            }
        }
    }

    func armMediaStateSnapshotObservation() {
        withObservationTracking {
            _ = mediaAliasLedger.snapshotsByProfile
            _ = universalWatchlist.snapshotsByProfile
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.scheduleCloudPublish()
                self.armMediaStateSnapshotObservation()
            }
        }
    }

    func removeMediaAliases(forProfileID profileID: String) {
        removeLiveTVPortableProfile(profileID)
        removeUniversalWatchlist(forProfileID: profileID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.mediaAliasLedger.removeProfile(profileID)
                await self.cloudSync?.publishLocalChanges()
            } catch {
                PlozzLog.sync.error(
                    "Media aliases: profile removal failed: \(error.localizedDescription)"
                )
            }
        }
    }

    func captureMediaStateSyncRecords(
        fallback: [SyncRecordID: Data]
    ) async -> [SyncRecordID: Data] {
        await MediaSyncRecords(profiles: profilesModel, aliases: mediaAliasLedger, watchlist: universalWatchlist)
            .capture(fallback: fallback)
    }

    func applyMediaStateSyncRecords(
        _ changes: SyncLocalChanges, localCaptureDigests: [SyncRecordID: Data]? = nil
    ) async {
        await MediaSyncRecords(profiles: profilesModel, aliases: mediaAliasLedger, watchlist: universalWatchlist)
            .apply(changes, localCaptureDigests: localCaptureDigests,
                   announceUniversalWatchlistDidChange: { announceUniversalWatchlistDidChange() },
                   scheduleCloudPublish: { scheduleCloudPublish() })
    }
}
