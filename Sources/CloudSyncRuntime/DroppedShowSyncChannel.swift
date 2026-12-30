import CoreModels
import CoreNetworking
import FeatureSyncCloud
import Foundation

/// Syncs each profile's dropped shows between the household's devices.
///
/// Records are never deleted while their profile exists: an undrop is a newer
/// record, not a removal, so the newest decision wins on every device.
@MainActor
public enum DroppedShowSyncChannel {
    public static func make(
        profiles: @escaping @MainActor @Sendable () -> ProfilesModel?,
        model: DroppedShowsModel? = nil,
        stateFileURL: URL
    ) -> CloudConfigSyncService.ChannelConfiguration {
        let model = model ?? .shared
        return .init(
            schema: .droppedShowsV1, stateFileURL: stateFileURL,
            captureRecords: { fallback in
                await capture(profiles: profiles(), model: model, fallback: fallback)
            },
            applyRecords: { changes in
                await apply(changes, profiles: profiles(), model: model)
            }
        )
    }

    static func capture(
        profiles: ProfilesModel?, model: DroppedShowsModel, fallback: [SyncRecordID: Data]
    ) -> [SyncRecordID: Data] {
        guard let profiles else { return fallback }
        let pending = profiles.pendingSyncedDeletionProfileIDs
        let local = profiles.profilesForSync
        let localIDs = Set(local.map(\.id))
        var byProfile: [String: [DroppedShowRecord]] = [:]
        var result: [SyncRecordID: Data] = [:]
        for (name, data) in fallback {
            guard let key = DroppedShowRecordKey.parse(name), !pending.contains(key.profileID) else { continue }
            guard localIDs.contains(key.profileID) else {
                // A profile this device hasn't received yet keeps its records.
                result[name] = data
                continue
            }
            if let record = CanonicalJSON.decode(DroppedShowRecord.self, from: data) {
                byProfile[key.profileID, default: []].append(record)
            }
        }
        for profile in local {
            let namespace = profile.settingsNamespace(isDefault: profiles.isDefault(profile))
            // Records that arrived before this profile did, or that a failed
            // apply skipped, are folded in rather than deleted.
            if let known = byProfile[profile.id] { model.applySyncRecords(known, namespace: namespace) }
            result.merge(
                model.captureSyncRecords(profileID: profile.id, namespace: namespace, fallback: fallback),
                uniquingKeysWith: { _, captured in captured }
            )
        }
        return result
    }

    static func apply(_ changes: SyncLocalChanges, profiles: ProfilesModel?, model: DroppedShowsModel) {
        guard let profiles else { return }
        var byProfile: [String: [DroppedShowRecord]] = [:]
        var rejected = 0
        for (name, value) in changes {
            // A deletion only follows a deleted profile; never undo a decision for it.
            guard let value else { continue }
            guard let key = DroppedShowRecordKey.parse(name),
                  let record = CanonicalJSON.decode(DroppedShowRecord.self, from: value),
                  record.key == key.showKey else {
                rejected += 1
                continue
            }
            byProfile[key.profileID, default: []].append(record)
        }
        if rejected > 0 { PlozzLog.sync.error("Dropped shows: rejected \(rejected) invalid record(s)") }
        for profile in profiles.profilesForSync {
            guard let records = byProfile[profile.id] else { continue }
            model.applySyncRecords(records, namespace: profile.settingsNamespace(isDefault: profiles.isDefault(profile)))
        }
    }
}
