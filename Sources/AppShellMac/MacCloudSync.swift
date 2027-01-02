#if os(macOS)
import CloudSyncRuntime
import CoreModels
import CoreNetworking
import CoreSecureStore
import FeatureAuthCore
import FeatureLiveTVCore
import FeatureSyncCloud
import FeatureSyncSetup
import FeatureWatchlistCore
import Foundation
import Observation

@MainActor @Observable
final class MacCloudSync {
    let status = CloudSyncStatus()
    let restoration: InitialSetupRestoration
    let available: Bool
    let aliases: MediaAliasLedgerModel
    let watchlist: WatchlistModel
    let defaults: UserDefaults
    private let flag: SyncSetupFeatureFlag
    private(set) var enabled: Bool
    private(set) var needsChoice: Bool
    private(set) var pending: [SyncedAccountDescriptor] = []
    private(set) var offers: [SyncPairingRendezvous] = []
    var suggestedServer: SyncedAccountDescriptor?
    private(set) var credentials: ProviderCredentialSync?
    private(set) var liveTV: LiveTVPortableSyncBridge?
    private(set) var service: CloudConfigSyncService?
    private(set) var setup: SyncSetupService?
    private(set) var starting = false
    private(set) var syncingManually = false
    private(set) var recoveryMessage: LocalizedStringResource?
    var problem: LocalizedStringResource?
    @ObservationIgnored private weak var session: MacSession?
    @ObservationIgnored private var profiles: ProfilesModel?
    @ObservationIgnored private var store: AccountStore?
    @ObservationIgnored private var publish: Task<Void, Never>?
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var lastCapture: [SyncRecordID: Data]?
    @ObservationIgnored private var didRestoreProfiles = false
    @ObservationIgnored private var publishAll = false
    @ObservationIgnored private var liveSnapshot: LiveTVPortableChangeSnapshot?
    @ObservationIgnored private var liveAccount = LiveTVSyncAccount()
    @ObservationIgnored private var droppedObserver: NSObjectProtocol?
    private static let container = AppInstallation.current.cloudContainerIdentifier

    init(defaults: UserDefaults, directory: URL?) {
        self.defaults = defaults
        flag = SyncSetupFeatureFlag(defaults: defaults)
        flag.prepareForLaunch(hasExistingInstallation: false)
        available = CloudTraktRefreshTransport.isAvailable(containerIdentifier: Self.container)
        if available {
            Self.prepareCredentialRestore(defaults: defaults, installation: MacKeychainScope.current.installation)
        }
        needsChoice = available && flag.needsOnboardingChoice
        enabled = available && flag.isEnabled
        restoration = InitialSetupRestoration(flag: flag)
        aliases = MediaAliasLedgerModel(storageDirectory: directory?.appendingPathComponent("Aliases", isDirectory: true))
        watchlist = WatchlistModel(storageDirectory: directory?.appendingPathComponent("Watchlist", isDirectory: true))
        if available { TraktSharedRefreshBootstrap.install(containerIdentifier: Self.container) }
    }

    static func prepareCredentialRestore(defaults: UserDefaults, installation: UUID) {
        let key = "com.plozz.mac.sync.keychainScope"
        guard defaults.string(forKey: key) != installation.uuidString else { return }
        let flag = SyncSetupFeatureFlag(defaults: defaults)
        if flag.allowsAutomaticSync && !flag.needsLaunchPreparation {
            flag.isInitialRestorationPending = true
        }
        defaults.set(installation.uuidString, forKey: key)
    }

