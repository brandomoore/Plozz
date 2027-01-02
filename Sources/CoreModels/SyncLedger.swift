import CryptoKit
import Foundation

// MARK: - SyncLedger — the V3 sync core (pure, CloudKit-free)

public typealias SyncRecordID = String

/// A present key with a nil value means delete locally. An absent key leaves the record untouched.
public typealias SyncLocalChanges = [SyncRecordID: Data?]

// MARK: - Ledger entry

public struct SyncLedgerEntry: Codable, Hashable, Sendable {
    public var syncedValue: Data?
    public var syncedEditedAt: Int64
    public var systemFields: Data?
    public var localValue: Data
    public var localCaptureDigest: Data?
    public var editedAt: Int64
    public var dirty: Bool
    public var pendingDelete: Bool
    public var wasSynced: Bool
    public var resyncSeen: Bool

    public init(
        syncedValue: Data?, syncedEditedAt: Int64, systemFields: Data?,
        localValue: Data, editedAt: Int64, dirty: Bool,
        pendingDelete: Bool = false, wasSynced: Bool = false, resyncSeen: Bool = false,
        localCaptureDigest: Data? = nil
    ) {
        self.syncedValue = syncedValue
        self.syncedEditedAt = syncedEditedAt
        self.systemFields = systemFields
        self.localValue = localValue
        self.localCaptureDigest = localCaptureDigest
        self.editedAt = editedAt
        self.dirty = dirty
        self.pendingDelete = pendingDelete
        self.wasSynced = wasSynced
        self.resyncSeen = resyncSeen
    }
}

// MARK: - Plans

public struct SyncUpload: Equatable, Sendable {
    public let recordName: SyncRecordID
    public let value: Data
    public let editedAt: Int64
    public let systemFields: Data?
    public init(recordName: SyncRecordID, value: Data, editedAt: Int64, systemFields: Data?) {
        self.recordName = recordName; self.value = value
        self.editedAt = editedAt; self.systemFields = systemFields
    }
}

public struct SyncPushPlan: Equatable, Sendable {
    public var uploads: [SyncUpload]
    public var deletes: [SyncRecordID]
    public var refusedDeletions: [SyncRecordID]
    public var isEmpty: Bool { uploads.isEmpty && deletes.isEmpty }
    public init(uploads: [SyncUpload] = [], deletes: [SyncRecordID] = [], refusedDeletions: [SyncRecordID] = []) {
        self.uploads = uploads; self.deletes = deletes; self.refusedDeletions = refusedDeletions
    }
}

public struct SyncRemoteRecord: Equatable, Sendable {
    public let recordName: SyncRecordID
    public let value: Data
    public let editedAt: Int64
    public let systemFields: Data
    public init(recordName: SyncRecordID, value: Data, editedAt: Int64, systemFields: Data) {
        self.recordName = recordName; self.value = value
        self.editedAt = editedAt; self.systemFields = systemFields
    }
}

// MARK: - The ledger

public struct SyncLedger: Codable, Hashable, Sendable {
    public private(set) var entries: [SyncRecordID: SyncLedgerEntry]
    private var clock: Int64
    private var resyncing: Bool
    /// If the revision changes while capture is suspended, recapture before reconciling or
    /// stale local bytes can overwrite a peer's edit.
    public private(set) var remoteRevision: Int = 0

    public init() { self.entries = [:]; self.clock = 0; self.resyncing = false }

    public struct Checkpoint: Codable, Sendable {
        fileprivate let clock: Int64
    }

    public var checkpoint: Checkpoint { Checkpoint(clock: clock) }

    public init(checkpoint: Checkpoint, entries: [SyncRecordID: SyncLedgerEntry]) {
        self.entries = entries
        clock = checkpoint.clock
        resyncing = false
    }

    private mutating func bumpRemoteRevision() { remoteRevision &+= 1 }

