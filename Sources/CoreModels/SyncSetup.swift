import Foundation

// MARK: - Sync & Setup feature flag
//
// Existing installations retain their default-on behavior. New installations
// wait for the onboarding choice, whose primary action is Enable iCloud Sync.
// An explicit false is never overridden. The flag is a plain,
// household/device-wide `UserDefaults` bool (NOT per-profile): syncing is a device
// capability, not a per-profile preference.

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

    /// Existing installations keep their historical tracker sign-in policy.
    /// On installations shown the new consent screen, it also gates iCloud Keychain.
    public var allowsAutomaticSignInSync: Bool {
        !isManualSetupPending && (!usesOnboardingConsent || isEnabled)
    }

    /// Keep the user's consent while holding incoming setup changes during manual onboarding.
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

    /// Run before constructing profiles or any sync service. The pending marker
    /// survives relaunch even though startup subsequently creates a local profile.
    public func prepareForLaunch(hasExistingInstallation: Bool) {
        guard needsLaunchPreparation else { return }
        if hasExistingInstallation {
            defaults.set(true, forKey: Self.storageKey)
        } else {
            defaults.set(true, forKey: Self.onboardingKey)
        }
    }

    public var isEnabled: Bool {
        // After launch preparation, only existing installations retain the
        // historical default. Pending consent and explicit opt-outs stay off.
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
//
// The core safety rule for cross-device sync (see the Sync & Setup research):
// *synced* data must be NON-SECRET and must NEVER be able to retarget the endpoint
// of a credential this device already holds. We therefore split an account into:
//
//   • `SyncedAccountDescriptor` — token-free, safe to replicate. Says *which*
//     account/server exists and how to reach it (advisory candidate URLs).
//   • `LocalAuthorization` — device-local only, never synced. Records that THIS
//     device actually minted a token, the origin it trusts, and its auth state.
//
// A descriptor can arrive before this device has any credential ("pending"); the
// device then signs in natively (Quick Connect / Plex link) to mint its OWN token.

/// A token-free, sync-safe description of an account the household uses.
///
/// Contains no token, password, or `deviceID`. `candidateBaseURLs` are *advisory*
/// — a new device may use them to reach the server for a fresh sign-in, but they
/// may never silently retarget an already-authorized credential (see
/// `LocalAuthorization.reconcile`).
public struct SyncedAccountDescriptor: Codable, Hashable, Identifiable, Sendable {
    /// Stable, app-minted logical account id (matches `Account.id`). Used as the
    /// join key to a device's `LocalAuthorization`.
    public var id: String
    public var provider: ProviderKind
    /// Backend-assigned server id (stable across reachable URLs).
    public var serverID: String
    public var serverName: String
    public var userID: String
    public var userName: String
    public var avatarURL: URL?
    /// Advisory reachable URLs, most-preferred first. Advisory only — see the doc
    /// note above. `nil`/empty is allowed (new device can rediscover).
    public var candidateBaseURLs: [URL]
    /// Monotonic per-record version for last-writer-wins reconciliation.
    public var recordVersion: Int
    /// Schema version so older clients can skip records they don't understand.
    public var schemaVersion: Int
    /// Friendly name of the device that first published this server ("Brando's TV"),
    /// for a "Set up with <device>" prompt. Non-secret; optional (older records + the
    /// publisher-unknown case decode nil). Preserved across re-publish (not overwritten
    /// per device), so it names the ORIGIN device.
    public var originDeviceName: String?
    /// Kind of the origin device ("tv" / "phone" / "pad" / "mac"), to pick an icon.
    public var originDeviceKind: String?
    /// Non-secret network-share indexing intent. Nil for managed servers and
    /// legacy share descriptors.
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

    /// A copy stamped with this device as the origin — used only when FIRST publishing a
    /// locally-signed-in server (a fresh descriptor with no prior synced bytes to
    /// preserve). Excluded from `semanticallyEqualForSync`, so a re-publish reuses the
    /// original bytes and never overwrites the first publisher's name.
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

/// One physical media server with every synced account/login that belongs to it.
///
/// Sync records are account descriptors, not server descriptors. Grouping by
/// provider + backend server id prevents three Jellyfin users on one box from
/// being presented as three different servers.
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
    /// Builds a token-free descriptor from a local `Account` (never copies a token
    /// — `Account` has none). Safe to hand to the sync layer.
    init(account: Account, recordVersion: Int = 1) {
        self.init(
            id: account.id,
            provider: account.server.provider,
            serverID: account.server.id,
            serverName: account.server.name,
            userID: account.userID,
            userName: account.userName,
            // SECURITY: strip any embedded credential (e.g. Jellyfin `?api_key=…`)
            // BEFORE the descriptor can be synced to CloudKit. The receiving device
            // re-signs image URLs with its own token at render time.
            avatarURL: SyncURLSanitizer.sanitize(account.avatarURL),
            candidateBaseURLs: (account.server.connectionURLs ?? [account.server.baseURL])
                .map(SyncURLSanitizer.sanitize),
            recordVersion: recordVersion,
            mediaShareLibraryConfiguration: account.server.mediaShareLibraryConfiguration
        )
    }

    /// A copy with every URL field stripped of credentials — applied to records
    /// RECEIVED from a peer too (defense in depth: never persist/display a token a
    /// misbehaving or older peer may have left in a URL).
    public func sanitizingURLs() -> SyncedAccountDescriptor {
        var copy = self
        copy.avatarURL = SyncURLSanitizer.sanitize(avatarURL)
        copy.candidateBaseURLs = candidateBaseURLs.map(SyncURLSanitizer.sanitize)
        return copy
    }

    /// Equality of the fields that MATTER for sync, EXCLUDING device-specific advisory
    /// hints (`candidateBaseURLs`, which legitimately differ per device/network) and
    /// per-record bookkeeping (`recordVersion`). A signed-in device uses this so it
    /// doesn't churn/clobber the shared record just because its reachable URL differs
    /// from a peer's — the record is only re-published when a meaningful field changes.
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

/// Whether THIS device has usable credentials for a synced account.
public enum AuthorizationState: String, Codable, Hashable, Sendable {
    /// A descriptor exists but this device has no token yet — must sign in.
    case pending
    /// This device minted its own token and can use the account.
    case authorized
    /// Known-unusable here (e.g. revoked, or server permanently gone).
    case unavailable
}

/// Device-local authorization for one account. **Never synced.** Holds no token —
/// only a Keychain reference and the origin the token was actually minted against.
public struct LocalAuthorization: Codable, Hashable, Identifiable, Sendable {
    /// Matches `SyncedAccountDescriptor.id` / `Account.id`.
    public var id: String
    public var state: AuthorizationState
    /// Per-install device id this device presents to the provider (device-local).
    public var deviceID: String
    /// Random identity of the active Keychain credential; no secret material.
    public var credentialRevision: CredentialRevision?
    /// The exact origin(s) this device's token is trusted against. A synced
    /// descriptor may NOT move the account onto a new origin not listed here
    /// without explicit local re-verification.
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

    /// Canonical origin string for an URL: `scheme://host[:port]` (no path).
    public static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? "https"
        let host = url.host?.lowercased() ?? url.absoluteString
        let port = url.port.map { ":\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)"
    }
}

public extension LocalAuthorization {
    /// Reconciles an incoming synced descriptor against this device's local
    /// authorization WITHOUT ever silently retargeting an authorized credential.
    ///
    /// Returns the URLs from the descriptor this device is allowed to use right
    /// now. When `authorized`, only origins already in `trustedOrigins` are
    /// returned — a new/unknown origin is withheld and requires explicit
    /// re-verification (the caller should prompt / re-authenticate). When
    /// `pending`, all candidates are usable for a fresh sign-in.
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

    /// True if the descriptor introduces an origin this authorized device does not
    /// yet trust — i.e. applying it would be an endpoint retarget and must be
    /// gated behind local re-verification rather than applied automatically.
    func requiresReverification(for descriptor: SyncedAccountDescriptor) -> Bool {
        guard state == .authorized else { return false }
        let incoming = Set(descriptor.candidateBaseURLs.map { LocalAuthorization.origin(of: $0) })
        return !incoming.isSubset(of: trustedOrigins)
    }
}
