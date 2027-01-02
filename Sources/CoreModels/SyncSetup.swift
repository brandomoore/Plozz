import Foundation

// MARK: - Sync & Setup feature flag

public struct SyncSetupFeatureFlag: Sendable {
    public static let storageKey = "com.plozz.syncSetup.enabled"
    private static let onboardingKey = "com.plozz.syncSetup.onboardingPending"
    private static let manualSetupKey = "com.plozz.syncSetup.manualSetupPending"
    private static let manualSetupCompletionKey = "com.plozz.syncSetup.manualSetupCompletedProfile"
    private static let restorationKey = "com.plozz.syncSetup.initialRestorationPending"
    private static let participationEpochKey = "com.plozz.syncSetup.participationEpoch"

    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var needsOnboardingChoice: Bool { defaults.bool(forKey: Self.onboardingKey) }
    public var usesOnboardingConsent: Bool { defaults.object(forKey: Self.onboardingKey) != nil }

    public var allowsAutomaticSignInSync: Bool {
        !isManualSetupPending && (!usesOnboardingConsent || isEnabled)
    }

    public var isManualSetupPending: Bool {
        get { defaults.bool(forKey: Self.manualSetupKey) }
        nonmutating set {
            defaults.set(newValue, forKey: Self.manualSetupKey)
            if !newValue { completedManualSetupProfileID = nil }
        }
    }

    public var completedManualSetupProfileID: String? {
        get { defaults.string(forKey: Self.manualSetupCompletionKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.manualSetupCompletionKey) }
    }

    public var isInitialRestorationPending: Bool {
        get { defaults.bool(forKey: Self.restorationKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.restorationKey) }
    }

    public var allowsAutomaticSync: Bool { isEnabled && !isManualSetupPending }
    package var participationEpoch: String { defaults.string(forKey: Self.participationEpochKey) ?? "initial" }

    public var needsLaunchPreparation: Bool {
        defaults.object(forKey: Self.storageKey) == nil
            && defaults.object(forKey: Self.onboardingKey) == nil
    }

    public func prepareForLaunch(hasExistingInstallation: Bool) {
        guard needsLaunchPreparation else { return }
        if hasExistingInstallation {
            defaults.set(true, forKey: Self.storageKey)
        } else {
            defaults.set(true, forKey: Self.onboardingKey)
        }
    }

    package func deferActivationUntilSetupCompletes() {
        defaults.set(true, forKey: Self.onboardingKey)
    }

    public var isEnabled: Bool {
        get {
            guard !needsOnboardingChoice else { return false }
            guard defaults.object(forKey: Self.storageKey) != nil else { return true }
            return defaults.bool(forKey: Self.storageKey)
        }
        nonmutating set {
            if !newValue, isEnabled {
                defaults.set(UUID().uuidString, forKey: Self.participationEpochKey)
            }
            defaults.set(newValue, forKey: Self.storageKey)
            if !newValue {
                isManualSetupPending = false
                isInitialRestorationPending = false
            }
            if defaults.object(forKey: Self.onboardingKey) != nil {
                defaults.set(false, forKey: Self.onboardingKey)
            }
        }
    }
}

public enum InitialSetupRestorationPhase: Hashable, Sendable {
    case hidden
    case checking
    case restoring
    case slow
    case unavailable
    case stopping
}

public enum InitialSetupRestorationActivity: Hashable, Sendable {
    case checkingICloud
    case profilesAndSettings
    case servers
    case liveTVSources
    case signingInToServers
}

// MARK: - Descriptor / authorization split

/// Synced URLs can guide a fresh sign-in, but a new origin requires local verification before it
/// can receive an existing credential.
public struct SyncedAccountDescriptor: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var provider: ProviderKind
    public var serverID: String
    public var serverName: String
    public var userID: String
    public var userName: String
    public var avatarURL: URL?
    public var candidateBaseURLs: [URL]
    public var recordVersion: Int
    public var schemaVersion: Int
    public var originDeviceName: String?
    public var originDeviceKind: String?
    public var mediaShareLibraryConfiguration: MediaShareLibraryConfiguration?

    public static let currentSchemaVersion = 1

    public init(
        id: String,
        provider: ProviderKind,
        serverID: String,
        serverName: String,
        userID: String,
        userName: String,
        avatarURL: URL? = nil,
        candidateBaseURLs: [URL] = [],
        recordVersion: Int = 1,
        schemaVersion: Int = SyncedAccountDescriptor.currentSchemaVersion,
        originDeviceName: String? = nil,
        originDeviceKind: String? = nil,
        mediaShareLibraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        self.id = id
        self.provider = provider
        self.serverID = serverID
        self.serverName = serverName
        self.userID = userID
        self.userName = userName
        self.avatarURL = avatarURL
        self.candidateBaseURLs = candidateBaseURLs
        self.recordVersion = recordVersion
        self.schemaVersion = schemaVersion
        self.originDeviceName = originDeviceName
        self.originDeviceKind = originDeviceKind
        self.mediaShareLibraryConfiguration = mediaShareLibraryConfiguration
    }

    public func stampingOrigin(name: String, kind: String) -> SyncedAccountDescriptor {
        var copy = self
        copy.originDeviceName = name
        copy.originDeviceKind = kind
        return copy
    }

    public var mediaShareTransportKind: MediaShareTransportKind? {
        guard provider == .mediaShare else { return nil }
        return candidateBaseURLs.lazy.compactMap {
            MediaShareTransportKind(mediaShareScheme: $0.scheme)
        }.first
    }
}