    enum CodingKeys: String, CodingKey { case entries, clock }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decode([SyncRecordID: SyncLedgerEntry].self, forKey: .entries)
        clock = try c.decode(Int64.self, forKey: .clock)
        resyncing = false
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(entries, forKey: .entries)
        try c.encode(clock, forKey: .clock)
    }

    public func hasSamePersistedState(as other: SyncLedger) -> Bool {
        clock == other.clock && entries == other.entries
    }

    public var count: Int { entries.values.filter { !$0.pendingDelete }.count }

    /// Without a confirmed baseline, publishing after a failed fetch can stamp local values as
    /// new edits and overwrite peers.
    public var hasServerBaseline: Bool {
        entries.values.contains { $0.syncedValue != nil }
    }

    package func inventoryFetchCandidates(serverEdits: [SyncRecordID: Int64]) -> Set<SyncRecordID> {
        Set(serverEdits.compactMap { name, editedAt in
            needsInventoryUpdate(name, editedAt: editedAt) ? name : nil
        })
    }

    package func inventoryUpdates(_ fetched: [SyncRemoteRecord], since baseline: SyncLedger) -> [SyncRemoteRecord] {
        fetched.filter {
            entries[$0.recordName]?.syncedEditedAt == baseline.entries[$0.recordName]?.syncedEditedAt
                && needsInventoryUpdate($0.recordName, editedAt: $0.editedAt)
        }
    }

    private func needsInventoryUpdate(_ name: SyncRecordID, editedAt: Int64) -> Bool {
        guard !resyncing else { return false }
        guard let local = entries[name] else { return true }
        return !local.pendingDelete && !local.dirty && local.syncedValue != nil && editedAt > local.syncedEditedAt
    }

    public func inventoryDeletionCandidates(
        serverNames: Set<SyncRecordID>
    ) -> [SyncRecordID: SyncLedgerEntry] {
        guard !resyncing else { return [:] }
        return entries.filter { name, entry in
            !serverNames.contains(name) && entry.syncedValue != nil
                && entry.syncedValue == entry.localValue && !entry.dirty && !entry.pendingDelete
        }
    }

    public mutating func applyInventoryDeletions(
        confirmedDeleted: Set<SyncRecordID>,
        candidates: [SyncRecordID: SyncLedgerEntry],
        now: Int64
    ) -> SyncLocalChanges {
        guard !resyncing else { return [:] }
        let deleted = confirmedDeleted.filter { name in
            guard let current = entries[name], var original = candidates[name],
                  !current.dirty, !current.pendingDelete,
                  current.syncedValue != nil, current.syncedValue == current.localValue else { return false }
            original.localCaptureDigest = current.localCaptureDigest
            return current == original
        }
        guard !deleted.isEmpty else { return [:] }
        return applyFetched(saved: [], deleted: deleted.sorted(), now: now)
    }

    public func syncedValues() -> [SyncRecordID: Data] {
        var out: [SyncRecordID: Data] = [:]
        for (name, entry) in entries where !entry.pendingDelete {
            out[name] = entry.syncedValue ?? entry.localValue
        }
        return out
    }

    private mutating func tick(_ now: Int64) -> Int64 { clock = max(now, clock + 1); return clock }
    private mutating func observe(_ remote: Int64) { clock = max(clock, remote) }

    public mutating func discardPendingEdits(excluding participates: (SyncRecordID) -> Bool) {
        for (name, var entry) in entries where (entry.dirty || entry.pendingDelete) && !participates(name) {
            if let value = entry.syncedValue {
                entry.localValue = value
                entry.editedAt = entry.syncedEditedAt
                entry.dirty = false
                entry.pendingDelete = false
                entry.localCaptureDigest = nil
                entries[name] = entry
            } else {
                entries[name] = nil
            }
            bumpRemoteRevision()
        }
    }

    /// A category joining sync has no local authority, so the verified server state wins even
    /// with a lower edit clock.
    public mutating func adoptVerifiedBaseline(saved: [SyncRemoteRecord], deleted: Set<SyncRecordID>, now: Int64) {
        for record in saved { entries[record.recordName] = nil }
        _ = applyFetched(saved: saved, deleted: Array(deleted), now: now)
    }

    // MARK: Local reconcile

    /// Only a fully hydrated snapshot can authorize inferred deletions. Missing entries during
    /// loading can otherwise erase records on every device.
    public mutating func reconcileLocal(
        desired: [SyncRecordID: Data], now: Int64, synthesizeDeletions: Bool = true,
        participates: (SyncRecordID) -> Bool = { _ in true }
    ) -> SyncPushPlan {
        var plan = SyncPushPlan()

        for (name, value) in desired where participates(name) {
            if var entry = entries[name] {
                entry.localCaptureDigest = Data(SHA256.hash(data: value))
                if entry.pendingDelete {
                    entry.pendingDelete = false
                    entry.localValue = value
                    entry.editedAt = tick(now)
                    entry.dirty = true
                    plan.uploads.append(SyncUpload(recordName: name, value: value,
                                                   editedAt: entry.editedAt, systemFields: entry.systemFields))
                } else if entry.syncedValue != value {
                    if entry.localValue != value { entry.editedAt = tick(now) }
                    entry.localValue = value
                    entry.dirty = true
                    plan.uploads.append(SyncUpload(recordName: name, value: value,
                                                   editedAt: entry.editedAt, systemFields: entry.systemFields))
                } else if entry.localValue != value || entry.dirty {
                    entry.localValue = value; entry.dirty = false
                }
                entries[name] = entry
            } else {
                let stamp = tick(now)
                entries[name] = SyncLedgerEntry(
                    syncedValue: nil, syncedEditedAt: 0, systemFields: nil,
                    localValue: value, editedAt: stamp, dirty: true,
                    localCaptureDigest: Data(SHA256.hash(data: value)))
                plan.uploads.append(SyncUpload(recordName: name, value: value, editedAt: stamp, systemFields: nil))
            }
        }

        let serverBacked = entries.values.contains { $0.syncedValue != nil && !$0.pendingDelete }
        let deletionsSafe = synthesizeDeletions && !(desired.isEmpty && serverBacked)
        for (name, var entry) in entries where desired[name] == nil && !entry.pendingDelete && participates(name) {
            if !deletionsSafe {
                plan.refusedDeletions.append(name)
                continue
            }
            if entry.syncedValue == nil && !entry.dirty {
                entries[name] = nil
            } else {
                entry.pendingDelete = true
                entry.dirty = false
                entries[name] = entry
                plan.deletes.append(name)
            }
        }

        plan.uploads.sort { $0.recordName < $1.recordName }
        plan.deletes.sort()
        plan.refusedDeletions.sort()
        return plan
    }

    // MARK: Apply fetched changes (server → local, exact)

    public mutating func applyFetched(
        saved: [SyncRemoteRecord], deleted: [SyncRecordID], now: Int64
    ) -> SyncLocalChanges {
        var changes: SyncLocalChanges = [:]
        bumpRemoteRevision()

        for remote in saved {
            observe(remote.editedAt)

            guard var entry = entries[remote.recordName] else {
                entries[remote.recordName] = SyncLedgerEntry(
                    syncedValue: remote.value, syncedEditedAt: remote.editedAt,
                    systemFields: remote.systemFields, localValue: remote.value,
                    editedAt: remote.editedAt, dirty: false,
                    wasSynced: false, resyncSeen: resyncing)
                changes.updateValue(remote.value, forKey: remote.recordName)
                continue
            }
            if resyncing { entry.resyncSeen = true }

            if entry.pendingDelete {
                entry.systemFields = remote.systemFields
                entries[remote.recordName] = entry
                continue
            }

            entry.systemFields = remote.systemFields
            if !entry.dirty {
                if entry.syncedValue != nil,
                   entry.localValue != remote.value,
                   !Self.remoteWins(local: entry, remoteEditedAt: remote.editedAt, remoteValue: remote.value) {
                    entries[remote.recordName] = entry
                    continue
                }
                if entry.localValue != remote.value { changes.updateValue(remote.value, forKey: remote.recordName) }
                entry.syncedValue = remote.value; entry.syncedEditedAt = remote.editedAt
                entry.localValue = remote.value; entry.editedAt = remote.editedAt
                entries[remote.recordName] = entry
            } else if Self.remoteWins(local: entry, remoteEditedAt: remote.editedAt, remoteValue: remote.value) {
                if entry.localValue != remote.value { changes.updateValue(remote.value, forKey: remote.recordName) }
                entry.syncedValue = remote.value; entry.syncedEditedAt = remote.editedAt
                entry.localValue = remote.value; entry.editedAt = remote.editedAt; entry.dirty = false
                entries[remote.recordName] = entry
            } else {
                entry.syncedValue = remote.value; entry.syncedEditedAt = remote.editedAt
                entries[remote.recordName] = entry
            }
        }

        for name in deleted {
            guard entries[name] != nil else { continue }
            entries[name] = nil
            changes.updateValue(nil, forKey: name)
        }

        return changes
    }

    // MARK: Send outcomes

    /// A revert to the old baseline during an in-flight save is itself a pending edit once the
    /// server accepts the sent value.
    public mutating func applySendSuccess(
        recordName: SyncRecordID, savedValue: Data, savedEditedAt: Int64, systemFields: Data
    ) {
        guard var entry = entries[recordName], !entry.pendingDelete else { return }
        entry.systemFields = systemFields
        entry.syncedValue = savedValue
        entry.syncedEditedAt = savedEditedAt
        entry.dirty = (entry.localValue != savedValue)
        entries[recordName] = entry
    }

    public mutating func applySendConflict(_ server: SyncRemoteRecord, now: Int64) -> (SyncRecordID, Data?)? {
        observe(server.editedAt)
        bumpRemoteRevision()
        guard var entry = entries[server.recordName], !entry.pendingDelete else { return nil }
        entry.systemFields = server.systemFields
        entry.syncedValue = server.value
        entry.syncedEditedAt = server.editedAt
        if Self.remoteWins(local: entry, remoteEditedAt: server.editedAt, remoteValue: server.value) {
            let change: Data? = entry.localValue == server.value ? nil : server.value
            entry.localValue = server.value; entry.editedAt = server.editedAt; entry.dirty = false
            entries[server.recordName] = entry
            return change.map { (server.recordName, $0) }
        } else {
            entry.dirty = true
            entries[server.recordName] = entry
            return nil
        }
    }

    public mutating func applyDeleteSuccess(_ recordName: SyncRecordID) {
        if entries[recordName]?.pendingDelete == true { entries[recordName] = nil }
    }

    @discardableResult
    public mutating func applyRemoteDeletion(_ recordName: SyncRecordID) -> Bool {
        guard let entry = entries[recordName] else { return false }
        entries[recordName] = nil
        return !entry.pendingDelete
    }

    public mutating func clearServerRecord(_ recordName: SyncRecordID) {
        guard var entry = entries[recordName] else { return }
        entry.systemFields = nil; entry.syncedValue = nil; entry.syncedEditedAt = 0
        entries[recordName] = entry
    }

    public func pendingUploads() -> [SyncUpload] {
        entries
            .filter { $0.value.dirty && !$0.value.pendingDelete }
            .map { SyncUpload(recordName: $0.key, value: $0.value.localValue,
                              editedAt: $0.value.editedAt, systemFields: $0.value.systemFields) }
            .sorted { $0.recordName < $1.recordName }
    }

    public func pendingDeletes() -> [SyncRecordID] {
        entries.filter { $0.value.pendingDelete }.map(\.key).sorted()
    }

    // MARK: Full-resync lifecycle (token reset / redownload)

    public mutating func beginFullResync() {
        resyncing = true
        bumpRemoteRevision()
        for (name, var entry) in entries {
            entry.wasSynced = (entry.syncedValue != nil)
            entry.resyncSeen = false
            entry.syncedValue = nil
            entry.syncedEditedAt = 0
            entry.systemFields = nil
            entries[name] = entry
        }
    }

    /// CloudKit can omit recent writes from a full fetch. Confirm each missing record
    /// individually before treating it as deleted.
    public func resyncDeletionCandidates() -> [SyncRecordID] {
        entries.compactMap { name, entry in
            (entry.wasSynced && !entry.resyncSeen && !entry.dirty && !entry.pendingDelete)
                ? name : nil
        }
    }

    public mutating func endFullResync(confirmedDeleted: Set<SyncRecordID> = []) -> SyncLocalChanges {
        var changes: SyncLocalChanges = [:]
        bumpRemoteRevision()
        for (name, var entry) in entries {
            if entry.wasSynced && !entry.resyncSeen && !entry.dirty && !entry.pendingDelete {
                if confirmedDeleted.contains(name) {
                    entries[name] = nil
                    changes.updateValue(nil, forKey: name)
                    continue
                }
                entry.dirty = true
                entry.wasSynced = false; entry.resyncSeen = false
                entries[name] = entry
            } else {
                entry.wasSynced = false; entry.resyncSeen = false
                entries[name] = entry
            }
        }
        resyncing = false
        return changes
    }

    public mutating func abortFullResync() {
        bumpRemoteRevision()
        for (name, var entry) in entries {
            if entry.wasSynced && !entry.resyncSeen && !entry.pendingDelete {
                entry.dirty = true
            }
            entry.wasSynced = false
            entry.resyncSeen = false
            entries[name] = entry
        }
        resyncing = false
    }

    // MARK: Conflict rule

    private static func remoteWins(local: SyncLedgerEntry, remoteEditedAt: Int64, remoteValue: Data) -> Bool {
        if remoteEditedAt != local.editedAt { return remoteEditedAt > local.editedAt }
        return lexicographicallyGreater(remoteValue, local.localValue)
    }

    private static func lexicographicallyGreater(_ a: Data, _ b: Data) -> Bool {
        let n = min(a.count, b.count)
        var i = 0
        while i < n {
            let ai = a[a.index(a.startIndex, offsetBy: i)]
            let bi = b[b.index(b.startIndex, offsetBy: i)]
            if ai != bi { return ai > bi }
            i += 1
        }
        return a.count > b.count
    }
}
