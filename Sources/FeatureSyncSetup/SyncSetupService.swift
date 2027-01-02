import Foundation
import Observation
import CoreModels
#if canImport(OSLog)
import OSLog
#endif

// MARK: - SyncSetupService (app-facing facade)

@MainActor
@Observable
public final class SyncSetupService {

    public struct LocalConfig: Sendable {
        public var accounts: [Account]
        public var profiles: [Profile]
        public var profileSettings: [ProfileSettingsSnapshot]
        public var profileMemberships: [String: [String]]
        public init(
            accounts: [Account],
            profiles: [Profile],
            profileSettings: [ProfileSettingsSnapshot] = [],
            profileMemberships: [String: [String]] = [:]
        ) {
            self.accounts = accounts
            self.profiles = profiles
            self.profileSettings = profileSettings
            self.profileMemberships = profileMemberships
        }
    }

    private let flag: SyncSetupFeatureFlag
    private let beaconStore: PresenceBeaconStoring
    private let rendezvousStore: PairingRendezvousStoring
    private let coordinator = SyncSetupCoordinator()

    private let configProvider: @MainActor () throws -> LocalConfig
    private let secretsProvider: @MainActor () -> SyncSecretsBundle
    private let deviceID: @MainActor () -> String
    private let deviceName: @MainActor () -> String
    private let isConfigured: @MainActor () -> Bool

    public private(set) var isEnabled: Bool
    public private(set) var needsOnboardingChoice: Bool
    public var preferredSyncEnabled: Bool { needsOnboardingChoice || isEnabled }
    public var canDiscoverSetup: Bool { needsOnboardingChoice && flag.needsOnboardingChoice && !isConfigured() }
    #if canImport(OSLog)
    private static let logger = Logger(subsystem: "com.plozz.app", category: "sync")
    #endif

    public init(
        flag: SyncSetupFeatureFlag = SyncSetupFeatureFlag(),
        beaconStore: PresenceBeaconStoring = UbiquitousPresenceBeaconStore(),
        rendezvousStore: PairingRendezvousStoring = UbiquitousPairingRendezvousStore(),
        deviceID: @escaping @MainActor () -> String,
        deviceName: @escaping @MainActor () -> String,
        isConfigured: @escaping @MainActor () -> Bool,
        configProvider: @escaping @MainActor () throws -> LocalConfig,
        secretsProvider: @escaping @MainActor () -> SyncSecretsBundle = { SyncSecretsBundle() }
    ) {
        self.flag = flag
        self.beaconStore = beaconStore
        self.rendezvousStore = rendezvousStore
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.isConfigured = isConfigured
        self.configProvider = configProvider
        self.secretsProvider = secretsProvider
        self.isEnabled = flag.isEnabled
        self.needsOnboardingChoice = flag.needsOnboardingChoice
    }

    public func setFirstRunPreference(_ enabled: Bool) {
        guard !isEnabled else { return }
        if enabled { flag.deferActivationUntilSetupCompletes() }
        else { flag.isEnabled = false }
        needsOnboardingChoice = flag.needsOnboardingChoice
    }

    @discardableResult
    public func finishFirstSetup() -> Bool {
        guard needsOnboardingChoice, flag.needsOnboardingChoice else { return false }
        setEnabled(true)
        return true
    }

    public func beginInitialRestore() -> Bool {
        guard canDiscoverSetup else { return false }
        flag.isInitialRestorationPending = true
        flag.isEnabled = true
        isEnabled = true
        needsOnboardingChoice = false
        return true
    }

    public func setEnabled(_ on: Bool) {
        let wasEnabled = isEnabled
        flag.isEnabled = on
        isEnabled = on
        needsOnboardingChoice = false
        if on { publishPresence() } else if wasEnabled { beaconStore.clear() }
    }

    // MARK: Presence beacon