public struct SyncedServerAccountGroup: Identifiable, Sendable, Equatable {
    public let id: String
    public let provider: ProviderKind
    public let serverID: String
    public let serverName: String
    public let accounts: [SyncedAccountDescriptor]

    public var mediaShareTransportKind: MediaShareTransportKind? {
        accounts.lazy.compactMap(\.mediaShareTransportKind).first
    }

    public var userNames: [String] {
        var seen = Set<String>()
        return accounts.compactMap { account in
            let name = account.userName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name.localizedLowercase).inserted else {
                return nil
            }
            return name
        }
    }

    public static func groups(
        from descriptors: [SyncedAccountDescriptor],
        localAccounts: [Account] = []
    ) -> [Self] {
        let grouped = Dictionary(grouping: descriptors) { descriptor in
            physicalServerKey(
                provider: descriptor.provider,
                serverID: descriptor.serverID,
                fallbackURL: descriptor.candidateBaseURLs.first
            )
        }
        return grouped.map { key, accounts in
            let first = accounts[0]
            let localName = localAccounts.first { account in
                physicalServerKey(
                    provider: account.server.provider,
                    serverID: account.server.id,
                    fallbackURL: account.server.baseURL
                ) == key
            }?.server.name
            return Self(
                id: key,
                provider: first.provider,
                serverID: first.serverID,
                serverName: localName ?? first.serverName,
                accounts: accounts.sorted {
                    $0.userName.localizedCaseInsensitiveCompare($1.userName)
                        == .orderedAscending
                }
            )
        }
        .sorted {
            $0.serverName.localizedCaseInsensitiveCompare($1.serverName)
                == .orderedAscending
        }
    }

    public static func physicalServerKey(
        provider: ProviderKind,
        serverID: String,
        fallbackURL: URL?
    ) -> String {
        let trimmedID = serverID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedID.isEmpty {
            return "\(provider.rawValue)|id:\(trimmedID.lowercased())"
        }
        let host = fallbackURL?.host?.lowercased()
            ?? fallbackURL?.absoluteString.lowercased()
            ?? "unknown"
        let port = fallbackURL?.port.map(String.init) ?? ""
        return "\(provider.rawValue)|url:\(host):\(port)"
    }
}

public extension SyncedAccountDescriptor {
    init(account: Account, recordVersion: Int = 1) {
        self.init(
            id: account.id,
            provider: account.server.provider,
            serverID: account.server.id,
            serverName: account.server.name,
            userID: account.userID,
            userName: account.userName,
            avatarURL: SyncURLSanitizer.sanitize(account.avatarURL),
            candidateBaseURLs: (account.server.connectionURLs ?? [account.server.baseURL])
                .map(SyncURLSanitizer.sanitize),
            recordVersion: recordVersion,
            mediaShareLibraryConfiguration: account.server.mediaShareLibraryConfiguration
        )
    }

    public func sanitizingURLs() -> SyncedAccountDescriptor {
        var copy = self
        copy.avatarURL = SyncURLSanitizer.sanitize(avatarURL)
        copy.candidateBaseURLs = candidateBaseURLs.map(SyncURLSanitizer.sanitize)
        return copy
    }

    /// Reachable URLs can differ by network. Counting them as edits makes devices repeatedly
    /// overwrite each other's descriptors.
    public func semanticallyEqualForSync(to other: SyncedAccountDescriptor) -> Bool {
        provider == other.provider
            && serverID == other.serverID
            && serverName == other.serverName
            && userID == other.userID
            && userName == other.userName
            && avatarURL == other.avatarURL
            && mediaShareLibraryConfiguration == other.mediaShareLibraryConfiguration
    }
}

public enum AuthorizationState: String, Codable, Hashable, Sendable {
    case pending
    case authorized
    case unavailable
}

public struct LocalAuthorization: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var state: AuthorizationState
    public var deviceID: String
    public var credentialRevision: CredentialRevision?
    public var trustedOrigins: Set<String>

    public init(
        id: String,
        state: AuthorizationState = .pending,
        deviceID: String,
        credentialRevision: CredentialRevision? = nil,
        trustedOrigins: Set<String> = []
    ) {
        self.id = id
        self.state = state
        self.deviceID = deviceID
        self.credentialRevision = credentialRevision
        self.trustedOrigins = trustedOrigins
    }

    public static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? "https"
        let host = url.host?.lowercased() ?? url.absoluteString
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }
}

public extension LocalAuthorization {
    func allowedURLs(from descriptor: SyncedAccountDescriptor) -> [URL] {
        switch state {
        case .authorized:
            return descriptor.candidateBaseURLs.filter {
                trustedOrigins.contains(LocalAuthorization.origin(of: $0))
            }
        case .pending:
            return descriptor.candidateBaseURLs
        case .unavailable:
            return []
        }
    }

    func requiresReverification(for descriptor: SyncedAccountDescriptor) -> Bool {
        guard state == .authorized else { return false }
        let incoming = Set(descriptor.candidateBaseURLs.map { LocalAuthorization.origin(of: $0) })
        return !incoming.isSubset(of: trustedOrigins)
    }
}
