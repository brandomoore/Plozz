import Foundation

/// A durable viewer identity, not an authorization grant or a credential
/// generation. Token refresh and relaunch preserve it; choosing another server
/// user does not. Existing profile binding migration defines Plex Home identity.
public struct WatchMutationServerScope: Codable, Hashable, Sendable {
    public struct AccountIdentity: Codable, Hashable, Sendable {
        public let accountID: String
        public let providerKind: ProviderKind
        public let serverID: String
        public let userID: String
        public let plexHomeUserID: String?

        public init(account: Account, profile: Profile) {
            self.init(account: account, plexHomeUserID: profile.homeUserBinding(forPlexAccount: account.id)?.homeUserID)
        }

        init(account: Account, plexHomeUserID: String?) {
            accountID = account.id
            providerKind = account.server.provider
            serverID = account.server.id
            userID = account.userID
            self.plexHomeUserID = account.server.provider == .plex ? plexHomeUserID : nil
        }

        public var downloadUserID: String {
            [providerKind.rawValue, serverID, userID, plexHomeUserID ?? ""]
                .map { "\($0.utf8.count):\($0)" }.joined()
        }
    }

    public let profileID: String
    public let accounts: [AccountIdentity]

    public init(profile: Profile, accounts: [Account]) {
        profileID = profile.id
        self.accounts = accounts.map { AccountIdentity(account: $0, profile: profile) }
            .sorted { $0.accountID < $1.accountID }
    }

    public init(profileID: String, resolvedAccounts: [ResolvedAccount]) {
        self.init(profileID: profileID, accounts: resolvedAccounts.map {
            AccountIdentity(account: $0.account, plexHomeUserID: $0.plexHomeUserID)
        }.sorted { $0.accountID < $1.accountID })
    }

    public func selectingAccounts(_ accountIDs: Set<String>) throws -> Self {
        guard !accountIDs.isEmpty, accountIDs.isSubset(of: Set(accounts.map(\.accountID))) else {
            throw TrackerHistoryError.invalidSelection
        }
        return Self(profileID: profileID, accounts: accounts.filter { accountIDs.contains($0.accountID) })
    }

    private init(profileID: String, accounts: [AccountIdentity]) {
        self.profileID = profileID
        self.accounts = accounts
    }

    /// Length-delimited fields distinguish missing Home identity (owner) from a
    /// named user without storing tokens or process-local credential revisions.
    package var persistenceKey: String {
        ([profileID] + accounts.flatMap {
            [$0.accountID, $0.providerKind.rawValue, $0.serverID, $0.userID,
             $0.plexHomeUserID.map { "home:\($0)" } ?? "owner"]
        }).map { "\($0.utf8.count):\($0)" }.joined()
    }
}

public enum WatchMutationServerScopeError: Error, Equatable, Sendable {
    /// Retry without changing the pending intent; this viewer may return later.
    case unavailable, unsupportedApplier
}

public enum WatchMutationAuthorizationError: Error, Equatable, Sendable {
    case denied, capabilityUnavailable, unsupportedApplier, superseded
}

/// A persisted requirement, not a persisted grant. Decoding cannot recreate its
/// runtime validator. Capture application owners weakly in that validator.
public struct WatchMutationAuthorization: Codable, Hashable, Sendable {
    public let id: UUID
    private let capability: Capability?

    init(
        validator: @escaping @Sendable () async -> Bool,
        sourcePrecondition: (@Sendable (any MediaProvider, WatchMutationTarget) async throws -> Void)? = nil
    ) {
        id = UUID()
        capability = Capability(validator: validator, sourcePrecondition: sourcePrecondition)
    }

    private enum CodingKeys: String, CodingKey { case version, id }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: container, debugDescription: "Unsupported authorization requirement"
            )
        }
        id = try container.decode(UUID.self, forKey: .id)
        capability = nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(1, forKey: .version)
        try container.encode(id, forKey: .id)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    func require() async throws {
        try Task.checkCancellation()
        guard let capability else { throw WatchMutationAuthorizationError.capabilityUnavailable }
        let allowed = await capability.allows()
        try Task.checkCancellation()
        guard allowed else { throw WatchMutationAuthorizationError.denied }
    }

    func allows() async -> Bool {
        guard let capability else { return false }
        return await capability.allows()
    }

    func retire() { capability?.retire() }

    func requireSourcePrecondition(provider: any MediaProvider, target: WatchMutationTarget) async throws {
        guard let capability else { throw WatchMutationAuthorizationError.capabilityUnavailable }
        try await capability.requireSourcePrecondition(provider: provider, target: target)
    }

    private final class Capability: @unchecked Sendable {
        private let lock = NSLock()
        private var validator: (@Sendable () async -> Bool)?
        private let sourcePrecondition: (@Sendable (any MediaProvider, WatchMutationTarget) async throws -> Void)?

        init(
            validator: @escaping @Sendable () async -> Bool,
            sourcePrecondition: (@Sendable (any MediaProvider, WatchMutationTarget) async throws -> Void)?
        ) {
            self.validator = validator
            self.sourcePrecondition = sourcePrecondition
        }

        func requireSourcePrecondition(provider: any MediaProvider, target: WatchMutationTarget) async throws {
            guard lock.withLock({ validator != nil }) else { throw WatchMutationAuthorizationError.denied }
            try await sourcePrecondition?(provider, target)
            guard lock.withLock({ validator != nil }) else { throw WatchMutationAuthorizationError.denied }
        }

        func allows() async -> Bool {
            guard let check = lock.withLock({ validator }) else { return false }
            guard await check() else {
                retire()
                return false
            }
            return lock.withLock { validator != nil }
        }

        func retire() { lock.withLock { validator = nil } }
    }
}

/// The reconciler binds this to one queued intent. An enforcing applier checks
/// it again after its own awaits, immediately before calling a provider/tracker.
/// It cannot retract requests that have already been dispatched.
public struct WatchMutationDeliveryAuthorization: Sendable {
    @TaskLocal public static var current: WatchMutationDeliveryAuthorization?
    public let serverScope: WatchMutationServerScope?
    private let sourceRequirement: WatchMutationAuthorization?
    private let validator: @Sendable () async throws -> Void

    package init(
        serverScope: WatchMutationServerScope? = nil,
        sourceRequirement: WatchMutationAuthorization? = nil,
        validator: @escaping @Sendable () async throws -> Void
    ) {
        self.serverScope = serverScope
        self.sourceRequirement = sourceRequirement
        self.validator = validator
    }

    public static func check() async throws {
        if let current { try await current.validator() }
    }

    /// Check read-before-write conditions only at dispatch, not after the write
    /// changed the very baseline being compared. Ordinary outbox writes are unchanged.
    public static func checkSourcePrecondition(provider: any MediaProvider, target: WatchMutationTarget) async throws {
        try await check()
        try await current?.sourceRequirement?.requireSourcePrecondition(provider: provider, target: target)
        try await check()
    }

    /// Nonthrowing read-only expansion APIs represent denial as inconclusive;
    /// the reconciler's next throwing check prevents any subsequent writes.
    public static func allowsExpansion() async -> Bool {
        do {
            try await check()
            return true
        } catch {
            return false
        }
    }
}

/// Opt-in contract: implementations recheck the task-local delivery requirement
/// after every internal suspension preceding another provider/tracker operation.
/// Unmarked appliers cannot receive guarded mutations.
public protocol WatchMutationAuthorizationEnforcing: WatchMutationApplying {}
