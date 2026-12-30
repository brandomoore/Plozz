import Foundation

public struct UserSession: Codable, Hashable, Sendable {
    public var server: MediaServer
    public var userID: String
    public var userName: String
    public var avatarURL: URL?
    public var deviceID: String
    public var accessToken: String
    /// This Plex Link token authenticates with plex.tv, not the media server. Only AccountStore
    /// may persist it.
    public var plexAccountToken: String?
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
    public var description: String {  // l10n:content — developer-facing diagnostic
        "UserSession(server: \(server.name), user: \(userName), token: <redacted>)"
    }
}
