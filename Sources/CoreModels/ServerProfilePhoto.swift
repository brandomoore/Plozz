import Foundation

/// A cosmetic subscription, not a playback identity or an authorization grant.
public struct ProfilePhotoSource: Codable, Hashable, Sendable {
    public let accountID: String
    public let homeUserID: String?

    public init(accountID: String, homeUserID: String? = nil) {
        self.accountID = accountID
        self.homeUserID = homeUserID
    }
}

public enum ServerProfilePhoto: Sendable {
    public static let maximumBytes = 10 * 1024 * 1024
    case bytes(Data)
    case publicURL(URL)

    /// Gravatar's `d` parameter describes a fallback, not the actual image.
    /// Ask for 404 instead so an uploaded photo remains distinguishable from it.
    public static func gravatarPhotoProbe(_ url: URL) -> URL? {
        let host = url.host?.lowercased() ?? ""
        guard host == "gravatar.com" || host.hasSuffix(".gravatar.com"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = parts.queryItems, items.contains(where: {
                  ["d", "default"].contains($0.name.lowercased()) &&
                      ["mm", "mp", "blank", "404"].contains($0.value?.lowercased() ?? "")
              }) else { return nil }
        parts.queryItems = items.filter { !["d", "default"].contains($0.name.lowercased()) } + [.init(name: "d", value: "404")]
        return parts.url
    }

    public static func isDefaultAvatar(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        let path = url.path.lowercased()
        if gravatarPhotoProbe(url) != nil { return true }
        guard ["plex.tv", "plex.direct"].contains(where: { host == $0 || host.hasSuffix("." + $0) })
        else { return false }
        return (path.contains("/assets/") && path.contains("avatar")) || path.hasSuffix("/avatar/default")
    }
}

public protocol ServerProfilePhotoProviding: MediaProvider {
    /// `nil` means the server confirmed there is no photo. Failures must throw.
    func currentProfilePhoto() async throws -> ServerProfilePhoto?
}

public extension ProviderKind {
    var suppliesProfilePhoto: Bool {
        switch self {
        case .emby, .jellyfin, .plex, .silo, .subsonic: true
        case .iptv, .mediaShare: false
        }
    }
}
