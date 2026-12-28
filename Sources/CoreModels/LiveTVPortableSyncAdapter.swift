import CryptoKit
import Foundation

/// Immutable schedule inputs with bounded, file-backed encoded cloud records.
/// Prepare this away from the main actor; capture only commits the result.
public struct LiveTVPortableLibraryExport: Sendable {
    public let state: LibraryChannelPortableState
    fileprivate let snapshotRecords: [String: SnapshotRecord]
    private let recordStorage: LiveTVPortableRecordStorage

    fileprivate struct SnapshotRecord: Sendable {
        let bytes: Data
        let snapshotID: UUID
        let packsForJournal: Bool
    }

    public init(definitions: [LibraryChannelDefinition], snapshots: [LibraryChannelSnapshot]) throws {
        state = try LibraryChannelPortableState(definitions: definitions, snapshots: snapshots)
        let storage = LiveTVPortableRecordStorage()
        var records: [String: SnapshotRecord] = [:]
        var byteCount = 0
        for snapshot in snapshots {
            try Task.checkCancellation()
            guard let profileID = definitions.first?.profileID else {
                throw LibraryChannelError.invalidSnapshot
            }
            for part in try LiveTVPortableSnapshots.partition(snapshot) {
                let record = LiveTVPortableRecord(snapshot: part)
                try record.validate(key: .init(profileID: profileID, kind: .snapshot, entityID: part.entityID))
                let bytes = try autoreleasepool { try record.encoded() }
                byteCount += bytes.count
                guard byteCount <= LiveTVPortableRecordStorage.maximumStoredBytes else {
                    LiveTVSyncLimitDiagnostic.record(.libraryExportBytes, observed: byteCount,
                                                    maximum: LiveTVPortableRecordStorage.maximumStoredBytes)
                    throw LiveTVPortableStateError.tooLarge
                }
                records[part.entityID] = SnapshotRecord(
                    bytes: try autoreleasepool { try storage.store(bytes) }, snapshotID: snapshot.id,
                    packsForJournal: try LiveTVJournalPayload.pack(bytes) != nil
                )
            }
        }
        snapshotRecords = records
        recordStorage = storage
    }

    /// Run off the main actor at startup, including when portable sync is disabled.
    public static func reclaimObsoleteTemporaryStorage() {
        _ = LiveTVPortableRecordStorage.reclaimLegacyFilesOnce
    }

    var residentRecordBytes: Int { recordStorage.residentBytes }
    var encodedRecordBytes: Int { recordStorage.storedBytes }

    /// Revalidate changed definitions without re-encoding the same immutable inputs.
    public func replacingDefinitions(_ definitions: [LibraryChannelDefinition]) throws -> Self {
        try Task.checkCancellation()
        guard definitions.first?.profileID == state.definitions.first?.profileID else {
            throw LiveTVPortableStateError.wrongProfile
        }
        return Self(
            state: try LibraryChannelPortableState(definitions: definitions, snapshots: state.snapshots),
            snapshotRecords: snapshotRecords, recordStorage: recordStorage
        )
    }

    private init(
        state: LibraryChannelPortableState, snapshotRecords: [String: SnapshotRecord],
        recordStorage: LiveTVPortableRecordStorage
    ) {
        self.state = state
        self.snapshotRecords = snapshotRecords
        self.recordStorage = recordStorage
    }
}

public struct LiveTVPortableImport: Sendable {
    /// Identifies the journal that produced this report, including across
    /// resolvingLibrarySnapshots(). It is not a runtime authority/consent token.
    public fileprivate(set) var journalRevision: LiveTVPortableSyncAdapter.JournalRevision?
    public var appliedCount = 0
    public var rejectedCount = 0
    public var pendingPlaylists: [String: LiveTVPortableSource] = [:]
    public var localFileSources: [String: LiveTVPortableSource] = [:]
    public var libraryDefinitions: [LibraryChannelDefinition] = []
    public var deletedLibraryIDs: Set<UUID> = []
    public var disabledLibraryIDs: Set<UUID> = []
    public var libraryReviewIDs: Set<UUID> = []
    public var snapshots: [LibraryChannelSnapshot] = []
    public var incompleteSnapshotIDs: Set<UUID> = []
    public var guideMappings: [String: LiveTVPortableGuideMapping?] = [:]
    public var identityHints: [String: LiveTVPortableChannelIdentityHint?] = [:]
    fileprivate var snapshotParts: [UUID: [(LiveTVPortableRecordKey, Data)]]?
    fileprivate var pendingDefinitions: [LibraryChannelDefinition] = []

    public init() {}

    /// Reconstructs immutable inputs without reading or changing local stores.
    public func resolvingLibrarySnapshots() -> Self {
        guard let snapshotParts else { return self }
        var result = self
        var complete: [UUID: LibraryChannelSnapshot] = [:]
        let requiredSnapshots = Set(pendingDefinitions.flatMap(\.revisions).map(\.snapshotID))
        for (id, pieces) in snapshotParts where requiredSnapshots.contains(id) {
            do {
                let decoded = try pieces.map { key, bytes in
                    guard let part = try LiveTVPortableRecord.decode(bytes, key: key).snapshot else {
                        throw LiveTVPortableStateError.invalidRecord
                    }
                    return part
                }
                complete[id] = try LiveTVPortableSnapshots.assemble(decoded)
            }
            catch { result.incompleteSnapshotIDs.insert(id) }
        }
        for definition in pendingDefinitions {
            let required = Set(definition.revisions.map(\.snapshotID))
            let missing = required.subtracting(complete.keys)
            result.incompleteSnapshotIDs.formUnion(missing)
            if missing.isEmpty { result.libraryDefinitions.append(definition) }
        }
        result.snapshots = complete.values.sorted { $0.id.uuidString < $1.id.uuidString }
        result.snapshotParts = nil
        result.pendingDefinitions = []
        return result
    }
}

/// Adapter for the existing SyncLedger/CloudConfigSyncService contract. The
/// source and preferences stores stay authoritative; this journal retains
/// tombstones and unavailable peer descriptors, not playback or guide caches.
public final class LiveTVPortableSyncAdapter: @unchecked Sendable {
    public struct CaptureInputs: Equatable, Sendable {
        fileprivate let configuration: LiveTVSourcesConfiguration
        fileprivate let preferences: LiveTVPreferences
        fileprivate let suppression: [String: Bool]
        fileprivate let files: [String: LiveTVSyncFileRevision]
        fileprivate let coordinatorID: UUID
        fileprivate let journalRevision: UUID
    }

    public struct JournalRevision: Equatable, Sendable {
        fileprivate let coordinatorID: UUID
        fileprivate let accountEpoch: String
        fileprivate let revision: UUID
    }

    public enum PreparationError: Error, Equatable, Sendable {
        case preparationRequired
        case preparationSuperseded
        case journalChanged
        case accountChanged
    }

    struct StoredRecord: Codable, Sendable {
        var name: String
        var value: Data
        let appliedConsentRevision: String?
        let pendingRemoteFingerprint: String?
        let localCaptureDigest: Data?
        let serverAccountID: String?

        // v2: version byte, one JSON receipt line, then the exact cloud bytes.
        // The v1 JSON wrapper encoded those bytes a second time as Base64.
        private static let version: UInt8 = 2
        private static let packedVersion: UInt8 = 3

        static func isPacked(_ data: Data) -> Bool { data.first == packedVersion }
        static func isLegacy(_ data: Data) -> Bool { data.first != version && !isPacked(data) }

        static func decode(_ data: Data) throws -> Self {
            let decoder = JSONDecoder()
            if isLegacy(data) { return try decoder.decode(Self.self, from: data) }
            let body = data.dropFirst()
            guard let newline = body.firstIndex(of: 0x0A) else { throw LiveTVPortableStateError.invalidRecord }
            var record = try decoder.decode(Self.self, from: body[..<newline])
            guard record.value.isEmpty else { throw LiveTVPortableStateError.invalidRecord }
            let payload = body[body.index(after: newline)...]
            record.value = isPacked(data) ? try LiveTVJournalPayload.unpack(payload) : Data(payload)
            return record
        }

        func readCharge(_ data: Data) throws -> Int {
            guard Self.isPacked(data) else { return data.count }
            guard let newline = data.firstIndex(of: 0x0A) else { throw LiveTVPortableStateError.invalidRecord }
            return data.distance(from: data.startIndex, to: newline) + 1 + LiveTVJournalPayload.packedBudget(value.count)
        }

        private func header() throws -> Data {
            var receipt = self
            receipt.value = Data()
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            return try encoder.encode(receipt)
        }

        func encoded(packed: Bool = false) throws -> Data {
            let header = try header()
            let payload: Data
            if packed {
                guard let compressed = try LiveTVJournalPayload.pack(value) else { throw CocoaError(.fileWriteUnknown) }
                payload = compressed
            } else { payload = value }
            var data = Data(capacity: header.count + payload.count + 2)
            data.append(packed ? Self.packedVersion : Self.version)
            data.append(header)
            data.append(0x0A)
            data.append(payload)
            return data
        }

        func writeCharge(packed: Bool) throws -> Int {
            try header().count + (packed ? LiveTVJournalPayload.packedBudget(value.count) : value.count) + 2
        }
    }

    private enum JournalWrite: Sendable {
        case remove
        case bytes(Data)
        case record(StoredRecord, packed: Bool, size: Int, oldSize: Int, oldCharge: Int)

        enum Order: CaseIterable { case releasesBudget, shrinksLegacyFile, growsFile }

        var writeOrder: Order {
            if case .remove = self { return .releasesBudget }
            guard case let .record(_, _, size, oldSize, oldCharge) = self else { return .growsFile }
            // A legacy file can shrink on disk while its compacted payload grows.
            if size <= oldCharge { return .releasesBudget }
            return size < oldSize ? .shrinksLegacyFile : .growsFile
        }

        func encoded() throws -> Data {
            switch self {
            case .remove: throw LiveTVPortableStateError.invalidRecord
            case .bytes(let bytes): return bytes
            case .record(let record, let packed, _, _, _): return try record.encoded(packed: packed)
            }
        }
    }

    private struct ObservedLocal: Codable, Equatable, Sendable {
        var sourceIDs: Set<String> = []
        var serverEnrollmentSuppressions: [String: Bool]?
        var libraryIDs: Set<String> = []
        var favoriteOrder: [String] = []
        var pendingMappingIDs: Set<String> = []
        var pendingLibraryIDs: Set<String> = []
        var pendingIdentityIDs: Set<String> = []
        var clearedIdentityHintFingerprints: [String: String]?
        var libraryReviewIDs: Set<String>?
        var snapshotRetirementCandidates: Set<UUID>?
        var localOnlyLibraryIDs: Set<UUID>?
        var hydratedConsentRevision: String?
    }

    private struct Journal: Sendable {
        var records: [String: Data] = [:]
        var stored: [String: StoredRecord] = [:]
        var storedCharges: [String: Int] = [:]
        var legacySizes: [String: (compact: Int, charge: Int)] = [:]
        var decoded: [String: ValidatedRecord] = [:]
        var storage: LiveTVPortableRecordStorage?
        var directoryExists = false
    }

    private struct ValidatedRecord: Sendable {
        var bytes: Data
        let packsForJournal: Bool
        // Snapshot bodies stay in encoded backing; nil without an ID is a rejection.
        let value: LiveTVPortableRecord?
        let snapshotID: UUID?
        var isValid: Bool { value != nil || snapshotID != nil }
        private let rejectedByteCount: Int?
        private let rejectedFingerprint: String?

        init(bytes: Data, value: LiveTVPortableRecord?) throws {
            packsForJournal = value != nil ? try LiveTVJournalPayload.pack(bytes) != nil : false
            snapshotID = value?.snapshot?.snapshotID
            self.value = snapshotID == nil ? value : nil
            if value == nil {
                self.bytes = Data()
                rejectedByteCount = bytes.count
                rejectedFingerprint = LiveTVPortableSyncAdapter.digest(bytes)
            } else {
                self.bytes = bytes
                rejectedByteCount = nil
                rejectedFingerprint = nil
            }
        }

        init(snapshotBytes: Data, snapshotID: UUID, packsForJournal: Bool) {
            bytes = snapshotBytes
            self.packsForJournal = packsForJournal
            value = nil
            self.snapshotID = snapshotID
            rejectedByteCount = nil
            rejectedFingerprint = nil
        }

        func storing(in storage: LiveTVPortableRecordStorage) throws -> Self {
            guard isValid else { return self }
            var copy = self
            copy.bytes = try storage.store(bytes)
            return copy
        }

        func matches(_ candidate: Data) -> Bool {
            if isValid { return bytes == candidate }
            return rejectedByteCount == candidate.count
                && rejectedFingerprint == LiveTVPortableSyncAdapter.digest(candidate)
        }

        func hasSamePayload(as other: Self) -> Bool {
            if isValid, other.isValid { return bytes == other.bytes }
            return !isValid && !other.isValid
                && rejectedByteCount == other.rejectedByteCount
                && rejectedFingerprint == other.rejectedFingerprint
        }
    }

