import CoreModels
import CoreNetworking
import CryptoKit
import FeatureLiveTVCore
import Foundation
import Observation

@MainActor
@Observable
public final class LiveTVSourceSyncBridge {
    public enum Status: Equatable { case ready, pendingFiles(Int), unavailable }
    public private(set) var statuses: [String: Status] = [:]
    @ObservationIgnored private let profiles: ProfilesModel
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let store: @MainActor (String) -> any LiveTVSourcesStoring
    @ObservationIgnored private let cache: @MainActor (String) throws -> LiveTVIndexedCache
    @ObservationIgnored private var busy = false
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var latestSequence: UInt64 = 0
    @ObservationIgnored private let transferPreparation = LiveTVSourceTransferPreparation()

    private struct Authority: Equatable {
        let root: String?
        let participation: String
    }

    private var authority: Authority {
        Authority(root: profiles.rootNamespaceOwnerID,
                  participation: SyncSetupFeatureFlag(defaults: defaults).participationEpoch)
    }

    public init(
        profiles: ProfilesModel, defaults: UserDefaults = .standard,
        store: @escaping @MainActor (String) -> any LiveTVSourcesStoring,
        cache: @escaping @MainActor (String) throws -> LiveTVIndexedCache
    ) {
        self.profiles = profiles
        self.defaults = defaults
        self.store = store
        self.cache = cache
    }

    public func capture(_ snapshot: SyncChannelSnapshot) async throws -> [SyncRecordID: Data] {
        let admitted = authority
        await begin()
        defer { end() }
        try admit(snapshot)
        let sources = try await transferPreparation.sourceRecords(in: snapshot)
        var result = snapshot.records
        let removed = try removedProfiles()
        if !removed.isEmpty {
            for name in result.keys {
                guard let key = LiveTVPortableRecordKey.parse(name), removed.contains(key.profileID) else { continue }
                if key.kind == .source { result[name] = try LiveTVSourceSyncManifest(source: nil).canonicalData() }
                else if key.kind == .snapshot { result[name] = nil }
            }
        }
        let profileIDs = profiles.profiles.map(\.id)
        for id in profileIDs where !removed.contains(id) {
            do {
                let (pending, original) = try await applyProfile(
                    id, records: sources[id] ?? [], snapshot: snapshot, admitted: admitted
                )
                try check(id, snapshot: snapshot, admitted: admitted)
                var updated = original
                var checkpoint = original.syncCheckpoint ?? .init(profileID: id, accountEpoch: snapshot.authority)
                let present = Set(original.playlists.map(\.id))
                for source in original.playlists {
                    let name = key(id, .source, source.id)
                    let fingerprint = try LiveTVSourceSyncManifest.sourceDigest(source)
                    if checkpoint.observed[source.id] == fingerprint,
                       checkpoint.pendingCaptures[source.id] == nil, result[name] != nil { continue }
                    var file: LiveTVSourceSyncManifest.File?
                    if let fileID = source.importedPlaylistID {
                        let transfer = try await cache(id).exportImportedPlaylist(id: fileID)
                        try check(id, snapshot: snapshot, admitted: admitted)
                        guard try load(id) == original else { throw CancellationError() }
                        file = .init(transfer)
                        removeChunks(sourceID: source.id, profileID: id, records: &result)
                        for (index, chunk) in transfer.chunks.enumerated() {
                            result[key(id, .snapshot, source.id + ".\(index)")] = chunk
                        }
                    }
                    let manifest = LiveTVSourceSyncManifest(source: source, file: file)
                    let bytes = try manifest.canonicalData()
                    result[name] = bytes
                    checkpoint.observed[source.id] = fingerprint
                    checkpoint.pendingCaptures[source.id] = Data(SHA256.hash(data: bytes))
                    checkpoint.importedFiles[source.id] = try manifest.fileFingerprint()
                }
                for sourceID in checkpoint.observed.keys where !present.contains(sourceID) {
                    let name = key(id, .source, sourceID)
                    let bytes = try LiveTVSourceSyncManifest(source: nil).canonicalData()
                    if result[name] != bytes || checkpoint.pendingCaptures[sourceID] != nil {
                        checkpoint.pendingCaptures[sourceID] = Data(SHA256.hash(data: bytes))
                    }
                    result[name] = bytes
                    removeChunks(sourceID: sourceID, profileID: id, records: &result)
                    checkpoint.observed[sourceID] = Data()
                    checkpoint.importedFiles[sourceID] = nil
                }
                guard result.values.reduce(0, { $0 + $1.count }) <= 256 * 1_024 * 1_024 else {
                    throw LiveTVPortableStateError.tooLarge
                }
                updated.syncCheckpoint = checkpoint
                if updated == original {
                    guard try await store(id).readForSync() == original else { throw CancellationError() }
                }
                try check(id, snapshot: snapshot, admitted: admitted)
                if updated != original { try save(updated, replacing: original, profileID: id) }
                statuses[id] = pending > 0 ? .pendingFiles(pending) : .ready
            } catch {
                if error is CancellationError { throw error }
                try check(id, snapshot: snapshot, admitted: admitted)
                statuses[id] = .unavailable
                PlozzLog.sync.error("Live TV source capture unavailable (code \((error as NSError).code))")
                throw error
            }
        }
        guard !Task.isCancelled, snapshot.authority == epoch, SyncSetupFeatureFlag(defaults: defaults).allowsAutomaticSync,
              authority == admitted, profiles.profiles.map(\.id) == profileIDs,
              try removedProfiles() == removed else { throw CancellationError() }
        return result
    }

