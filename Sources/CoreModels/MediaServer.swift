import Foundation

public struct MediaServer: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var baseURL: URL
    public var provider: ProviderKind
    public var version: String?
    public var connectionURLs: [URL]?
    /// These aliases are approved on this device for this sign-in and must survive Plex
    /// discovery refreshes.
    public var alternateConnectionURLs: [URL]?
    public var mediaShareLibraryConfiguration: MediaShareLibraryConfiguration?

    public init(
        id: String,
        name: String,
        baseURL: URL,
        provider: ProviderKind,
        version: String? = nil,
        connectionURLs: [URL]? = nil,
        alternateConnectionURLs: [URL]? = nil,
        mediaShareLibraryConfiguration: MediaShareLibraryConfiguration? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.provider = provider
        self.version = version
        self.connectionURLs = connectionURLs
        self.alternateConnectionURLs = alternateConnectionURLs
        self.mediaShareLibraryConfiguration = mediaShareLibraryConfiguration
    }
}

public extension MediaServer {
    /// When Emby has no discovered routes left, even the displayed base URL is a removable
    /// manual alias.
    var originalConnectionURL: URL? {
        provider == .emby && connectionURLs?.isEmpty == true ? nil : baseURL
    }

    var identityKey: String {
        if !id.isEmpty { return "id:\(id)" }
        let host = baseURL.host ?? baseURL.absoluteString
        let port = baseURL.port.map { ":\($0)" } ?? ""
        return "url:\(host)\(port)"
    }
}
