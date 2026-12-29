import CoreModels
import CoreNetworking
import CoreSecureStore
import CryptoKit
import FeatureSyncCloud
import Foundation
import Observation
import SeerService

/// Seerr uses profile IDs, not media-server account IDs. Reuse the pairing
/// projection so sessions and unfinished setup never enter the cloud ledger.
@MainActor @Observable
public final class SeerCredentialSync {
    struct Permission: Equatable {
        let id = UUID()
        let account: String
        let profiles: [String]
        let digests: [String: Data]
    }

    private struct Binding: Codable {
        let account: String
        var accepted: Data?
        var declined: Data?
        var pending: Data?
    }

    private let connections: SeerAccountConnectionStore
    private let legacy: HouseholdSeerConnectionStore
    private let enabled: () -> Bool
    private let roster: () throws -> [Profile]
    private let restored: (Set<String>) -> Void
    private var identity: String?
    private var sequence: UInt64?
    private(set) var permission: Permission?
    private let tombstone = Data("null".utf8)

    public init(
        secure: any SecureStoring = KeychainStore(service: "com.plozz.app.household"),
        enabled: @escaping () -> Bool = { SyncSetupFeatureFlag().allowsAutomaticSync },
        roster: @escaping () throws -> [Profile],
        restored: @escaping (Set<String>) -> Void
    ) {
        connections = SeerAccountConnectionStore(secureStore: secure)
        legacy = HouseholdSeerConnectionStore(secureStore: secure)
        self.enabled = enabled
        self.roster = roster
        self.restored = restored
    }

    func channel(in directory: URL) -> CloudConfigSyncService.ChannelConfiguration {
        .init(
            schema: .seerCredentialsV1,
            stateFileURL: directory.appendingPathComponent("cloud-seer-credentials-v1.sealed"),
            captureRecords: { $0 }, applyRecords: { _ in },
            onAccountSwitch: { await self.reset() },
            captureSnapshot: { try await self.capture($0) },
            applySnapshot: { await self.apply($0) },
            onAccountVerified: { account, _ in await self.verify(account) }
        )
    }

    func reset() {
        identity = nil
        sequence = nil
        permission = nil
    }

    func eraseLocalState() throws {
        reset()
        try legacy.clear()
        try connections.eraseAll()
    }

    private func verify(_ account: String) {
        if identity != account { reset() }
        identity = account
    }

    private func confirmedRoster(_ snapshot: SyncChannelSnapshot) throws -> [Profile] {
        guard !Task.isCancelled, enabled(), let identity, !identity.isEmpty,
              snapshot.cloudAccountID == identity, snapshot.sequence >= (sequence ?? 0) else {
            throw CancellationError()
        }
        sequence = snapshot.sequence
        return try roster()
    }

    private func eligible(_ profile: Profile) -> Bool {
        !profile.isKids && profile.pendingSyncedDeletion != true
    }

    private func digest(_ bytes: Data) -> Data {
        Data(SHA256.hash(data: bytes))
    }