    public func publishPresence() {
        guard isEnabled, !OfflineMode.shared.isEnabled else { return }
        let cfg: LocalConfig
        do {
            cfg = try configProvider()
        } catch {
            #if canImport(OSLog)
            Self.logger.error("Setup presence update deferred because local configuration is unavailable")
            #endif
            return
        }
        guard !cfg.accounts.isEmpty || !cfg.profiles.isEmpty else { beaconStore.clear(); return }
        beaconStore.write(SyncPresenceBeacon(
            setupExists: true,
            deviceName: deviceName(),
            serverCount: Set(cfg.accounts.map(\.server.id)).count,
            profileCount: cfg.profiles.count
        ))
    }

    public func continueOffer() -> SyncPresenceBeacon? {
        guard isEnabled else { return nil }
        let beacon = beaconStore.read()
        return PresenceBeaconEvaluator.shouldOfferContinue(beacon: beacon, thisDeviceIsConfigured: isConfigured())
            ? beacon : nil
    }

    // MARK: Pairing — target (this device receives config, e.g. Apple TV)

    public struct HostPairing: Sendable {
        public let code: String
        public let invite: SyncPairingInvite
        public let identity: SyncPairingIdentity
        public let displayName: String
        public let sourceRequestID: UUID?
    }

    public func makeHostPairing(ttlSeconds: Int = 180, sourceRequestID: UUID? = nil) -> HostPairing {
        let code = SyncPairingCode.generate()
        let identity = SyncPairingIdentity()
        let invite = SyncPairingInvite(
            serviceName: code,
            publicKeyData: identity.publicKeyData,
            context: SyncPairingContext(ttlSeconds: ttlSeconds)
        )
        return HostPairing(
            code: code, invite: invite, identity: identity,
            displayName: deviceName(), sourceRequestID: sourceRequestID
        )
    }

    // MARK: Same-Apple-ID rendezvous (zero-typing credential auto-skip)

    public func publishRendezvous(
        for pairing: HostPairing,
        ttlSeconds: Int = 24 * 60 * 60,
        requestedAccountID: String? = nil,
        requestedServerName: String? = nil
    ) {
        guard flag.allowsAutomaticSync else { return }
        rendezvousStore.publish(SyncPairingRendezvous(
            serviceName: pairing.invite.serviceName,
            publicKeyData: pairing.identity.publicKeyData,
            deviceName: pairing.displayName,
            deviceID: deviceID(),
            ttlSeconds: ttlSeconds,
            requestedAccountID: requestedAccountID,
            requestedServerName: requestedServerName
        ))
    }

    public func withdrawRendezvous() {
        guard flag.allowsAutomaticSync else { return }
        rendezvousStore.withdraw(deviceID: deviceID())
    }

    public func discoverRendezvousTarget(now: Date = Date()) -> SyncPairingRendezvous? {
        PairingRendezvousMatcher.target(from: rendezvousStore.all(), thisDeviceID: deviceID(), now: now)
    }

    public func discoverRendezvousTargets(now: Date = Date()) -> [SyncPairingRendezvous] {
        PairingRendezvousMatcher.targets(from: rendezvousStore.all(), thisDeviceID: deviceID(), now: now)
    }

    public func expectedPublicKey(for rendezvous: SyncPairingRendezvous) -> Data {
        rendezvous.publicKeyData
    }

    public func rendezvousPublicKey(forServiceName serviceName: String, now: Date = Date()) -> Data? {
        PairingRendezvousMatcher.targets(from: rendezvousStore.all(), thisDeviceID: deviceID(), now: now)
            .first(where: { $0.serviceName == serviceName })?
            .publicKeyData
    }

    public struct ReceivedSetup: Sendable, Equatable {
        public let config: SyncConfigSnapshot
        public let secrets: SyncSecretsBundle?
        public let application: SyncSetupCoordinator.Application

        public func serversNeedingSignIn(
            excluding localAccountIDs: Set<String> = []
        ) -> [SyncedAccountDescriptor] {
            let pendingIDs = Set(application.pendingAuthorizations.map(\.id))
            return config.accounts.filter {
                pendingIDs.contains($0.id) && !localAccountIDs.contains($0.id)
            }
        }

        public func retainPendingServers(
            in store: inout PendingSyncedServersStore,
            restrictToAccountID: String? = nil
        ) {
            let pending = serversNeedingSignIn().filter {
                restrictToAccountID == nil || $0.id == restrictToAccountID
            }
            for descriptor in pending {
                store.upsertSynced(descriptor.sanitizingURLs())
            }
            store.deferSetup(pending.map(\.id))
        }
    }