    public func apply(_ snapshot: SyncChannelSnapshot) async {
        let admitted = authority
        await begin()
        defer { end() }
        do {
            try admit(snapshot)
            let sources = try await transferPreparation.sourceRecords(in: snapshot)
            let removed = try removedProfiles()
            for profile in profiles.profiles where !removed.contains(profile.id) {
                do {
                    let (pending, _) = try await applyProfile(
                        profile.id, records: sources[profile.id] ?? [], snapshot: snapshot, admitted: admitted
                    )
                    try check(profile.id, snapshot: snapshot, admitted: admitted)
                    statuses[profile.id] = pending > 0 ? .pendingFiles(pending) : .ready
                } catch {
                    if error is CancellationError { throw error }
                    try check(profile.id, snapshot: snapshot, admitted: admitted)
                    statuses[profile.id] = .unavailable
                    PlozzLog.sync.error("Live TV source apply unavailable (code \((error as NSError).code))")
                }
            }
        } catch {
            if !(error is CancellationError) { PlozzLog.sync.error("Live TV source snapshot unavailable") }
        }
    }

    private typealias SourceRecord = (name: String, key: LiveTVPortableRecordKey)

    private func applyProfile(
        _ profileID: String, records: [SourceRecord], snapshot: SyncChannelSnapshot, admitted: Authority
    ) async throws -> (pending: Int, configuration: LiveTVSourcesConfiguration) {
        try check(profileID, snapshot: snapshot, admitted: admitted)
        let loaded = try await store(profileID).readForSync()
        try check(profileID, snapshot: snapshot, admitted: admitted)
        let original = try configuration(loaded, profileID: profileID, epoch: snapshot.authority)
        var updated = original
        var checkpoint = original.syncCheckpoint ?? .init(profileID: profileID, accountEpoch: snapshot.authority)
        var pending = 0
        for (name, record) in records {
            let manifest: LiveTVSourceSyncManifest
            if let bytes = snapshot.records[name] {
                guard bytes.count <= 512 * 1_024 else { throw LiveTVPortableStateError.tooLarge }
                manifest = try JSONDecoder().decode(LiveTVSourceSyncManifest.self, from: bytes)
            } else {
                manifest = LiveTVSourceSyncManifest(source: nil)
            }
            try manifest.validate(id: record.entityID)
            let local = original.playlists.first { $0.id == record.entityID }
            let localDigest = try LiveTVSourceSyncManifest.sourceDigest(local)
            if let observed = checkpoint.observed[record.entityID] {
                if localDigest != observed { continue }
            } else if let local, local != manifest.source {
                continue
            }
            if let captured = checkpoint.pendingCaptures[record.entityID],
               snapshot.localCaptureDigests[name] != captured { continue }
            if let source = manifest.source, let id = source.importedPlaylistID, let file = manifest.file {
                let fingerprint = try manifest.fileFingerprint()
                let storage = try cache(profileID)
                let exists = try await storage.hasImportedPlaylist(id: id)
                try check(profileID, snapshot: snapshot, admitted: admitted)
                guard try load(profileID) == original else { throw CancellationError() }
                if !exists || checkpoint.importedFiles[source.id] != fingerprint {
                    var chunks: [Data] = []
                    for index in 0..<file.chunks {
                        guard let chunk = snapshot.records[key(profileID, .snapshot, source.id + ".\(index)")] else { break }
                        chunks.append(chunk)
                    }
                    guard chunks.count == file.chunks else { pending += 1; continue }
                    let transfer = try await transferPreparation.prepare(chunks: chunks, baseURL: file.baseURL)
                    try check(profileID, snapshot: snapshot, admitted: admitted)
                    guard try load(profileID) == original else { throw CancellationError() }
                    guard transfer.byteCount == file.bytes, transfer.digest == file.digest else {
                        throw LiveTVPortableStateError.invalidRecord
                    }
                    try await storage.restoreSyncedImportedPlaylist(transfer, id: id)
                    try check(profileID, snapshot: snapshot, admitted: admitted)
                    guard try load(profileID) == original else { throw CancellationError() }
                }
                checkpoint.importedFiles[source.id] = fingerprint
            }
            if let source = manifest.source {
                if let index = updated.playlists.firstIndex(where: { $0.id == source.id }) {
                    updated.playlists[index] = source
                } else {
                    updated.playlists.append(source)
                }
            } else {
                updated.playlists.removeAll { $0.id == record.entityID }
                checkpoint.importedFiles[record.entityID] = nil
            }
            checkpoint.observed[record.entityID] = try LiveTVSourceSyncManifest.sourceDigest(manifest.source)
            checkpoint.pendingCaptures[record.entityID] = nil
            if local == nil, manifest.source != nil { checkpoint.receivedSourceIDs.insert(record.entityID) }
        }
        updated.syncCheckpoint = checkpoint
        try updated.validate()
        try check(profileID, snapshot: snapshot, admitted: admitted)
        if updated != original {
            try save(updated, replacing: original, profileID: profileID)
            NotificationCenter.default.post(name: .plozzLiveTVPortableStateDidApply, object: profileID)
        }
        return (pending, updated)
    }

