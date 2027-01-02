import Foundation
import CloudKit
import CoreModels
import CoreNetworking
import TraktService

// MARK: - CloudConfigSyncService
// Keep one active CKSyncEngine per private database, not one per zone, even though each zone has
// its own ledger.
public actor CloudConfigSyncService {
    // Starting CKSyncEngine also stages local changes and zone creation.
    public static func hasExistingSetup() async throws -> Bool {
        let installation = AppInstallation.current
        let identifier = installation.cloudContainerIdentifier
        guard CloudTraktRefreshTransport.isAvailable(containerIdentifier: identifier),
              !OfflineMode.shared.isEnabled else { return false }
        let container = CKContainer(identifier: identifier)
        guard try await container.accountStatus() == .available else { return false }
        let account = try await container.userRecordID()
        let schema = CloudSyncSchemaDescriptor.configV3.scoped(to: installation)
        var token: CKServerChangeToken?
        do {
            repeat {
                try Task.checkCancellation()
                let page = try await container.privateCloudDatabase.recordZoneChanges(
                    inZoneWith: schema.zoneID, since: token, desiredKeys: []
                )
                for (id, result) in page.modificationResultsByID {
                    guard let key = SyncRecordKey.parse(id.recordName),
                          key.kind == .profile || key.kind == .descriptor,
                          schema.matches(try result.get().record) else { continue }
                    return try await container.userRecordID() == account
                }
                token = page.changeToken
                if !page.moreComing { return false }
            } while true
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            return false
        }
    }

    struct InitialSetupFetchProgress {
        private var activeZones: [(CKRecordZone.ID, InitialSetupRestorationActivity)] = []
        var activity: InitialSetupRestorationActivity? { activeZones.first?.1 }

        mutating func begin(_ zoneID: CKRecordZone.ID, activity: InitialSetupRestorationActivity) {
            guard !activeZones.contains(where: { $0.0 == zoneID }) else { return }
            activeZones.append((zoneID, activity))
        }

        mutating func end(_ zoneID: CKRecordZone.ID) {
            activeZones.removeAll { $0.0 == zoneID }
        }
    }

    // MARK: Dependencies

    public struct Configuration: Sendable {
        public var containerIdentifier: String
        public var installation: AppInstallation
        public var schema: CloudSyncSchemaDescriptor
        public var isEnabled: @Sendable () -> Bool
        /// Omitting a record signals deletion. Return its fallback bytes when the local
        /// profile or server is not ready to represent it.
        public var captureRecords: @Sendable (_ fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data]
        public var applyRecords: @Sendable (SyncLocalChanges) async -> Void
        public var onAccountSwitch: @Sendable () async -> Void
        public var isHydrated: @Sendable () -> Bool
        public var stateFileURL: URL
        public var status: CloudSyncStatus?

        public init(
            containerIdentifier: String,
            stateFileURL: URL,
            schema: CloudSyncSchemaDescriptor = .configV3,
            isEnabled: @escaping @Sendable () -> Bool,
            captureRecords: @escaping @Sendable (_ fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data],
            applyRecords: @escaping @Sendable (SyncLocalChanges) async -> Void,
            onAccountSwitch: @escaping @Sendable () async -> Void = {},
            isHydrated: @escaping @Sendable () -> Bool = { true },
            status: CloudSyncStatus? = nil,
            installation: AppInstallation = .current
        ) {
            self.containerIdentifier = containerIdentifier
            self.installation = installation
            self.stateFileURL = stateFileURL
            self.schema = schema
            self.isEnabled = isEnabled
            self.captureRecords = captureRecords
            self.applyRecords = applyRecords
            self.onAccountSwitch = onAccountSwitch
            self.isHydrated = isHydrated
            self.status = status
        }
    }

    public struct ChannelConfiguration: Sendable {
        public struct SelectiveSync: Sendable {
            public var selection: @Sendable () -> DeviceSyncCategory.Participation
            public var joiningProfiles: @Sendable (DeviceSyncCategory.Participation) async -> Set<String>
            public var join: @Sendable (ScheduleJoinBaseline, String) async -> Void

            public init(selection: @escaping @Sendable () -> DeviceSyncCategory.Participation,
                        joiningProfiles: @escaping @Sendable (DeviceSyncCategory.Participation) async -> Set<String>,
                        join: @escaping @Sendable (ScheduleJoinBaseline, String) async -> Void) {
                self.selection = selection
                self.joiningProfiles = joiningProfiles
                self.join = join
            }
        }

        public var selectiveSync: SelectiveSync?
        public var schema: CloudSyncSchemaDescriptor
        public var stateFileURL: URL
        public var stateCodec: CloudSyncStateCodec?
        public var captureSnapshot: (@Sendable (SyncChannelSnapshot) async throws -> [SyncRecordID: Data])?
        public var applySnapshot: (@Sendable (SyncChannelSnapshot) async -> Void)?
        public var snapshotAuthority: @Sendable () -> String
        public var onAccountVerified: @Sendable (String, String) async throws -> Void
        public var accountVerificationAuthority: @Sendable () -> String
        public var captureRecords: @Sendable (_ fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data]
        public var applyRecords: @Sendable (SyncLocalChanges) async -> Void
        public var onAccountSwitch: @Sendable () async -> Void
        public var isHydrated: @Sendable () -> Bool

        public init(
            schema: CloudSyncSchemaDescriptor,
            stateFileURL: URL,
            captureRecords: @escaping @Sendable (_ fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data],
            applyRecords: @escaping @Sendable (SyncLocalChanges) async -> Void,
            onAccountSwitch: @escaping @Sendable () async -> Void = {},
            isHydrated: @escaping @Sendable () -> Bool = { true },
            stateCodec: CloudSyncStateCodec? = nil,
            captureSnapshot: (@Sendable (SyncChannelSnapshot) async throws -> [SyncRecordID: Data])? = nil,
            applySnapshot: (@Sendable (SyncChannelSnapshot) async -> Void)? = nil,
            snapshotAuthority: @escaping @Sendable () -> String = { "" },
            onAccountVerified: @escaping @Sendable (String, String) async throws -> Void = { _, _ in },
            accountVerificationAuthority: @escaping @Sendable () -> String = { "" },
            selectiveSync: SelectiveSync? = nil
        ) {
            self.selectiveSync = selectiveSync
            self.schema = schema
            self.stateFileURL = stateFileURL
            self.captureRecords = captureRecords
            self.applyRecords = applyRecords
            self.onAccountSwitch = onAccountSwitch
            self.isHydrated = isHydrated
            self.stateCodec = stateCodec
            self.captureSnapshot = captureSnapshot
            self.applySnapshot = applySnapshot
            self.snapshotAuthority = snapshotAuthority
            self.onAccountVerified = onAccountVerified
            self.accountVerificationAuthority = accountVerificationAuthority
        }
    }

    private final class Channel {
        var selectiveSync: ChannelConfiguration.SelectiveSync?
        var joiningRevision: String?
        var joinBaseline: ScheduleJoinBaseline?
        var joinLedgerRevision: Int?
        let isPrimary: Bool
        let schema: CloudSyncSchemaDescriptor
        let stateFileURL: URL
        let stateCodec: CloudSyncStateCodec?
        let usesRecordLedger: Bool
        let captureSnapshot: (@Sendable (SyncChannelSnapshot) async throws -> [SyncRecordID: Data])?
        let applySnapshot: (@Sendable (SyncChannelSnapshot) async -> Void)?
        let snapshotAuthority: @Sendable () -> String
        let onAccountVerified: @Sendable (String, String) async throws -> Void
        let accountVerificationAuthority: @Sendable () -> String
        var ledgerAuthority: String?
        var captureRevision: UInt64 = 0
        var currentAuthority: String? { captureSnapshot == nil ? nil : snapshotAuthority() }
        var snapshotSequence: UInt64 = 0
        let captureRecords: @Sendable (_ fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data]
        let applyRecords: @Sendable (SyncLocalChanges) async -> Void
        let onAccountSwitch: @Sendable () async -> Void
        let isHydrated: @Sendable () -> Bool
        var ledger: SyncLedger {
            didSet {
                if let joinLedgerRevision, joinLedgerRevision != ledger.remoteRevision { joinBaseline?.invalidate() }
            }
        }
        let persistence = CloudSyncPersistenceState()

        init(
            isPrimary: Bool,
            schema: CloudSyncSchemaDescriptor,
            stateFileURL: URL,
            captureRecords: @escaping @Sendable (_ fallback: [SyncRecordID: Data]) async -> [SyncRecordID: Data],
            applyRecords: @escaping @Sendable (SyncLocalChanges) async -> Void,
            onAccountSwitch: @escaping @Sendable () async -> Void,
            isHydrated: @escaping @Sendable () -> Bool,
            ledger: SyncLedger,
            stateCodec: CloudSyncStateCodec? = nil,
            usesRecordLedger: Bool = false,
            captureSnapshot: (@Sendable (SyncChannelSnapshot) async throws -> [SyncRecordID: Data])? = nil,
            applySnapshot: (@Sendable (SyncChannelSnapshot) async -> Void)? = nil,
            snapshotAuthority: @escaping @Sendable () -> String = { "" },
            onAccountVerified: @escaping @Sendable (String, String) async throws -> Void = { _, _ in },
            accountVerificationAuthority: @escaping @Sendable () -> String = { "" }
        ) {
            self.isPrimary = isPrimary
            self.schema = schema
            self.stateFileURL = stateFileURL
            self.captureRecords = captureRecords
            self.applyRecords = applyRecords
            self.onAccountSwitch = onAccountSwitch
            self.isHydrated = isHydrated
            self.ledger = ledger
            self.stateCodec = stateCodec
            self.usesRecordLedger = usesRecordLedger || stateCodec != nil
            self.captureSnapshot = captureSnapshot
            self.applySnapshot = applySnapshot
            self.snapshotAuthority = snapshotAuthority
            self.onAccountVerified = onAccountVerified
            self.accountVerificationAuthority = accountVerificationAuthority
            self.ledgerAuthority = captureSnapshot == nil ? nil : snapshotAuthority()
        }

        func captureReceipts(for names: [SyncRecordID]) -> [SyncRecordID: Data] {
            var result: [SyncRecordID: Data] = [:]
            for name in names { result[name] = ledger.entries[name]?.localCaptureDigest }
            return result
        }

        func snapshot(
            deleted: Set<SyncRecordID> = [], changes: SyncLocalChanges = [:],
            deletedCaptureDigests: [SyncRecordID: Data] = [:], cloudAccountID: String? = nil
        ) -> SyncChannelSnapshot {
            snapshotSequence += 1
            return SyncChannelSnapshot(
                sequence: snapshotSequence, authority: ledgerAuthority ?? snapshotAuthority(),
                records: ledger.entries.filter { !$0.value.pendingDelete }.mapValues(\.localValue),
                deleted: deleted,
                localCaptureDigests: deletedCaptureDigests.merging(
                    ledger.entries.compactMapValues(\.localCaptureDigest)
                ) { _, current in current },
                changes: changes, cloudAccountID: cloudAccountID
            )
        }
    }

    private let config: Configuration
    public nonisolated let schema: CloudSyncSchemaDescriptor
    public nonisolated let stateFileURL: URL
    public nonisolated let channelSchemas: [CloudSyncSchemaDescriptor]
    public nonisolated let channelStateFileURLs: [URL]

    private let channels: [Channel]

    private nonisolated static func isDirectTrackerRecord(
        _ name: String, schema: CloudSyncSchemaDescriptor
    ) -> Bool {
        schema == .trackerTokensV1 && TraktSharedRefresh.shared.isConfigured
            && CloudTraktRefreshTransport.manages(recordName: name)
    }

    private nonisolated static func excludesFromLedger(
        _ name: String, schema: CloudSyncSchemaDescriptor
    ) -> Bool {
        schema.isRetiredProfileSetting(name) || isDirectTrackerRecord(name, schema: schema)
    }

    private lazy var container: CKContainer = CKContainer(identifier: config.containerIdentifier)

    /// CKContainer(identifier:) traps rather than throws without the container entitlement.
    /// Check it before any access to the lazy container.
    private lazy var hasCloudKitEntitlement: Bool = {
        #if os(macOS)
        return CloudTraktRefreshTransport.isAvailable(containerIdentifier: config.containerIdentifier)
        #else
        let data = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
            .flatMap { try? Data(contentsOf: $0) }
        return CloudSyncEntitlementPolicy.permits(
            container: config.containerIdentifier, profileData: data,
            requiresProof: config.installation.firstRunCaseID != nil
        )
        #endif
    }()
    private var engine: CKSyncEngine?
    private var failures = CloudSyncFailures()
    private var activeCaptures = 0
    private var explicitFetches = 0
    private var explicitSends = 0
    private var engineGeneration = 0 {
        didSet { for channel in channels { channel.joinBaseline?.invalidate() } }
    }
    private var accountGeneration = 0
    private var accountCheckRevision = 0
    private var identityAdmissionRevision = 0
    private var fullResyncChanges: [String: SyncLocalChanges] = [:]
    private var fullResyncReceipts: [String: [SyncRecordID: Data]] = [:]
    private var fullResyncOwner: UUID?
    private var verifiedAccountIdentity: String?
    private var pendingAccountIdentity: String?
    private var isReconcilingInventory = false
    private var suspendPublishUntilFetch = false
    private var didConfirmServerState = false
    private var hasAppliedNavigation = true
    /// Publishing while a full resync has cleared the baselines marks unchanged records dirty
    /// and can resurrect peer deletions.
    private var isFullResyncing = false {
        didSet { if isFullResyncing { for channel in channels { channel.joinBaseline?.invalidate() } } }
    }
    private var isPreparingInitialSetup = false
    private var engineAutomaticallySyncs = false
    private var initialSetupFetchProgress = InitialSetupFetchProgress()
    private var initialSetupActivityHandler: (@Sendable (InitialSetupRestorationActivity) async -> Void)?
    private var initialSetupActivityID: UUID?
    private var isErasing = false
    private var isActive = true

    private var engineStateRevision: UInt64 = 0
    private var engineState: CKSyncEngine.State.Serialization? {
        didSet { engineStateRevision &+= 1 }
    }
    private(set) var hasRestoredLocalState = false

    public init(_ configuration: Configuration, channels extraChannels: [ChannelConfiguration] = []) {
        precondition(
            configuration.installation.firstRunCaseID == nil
                || configuration.containerIdentifier == configuration.installation.cloudContainerIdentifier,
            "First-run sync cannot use a normal Plozz container."
        )
        self.config = configuration
        let primarySchema = configuration.schema.scoped(to: configuration.installation)
        self.schema = primarySchema
        self.stateFileURL = configuration.stateFileURL

        let primary = Channel(
            isPrimary: true,
            schema: primarySchema,
            stateFileURL: configuration.stateFileURL,
            captureRecords: configuration.captureRecords,
            applyRecords: configuration.applyRecords,
            onAccountSwitch: configuration.onAccountSwitch,
            isHydrated: configuration.isHydrated,
            ledger: SyncLedger()
        )
        self.engineState = nil

        var built: [Channel] = [primary]
        for extra in extraChannels {
            let schema = extra.schema.scoped(to: configuration.installation)
            let channel = Channel(
                isPrimary: false,
                schema: schema,
                stateFileURL: extra.stateFileURL,
                captureRecords: extra.captureRecords,
                applyRecords: extra.applyRecords,
                onAccountSwitch: extra.onAccountSwitch,
                isHydrated: extra.isHydrated,
                ledger: SyncLedger(),
                stateCodec: extra.stateCodec ?? (schema.encryptsValue
                    ? .deviceLocal(context: configuration.containerIdentifier + ":" + schema.zoneName)
                    : nil),
                usesRecordLedger: extra.schema == .liveTVStateV1,
                captureSnapshot: extra.captureSnapshot, applySnapshot: extra.applySnapshot,
                snapshotAuthority: extra.snapshotAuthority, onAccountVerified: extra.onAccountVerified,
                accountVerificationAuthority: extra.accountVerificationAuthority
            )
            channel.selectiveSync = extra.selectiveSync
            built.append(channel)
        }
        self.channels = built
        self.channelSchemas = built.map(\.schema)
        self.channelStateFileURLs = built.map(\.stateFileURL)
        precondition(
            Set(built.map(\.schema.zoneName)).count == built.count,
            "Cloud sync channels must use distinct zones"
        )
        precondition(
            Set(built.map { $0.stateFileURL.standardizedFileURL }).count
                == built.count,
            "Cloud sync channels must use distinct state files"
        )
    }

    private func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    // MARK: Status helpers

    func setStatus(
        _ phase: CloudSyncStatus.Phase, syncedNow: Bool = false, error: String? = nil,
        reason: CloudSyncStatus.ErrorReason? = nil
    ) {
        failures.resolveUnneededSaves { id in
            channels.first(where: { $0.schema.contains(id) })?.ledger.entries[id.recordName]?.dirty == true
        }
        guard let status = config.status else { return }
        let effectivePhase: CloudSyncStatus.Phase
        if phase == .idle || phase == .syncing {
            effectivePhase = failures.error != nil ? .error
                : (phase == .idle ? failures.phase(hasPendingChanges: hasPendingChanges) : phase)
        } else {
            effectivePhase = phase
        }
        let message = error ?? failures.error?.localizedDescription
        let captureFailure = failures.error as? CloudSyncFailures.LocalCaptureFailure
        let diagnostic = failures.error.map { failure in
            if let capture = failure as? CloudSyncFailures.LocalCaptureFailure {
                let underlying = capture.underlying as NSError
                return "Channel capture unavailable in \(capture.zoneID.zoneName) (\(underlying.domain) code \(underlying.code))"
            }
            return Self.describe(failure)
        }
        let errorReason = reason ?? (error == nil && captureFailure != nil ? .localDataUnavailable
            : (error == nil && (failures.error as? CKError)?.code == .accountTemporarilyUnavailable
                ? .accountTemporarilyUnavailable : nil))
        let retryGrace: Duration? = error == nil && failures.canRetryAutomatically ? .seconds(30) : nil
        Task { @MainActor in
            if effectivePhase == .error {
                status.setError(message ?? "Couldn't sync", diagnostic: diagnostic,
                                reason: errorReason, retryGrace: retryGrace)
            } else {
                status.setPhase(effectivePhase, syncedNow: syncedNow && effectivePhase == .idle)
            }
        }
    }

    private var hasPendingChanges: Bool {
        isFullResyncing
            || activeCaptures > 0
            || explicitFetches > 0 || explicitSends > 0
            || engine?.state.pendingRecordZoneChanges.isEmpty == false
            || engine?.state.pendingDatabaseChanges.isEmpty == false
            || channels.contains { $0.ledger.entries.values.contains { $0.dirty || $0.pendingDelete } }
    }

    private func setDiagnostic(_ detail: String) {
        PlozzLog.sync.error("CloudSync: \(detail)")
        guard let status = config.status else { return }
        Task { @MainActor in status.lastDiagnostic = detail }
    }

    private func reportRecordCount() {
        guard let status = config.status else { return }
        guard restorePersistedStateIfNeeded() else { return }
        let total = channels.reduce(0) { $0 + $1.ledger.count }
        Task { @MainActor in status.syncedRecordCount = total }
    }

    public func dataInventory() throws -> SyncDataInventory {
        guard restorePersistedStateIfNeeded() else { throw CocoaError(.fileReadCorruptFile) }
        var inventory = SyncDataInventory()
        for channel in channels {
            inventory.include(channel.ledger) { name in
                switch channel.schema.recordType {
                case CloudSyncSchemaDescriptor.configV3.recordType:
                    switch SyncRecordKey.parse(name)?.kind {
                    case .profile: .profiles
                    case .membership: .profileAccess
                    case .descriptor: .servers
                    case .setting: .settings
                    case .removal: .bookkeeping
                    case nil: .other
                    }
                case CloudSyncSchemaDescriptor.trackerTokensV1.recordType:
                    channel.schema.zoneName.hasPrefix(CloudSyncSchemaDescriptor.liveTVSourcesV1.zoneName)
                        ? .liveTVSources : .trackerSignIns
                case CloudSyncSchemaDescriptor.mediaStateV1.recordType:
                    if channel.schema.zoneName.hasPrefix(CloudSyncSchemaDescriptor.droppedShowsV1.zoneName) {
                        DroppedShowRecordKey.parse(name) != nil ? .droppedShows : .other
                    } else if channel.schema.zoneName.hasPrefix(CloudSyncSchemaDescriptor.liveTVStateV1.zoneName) {
                        switch LiveTVPortableRecordKey.parse(name)?.kind {
                        case .library, .snapshot: .libraryChannelSchedules
                        default: .liveTVPreferences
                        }
                    } else if WatchlistMediaStateRecordKey.parse(name) != nil {
                        .watchlist
                    } else if MediaStateRecordKey.parse(name) != nil {
                        .mediaMatches
                    } else {
                        .other
                    }
                default: .other
                }
            }
        }
        return inventory
    }

    private static func ckCodeName(_ error: CKError) -> String { "\(error.code) (\(error.code.rawValue))" }

    private func markServerStateConfirmed() async {
        guard verifiedAccountIdentity != nil, !isFullResyncing, !isPreparingInitialSetup else { return }
        suspendPublishUntilFetch = false
        didConfirmServerState = true
        let generation = accountGeneration
        let currentEngineGeneration = engineGeneration
        for channel in channels where channel.applySnapshot != nil {
            guard !isFullResyncing, currentEngineGeneration == engineGeneration else { return }
            if let policy = channel.selectiveSync, let engine {
                await joinSchedules(channel, policy: policy, engine: engine)
                guard generation == accountGeneration, currentEngineGeneration == engineGeneration,
                      !isFullResyncing, isActive else { return }
            }
            await apply([:], to: channel)
            guard generation == accountGeneration, currentEngineGeneration == engineGeneration,
                  !isFullResyncing, isActive else { return }
        }
        engine?.state.add(pendingRecordZoneChanges: pendingLedgerChanges())
    }

    private func joinSchedules(_ channel: Channel, policy: ChannelConfiguration.SelectiveSync, engine: CKSyncEngine) async {
        let selection = policy.selection()
        guard selection.enabled, channel.joiningRevision != selection.revision else { return }
        let generation = engineGeneration, account = accountGeneration, authority = channel.currentAuthority
        channel.joiningRevision = selection.revision
        defer {
            if channel.joiningRevision == selection.revision {
                channel.joiningRevision = nil
                channel.joinBaseline = nil
                channel.joinLedgerRevision = nil
            }
        }
        let profiles = await policy.joiningProfiles(selection)
        guard !profiles.isEmpty else { return }
        func isCurrent() -> Bool {
            inventoryContextIsCurrent(channel, engine: engine, generation: generation, account: account, authority: authority)
                && policy.selection().revision == selection.revision
        }
        guard isCurrent() else { return }
        channel.ledger.discardPendingEdits(excluding: selection.permitsLiveTVRecord)
        guard persist() else { return }
        let revision = channel.ledger.remoteRevision
        func owner(_ name: String) -> String? {
            guard let key = LiveTVPortableRecordKey.parse(name), key.isSchedule,
                  profiles.contains(key.profileID) else { return nil }
            return key.profileID
        }
        let cached = channel.ledger.entries.filter { owner($0.key) != nil && $0.value.syncedValue != nil }
        var versions: [SyncRecordID: (tag: String, editedAt: Int64)] = [:]
        var history = Set(cached.keys.compactMap(owner))
        var token: CKServerChangeToken?
        do {
            repeat {
                let page = try await container.privateCloudDatabase.recordZoneChanges(
                    inZoneWith: channel.schema.zoneID, since: token, desiredKeys: [channel.schema.fieldEditedAt]
                )
                guard isCurrent(), channel.ledger.remoteRevision == revision else { return }
                for (id, result) in page.modificationResultsByID where owner(id.recordName) != nil {
                    let record = try result.get().record
                    guard record.recordType == channel.schema.recordType, let tag = record.recordChangeTag,
                          let editedAt = channel.schema.int64(record[channel.schema.fieldEditedAt]) else {
                        throw LiveTVPortableStateError.invalidRecord
                    }
                    versions[id.recordName] = (tag, editedAt)
                }
                for deletion in page.deletions {
                    if let id = owner(deletion.recordID.recordName) {
                        history.insert(id)
                        versions[deletion.recordID.recordName] = nil
                    }
                }
                token = page.changeToken
                if !page.moreComing { break }
            } while true
            let changed = versions.keys.filter { name in
                LiveTVPortableRecordKey.parse(name)?.kind != .snapshot
                    || cached[name]?.syncedEditedAt != versions[name]?.editedAt
                    || CloudSyncSystemFields.record(from: cached[name]?.systemFields)?.recordChangeTag != versions[name]?.tag
            }
            let missing = Set(cached.keys).subtracting(versions.keys)
            let check = await verifyDeletionCandidates(changed + missing, schema: channel.schema)
            guard isCurrent(), channel.ledger.remoteRevision == revision else { return }
            guard check.completed, check.confirmedDeleted == missing, check.stillPresent.allSatisfy({
                CloudSyncSystemFields.record(from: $0.systemFields)?.recordChangeTag == versions[$0.recordName]?.tag
            }) else { throw LiveTVPortableStateError.incompleteSnapshot }
            if !check.stillPresent.isEmpty || !missing.isEmpty {
                channel.ledger.adoptVerifiedBaseline(saved: check.stillPresent, deleted: missing, now: nowMillis())
                guard persist() else { return }
            }
            history.formUnion(versions.keys.compactMap(owner))
            DeviceSyncCategory.channelSchedules.noteSharedSchedules(for: history)
            var records: [SyncRecordID: Data] = [:]
            for name in versions.keys {
                guard let value = channel.ledger.entries[name]?.syncedValue else { throw LiveTVPortableStateError.incompleteSnapshot }
                records[name] = value
            }
            let baseline = ScheduleJoinBaseline(profiles: profiles, records: records)
            channel.joinLedgerRevision = channel.ledger.remoteRevision
            channel.joinBaseline = baseline
            await outsideDelegateContext { await policy.join(baseline, selection.revision) }
        } catch {
            if isCurrent() { setDiagnostic("Channel schedule join postponed: \(Self.describe(error))") }
        }
    }

    func pendingLedgerChanges() -> [CKSyncEngine.PendingRecordZoneChange] {
        channels.flatMap { channel in
            channel.ledger.pendingUploads().map {
                .saveRecord(channel.schema.recordID(forRecordName: $0.recordName))
            } + channel.ledger.pendingDeletes().map {
                .deleteRecord(channel.schema.recordID(forRecordName: $0))
            }
        }
    }

    // MARK: Lifecycle

    @discardableResult
    public func activate(
        initialSetupOnly: Bool = false,
        onInitialSetupActivity: (@Sendable (InitialSetupRestorationActivity) async -> Void)? = nil
    ) async -> Bool {
        guard !isErasing else { return false }
        isActive = true
        guard config.isEnabled() else {
            deactivate()
            return false
        }
        isPreparingInitialSetup = initialSetupOnly
        let activityID = UUID()
        initialSetupActivityID = activityID
        initialSetupActivityHandler = initialSetupOnly ? onInitialSetupActivity : nil
        initialSetupFetchProgress = .init()
        defer {
            if initialSetupActivityID == activityID {
                initialSetupActivityHandler = nil
                initialSetupActivityID = nil
                initialSetupFetchProgress = .init()
            }
        }
        await reportInitialSetupActivity(.checkingICloud)
        guard !isErasing, isActive, config.isEnabled() else { return false }
        guard hasCloudKitEntitlement else {
            if config.installation.firstRunCaseID != nil {
                setDiagnostic("First-run test blocked: the test CloudKit container is not provisioned.")
                setStatus(.error, error: "First-run iCloud provisioning is missing.")
                return false
            }
            PlozzLog.sync.info("CloudSync: disabled — this build carries no iCloud entitlement")
            setStatus(.disabled)
            return false
        }
        guard await accountIsAvailable() else { return false }
        guard !isErasing, isActive, config.isEnabled() else { return false }
        guard await stageLocalChangesBeforeFetch() else { return false }
        ensureEngine()
        guard let engine else { return false }
        let activationAccountGeneration = accountGeneration
        var fetched = false
        setStatus(.idle)
        engine.state.add(pendingDatabaseChanges: channels.map { .saveZone(CKRecordZone(zoneID: $0.schema.zoneID)) })
        if !initialSetupOnly {
            for channel in channels { await cleanupLegacyZonesIfNeeded(for: channel) }
        }
        do {
            let options = initialSetupOnly
                ? CKSyncEngine.FetchChangesOptions(scope: .zoneIDs(initialSetupZoneIDs))
                : CKSyncEngine.FetchChangesOptions()
            try await fetchChangesDetached(engine, options: options)
            if initialSetupOnly {
                for channel in channels where initialSetupZoneIDs.contains(channel.schema.zoneID)
                    && channel.applySnapshot != nil {
                    guard isActive, config.isEnabled(), engine === self.engine,
                          accountGeneration == activationAccountGeneration else { return false }
                    if let activity = initialSetupActivity(for: channel.schema.zoneID) {
                        await reportInitialSetupActivity(activity)
                    }
                    guard isActive, config.isEnabled(), engine === self.engine,
                          accountGeneration == activationAccountGeneration else { return false }
                    await apply([:], to: channel)
                }
            } else {
                await markServerStateConfirmed()
            }
            recordFirstRunCloudFetch()
            fetched = true
        }
        catch { setDiagnostic("activate fetch: \(Self.describe(error))") }
        if initialSetupOnly {
            return fetched && isActive && config.isEnabled() && engine === self.engine
                && accountGeneration == activationAccountGeneration
        }
        await publishLocalChanges()
        reportRecordCount()
        await reconcileServerInventoryIfDue()
        return fetched && isActive && config.isEnabled() && engine === self.engine
            && accountGeneration == activationAccountGeneration
    }

    package func hasRestoredProfile(_ id: String) -> Bool {
        let key = SyncRecordKey(kind: .profile, id: id).recordName
        guard config.isEnabled(), verifiedAccountIdentity != nil,
              let entry = channels[0].ledger.entries[key], !entry.pendingDelete,
              let data = entry.syncedValue, let profile = CanonicalJSON.decode(ProfileSyncDTO.self, from: data)
        else { return false }
        return profile.id == id && profile.isAwaitingSetup != true
    }

    public func deactivate() {
        guard isActive || engine != nil else { return }
        isActive = false
        accountCheckRevision += 1
        identityAdmissionRevision += 1
        engineGeneration += 1   // fence any in-flight delegate calls tied to the old engine
        engine = nil
        setStatus(.disabled)
        PlozzLog.sync.info("CloudSync: deactivated")
    }

    public func deactivateAndCancel() async {
        let current = engine
        deactivate()
        await current?.cancelOperations()
    }

    private func recordFirstRunCloudFetch() {
        guard let id = config.installation.firstRunCaseID else { return }
        let url = stateFileURL.deletingLastPathComponent().appendingPathComponent("first-run-cloud.json")
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let receipt: [String: Any] = [
                "case": id.uuidString.lowercased(),
                "container": config.containerIdentifier,
                "zones": channels.map(\.schema.zoneName),
                "fetchSucceeded": true,
                "recordsBeforeInitialPublish": channels.reduce(0) { $0 + $1.ledger.entries.count }
            ]
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
                .write(to: url, options: .atomic)
        } catch {
            setDiagnostic("First-run cloud receipt could not be saved.")
        }
    }

    private func cleanupLegacyZonesIfNeeded(for channel: Channel) async {
        let zones = channel.schema.legacyZoneIDs
        guard !zones.isEmpty, !channelSchemas.contains(where: { zones.contains($0.zoneID) }) else { return }
        let key = channel.schema.userDefaultsKey(
            prefix: "com.plozz.cloudSync.didCleanupLegacyZones.v2",
            containerIdentifier: config.containerIdentifier
        )
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        do {
            let database = container.privateCloudDatabase
            try await Self.deleteLegacyZones(zones) { ids in
                try await database.modifyRecordZones(saving: [], deleting: ids).deleteResults
            }
            UserDefaults.standard.set(true, forKey: key)
            PlozzLog.sync.info("CloudSync: cleaned up legacy zones \(channel.schema.legacyZoneNames.joined(separator: ", "))")
        } catch {
            PlozzLog.sync.error("CloudSync: legacy zone cleanup failed (will retry): \(Self.describe(error))")
        }
    }

    static func deleteLegacyZones(
        _ zones: [CKRecordZone.ID],
        delete: @Sendable ([CKRecordZone.ID]) async throws -> [CKRecordZone.ID: Result<Void, Error>]
    ) async throws {
        var results: [CKRecordZone.ID: Result<Void, Error>] = [:]
        do {
            results = try await delete(zones)
        } catch let error as CKError where error.code == .partialFailure {
            let failures = error.partialErrorsByItemID
            for zone in zones { results[zone] = .failure(failures?[zone] ?? error) }
        }
        for zone in zones {
            guard let result = results[zone] else { throw CKError(.internalError) }
            do { try result.get() }
            catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone { continue }
        }
    }

    public func fetchNow() async {
        guard !isPreparingInitialSetup else { return }
        guard config.isEnabled() else {
            deactivate()
            return
        }
        guard isActive, await accountIsAvailable() else { return }
        guard await stageLocalChangesBeforeFetch() else { return }
        ensureEngine()
        guard let engine else { return }
        if (try? await fetchChangesDetached(engine)) != nil { await markServerStateConfirmed() }
        await publishLocalChanges()
        guard isActive, engine === self.engine else { return }
        try? await sendChangesDetached(engine)
        reportRecordCount()
        await reconcileServerInventoryIfDue()
    }

    public func syncNow() async {
        guard !isPreparingInitialSetup else { return }
        guard isActive else { return }
        guard config.isEnabled() else {
            deactivate()
            return
        }
        guard await accountIsAvailable() else { return }
        guard await stageLocalChangesBeforeFetch() else { return }
        ensureEngine()
        guard let engine else { return }
        setStatus(.syncing)
        var syncError: Error?
        do { try await fetchChangesDetached(engine); await markServerStateConfirmed() }
        catch { syncError = error }
        await publishLocalChanges()
        guard isActive, engine === self.engine else { return }
        do { try await sendChangesDetached(engine) } catch {
            if syncError == nil { syncError = error }
        }
        let inventoryReconciled = syncError == nil ? await reconcileServerInventory() : false
        reportRecordCount()
        if let syncError {
            setDiagnostic("sync: \(Self.describe(syncError))")
            setStatus(.error)
        } else if inventoryReconciled {
            setStatus(.idle, syncedNow: true)
        } else {
            setStatus(.error)
        }
    }

    static func describe(_ error: Error) -> String {  // l10n:content — developer-facing CloudKit diagnostic (NSError domain/code dump), logged only
        let ns = error as NSError
        var parts = ["\(ns.domain) code=\(ns.code): \(ns.localizedDescription)"]
        if let ck = error as? CKError {
            if let partials = ck.partialErrorsByItemID, !partials.isEmpty {
                let items = partials.prefix(4).map { "\($0.key): \(($0.value as NSError).code)" }.joined(separator: ", ")
                parts.append("partials[\(partials.count)]: \(items)")
            }
            if let retry = ck.retryAfterSeconds { parts.append("retryAfter=\(retry)s") }
        }
        if let u = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            parts.append("underlying: \(u.domain) code=\(u.code) \(u.localizedDescription)")
        }
        return parts.joined(separator: " | ")
    }

    // MARK: Publish (local → cloud)

    /// Bypass the baseline check only when reseeding a known-empty server. Fresh local writes
    /// can otherwise overwrite unseen peer edits.
    @discardableResult
    public func publishLocalChanges(bypassBaselineGate: Bool = false) async -> Bool {
        guard verifiedAccountIdentity != nil, !isPreparingInitialSetup,
              !isErasing, isActive, config.isEnabled(), let engine else { return false }
        var completed = true
        for channel in channels {
            let published = await publish(channel, engine: engine, bypassBaselineGate: bypassBaselineGate)
            completed = completed && published
        }
        if isActive, config.isEnabled(), engine === self.engine { setStatus(.idle) }
        return completed
    }

    private func publish(_ channel: Channel, engine: CKSyncEngine, bypassBaselineGate: Bool) async -> Bool {
        let generation = engineGeneration
        guard !isErasing, isActive, engine === self.engine else { return false }
        guard !suspendPublishUntilFetch else {
            PlozzLog.sync.info("CloudSync[\(channel.schema.zoneName)]: publish skipped — suspended pending account-switch fetch")
            return false
        }
        guard !isFullResyncing else {
            PlozzLog.sync.info("CloudSync[\(channel.schema.zoneName)]: publish skipped — full resync in progress")
            return false
        }
        guard bypassBaselineGate || didConfirmServerState || channel.ledger.hasServerBaseline else {
            PlozzLog.sync.info("CloudSync[\(channel.schema.zoneName)]: publish deferred — server state not yet confirmed on a baseline-less device")
            return false
        }
        var desired: [SyncRecordID: Data] = [:]
        var stabilized = false
        activeCaptures += 1
        defer { activeCaptures -= 1 }
        channel.captureRevision += 1
        let captureRevision = channel.captureRevision
        let selection = channel.selectiveSync?.selection()
        for _ in 0..<4 {
            guard persist() else { return false }
            guard !Task.isCancelled, isActive, engine === self.engine,
                  generation == engineGeneration, config.isEnabled(),
                  captureRevision == channel.captureRevision else { return false }
            let rev = channel.ledger.remoteRevision
            let authority = channel.currentAuthority
            if let capture = channel.captureSnapshot {
                do { desired = try await capture(channel.snapshot(cloudAccountID: verifiedAccountIdentity)) }
                catch {
                    guard !Task.isCancelled, !isErasing, isActive, engine === self.engine,
                          generation == engineGeneration, config.isEnabled(),
                          captureRevision == channel.captureRevision,
                          authority == channel.currentAuthority else { return false }
                    if error is CancellationError { continue }
                    reportLocalCaptureFailure(error, channel: channel)
                    return false
                }
            } else {
                desired = await channel.captureRecords(channel.ledger.syncedValues())
            }
            guard !Task.isCancelled, !isErasing, isActive, engine === self.engine,
                  generation == engineGeneration, config.isEnabled(),
                  captureRevision == channel.captureRevision,
                  authority == channel.currentAuthority else { return false }
            if channel.ledger.remoteRevision == rev { stabilized = true; break }
        }
        // A remote apply can advance the baseline during capture. Reconciling an older
        // snapshot against it can undo the incoming change.
        guard selection == channel.selectiveSync?.selection() else { return false }
        guard stabilized else {
            reportLocalCaptureFailure(CancellationError(), channel: channel)
            return false
        }
        let eligible = eligibleRecords(desired, for: channel, reseeding: bypassBaselineGate)
        let plan = channel.ledger.reconcileLocal(
            desired: eligible,
            now: nowMillis(), synthesizeDeletions: channel.isHydrated(),
            participates: { selection?.permitsLiveTVRecord($0) ?? true })
        if !plan.refusedDeletions.isEmpty {
            setDiagnostic("refused \(plan.refusedDeletions.count) deletion(s) in \(channel.schema.zoneName) — capture looked incomplete; not wiping peers")
        }
        guard persist() else { return false }
        failures.record(nil, for: .captureZone(channel.schema.zoneID))
        guard !plan.isEmpty else {
            PlozzLog.sync.info("CloudSync[\(channel.schema.zoneName)]: publish — nothing changed")
            return true
        }
        var pending: [CKSyncEngine.PendingRecordZoneChange] = []
        for up in plan.uploads { pending.append(.saveRecord(channel.schema.recordID(forRecordName: up.recordName))) }
        for name in plan.deletes { pending.append(.deleteRecord(channel.schema.recordID(forRecordName: name))) }
        engine.state.add(pendingRecordZoneChanges: pending)
        reportRecordCount()
        PlozzLog.sync.info("CloudSync[\(channel.schema.zoneName)]: queued \(plan.uploads.count) save(s), \(plan.deletes.count) delete(s)")
        return true
    }

    private func reportLocalCaptureFailure(_ error: any Error, channel: Channel) {
        failures.record(CloudSyncFailures.LocalCaptureFailure(
            zoneID: channel.schema.zoneID, underlying: error
        ), for: .captureZone(channel.schema.zoneID))
        let underlying = error as NSError
        setDiagnostic("Channel capture unavailable in \(channel.schema.zoneName) (\(underlying.domain) code \(underlying.code))")
        setStatus(.error)
    }

    /// Delete records rather than zones so peers receive deletions without invalidating their
    /// change tokens.
    @discardableResult
    public func deleteAllServerData() async -> CloudSyncRecoveryResult {
        guard isActive, let engine else { return .unavailable }
        for channel in channels {
            let names = channel.ledger.entries.keys
            guard !names.isEmpty else { continue }
            var pending: [CKSyncEngine.PendingRecordZoneChange] = []
            for name in names { pending.append(.deleteRecord(channel.schema.recordID(forRecordName: name))) }
            engine.state.add(pendingRecordZoneChanges: pending)
        }
        guard isActive, engine === self.engine else { return .interrupted }
        do {
            try await sendChangesDetached(engine)
        } catch {
            setDiagnostic("delete synced data: \(Self.describe(error))")
            setStatus(.error, error: (error as NSError).localizedDescription)
            return .failed
        }
        guard isActive, engine === self.engine else { return .interrupted }
        guard engine.state.pendingRecordZoneChanges.isEmpty else {
            setDiagnostic("delete synced data: some deletions remain pending")
            return .failed
        }
        for channel in channels { channel.ledger = SyncLedger() }
        return persist() ? .completed : .failed
    }

    /// Keep the engine stopped even after a partial erase or it can republish the data just
    /// removed.
    public func eraseAllServerData(
        trackerStores: [any TraktTokenStoring] = [],
        authorized: @escaping @Sendable () async -> Bool,
        stopSync: @escaping @Sendable () async -> Void
    ) async -> CloudSyncRecoveryResult {
        guard !isErasing else { return .interrupted }
        guard hasCloudKitEntitlement,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              NSClassFromString("XCTestCase") == nil else { return .unavailable }
        isErasing = true
        defer { isErasing = false }
        guard await authorized(), await accountIsAvailable() else { return .unavailable }
        do {
            let accountID = try await container.userRecordID()
            guard await authorized() else { return .interrupted }
            let previousEngine = engine
            deactivate()
            if let previousEngine {
                await Task.detached(priority: .userInitiated) {
                    await previousEngine.cancelOperations()
                }.value
            }
            await stopSync()
            let database = container.privateCloudDatabase
            let zones = Array(Set(channels.flatMap { channel in
                [channel.schema.zoneID] + channel.schema.legacyZoneIDs
            }))
            try await TraktSharedRefresh.shared.withCloudErasure(stores: trackerStores) {
                try await CloudSyncErasure.run(
                    zones: zones,
                    validate: { try await self.validateErasure(accountID: accountID, authorized: authorized) },
                    records: { try await CloudSyncErasure.recordIDs(in: $0, database: database) },
                    delete: { try await CloudSyncErasure.delete($0, database: database) }
                )
            }
            guard clearErasedLocalState() else { return .failed }
            reportRecordCount()
            return .completed
        } catch is CancellationError {
            return .interrupted
        } catch CloudSyncErasure.Failure.authorizationChanged {
            setDiagnostic("Erase interrupted by a profile or iCloud account change.")
            return .interrupted
        } catch {
            PlozzLog.sync.error("CloudSync: erase failed (code \((error as NSError).code)); local reset not completed")
            setDiagnostic("Could not finish erasing synced data; some records may already be deleted.")
            return .failed
        }
    }

    private func validateErasure(
        accountID: CKRecord.ID, authorized: @Sendable () async -> Bool
    ) async throws {
        guard await authorized(), try await container.userRecordID() == accountID else {
            throw CloudSyncErasure.Failure.authorizationChanged
        }
    }

    func clearErasedLocalState() -> Bool {
        guard restorePersistedStateIfNeeded() else { return false }
        for channel in channels { channel.ledger = SyncLedger() }
        engineState = nil
        didConfirmServerState = false
        return persist()
    }

    @discardableResult
    public func resetAndReseed() async -> CloudSyncRecoveryResult {
        guard isActive, config.isEnabled(), await accountIsAvailable() else { return .unavailable }
        guard restorePersistedStateIfNeeded() else { return .failed }
        setStatus(.syncing)
        let deletion = await deleteAllServerData()
        guard deletion == .completed else { return deletion }
        guard isActive, config.isEnabled() else { return .interrupted }
        rebuildEngine()
        guard let engine else { return .failed }
        let published = await publishLocalChanges(bypassBaselineGate: true)
        guard isActive, engine === self.engine, config.isEnabled() else { return .interrupted }
        guard published else { return .failed }
        do {
            try await sendChangesDetached(engine)
            guard isActive, engine === self.engine, config.isEnabled() else { return .interrupted }
            guard channels.allSatisfy({
                $0.ledger.pendingUploads().isEmpty && $0.ledger.pendingDeletes().isEmpty
            }) else {
                setDiagnostic("reset: some changes remain pending")
                return .failed
            }
            if let error = failures.error { throw error }
            setStatus(.idle, syncedNow: true)
            PlozzLog.sync.info("CloudSync: reset + reseeded from this device")
            return .completed
        } catch {
            setDiagnostic("reset: \(Self.describe(error))")
            setStatus(.error, error: (error as NSError).localizedDescription)
            return .failed
        }
    }

    @discardableResult
    public func redownloadFromCloud() async -> CloudSyncRecoveryResult {
        guard isActive, config.isEnabled() else { return .unavailable }
        guard await accountIsAvailable() else { return .unavailable }
        guard !isFullResyncing else { return .interrupted }
        guard restorePersistedStateIfNeeded() else { return .failed }
        let previousLedgers = channels.map(\.ledger)
        let previousEngineState = engineState
        let previousAccountGeneration = accountGeneration
        let owner = UUID()
        fullResyncOwner = owner
        defer { if fullResyncOwner == owner { fullResyncOwner = nil } }
        var committed = false
        setStatus(.syncing)
        PlozzLog.sync.info("CloudSync: redownload — full resync (keep local, reset token)")
        isFullResyncing = true
        fullResyncChanges = [:]
        fullResyncReceipts = [:]
        for channel in channels { channel.ledger.beginFullResync() }
        rebuildEngine(resetState: true)   // nil token ⇒ COMPLETE re-fetch; fences old events
        guard let engine else {
            isFullResyncing = false
            for (channel, ledger) in zip(channels, previousLedgers) { channel.ledger = ledger }
            engineState = previousEngineState
            setStatus(.error, error: "engine unavailable")
            return .failed
        }
        do {
            engine.state.add(pendingDatabaseChanges: channels.map { .saveZone(CKRecordZone(zoneID: $0.schema.zoneID)) })
            try await fetchChangesDetached(engine)
            guard isActive, engine === self.engine else {
                throw CancellationError()
            }
            var confirmedDeletedByZone: [String: Set<SyncRecordID>] = [:]
            var finalizedByZone: [String: SyncLocalChanges] = [:]
            var deletedCaptureDigestsByZone: [String: [SyncRecordID: Data]] = [:]
            for channel in channels {
                // A complete CloudKit fetch can omit recent writes. Confirm each
                // missing record directly and treat only unknownItem as proof of
                // deletion.
                let candidates = channel.ledger.resyncDeletionCandidates()
                var confirmedDeleted: Set<SyncRecordID> = []
                if !candidates.isEmpty {
                    let verdict = await verifyDeletionCandidates(candidates, schema: channel.schema)
                    guard isActive, engine === self.engine else {
                        throw CancellationError()
                    }
                    guard verdict.completed else { throw CloudSyncStateCodec.Failure.unavailable }
                    confirmedDeleted = verdict.confirmedDeleted
                    if !verdict.stillPresent.isEmpty {
                        let recovered = channel.ledger.applyFetched(
                            saved: verdict.stillPresent, deleted: [], now: nowMillis())
                        for (key, value) in recovered {
                            fullResyncChanges[channel.schema.zoneName, default: [:]].updateValue(value, forKey: key)
                        }
                        PlozzLog.sync.info(
                            "CloudSync[\(channel.schema.zoneName)]: redownload — \(verdict.stillPresent.count) record(s) missing from the fetch still exist on the server; kept"
                        )
                    }
                }
                confirmedDeletedByZone[channel.schema.zoneName] = confirmedDeleted
            }
            for channel in channels {
                var receipts = fullResyncReceipts[channel.schema.zoneName, default: [:]]
                receipts.merge(channel.captureReceipts(
                    for: Array(confirmedDeletedByZone[channel.schema.zoneName, default: []])
                ), uniquingKeysWith: { _, latest in latest })
                deletedCaptureDigestsByZone[channel.schema.zoneName] = receipts
                let deletions = channel.ledger
                    .endFullResync(
                        confirmedDeleted: confirmedDeletedByZone[
                            channel.schema.zoneName,
                            default: []
                        ]
                    )
                var finalized = fullResyncChanges[channel.schema.zoneName, default: [:]]
                for (key, value) in deletions { finalized.updateValue(value, forKey: key) }
                finalizedByZone[channel.schema.zoneName] = finalized
            }
            guard persist(committingFullResync: true) else { throw CloudSyncStateCodec.Failure.unavailable }
            committed = true
            reportRecordCount()
            for channel in channels {
                guard fullResyncOwner == owner, previousAccountGeneration == accountGeneration,
                      isActive, engine === self.engine else { throw CancellationError() }
                guard let finalized = finalizedByZone[channel.schema.zoneName],
                      !finalized.isEmpty else {
                    continue
                }
                await apply(
                    finalized, to: channel,
                    deletedCaptureDigests: deletedCaptureDigestsByZone[channel.schema.zoneName, default: [:]]
                )
                guard fullResyncOwner == owner, previousAccountGeneration == accountGeneration,
                      isActive, engine === self.engine else { throw CancellationError() }
            }
            isFullResyncing = false
            fullResyncChanges = [:]
            fullResyncReceipts = [:]
            await markServerStateConfirmed()
            guard isActive, engine === self.engine else { return .interrupted }
            var pending: [CKSyncEngine.PendingRecordZoneChange] = []
            for channel in channels {
                pending += channel.ledger.pendingUploads().map { .saveRecord(channel.schema.recordID(forRecordName: $0.recordName)) }
                pending += channel.ledger.pendingDeletes().map { .deleteRecord(channel.schema.recordID(forRecordName: $0)) }
            }
            if !pending.isEmpty { engine.state.add(pendingRecordZoneChanges: pending); try await sendChangesDetached(engine) }
            await publishLocalChanges()
            guard isActive, engine === self.engine else { return .interrupted }
            if let error = failures.error { throw error }
            let total = channels.reduce(0) { $0 + $1.ledger.count }
            rebuildEngine()
            setStatus(.idle, syncedNow: true)
            PlozzLog.sync.info("CloudSync: redownload complete — \(total) record(s)")
            return .completed
        } catch {
            guard fullResyncOwner == owner, previousAccountGeneration == accountGeneration else { return .interrupted }
            isFullResyncing = false
            fullResyncChanges = [:]
            fullResyncReceipts = [:]
            if !committed {
                for (channel, ledger) in zip(channels, previousLedgers) { channel.ledger = ledger }
                hasRestoredLocalState = true
                self.engine = nil
                engineGeneration += 1
                engineState = previousEngineState
                didConfirmServerState = false
                persist()
            } else {
                self.engine = nil
                engineGeneration += 1
            }
            setDiagnostic("redownload: \(Self.describe(error))")
            setStatus(.error, error: (error as NSError).localizedDescription)
            return .failed
        }
    }

    // MARK: Engine setup

    private func ensureEngine() {
        let automaticallySync = !isFullResyncing && !isPreparingInitialSetup
        guard engine == nil || engineAutomaticallySyncs != automaticallySync else { return }
        rebuildEngine()
    }

    private func rebuildEngine() {
        rebuildEngine(resetState: false)
    }

    private func rebuildEngine(resetState: Bool) {
        guard !isErasing else { return }
        guard restorePersistedStateIfNeeded() else { return }
        engineGeneration += 1
        if resetState { engineState = nil }
        var configuration = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase, stateSerialization: engineState, delegate: self)
        configuration.automaticallySync = !isFullResyncing && !isPreparingInitialSetup
        engine = CKSyncEngine(configuration)
        engineAutomaticallySyncs = configuration.automaticallySync
        PlozzLog.sync.info("CloudSync: engine initialized (gen \(engineGeneration), resetState=\(resetState))")
    }

    // MARK: Engine entry points (CloudKit re-entrancy trap)
    var initialSetupZoneIDs: [CKRecordZone.ID] {
        let schemas: [CloudSyncSchemaDescriptor] = [
            config.schema, .providerCredentialsV1, .seerCredentialsV1, .liveTVSourcesV1
        ].map { $0.scoped(to: config.installation) }
        return channels.filter { schemas.contains($0.schema) }.map { $0.schema.zoneID }
    }

    func initialSetupActivity(for zoneID: CKRecordZone.ID) -> InitialSetupRestorationActivity? {
        if zoneID == schema.zoneID { return .profilesAndSettings }
        if zoneID == CloudSyncSchemaDescriptor.providerCredentialsV1.scoped(to: config.installation).zoneID
            || zoneID == CloudSyncSchemaDescriptor.seerCredentialsV1.scoped(to: config.installation).zoneID {
            return .servers
        }
        if zoneID == CloudSyncSchemaDescriptor.liveTVSourcesV1.scoped(to: config.installation).zoneID {
            return .liveTVSources
        }
        return nil
    }

    private func reportInitialSetupActivity(_ activity: InitialSetupRestorationActivity) async {
        guard isPreparingInitialSetup, let handler = initialSetupActivityHandler else { return }
        await outsideDelegateContext { await handler(activity) }
    }

    private func fetchChangesDetached(
        _ engine: CKSyncEngine, options: CKSyncEngine.FetchChangesOptions = .init()
    ) async throws {
        explicitFetches += 1
        defer {
            explicitFetches -= 1
            if isActive, engine === self.engine { setStatus(.idle, syncedNow: true) }
        }
        do {
            try await Task.detached(priority: .userInitiated) { try await engine.fetchChanges(options) }.value
        } catch {
            guard isActive, engine === self.engine else { throw CancellationError() }
            failures.record(error, for: .fetchDatabase)
            setDiagnostic("fetch: \(Self.describe(error))")
            setStatus(.error)
            throw error
        }
        guard isActive, engine === self.engine else { throw CancellationError() }
        failures.record(nil, for: .fetchDatabase)
        if let error = failures.fetchError { throw error }
    }

    private func sendChangesDetached(_ engine: CKSyncEngine) async throws {
        explicitSends += 1
        defer {
            explicitSends -= 1
            if isActive, engine === self.engine { setStatus(.idle, syncedNow: true) }
        }
        do {
            try await Task.detached(priority: .userInitiated) { try await engine.sendChanges() }.value
        } catch {
            guard isActive, engine === self.engine else { throw CancellationError() }
            failures.record(error, for: .sendChanges)
            setDiagnostic("send: \(Self.describe(error))")
            setStatus(.error)
            throw error
        }
        guard isActive, engine === self.engine else { throw CancellationError() }
        failures.record(nil, for: .sendChanges)
        if let error = failures.sendError { throw error }
    }

    /// CloudKit traps on fetch or send from a delegate context. Ordinary tasks inherit that
    /// marker, so detach before app callbacks can spawn more sync work.
    private func outsideDelegateContext(_ body: @escaping @Sendable () async -> Void) async {
        await Task.detached(priority: .userInitiated, operation: body).value
    }

    private func apply(
        _ changes: SyncLocalChanges, to channel: Channel, deletedCaptureDigests: [SyncRecordID: Data] = [:]
    ) async {
        guard persist() else { return }
        if let applySnapshot = channel.applySnapshot {
            let changes = channel.selectiveSync.map { policy in
                let selection = policy.selection()
                return changes.filter { selection.permitsLiveTVRecord($0.key) }
            } ?? changes
            let snapshot = channel.snapshot(
                deleted: Set(changes.filter { $0.value == nil }.keys), changes: changes,
                deletedCaptureDigests: deletedCaptureDigests, cloudAccountID: verifiedAccountIdentity
            )
            await outsideDelegateContext { await applySnapshot(snapshot) }
        } else {
            let applyRecords = channel.applyRecords
            await outsideDelegateContext { await applyRecords(changes) }
        }
    }

    private func accepts(_ incoming: [SyncRemoteRecord], for channel: Channel) -> Bool {
        guard let maximum = channel.schema.maximumPayloadBytes else { return true }
        var sizes = channel.ledger.entries.mapValues { max($0.localValue.count, $0.syncedValue?.count ?? 0) }
        for record in incoming { sizes[record.recordName] = max(sizes[record.recordName] ?? 0, record.value.count) }
        guard sizes.values.reduce(0, +) > maximum else { return true }
        isActive = false
        engine = nil
        engineGeneration += 1
        engineState = nil
        persist()
        setDiagnostic("Encrypted source collection exceeds the supported size; keeping local state and requiring a fresh fetch.")
        setStatus(.error, error: "Live TV source sync exceeds this device's supported size. Saved sources have not been removed.")
        return false
    }

    private func accountIsAvailable() async -> Bool {
        guard hasCloudKitEntitlement else { return false }
        let container = container
        return await checkAccountAvailability(
            accountStatus: { try await container.accountStatus() },
            accountIdentity: { try await container.userRecordID().recordName },
            retryDelays: [.seconds(2), .seconds(5), .seconds(15)]
        )
    }

    func checkAccountAvailability(
        accountStatus: @Sendable () async throws -> CKAccountStatus,
        accountIdentity: @Sendable () async throws -> String,
        retryDelays: [Duration] = [],
        waitBeforeRetry: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async -> Bool {
        guard isActive, config.isEnabled(), !Task.isCancelled else { return false }
        accountCheckRevision += 1
        identityAdmissionRevision += 1
        let revision = accountCheckRevision
        let generation = accountGeneration
        let verificationAuthorities = channels.map { $0.accountVerificationAuthority() }
        var retries = 0
        while true {
            guard generation == accountGeneration, revision == accountCheckRevision,
                  isActive, config.isEnabled(), !Task.isCancelled else { return false }
            do {
                let status = try await accountStatus()
                guard generation == accountGeneration, revision == accountCheckRevision,
                      isActive, config.isEnabled(), !Task.isCancelled else { return false }
                if status == .noAccount {
                    if verifiedAccountIdentity != nil || pendingAccountIdentity != nil {
                        do {
                            try await resetForAccountChange()
                        } catch {
                            guard revision == accountCheckRevision, isActive, config.isEnabled(),
                                  !Task.isCancelled, !(error is CancellationError) else { return false }
                            reportAccountCheckFailure(error)
                            return false
                        }
                    }
                    guard revision == accountCheckRevision, isActive, config.isEnabled(),
                          !Task.isCancelled else { return false }
                    setStatus(.signedOut)
                    return false
                }
                guard status == .available else {
                    let code: CKError.Code
                    switch status {
                    case .restricted: code = .permissionFailure
                    case .temporarilyUnavailable: code = .accountTemporarilyUnavailable
                    default: code = .internalError
                    }
                    throw CKError(code)
                }
                let identity = try await accountIdentity()
                guard generation == accountGeneration, revision == accountCheckRevision,
                      config.isEnabled(), isActive, !Task.isCancelled else { return false }
                return await confirmAccountIdentity(
                    identity, verificationAuthorities: verificationAuthorities, reverifyIdentity: accountIdentity)
            } catch {
                guard generation == accountGeneration, revision == accountCheckRevision,
                      isActive, config.isEnabled(), !Task.isCancelled,
                      !(error is CancellationError) else { return false }
                reportAccountCheckFailure(error)
                guard (error as? CKError)?.code == .accountTemporarilyUnavailable,
                      retries < retryDelays.count else { return false }
                let delay = retryDelays[retries]
                retries += 1
                do {
                    try await waitBeforeRetry(delay)
                } catch {
                    guard generation == accountGeneration, revision == accountCheckRevision,
                          isActive, config.isEnabled(), !Task.isCancelled,
                          !(error is CancellationError) else { return false }
                    reportAccountCheckFailure(error)
                    return false
                }
            }
        }
    }

    private func reportAccountCheckFailure(_ error: Error) {
        setDiagnostic("Cloud account verification: \(Self.describe(error))")
        setStatus(.error, error: error.localizedDescription,
                  reason: (error as? CKError)?.code == .accountTemporarilyUnavailable
                    ? .accountTemporarilyUnavailable : nil)
    }

    func confirmAccountIdentity(
        _ identity: String,
        verificationAuthorities: [String]? = nil,
        reverifyIdentity: @Sendable () async throws -> String
    ) async -> Bool {
        guard isActive, config.isEnabled(), !Task.isCancelled else { return false }
        guard !identity.isEmpty else {
            reportAccountCheckFailure(CKError(.internalError))
            return false
        }
        identityAdmissionRevision += 1
        let admission = identityAdmissionRevision
        var authorities = verificationAuthorities ?? channels.map { $0.accountVerificationAuthority() }
        guard authorities == channels.map({ $0.accountVerificationAuthority() }) else { return false }
        let url = config.stateFileURL.appendingPathExtension("account")
        do {
            let previous: String?
            do { previous = try JSONDecoder().decode(String.self, from: Data(contentsOf: url)) }
            catch CocoaError.fileReadNoSuchFile { previous = nil }
            let generation: Int
            if let previous, previous != identity {
                generation = try await resetForAccountChange()
                guard generation == accountGeneration, admission == identityAdmissionRevision,
                      isActive, config.isEnabled(), !Task.isCancelled else { return false }
                authorities = channels.map { $0.accountVerificationAuthority() }
                guard try await reverifyIdentity() == identity else { throw CancellationError() }
            } else {
                generation = accountGeneration
            }
            guard generation == accountGeneration, admission == identityAdmissionRevision,
                  authorities == channels.map({ $0.accountVerificationAuthority() }),
                  isActive, config.isEnabled(), !Task.isCancelled else { return false }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(identity).write(to: url, options: .atomic)
            pendingAccountIdentity = identity
            for (index, channel) in channels.enumerated() {
                try await channel.onAccountVerified(identity, authorities[index])
                guard generation == accountGeneration, admission == identityAdmissionRevision,
                      isActive, config.isEnabled(), !Task.isCancelled else { return false }
            }
            pendingAccountIdentity = nil
            verifiedAccountIdentity = identity
            return true
        } catch {
            guard admission == identityAdmissionRevision, isActive, config.isEnabled(),
                  !Task.isCancelled, !(error is CancellationError) else { return false }
            verifiedAccountIdentity = nil
            pendingAccountIdentity = nil
            setDiagnostic("Cloud account identity could not be verified; synchronization remains paused")
            setStatus(.error, error: error.localizedDescription)
            return false
        }
    }

    @discardableResult
    private func resetForAccountChange() async throws -> Int {
        verifiedAccountIdentity = nil
        pendingAccountIdentity = nil
        fullResyncOwner = nil
        isFullResyncing = false
        fullResyncChanges = [:]
        fullResyncReceipts = [:]
        accountGeneration += 1
        let generation = accountGeneration
        engineGeneration += 1
        engine = nil
        guard restorePersistedStateIfNeeded() else { throw CloudSyncStateCodec.Failure.unavailable }
        failures = CloudSyncFailures()
        engineState = nil
        didConfirmServerState = false
        for channel in channels { channel.ledger = SyncLedger() }
        suspendPublishUntilFetch = true
        for channel in channels {
            guard generation == accountGeneration else { throw CancellationError() }
            let reset = channel.onAccountSwitch
            await outsideDelegateContext { await reset() }
            guard generation == accountGeneration else { throw CancellationError() }
            channel.ledgerAuthority = channel.currentAuthority
        }
        guard persist() else { throw CloudSyncStateCodec.Failure.unavailable }
        return generation
    }

    private func eligibleRecords(
        _ desired: [SyncRecordID: Data], for channel: Channel, reseeding: Bool = false
    ) -> [SyncRecordID: Data] {
        desired.filter { name, _ in
            guard !Self.excludesFromLedger(name, schema: channel.schema) else { return false }
            // A pre-upgrade layout has no edit clock until this device sees the family's baseline.
            return didConfirmServerState || reseeding || !channel.isPrimary || channel.ledger.entries[name] != nil
                || SyncRecordKey.parse(name)?.deviceFamily == nil
        }
    }

    /// Stage offline and debounced edits before a fetch can replace them.
    func stageLocalChangesBeforeFetch() async -> Bool {
        guard !isErasing, !isFullResyncing, verifiedAccountIdentity != nil,
              restorePersistedStateIfNeeded() else { return false }
        activeCaptures += 1
        defer { activeCaptures -= 1 }
        let generation = accountGeneration
        let engineRevision = engineGeneration
        for channel in channels where channel.ledger.hasServerBaseline {
            var staged = false
            channel.captureRevision += 1
            let captureRevision = channel.captureRevision
            if channel.isPrimary, !hasAppliedNavigation {
                guard isActive, config.isEnabled(), !Task.isCancelled else { return false }
                let cached = channel.ledger.entries.filter {
                    !$0.value.dirty && !$0.value.pendingDelete && $0.value.syncedValue != nil
                        && SyncRecordKey.parse($0.key)?.deviceFamily != nil
                }.mapValues(\.syncedValue)
                if !cached.isEmpty {
                    await channel.applyRecords(cached)
                    guard generation == accountGeneration, captureRevision == channel.captureRevision,
                          engineRevision == engineGeneration, !isErasing, !isFullResyncing else { return false }
                    engineStateRevision &+= 1
                }
                hasAppliedNavigation = true
            }
            for _ in 0..<4 {
                let selection = channel.selectiveSync?.selection()
                if let selection {
                    channel.ledger.discardPendingEdits(excluding: selection.permitsLiveTVRecord)
                }
                guard isActive, !Task.isCancelled, !isErasing, !isFullResyncing,
                      generation == accountGeneration, config.isEnabled(),
                      engineRevision == engineGeneration,
                      captureRevision == channel.captureRevision else { return false }
                let revision = channel.ledger.remoteRevision
                let authority = channel.currentAuthority
                do {
                    let desired: [SyncRecordID: Data]
                    if let capture = channel.captureSnapshot {
                        desired = try await capture(channel.snapshot(cloudAccountID: verifiedAccountIdentity))
                    } else {
                        desired = await channel.captureRecords(channel.ledger.syncedValues())
                    }
                    guard isActive, !Task.isCancelled, !isErasing, !isFullResyncing,
                          generation == accountGeneration, config.isEnabled(),
                          engineRevision == engineGeneration,
                          captureRevision == channel.captureRevision,
                          authority == channel.currentAuthority else { return false }
                    guard revision == channel.ledger.remoteRevision,
                          selection == channel.selectiveSync?.selection() else { continue }
                    let eligible = eligibleRecords(desired, for: channel)
                    _ = channel.ledger.reconcileLocal(
                        desired: eligible,
                        now: nowMillis(), synthesizeDeletions: channel.isHydrated(),
                        participates: { selection?.permitsLiveTVRecord($0) ?? true })
                    staged = true
                    break
                } catch {
                    guard isActive, !Task.isCancelled, !isErasing, !isFullResyncing,
                          generation == accountGeneration, config.isEnabled(),
                          engineRevision == engineGeneration,
                          captureRevision == channel.captureRevision,
                          authority == channel.currentAuthority else { return false }
                    if error is CancellationError { continue }
                    reportLocalCaptureFailure(error, channel: channel)
                    return false
                }
            }
            guard staged else {
                reportLocalCaptureFailure(CancellationError(), channel: channel)
                return false
            }
            guard persist() else { return false }
            failures.record(nil, for: .captureZone(channel.schema.zoneID))
        }
        return persist()
    }

    // MARK: Persistence

    private struct Persisted: Codable {
        var ledger: SyncLedger
        var engineState: CKSyncEngine.State.Serialization?
        var hasAppliedNavigation: Bool?
    }

    @discardableResult
    private func restorePersistedStateIfNeeded() -> Bool {
        guard !hasRestoredLocalState else { return true }
        do {
            let primary = Self.loadPersisted(from: config.stateFileURL)
            hasAppliedNavigation = primary?.hasAppliedNavigation ?? (primary?.ledger.hasServerBaseline != true)
            var needsFullFetch = false
            let additional: [(ledger: SyncLedger, authority: String?)] = try channels.dropFirst().map { channel in
                let authority = channel.currentAuthority
                if channel.usesRecordLedger {
                    let ledger = try CloudSyncSealedLedger.load(
                        from: channel.stateFileURL, codec: channel.stateCodec, authority: authority
                    )
                    if ledger == nil { needsFullFetch = true }
                    return (ledger ?? SyncLedger(), authority)
                }
                return (Self.loadLedger(from: channel.stateFileURL) ?? SyncLedger(), authority)
            }
            engineState = needsFullFetch ? nil : primary?.engineState
            let restoredChannels = [(ledger: primary?.ledger ?? SyncLedger(), authority: channels[0].ledgerAuthority)] + additional
            for (channel, restored) in zip(channels, restoredChannels) {
                channel.ledger = SyncLedger(
                    checkpoint: restored.ledger.checkpoint,
                    entries: restored.ledger.entries.filter {
                        !Self.excludesFromLedger($0.key, schema: channel.schema)
                    }
                )
                channel.ledgerAuthority = restored.authority
                if !restored.ledger.entries.isEmpty,
                   channel.ledger.entries.count == restored.ledger.entries.count,
                   !(channel.isPrimary && needsFullFetch) {
                    channel.persistence.markRestored(
                        ledger: channel.ledger,
                        engineRevision: channel.isPrimary ? engineStateRevision : nil,
                        authority: channel.ledgerAuthority
                    )
                }
            }
            hasRestoredLocalState = true
            return true
        } catch {
            setDiagnostic("Encrypted sync state could not be restored (code \((error as NSError).code)); keeping saved data.")
            setStatus(.error, error: "Encrypted sync state is unavailable. Saved data has not been reset.")
            return false
        }
    }

    func restoredLedgers() throws -> [SyncLedger] {
        guard restorePersistedStateIfNeeded() else { throw CloudSyncStateCodec.Failure.unavailable }
        return channels.map(\.ledger)
    }

    private static func loadPersisted(from url: URL) -> Persisted? {
        IOTimingDiagnostics.measure(
            .cloudLedgerLoad, metrics: { (result: Persisted?) in .init(items: result?.ledger.entries.count) }
        ) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? JSONDecoder().decode(Persisted.self, from: data)
        }
    }

    private static func loadLedger(from url: URL) -> SyncLedger? {
        IOTimingDiagnostics.measure(
            .cloudLedgerLoad, metrics: { (result: SyncLedger?) in .init(items: result?.entries.count) }
        ) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            if let ledger = try? JSONDecoder().decode(SyncLedger.self, from: data) {
                return ledger
            }
            return try? JSONDecoder().decode(Persisted.self, from: data).ledger
        }
    }

    private func verifyDeletionCandidates(
        _ names: [SyncRecordID], schema: CloudSyncSchemaDescriptor
    ) async -> (confirmedDeleted: Set<SyncRecordID>, stillPresent: [SyncRemoteRecord], completed: Bool) {
        var confirmed: Set<SyncRecordID> = []
        var present: [SyncRemoteRecord] = []
        var completed = true
        let database = container.privateCloudDatabase
        for chunk in stride(from: 0, to: names.count, by: 200).map({
            Array(names[$0..<min($0 + 200, names.count)])
        }) {
            guard !Task.isCancelled else { return (confirmed, present, false) }
            let ids = chunk.map { schema.recordID(forRecordName: $0) }
            do {
                let results = try await database.records(for: ids)
                if results.count != ids.count { completed = false }
                for (id, result) in results {
                    switch result {
                    case .success(let record):
                        if let decoded = SyncRemoteRecord(ckRecord: record, schema: schema) {
                            present.append(decoded)
                        } else {
                            completed = false
                            setDiagnostic("Existence check returned an invalid record in \(schema.zoneName); keeping local data.")
                        }
                    case .failure(let error):
                        if let ckError = error as? CKError, ckError.code == .unknownItem {
                            confirmed.insert(id.recordName)
                        } else {
                            completed = false
                            PlozzLog.sync.info(
                                "CloudSync: inconclusive existence check for \(id.recordName): \(Self.describe(error)); keeping"
                            )
                        }
                    }
                }
            } catch {
                completed = false
                PlozzLog.sync.info(
                    "CloudSync: existence check failed for \(chunk.count) record(s): \(Self.describe(error)); keeping"
                )
            }
        }
        return (confirmed, present, completed)
    }

    // MARK: Convergence check

    private static let inventoryReconcileInterval: TimeInterval = 6 * 60 * 60

    private func reconcileServerInventoryIfDue() async {
        let key = "com.plozz.cloudSync.lastInventoryReconcile.v2.\(config.containerIdentifier)"
        let last = UserDefaults.standard.double(forKey: key)
        let now = Date().timeIntervalSince1970
        guard last <= 0 || now - last >= Self.inventoryReconcileInterval else {
            let mins = Int((Self.inventoryReconcileInterval - (now - last)) / 60)
            PlozzLog.sync.info("CloudSync: inventory check throttled (next in ~\(mins)m)")
            return
        }
        if await reconcileServerInventory() {
            UserDefaults.standard.set(now, forKey: key)
        }
    }

    @discardableResult
    public func reconcileServerInventory() async -> Bool {
        guard isActive, config.isEnabled(), !isReconcilingInventory,
              !isErasing, !isFullResyncing, !suspendPublishUntilFetch,
              let engine else { return false }
        isReconcilingInventory = true
        defer { isReconcilingInventory = false }
        let generation = engineGeneration
        let account = accountGeneration
        guard await accountIsAvailable(), restorePersistedStateIfNeeded() else { return false }
        var completed = true
        for channel in channels {
            let repaired = await reconcileServerInventory(
                for: channel, engine: engine, generation: generation, account: account
            )
            completed = completed && repaired
        }
        return completed
    }

    private func inventoryContextIsCurrent(
        _ channel: Channel, engine: CKSyncEngine, generation: Int, account: Int, authority: String?
    ) -> Bool {
        let current = !Task.isCancelled && isActive && config.isEnabled()
            && !isErasing && !isFullResyncing && !suspendPublishUntilFetch
            && engine === self.engine && generation == engineGeneration && account == accountGeneration
            && channel.ledgerAuthority == authority && channel.currentAuthority == authority
        if !current {
            PlozzLog.sync.info("CloudSync[\(channel.schema.zoneName)]: inventory interrupted by a sync context change")
        }
        return current
    }

    private func reconcileServerInventory(
        for channel: Channel, engine: CKSyncEngine, generation: Int, account: Int
    ) async -> Bool {
        let authority = channel.currentAuthority
        func isCurrent() -> Bool {
            inventoryContextIsCurrent(channel, engine: engine, generation: generation, account: account, authority: authority)
        }
        guard isCurrent() else { return false }
        let database = container.privateCloudDatabase
        var serverEdits: [SyncRecordID: Int64] = [:]
        var token: CKServerChangeToken?
        do {
            while true {
                let batch = try await database.recordZoneChanges(
                    inZoneWith: channel.schema.zoneID, since: token, desiredKeys: [channel.schema.fieldEditedAt]
                )
                guard isCurrent() else { return false }
                for (id, result) in batch.modificationResultsByID {
                    guard !Self.excludesFromLedger(id.recordName, schema: channel.schema) else { continue }
                    let record = try result.get().record
                    guard channel.schema.matches(record),
                          let edit = channel.schema.int64(record[channel.schema.fieldEditedAt]) else {
                        setDiagnostic("Incomplete record metadata in \(channel.schema.zoneName); keeping local state.")
                        return false
                    }
                    serverEdits[id.recordName] = edit
                }
                for deletion in batch.deletions { serverEdits[deletion.recordID.recordName] = nil }
                token = batch.changeToken
                if !batch.moreComing { break }
            }
        } catch {
            PlozzLog.sync.info("CloudSync[\(channel.schema.zoneName)]: inventory check skipped — \(Self.describe(error))")
            return false
        }

        let serverNames = Set(serverEdits.keys)
        let baseline = channel.ledger
        let requested = baseline.inventoryFetchCandidates(serverEdits: serverEdits)

        PlozzLog.sync.info(
            "CloudSync[\(channel.schema.zoneName)]: inventory — server=\(serverNames.count) local=\(channel.ledger.entries.count) "
                + "missingOrNewer=\(requested.count)"
        )
        let candidates = baseline.inventoryDeletionCandidates(serverNames: serverNames)
            .filter { !Self.excludesFromLedger($0.key, schema: channel.schema) }
        let recovered = await fetchRecords(Array(requested), schema: channel.schema).filter {
            guard let expected = serverEdits[$0.recordName] else { return false }
            return $0.editedAt >= expected
        }
        guard isCurrent() else { return false }
        let verdict = await verifyDeletionCandidates(Array(candidates.keys), schema: channel.schema)
        guard isCurrent() else { return false }
        if !candidates.isEmpty || !recovered.isEmpty {
            guard await publish(channel, engine: engine, bypassBaselineGate: false),
                  isCurrent() else { return false }
        }
        let incoming = channel.ledger.inventoryUpdates(recovered + verdict.stillPresent, since: baseline)
        guard accepts(incoming, for: channel) else { return false }
        let deletedCaptureDigests = channel.captureReceipts(for: Array(verdict.confirmedDeleted))
        var changes = channel.ledger.applyInventoryDeletions(
            confirmedDeleted: verdict.confirmedDeleted, candidates: candidates, now: nowMillis()
        )
        let deletedCount = changes.count
        if !incoming.isEmpty {
            changes.merge(channel.ledger.applyFetched(saved: incoming, deleted: [], now: nowMillis())) { _, new in new }
        }
        guard persist(), isCurrent() else { return false }
        reportRecordCount()
        if !changes.isEmpty {
            await apply(changes, to: channel, deletedCaptureDigests: deletedCaptureDigests)
        }
        guard isCurrent() else { return false }
        let completed = verdict.completed && recovered.count == requested.count
        PlozzLog.sync.info(
            "CloudSync[\(channel.schema.zoneName)]: inventory repaired — recovered \(recovered.count), confirmedDeleted=\(deletedCount), complete=\(completed)"
        )
        if !completed {
            setDiagnostic("Incomplete inventory verification in \(channel.schema.zoneName); unconfirmed local records were kept and the check will retry.")
        }
        return completed
    }

    private func fetchRecords(_ names: [SyncRecordID], schema: CloudSyncSchemaDescriptor) async -> [SyncRemoteRecord] {
        var out: [SyncRemoteRecord] = []
        let database = container.privateCloudDatabase
        for start in stride(from: 0, to: names.count, by: 200) {
            let chunk = Array(names[start..<min(start + 200, names.count)])
            let ids = chunk.map { schema.recordID(forRecordName: $0) }
            do {
                for (_, result) in try await database.records(for: ids) {
                    if case .success(let record) = result,
                       let decoded = SyncRemoteRecord(ckRecord: record, schema: schema) {
                        out.append(decoded)
                        if let maximum = schema.maximumPayloadBytes,
                           out.reduce(0, { $0 + $1.value.count }) > maximum { return out }
                    }
                }
            } catch {
                PlozzLog.sync.info("CloudSync[\(schema.zoneName)]: inventory fetch failed for \(chunk.count) record(s): \(Self.describe(error))")
            }
        }
        return out
    }

    @discardableResult
    func persist(committingFullResync: Bool = false) -> Bool {
        guard restorePersistedStateIfNeeded() else { return false }
        if isFullResyncing, !committingFullResync { return true }
        var authorityChanged = false
        for channel in channels where channel.ledgerAuthority != channel.currentAuthority {
            channel.ledger = SyncLedger()
            channel.ledgerAuthority = channel.currentAuthority
            authorityChanged = true
        }
        if authorityChanged {
            engine = nil
            engineGeneration += 1
            engineState = nil
            didConfirmServerState = false
        }
        for channel in Array(channels.dropFirst()) + [channels[0]] {
            do {
                let wrote = try channel.persistence.writeIfChanged(
                    ledger: channel.ledger,
                    engineRevision: channel.isPrimary ? engineStateRevision : nil,
                    authority: channel.ledgerAuthority
                ) {
                    if channel.usesRecordLedger {
                        try CloudSyncSealedLedger.save(
                            channel.ledger, to: channel.stateFileURL, codec: channel.stateCodec, authority: channel.ledgerAuthority
                        )
                        return
                    }
                    let plaintext = try IOTimingDiagnostics.measure(
                        .cloudLedgerEncode, metrics: { .init(bytes: $0.count) }
                    ) {
                        if channel.isPrimary {
                            return try JSONEncoder().encode(Persisted(
                                ledger: channel.ledger, engineState: engineState, hasAppliedNavigation: hasAppliedNavigation))
                        }
                        return try JSONEncoder().encode(channel.ledger)
                    }
                    let data = plaintext
                    try IOTimingDiagnostics.measure(
                        .cloudLedgerWrite, metrics: { _ in .init(items: channel.ledger.entries.count, bytes: data.count) }
                    ) {
                        try FileManager.default.createDirectory(
                            at: channel.stateFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try data.write(to: channel.stateFileURL, options: .atomic)
                    }
                }
                if !wrote {
                    IOTimingDiagnostics.measure(
                        .cloudLedgerUnchanged, metrics: { _ in .init(items: channel.ledger.entries.count) }
                    ) {}
                }
            } catch {
                engine = nil
                engineGeneration += 1
                hasRestoredLocalState = false
                didConfirmServerState = false
                setDiagnostic("Persistence failed in \(channel.schema.zoneName) (code \((error as NSError).code)); stopping this engine before applying uncommitted data.")
                setStatus(.error, error: "Sync could not save its local state. Saved sources have not been removed. Try syncing again.")
                return false
            }
        }
        if authorityChanged {
            let generation = engineGeneration
            Task.detached { [weak self] in await self?.restartAfterAuthorityChange(generation: generation) }
            return false
        }
        return true
    }

    private func restartAfterAuthorityChange(generation: Int) async {
        guard isActive, config.isEnabled(), engine == nil, engineGeneration == generation else { return }
        await activate()
    }
}

