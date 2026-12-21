import Foundation

/// An authenticated session against a `MediaServer`.
///
/// The `accessToken` is **never** persisted in plaintext — `SessionStore`
/// keeps it in the Keychain and only the non-secret metadata is written to
/// `UserDefaults`. See `FeatureAuth.SessionStore`.
public struct UserSession: Codable, Hashable, Sendable {
    public var server: MediaServer
    public var userID: String
    public var userName: String
    /// Provider-supplied profile image URL for this account user, when available.
    public var avatarURL: URL?
    /// Stable per-install device identifier sent on every authenticated request.
    public var deviceID: String
    /// Secret bearer token. Treat as sensitive; do not log.
    public var accessToken: String
    /// Plex Link credential for plex.tv, not the Media Server. Only AccountStore persists it.
    public var plexAccountToken: String?
    /// Only the account Keychain persists this device's Connect exchange grant.
    public var embyConnectGrant: EmbyConnectGrant?

    private enum CodingKeys: String, CodingKey {
        case server, userID, userName, avatarURL, deviceID, accessToken
    }

    public init(
        server: MediaServer,
        userID: String,
        userName: String,
        avatarURL: URL? = nil,
        deviceID: String,
        accessToken: String
    ) {
        self.server = server
        self.userID = userID
        self.userName = userName
        self.avatarURL = avatarURL
        self.deviceID = deviceID
        self.accessToken = accessToken
    }
}

public struct EmbyConnectGrant: Codable, Hashable, Sendable {
    public let serverID, localUserID: String
    public let addresses: [URL]
    public let connectUserID, accessKey: String

    public init(serverID: String, localUserID: String, addresses: [URL], connectUserID: String, accessKey: String) {
        self.serverID = serverID
        self.localUserID = localUserID
        self.addresses = addresses
        self.connectUserID = connectUserID
        self.accessKey = accessKey
    }
}

extension UserSession: CustomStringConvertible {
    /// Redacts the access token so a session can be logged safely.
    public var description: String {  // l10n:content — developer-facing diagnostic
        "UserSession(server: \(server.name), user: \(userName), token: <redacted>)"
    }
}