    private struct PreparedJournal: Sendable {
        var revision: UUID
        var journal: Journal?
        var observed: ObservedLocal?
        var incoming: [String: ValidatedRecord] = [:]
        var retainedIncoming: [String: ValidatedRecord] = [:]
        var incomingBytes = 0
        var local: [String: ValidatedRecord] = [:]
        var localBytes = 0
        var snapshotComparisons: [String: PreparedSnapshotComparison] = [:]
        var storage: LiveTVPortableRecordStorage?
    }

    private struct PreparedSnapshotComparison: Sendable {
        struct Original: Sendable {
            let bytes: Data
            let isEquivalent: Bool
        }

        let key: LiveTVPortableRecordKey
        let recordName: String
        let candidateBytes: Data
        let originals: [Original]

        func equivalence(to bytes: Data) -> Bool? {
            if bytes == candidateBytes { return true }
            return originals.first { $0.bytes == bytes }?.isEquivalent
        }
    }

    /// Only adapters for the same physical journal serialize mutations. The
    /// revision lock is never held during filesystem access or JSON validation.
    private final class JournalCoordinator: @unchecked Sendable {
        let identity = UUID()
        let operationLock = NSRecursiveLock()
        private let revisionLock = NSLock()
        private var revision = UUID()
        private var writing = false

        func snapshot() -> (revision: UUID, writing: Bool) {
            revisionLock.lock()
            defer { revisionLock.unlock() }
            return (revision, writing)
        }

        func beginWrite() -> UUID {
            revisionLock.lock()
            defer { revisionLock.unlock() }
            revision = UUID()
            writing = true
            return revision
        }

        func endWrite() {
            revisionLock.lock()
            writing = false
            revisionLock.unlock()
        }

        func reserveCommit() -> UUID {
            revisionLock.lock()
            defer { revisionLock.unlock() }
            writing = true
            return revision
        }
    }

    private final class CoordinatorRegistry: @unchecked Sendable {
        private struct Entry {
            weak var coordinator: JournalCoordinator?
        }
        private let lock = NSLock()
        private var entries: [String: Entry] = [:]

        func coordinator(for directory: URL) -> JournalCoordinator {
            let path = directory.standardizedFileURL.resolvingSymlinksInPath().path
            lock.lock()
            defer { lock.unlock() }
            if let existing = entries[path]?.coordinator { return existing }
            entries = entries.filter { $0.value.coordinator != nil }
            let coordinator = JournalCoordinator()
            entries[path] = Entry(coordinator: coordinator)
            return coordinator
        }
    }

    private let profileID: String
    private let directory: URL
    private let defaults: UserDefaults
    private let accountEpoch: String
    private let preferences: LiveTVPreferencesStore
    private let namespace: String?
    private let requiresPreparedJournal: Bool
    private let includesPlaylistSources: Bool
    private let coordinator: JournalCoordinator
    private var preparedJournal: PreparedJournal?
    private var preparationID = UUID()
    private var stagedWrites: [URL: JournalWrite]?
    private var stagedDirectoryCreation = false
    #if DEBUG
    private(set) var mainThreadSnapshotBodyDecodes = 0
    #endif
    private let writeFile: @Sendable (Data, URL) throws -> Void
    private static let coordinators = CoordinatorRegistry()
    private static let maximumRecords = 50_000
    private static let maximumJournalBytes = LiveTVJournalPayload.journalLimit
    private static let maximumInputBytes = LiveTVPortableRecordStorage.maximumStoredBytes

    public convenience init(
        directory: URL, profileID: String, defaults: UserDefaults = .standard,
        requiresPreparedJournal: Bool = false, includesPlaylistSources: Bool = true
    ) {
        self.init(
            directory: directory, profileID: profileID, defaults: defaults,
            namespace: profileID == ProfileStore.defaultProfileID ? nil : profileID,
            requiresPreparedJournal: requiresPreparedJournal, includesPlaylistSources: includesPlaylistSources
        )
    }

    /// Production callers can require preparation so a stale/missing cache fails
    /// before mutation instead of performing a synchronous disk read or decode.
    /// The bounded, read-only pendingPlaylistDescriptor Save guard is an exception.
    public init(
        directory: URL, profileID: String, defaults: UserDefaults = .standard, namespace: String?,
        requiresPreparedJournal: Bool = false, includesPlaylistSources: Bool = true,
        writeFile: @escaping @Sendable (Data, URL) throws -> Void = {
            try $0.write(to: $1, options: .atomic)
        }
    ) {
        self.profileID = profileID
        self.defaults = defaults
        self.namespace = namespace
        self.requiresPreparedJournal = requiresPreparedJournal
        self.includesPlaylistSources = includesPlaylistSources
        self.writeFile = writeFile
        let epoch = LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
        accountEpoch = epoch
        let journalDirectory = directory
            .appendingPathComponent(epoch, isDirectory: true)
            .appendingPathComponent(Self.digest(profileID), isDirectory: true)
        self.directory = journalDirectory
        coordinator = Self.coordinators.coordinator(for: journalDirectory)
        preferences = LiveTVPreferencesStore(
            defaults: defaults, namespace: namespace
        )
    }

    /// Keep authority checks and local-store mutations synchronous on the main
    /// actor, then await durable journal I/O without holding a lock on that actor.
    /// No result or acknowledgement escapes before its journal is committed.
    @MainActor
    public func committingJournal<Value: Sendable>(
        _ operation: @MainActor () throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let (value, writes, createDirectory, revision) = try stageJournal(operation)
        guard let revision else { return value }
        let directory = directory
        let writeFile = writeFile
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            if createDirectory {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            }
            // Observation receipts must never become durable before their records.
            // Shrink before growing so interruption never strands a journal above quota.
            for order in JournalWrite.Order.allCases {
                for (url, write) in writes where url.lastPathComponent != "observed-local.json"
                    && write.writeOrder == order {
                    try Task.checkCancellation()
                    if case .remove = write {
                        try FileManager.default.removeItem(at: url)
                    } else {
                        try autoreleasepool { try writeFile(write.encoded(), url) }
                    }
                }
            }
            if let write = writes[directory.appendingPathComponent("observed-local.json")] {
                try Task.checkCancellation()
                try writeFile(write.encoded(), directory.appendingPathComponent("observed-local.json"))
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
        } catch {
            finishJournalCommit(revision: revision, succeeded: false)
            throw error
        }
        finishJournalCommit(revision: revision, succeeded: true)
        try Task.checkCancellation()
        guard accountEpoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else {
            throw PreparationError.accountChanged
        }
        return value
    }

    @MainActor
    private func stageJournal<Value>(
        _ operation: @MainActor () throws -> Value
    ) throws -> (Value, [URL: JournalWrite], Bool, UUID?) {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        guard stagedWrites == nil, !coordinator.snapshot().writing else {
            throw PreparationError.journalChanged
        }
        stagedWrites = [:]
        stagedDirectoryCreation = false
        defer {
            stagedWrites = nil
            stagedDirectoryCreation = false
        }
        do {
            let value = try operation()
            let writes = stagedWrites ?? [:]
            let revision = writes.isEmpty && !stagedDirectoryCreation ? nil : coordinator.reserveCommit()
            return (value, writes, stagedDirectoryCreation, revision)
        } catch {
            invalidateAfterFailedOperation()
            throw error
        }
    }

    private func finishJournalCommit(revision: UUID, succeeded: Bool) {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        coordinator.endWrite()
        if !succeeded || coordinator.snapshot().revision != revision {
            invalidateAfterFailedOperation()
        }
    }

    private func writeJournalFile(_ data: Data, to url: URL) throws {
        if stagedWrites != nil { stagedWrites?[url] = .bytes(data) }
        else { try writeFile(data, url) }
    }

    /// Reads and fully validates the journal, observation, and incoming/fallback
    /// variants on a detached worker. Invalid incoming values remain rejections
    /// for apply; invalid persisted data fails preparation. No local authority or
    /// consent is captured: callers must recheck their runtime authority after
    /// awaiting, and capture/apply still check live consent.
    ///
    /// Supply every non-nil variant the next operation may consume. Adapter-owned
    /// writes invalidate other instances; external journal edits require discarding
    /// every reader. Empty warmups preserve earlier variants. New inputs take
    /// priority over older extras when the bounded cache is full (at most two
    /// extra variants per key, in addition to the journal value). The journal
    /// retains its 128 MiB storage limit. Encoded preparation spills to owned
    /// mapped files beyond its working-memory budget. Snapshot bodies are decoded
    /// one record at a time here and only reconstructed by the import worker.
    /// Rejections retain only fingerprints.
    /// A concurrent write retries the snapshot, bounded to three attempts.
    /// Pass the capture's library export to compare snapshot candidates with all
    /// validated journal/fallback variants off-main, preserving original wire bytes.
    /// Prepared-only capture requires these exact candidate/record byte bindings.
    public func prepareForOperation(
        records: [SyncRecordID: Data?] = [:], preparedLibrary: LiveTVPortableLibraryExport? = nil
    ) async throws {
        try Task.checkCancellation()
        let request = beginPreparation()
        let worker = Task.detached(priority: .userInitiated) { [self] in
            try prepareJournal(records: records, preparedLibrary: preparedLibrary, request: request)
        }
        do {
            try await withTaskCancellationHandler {
                try await worker.value
                try Task.checkCancellation()
            } onCancel: {
                worker.cancel()
            }
        } catch {
            cancelPreparation(request: request)
            throw error
        }
    }

    /// Invalidates an in-flight preparation too. Large parsed snapshots are
    /// released on a utility worker, not on the caller's actor.
    public func discardPreparedJournal() {
        coordinator.operationLock.lock()
        preparationID = UUID()
        discardPreparedJournalLocked()
        coordinator.operationLock.unlock()
    }

    var residentPreparedRecordBytes: Int {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        return (preparedJournal?.storage?.residentBytes ?? 0)
            + (preparedJournal?.journal?.storage?.residentBytes ?? 0)
    }

    /// Returns only an already prepared revision; never performs disk I/O.
    public func preparedJournalRevision() throws -> JournalRevision {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        try ensureCurrentPreparation()
        guard let preparedJournal, preparedJournal.journal != nil, preparedJournal.observed != nil else {
            throw PreparationError.preparationRequired
        }
        return JournalRevision(
            coordinatorID: coordinator.identity, accountEpoch: accountEpoch, revision: preparedJournal.revision
        )
    }

    /// A lightweight advisory check. Still recheck runtime authority after an
    /// await; use conditional acknowledgements rather than check-then-write.
    public func isCurrentJournalRevision(_ token: JournalRevision) -> Bool {
        guard token.coordinatorID == coordinator.identity, token.accountEpoch == accountEpoch,
              accountEpoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else { return false }
        let fence = coordinator.snapshot()
        return !fence.writing && fence.revision == token.revision
    }

