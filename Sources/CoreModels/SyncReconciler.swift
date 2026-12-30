import Foundation

// MARK: - Sync reconciliation (granular, versioned, tombstoned)

public enum SyncReconciler {

    public static func merge<T: Identifiable>(
        local: [T],
        remote: [T],
        version: (T) -> Int,
        localTombstones: [T.ID: Int] = [:],
        remoteTombstones: [T.ID: Int] = [:]
    ) -> (records: [T], tombstones: [T.ID: Int]) where T.ID: Hashable & Comparable {

        var tombstones = localTombstones
        for (id, v) in remoteTombstones {
            tombstones[id] = max(tombstones[id] ?? Int.min, v)
        }

        var winners: [T.ID: T] = [:]
        for r in local { winners[r.id] = r }
        for r in remote {
            if let existing = winners[r.id] {
                if version(r) > version(existing) { winners[r.id] = r }
            } else {
                winners[r.id] = r
            }
        }

        let survivors = winners.values.filter { rec in
            guard let tv = tombstones[rec.id] else { return true }
            return version(rec) > tv
        }

        return (survivors.sorted { $0.id < $1.id }, tombstones)
    }
}

// MARK: - Config snapshot (the non-secret bundle a device publishes)

public struct VersionedProfile: Codable, Hashable, Identifiable, Sendable {
    public var profile: Profile
    public var recordVersion: Int
    public var id: String { profile.id }
    public init(profile: Profile, recordVersion: Int = 1) {
        self.profile = profile
        self.recordVersion = recordVersion
    }
}

public struct SyncConfigSnapshot: Codable, Hashable, Sendable {
    public var accounts: [SyncedAccountDescriptor]
    public var accountTombstones: [String: Int]
    public var profiles: [VersionedProfile]
    public var profileTombstones: [String: Int]
    public var profileSettings: [ProfileSettingsSnapshot]
    /// An empty list explicitly selects no accounts. A missing profile key transfers no
    /// selection and grants no access.
    public var profileMemberships: [String: [String]]
    public var schemaVersion: Int

    public static let currentSchemaVersion = 1

    public init(
        accounts: [SyncedAccountDescriptor] = [],
        accountTombstones: [String: Int] = [:],
        profiles: [VersionedProfile] = [],
        profileTombstones: [String: Int] = [:],
        profileSettings: [ProfileSettingsSnapshot] = [],
        profileMemberships: [String: [String]] = [:],
        schemaVersion: Int = SyncConfigSnapshot.currentSchemaVersion
    ) {
        self.accounts = accounts
        self.accountTombstones = accountTombstones
        self.profiles = profiles
        self.profileTombstones = profileTombstones
        self.profileSettings = profileSettings
        self.profileMemberships = profileMemberships
        self.schemaVersion = schemaVersion
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accounts = try c.decodeIfPresent([SyncedAccountDescriptor].self, forKey: .accounts) ?? []
        accountTombstones = try c.decodeIfPresent([String: Int].self, forKey: .accountTombstones) ?? [:]
        profiles = try c.decodeIfPresent([VersionedProfile].self, forKey: .profiles) ?? []
        profileTombstones = try c.decodeIfPresent([String: Int].self, forKey: .profileTombstones) ?? [:]
        profileSettings = try c.decodeIfPresent([ProfileSettingsSnapshot].self, forKey: .profileSettings) ?? []
        profileMemberships = try c.decodeIfPresent([String: [String]].self, forKey: .profileMemberships) ?? [:]
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? SyncConfigSnapshot.currentSchemaVersion
    }

    public func merged(with remote: SyncConfigSnapshot) -> SyncConfigSnapshot {
        let acc = SyncReconciler.merge(
            local: accounts, remote: remote.accounts,
            version: { $0.recordVersion },
            localTombstones: accountTombstones, remoteTombstones: remote.accountTombstones
        )
        let prof = SyncReconciler.merge(
            local: profiles, remote: remote.profiles,
            version: { $0.recordVersion },
            localTombstones: profileTombstones, remoteTombstones: remote.profileTombstones
        )
        return SyncConfigSnapshot(
            accounts: acc.records, accountTombstones: acc.tombstones,
            profiles: prof.records, profileTombstones: prof.tombstones,
            profileSettings: SyncReconciler.unionByProfileID(local: profileSettings, remote: remote.profileSettings),
            profileMemberships: profileMemberships.merging(remote.profileMemberships) { _, incoming in incoming },
            schemaVersion: max(schemaVersion, remote.schemaVersion)
        )
    }
}

extension SyncReconciler {
    static func unionByProfileID(
        local: [ProfileSettingsSnapshot], remote: [ProfileSettingsSnapshot]
    ) -> [ProfileSettingsSnapshot] {
        var byID: [String: ProfileSettingsSnapshot] = [:]
        var order: [String] = []
        for snap in local + remote {
            if byID[snap.profileID] == nil { order.append(snap.profileID) }
            byID[snap.profileID] = snap
        }
        return order.compactMap { byID[$0] }
    }
}