// MARK: - CKSyncEngineDelegate

extension CloudConfigSyncService: CKSyncEngineDelegate {
    public func nextFetchChangesOptions(
        _ context: CKSyncEngine.FetchChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.FetchChangesOptions {
        var options = context.options
        if isPreparingInitialSetup {
            options.scope = .zoneIDs(initialSetupZoneIDs.filter(options.scope.contains))
        }
        if config.installation.firstRunCaseID != nil {
            options.scope = .zoneIDs(channels.map(\.schema.zoneID).filter(options.scope.contains))
        }
        return options
    }

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard isActive, syncEngine === engine else {
            PlozzLog.sync.info("CloudSync: ignoring event from a stale or deactivated engine")
            return
        }
        switch event {
        case .stateUpdate(let e):
            engineState = e.stateSerialization
            persist()
        case .accountChange(let e):
            await handleAccountChange(e)
        case .fetchedRecordZoneChanges(let e):
            let fetchedZones = Set(e.modifications.map { $0.record.recordID.zoneID }
                + e.deletions.map { $0.recordID.zoneID })
            if isPreparingInitialSetup,
               let activity = initialSetupZoneIDs.filter({ fetchedZones.contains($0) })
                .compactMap({ initialSetupActivity(for: $0) }).first {
                await reportInitialSetupActivity(initialSetupFetchProgress.activity ?? activity)
                guard isActive, syncEngine === engine else { return }
            }
            await handleFetchedRecordZoneChanges(e)
        case .sentRecordZoneChanges(let e):
            await handleSentRecordZoneChanges(e, syncEngine: syncEngine)
        case .sentDatabaseChanges(let e):
            for zone in e.savedZones { failures.record(nil, for: .saveZone(zone.zoneID)) }
            for id in e.deletedZoneIDs { failures.removeZone(id) }
            for failure in e.failedZoneSaves {
                failures.record(failure.error, for: .saveZone(failure.zone.zoneID))
                setDiagnostic("zone save failed: \(Self.ckCodeName(failure.error))")
            }
            for (id, error) in e.failedZoneDeletes {
                if error.code == .zoneNotFound || error.code == .unknownItem {
                    failures.removeZone(id)
                    continue
                }
                failures.record(error, for: .deleteZone(id))
                setDiagnostic("zone delete failed: \(Self.ckCodeName(error))")
            }
        case .fetchedDatabaseChanges(let e):
            failures.record(nil, for: .fetchDatabase)
            handleFetchedDatabaseChanges(e)
        case .willFetchChanges, .willSendChanges:
            setStatus(.syncing)
        case .didFetchChanges:
            if explicitFetches == 0, failures.fetchError == nil { await markServerStateConfirmed() }
            setStatus(.idle, syncedNow: true)
        case .didSendChanges:
            setStatus(.idle, syncedNow: true)
        case .didFetchRecordZoneChanges(let e):
            failures.record(e.error, for: .fetchZone(e.zoneID))
            if let error = e.error { setDiagnostic("zone fetch failed: \(Self.ckCodeName(error))") }
            if isPreparingInitialSetup {
                initialSetupFetchProgress.end(e.zoneID)
                await reportInitialSetupActivity(initialSetupFetchProgress.activity ?? .checkingICloud)
            }
        case .willFetchRecordZoneChanges(let e):
            if isPreparingInitialSetup, let activity = initialSetupActivity(for: e.zoneID) {
                initialSetupFetchProgress.begin(e.zoneID, activity: activity)
                await reportInitialSetupActivity(initialSetupFetchProgress.activity ?? activity)
            }
        @unknown default:
            PlozzLog.sync.info("CloudSync: unknown event")
        }
    }

