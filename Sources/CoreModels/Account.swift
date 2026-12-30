import Foundation

public struct CredentialRevision: Codable, Hashable, Sendable {
    public let rawValue: UUID

    public init(rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

public struct Account: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var server: MediaServer
    public var userID: String
    public var userName: String
    public var avatarURL: URL?
    /// The empty key denotes the account owner. An absent key means no local refresh, while a
    /// present nil confirms photo removal.
    private var photoURLs: [String: URL?]?

    public var displayPhotoURL: URL? { homePhotoURL(userID: "", fallback: avatarURL) }
    public var cachedHomePhotoIDs: Set<String> { Set(photoURLs?.keys.filter { !$0.isEmpty } ?? []) }
    public var withoutCachedPhotos: Account {
        var copy = self
        copy.photoURLs = nil
        return copy
    }

    public func homePhotoURL(userID: String, fallback: URL?) -> URL? {
        guard let known = photoURLs?[userID] else { return fallback }
        return known
    }

    public mutating func setPhoto(_ url: URL?, homeUserID: String?) {
        var photos = photoURLs ?? [:]
        photos.updateValue(url, forKey: homeUserID ?? "")
        photoURLs = photos
    }
    public var deviceID: String
    public var credentialRevision: CredentialRevision
    public var addedAt: Date

    public init(
        id: String = UUID().uuidString,
        server: MediaServer,
        userID: String,
        userName: String,
        avatarURL: URL? = nil,
        deviceID: String,
        credentialRevision: CredentialRevision = CredentialRevision(),
        addedAt: Date = Date()
    ) {
        self.id = id
        self.server = server
        self.userID = userID
        self.userName = userName
        self.avatarURL = avatarURL
        self.deviceID = deviceID
        self.credentialRevision = credentialRevision
        self.addedAt = addedAt
    }

    public init(id: String = UUID().uuidString, from session: UserSession, addedAt: Date = Date()) {
        self.init(
            id: id,
            server: session.server,
            userID: session.userID,
            userName: session.userName,
            avatarURL: session.avatarURL,
            deviceID: session.deviceID,
            credentialRevision: CredentialRevision(),
            addedAt: addedAt
        )
    }

    public func session(token: String) -> UserSession {
        UserSession(
            server: server,
            userID: userID,
            userName: userName,
            avatarURL: avatarURL,
            deviceID: deviceID,
            accessToken: token
        )
    }

    public var connectionScopeKey: String {
        let values = [id, credentialRevision.rawValue.uuidString, server.baseURL.absoluteString]
            + (server.alternateConnectionURLs ?? []).map(\.absoluteString).sorted()
        return values.map { "\($0.utf8.count):\($0)" }.joined()
    }
}

extension Account: CustomStringConvertible {
    public var description: String {  // l10n:content — developer-facing diagnostic
        "Account(id: \(id), server: \(server.name), user: \(userName))"
    }
}

public extension Account {
    /// Media shares use the server ID as their Keychain identity. Changing it orphans saved
    /// credentials.
    static func stableID(for session: UserSession) -> String {
        stableID(server: session.server, userID: session.userID)
    }

    /// Media-share source IDs contain connection details. Hash them before including them in
    /// public links.
    var mediaLinkSourceID: String { Self.stableID(server: server, userID: userID) }

    private static func stableID(server: MediaServer, userID: String) -> String {
        if server.provider == .mediaShare { return server.id }
        return "\(server.provider.rawValue)|\(server.id)|\(userID)"
    }
}