    public var isEnabled: Bool {
        accountEpoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults)
            && SyncSetupFeatureFlag(defaults: defaults).allowsAutomaticSync
            && LiveTVPortableSyncPreferenceStore(defaults: defaults, profileID: profileID, namespace: namespace).isEnabled
    }

    public func validateCaptureInputs(_ inputs: CaptureInputs) throws {
        let current = coordinator.snapshot()
        guard !current.writing, coordinator.identity == inputs.coordinatorID,
              current.revision == inputs.journalRevision else { throw PreparationError.journalChanged }
    }

    @MainActor
    public func captureInputs(sourceStore: any LiveTVSourcesStoring) async throws -> CaptureInputs {
        let before = coordinator.snapshot()
        guard !before.writing else { throw PreparationError.journalChanged }
        let configuration = try sourceConfiguration(sourceStore)
        let saved = try preferences.load()
        let preferences = LiveTVPreferences(
            favoriteIDs: saved.favoriteIDs, hiddenChannels: saved.hiddenChannels,
            favoriteOrder: saved.favoriteOrder, favoriteChannels: saved.favoriteChannels,
            channelOverrides: saved.channelOverrides, organization: saved.organization
        )
        let suppression = try suppression.records()
        let directory = directory
        let files = try await Task.detached(priority: .utility) {
            try Task.checkCancellation()
            guard let directoryRevision = try LiveTVSyncFileRevision.read(directory) else {
                return [String: LiveTVSyncFileRevision]()
            }
            var revisions = [".": directoryRevision]
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            ).filter { $0.pathExtension == "record" || $0.lastPathComponent == "observed-local.json" }
            guard urls.count <= Self.maximumRecords + 1 else {
                LiveTVSyncLimitDiagnostic.record(.journalFiles, observed: urls.count, maximum: Self.maximumRecords + 1)
                throw LiveTVPortableStateError.tooLarge
            }
            for url in urls {
                try Task.checkCancellation()
                guard let revision = try LiveTVSyncFileRevision.read(url) else {
                    throw PreparationError.journalChanged
                }
                revisions[url.lastPathComponent] = revision
            }
            guard try LiveTVSyncFileRevision.read(directory) == directoryRevision else {
                throw PreparationError.journalChanged
            }
            return revisions
        }.value
        try Task.checkCancellation()
        let after = coordinator.snapshot()
        guard !after.writing, after.revision == before.revision else { throw PreparationError.journalChanged }
        return CaptureInputs(
            configuration: configuration, preferences: preferences, suppression: suppression, files: files,
            coordinatorID: coordinator.identity, journalRevision: after.revision
        )
    }

    /// The fallback is returned unchanged while consent is off, storage fails, or
    /// the caller cannot hydrate a store. Disabling sync is NOT a remote deletion.
    public func capture(
        sourceStore: any LiveTVSourcesStoring,
        libraryDefinitions: [LibraryChannelDefinition]? = nil,
        snapshots: [LibraryChannelSnapshot] = [],
        preparedLibrary: LiveTVPortableLibraryExport? = nil,
        guideMappings: [String: LiveTVPortableGuideMapping]? = nil,
        unresolvedGuideMappingIDs: Set<String> = [],
        identityHints: [String: LiveTVPortableChannelIdentityHint]? = nil,
        fallback: [SyncRecordID: Data]
    ) throws -> [SyncRecordID: Data] {
        let baseline = scoped(fallback)
        guard isEnabled else { return baseline }
        let libraryExport: LiveTVPortableLibraryExport?
        if let preparedLibrary {
            guard libraryDefinitions == preparedLibrary.state.definitions,
                  snapshots == preparedLibrary.state.snapshots else {
                throw LibraryChannelError.invalidSnapshot
            }
            libraryExport = preparedLibrary
        } else if let libraryDefinitions {
            libraryExport = try LiveTVPortableLibraryExport(definitions: libraryDefinitions, snapshots: snapshots)
        } else if !snapshots.isEmpty {
            throw LibraryChannelError.snapshotUnavailable
        } else {
            libraryExport = nil
        }
        let shareableMappings = guideMappings?.filter { $0.value.isSafe }
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        guard isEnabled else { return baseline }
        let journal = try readJournal()
        _ = try readObserved()
        try requirePreparedInputs(baseline.mapValues(Optional.some))
        let snapshotComparisons = try captureSnapshotComparisons(
            libraryExport, records: journal.records, fallback: baseline
        )
        var completed = false
        defer { if !completed { invalidateAfterFailedOperation() } }
        var records = journal.records
        let consentRevision = consent.consentRevision
        let localConfiguration = try sourceConfiguration(sourceStore)
        let localPrefs = try preferences.load()
        let localChannelIDs = localPrefs.favoriteIDs.union(localPrefs.hiddenChannelIDs)
            .union(localPrefs.organization.shownChannelIDs).union(localPrefs.organization.excludedFavoriteIDs)
            .union(localPrefs.channelOverrides.keys).union(shareableMappings?.keys.map { $0 } ?? [])
        let localSourceIDs = Set(localConfiguration.playlists.map(\.id) + localConfiguration.servers.map(\.id))
        let localLibraryIDs = Set((libraryDefinitions ?? []).map { $0.id.uuidString })
        let previousObservation = try readObserved()
        var hydration: SyncLocalChanges = [:]
        for (name, value) in baseline where records[name] != value {
            guard let recordKey = LiveTVPortableRecordKey.parse(name) else { continue }
            if let previousBytes = records[name] {
                let retriesFailedApply = journal.stored[name]?.pendingRemoteFingerprint == Self.digest(value)
                let replaysOptIn = consentRevision != nil
                    && previousObservation.hydratedConsentRevision != consentRevision
                    && journal.stored[name]?.appliedConsentRevision != consentRevision
                guard retriesFailedApply || replaysOptIn else { continue }
                if recordKey.kind == .snapshot {
                    // Immutable parts have no local preference fields to compare.
                    _ = try validatedRecord(previousBytes, key: recordKey)
                    hydration[name] = value
                    continue
                }
                let previous = try decodedRecord(previousBytes, key: recordKey)
                if try localValueIsUnchanged(
                    key: recordKey, previous: previous, configuration: localConfiguration,
                    preferences: localPrefs, libraries: libraryDefinitions,
                    mappings: shareableMappings, unresolvedMappingIDs: unresolvedGuideMappingIDs,
                    hints: identityHints, observed: previousObservation
                ) {
                    hydration[name] = value
                }
                continue
            }
            let locallyOwned: Bool
            switch recordKey.kind {
            case .channel: locallyOwned = localChannelIDs.contains(recordKey.entityID)
            case .source: locallyOwned = localSourceIDs.contains(recordKey.entityID)
            case .library: locallyOwned = localLibraryIDs.contains(recordKey.entityID)
            case .snapshot: locallyOwned = false
            case .category: locallyOwned = localPrefs.organization.categories[recordKey.entityID] != nil
            case .region: locallyOwned = localPrefs.organization.region != .init()
            case .serverEnrollment:
                locallyOwned = try suppression.records()[recordKey.entityID] != nil
            }
            if !locallyOwned { hydration[name] = value }
        }
        // A cloud engine can have fetched while this collection was disabled.
        // Replay missed values once per opt-in, except records already applied
        // under this consent. An older queued capture cannot roll those back.
        if !hydration.isEmpty {
            _ = try apply(
                hydration, sourceStore: sourceStore, includeLibrarySnapshots: false, localCaptureDigests: [:]
            )
            records = try readRecords()
        }
        for (name, value) in baseline where records[name] == nil {
            guard let key = LiveTVPortableRecordKey.parse(name),
                  (try? validatedRecord(value, key: key)) != nil else { continue }
            records[name] = try validatedRecord(value, key: key).bytes
        }
        let previousSnapshotIDs = libraryDefinitions == nil ? [] : try referencedSnapshotIDs(in: records)
        var observed = try readObserved()
        let configuration = try sourceConfiguration(sourceStore)
        let localPreferences = try preferences.load()
        let hidden = Dictionary(uniqueKeysWithValues: localPreferences.hiddenChannels.map { ($0.id, $0.name) })
        let favoriteNames = Dictionary(uniqueKeysWithValues: localPreferences.favoriteChannels.map { ($0.id, $0.name) })
        let favoritePositions = Dictionary(uniqueKeysWithValues: localPreferences.favoriteOrder.enumerated().map { ($0.element, $0.offset) })
        let existingChannelIDs = records.keys.compactMap(LiveTVPortableRecordKey.parse)
            .filter { $0.kind == .channel }.map(\.entityID)
        let channelIDs = Set(existingChannelIDs)
            .union(localPreferences.favoriteIDs).union(hidden.keys).union(localPreferences.channelOverrides.keys)
            .union(localPreferences.organization.shownChannelIDs).union(localPreferences.organization.excludedFavoriteIDs)
            .union(shareableMappings?.keys.map { $0 } ?? [])
        // Native-ID hints accompany user-authored state, not every downloaded
        // station. A large catalog with no preferences is not a cloud collection.
        let favoriteOrderUnchanged = observed.favoriteOrder == localPreferences.favoriteOrder
        for id in channelIDs.sorted() {
            let key = key(.channel, id)
            let previousRecord = try records[key.recordName].map { try decodedRecord($0, key: key) }
            let previous = previousRecord?.channel
            let mapping = observed.pendingMappingIDs.contains(id) || unresolvedGuideMappingIDs.contains(id)
                ? previous?.guideMapping : shareableMappings.map { $0[id] } ?? previous?.guideMapping
            let hint = Self.capturedIdentityHint(
                id: id, local: identityHints?[id], previous: previous?.identityHint, observed: observed
            )
            if previousRecord?.isDeleted == true, !localPreferences.favoriteIDs.contains(id),
               hidden[id] == nil, localPreferences.channelOverrides[id] == nil,
               !localPreferences.organization.shownChannelIDs.contains(id),
               !localPreferences.organization.excludedFavoriteIDs.contains(id),
               mapping == nil, hint == nil { continue }
            let position = favoriteOrderUnchanged
                ? (previous == nil ? favoritePositions[id] : previous?.favoritePosition)
                : favoritePositions[id]
            let local = LiveTVPortableRecord(channel: LiveTVPortableChannel(
                isFavorite: localPreferences.favoriteIDs.contains(id), hiddenName: hidden[id],
                favoriteName: favoriteNames[id], favoritePosition: localPreferences.favoriteIDs.contains(id) ? position : nil,
                metadata: localPreferences.channelOverrides[id],
                guideMapping: mapping, identityHint: hint,
                isAlwaysShown: localPreferences.organization.shownChannelIDs.contains(id) ? true : nil,
                isExcludedFromCategoryFavorites: localPreferences.organization.excludedFavoriteIDs.contains(id) ? true : nil
            ))
            try put(local, key: key, into: &records)
            if hint != nil { observed.clearedIdentityHintFingerprints?[id] = nil }
        }
        observed.favoriteOrder = localPreferences.favoriteOrder
        let categoryIDs = Set(records.keys.compactMap(LiveTVPortableRecordKey.parse)
            .filter { $0.kind == .category }.map(\.entityID)).union(localPreferences.organization.categories.keys)
        for id in categoryIDs.sorted() {
            let category = localPreferences.organization.categories[id]
            try put(.init(isDeleted: category == nil, category: category), key: key(.category, id), into: &records)
        }
        let regionKey = key(.region, "iptv")
        let region = localPreferences.organization.region
        if region != .init() || records[regionKey.recordName] != nil {
            try put(.init(region: region), key: regionKey, into: &records)
        }

        // Recover a successful source save whose separate journal commit failed.
        // These exact remote values must not become new, protected local captures.
        var recoveredRemoteNames = Set<String>()
        if let checkpoint = configuration.serverSyncCheckpoint,
           checkpoint.profileID == profileID, checkpoint.accountEpoch == accountEpoch {
            for (id, receipt) in checkpoint.observed {
                guard !configuration.playlists.contains(where: { $0.id == id }) else { continue }
                let source = configuration.servers.first { $0.id == id }
                let state = Self.serverRecord(source)
                guard Data(SHA256.hash(data: try state.encoded())) == receipt.stateDigest else { continue }
                let sourceKey = key(.source, id)
                let record = try LiveTVPortableRecord.decode(receipt.value, key: sourceKey)
                try put(record, key: sourceKey, into: &records)
                recoveredRemoteNames.insert(sourceKey.recordName)
                if source == nil { observed.sourceIDs.remove(id) }
                else { observed.sourceIDs.insert(id) }
            }
        }
        for (accountID, value) in try suppression.records()
        where try suppression.wasAppliedFromSync(accountID: accountID) {
            let enrollmentKey = key(.serverEnrollment, accountID)
            try put(.init(serverEnrollmentSuppressed: value), key: enrollmentKey, into: &records)
            recoveredRemoteNames.insert(enrollmentKey.recordName)
        }
        let sourceStateBeforeCapture = records.filter {
            let kind = LiveTVPortableRecordKey.parse($0.key)?.kind
            return kind == .source || kind == .serverEnrollment
        }
        let sourceIDs = Set(configuration.playlists.map(\.id) + configuration.servers.map(\.id))
        for source in configuration.playlists where includesPlaylistSources {
            try put(.init(source: .init(
                kind: source.importedPlaylistID == nil ? .playlist : .importedPlaylist,
                name: source.name, isEnabled: source.isEnabled,
                discoversPlaylistGuides: source.discoversPlaylistGuides,
                guideLookbackDays: source.guideLookbackDays, guideLookaheadDays: source.guideLookaheadDays
            )), key: key(.source, source.id), into: &records)
        }
        for source in configuration.servers {
            let sourceKey = key(.source, source.id)
            let prior = try records[sourceKey.recordName].map { try decodedRecord($0, key: sourceKey) }.flatMap(\.source)
            let suppressed = try suppression.records()[source.accountID]
            if !source.isEnabled, suppressed != true,
               suppressed == nil || prior?.isEnabled == true {
                try suppression.setSuppressed(true, accountID: source.accountID)
            }
            try put(.init(source: .init(
                kind: .server, name: source.name, isEnabled: source.isEnabled, accountID: source.accountID
            )), key: key(.source, source.id), into: &records)
        }
        for removed in observed.sourceIDs.subtracting(sourceIDs) {
            let removedKey = key(.source, removed)
            if !includesPlaylistSources {
                guard let bytes = records[removedKey.recordName],
                      try decodedRecord(bytes, key: removedKey).source?.kind == .server else { continue }
            }
            if let bytes = records[removedKey.recordName],
               let accountID = try decodedRecord(bytes, key: removedKey).source?.accountID,
               try suppression.records()[accountID] != true {
                try suppression.setSuppressed(true, accountID: accountID)
            }
            try put(.init(isDeleted: true), key: key(.source, removed), into: &records)
        }
        observed.sourceIDs = sourceIDs
        let capturedSuppressions = try suppression.records()
        for (accountID, suppressed) in capturedSuppressions {
            try put(.init(serverEnrollmentSuppressed: suppressed), key: key(.serverEnrollment, accountID), into: &records)
        }
        observed.serverEnrollmentSuppressions = capturedSuppressions

        if let libraryDefinitions {
            let ids = Set(libraryDefinitions.map { $0.id.uuidString })
            for definition in libraryDefinitions where !observed.pendingLibraryIDs.contains(definition.id.uuidString) {
                try put(.init(library: definition), key: key(.library, definition.id.uuidString), into: &records)
            }
            for removed in observed.libraryIDs.subtracting(ids) {
                try put(.init(isDeleted: true), key: key(.library, removed), into: &records)
                observed.pendingLibraryIDs.remove(removed)
                observed.libraryReviewIDs?.remove(removed)
            }
            observed.libraryIDs = ids
        }
        for (entityID, prepared) in libraryExport?.snapshotRecords ?? [:] {
            let comparison = snapshotComparisons[entityID]
            let key = comparison?.key ?? key(.snapshot, entityID)
            let name = comparison?.recordName ?? key.recordName
            if let original = records[name] {
                if original == prepared.bytes { continue }
                if let equivalent = comparison?.equivalence(to: original) {
                    if equivalent { continue }
                } else {
                    guard !requiresPreparedJournal else { throw PreparationError.preparationRequired }
                    if try decodedRecord(original, key: key)
                        == LiveTVPortableRecord.decode(prepared.bytes, key: key) { continue }
                }
            }
            try cacheLocal(
                ValidatedRecord(snapshotBytes: prepared.bytes, snapshotID: prepared.snapshotID,
                                packsForJournal: prepared.packsForJournal), key: key
            )
            records[name] = prepared.bytes
        }
        if let libraryDefinitions {
            // Only a known reference transition proves retirement. Unreferenced
            // incoming parts may precede their definitions, regardless of their age.
            let publishedSnapshotIDs = try referencedSnapshotIDs(in: records)
            let retirementCandidates = (observed.snapshotRetirementCandidates ?? [])
                .union(previousSnapshotIDs.subtracting(publishedSnapshotIDs))
            let protectedSnapshotIDs = publishedSnapshotIDs.union(
                libraryDefinitions.flatMap { $0.revisions.map(\.snapshotID) }
            )
            let retiredSnapshotIDs = retirementCandidates.subtracting(protectedSnapshotIDs)
            let pendingRetirement = retirementCandidates.subtracting(retiredSnapshotIDs)
            observed.snapshotRetirementCandidates = pendingRetirement.isEmpty ? nil : pendingRetirement
            if !retiredSnapshotIDs.isEmpty {
                for (name, bytes) in records {
                    guard let key = LiveTVPortableRecordKey.parse(name), key.kind == .snapshot,
                          let id = try validatedRecord(bytes, key: key).snapshotID,
                          retiredSnapshotIDs.contains(id) else { continue }
                    try put(.init(isDeleted: true), key: key, into: &records)
                }
            }
        }
        observed.hydratedConsentRevision = consentRevision
        let capturedSources = Set(records.keys.filter {
            let kind = LiveTVPortableRecordKey.parse($0)?.kind
            return (kind == .source || kind == .serverEnrollment) && sourceStateBeforeCapture[$0] != records[$0]
        })
        try write(records, appliedNames: recoveredRemoteNames, capturedNames: capturedSources)
        try writeObserved(observed)
        completed = true
        return records
    }

    public func localOnlyLibraryIDs() throws -> Set<UUID> {
        try readObserved().localOnlyLibraryIDs ?? []
    }

    /// Replace only this profile's schedule journal after a complete, verified
    /// fetch. Absence here removes a local receipt, never a CloudKit record.
    @MainActor public func adoptScheduleBaseline(
        _ baseline: [SyncRecordID: Data], sharedIDs: Set<UUID>, localOnly: Set<UUID>
    ) throws {
        guard stagedWrites != nil else { throw PreparationError.preparationRequired }
        var journal = try readJournal()
        var observed = try readObserved()
        for (name, bytes) in baseline {
            guard let key = LiveTVPortableRecordKey.parse(name), key.isSchedule, key.profileID == profileID else {
                throw LiveTVPortableStateError.wrongProfile
            }
            _ = try validatedRecord(bytes, key: key)
        }
        for name in journal.records.keys where baseline[name] == nil
            && LiveTVPortableRecordKey.parse(name)?.isSchedule == true {
            let url = directory.appendingPathComponent(Self.digest(name)).appendingPathExtension("record")
            stagedWrites?[url] = .remove
            journal.records[name] = nil
            journal.decoded[name] = nil
            journal.stored[name] = nil
            journal.storedCharges[name] = nil
            journal.legacySizes[name] = nil
        }
        preparedJournal?.journal = journal
        try write(journal.records.merging(baseline) { _, cloud in cloud }, appliedNames: Set(baseline.keys))
        observed.libraryIDs = Set(sharedIDs.map(\.uuidString))
        observed.pendingLibraryIDs = []
        observed.libraryReviewIDs = nil
        observed.snapshotRetirementCandidates = nil
        observed.localOnlyLibraryIDs = localOnly.isEmpty ? nil : localOnly
        try writeObserved(observed)
    }

    /// Applies only this profile's explicit records. Playlist descriptors without
    /// local secure setup remain pending; no URL or parent grant is synthesized.
    public func apply(
        _ changes: SyncLocalChanges, sourceStore: any LiveTVSourcesStoring,
        includeLibrarySnapshots: Bool = true, includeLibraries: Bool = true, localCaptureDigests: [SyncRecordID: Data]? = nil
    ) throws -> LiveTVPortableImport {
        guard isEnabled else { return LiveTVPortableImport() }
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        guard isEnabled else { return LiveTVPortableImport() }
        let journal = try readJournal()
        var records = journal.records
        let previousObservation = try readObserved()
        try requirePreparedInputs(changes)
        var completed = false
        defer { if !completed { invalidateAfterFailedOperation() } }
        var report = LiveTVPortableImport()
        var accepted: [(LiveTVPortableRecordKey, LiveTVPortableRecord)] = []
        var acceptedNames = Set<String>()
        var changedMappingIDs = Set<String>()
        var changedIdentityIDs = Set<String>()
        var clearedHints: [String: String] = [:]
        var restoredHints: Set<String> = []
        var changedLibraryIDs: Set<String> = []
        var incomingFingerprints: [String: String] = [:]
        let canPruneServerReceipts = stagedWrites?.isEmpty != false
        for (name, value) in changes where records[name] != nil {
            guard let recordKey = LiveTVPortableRecordKey.parse(name), recordKey.profileID == profileID else { continue }
            let bytes = try value ?? tombstoneBytes(key: recordKey)
            guard (try? validatedRecord(bytes, key: recordKey)) != nil else { continue }
            incomingFingerprints[name] = Self.digest(bytes)
        }
        // Keep a bounded receipt before touching fallible local stores. It
        // permits retrying this exact remote value, not an older queued fallback.
        if !incomingFingerprints.isEmpty { try write(records, receivedFingerprints: incomingFingerprints) }
        let currentSources = try sourceConfiguration(sourceStore)
        let currentServerCheckpoint = currentSources.serverSyncCheckpoint.flatMap {
            $0.profileID == profileID && $0.accountEpoch == accountEpoch ? $0 : nil
        }
        let uncapturedServerAccounts = Set(currentSources.servers.compactMap { source in
            journal.records[key(.source, source.id).recordName] == nil ? source.accountID : nil
        })
        var sourcesByAccount: [String: [StoredRecord]] = [:]
        for stored in journal.stored.values {
            if let accountID = stored.serverAccountID {
                sourcesByAccount[accountID, default: []].append(stored)
            }
        }
        for name in changes.keys.sorted() {
            guard let recordKey = LiveTVPortableRecordKey.parse(name),
                  recordKey.profileID == profileID else { continue }
            do {
                let record: LiveTVPortableRecord
                let bytes: Data
                if let value = changes[name] ?? nil {
                    if recordKey.kind == .snapshot {
                        records[name] = try validatedRecord(value, key: recordKey).bytes
                        acceptedNames.insert(name)
                        continue
                    }
                    record = try decodedRecord(value, key: recordKey)
                    bytes = try validatedRecord(value, key: recordKey).bytes
                } else {
                    record = LiveTVPortableRecord(isDeleted: true)
                    bytes = try tombstoneBytes(key: recordKey)
                }
                if let source = record.source {
                    if let existing = currentSources.playlists.first(where: { $0.id == recordKey.entityID }) {
                        let expected: LiveTVPortableSource.Kind = existing.importedPlaylistID == nil ? .playlist : .importedPlaylist
                        guard source.kind == expected else { throw LiveTVPortableStateError.invalidRecord }
                    }
                    if let existing = currentSources.servers.first(where: { $0.id == recordKey.entityID }),
                       source.kind != .server || existing.accountID != source.accountID {
                        throw LiveTVPortableStateError.invalidRecord
                    }
                }
                let previous = try records[name].map { try decodedRecord($0, key: recordKey) }
                let isServerState = recordKey.kind == .serverEnrollment
                    || (recordKey.kind == .source && (
                        record.source?.kind == .server || previous?.source?.kind == .server
                            || currentSources.servers.contains { $0.id == recordKey.entityID }
                            || currentServerCheckpoint?.observed[recordKey.entityID] != nil
                    ))
                if isServerState {
                    let captured = journal.stored[name]?.localCaptureDigest
                    var awaitsCaptureReceipt = captured != nil && localCaptureDigests != nil
                        && localCaptureDigests?[name] != captured
                    var unchanged = try localValueIsUnchanged(
                        key: recordKey, previous: previous ?? record, configuration: currentSources,
                        preferences: .empty, libraries: nil, mappings: nil,
                        unresolvedMappingIDs: [], hints: nil, observed: previousObservation
                    )
                    if recordKey.kind == .serverEnrollment {
                        if uncapturedServerAccounts.contains(recordKey.entityID) { unchanged = false }
                        // Enrollment cannot undo an unreported source removal,
                        // even when its suppression Boolean did not change.
                        for stored in sourcesByAccount[recordKey.entityID, default: []] {
                            guard let sourceKey = LiveTVPortableRecordKey.parse(stored.name) else {
                                throw LiveTVPortableStateError.invalidRecord
                            }
                            if let digest = stored.localCaptureDigest, let localCaptureDigests,
                               localCaptureDigests[stored.name] != digest {
                                awaitsCaptureReceipt = true
                            }
                            let sourceUnchanged = try localValueIsUnchanged(
                                key: sourceKey, previous: decodedRecord(stored.value, key: sourceKey),
                                configuration: currentSources, preferences: .empty, libraries: nil,
                                mappings: nil, unresolvedMappingIDs: [], hints: nil, observed: previousObservation
                            )
                            unchanged = unchanged && sourceUnchanged
                        }
                    }
                    if awaitsCaptureReceipt || !unchanged {
                        LiveTVSourceDiagnostics.shared.record(
                            .syncLocalIntentPreserved, identities: [.profile: profileID, .source: recordKey.entityID],
                            flags: [.capture: awaitsCaptureReceipt], deduplicate: true
                        )
                        continue
                    }
                }
                if recordKey.kind == .channel {
                    let previous = try records[name].map { try decodedRecord($0, key: recordKey) }
                    if previous?.channel?.guideMapping != record.channel?.guideMapping {
                        changedMappingIDs.insert(recordKey.entityID)
                    }
                    if previous?.channel?.identityHint != record.channel?.identityHint {
                        changedIdentityIDs.insert(recordKey.entityID)
                    }
                    if record.channel?.identityHint != nil {
                        restoredHints.insert(recordKey.entityID)
                    } else if let previousHint = previous?.channel?.identityHint {
                        clearedHints[recordKey.entityID] = Self.hintFingerprint(previousHint)
                    }
                }
                if recordKey.kind == .library {
                    let previous = try records[name].map { try decodedRecord($0, key: recordKey) }
                    if previous?.library != record.library || previous?.isDeleted != record.isDeleted {
                        changedLibraryIDs.insert(recordKey.entityID)
                    }
                }
                records[name] = bytes
                accepted.append((recordKey, record))
                acceptedNames.insert(name)
            } catch {
                report.rejectedCount += 1
            }
        }
        var configuration = try sourceConfiguration(sourceStore)
        let originalConfiguration = configuration
        let originalSuppression = try suppression.records()
        let savedPreferences = try preferences.load()
        var favorites = savedPreferences.favoriteIDs
        var hidden = Dictionary(uniqueKeysWithValues: savedPreferences.hiddenChannels.map { ($0.id, $0.name) })
        var favoriteNames = Dictionary(uniqueKeysWithValues: savedPreferences.favoriteChannels.map { ($0.id, $0.name) })
        var favoritePositions = Dictionary(uniqueKeysWithValues: savedPreferences.favoriteOrder.enumerated().map { ($0.element, $0.offset) })
        if try readObserved().favoriteOrder == savedPreferences.favoriteOrder {
            for (name, value) in records {
                guard let recordKey = LiveTVPortableRecordKey.parse(name), recordKey.kind == .channel else { continue }
                favoritePositions[recordKey.entityID] = try decodedRecord(value, key: recordKey)
                    .channel?.favoritePosition
            }
        }
        var metadata = savedPreferences.channelOverrides
        var organization = savedPreferences.organization
        for (recordKey, record) in accepted {
            switch recordKey.kind {
            case .category:
                organization.categories[recordKey.entityID] = record.category
            case .region:
                organization.region = record.region ?? .init()
            case .serverEnrollment:
                try suppression.setSuppressed(
                    record.serverEnrollmentSuppressed ?? true, accountID: recordKey.entityID, fromSync: true
                )
            case .channel:
                if record.channel?.isFavorite == true { favorites.insert(recordKey.entityID) }
                else { favorites.remove(recordKey.entityID) }
                hidden[recordKey.entityID] = record.channel?.hiddenName
                favoriteNames[recordKey.entityID] = record.channel?.favoriteName
                favoritePositions[recordKey.entityID] = record.channel?.favoritePosition
                metadata[recordKey.entityID] = record.channel?.metadata
                if record.channel?.isAlwaysShown == true { organization.shownChannelIDs.insert(recordKey.entityID) }
                else { organization.shownChannelIDs.remove(recordKey.entityID) }
                if record.channel?.isExcludedFromCategoryFavorites == true {
                    organization.excludedFavoriteIDs.insert(recordKey.entityID)
                } else { organization.excludedFavoriteIDs.remove(recordKey.entityID) }
                report.guideMappings.updateValue(record.channel?.guideMapping, forKey: recordKey.entityID)
                report.identityHints.updateValue(record.channel?.identityHint, forKey: recordKey.entityID)
            case .source:
                LiveTVSourceDiagnostics.shared.record(
                    .syncSourceRecord, identities: [.profile: profileID, .source: recordKey.entityID],
                    flags: [.deleted: record.isDeleted]
                )
                applySource(record, id: recordKey.entityID, configuration: &configuration)
            case .library, .snapshot:
                break
            }
        }
        let updatedPreferences = LiveTVPreferences(
            favoriteIDs: favorites, recentChannelIDs: savedPreferences.recentChannelIDs,
            hiddenChannels: hidden.keys.sorted().map { LiveTVHiddenChannel(id: $0, name: hidden[$0]!) },
            favoriteOrder: favorites.sorted {
                let left = favoritePositions[$0] ?? Int.max
                let right = favoritePositions[$1] ?? Int.max
                return left == right ? $0 < $1 : left < right
            },
            favoriteChannels: favoriteNames.keys.sorted().map { LiveTVHiddenChannel(id: $0, name: favoriteNames[$0]!) },
            channelOverrides: metadata, browse: savedPreferences.browse,
            favoriteMultiviews: savedPreferences.favoriteMultiviews, organization: organization
        )
        let acceptedServerSources = accepted.filter { recordKey, record in
            recordKey.kind == .source && (
                record.source?.kind == .server
                    || journal.stored[recordKey.recordName]?.serverAccountID != nil
                    || originalConfiguration.servers.contains { $0.id == recordKey.entityID }
                    || currentServerCheckpoint?.observed[recordKey.entityID] != nil
            )
        }
        if !acceptedServerSources.isEmpty {
            var checkpoint = originalConfiguration.serverSyncCheckpoint
            if checkpoint?.profileID != profileID || checkpoint?.accountEpoch != accountEpoch {
                checkpoint = .init(profileID: profileID, accountEpoch: accountEpoch)
            }
            // Receipts already durable in the journal no longer need duplicate storage.
            for (id, receipt) in checkpoint?.observed ?? [:] where canPruneServerReceipts {
                if journal.records[key(.source, id).recordName] == receipt.value,
                   previousObservation.sourceIDs.contains(id)
                    == originalConfiguration.servers.contains(where: { $0.id == id }) {
                    checkpoint?.observed[id] = nil
                }
            }
            let new = Dictionary(uniqueKeysWithValues: configuration.servers.map { ($0.id, $0) })
            for (recordKey, record) in acceptedServerSources {
                checkpoint?.observed[recordKey.entityID] = .init(
                    stateDigest: Data(SHA256.hash(data: try Self.serverRecord(new[recordKey.entityID]).encoded())),
                    value: try record.encoded()
                )
            }
            guard (checkpoint?.observed.count ?? 0) <= Self.maximumRecords else {
                throw LiveTVPortableStateError.tooLarge
            }
            configuration.serverSyncCheckpoint = checkpoint
        }
        // Source validation happens before any writes. A failed local store keeps
        // the caller's cloud fallback intact; the next capture never fabricates emptiness.
        try configuration.validate()
        if originalConfiguration != configuration {
            try suppression.prepareChange(previous: originalConfiguration, updated: configuration, fromSync: true)
            if let policyStore = sourceStore as? any LiveTVPortableSourcesStoring {
                try policyStore.applySyncedConfiguration(configuration)
            } else {
                try sourceStore.save(configuration)
            }
        }
        if updatedPreferences != savedPreferences { try preferences.save(updatedPreferences) }
        let updatedSuppression = try suppression.records()
        let suppressionDidChange = updatedSuppression != originalSuppression
        try write(records, appliedNames: acceptedNames)
        var observed = try readObserved()
        var observedSuppressions = observed.serverEnrollmentSuppressions ?? [:]
        // A remote source disable also suppresses enrollment, even when its
        // enrollment record arrives later. Do not misclassify that as a local edit.
        for (accountID, value) in updatedSuppression where originalSuppression[accountID] != value {
            observedSuppressions[accountID] = value
        }
        for (key, _) in accepted where key.kind == .serverEnrollment {
            observedSuppressions[key.entityID] = updatedSuppression[key.entityID]
        }
        observed.serverEnrollmentSuppressions = observedSuppressions.isEmpty ? nil : observedSuppressions
        observed.favoriteOrder = updatedPreferences.favoriteOrder
        observed.pendingMappingIDs.formUnion(changedMappingIDs)
        observed.pendingIdentityIDs.formUnion(changedIdentityIDs)
        var cleared = observed.clearedIdentityHintFingerprints ?? [:]
        for id in restoredHints { cleared[id] = nil }
        cleared.merge(clearedHints, uniquingKeysWith: { _, new in new })
        observed.clearedIdentityHintFingerprints = cleared.isEmpty ? nil : cleared
        observed.libraryReviewIDs?.subtract(changedLibraryIDs)
        for (key, _) in accepted {
            if key.kind == .library { observed.pendingLibraryIDs.insert(key.entityID) }
        }
        for (key, _) in acceptedServerSources {
            if configuration.servers.contains(where: { $0.id == key.entityID }) {
                observed.sourceIDs.insert(key.entityID)
            } else {
                observed.sourceIDs.remove(key.entityID)
            }
        }
        try writeObserved(observed)
        report.appliedCount = acceptedNames.count
        let reportRevision = try preparedJournalRevision()
        try populatePending(
            records, configuration: configuration, report: &report,
            includeLibrarySnapshots: includeLibrarySnapshots, includeLibraries: includeLibraries
        )
        guard isCurrentJournalRevision(reportRevision) else { throw PreparationError.journalChanged }
        report.journalRevision = reportRevision
        if report.appliedCount > 0 {
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidChange, object: profileID)
            if originalConfiguration != configuration || updatedPreferences != savedPreferences || suppressionDidChange {
                NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidApply, object: profileID)
            }
        }
        completed = true
        return report
    }

    public func pending(
        sourceStore: any LiveTVSourcesStoring, includeLibrarySnapshots: Bool = true, includeLibraries: Bool = true
    ) throws -> LiveTVPortableImport {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        let records = try readRecords()
        _ = try readObserved()
        let reportRevision = try preparedJournalRevision()
        let configuration = try sourceStore.load()
        guard isCurrentJournalRevision(reportRevision) else { throw PreparationError.journalChanged }
        var report = LiveTVPortableImport()
        try populatePending(
            records, configuration: configuration, report: &report,
            includeLibrarySnapshots: includeLibrarySnapshots, includeLibraries: includeLibraries
        )
        guard isCurrentJournalRevision(reportRevision) else { throw PreparationError.journalChanged }
        report.journalRevision = reportRevision
        return report
    }

    /// Final synchronous Save guard for one known playlist descriptor. Unlike a
    /// full pending report, this bounded lookup is allowed without preparation:
    /// it reads at most that source's wrapper, never observations or snapshots.
    /// Local setup and authority still belong to the caller and its source store.
    public func pendingPlaylistDescriptor(
        sourceID: String, sourceStore: any LiveTVSourcesStoring
    ) throws -> LiveTVPortableSource? {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        guard !sourceID.isEmpty, sourceID.utf8.count <= 1_024,
              !profileID.isEmpty, profileID.utf8.count <= 512 else {
            throw LiveTVPortableStateError.invalidRecord
        }
        let recordKey = key(.source, sourceID)
        guard LiveTVPortableRecordKey.parse(recordKey.recordName) == recordKey else {
            throw LiveTVPortableStateError.invalidRecord
        }
        try ensureCurrentPreparation()
        let configuration = try sourceStore.load()
        try configuration.validate()
        try ensureCurrentPreparation()
        guard !configuration.playlists.contains(where: { $0.id == sourceID }) else { return nil }
        let record: LiveTVPortableRecord
        if let journal = preparedJournal?.journal {
            guard let cached = journal.decoded[recordKey.recordName]?.value else { return nil }
            record = cached
        } else {
            let url = directory.appendingPathComponent(Self.digest(recordKey.recordName))
                .appendingPathExtension("record")
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= LiveTVPortableRecord.maximumBytes * 2 else {
                LiveTVSyncLimitDiagnostic.record(.journalRecordBytes, observed: size, maximum: LiveTVPortableRecord.maximumBytes * 2)
                throw LiveTVPortableStateError.tooLarge
            }
            let data = try Data(contentsOf: url)
            guard data.count <= LiveTVPortableRecord.maximumBytes * 2 else {
                LiveTVSyncLimitDiagnostic.record(.journalRecordBytes, observed: data.count, maximum: LiveTVPortableRecord.maximumBytes * 2)
                throw LiveTVPortableStateError.tooLarge
            }
            let stored = try StoredRecord.decode(data)
            guard stored.name == recordKey.recordName else { throw LiveTVPortableStateError.wrongProfile }
            record = try decodedRecord(stored.value, key: recordKey, allowUnpreparedSource: true)
        }
        try ensureCurrentPreparation()
        guard !record.isDeleted, let source = record.source, source.kind == .playlist else { return nil }
        return source
    }

    /// Called by the existing CloudKit account-change hook. Local sources and
    /// preferences remain intact, but the new household needs fresh opt-in.
    public func resetForAccountChange() throws {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        guard !coordinator.snapshot().writing else { throw PreparationError.journalChanged }
        preparationID = UUID()
        discardPreparedJournalLocked()
        LiveTVPortableSyncPreferenceStore(defaults: defaults, profileID: profileID, namespace: namespace).isEnabled = false
        try mutateJournal {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
    }

    public func deferredGuideMappings() throws -> [String: LiveTVPortableGuideMapping?] {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        let ids = try readObserved().pendingMappingIDs
        guard !ids.isEmpty else { return [:] }
        var mappings: [String: LiveTVPortableGuideMapping?] = [:]
        for id in ids {
            let key = key(.channel, id)
            guard let record = try readRecord(key) else { continue }
            mappings.updateValue(record.channel?.guideMapping, forKey: id)
        }
        return mappings
    }

    public func acknowledgeMappings(_ ids: Set<String>) throws {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        var observed = try readObserved()
        observed.pendingMappingIDs.subtract(ids)
        try writeObserved(observed)
    }

    public func deferredIdentityHints() throws -> [String: LiveTVPortableChannelIdentityHint?] {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        let ids = try readObserved().pendingIdentityIDs
        guard !ids.isEmpty else { return [:] }
        var hints: [String: LiveTVPortableChannelIdentityHint?] = [:]
        for id in ids {
            let key = key(.channel, id)
            guard let record = try readRecord(key) else { continue }
            hints.updateValue(record.channel?.identityHint, forKey: id)
        }
        return hints
    }

    public func acknowledgeIdentityHints(_ ids: Set<String>) throws {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        var observed = try readObserved()
        observed.pendingIdentityIDs.subtract(ids)
        try writeObserved(observed)
    }

    public func acknowledgeLibraries(_ ids: Set<UUID>) throws {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        var observed = try readObserved()
        observed.pendingLibraryIDs.subtract(ids.map(\.uuidString))
        observed.libraryReviewIDs?.subtract(ids.map(\.uuidString))
        try writeObserved(observed)
    }

    /// Check and acknowledge under the same journal lock. False means the report
    /// became obsolete; do not acknowledge its IDs using a newly acquired token.
    /// Batch review IDs here when one report contains both outcomes.
    @discardableResult
    public func acknowledgeLibraries(
        _ ids: Set<UUID>, markingForReview reviewIDs: Set<UUID> = [], ifCurrent token: JournalRevision
    ) throws -> Bool {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        guard isCurrentJournalRevision(token) else { return false }
        guard !ids.isEmpty || !reviewIDs.isEmpty else { return true }
        var observed = try readObserved()
        let acknowledged = Set(ids.map(\.uuidString))
        observed.pendingLibraryIDs.subtract(acknowledged)
        observed.libraryReviewIDs?.subtract(acknowledged)
        if !reviewIDs.isEmpty {
            observed.libraryReviewIDs = (observed.libraryReviewIDs ?? [])
                .union(reviewIDs.map(\.uuidString)).subtracting(acknowledged)
        }
        try writeObserved(observed)
        return true
    }

    public func markLibrariesForReview(_ ids: Set<UUID>) throws {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        var observed = try readObserved()
        observed.libraryReviewIDs = (observed.libraryReviewIDs ?? []).union(ids.map(\.uuidString))
        try writeObserved(observed)
    }

    @discardableResult
    public func markLibrariesForReview(_ ids: Set<UUID>, ifCurrent token: JournalRevision) throws -> Bool {
        try acknowledgeLibraries([], markingForReview: ids, ifCurrent: token)
    }

    private func applySource(
        _ record: LiveTVPortableRecord, id: String, configuration: inout LiveTVSourcesConfiguration
    ) {
        if !includesPlaylistSources,
           record.source?.kind != .server,
           !configuration.servers.contains(where: { $0.id == id }) { return }
        if record.isDeleted {
            configuration.playlists.removeAll { $0.id == id }
            configuration.servers.removeAll { $0.id == id }
            return
        }
        guard let source = record.source else { return }
        if source.kind == .playlist || source.kind == .importedPlaylist,
           let index = configuration.playlists.firstIndex(where: { $0.id == id }) {
            let expected: LiveTVPortableSource.Kind = configuration.playlists[index].importedPlaylistID == nil
                ? .playlist : .importedPlaylist
            guard source.kind == expected else { return }
            configuration.playlists[index].name = source.name
            configuration.playlists[index].isEnabled = source.isEnabled
            configuration.playlists[index].discoversPlaylistGuides = source.discoversPlaylistGuides ?? true
            configuration.playlists[index].guideLookbackDays = source.guideLookbackDays ?? 1
            configuration.playlists[index].guideLookaheadDays = source.guideLookaheadDays ?? 7
        } else if source.kind == .server,
                  let index = configuration.servers.firstIndex(where: { $0.id == id }),
                  configuration.servers[index].accountID == source.accountID {
            // A descriptor cannot retarget an existing authorization or enroll an
            // account. Native authorized server discovery owns those decisions.
            configuration.servers[index].name = source.name
            configuration.servers[index].isEnabled = source.isEnabled
        }
    }

    private func populatePending(
        _ records: [String: Data], configuration: LiveTVSourcesConfiguration,
        report: inout LiveTVPortableImport, includeLibrarySnapshots: Bool, includeLibraries: Bool
    ) throws {
        var parts: [UUID: [(LiveTVPortableRecordKey, Data)]] = [:]
        var definitions: [LibraryChannelDefinition] = []
        let observed = try readObserved()
        let pendingLibraryIDs = includeLibraries ? observed.pendingLibraryIDs : []
        report.libraryReviewIDs = Set((observed.libraryReviewIDs ?? [])
            .intersection(pendingLibraryIDs).compactMap(UUID.init(uuidString:)))
        let localPlaylists = Set(configuration.playlists.map(\.id))
        let names = records.keys.sorted()
        for name in names {
            guard let bytes = records[name], let recordKey = LiveTVPortableRecordKey.parse(name) else { continue }
            guard recordKey.kind == .source
                || (recordKey.kind == .library && pendingLibraryIDs.contains(recordKey.entityID)) else { continue }
            let record = try decodedRecord(bytes, key: recordKey)
            if includesPlaylistSources, let source = record.source, source.kind == .playlist, !localPlaylists.contains(recordKey.entityID) {
                report.pendingPlaylists[recordKey.entityID] = source
            }
            if includesPlaylistSources, let source = record.source, source.kind == .importedPlaylist,
               !localPlaylists.contains(recordKey.entityID) {
                report.localFileSources[recordKey.entityID] = source
            }
            if recordKey.kind == .library, pendingLibraryIDs.contains(recordKey.entityID),
               record.isDeleted, let id = UUID(uuidString: recordKey.entityID) {
                report.deletedLibraryIDs.insert(id)
            }
            if let definition = record.library, pendingLibraryIDs.contains(recordKey.entityID) {
                definitions.append(definition)
                if !definition.isEnabled { report.disabledLibraryIDs.insert(definition.id) }
            }
        }
        let requiredSnapshots = Set(definitions.flatMap(\.revisions).map(\.snapshotID))
        if !requiredSnapshots.isEmpty {
            for name in names {
                guard let bytes = records[name], let key = LiveTVPortableRecordKey.parse(name), key.kind == .snapshot,
                      let id = try validatedRecord(bytes, key: key).snapshotID,
                      requiredSnapshots.contains(id) else { continue }
                parts[id, default: []].append((key, bytes))
            }
        }
        report.snapshotParts = parts
        report.pendingDefinitions = definitions
        if includeLibrarySnapshots { report = report.resolvingLibrarySnapshots() }
    }

    private func localValueIsUnchanged(
        key: LiveTVPortableRecordKey, previous: LiveTVPortableRecord,
        configuration: LiveTVSourcesConfiguration, preferences: LiveTVPreferences,
        libraries: [LibraryChannelDefinition]?,
        mappings: [String: LiveTVPortableGuideMapping]?,
        unresolvedMappingIDs: Set<String>,
        hints: [String: LiveTVPortableChannelIdentityHint]?, observed: ObservedLocal
    ) throws -> Bool {
        let id = key.entityID
        switch key.kind {
        case .category:
            return previous.category == preferences.organization.categories[id]
        case .region:
            return (previous.region ?? .init()) == preferences.organization.region
        case .channel:
            let hidden = preferences.hiddenChannels.first { $0.id == id }?.name
            let favoriteName = preferences.favoriteChannels.first { $0.id == id }?.name
            let mapping = observed.pendingMappingIDs.contains(id) || unresolvedMappingIDs.contains(id)
                ? previous.channel?.guideMapping : mappings.map { $0[id] } ?? previous.channel?.guideMapping
            let hint = Self.capturedIdentityHint(
                id: id, local: hints?[id], previous: previous.channel?.identityHint, observed: observed
            )
            if previous.isDeleted, !preferences.favoriteIDs.contains(id), hidden == nil,
               !preferences.organization.shownChannelIDs.contains(id),
               !preferences.organization.excludedFavoriteIDs.contains(id),
               preferences.channelOverrides[id] == nil, mapping == nil, hint == nil { return true }
            let position = observed.favoriteOrder == preferences.favoriteOrder
                ? previous.channel?.favoritePosition : preferences.favoriteOrder.firstIndex(of: id)
            return previous == LiveTVPortableRecord(channel: .init(
                isFavorite: preferences.favoriteIDs.contains(id), hiddenName: hidden,
                favoriteName: favoriteName, favoritePosition: preferences.favoriteIDs.contains(id) ? position : nil,
                metadata: preferences.channelOverrides[id],
                guideMapping: mapping, identityHint: hint,
                isAlwaysShown: preferences.organization.shownChannelIDs.contains(id) ? true : nil,
                isExcludedFromCategoryFavorites: preferences.organization.excludedFavoriteIDs.contains(id) ? true : nil
            ))
        case .source:
            if !configuration.playlists.contains(where: { $0.id == id }),
               let checkpoint = configuration.serverSyncCheckpoint,
               checkpoint.profileID == profileID, checkpoint.accountEpoch == accountEpoch,
               let receipt = checkpoint.observed[id],
               receipt.stateDigest == Data(SHA256.hash(data: try Self.serverRecord(
                   configuration.servers.first { $0.id == id }
               ).encoded())) {
                return true
            }
            if let source = configuration.playlists.first(where: { $0.id == id }) {
                return previous.source == LiveTVPortableSource(
                    kind: source.importedPlaylistID == nil ? .playlist : .importedPlaylist,
                    name: source.name, isEnabled: source.isEnabled,
                    discoversPlaylistGuides: source.discoversPlaylistGuides,
                    guideLookbackDays: source.guideLookbackDays, guideLookaheadDays: source.guideLookaheadDays
                )
            }
            if let source = configuration.servers.first(where: { $0.id == id }) {
                return previous.source == LiveTVPortableSource(
                    kind: .server, name: source.name, isEnabled: source.isEnabled, accountID: source.accountID
                )
            }
            return previous.isDeleted || !observed.sourceIDs.contains(id)
        case .library:
            guard let libraries else { return true }
            if observed.pendingLibraryIDs.contains(id) { return true }
            if let definition = libraries.first(where: { $0.id.uuidString == id }) {
                return previous.library == definition
            }
            return previous.isDeleted || !observed.libraryIDs.contains(id)
        case .snapshot:
            return true
        case .serverEnrollment:
            let current = try suppression.records()[id]
            let baseline = observed.serverEnrollmentSuppressions?[id] ?? previous.serverEnrollmentSuppressed ?? true
            if current == nil || baseline == current { return true }
            return try suppression.wasAppliedFromSync(accountID: id)
        }
    }

    private func key(_ kind: LiveTVPortableRecordKey.Kind, _ id: String) -> LiveTVPortableRecordKey {
        .init(profileID: profileID, kind: kind, entityID: id)
    }

    private var suppression: LiveTVServerEnrollmentSuppressionStore {
        LiveTVServerEnrollmentSuppressionStore(defaults: defaults, profileID: profileID, namespace: namespace)
    }

    private var consent: LiveTVPortableSyncPreferenceStore {
        LiveTVPortableSyncPreferenceStore(defaults: defaults, profileID: profileID, namespace: namespace)
    }

    private func sourceConfiguration(_ store: any LiveTVSourcesStoring) throws -> LiveTVSourcesConfiguration {
        if let policyStore = store as? any LiveTVPortableSourcesStoring {
            return try policyStore.loadSyncConfiguration()
        }
        return try store.load()
    }

    private func scoped(_ records: [String: Data]) -> [String: Data] {
        records.filter { LiveTVPortableRecordKey.parse($0.key)?.profileID == profileID }
    }

    private func put(
        _ record: LiveTVPortableRecord, key: LiveTVPortableRecordKey, into records: inout [String: Data]
    ) throws {
        try record.validate(key: key)
        if let original = records[key.recordName] {
            let previous = try validatedRecord(original, key: key)
            if previous.value == record { return }
            if key.kind != .snapshot, try decodedRecord(original, key: key) == record { return }
        }
        let bytes = try record.encoded()
        try cacheLocal(record, bytes: bytes, key: key)
        records[key.recordName] = bytes
    }

    private func tombstoneBytes(key: LiveTVPortableRecordKey) throws -> Data {
        let record = LiveTVPortableRecord(isDeleted: true)
        try record.validate(key: key)
        let bytes = try record.encoded()
        try cacheLocal(record, bytes: bytes, key: key)
        return bytes
    }

    private func cacheLocal(
        _ record: LiveTVPortableRecord, bytes: Data, key: LiveTVPortableRecordKey
    ) throws {
        try cacheLocal(ValidatedRecord(bytes: bytes, value: record), key: key)
    }

    private func cacheLocal(_ record: ValidatedRecord, key: LiveTVPortableRecordKey) throws {
        try ensureCurrentPreparation()
        let name = key.recordName
        let count = (preparedJournal?.localBytes ?? 0)
            - (preparedJournal?.local[name]?.bytes.count ?? 0) + record.bytes.count
        guard count <= LiveTVPortableRecordStorage.maximumStoredBytes,
              preparedJournal?.local[name] != nil
                || (preparedJournal?.local.count ?? 0) < Self.maximumRecords else {
            // Legacy synchronous callers can still decode on demand; a cache
            // capacity limit must not turn their otherwise valid record into a rejection.
            guard requiresPreparedJournal else { return }
            LiveTVSyncLimitDiagnostic.record(.inputBytes, observed: count,
                                            maximum: LiveTVPortableRecordStorage.maximumStoredBytes)
            LiveTVSyncLimitDiagnostic.record(.inputRecords,
                observed: (preparedJournal?.local.count ?? 0) + (preparedJournal?.local[name] == nil ? 1 : 0),
                maximum: Self.maximumRecords)
            throw LiveTVPortableStateError.tooLarge
        }
        preparedJournal?.local[name] = record
        preparedJournal?.localBytes = count
    }

    private func cacheIncoming(_ cached: ValidatedRecord, key: LiveTVPortableRecordKey) {
        let name = key.recordName
        let count = (preparedJournal?.incomingBytes ?? 0)
            - (preparedJournal?.incoming[name]?.bytes.count ?? 0) + cached.bytes.count
        guard count <= Self.maximumInputBytes,
              preparedJournal?.incoming[name] != nil
                || (preparedJournal?.incoming.count ?? 0)
                    + (preparedJournal?.retainedIncoming.count ?? 0) < Self.maximumRecords else { return }
        preparedJournal?.incoming[name] = cached
        preparedJournal?.incomingBytes = count
    }

    private func cachedRecord(_ bytes: Data, key: LiveTVPortableRecordKey) -> ValidatedRecord? {
        let name = key.recordName
        if preparedJournal?.journal?.records[name] == bytes,
           let value = preparedJournal?.journal?.decoded[name] {
            return value
        }
        if let value = preparedJournal?.incoming[name], value.matches(bytes) { return value }
        if let value = preparedJournal?.retainedIncoming[name], value.matches(bytes) { return value }
        if let value = preparedJournal?.local[name], value.bytes == bytes { return value }
        return nil
    }

    private func decodedRecord(
        _ bytes: Data, key: LiveTVPortableRecordKey, allowUnpreparedSource: Bool = false
    ) throws -> LiveTVPortableRecord {
        let checked = try validatedRecord(bytes, key: key, allowUnpreparedSource: allowUnpreparedSource)
        if let value = checked.value { return value }
        #if DEBUG
        if Thread.isMainThread { mainThreadSnapshotBodyDecodes += 1 }
        #endif
        return try LiveTVPortableRecord.decode(bytes, key: key)
    }

    private func validatedRecord(
        _ bytes: Data, key: LiveTVPortableRecordKey, allowUnpreparedSource: Bool = false
    ) throws -> ValidatedRecord {
        try ensureCurrentPreparation()
        guard bytes.count <= LiveTVPortableRecord.maximumBytes else {
            LiveTVSyncLimitDiagnostic.record(.recordBytes, observed: bytes.count, maximum: LiveTVPortableRecord.maximumBytes)
            throw LiveTVPortableStateError.tooLarge
        }
        if let cached = cachedRecord(bytes, key: key) {
            guard cached.isValid else { throw LiveTVPortableStateError.invalidRecord }
            return cached
        }
        guard !requiresPreparedJournal || (allowUnpreparedSource && key.kind == .source) else {
            throw PreparationError.preparationRequired
        }
        let value: LiveTVPortableRecord
        do {
            value = try LiveTVPortableRecord.decode(bytes, key: key)
        } catch {
            cacheIncoming(try ValidatedRecord(bytes: bytes, value: nil), key: key)
            throw error
        }
        let checked = try ValidatedRecord(bytes: bytes, value: value)
        cacheIncoming(checked, key: key)
        return checked
    }

    /// Missing preparation must throw before apply can turn a cache miss into a
    /// rejected record or persist a receipt / partially change a local store.
    private func requirePreparedInputs(_ records: [String: Data?]) throws {
        guard requiresPreparedJournal else { return }
        for (name, bytes) in records {
            guard let key = LiveTVPortableRecordKey.parse(name), key.profileID == profileID,
                  let bytes, bytes.count <= LiveTVPortableRecord.maximumBytes else { continue }
            guard cachedRecord(bytes, key: key) != nil else { throw PreparationError.preparationRequired }
        }
    }

    private func ensureCurrentPreparation() throws {
        guard accountEpoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else {
            discardPreparedJournalLocked()
            throw PreparationError.accountChanged
        }
        let fence = coordinator.snapshot()
        guard !fence.writing else { throw PreparationError.journalChanged }
        if preparedJournal?.revision != fence.revision || fence.writing {
            discardPreparedJournalLocked()
        }
        if preparedJournal == nil {
            preparedJournal = PreparedJournal(revision: fence.revision)
        }
    }

    private func discardPreparedJournalLocked() {
        guard let retired = preparedJournal else { return }
        preparedJournal = nil
        Self.releaseOffMain(retired)
    }

    private static func releaseOffMain(_ retired: PreparedJournal) {
        DispatchQueue.global(qos: .utility).async {
            withExtendedLifetime(retired) {}
        }
    }

    private func prepareJournal(
        records inputs: [String: Data?], preparedLibrary: LiveTVPortableLibraryExport?, request: UUID
    ) throws {
        try Task.checkCancellation()
        for _ in 0..<3 {
            try Task.checkCancellation()
            let fence = coordinator.snapshot()
            guard !fence.writing else { continue }
            do {
                var prepared = try preparationSnapshot(request: request, revision: fence.revision)
                if prepared.journal == nil { prepared.journal = try loadJournal() }
                if prepared.observed == nil { prepared.observed = try loadObserved() }
                var incoming: [String: ValidatedRecord] = [:]
                var retained: [String: ValidatedRecord] = [:]
                let storage = LiveTVPortableRecordStorage()
                var total = 0
                var validCount = 0
                var rejectedCount = 0
                for (name, input) in inputs {
                    try Task.checkCancellation()
                    guard let key = LiveTVPortableRecordKey.parse(name), key.profileID == profileID else { continue }
                    // Nil changes are trusted tombstones. Oversized records can
                    // be rejected by byte count at apply's per-record catch site
                    // without retaining them or spending the valid inputs' budget.
                    guard let bytes = input, bytes.count <= LiveTVPortableRecord.maximumBytes else { continue }
                    if prepared.journal?.records[name] == bytes { continue }
                    let entry: ValidatedRecord
                    if let cached = prepared.incoming[name], cached.matches(bytes) {
                        entry = cached
                    } else if let cached = prepared.retainedIncoming[name], cached.matches(bytes) {
                        entry = cached
                    } else if let cached = prepared.local[name], cached.bytes == bytes {
                        entry = cached
                    } else {
                        entry = try autoreleasepool {
                            let value = try? LiveTVPortableRecord.decode(bytes, key: key)
                            try Task.checkCancellation()
                            return try ValidatedRecord(bytes: bytes, value: value)
                        }
                    }
                    total += entry.bytes.count
                    if !entry.isValid { rejectedCount += 1 } else { validCount += 1 }
                    guard total <= Self.maximumInputBytes, validCount <= Self.maximumRecords,
                          rejectedCount <= Self.maximumRecords else {
                        LiveTVSyncLimitDiagnostic.record(.inputBytes, observed: total, maximum: Self.maximumInputBytes)
                        LiveTVSyncLimitDiagnostic.record(.inputRecords, observed: max(validCount, rejectedCount),
                                                          maximum: Self.maximumRecords)
                        throw LiveTVPortableStateError.tooLarge
                    }
                    incoming[name] = try entry.storing(in: storage)
                }
                for previous in [prepared.incoming, prepared.retainedIncoming] {
                    for (name, entry) in previous {
                        try Task.checkCancellation()
                        if entry.isValid, prepared.journal?.records[name] == entry.bytes { continue }
                        if let current = incoming[name],
                           current.hasSamePayload(as: entry) || retained[name] != nil { continue }
                        let fitsCount = !entry.isValid
                            ? rejectedCount < Self.maximumRecords : validCount < Self.maximumRecords
                        guard fitsCount, entry.bytes.count <= Self.maximumInputBytes - total else { continue }
                        let stored = try entry.storing(in: storage)
                        if incoming[name] == nil { incoming[name] = stored }
                        else { retained[name] = stored }
                        total += entry.bytes.count
                        if !entry.isValid { rejectedCount += 1 } else { validCount += 1 }
                    }
                }
                prepared.incoming = incoming
                prepared.retainedIncoming = retained
                prepared.incomingBytes = total
                prepared.storage = storage
                if let preparedLibrary {
                    prepared.snapshotComparisons = try prepareSnapshotComparisons(preparedLibrary, using: prepared)
                }
                if try installPreparation(prepared, request: request) { return }
            } catch {
                try Task.checkCancellation()
                if error is PreparationError { throw error }
                let current = coordinator.snapshot()
                if current.revision != fence.revision || current.writing { continue }
                throw error
            }
        }
        throw PreparationError.journalChanged
    }

    private func prepareSnapshotComparisons(
        _ library: LiveTVPortableLibraryExport, using prepared: PreparedJournal
    ) throws -> [String: PreparedSnapshotComparison] {
        guard library.snapshotRecords.count <= Self.maximumRecords else {
            LiveTVSyncLimitDiagnostic.record(.inputRecords, observed: library.snapshotRecords.count, maximum: Self.maximumRecords)
            throw LiveTVPortableStateError.tooLarge
        }
        guard library.state.definitions.allSatisfy({ $0.profileID == profileID }) else {
            throw LiveTVPortableStateError.wrongProfile
        }
        var comparisons: [String: PreparedSnapshotComparison] = [:]
        for (entityID, candidate) in library.snapshotRecords {
            try Task.checkCancellation()
            let key = key(.snapshot, entityID)
            let name = key.recordName
            var variants: [ValidatedRecord] = []
            if let value = prepared.journal?.decoded[name] {
                variants.append(value)
            }
            variants.append(contentsOf: [
                prepared.incoming[name], prepared.retainedIncoming[name], prepared.local[name]
            ].compactMap { $0 })
            let previous = prepared.snapshotComparisons[entityID]
            var originals: [PreparedSnapshotComparison.Original] = []
            for variant in variants {
                try Task.checkCancellation()
                guard variant.isValid, variant.bytes != candidate.bytes,
                      !originals.contains(where: { $0.bytes == variant.bytes }) else { continue }
                let equivalent: Bool
                if previous?.key == key, previous?.candidateBytes == candidate.bytes,
                   let cached = previous?.equivalence(to: variant.bytes) {
                    equivalent = cached
                } else {
                    equivalent = try autoreleasepool {
                        try LiveTVPortableRecord.decode(variant.bytes, key: key)
                            == LiveTVPortableRecord.decode(candidate.bytes, key: key)
                    }
                }
                originals.append(.init(bytes: variant.bytes, isEquivalent: equivalent))
            }
            comparisons[entityID] = PreparedSnapshotComparison(
                key: key, recordName: name, candidateBytes: candidate.bytes, originals: originals
            )
        }
        return comparisons
    }

    /// Validate the entire comparison plan before capture touches authoritative
    /// stores. Hydration can select either journal bytes or a valid fallback.
    private func captureSnapshotComparisons(
        _ library: LiveTVPortableLibraryExport?, records: [String: Data], fallback: [String: Data]
    ) throws -> [String: PreparedSnapshotComparison] {
        guard let library else { return [:] }
        guard library.state.definitions.allSatisfy({ $0.profileID == profileID }) else {
            throw LiveTVPortableStateError.wrongProfile
        }
        let cachedComparisons = preparedJournal?.snapshotComparisons ?? [:]
        var comparisons = requiresPreparedJournal ? cachedComparisons : [:]
        for (entityID, candidate) in library.snapshotRecords {
            guard let comparison = cachedComparisons[entityID],
                  comparison.key.profileID == profileID, comparison.key.kind == .snapshot,
                  comparison.key.entityID == entityID, comparison.candidateBytes == candidate.bytes else {
                guard !requiresPreparedJournal else { throw PreparationError.preparationRequired }
                continue
            }
            if requiresPreparedJournal {
                if let original = records[comparison.recordName], comparison.equivalence(to: original) == nil {
                    throw PreparationError.preparationRequired
                }
                if let incoming = fallback[comparison.recordName],
                   cachedRecord(incoming, key: comparison.key)?.isValid == true,
                   comparison.equivalence(to: incoming) == nil {
                    throw PreparationError.preparationRequired
                }
            }
            if !requiresPreparedJournal { comparisons[entityID] = comparison }
        }
        return comparisons
    }

    private func beginPreparation() -> UUID {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        preparationID = UUID()
        return preparationID
    }

    private func cancelPreparation(request: UUID) {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        guard preparationID == request else { return }
        preparationID = UUID()
        discardPreparedJournalLocked()
    }

    private func preparationSnapshot(request: UUID, revision: UUID) throws -> PreparedJournal {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        try Task.checkCancellation()
        guard preparationID == request else { throw PreparationError.preparationSuperseded }
        try ensureCurrentPreparation()
        if let preparedJournal, preparedJournal.revision == revision { return preparedJournal }
        return PreparedJournal(revision: revision)
    }

    private func installPreparation(_ prepared: PreparedJournal, request: UUID) throws -> Bool {
        coordinator.operationLock.lock()
        defer { coordinator.operationLock.unlock() }
        try Task.checkCancellation()
        guard preparationID == request else { throw PreparationError.preparationSuperseded }
        guard accountEpoch == LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) else {
            throw PreparationError.accountChanged
        }
        let fence = coordinator.snapshot()
        guard !fence.writing, fence.revision == prepared.revision else { return false }
        discardPreparedJournalLocked()
        preparedJournal = prepared
        return true
    }

    private func readRecords() throws -> [String: Data] {
        try readJournal().records
    }

    private func readRecord(_ key: LiveTVPortableRecordKey) throws -> LiveTVPortableRecord? {
        guard let checked = try readJournal().decoded[key.recordName] else { return nil }
        if let value = checked.value { return value }
        return try LiveTVPortableRecord.decode(checked.bytes, key: key)
    }

    private func readJournal() throws -> Journal {
        try ensureCurrentPreparation()
        if let journal = preparedJournal?.journal { return journal }
        guard !requiresPreparedJournal else { throw PreparationError.preparationRequired }
        let journal = try loadJournal()
        preparedJournal?.journal = journal
        return journal
    }

    /// Called without the operation lock by preparation. A revision fence makes
    /// mixed/partially written snapshots unpublishable, including failed writes.
    private func loadJournal() throws -> Journal {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: directory.path) else { return Journal() }
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension == "record" }
        guard files.count <= Self.maximumRecords else {
            LiveTVSyncLimitDiagnostic.record(.journalRecords, observed: files.count, maximum: Self.maximumRecords)
            throw LiveTVPortableStateError.tooLarge
        }
        var journal = Journal(directoryExists: true)
        let storage = LiveTVPortableRecordStorage()
        var total = 0
        for file in files {
            try Task.checkCancellation()
            let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= LiveTVPortableRecord.maximumBytes * 2 else {
                LiveTVSyncLimitDiagnostic.record(.journalRecordBytes, observed: size, maximum: LiveTVPortableRecord.maximumBytes * 2)
                throw LiveTVPortableStateError.tooLarge
            }
            let (stored, checked, count, legacySizes) = try autoreleasepool {
                let data = try Data(contentsOf: file, options: .alwaysMapped)
                guard data.count <= LiveTVPortableRecord.maximumBytes * 2 else {
                    LiveTVSyncLimitDiagnostic.record(.journalRecordBytes, observed: data.count,
                                                    maximum: LiveTVPortableRecord.maximumBytes * 2)
                    throw LiveTVPortableStateError.tooLarge
                }
                let original = try StoredRecord.decode(data)
                guard let recordKey = LiveTVPortableRecordKey.parse(original.name),
                      recordKey.profileID == profileID,
                      file.deletingPathExtension().lastPathComponent == Self.digest(original.name) else {
                    throw LiveTVPortableStateError.wrongProfile
                }
                let decoded = try LiveTVPortableRecord.decode(original.value, key: recordKey)
                let accountID = decoded.source?.kind == .server ? decoded.source?.accountID
                    : (recordKey.kind == .source && decoded.isDeleted ? original.serverAccountID : nil)
                var stored = StoredRecord(
                    name: original.name, value: original.value,
                    appliedConsentRevision: original.appliedConsentRevision,
                    pendingRemoteFingerprint: original.pendingRemoteFingerprint,
                    localCaptureDigest: original.localCaptureDigest, serverAccountID: accountID
                )
                // Only discount the old Base64 expansion, never arbitrary padding or unknown fields.
                let isLegacy = StoredRecord.isLegacy(data)
                let diskCharge = try stored.readCharge(data)
                let base64Overhead = ((stored.value.count + 2) / 3) * 4 - stored.value.count
                let charge = isLegacy
                    ? min(data.count, max(try stored.writeCharge(packed: false), data.count - base64Overhead))
                    : diskCharge
                guard charge <= Self.maximumJournalBytes - total else {
                    LiveTVSyncLimitDiagnostic.record(.journalBytes, observed: total + charge, maximum: Self.maximumJournalBytes)
                    throw LiveTVPortableStateError.tooLarge
                }
                total += charge
                stored.value = try storage.store(original.value)
                let checked = try ValidatedRecord(bytes: stored.value, value: decoded)
                let migrate = isLegacy || (!StoredRecord.isPacked(data) && checked.packsForJournal)
                let compactSize = migrate ? try stored.writeCharge(packed: checked.packsForJournal) : nil
                return (stored, checked, diskCharge, compactSize.map { (compact: $0, charge: charge) })
            }
            journal.legacySizes[stored.name] = legacySizes
            journal.decoded[stored.name] = checked
            journal.records[stored.name] = stored.value
            journal.stored[stored.name] = stored
            journal.storedCharges[stored.name] = count
        }
        journal.storage = storage
        return journal
    }

    private func referencedSnapshotIDs(in records: [String: Data]) throws -> Set<UUID> {
        var ids = Set<UUID>()
        for (name, bytes) in records {
            guard let key = LiveTVPortableRecordKey.parse(name), key.kind == .library,
                  let definition = try decodedRecord(bytes, key: key).library else { continue }
            ids.formUnion(definition.revisions.map(\.snapshotID))
        }
        return ids
    }

    private func write(
        _ records: [String: Data], appliedNames: Set<String> = [], receivedFingerprints: [String: String] = [:],
        capturedNames: Set<String> = []
    ) throws {
        guard records.count <= Self.maximumRecords else {
            LiveTVSyncLimitDiagnostic.record(.journalRecords, observed: records.count, maximum: Self.maximumRecords)
            throw LiveTVPortableStateError.tooLarge
        }
        var journal = try readJournal()
        let currentConsentRevision = consent.consentRevision
        var updates: [(StoredRecord, ValidatedRecord?, Bool, Int)] = []
        var total = journal.storedCharges.reduce(0) {
            $0 + (records[$1.key] == nil ? $1.value : 0)
        }
        for (name, bytes) in records {
            let old = journal.stored[name]
            let payloadUnchanged = old?.name == name && old?.value == bytes
            let revision = appliedNames.contains(name) ? currentConsentRevision : old?.appliedConsentRevision
            let pending = receivedFingerprints[name] ?? (
                appliedNames.contains(name) || !payloadUnchanged ? nil : old?.pendingRemoteFingerprint
            )
            let captureDigest = capturedNames.contains(name) ? Data(SHA256.hash(data: bytes))
                : (appliedNames.contains(name) ? nil : old?.localCaptureDigest)
            var accountID = old?.serverAccountID
            if !payloadUnchanged, let key = LiveTVPortableRecordKey.parse(name), key.kind == .source {
                let record = try decodedRecord(bytes, key: key)
                accountID = record.source?.kind == .server ? record.source?.accountID
                    : (record.isDeleted ? accountID : nil)
            }
            let stored = StoredRecord(
                name: name, value: bytes, appliedConsentRevision: revision, pendingRemoteFingerprint: pending,
                localCaptureDigest: captureDigest, serverAccountID: accountID
            )
            if payloadUnchanged, old?.appliedConsentRevision == revision,
               old?.pendingRemoteFingerprint == pending, old?.localCaptureDigest == captureDigest,
               old?.serverAccountID == accountID,
               let size = journal.legacySizes[name]?.compact ?? journal.storedCharges[name] {
                guard size <= Self.maximumJournalBytes - total else {
                    LiveTVSyncLimitDiagnostic.record(.journalBytes, observed: total + size, maximum: Self.maximumJournalBytes)
                    throw LiveTVPortableStateError.tooLarge
                }
                total += size
                if journal.legacySizes[name] != nil {
                    guard let checked = journal.decoded[name] else { throw LiveTVPortableStateError.invalidRecord }
                    updates.append((stored, nil, checked.packsForJournal, size))
                }
                continue
            }
            guard let key = LiveTVPortableRecordKey.parse(name), key.profileID == profileID else {
                throw LiveTVPortableStateError.wrongProfile
            }
            let value: ValidatedRecord?
            if payloadUnchanged { value = nil }
            else { value = try validatedRecord(bytes, key: key) }
            guard let checked = value ?? journal.decoded[name] else { throw LiveTVPortableStateError.invalidRecord }
            let byteCount = try stored.writeCharge(packed: checked.packsForJournal)
            guard byteCount <= LiveTVPortableRecord.maximumBytes * 2,
                  byteCount <= Self.maximumJournalBytes - total else {
                LiveTVSyncLimitDiagnostic.record(.journalRecordBytes, observed: byteCount, maximum: LiveTVPortableRecord.maximumBytes * 2)
                LiveTVSyncLimitDiagnostic.record(.journalBytes, observed: total + byteCount, maximum: Self.maximumJournalBytes)
                throw LiveTVPortableStateError.tooLarge
            }
            total += byteCount
            updates.append((stored, value, checked.packsForJournal, byteCount))
        }
        guard !updates.isEmpty || !journal.directoryExists else { return }
        let changesPayload = updates.contains { $0.1 != nil }
        try mutateJournal {
            if stagedWrites != nil { stagedDirectoryCreation = true }
            else { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
            var immediate: [(URL, JournalWrite)] = []
            for (stored, _, packed, size) in updates {
                let url = directory.appendingPathComponent(Self.digest(stored.name)).appendingPathExtension("record")
                let oldSize = journal.storedCharges[stored.name] ?? 0
                let oldCharge = journal.legacySizes[stored.name]?.charge ?? oldSize
                let write = JournalWrite.record(stored, packed: packed, size: size, oldSize: oldSize, oldCharge: oldCharge)
                if case let .record(_, _, _, diskSize, diskCharge) = stagedWrites?[url] {
                    // Coalesce receipt and payload changes against the original disk state.
                    stagedWrites?[url] = .record(stored, packed: packed, size: size, oldSize: diskSize, oldCharge: diskCharge)
                } else if stagedWrites != nil {
                    stagedWrites?[url] = write
                } else {
                    immediate.append((url, write))
                }
            }
            for order in JournalWrite.Order.allCases {
                for (url, write) in immediate where write.writeOrder == order {
                    try autoreleasepool { try writeFile(write.encoded(), url) }
                }
            }
            for (stored, value, _, byteCount) in updates {
                journal.stored[stored.name] = stored
                journal.storedCharges[stored.name] = byteCount
                journal.legacySizes[stored.name] = nil
                // Receipt-only updates must not copy the shared payload dictionaries.
                if let value {
                    journal.records[stored.name] = stored.value
                    journal.decoded[stored.name] = value
                }
            }
            journal.directoryExists = true
            if let revision = preparedJournal?.revision {
                let retired = PreparedJournal(
                    revision: revision, journal: preparedJournal?.journal,
                    local: changesPayload ? (preparedJournal?.local ?? [:]) : [:]
                )
                preparedJournal?.journal = journal
                if changesPayload {
                    preparedJournal?.local = [:]
                    preparedJournal?.localBytes = 0
                }
                Self.releaseOffMain(retired)
            }
        }
    }

    private func readObserved() throws -> ObservedLocal {
        try ensureCurrentPreparation()
        if let observed = preparedJournal?.observed { return observed }
        guard !requiresPreparedJournal else { throw PreparationError.preparationRequired }
        let observed = try loadObserved()
        preparedJournal?.observed = observed
        return observed
    }

    private func loadObserved() throws -> ObservedLocal {
        try Task.checkCancellation()
        let url = directory.appendingPathComponent("observed-local.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return ObservedLocal() }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
        guard size <= 2 * 1_024 * 1_024 else {
            LiveTVSyncLimitDiagnostic.record(.observedStateBytes, observed: size, maximum: 2 * 1_024 * 1_024)
            throw LiveTVPortableStateError.tooLarge
        }
        let data = try Data(contentsOf: url)
        guard data.count <= 2 * 1_024 * 1_024 else {
            LiveTVSyncLimitDiagnostic.record(.observedStateBytes, observed: data.count, maximum: 2 * 1_024 * 1_024)
            throw LiveTVPortableStateError.tooLarge
        }
        return try JSONDecoder().decode(ObservedLocal.self, from: data)
    }

    private func writeObserved(_ observed: ObservedLocal) throws {
        guard preparedJournal?.observed != observed else { return }
        let data = try JSONEncoder().encode(observed)
        guard data.count <= 2 * 1_024 * 1_024 else {
            LiveTVSyncLimitDiagnostic.record(.observedStateBytes, observed: data.count, maximum: 2 * 1_024 * 1_024)
            throw LiveTVPortableStateError.tooLarge
        }
        try mutateJournal {
            try writeJournalFile(data, to: directory.appendingPathComponent("observed-local.json"))
            preparedJournal?.observed = observed
        }
    }

    private func mutateJournal(_ operation: () throws -> Void) throws {
        let revision = coordinator.beginWrite()
        do {
            try operation()
            coordinator.endWrite()
            preparedJournal?.revision = revision
        } catch {
            coordinator.endWrite()
            discardPreparedJournalLocked()
            throw error
        }
    }

    private func invalidateAfterFailedOperation() {
        _ = coordinator.beginWrite()
        coordinator.endWrite()
        discardPreparedJournalLocked()
    }

    private static func capturedIdentityHint(
        id: String, local: LiveTVPortableChannelIdentityHint?, previous: LiveTVPortableChannelIdentityHint?,
        observed: ObservedLocal
    ) -> LiveTVPortableChannelIdentityHint? {
        guard !observed.pendingIdentityIDs.contains(id), let local else { return previous }
        // An unchanged downloaded catalog must not echo an explicitly removed
        // association back into sync. Different evidence may establish a new one.
        guard observed.clearedIdentityHintFingerprints?[id] != hintFingerprint(local) else { return previous }
        return local
    }

    private static func hintFingerprint(_ hint: LiveTVPortableChannelIdentityHint) -> String {
        digest(hint.sourceID + "\u{1F}" + hint.nativeID)
    }

    private static func serverRecord(_ source: LiveTVServerSource?) -> LiveTVPortableRecord {
        guard let source else { return .init(isDeleted: true) }
        return .init(source: .init(
            kind: .server, name: source.name, isEnabled: source.isEnabled, accountID: source.accountID
        ))
    }

    private static func digest(_ value: String) -> String {
        digest(Data(value.utf8))
    }

    private static func digest(_ value: Data) -> String {
        DigestHex.encode(SHA256.hash(data: value))
    }
}