    public struct ApplyOutcome: Sendable, Equatable {
        public var expectedCredentialed: Int
        public var addedCredentialed: Int
        public var failedAccountIDs: [String]
        public var importedProfiles: Int

        public init(expectedCredentialed: Int, addedCredentialed: Int,
                    failedAccountIDs: [String], importedProfiles: Int) {
            self.expectedCredentialed = expectedCredentialed
            self.addedCredentialed = addedCredentialed
            self.failedAccountIDs = failedAccountIDs
            self.importedProfiles = importedProfiles
        }

        public var isTotalCredentialFailure: Bool {
            expectedCredentialed > 0 && addedCredentialed == 0
        }
        public var isPartialFailure: Bool {
            !failedAccountIDs.isEmpty && addedCredentialed > 0
        }
    }

    public func receiveSetup(
        pairing: HostPairing,
        over link: PairingLink,
        existingAuthorizations: [String: LocalAuthorization] = [:],
        presentSAS: @escaping @Sendable (String) -> Void = { _ in },
        progress: @escaping @Sendable (DeviceSetupDiagnostic.Stage) async -> Void = { _ in }
    ) async throws -> ReceivedSetup {
        let bundle = try await SyncPairingSession.hostReceiveSetup(
            identity: pairing.identity, context: pairing.invite.context,
            serviceName: pairing.invite.serviceName, over: link,
            presentSAS: presentSAS, progress: progress
        )
        var application = coordinator.apply(
            snapshot: bundle.config,
            existingAuthorizations: existingAuthorizations,
            thisDeviceID: deviceID()
        )
        if let secrets = bundle.secrets, !secrets.isEmpty {
            var origins: [String: Set<String>] = [:]
            for a in secrets.accounts { origins[a.accountID, default: []].insert(a.trustedOrigin) }
            application = application.markingAuthorized(
                secrets.authorizedAccountIDs, deviceID: deviceID(), origins: origins
            )
        }
        return ReceivedSetup(config: bundle.config, secrets: bundle.secrets, application: application)
    }

    // MARK: Pairing — source (this device sends its config + credentials)

    public func sendSetup(
        over link: PairingLink,
        expectedPublicKey: Data?,
        configOnly: Bool = false,
        restrictToAccountIDs: Set<String>? = nil,
        confirmSAS: @escaping @Sendable (String) async -> Bool = { _ in true },
        progress: @escaping @Sendable (DeviceSetupDiagnostic.Stage) async -> Void = { _ in }
    ) async throws {
        await progress(.configuration)
        let cfg = try configProvider()
        let accounts: [Account]
        let profiles: [Profile]
        let profileSettings: [ProfileSettingsSnapshot]
        let memberships: [String: [String]]
        if let ids = restrictToAccountIDs {
            accounts = cfg.accounts.filter { ids.contains($0.id) }
            profiles = []
            profileSettings = []
            memberships = [:]
        } else {
            accounts = cfg.accounts
            profiles = cfg.profiles
            profileSettings = cfg.profileSettings
            memberships = cfg.profileMemberships
        }
        let snapshot = coordinator.exportSnapshot(
            accounts: accounts, profiles: profiles,
            profileSettings: profileSettings, profileMemberships: memberships
        )
        var secrets = configOnly ? nil : secretsProvider()
        secrets?.accounts.removeAll { !$0.provider.permitsCredentialTransfer }
        if let ids = restrictToAccountIDs, var filtered = secrets {
            filtered.accounts = filtered.accounts.filter { ids.contains($0.accountID) }
            filtered.shares = filtered.shares.filter { ids.contains($0.accountID) }
            secrets = filtered
        }
        let bundle = SyncTransferBundle(config: snapshot, secrets: (secrets?.isEmpty ?? true) ? nil : secrets)
        try await SyncPairingSession.guestSendSetup(
            bundle, over: link, expectedPublicKey: expectedPublicKey, confirmSAS: confirmSAS, progress: progress
        )
    }
}
