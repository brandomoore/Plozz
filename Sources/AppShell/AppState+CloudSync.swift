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

// MARK: - CloudSyncUIModel
@MainActor
@Observable
public final class CloudSyncUIModel {
    public internal(set) var pendingSyncedServers: [SyncedAccountDescriptor] = []
    public var pendingServerPrompt: SyncedAccountDescriptor?
    public var pendingSyncSetupOffer: SyncPairingRendezvous?
    public init() {}
}

// MARK: - AppState + CloudKit config auto-sync
extension AppState {

    private static let cloudContainerIdentifier = AppInstallation.current.cloudContainerIdentifier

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

    /// Only one CKSyncEngine can be active per private database, so all channels must use the
    /// same engine.
    static func makeCloudSync(for appState: AppState) -> CloudConfigSyncService? {
        TraktSharedRefreshBootstrap.install(containerIdentifier: cloudContainerIdentifier)
        // tvOS can deny creation of Application Support. Caches is safe because
        // CKSyncEngine can rebuild purged state.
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
        ) { [weak appState] _ in
            Task { @MainActor in
                guard let appState else { return }
                await appState.refreshSyncedTrackerSignIns()
            }
        }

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
        channels.append(LiveTVChannelLogoRuntime.syncChannel(
            stateFileURL: syncDir.appendingPathComponent("cloud-live-tv-logos-v1.json"),
            publish: { [weak appState] in Task { await appState?.cloudSync?.publishLocalChanges() } }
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

    public func syncCloudOnForeground() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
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

    public func checkForSyncSetupOffer() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync,
              !isPresentingSyncSetup,
              cloudSyncUI.pendingSyncSetupOffer == nil else { return }
        let localIDs = Set(accountsProviders.accounts.map(\.id))
        guard !localIDs.isEmpty else { return }   // nothing to give
        guard !profileFlow.managementRequiresParentalPIN else { return }
        guard let offer = syncSetup.discoverRendezvousTargets().first(where: { offer in
            guard !dismissedSyncSetupOfferKeys.contains(Self.syncSetupOfferKey(offer)) else { return false }
            if let requested = offer.requestedAccountID { return localIDs.contains(requested) }
            return true
        }) else { return }
        cloudSyncUI.pendingSyncSetupOffer = offer
    }

    public func declineSyncSetupOffer(_ offer: SyncPairingRendezvous) {
        dismissedSyncSetupOfferKeys.insert(Self.syncSetupOfferKey(offer))
        if cloudSyncUI.pendingSyncSetupOffer == offer {
            cloudSyncUI.pendingSyncSetupOffer = nil
        }
    }

    private static func syncSetupOfferKey(_ offer: SyncPairingRendezvous) -> String {
        offer.deviceID + ":" + offer.publicKeyData.base64EncodedString()
    }

    /// tvOS push and iCloud key-value delivery are unreliable while the app sits idle in the
    /// foreground, so setup offers and household removals need polling.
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

    public func resetCloudSync() {
        let config = cloudSync
        Task {
            await CloudSyncRecoveryFeedback.run(.reset, status: cloudSyncStatus, presenter: transientStatusPresenter) {
                guard let config else { return .unavailable }
                return await config.resetAndReseed()
            }
        }
    }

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

    /// Recapturing an applied remote record must reproduce its exact bytes or sync can
    /// overwrite it as a local edit. Exclude tokens and the device's active profile choice.
    public func captureSyncRecords(fallback: [SyncRecordID: Data]) -> [SyncRecordID: Data] {
        HouseholdSyncRecords(profiles: profilesModel).capture(
            accounts: accountsProviders.accounts, deviceName: DeviceDisplayName.current(fallback: "Apple TV"),
            kind: "tv", fallback: fallback
        )
    }

    public func clearRemoteDerivedSyncState() {
        var store = PendingSyncedServersStore()
        store.removeAll()
        var removed = RemovedAccountsStore()
        removed.removeAll()
        refreshPendingSyncedServers()
    }

    // MARK: Apply side (V3 exact apply)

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
        if applied.descriptorsTouched { refreshPendingSyncedServers() }

        if outgoingProfile != profilesModel.activeProfile
            || outgoingNamespace != profilesModel.activeNamespace
            || outgoingMembership != profilesModel.storedActiveAccountIDs(for: profilesModel.activeProfileID)
            || outgoingAccounts != accountsProviders.accounts
            || applied.settings.contains(profilesModel.activeProfileID) {
            rebuildSettingsModels()
        }
        profileFlow.enforceLockOnActiveProfile(leaving: outgoingProfile)
        PlozzLog.sync.info("CloudSync: applied \(changes.count) exact change(s)")
    }

    // MARK: Pending synced servers

    public func refreshPendingSyncedServers() {
        providerCredentialSync.reconcile()
        let store = PendingSyncedServersStore()
        let localIDs = Set(accountsProviders.accounts.map(\.id))
        let removedIDs = RemovedAccountsStore().removedIDs
        if let prompt = cloudSyncUI.pendingServerPrompt,
           removedIDs.contains(prompt.id) || localIDs.contains(prompt.id) {
            cloudSyncUI.pendingServerPrompt = nil
        }
        cloudSyncUI.pendingSyncedServers = store.pending(excludingLocal: localIDs)
            .filter { !removedIDs.contains($0.id) }
    }

    public var offersRemoveEverywhere: Bool { SyncSetupFeatureFlag().isEnabled }

    func heartbeatHouseholdPresence() {
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        HouseholdDevicesStore().heartbeat(
            deviceID: accountsProviders.accountStore.deviceID(),
            deviceName: DeviceDisplayName.current(fallback: "Apple TV"))
    }

    public func removeAccountEverywhere(id: String) {
        var removed = RemovedAccountsStore()
        removed.markRemoved(id, at: Int(Date().timeIntervalSince1970))
        var pending = PendingSyncedServersStore()
        pending.removeSynced(id)
        removeAccount(id: id)   // local removal (also retires credentials)
        refreshPendingSyncedServers()
        scheduleCloudPublish()  // propagate the tombstone + delete the descriptor
    }

    public func clearRemovalTombstone(for id: String) {
        var removed = RemovedAccountsStore()
        guard removed.isRemoved(id) else { return }
        removed.clear(id)
        scheduleCloudPublish()
    }

    public func ignorePendingSyncedServer(_ id: String) {
        var store = PendingSyncedServersStore()
        store.ignore(id)
        if cloudSyncUI.pendingServerPrompt?.id == id { cloudSyncUI.pendingServerPrompt = nil }
        cloudSyncUI.pendingSyncedServers = store.pending(excludingLocal: Set(accountsProviders.accounts.map(\.id)))
    }

    public func clearPendingServerPrompt() { cloudSyncUI.pendingServerPrompt = nil }

    // MARK: Lifecycle + change observation

    func startCloudSyncIfEnabled(deferForHome: Bool = false) {
        TraktSharedRefreshBootstrap.install(containerIdentifier: Self.cloudContainerIdentifier)
        guard SyncSetupFeatureFlag().allowsAutomaticSync else { return }
        // Touching a CloudKit container without the iCloud entitlement traps the XCTest
        // process rather than returning an error.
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

    static var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
    }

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
        let namespace = profileID == profilesModel.rootNamespaceOwnerID ? nil : profileID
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