    public func removeProfile(_ id: String) throws {
        var removed = try removedProfiles()
        removed.insert(id)
        defaults.set(removed.sorted(), forKey: removedKey)
        statuses[id] = nil
    }

    public func accountDidChange() {
        latestSequence = 0
        statuses = [:]
        for profile in profiles.profiles {
            do { _ = try configuration(load(profile.id), profileID: profile.id, epoch: epoch) }
            catch {
                statuses[profile.id] = .unavailable
                PlozzLog.sync.error("Live TV sources remain quarantined after account change")
            }
        }
    }

    private func configuration(
        _ loaded: LiveTVSourcesConfiguration, profileID id: String, epoch: String
    ) throws -> LiveTVSourcesConfiguration {
        var result = loaded
        if let previous = result.syncCheckpoint,
           previous.accountEpoch != epoch || previous.profileID != id {
            result.playlists.removeAll { previous.receivedSourceIDs.contains($0.id) }
            result.syncCheckpoint = .init(profileID: id, accountEpoch: epoch)
            try save(result, replacing: loaded, profileID: id)
        }
        return result
    }

    private func load(_ id: String) throws -> LiveTVSourcesConfiguration {
        try store(id).configurationForSync()
    }

    private func save(
        _ value: LiveTVSourcesConfiguration, replacing original: LiveTVSourcesConfiguration, profileID: String
    ) throws {
        // Do not suspend between validating a local edit and committing through the approval policy.
        guard try load(profileID) == original else { throw CancellationError() }
        let sourceStore = store(profileID)
        if let policy = sourceStore as? any LiveTVPortableSourcesStoring {
            try policy.applySyncedConfiguration(value)
        } else {
            try sourceStore.save(value)
        }
    }

