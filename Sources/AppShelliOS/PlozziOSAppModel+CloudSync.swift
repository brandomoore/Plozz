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
import SchedulesDirectService
import SeerService
import UIKit

// MARK: - PlozziOSAppModel + CloudKit config auto-sync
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
        channels.append(LiveTVChannelLogoRuntime.syncChannel(
            stateFileURL: syncDir.appendingPathComponent("cloud-live-tv-logos-v1.json"),
            publish: { [weak model] in Task { await model?.cloudSync?.publishLocalChanges() } }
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
            autoConnectFromSyncedCredentials()
            refreshPendingSyncedServers()
        }

        // Sync can lock the current profile or activate another locked profile. A
        // cancelable selection prompt would expose it on dismissal, so enforce the lock
        // first.
        if enforceActiveProfileLock(leaving: outgoingProfile) {
            PlozzLog.sync.info("CloudSync: applied \(changes.count) exact change(s) — active profile locked")
            return
        }

        if outgoingProfile.id != profiles.activeProfileID {
            selectProfile(profiles.activeProfileID)
        } else if outgoingProfile != profiles.activeProfile
            || outgoingNamespace != profiles.activeNamespace
            || outgoingMembership != profiles.storedActiveAccountIDs(for: profiles.activeProfileID).map({ Set($0) })
            || outgoingAccounts != accountsProviders.accounts {
            refreshActiveProfileConfiguration()
        } else if applied.settings.contains(profiles.activeProfileID) {
            refreshActiveProfileSettings()
        }

        clearFirstRunStepIfHouseholdSetUp()
    }

    func refreshPendingSyncedServers() {
        providerCredentialSync.reconcile()
        let store = PendingSyncedServersStore()
        let localIDs = Set(accountsProviders.accounts.map(\.id))
        let removedIDs = RemovedAccountsStore().removedIDs
        if let prompt = pendingSyncedServerPrompt,
           removedIDs.contains(prompt.id) || localIDs.contains(prompt.id) {
            pendingSyncedServerPrompt = nil
        }
        pendingSyncedServerCandidates = store.pending(excludingLocal: localIDs)
            .filter { !removedIDs.contains($0.id) }
    }

    func ignorePendingSyncedServer(_ id: String) {
        var store = PendingSyncedServersStore()
        store.ignore(id)
        if pendingSyncedServerPrompt?.id == id { pendingSyncedServerPrompt = nil }
        refreshPendingSyncedServers()
    }

    func clearPendingSyncedServerPrompt() { pendingSyncedServerPrompt = nil }

    var offersRemoveEverywhere: Bool { SyncSetupFeatureFlag().isEnabled }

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

    func heartbeatHouseholdPresence() {
        guard !isOfflineMode else { return }
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        HouseholdDevicesStore().heartbeat(
            deviceID: deviceID,
            deviceName: DeviceDisplayName.current(fallback: UIDevice.current.name))
    }

    func removeAccountEverywhere(id: String) {
        var removed = RemovedAccountsStore()
        removed.markRemoved(id, at: Int(Date().timeIntervalSince1970))
        var pending = PendingSyncedServersStore()
        pending.removeSynced(id)
        removeAccount(id: id)   // local removal (also drops the portable credential)
        refreshPendingSyncedServers()
        scheduleCloudPublish()  // propagate the tombstone + delete the descriptor
    }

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

    /// A shared or stale Apple ID can advertise a setup request. Require confirmation on the
    /// sending device before releasing credentials.
    func checkForSyncSetupOffer() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync, pendingSyncSetupOffer == nil else { return }
        let localIDs = Set(accountsProviders.accounts.map(\.id))
        guard !localIDs.isEmpty else { return }         // nothing to give
        guard !managementRequiresParentalPIN else { return }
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

    func declineSyncSetupOffer(_ offer: SyncPairingRendezvous) {
        dismissedSyncSetupOfferKeys.insert(Self.offerKey(offer))
        if pendingSyncSetupOffer == offer { pendingSyncSetupOffer = nil }
    }

    private static func offerKey(_ offer: SyncPairingRendezvous) -> String {
        offer.deviceID + ":" + offer.publicKeyData.base64EncodedString()
    }

    func resetCloudSync() {
        let config = cloudSync
        Task {
            await CloudSyncRecoveryFeedback.run(.reset, status: cloudSyncStatus, presenter: transientStatusPresenter) {
                guard let config else { return .unavailable }
                return await config.resetAndReseed()
            }
        }
    }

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
        let namespace = profileID == profiles.rootNamespaceOwnerID ? nil : profileID
        LiveTVFavoriteFilterStore.purge(namespace: namespace)
        LiveTVLineupStore.purge(namespace: namespace)
        LiveTVViewSettingsStore.purge(namespace: namespace)
        let guideAccount = SchedulesDirectService.standard(namespace: namespace)
        Task { await guideAccount.purgeProfile() }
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
