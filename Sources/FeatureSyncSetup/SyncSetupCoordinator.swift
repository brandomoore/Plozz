import Foundation
import CoreModels

// MARK: - Sync & Setup coordinator (pure orchestration)

public struct SyncSetupCoordinator: Sendable {
    public init() {}

    public func exportSnapshot(
        accounts: [Account],
        profiles: [Profile],
        profileSettings: [ProfileSettingsSnapshot] = [],
        profileMemberships: [String: [String]] = [:],
        accountVersion: (String) -> Int = { _ in 1 },
        profileVersion: (String) -> Int = { _ in 1 }
    ) -> SyncConfigSnapshot {
        SyncConfigSnapshot(
            accounts: accounts.map { SyncedAccountDescriptor(account: $0, recordVersion: accountVersion($0.id)) },
            profiles: profiles.map { VersionedProfile(profile: $0, recordVersion: profileVersion($0.id)) },
            profileSettings: profileSettings,
            profileMemberships: profileMemberships
        )
    }

    public struct Application: Equatable, Sendable {
        public var profiles: [Profile]
        public var pendingAuthorizations: [LocalAuthorization]
        /// A synced account ID does not authorize sending local credentials to a new
        /// origin. Require reverification before applying the change.
        public var needsReverification: [String]
        public var authorizedAuthorizations: [LocalAuthorization]

        public init(
            profiles: [Profile],
            pendingAuthorizations: [LocalAuthorization],
            needsReverification: [String],
            authorizedAuthorizations: [LocalAuthorization] = []
        ) {
            self.profiles = profiles
            self.pendingAuthorizations = pendingAuthorizations
            self.needsReverification = needsReverification
            self.authorizedAuthorizations = authorizedAuthorizations
        }

        public func markingAuthorized(_ ids: Set<String>, deviceID: String,
                                      origins: [String: Set<String>] = [:]) -> Application {
            guard !ids.isEmpty else { return self }
            var stillPending: [LocalAuthorization] = []
            var nowAuthorized = authorizedAuthorizations
            for auth in pendingAuthorizations {
                if ids.contains(auth.id) {
                    nowAuthorized.append(LocalAuthorization(
                        id: auth.id, state: .authorized, deviceID: deviceID,
                        trustedOrigins: origins[auth.id] ?? []
                    ))
                } else {
                    stillPending.append(auth)
                }
            }
            return Application(
                profiles: profiles,
                pendingAuthorizations: stillPending,
                needsReverification: needsReverification,
                authorizedAuthorizations: nowAuthorized
            )
        }
    }

    public func apply(
        snapshot: SyncConfigSnapshot,
        existingAuthorizations: [String: LocalAuthorization],
        thisDeviceID: String
    ) -> Application {
        var pending: [LocalAuthorization] = []
        var reverify: [String] = []

        for descriptor in snapshot.accounts {
            if let existing = existingAuthorizations[descriptor.id] {
                switch existing.state {
                case .authorized:
                    if existing.requiresReverification(for: descriptor) {
                        reverify.append(descriptor.id)
                    }
                case .pending, .unavailable:
                    pending.append(existing.state == .pending
                        ? existing
                        : LocalAuthorization(id: descriptor.id, state: .pending, deviceID: thisDeviceID))
                }
            } else {
                pending.append(LocalAuthorization(id: descriptor.id, state: .pending, deviceID: thisDeviceID))
            }
        }

        return Application(
            profiles: snapshot.profiles.map(\.profile),
            pendingAuthorizations: pending,
            needsReverification: reverify
        )
    }
}