    public func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard isActive, config.isEnabled(), verifiedAccountIdentity != nil, didConfirmServerState,
              !isFullResyncing, !isPreparingInitialSetup, syncEngine === engine else {
            PlozzLog.sync.info("CloudSync: ignoring batch request from a stale or deactivated engine")
            return nil
        }
        guard persist() else { return nil }
        let selections = channels.map { $0.selectiveSync?.selection() }
        for (channel, selected) in zip(channels, selections) {
            guard let selection = selected else { continue }
            channel.ledger.discardPendingEdits(excluding: selection.permitsLiveTVRecord)
            // CKSyncEngine persists its queue separately from the ledger, so a stale
            // delete can survive opting out and rejoining.
            let obsolete = syncEngine.state.pendingRecordZoneChanges.filter { change in
                switch change {
                case .saveRecord(let id) where channel.schema.contains(id):
                    return !selection.permitsLiveTVRecord(id.recordName)
                        || channel.ledger.entries[id.recordName]?.dirty != true
                case .deleteRecord(let id) where channel.schema.contains(id):
                    return !selection.permitsLiveTVRecord(id.recordName)
                        || channel.ledger.entries[id.recordName]?.pendingDelete != true
                default: return false
                }
            }
            syncEngine.state.remove(pendingRecordZoneChanges: obsolete)
        }
        let schemas = channels.map(\.schema)
        let excludedChanges = syncEngine.state.pendingRecordZoneChanges.filter { change in
            switch change {
            case .saveRecord(let id), .deleteRecord(let id):
                return schemas.contains {
                    $0.contains(id) && Self.excludesFromLedger(id.recordName, schema: $0)
                }
            @unknown default: return false
            }
        }
        syncEngine.state.remove(pendingRecordZoneChanges: excludedChanges)
        let scope = context.options.scope
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { change in
            guard scope.contains(change) else { return false }
            switch change {
            case .saveRecord(let recordID), .deleteRecord(let recordID):
                return schemas.contains { $0.contains(recordID) }
            @unknown default:
                return false
            }
        }
        let entriesByZone: [String: (schema: CloudSyncSchemaDescriptor, entries: [SyncRecordID: SyncLedgerEntry])] =
            Dictionary(uniqueKeysWithValues: channels.map { ($0.schema.zoneName, ($0.schema, $0.ledger.entries)) })
        let batch = await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { recordID in
            guard let (schema, entries) = entriesByZone[recordID.zoneID.zoneName] else { return nil }
            let name = recordID.recordName
            guard let entry = entries[name], !entry.pendingDelete else {
                syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
                return nil
            }
            let cached = CloudSyncSystemFields.record(from: entry.systemFields)
            let base = cached.flatMap {
                schema.matches($0) && $0.recordID == recordID ? $0 : nil
            }
                ?? CKRecord(recordType: schema.recordType, recordID: recordID)
            SyncUpload(recordName: name, value: entry.localValue,
                       editedAt: entry.editedAt, systemFields: entry.systemFields)
                .populate(base, schema: schema)
            return base
        }
        guard isActive, config.isEnabled(), !isFullResyncing, syncEngine === engine,
              selections == channels.map({ $0.selectiveSync?.selection() }) else { return nil }
        return batch
    }

    // MARK: Event handlers

    private func handleAccountChange(_ event: CKSyncEngine.Event.AccountChange) async {
        switch event.changeType {
        case .signIn:
            // CloudKit also reports signIn when the engine starts for the same account.
            // Resetting and republishing then can overwrite peer changes.
            PlozzLog.sync.info("CloudSync: accountChange signIn — keeping ledgers, no republish")
        case .switchAccounts:
            // Clear state derived from the previous Apple ID and wait for the new
            // account's first fetch before publishing to avoid copying one household's
            // data into another.
            PlozzLog.sync.info("CloudSync: accountChange switchAccounts — clearing ledgers + remote-derived state, suspending publish")
            do {
                try await resetForAccountChange()
                Task.detached { await self.activate() }
            } catch {
                setDiagnostic("Cloud account switch could not safely reset local sync state")
            }
        case .signOut:
            do { try await resetForAccountChange() }
            catch { setDiagnostic("Cloud sign-out could not safely reset local sync state") }
            setStatus(.signedOut)
        @unknown default:
            break
        }
    }

    private func handleFetchedRecordZoneChanges(_ event: CKSyncEngine.Event.FetchedRecordZoneChanges) async {
        let knownZoneNames = Set(channels.map { $0.schema.zoneName })
        for channel in channels {
            var incoming: [SyncRemoteRecord] = []
            var directHints: SyncLocalChanges = [:]
            for mod in event.modifications where mod.record.recordID.zoneID.zoneName == channel.schema.zoneName {
                guard !channel.schema.isRetiredProfileSetting(mod.record.recordID.recordName) else { continue }
                if Self.isDirectTrackerRecord(mod.record.recordID.recordName, schema: channel.schema) {
                    // Keep only hints here. The direct owner reads the record
                    // so credentials never enter the last-writer-wins ledger.
                    directHints[mod.record.recordID.recordName] = Data()
                    continue
                }
                if let rec = SyncRemoteRecord(ckRecord: mod.record, schema: channel.schema) {
                    incoming.append(rec)
                } else {
                    PlozzLog.sync.error("CloudSync: fetch ignored foreign/malformed record \(mod.record.recordID.recordName) type=\(mod.record.recordType) zone=\(mod.record.recordID.zoneID.zoneName)")
                }
            }
            var deletedNames: [SyncRecordID] = []
            for del in event.deletions where del.recordID.zoneID.zoneName == channel.schema.zoneName {
                failures.resolveRecord(del.recordID)
                guard !channel.schema.isRetiredProfileSetting(del.recordID.recordName) else { continue }
                if Self.isDirectTrackerRecord(del.recordID.recordName, schema: channel.schema) {
                    directHints.updateValue(nil, forKey: del.recordID.recordName)
                    continue
                }
                deletedNames.append(del.recordID.recordName)
            }

            if !directHints.isEmpty {
                let applyRecords = channel.applyRecords
                let hints = directHints
                await outsideDelegateContext { await applyRecords(hints) }
            }
            guard !incoming.isEmpty || !deletedNames.isEmpty else { continue }
            guard accepts(incoming, for: channel) else { return }
            if let selection = channel.selectiveSync?.selection() {
                let history = (incoming.map(\.recordName) + deletedNames).compactMap(LiveTVPortableRecordKey.parse)
                    .filter(\.isSchedule).map(\.profileID)
                DeviceSyncCategory.channelSchedules.noteSharedSchedules(for: Set(history))
                channel.ledger.discardPendingEdits(excluding: selection.permitsLiveTVRecord)
            }
            let deletedCaptureDigests = channel.captureReceipts(for: deletedNames)
            let changes = channel.ledger.applyFetched(saved: incoming, deleted: deletedNames, now: nowMillis())
            guard persist() else { return }
            reportRecordCount()
            if isFullResyncing {
                for (key, value) in changes {
                    fullResyncChanges[channel.schema.zoneName, default: [:]].updateValue(value, forKey: key)
                }
                fullResyncReceipts[channel.schema.zoneName, default: [:]].merge(
                    deletedCaptureDigests, uniquingKeysWith: { _, latest in latest })
            } else if !changes.isEmpty {
                await apply(changes, to: channel, deletedCaptureDigests: deletedCaptureDigests)
                PlozzLog.sync.info("CloudSync[\(channel.schema.zoneName)]: applied \(changes.count) change(s) from \(incoming.count) fetched, \(deletedNames.count) deleted")
            }
        }
        for mod in event.modifications where !knownZoneNames.contains(mod.record.recordID.zoneID.zoneName) {
            PlozzLog.sync.error("CloudSync: fetch ignored record from unknown zone \(mod.record.recordID.zoneID.zoneName)")
        }
        for del in event.deletions where !knownZoneNames.contains(del.recordID.zoneID.zoneName) {
            PlozzLog.sync.error("CloudSync: fetch ignored deletion from unknown zone \(del.recordID.zoneID.zoneName)")
        }
    }

    private func handleSentRecordZoneChanges(
        _ event: CKSyncEngine.Event.SentRecordZoneChanges, syncEngine: CKSyncEngine
    ) async {
        for channel in channels {
            let schema = channel.schema
            let selection = channel.selectiveSync?.selection()
            if let selection {
                let confirmed = event.savedRecords.map(\.recordID) + event.deletedRecordIDs
                let profiles = Set(confirmed.filter(schema.contains).compactMap { id -> String? in
                    guard let key = LiveTVPortableRecordKey.parse(id.recordName), key.isSchedule else { return nil }
                    return key.profileID
                })
                if !profiles.isEmpty {
                    channel.joinBaseline?.invalidate()
                    DeviceSyncCategory.channelSchedules.noteSharedSchedules(for: profiles)
                    channel.ledger.discardPendingEdits(excluding: selection.permitsLiveTVRecord)
                }
            }
            for saved in event.savedRecords where schema.matches(saved) {
                guard !Self.excludesFromLedger(saved.recordID.recordName, schema: schema) else { continue }
                guard let record = SyncRemoteRecord(ckRecord: saved, schema: schema) else {
                    setDiagnostic("Save acknowledgement contained an invalid payload in \(schema.zoneName); keeping the pending local value.")
                    continue
                }
                if let selection, !selection.permitsLiveTVRecord(record.recordName) {
                    channel.ledger.adoptVerifiedBaseline(saved: [record], deleted: [], now: nowMillis())
                    failures.record(nil, for: .saveRecord(saved.recordID))
                    continue
                }
                channel.ledger.applySendSuccess(recordName: record.recordName, savedValue: record.value,
                                        savedEditedAt: record.editedAt, systemFields: record.systemFields)
                failures.record(nil, for: .saveRecord(saved.recordID))
            }
            for id in event.deletedRecordIDs where schema.contains(id) {
                guard !Self.excludesFromLedger(id.recordName, schema: schema) else { continue }
                if let selection, !selection.permitsLiveTVRecord(id.recordName) {
                    _ = channel.ledger.applyFetched(saved: [], deleted: [id.recordName], now: nowMillis())
                } else {
                    channel.ledger.applyDeleteSuccess(id.recordName)
                }
                failures.resolveRecord(id)
            }

            var applied: SyncLocalChanges = [:]
            var retry: [CKSyncEngine.PendingRecordZoneChange] = []
            var zoneRetry: [CKSyncEngine.PendingDatabaseChange] = []

            for failure in event.failedRecordSaves {
                let record = failure.record
                guard schema.matches(record) else { continue }
                let name = record.recordID.recordName
                guard !Self.excludesFromLedger(name, schema: schema) else { continue }
                failures.record(failure.error, for: .saveRecord(record.recordID))
                switch failure.error.code {
                case .serverRecordChanged:
                    guard let serverRecord = failure.error.serverRecord,
                          let rec = SyncRemoteRecord(ckRecord: serverRecord, schema: schema) else {
                        channel.ledger.clearServerRecord(name)
                        retry.append(.saveRecord(record.recordID))
                        setDiagnostic("serverRecordChanged without a decodable serverRecord for \(name) — retrying")
                        continue
                    }
                    guard accepts([rec], for: channel) else { return }
                    if let (rn, val) = channel.ledger.applySendConflict(rec, now: nowMillis()) {
                        applied.updateValue(val, forKey: rn)   // server won → apply its value
                        failures.record(nil, for: .saveRecord(record.recordID))
                    } else {
                        retry.append(.saveRecord(record.recordID))  // we won → retry with fresh tag
                    }
                case .zoneNotFound:
                    zoneRetry.append(.saveZone(CKRecordZone(zoneID: record.recordID.zoneID)))
                    channel.ledger.clearServerRecord(name)
                    retry.append(.saveRecord(record.recordID))
                case .unknownItem:
                    channel.ledger.clearServerRecord(name)
                    retry.append(.saveRecord(record.recordID))
                case .networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable,
                     .notAuthenticated, .operationCancelled:
                    PlozzLog.sync.info("CloudSync: retryable save error for \(name): \(Self.ckCodeName(failure.error))")
                default:
                    setDiagnostic("save failed for \(name): \(Self.ckCodeName(failure.error))")
                }
            }

            for (id, error) in event.failedRecordDeletes where schema.contains(id) {
                guard !schema.isRetiredProfileSetting(id.recordName) else { continue }
                if error.code == .unknownItem {
                    channel.ledger.applyDeleteSuccess(id.recordName)
                    failures.resolveRecord(id)
                } else {
                    failures.record(error, for: .deleteRecord(id))
                    setDiagnostic("record delete failed: \(Self.ckCodeName(error))")
                    retry.append(.deleteRecord(id))
                }
            }

            guard persist() else { return }
            if !zoneRetry.isEmpty { syncEngine.state.add(pendingDatabaseChanges: zoneRetry) }
            if !retry.isEmpty { syncEngine.state.add(pendingRecordZoneChanges: retry) }
            reportRecordCount()
            if !applied.isEmpty {
                await apply(applied, to: channel)
            }
        }
    }

    private func handleFetchedDatabaseChanges(_ event: CKSyncEngine.Event.FetchedDatabaseChanges) {
        let knownZoneNames = Set(channels.map { $0.schema.zoneName })
        var didClear = false
        for deletion in event.deletions {
            guard let channel = channels.first(where: { $0.schema.zoneName == deletion.zoneID.zoneName }) else {
                if !knownZoneNames.contains(deletion.zoneID.zoneName) {
                    PlozzLog.sync.info("CloudSync: ignoring zone deletion for unknown zone \(deletion.zoneID.zoneName)")
                }
                continue
            }
            failures.removeZone(deletion.zoneID)
            channel.ledger = SyncLedger()
            didClear = true
        }
        if didClear { persist() }
    }
}