    private var epoch: String { LiveTVPortableSyncPreferenceStore.storageEpoch(defaults: defaults) }
    private var removedKey: String { "com.plozz.liveTV.sources.removed." + epoch }
    private func removedProfiles() throws -> Set<String> {
        let pending = profiles.pendingSyncedDeletionProfileIDs
        guard let value = defaults.object(forKey: removedKey) else { return pending }
        guard let ids = value as? [String] else { throw LiveTVPortableStateError.invalidRecord }
        // Match portable-state removal: a restored roster entry supersedes an old
        // removal marker, but a pending deletion placeholder still cannot publish.
        return Set(ids).subtracting(profiles.profilesForSync.map(\.id)).union(pending)
    }

    private func admit(_ snapshot: SyncChannelSnapshot) throws {
        guard snapshot.records.count <= 50_000,
              snapshot.records.values.reduce(0, { $0 + $1.count }) <= 256 * 1_024 * 1_024 else {
            throw LiveTVPortableStateError.tooLarge
        }
        guard !Task.isCancelled, snapshot.authority == epoch, epoch != "invalid",
              SyncSetupFeatureFlag(defaults: defaults).allowsAutomaticSync,
              snapshot.sequence >= latestSequence else { throw CancellationError() }
        latestSequence = snapshot.sequence
    }

    private actor LiveTVSourceTransferPreparation {
        func sourceRecords(in snapshot: SyncChannelSnapshot) throws -> [String: [SourceRecord]] {
            var records: [String: [SourceRecord]] = [:]
            for name in Set(snapshot.records.keys).union(snapshot.deleted).sorted() {
                try Task.checkCancellation()
                guard let key = LiveTVPortableRecordKey.parse(name), key.kind == .source else { continue }
                records[key.profileID, default: []].append((name, key))
            }
            return records
        }

        func prepare(chunks: [Data], baseURL: URL?) throws -> LiveTVImportedPlaylistTransfer {
            try Task.checkCancellation()
            return try LiveTVImportedPlaylistTransfer(chunks: chunks, baseURL: baseURL)
        }
    }

    private func check(_ id: String, snapshot: SyncChannelSnapshot, admitted: Authority) throws {
        guard !Task.isCancelled, snapshot.authority == epoch, authority == admitted,
              SyncSetupFeatureFlag(defaults: defaults).allowsAutomaticSync,
              profiles.profiles.contains(where: { $0.id == id }), !(try removedProfiles()).contains(id) else {
            throw CancellationError()
        }
    }

    private func key(_ profile: String, _ kind: LiveTVPortableRecordKey.Kind, _ id: String) -> String {
        LiveTVPortableRecordKey(profileID: profile, kind: kind, entityID: id).recordName
    }

    private func removeChunks(sourceID: String, profileID: String, records: inout [String: Data]) {
        for name in records.keys {
            guard let part = LiveTVPortableRecordKey.parse(name), part.profileID == profileID,
                  part.kind == .snapshot, let dot = part.entityID.lastIndex(of: "."),
                  String(part.entityID[..<dot]) == sourceID else { continue }
            records[name] = nil
        }
    }

    private func begin() async {
        if !busy { busy = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func end() {
        if waiters.isEmpty { busy = false }
        else { waiters.removeFirst().resume() }
    }
}