    func attach(to session: MacSession, store: AccountStore, profiles: ProfileStore) throws {
        guard self.store !== store || (available && service == nil) else { return }
        let model = try ProfilesModel(preparingForLaunch: profiles)
        try model.refreshPersistedHousehold()
        if needsChoice, model.firstRunProfileSetupComplete {
            flag.isEnabled = false
            needsChoice = false
        }
        self.session = session
        self.store = store
        self.profiles = model
        setup = SyncSetupService(
            flag: flag,
            beaconStore: available ? UbiquitousPresenceBeaconStore() : InMemoryPresenceBeaconStore(),
            rendezvousStore: available ? UbiquitousPairingRendezvousStore() : InMemoryPairingRendezvousStore(),
            deviceID: { store.deviceID() },
            deviceName: { [defaults] in DeviceDisplayName.current(fallback: "Mac", defaults: defaults) },
            isConfigured: { !store.loadAccounts().isEmpty },
            configProvider: { [defaults] in
                try model.refreshPersistedHousehold()
                return try .household(accounts: store.confirmedSyncAccounts(), profiles: model, defaults: defaults)
            },
            secretsProvider: { .portable(accounts: store.loadAccounts(), store: store) }
        )
        guard available else { return }
        guard let base = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true),
              let directory = LiveTVPortableSyncBridge.storageDirectory() else {
            problem = "iCloud sync is unavailable"
            return
        }
        problem = nil
        // A cursor from another Keychain installation can skip unchanged server records,
        // and that installation owns the sealed ledgers.
        let sync = base.appendingPathComponent("PlozzSync", isDirectory: true)
            .appendingPathComponent(MacKeychainScope.current.installation.uuidString, isDirectory: true)
        let credentials = ProviderCredentialSync(
            accounts: store, defaults: defaults,
            enabled: { [flag] in flag.allowsAutomaticSync && !OfflineMode.shared.isEnabled },
            canRestore: { [weak self] in self?.canRestoreSignIns() == true },
            didRestore: { [weak self] in self?.accountsChanged() },
            onProgress: { [weak self] in self?.restoration.recordProgress() }
        )
        self.credentials = credentials
        let bridge = LiveTVPortableSyncBridge.makeRuntime(profiles: model, directory: directory)
        liveTV = bridge
        liveSnapshot = LiveTVPortableChangeSnapshot(profiles: model, defaults: defaults)
        let media = CloudConfigSyncService.ChannelConfiguration(
            schema: .mediaStateV1, stateFileURL: sync.appendingPathComponent("cloud-media-state-v1.json"),
            captureRecords: { [weak self] fallback in
                guard let self else { return fallback }
                return await self.captureMedia(fallback)
            },
            applyRecords: { [weak self] changes in await self?.applyMedia(changes, digests: nil) },
            applySnapshot: { [weak self] snapshot in
                await self?.applyMedia(snapshot.changes, digests: snapshot.localCaptureDigests)
            }
        )
        let trackers = CloudConfigSyncService.ChannelConfiguration(
            schema: .trackerTokensV1, stateFileURL: sync.appendingPathComponent("cloud-tracker-tokens-v1.json"),
            captureRecords: { TrackerTokenSyncBridge.capture(fallback: $0) },
            applyRecords: { _ = TrackerTokenSyncBridge.apply($0) },
            onAccountSwitch: { await TraktSharedRefreshBootstrap.synchronizeKnownAccounts() }
        )
        let channels = [
            media, trackers,
            credentials.channel(stateFileURL: sync.appendingPathComponent("cloud-provider-credentials-v1.sealed")),
            credentials.seerChannel(SeerCredentialSync(enabled: { [flag] in flag.allowsAutomaticSync && !OfflineMode.shared.isEnabled },
                roster: { [weak self] in
                    guard let self, canRestoreSignIns() else { return [] }
                    return try model.confirmedSourceRoster()
                }, restored: { [weak session] ids in
                    guard let session, ids.contains(session.profileID),
                          let discovery = session.viewer?.discovery, discovery.authorized else { return }
                    discovery.retryStorage()
                }), in: sync),
            LiveTVSyncChannels.makeLiveTVSyncChannel(bridge: bridge,
                stateFileURL: sync.appendingPathComponent("cloud-live-tv-state-v1.json")),
            LiveTVSyncChannels.makeLiveTVSourceSyncChannel(bridge: bridge.sourceSync,
                stateFileURL: sync.appendingPathComponent("cloud-live-tv-sources-v1.sealed")),
            DroppedShowSyncChannel.make(profiles: { [weak self] in self?.profiles },
                stateFileURL: sync.appendingPathComponent("cloud-dropped-shows-v1.json"))
        ]
        if droppedObserver == nil {
            droppedObserver = NotificationCenter.default.addObserver(
                forName: .droppedShowsDidChange, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.schedulePublish() }
            }
        }
        service = CloudConfigSyncService(.init(
            containerIdentifier: Self.container, stateFileURL: sync.appendingPathComponent("cloud-config-v3.json"),
            isEnabled: { [flag] in flag.allowsAutomaticSync && !OfflineMode.shared.isEnabled },
            captureRecords: { [weak self] fallback in await self?.capture(fallback) ?? fallback },
            applyRecords: { [weak self] changes in await self?.apply(changes) },
            onAccountSwitch: { [weak self] in await self?.accountChanged() },
            status: status
        ), channels: channels)
        SyncedTokenRegistry.shared.setChangeHandler { [weak self] in
            Task { @MainActor in self?.schedulePublish() }
        }
        observeMedia()
        observeAccount()
        if needsChoice, let setup {
            restoration.prepareFirstSetup(setup, profiles: model) { [weak self] in
                guard let self else { return }
                needsChoice = false
                enabled = true
                start()
            }
        } else if enabled {
            start()
        }
    }

    private func observeAccount() {
        let state = withObservationTracking {
            (status.phase == .signedOut, status.accountTag)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeAccount() }
        }
        if liveAccount.changed(isSignedOut: state.0, tag: state.1, defaults: defaults) {
            liveTV?.accountDidChange()
        }
    }

    func retryAttachment() {
        guard let session, let store, available, service == nil else { return }
        do { try attach(to: session, store: store, profiles: ProfileStore(defaults: defaults)) }
        catch { problem = "Couldn’t open your accounts." }
    }

    private func canRestoreSignIns() -> Bool {
        guard let session, !session.switchingProfile, let profiles, let store,
              session.canManageProfiles || restoration.needsRestoration else { return false }
        do {
            try profiles.refreshPersistedHousehold()
            guard !profiles.managementRequiresParentalPIN else { return false }
            let removed = RemovedAccountsStore(defaults: defaults).removedIDs
            try profiles.prepareSourceMemberships {
                let legacy = try store.legacySourceSelection()
                return (legacy.active.filter { !removed.contains($0) }, legacy.playlists)
            }
            return !profiles.managementRequiresParentalPIN
        } catch {
            PlozzLog.sync.error("Could not verify Mac household membership for server restoration")
            return false
        }
    }

    func capture(_ fallback: [SyncRecordID: Data]) -> [SyncRecordID: Data] {
        guard let profiles, let store else { return fallback }
        do {
            try profiles.refreshPersistedHousehold()
            let records = HouseholdSyncRecords(profiles: profiles, defaults: defaults).capture(
                accounts: try store.confirmedSyncAccounts(), deviceName: DeviceDisplayName.current(fallback: "Mac", defaults: defaults),
                kind: "mac", fallback: fallback
            )
            lastCapture = records
            return records
        } catch {
            problem = "Some local data could not be prepared for sync. Saved data has not been removed."
            PlozzLog.sync.error("Mac household snapshot unavailable; retaining the sync baseline")
            return fallback
        }
    }

    func apply(_ changes: SyncLocalChanges) {
        guard let profiles, let store, let session else { return }
        do {
            try profiles.refreshPersistedHousehold()
            let localIDs = Set(try store.confirmedSyncAccounts().map(\.id))
            let result = HouseholdSyncRecords(profiles: profiles, defaults: defaults).apply(
                changes, currentAccounts: store.loadAccounts,
                removeAccount: { id in
                    guard localIDs.contains(id) else { return }
                    do { try store.remove(id: id) }
                    catch { self.problem = "Couldn’t remove this account." }
                }, applyShares: { descriptors in
                    let ids = Set(store.loadAccounts().filter { $0.server.provider == .mediaShare }.map(\.id))
                    for descriptor in descriptors where descriptor.provider == .mediaShare && ids.contains(descriptor.id) {
                        do { _ = try store.updateMediaShareLibrary(from: descriptor) }
                        catch { self.problem = "Couldn’t update the shared library." }
                    }
                }, removeProfile: { [weak self] id in self?.removeMedia(profileID: id) }
            )
            if !result.receivedProfiles.isEmpty { didRestoreProfiles = true }
            try profiles.refreshPersistedHousehold()
            try session.reconcileCloudHousehold(profiles, changedSettings: result.settings)
            if result.descriptorsTouched || !result.memberships.isEmpty { credentials?.reconcile() }
            refreshPending()
        } catch {
            session.suspendCloudViewer()
            problem = "Couldn’t open your accounts."
            PlozzLog.sync.error("Could not verify the applied iCloud household; access suspended")
        }
    }

    private func accountsChanged() {
        guard let profiles, let session else { return }
        session.portraits.invalidate()
        do {
            try profiles.refreshPersistedHousehold()
            try session.reconcileCloudHousehold(profiles, changedSettings: [])
        } catch {
            session.suspendCloudViewer()
            problem = "Couldn’t open your accounts."
        }
        refreshPending()
    }

    private func accountChanged() {
        publish?.cancel()
        credentials?.cancel()
        publishAll = false
        var descriptors = PendingSyncedServersStore(defaults: defaults)
        var removed = RemovedAccountsStore(defaults: defaults)
        descriptors.removeAll()
        removed.removeAll()
        lastCapture = nil
        pending = []
        offers = []
        if suggestedServer != nil {
            session?.choosingServer = false
            suggestedServer = nil
        }
        didRestoreProfiles = false
    }

    func refreshPending() {
        guard let store, let session, session.canManageProfiles, session.activeProfile?.isKids == false else {
            pending = []; offers = []; return
        }
        let removed = RemovedAccountsStore(defaults: defaults).removedIDs
        do {
            let signedIn = Set(try store.confirmedSyncAccounts().map(\.id))
            let ids = Set(try profiles?.confirmedSourceMembership(for: session.profileID) ?? [])
            pending = PendingSyncedServersStore(defaults: defaults).pending(excludingLocal: signedIn)
                .filter { !removed.contains($0.id) && ids.contains($0.id) }
            offers = enabled && flag.allowsAutomaticSync && !OfflineMode.shared.isEnabled && !signedIn.isEmpty
                ? setup?.discoverRendezvousTargets().filter { $0.requestedAccountID.map(signedIn.contains) ?? true } ?? []
                : []
        } catch {
            pending = []
            offers = []
            PlozzLog.sync.error("Could not confirm Mac setup membership")
        }
    }

    func ignore(_ descriptor: SyncedAccountDescriptor) {
        guard session?.canManageSync == true, pending.contains(descriptor) else { return }
        var descriptors = PendingSyncedServersStore(defaults: defaults)
        descriptors.ignore(descriptor.id)
        refreshPending()
    }

    func signedIn(_ accounts: [Account]) {
        var removed = RemovedAccountsStore(defaults: defaults)
        var descriptors = PendingSyncedServersStore(defaults: defaults)
        for account in accounts {
            if removed.isRemoved(account.id) { removed.clear(account.id) }
            descriptors.unignore(account.id)
            credentials?.didAuthenticateLocally(accountID: account.id)
        }
        refreshPending()
        schedulePublish()
    }

    func signedOut(_ account: Account, everywhere: Bool) {
        var descriptors = PendingSyncedServersStore(defaults: defaults)
        if everywhere {
            var removed = RemovedAccountsStore(defaults: defaults)
            removed.markRemoved(account.id, at: Int(Date().timeIntervalSince1970))
            descriptors.removeSynced(account.id)
        } else if enabled {
            descriptors.upsertSynced(SyncedAccountDescriptor(account: account).sanitizingURLs())
            descriptors.ignore(account.id)
        }
        refreshPending()
        schedulePublish()
    }

    func makePairingModel() throws -> SyncSetupPairingModel {
        guard let setup, let session, let viewer = session.viewer, let store, session.canManageSync,
              session.canPresentDeviceSetup else { throw AppError.accessRestricted }
        _ = try session.managementModel()
        let accounts = try store.confirmedSyncAccounts()
        let roster = session.roster
        let accountTag = status.accountTag
        let scope = Set(accounts.map(\.connectionScopeKey))
        let authorizations = accounts.reduce(into: [String: LocalAuthorization]()) { result, account in
            result[account.id] = .init(id: account.id, state: .authorized, deviceID: account.deviceID,
                                       trustedOrigins: [LocalAuthorization.origin(of: account.server.baseURL)])
        }
        return SyncSetupPairingModel(service: setup, isAuthorized: { [weak session, weak viewer] in
            guard let session, let viewer, session.viewer === viewer, session.canManageSync, session.roster == roster,
                  session.canPresentDeviceSetup, session.cloud.status.accountTag == accountTag,
                  (try? session.validateManagementAccess()) != nil,
                  let current = try? store.confirmedSyncAccounts() else { return false }
            return Set(current.map(\.connectionScopeKey)) == scope
        }, existingAuthorizations: { authorizations })
    }

    func receive(_ transfer: SyncSetupService.ReceivedSetup, server: SyncedAccountDescriptor?) throws -> SyncSetupService.ApplyOutcome {
        guard let session, session.canManageSync, let store, let profiles, !status.isRecovering,
              !OfflineMode.shared.isEnabled else { throw AppError.accessRestricted }
        _ = try session.managementModel()
        try profiles.refreshPersistedHousehold()
        let configured = profiles.firstRunProfileSetupComplete
        let config = transfer.config
        let incoming = server == nil ? config.profiles.map(\.profile) : []
        let ids = Set(config.accounts.map(\.id))
        guard ids.count == config.accounts.count, !ids.isEmpty || !incoming.isEmpty,
              transfer.application.needsReverification.isEmpty,
              Set(incoming.map(\.id)).count == incoming.count else { throw AppError.invalidResponse }
        if let server {
            guard pending.contains(server), config.accounts.contains(where: {
                $0.id == server.id && $0.serverID == server.serverID && $0.provider == server.provider && $0.userID == server.userID
            }) else { throw AppError.accessRestricted }
        }
        let existing = Set(try store.confirmedSyncAccounts().map(\.id))
        guard transfer.application.authorizedAuthorizations.allSatisfy({ !existing.contains($0.id) }) else {
            throw AppError.accessRestricted
        }
        let outcome = transfer.installAccounts(in: store, restrictingTo: server?.id) {
            try profiles.prepareSourceMemberships { try store.legacySourceSelection() }
        }
        guard !outcome.isTotalCredentialFailure else { return outcome }
        var descriptors = PendingSyncedServersStore(defaults: defaults)
        transfer.retainPendingServers(in: &descriptors, restrictToAccountID: server?.id)
        do {
            profiles.importProfiles(incoming)
            for profile in incoming {
                guard let local = profiles.profiles.first(where: { $0.id == profile.id }) else { throw AppError.invalidResponse }
                try profiles.confirmPersistedProfile(local)
                if configured && profile.id == ProfileStore.defaultProfileID { continue }
                if let snapshot = config.profileSettings.first(where: { $0.profileID == profile.id }) {
                    ProfileSettingsTransfer.apply(snapshot.entries, namespace: local.settingsNamespace(isDefault: profiles.isDefault(local)),
                                                  defaults: defaults)
                }
            }
            profiles.applySetupMemberships(from: config, receiverWasConfigured: configured, restrictToAccountID: server?.id)
            _ = try profiles.confirmedAccountMemberships()
            let added = try store.confirmedSyncAccounts().filter { !existing.contains($0.id) }
            var removed = RemovedAccountsStore(defaults: defaults)
            for account in added {
                if removed.isRemoved(account.id) { removed.clear(account.id) }
                descriptors.unignore(account.id)
            }
            try profiles.refreshPersistedHousehold()
            try session.reconcileCloudHousehold(profiles, changedSettings: Set(incoming.map(\.id)))
            if !configured && !incoming.isEmpty {
                session.finishCloudSetup()
                if profiles.firstRunProfileSetupComplete { setupCompleted(profileID: session.profileID) }
            }
            refreshPending()
            if outcome.isPartialFailure { problem = "Some servers still need sign-in." }
            schedulePublish()
            return outcome
        } catch {
            session.suspendCloudViewer()
            throw error
        }
    }

    func removeMedia(profileID: String) {
        do {
            try liveTV?.removeProfile(profileID)
            try watchlist.removeProfile(profileID)
        } catch { PlozzLog.sync.error("Could not retire removed Mac profile sync state") }
        Task { [weak self] in
            guard let self else { return }
            do { try await aliases.removeProfile(profileID); schedulePublish() }
            catch { PlozzLog.sync.error("Could not retire media aliases for removed Mac profile") }
        }
    }

    private func captureMedia(_ fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data] {
        guard let profiles else { return fallback }
        do { try profiles.refreshPersistedHousehold() }
        catch { PlozzLog.sync.error("Mac media sync roster unavailable"); return fallback }
        return await MediaSyncRecords(profiles: profiles, aliases: aliases, watchlist: watchlist).capture(fallback: fallback)
    }

    private func applyMedia(_ changes: SyncLocalChanges, digests: [SyncRecordID: Data]?) async {
        guard let profiles else { return }
        await MediaSyncRecords(profiles: profiles, aliases: aliases, watchlist: watchlist)
            .apply(changes, localCaptureDigests: digests, announceUniversalWatchlistDidChange: {
                session?.trackers?.announceUniversalWatchlistDidChange()
            }, scheduleCloudPublish: { schedulePublish() })
    }

    private func observeMedia() {
        withObservationTracking {
            _ = aliases.snapshotsByProfile
            _ = watchlist.snapshotsByProfile
        } onChange: { [weak self] in
            Task { @MainActor in self?.schedulePublish(); self?.observeMedia() }
        }
    }

    func setEnabled(_ on: Bool) {
        guard let session, session.canManageSync, available,
              !status.isRecovering, !starting, !syncingManually, on != enabled || needsChoice else { return }
        if !enabled, session.needsSetup, let setup, profiles?.firstRunProfileSetupComplete == false {
            setup.setFirstRunPreference(on)
            needsChoice = setup.needsOnboardingChoice
            return
        }
        if on && service == nil { problem = "iCloud sync is unavailable"; return }
        if !on, enabled {
            do { try TrackerTokenSyncBridge.preserveLocalSignInsBeforeDisablingSync() }
            catch { problem = "Couldn’t keep sign-ins on this device. iCloud Sync is still on."; return }
        }
        let initial = on && needsChoice && session.needsSetup
        flag.isEnabled = on
        needsChoice = false
        enabled = on
        problem = nil
        if on {
            if initial { flag.isInitialRestorationPending = true }
            start()
        } else {
            restoration.cancel()
            stop()
        }
    }

    private func start() {
        guard enabled, let service else { return }
        if restoration.needsRestoration {
            restoration.start(operation: { [weak self] in
                guard let self, !OfflineMode.shared.isEnabled else { return false }
                let report = restoration.activityReporter()
                let fetched = await service.activate(initialSetupOnly: true, onInitialSetupActivity: { await report($0) })
                guard enabled, !Task.isCancelled else { return false }
                report(nil)
                credentials?.reconcile()
                await credentials?.finishPendingRestoration()
                return fetched && credentials?.isReadyForManualSetup == true && !Task.isCancelled
            }, onRestored: { [weak self] in
                guard let self else { return }
                refreshPending()
                if didRestoreProfiles { session?.finishCloudSetup() }
                start()
            })
            return
        }
        guard flag.allowsAutomaticSync, !OfflineMode.shared.isEnabled else { return }
        let previous = transition
        starting = true
        transition = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { starting = false }
            guard enabled, !Task.isCancelled else { return }
            heartbeat()
            await service.activate()
            guard enabled, !Task.isCancelled else { return }
            credentials?.reconcile()
            refreshPending()
            await refreshTrackers()
        }
    }

    private func stop() {
        credentials?.cancel()
        publish?.cancel()
        transition?.cancel()
        if available, let store { HouseholdDevicesStore().remove(deviceID: store.deviceID()) }
        pending = []
        offers = []
        transition = Task { [service] in await service?.deactivateAndCancel() }
    }

    func retryRestoration() { start() }

    func manualSetup() {
        restoration.setUpManually(pause: { [weak self] in
            self?.credentials?.cancel()
            self?.publish?.cancel()
            await self?.service?.deactivateAndCancel()
        }, onReady: { [weak self] in
            self?.viewerChanged()
        })
    }

    func setupCompleted(profileID: String) {
        if needsChoice, setup?.finishFirstSetup() == true {
            needsChoice = false
            enabled = true
            start()
            return
        }
        guard restoration.isManualSetupPending else { return }
        restoration.completeManualSetup(for: profileID)
        if restoration.resumeAfterManualSetup(for: profileID) { start() }
    }

    func viewerChanged() {
        guard enabled else { pending = []; offers = []; return }
        if let session, session.canManageSync, !session.needsSetup, restoration.isManualSetupPending,
           restoration.phase == .hidden {
            setupCompleted(profileID: session.profileID)
            return
        }
        do { try profiles?.refreshPersistedHousehold() }
        catch {
            credentials?.cancelRestoration()
            pending = []
            offers = []
            problem = "Couldn’t open your accounts."
            return
        }
        refreshPending()
        if session?.switchingProfile == true { credentials?.cancelRestoration() }
        else { credentials?.reconcile() }
        schedulePublish()
    }

    func schedulePublish(defaultsOnly: Bool = false) {
        guard enabled, flag.allowsAutomaticSync, !restoration.needsRestoration,
              let service, !OfflineMode.shared.isEnabled else { return }
        publishAll = publishAll || !defaultsOnly
        publish?.cancel()
        publish = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            guard let self, enabled, !Task.isCancelled else { return }
            let forced = publishAll
            publishAll = false
            if !forced, let profiles, let previous = lastCapture {
                let next = LiveTVPortableChangeSnapshot(profiles: profiles, defaults: defaults)
                let unchanged = next == liveSnapshot
                liveSnapshot = next
                if unchanged {
                    let snapshot = capture(previous)
                    lastCapture = previous
                    if snapshot == previous { return }
                }
            }
            liveTV?.refreshParticipation()
            await service.publishLocalChanges()
        }
    }

    private func heartbeat() {
        guard available, let store, flag.allowsAutomaticSync else { return }
        let name = DeviceDisplayName.current(fallback: "Mac", defaults: defaults)
        HouseholdDevicesStore().heartbeat(deviceID: store.deviceID(), deviceName: name)
        UbiquitousPresenceBeaconStore().write(.init(setupExists: true, deviceName: name,
            serverCount: Set(store.loadAccounts().map(\.server.id)).count, profileCount: profiles?.profilesForSync.count ?? 0))
    }

    func foreground() async {
        guard enabled, !starting, !syncingManually, !status.isRecovering, flag.allowsAutomaticSync, !restoration.needsRestoration,
              !OfflineMode.shared.isEnabled, let service else { return }
        credentials?.cancel()
        heartbeat()
        await service.fetchNow()
        guard enabled, !Task.isCancelled else { return }
        credentials?.reconcile()
        refreshPending()
        await refreshTrackers()
    }

    func refreshTrackers() async {
        guard enabled, flag.allowsAutomaticSync, !OfflineMode.shared.isEnabled else { return }
        await TraktSharedRefreshBootstrap.synchronizeKnownAccounts()
        guard enabled, let runtime = session?.trackers, runtime.authorized else { return }
        for page in runtime.services.pages {
            guard runtime.authorized, !Task.isCancelled else { return }
            await runtime.services.refresh(page)
        }
    }

    func syncNow() async {
        guard enabled, !starting, !syncingManually, !status.isRecovering, let service,
              session?.canManageSync == true, flag.allowsAutomaticSync, !OfflineMode.shared.isEnabled else { return }
        syncingManually = true
        defer { syncingManually = false }
        problem = nil
        await service.syncNow()
        guard enabled, !Task.isCancelled else { return }
        credentials?.reconcile()
        refreshPending()
    }

    func recover(_ action: CloudSyncRecoveryAction) async {
        guard let service, let session, session.canManageSync, let viewer = session.viewer,
              !starting, !syncingManually, !status.isRecovering, !OfflineMode.shared.isEnabled else { return }
        recoveryMessage = nil
        let result = await status.recover { [weak self, weak viewer] in
            guard let self, let viewer else { return .interrupted }
            return await self.performRecovery(action, service: service, viewer: viewer)
        }
        if let result { recoveryMessage = action.message(for: result) }
    }

    private func performRecovery(_ action: CloudSyncRecoveryAction, service: CloudConfigSyncService,
                                 viewer: MacViewer) async -> CloudSyncRecoveryResult {
        guard let session, let profiles, let store, session.viewer === viewer, session.canManageSync else { return .interrupted }
        switch action {
        case .reload: return await service.redownloadFromCloud()
        case .reset: return await service.resetAndReseed()
        case .erase:
            let authorized: @Sendable () async -> Bool = { @MainActor [weak session, weak viewer] in
                guard let session, let viewer else { return false }
                return session.viewer === viewer && session.canManageSync && !session.busy && session.player == nil
            }
            do {
                try profiles.refreshPersistedHousehold()
                let ids = profiles.profiles.map(\.id)
                let namespaces = profiles.profiles.map { $0.settingsNamespace(isDefault: profiles.isDefault($0)) }
                let result = await service.eraseAllServerData(
                    trackerStores: TrackerTokenSyncBridge.erasureStores(profileNamespaces: namespaces),
                    authorized: authorized, stopSync: { @MainActor [weak self] in
                        guard let self else { return }
                        flag.isEnabled = false
                        enabled = false
                        publish?.cancel()
                        credentials?.cancel()
                    })
                guard result == .completed else { return result }
                guard await authorized() else { return .interrupted }
                try credentials?.eraseLocalState()
                try TrackerTokenSyncBridge.eraseLocalTokens()
                try LiveTVSourceStorage.eraseAllSources()
                try LiveTVLastSeenStore.erase(profileIDs: ids, secureStore: LiveTVSourceStorage.catalogSecrets())
                for id in ids {
                    guard await authorized() else { return .interrupted }
                    try await aliases.removeProfile(id)
                    try watchlist.removeProfile(id)
                }
                guard await authorized() else { return .interrupted }
                session.suspendCloudViewer()
                try store.clearAll()
                for namespace in namespaces {
                    for key in ProfileSettingsTransfer.transferableBaseKeys {
                        ProfileSettingsTransfer.removeOne(baseKey: key, namespace: namespace, defaults: defaults)
                    }
                }
                try profiles.resetToPristineDefaultAfterSyncErasure()
                accountChanged()
                HouseholdDevicesStore().removeAll()
                UbiquitousPresenceBeaconStore().clear()
                liveTV?.accountDidChange()
                try session.restartAfterCloudErasure(ids)
                return .completed
            } catch {
                PlozzLog.sync.error("Could not complete local Mac sync erasure")
                return .failed
            }
        }
    }
}
#endif