    private func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }

    func resolve(id: UUID, allow: Bool) -> Bool {
        guard enabled(), let permission, id == permission.id, identity == permission.account else { return false }
        do {
            let ids = Set(try roster().filter { eligible($0) }.map(\.id))
            let local = try connections.exportAPIKeys()
            var owners = try connections.cloudBindings()
            for (id, expected) in permission.digests {
                guard ids.contains(id), let value = local[id], try digest(encode(value)) == expected else { return false }
                var owner = try owners[id].map { try JSONDecoder().decode(Binding.self, from: $0) }
                    ?? Binding(account: permission.account)
                guard owner.account == permission.account else { return false }
                if allow { owner.pending = expected }
                else { owner.declined = expected }
                owners[id] = try encode(owner)
            }
            try connections.applyCloudBindings(owners)
            self.permission = nil
            return true
        } catch {
            PlozzLog.sync.error("Seerr sign-in sync permission could not be saved")
            return false
        }
    }

    private func capture(_ snapshot: SyncChannelSnapshot) throws -> [String: Data] {
        let profiles = try confirmedRoster(snapshot)
        guard let identity, !profiles.isEmpty else { permission = nil; return snapshot.records }
        let local = try connections.exportAPIKeys()
        var records = snapshot.records
        var owners = try connections.cloudBindings()
        let previous = owners
        var requests: [String: Data] = [:]
        // A partial or unavailable roster is never removal authority. The shell
        // supplies the entire confirmed household or declines the operation.
        let ids = Set(profiles.filter { eligible($0) }.map(\.id))
        for (id, binding) in owners where !ids.contains(id) {
            let owner = try JSONDecoder().decode(Binding.self, from: binding)
            if owner.account == identity, let data = records["seer:\(id)"],
               digest(data) == owner.accepted || digest(data) == owner.pending {
                records["seer:\(id)"] = tombstone
            }
        }
        for profile in profiles where ids.contains(profile.id) {
            let id = profile.id
            let name = "seer:\(id)"
            var owner = try owners[id].map { try JSONDecoder().decode(Binding.self, from: $0) }
                ?? Binding(account: identity)
            guard owner.account == identity else { continue }
            let bytes: Data
            if let profile = local[id] {
                bytes = try encode(profile)
            } else {
                guard owner.accepted != nil || owner.pending != nil, try connections.load(profileID: id).configured else { continue }
                bytes = tombstone
            }
            let current = digest(bytes)
            let remote = records[name].map { digest($0) }
            if current == remote { continue }
            guard remote == owner.accepted || (remote == owner.pending && owner.pending != nil) else { continue }
            if let profile = local[id], owner.pending != current {
                let prior = try records[name].flatMap { try JSONDecoder().decode(SeerProfileConnections?.self, from: $0) }
                let existing = profile.connections.allSatisfy { connection in
                    prior?.connections.contains { $0.id == connection.id && $0.baseURL == connection.baseURL } == true
                }
                if !existing {
                    if owner.declined != current { requests[id] = current }
                    continue
                }
            }
            records[name] = bytes
            owner.pending = current
            owners[id] = try encode(owner)
        }
        if owners != previous { try connections.applyCloudBindings(owners) }
        if requests.isEmpty { permission = nil }
        else if permission?.digests != requests {
            permission = Permission(account: identity, profiles: profiles.filter { requests[$0.id] != nil }.map(\.name),
                                    digests: requests)
        }
        return records
    }

    private func apply(_ snapshot: SyncChannelSnapshot) {
        do {
            let profiles = try confirmedRoster(snapshot).filter { eligible($0) }
            guard let identity, !profiles.isEmpty else { return }
            var owners = try connections.cloudBindings()
            let previous = owners
            var incoming: [String: SeerProfileConnections] = [:]
            for profile in profiles {
                let id = profile.id
                let name = "seer:\(id)"
                guard let bytes = snapshot.records[name] ?? (snapshot.deleted.contains(name) ? tombstone : nil) else { continue }
                let owner = try owners[id].map { try JSONDecoder().decode(Binding.self, from: $0) }
                guard owner == nil || owner?.account == identity else { continue }
                let current = try connections.load(profileID: id)
                let currentDigest = try digest(current.connections.isEmpty ? tombstone : encode(current))
                let remote = digest(bytes)
                if remote == owner?.accepted && remote != currentDigest { continue }
                // Rotation and deletion follow an unchanged synced copy only.
                // Never replace a locally edited profile, session or disconnect.
                if currentDigest != remote || !current.configured {
                    guard !current.configured || currentDigest == owner?.accepted else { continue }
                    if bytes == tombstone { incoming[id] = .init() }
                    else {
                        let state = try JSONDecoder().decode(SeerProfileConnections.self, from: bytes)
                        guard !state.connections.isEmpty else { throw AppError.invalidResponse }
                        incoming[id] = state
                    }
                } else if current.configured && owner == nil {
                    continue
                }
                owners[id] = try encode(Binding(account: identity, accepted: remote))
            }
            guard !incoming.isEmpty || owners != previous else { return }
            try connections.applyCloudBindings(owners, replacements: incoming)
            if !incoming.isEmpty { restored(Set(incoming.keys)) }
        } catch is CancellationError {
            return
        } catch {
            PlozzLog.sync.error("Seerr profile credentials could not be restored")
        }
    }
}
