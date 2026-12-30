import Foundation
import CoreModels
import SeerService

// MARK: - Secret transfer payloads (pairing channel ONLY)

public struct AccountSecret: Codable, Hashable, Sendable {
    public var accountID: String
    public var provider: ProviderKind
    public var token: String
    /// Jellyfin binds the token to its device ID, so the receiving device must reuse that ID to
    /// stay signed in.
    public var deviceID: String
    public var trustedOrigin: String

    public init(accountID: String, provider: ProviderKind, token: String, deviceID: String, trustedOrigin: String) {
        self.accountID = accountID
        self.provider = provider
        self.token = token
        self.deviceID = deviceID
        self.trustedOrigin = trustedOrigin
    }
}

public struct ShareSecret: Codable, Hashable, Sendable {
    public var accountID: String
    public var credentialEnvelope: String

    public init(accountID: String, credentialEnvelope: String) {
        self.accountID = accountID
        self.credentialEnvelope = credentialEnvelope
    }
}

public struct SeerrSecret: Codable, Hashable, Sendable {
    public var baseURL: String
    public var apiKey: String

    public init(baseURL: String, apiKey: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
    }
}

public struct SyncSecretsBundle: Codable, Hashable, Sendable {
    public var accounts: [AccountSecret]
    public var shares: [ShareSecret]
    public var seerr: SeerrSecret?
    /// Transfer only profile-bound API keys, never device-specific user sessions.
    public var seerrProfiles: [String: SeerProfileConnections]?

    public init(
        accounts: [AccountSecret] = [],
        shares: [ShareSecret] = [],
        seerr: SeerrSecret? = nil,
        seerrProfiles: [String: SeerProfileConnections]? = nil
    ) {
        self.accounts = accounts
        self.shares = shares
        self.seerr = seerr
        self.seerrProfiles = seerrProfiles
    }

    public var isEmpty: Bool { accounts.isEmpty && shares.isEmpty && seerr == nil && (seerrProfiles?.isEmpty ?? true) }

    public var authorizedAccountIDs: Set<String> {
        Set(accounts.filter { $0.provider.permitsCredentialTransfer }.map(\.accountID) + shares.map(\.accountID))
    }
}

public struct SyncTransferBundle: Codable, Hashable, Sendable {
    public var config: SyncConfigSnapshot
    public var secrets: SyncSecretsBundle?

    public init(config: SyncConfigSnapshot, secrets: SyncSecretsBundle? = nil) {
        self.config = config
        self.secrets = secrets
    }
}
