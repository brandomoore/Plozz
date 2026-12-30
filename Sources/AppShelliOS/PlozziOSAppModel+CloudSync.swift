#if os(iOS)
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
import UIKit

// MARK: - PlozziOSAppModel + CloudKit config auto-sync
//
// iOS counterpart of `AppState+CloudSync`. Same seams: publish the NON-SECRET
// household snapshot (descriptors, profiles, per-profile settings + membership) and
// reconcile an incoming merged snapshot CONFIG-ONLY (never signs in, never touches
// the Keychain). Gated on `SyncSetupFeatureFlag`; idempotent + loop-safe.
extension PlozziOSAppModel {

    private static let cloudContainerIdentifier = AppInstallation.current.cloudContainerIdentifier

    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

    static func writableStateDirectory() -> URL? {
        try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
    }

    static func mediaAliasStorageDirectory() -> URL? {
        writableStateDirectory()?
            .appendingPathComponent("PlozzMediaState", isDirectory: true)
            .appendingPathComponent("AliasLedger", isDirectory: true)
    }

    static func makeCloudSync(for model: PlozziOSAppModel) -> CloudConfigSyncService? {
        TraktSharedRefreshBootstrap.install(containerIdentifier: cloudContainerIdentifier)
        guard let baseDir = writableStateDirectory() else { return nil }
        let syncDir = baseDir.appendingPathComponent("PlozzSync", isDirectory: true)
        let configStateURL = syncDir.appendingPathComponent("cloud-config-v3.json")
        let mediaStateURL = syncDir.appendingPathComponent("cloud-media-state-v1.json")

        let mediaChannel = CloudConfigSyncService.ChannelConfiguration(
            schema: .mediaStateV1,
            stateFileURL: mediaStateURL,
            captureRecords: { [weak model] fallback in
                guard let model else { return fallback }
                return await model.captureMediaStateSyncRecords(fallback: fallback)
            },
            applyRecords: { [weak model] changes in
                await model?.applyMediaStateSyncRecords(changes)
            },
            applySnapshot: { [weak model] snapshot in
                await model?.applyMediaStateSyncRecords(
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
        ) { [weak model] _ in
            Task { @MainActor in
                guard let model else { return }
                await model.refreshSyncedTrackerSignIns()
            }
        }

        // A local sign-in has nothing to observe it, so the store raises this and
        // the engine publishes it rather than waiting for the next sweep.
        SyncedTokenRegistry.shared.setChangeHandler { [weak model] in
            Task { await model?.cloudSync?.publishLocalChanges() }
        }
        Task { await TraktSharedRefreshBootstrap.synchronizeKnownAccounts() }

        var channels = [mediaChannel, trackerTokenChannel]
        channels.append(model.providerCredentialSync.channel(
            stateFileURL: syncDir.appendingPathComponent("cloud-provider-credentials-v1.sealed")))
        model.seerService.onConnectionsChanged = { [weak model] in model?.scheduleCloudPublish() }
        channels.append(model.providerCredentialSync.seerChannel(SeerCredentialSync(enabled: {
            SyncSetupFeatureFlag().allowsAutomaticSync && !OfflineMode.shared.isEnabled
        }, roster: { [weak model] in
            guard let model, !model.managementRequiresParentalPIN else { return [] }
            return try model.profiles.confirmedSourceRoster()
        }, restored: { [weak model] ids in
            guard let model, ids.contains(model.profiles.activeProfileID) else { return }
            Task {
                guard model.isActiveProfileAuthorized, ids.contains(model.profiles.activeProfileID) else { return }
                await model.seerService.reloadConnection()
            }
        }), in: syncDir))
        channels.append(Self.makeLiveTVSyncChannel(
            bridge: model.liveTVPortableSync,
            stateFileURL: syncDir.appendingPathComponent("cloud-live-tv-state-v1.json")
        ))
        channels.append(Self.makeLiveTVSourceSyncChannel(
            bridge: model.liveTVPortableSync?.sourceSync,
            stateFileURL: syncDir.appendingPathComponent("cloud-live-tv-sources-v1.sealed")
        ))
        model.observeLiveTVPortableSync()
        channels.append(DroppedShowSyncChannel.make(
            profiles: { [weak model] in model?.profiles },
            stateFileURL: syncDir.appendingPathComponent("cloud-dropped-shows-v1.json")
        ))
        NotificationCenter.default.addObserver(forName: .droppedShowsDidChange, object: nil, queue: .main) { [weak model] _ in
            MainActor.assumeIsolated { model?.scheduleCloudPublish() }
        }
        return CloudConfigSyncService(.init(
            containerIdentifier: cloudContainerIdentifier,
            stateFileURL: configStateURL,
            isEnabled: { SyncSetupFeatureFlag().allowsAutomaticSync && !OfflineMode.shared.isEnabled },
            captureRecords: { [weak model] fallback in
                guard let model else { return [:] }
                return await model.captureSyncRecords(fallback: fallback)
            },
            applyRecords: { [weak model] changes in
                await model?.applySyncRecords(changes)
            },
            onAccountSwitch: { [weak model] in
                await model?.clearRemoteDerivedSyncState()
            },
            status: model.cloudSyncStatus
        ), channels: channels)
    }

    /// Force an immediate two-way sync (manual "Sync Now").
    func syncCloudNow() {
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

    // MARK: Publish side (V3 flat record capture)

    func captureSyncRecords(fallback: [SyncRecordID: Data]) -> [SyncRecordID: Data] {
        HouseholdSyncRecords(profiles: profiles).capture(
            accounts: accountsProviders.accounts, deviceName: DeviceDisplayName.current(fallback: UIDevice.current.name),
            kind: UIDevice.current.userInterfaceIdiom == .pad ? "pad" : "phone", fallback: fallback
        )
    }

    /// Drop state derived from a previous iCloud account on an account switch, so it's
    /// never re-published into the new Apple ID.
    func clearRemoteDerivedSyncState() {
        portableCredentialPublisher.cancelPendingPublication()
        var store = PendingSyncedServersStore()
        store.removeAll()
        var removed = RemovedAccountsStore()
        removed.removeAll()
    }

    // MARK: Apply side (V3 exact apply)

    func applySyncRecords(_ changes: SyncLocalChanges) {
        let outgoingProfile = profiles.activeProfile
        let outgoingNamespace = profiles.activeNamespace
        let outgoingMembership = profiles.storedActiveAccountIDs(for: outgoingProfile.id).map { Set($0) }
        let outgoingAccounts = accountsProviders.accounts
        let applied = HouseholdSyncRecords(profiles: profiles).apply(
            changes, currentAccounts: { accountsProviders.accounts },
            removeAccount: { id in
                if pendingSyncedServerPrompt?.id == id { pendingSyncedServerPrompt = nil }
                if accountsProviders.accounts.contains(where: { $0.id == id }) { removeAccount(id: id) }
            },
            applyShares: accountsProviders.applySyncedMediaShareLibraries,
            removeProfile: removeMediaAliases(forProfileID:)
        )
        if applied.descriptorsTouched {
            // Sign in first from any synced iCloud-Keychain credential, THEN recompute
            // the pending list — so a just-synced server the user already signed into
            // elsewhere connects silently instead of prompting for a manual sign-in.
            autoConnectFromSyncedCredentials()
            refreshPendingSyncedServers()
        }

        // A remote change can make a DIFFERENT profile active — a peer deleting
        // the one we were on falls back to `profiles.first` — and it can also
        // deliver a lock onto the profile we're already sitting in. Check the
        // MANDATORY gate before re-scoping, as tvOS does: `selectProfile` below
        // only raises a cancelable prompt, and cancelling it would reveal the
        // locked profile that's already active behind it.
        if enforceActiveProfileLock(leaving: outgoingProfile) {
            PlozzLog.sync.info("CloudSync: applied \(changes.count) exact change(s) — active profile locked")
            return
        }

        // Cosmetic sync is not a manual selection: reactivating the unchanged
        // profile would discard its Plex PIN proof, including an in-flight entry.
        if outgoingProfile.id != profiles.activeProfileID {
            selectProfile(profiles.activeProfileID)
        } else if outgoingProfile != profiles.activeProfile
            || outgoingNamespace != profiles.activeNamespace
            || outgoingMembership != profiles.storedActiveAccountIDs(for: profiles.activeProfileID).map({ Set($0) })
            || outgoingAccounts != accountsProviders.accounts {
            refreshActiveProfileConfiguration()
        } else if applied.settings.contains(profiles.activeProfileID) {
            // Preferences do not change source identity. Keep providers, indexing,
            // tracker imports and in-flight downloads alive across their updates.
            refreshActiveProfileSettings()
        }

        // If synced profiles just established an already-set-up household, dismiss any
        // first-run onboarding step that a race queued before they arrived — the user
        // already has profiles, so "use profiles?"/theme prompts are wrong here.
        clearFirstRunStepIfHouseholdSetUp()
    }

    /// Recompute the "servers from your other devices" list (synced descriptors this
    /// device isn't signed into and hasn't ignored), for display on iOS — and queue a
    /// one-time "set it up here?" prompt for any newly-detected media server. Mirrors
    /// tvOS `AppState.refreshPendingSyncedServers()`.
    func refreshPendingSyncedServers() {
        providerCredentialSync.reconcile()
        let store = PendingSyncedServersStore()
        let localIDs = Set(accountsProviders.accounts.map(\.id))
        // Household-removed (tombstoned) servers are hidden and never prompted here.
        let removedIDs = RemovedAccountsStore().removedIDs
        // If the queued prompt's server has since been signed in here (e.g. a synced
        // credential arrived and auto-connected) or was removed, drop the prompt.
        if let prompt = pendingSyncedServerPrompt,
           removedIDs.contains(prompt.id) || localIDs.contains(prompt.id) {
            pendingSyncedServerPrompt = nil
        }
        pendingSyncedServerCandidates = store.pending(excludingLocal: localIDs)
            .filter { !removedIDs.contains($0.id) }
        // Do not prompt before the separately delivered credentials arrive.
    }

    /// Stop surfacing a synced server the user doesn't want here.
    func ignorePendingSyncedServer(_ id: String) {
        var store = PendingSyncedServersStore()
        store.ignore(id)
        if pendingSyncedServerPrompt?.id == id { pendingSyncedServerPrompt = nil }
        refreshPendingSyncedServers()
    }

    /// The user dismissed / handled the current one-time server prompt.
    func clearPendingSyncedServerPrompt() { pendingSyncedServerPrompt = nil }

    /// Whether the delete UI should offer the "Everywhere" vs "This device" choice.
    /// Simply whether cross-device sync is on: enabling sync is the multi-device
    /// intent, and the destructive "Everywhere" action has its own second confirm — so
    /// we don't gate on live device detection (which lags iCloud propagation).
    var offersRemoveEverywhere: Bool { SyncSetupFeatureFlag().isEnabled }

    /// Whether the user has other devices on this iCloud account (a recently-seen
    /// device other than this one in the presence registry).
    var hasOtherHouseholdDevices: Bool {
        !HouseholdDevicesStore().otherDevices(excluding: deviceID).isEmpty
    }

    /// Servers detected from another device that genuinely need the user to act to
    /// bring them here — the trigger for the full-page "we found your setup" screen.
    ///
    /// PARAMOUNT: this must never include something the user already has, or the app
    /// would falsely announce "we found X" for a server that's already present. So it
    /// starts from `pendingSyncedServers` (already excludes the local roster and
    /// removed tombstones) and additionally drops anything that will silently
    /// auto-connect through the shared encrypted credential channel. Remaining
    /// entries need manual attention, such as a protected Silo profile or a
    /// device-local SSH key.
    var pendingServersNeedingSetup: [SyncedAccountDescriptor] {
        pendingSyncedServers.filter { !hasPortableCredential($0.id) }
    }

    var pendingSetupOffers: [SyncedAccountDescriptor] {
        guard providerCredentialSync.isReadyForManualSetup else { return [] }
        return PendingSyncedServersStore().setupOffers(
            from: pendingServersNeedingSetup.filter(\.provider.permitsCredentialTransfer)
        )
    }

    func deferDetectedSetup(_ ids: [String]) {
        var store = PendingSyncedServersStore()
        store.deferSetup(ids)
        if let prompt = pendingSyncedServerPrompt, ids.contains(prompt.id) {
            pendingSyncedServerPrompt = nil
        }
        refreshPendingSyncedServers()
    }

    /// Record this device in the household presence registry (so peers know it exists).
    func heartbeatHouseholdPresence() {
        guard !isOfflineMode else { return }
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        HouseholdDevicesStore().heartbeat(
            deviceID: deviceID,
            deviceName: DeviceDisplayName.current(fallback: UIDevice.current.name))
    }

    /// Remove a server from EVERY device on this iCloud account: publish a removal
    /// tombstone so peers sign it out and stop re-publishing it, remove it here, and
    /// push now. Reversible by re-adding the server anywhere.
    func removeAccountEverywhere(id: String) {
        var removed = RemovedAccountsStore()
        removed.markRemoved(id, at: Int(Date().timeIntervalSince1970))
        var pending = PendingSyncedServersStore()
        pending.removeSynced(id)
        removeAccount(id: id)   // local removal (also drops the portable credential)
        refreshPendingSyncedServers()
        scheduleCloudPublish()  // propagate the tombstone + delete the descriptor
    }

    /// Clear any household-removal tombstone for an account the user just (re)added.
    func clearRemovalTombstone(for id: String) {
        var removed = RemovedAccountsStore()
        guard removed.isRemoved(id) else { return }
        removed.clear(id)
        scheduleCloudPublish()
    }

    // MARK: Lifecycle + change observation

    func startCloudSyncIfEnabled() {
        if initialSetupRestoration.needsRestoration, !Self.isRunningUnitTests {
            restoreInitialICloudSetup()
            return
        }
        guard !isOfflineMode else { return }
        TraktSharedRefreshBootstrap.install(containerIdentifier: Self.cloudContainerIdentifier)
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        guard !Self.isRunningUnitTests else { return }
        let config = cloudSync
        guard let config else { return }
        Task {
            guard !isOfflineMode else { return }
            await config.activate()
        }
        armCloudConfigObservation()
        heartbeatHouseholdPresence()          // register this device in the household
        publishPortableCredentials()          // share this device's logins via iCloud Keychain
        autoConnectFromSyncedCredentials()    // pick up other devices' logins automatically
        refreshPendingSyncedServers()         // after auto-connect, so signed-in servers don't prompt
    }

    func armCloudConfigObservation() {
        guard cloudSync != nil else { return }
        withObservationTracking {
            _ = profiles.profiles
            _ = accountsProviders.accounts
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.scheduleCloudPublish()
                self?.armCloudConfigObservation()
            }
        }
    }

    func scheduleCloudPublish() {
        guard !isOfflineMode else { return }
        guard SyncSetupFeatureFlag().allowsAutomaticSync,
              cloudSync != nil else {
            return
        }
        let config = cloudSync
        cloudPublishTask?.cancel()
        cloudPublishTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            await config?.publishLocalChanges()
            guard !Task.isCancelled else { return }
            // A local sign-in/out changed the account set → refresh the credentials
            // shared via iCloud Keychain so the user's other devices track it.
            await MainActor.run { self?.publishPortableCredentials() }
        }
    }

    func completeICloudOnboarding(_ enabled: Bool) {
        guard syncSetup.needsOnboardingChoice else { return }
        if enabled {
            setSyncSetupEnabled(true)
        } else {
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

    func restoreInitialICloudSetup() {
        initialSetupRestoration.start(operation: { [weak self] in
            guard let self, SyncSetupFeatureFlag().allowsAutomaticSync, !self.isOfflineMode,
                  let config = self.cloudSync else { return false }
            let report = self.initialSetupRestoration.activityReporter()
            let fetched = await config.activate(initialSetupOnly: true, onInitialSetupActivity: { activity in
                await report(activity)
            })
            guard !Task.isCancelled, SyncSetupFeatureFlag().allowsAutomaticSync else { return false }
            report(nil)
            self.providerCredentialSync.reconcile()
            await self.providerCredentialSync.finishPendingRestoration()
            return fetched && !Task.isCancelled && SyncSetupFeatureFlag().allowsAutomaticSync && !self.isOfflineMode
                && self.providerCredentialSync.isReadyForManualSetup
        }, onRestored: { [weak self] in
            self?.finishInitialICloudSetup()
        })
    }

    func setUpManuallyAfterICloudRestore() {
        initialSetupRestoration.setUpManually(pause: { [weak self] in
            guard let self else { return }
            providerCredentialSync.cancel()
            cloudPublishTask?.cancel()
            portableCredentialPublisher.cancelPendingPublication()
            pendingSyncSetupOffer = nil
            await cloudSync?.deactivateAndCancel()
        }, onReady: { [weak self] in self?.continueManualICloudSetupIfReady() })
    }

    func continueManualICloudSetupIfReady() {
        guard !isOfflineMode, isActiveProfileAuthorized, !profiles.activeProfile.needsSetup,
              initialSetupRestoration.isManualSetupPending,
              initialSetupRestoration.phase == .hidden else { return }
        guard initialSetupRestoration.resumeAfterManualSetup(for: profiles.activeProfileID) else {
            resumeProfileOnboardingIfNeeded(manualICloudSetup: true)
            return
        }
        finishInitialICloudSetup()
    }

    private func finishInitialICloudSetup() {
        startCloudSyncIfEnabled()
        Task { await refreshSyncedTrackerSignIns() }
    }

    /// Turn cross-device Sync & Setup on/off. Enabling activates CloudKit sync;
    /// disabling stops publishing but never deletes the shared cloud config.
    func setSyncSetupEnabled(_ on: Bool) {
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
        if !on { initialSetupRestoration.cancel() }
        guard !isOfflineMode else { return }
        if !on {
            providerCredentialSync.cancel()
            cloudPublishTask?.cancel()
            portableCredentialPublisher.cancelPendingPublication()
        }
        let config = cloudSync
        guard let config else { return }
        if on {
            if !isInitialSetup {
                Task {
                    guard !isOfflineMode else { return }
                    await config.activate()
                    await refreshSyncedTrackerSignIns()
                }
            }
            armCloudConfigObservation()
            scheduleCloudPublish()
            heartbeatHouseholdPresence()
            publishPortableCredentials()
            autoConnectFromSyncedCredentials()
        } else {
            HouseholdDevicesStore().remove(deviceID: deviceID)
            Task { await config.deactivate() }
        }
    }

    /// Lightweight foreground pull (iOS). Same effect as tapping Sync Now's fetch.
    func syncCloudOnForeground() {
        guard !isOfflineMode else { return }
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        portableCredentialPublisher.cancelPendingPublication()
        providerCredentialSync.cancel()
        accountsProviders.reloadAccounts()
        let config = cloudSync
        Task {
            await config?.fetchNow()
            providerCredentialSync.reconcile()
            publishPortableCredentials()
        }
        heartbeatHouseholdPresence()
        checkForSyncSetupOffer()
        autoConnectFromSyncedCredentials()    // sign in from synced logins first…
        refreshPendingSyncedServers()         // …so already-synced servers don't prompt
    }

    /// Same-Apple-ID credential auto-skip (SOURCE side). If another of the user's
    /// devices is asking to be set up (it published a rendezvous to iCloud, e.g. an
    /// Apple TV the user just tapped "add my servers" on), SURFACE a one-tap confirm —
    /// we never push credentials silently. The single tap is neither typing a code nor
    /// re-signing in, so it stays zero-friction, but it keeps a human in the loop so a
    /// shared/stale Apple ID can't silently harvest tokens (matches Apple's "set up new
    /// device" pattern, which also confirms on the source).
    func checkForSyncSetupOffer() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync, pendingSyncSetupOffer == nil else { return }
        let localIDs = Set(accountsProviders.accounts.map(\.id))
        guard !localIDs.isEmpty else { return }         // nothing to give
        // Pairing hands another device this household's servers, profiles and
        // credentials, and the receiver opens in a grown-up profile. That is a
        // grown-up decision, so it isn't offered from inside an enforced Kids
        // Profile.
        guard !managementRequiresParentalPIN else { return }
        // Surface the freshest offer the user hasn't already declined — so declining
        // one device still lets another simultaneously-advertising device prompt. A
        // per-server request is only fulfillable if THIS device holds that account.
        guard let offer = syncSetup.discoverRendezvousTargets().first(where: { offer in
            guard !dismissedSyncSetupOfferKeys.contains(Self.offerKey(offer)) else { return false }
            if let requested = offer.requestedAccountID { return localIDs.contains(requested) }
            return true
        }) else { return }
        pendingSyncSetupOffer = offer
    }

    func makeSyncSetupSender() -> SyncSetupPairingModel {
        let profile = profiles.activeProfile
        let accounts = accountsProviders.accounts
        let scope = Set(accounts.map(\.connectionScopeKey))
        let identity = profile.plexPlaybackIdentityKey(for: accounts)
        return SyncSetupPairingModel(service: syncSetup, isAuthorized: { [weak self] in
            guard let self else { return false }
            let currentAccounts = self.accountsProviders.accounts
            return self.isActiveProfileAuthorized && !self.managementRequiresParentalPIN
                && self.profiles.activeProfileID == profile.id
                && Set(currentAccounts.map(\.connectionScopeKey)) == scope
                && self.profiles.activeProfile.plexPlaybackIdentityKey(for: currentAccounts) == identity
        })
    }

    /// The user declined — don't re-prompt for this exact offer.
    func declineSyncSetupOffer(_ offer: SyncPairingRendezvous) {
        dismissedSyncSetupOfferKeys.insert(Self.offerKey(offer))
        if pendingSyncSetupOffer == offer { pendingSyncSetupOffer = nil }
    }

    private static func offerKey(_ offer: SyncPairingRendezvous) -> String {
        offer.deviceID + ":" + offer.publicKeyData.base64EncodedString()
    }

    /// Reset a corrupted/divergent sync: wipe the iCloud zone and re-seed from this
    /// device. Local config is untouched.
    func resetCloudSync() {
        let config = cloudSync
        Task {
            await CloudSyncRecoveryFeedback.run(.reset, status: cloudSyncStatus, presenter: transientStatusPresenter) {
                guard let config else { return .unavailable }
                return await config.resetAndReseed()
            }
        }
    }

    /// Repair a device stuck not-receiving (stale change token): re-download the
    /// whole zone fresh. Non-destructive to the shared cloud data.
    func redownloadCloudSync() {
        let config = cloudSync
        Task {
            await CloudSyncRecoveryFeedback.run(.reload, status: cloudSyncStatus, presenter: transientStatusPresenter) {
                guard let config else { return .unavailable }
                return await config.redownloadFromCloud()
            }
        }
    }

    func prepareMediaAliasLedger() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.mediaAliasLedger.loadProfiles(
                    self.profiles.profiles.map(\.id)
                )
                try await self.mediaAliasLedger.activate(
                    profileID: self.profiles.activeProfileID
                )
                await self.prepareUniversalWatchlist()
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
    /// Snapshot mutations only schedule cloud capture; they must not recursively
    /// prepare the model or fetch provider watchlists.
    func armMediaAliasObservation() {
        withObservationTracking {
            _ = profiles.profiles
            _ = profiles.activeProfileID
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                do {
                    try await self.mediaAliasLedger.loadProfiles(
                        self.profiles.profiles.map(\.id)
                    )
                    try await self.mediaAliasLedger.activate(
                        profileID: self.profiles.activeProfileID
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
        await MediaSyncRecords(profiles: profiles, aliases: mediaAliasLedger, watchlist: universalWatchlist)
            .capture(fallback: fallback)
    }

    func applyMediaStateSyncRecords(
        _ changes: SyncLocalChanges, localCaptureDigests: [SyncRecordID: Data]? = nil
    ) async {
        await MediaSyncRecords(profiles: profiles, aliases: mediaAliasLedger, watchlist: universalWatchlist)
            .apply(changes, localCaptureDigests: localCaptureDigests,
                   announceUniversalWatchlistDidChange: { announceUniversalWatchlistDidChange() },
                   scheduleCloudPublish: { scheduleCloudPublish() })
    }

    @discardableResult
    func eraseCloudSyncData() -> Task<Void, Never> {
        let profileID = profiles.activeProfileID
        return Task { @MainActor in
            await CloudSyncRecoveryFeedback.run(.erase, status: cloudSyncStatus, presenter: transientStatusPresenter) {
                await self.performCloudSyncErasure(profileID: profileID)
            }
        }
    }

    private func eraseCloudServerData(
        authorized: @escaping @Sendable () async -> Bool
    ) async -> CloudSyncRecoveryResult {
        #if DEBUG
        // CloudConfigSyncService deliberately refuses real CloudKit erasure under
        // XCTest. Keep that guard intact and replace only its remote boundary.
        if Self.isRunningUnitTests, let cloudServerErasureForTesting {
            return await cloudServerErasureForTesting()
        }
        #endif
        guard let config = cloudSync else { return .unavailable }
        return await config.eraseAllServerData(
            trackerStores: TrackerTokenSyncBridge.erasureStores(profileNamespaces: profiles.profiles.map {
                $0.settingsNamespace(isDefault: profiles.isDefault($0))
            }),
            authorized: authorized,
            stopSync: { @MainActor in self.setSyncSetupEnabled(false) }
        )
    }

    private func performCloudSyncErasure(profileID: String) async -> CloudSyncRecoveryResult {
        let authorized: @Sendable () async -> Bool = { @MainActor [weak self] in
            guard let self else { return false }
            return self.profiles.activeProfileID == profileID
                && !self.profiles.activeProfile.isKids && !self.managementRequiresParentalPIN
        }
        guard await authorized() else { return .unavailable }
        let result = await eraseCloudServerData(authorized: authorized)
        guard result == .completed else { return result }
        guard await authorized() else { return .interrupted }
        do {
            try providerCredentialSync.eraseLocalState()
            try TrackerTokenSyncBridge.eraseLocalTokens()
            try await removeAllPortableCredentials()
            guard await authorized() else { return .interrupted }
            try LiveTVSourceStorage.eraseAllSources()
            try LiveTVLastSeenStore.erase(
                profileIDs: profiles.profiles.map(\.id), secureStore: LiveTVSourceStorage.catalogSecrets()
            )
            for id in profiles.profiles.map(\.id) {
                guard await authorized() else { return .interrupted }
                try await mediaAliasLedger.removeProfile(id)
                try universalWatchlist.removeProfile(id)
            }
            guard await authorized() else { return .interrupted }
            resetLiveTVPortableSync()
            return resetToFirstRunForDebugging(afterSyncErasure: true) ? .completed : .failed
        } catch {
            PlozzLog.sync.error("iCloud data erased, but local reset failed (code \((error as NSError).code))")
            return .failed
        }
    }
}
#endif
