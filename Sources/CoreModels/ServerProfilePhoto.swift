import Foundation

/// A cosmetic subscription, not a playback identity or an authorization grant.
public struct ProfilePhotoSource: Codable, Hashable, Sendable {
    public let accountID: String
    public let homeUserID: String?

    public init(accountID: String, homeUserID: String? = nil) {
        self.accountID = accountID
        self.homeUserID = homeUserID
    }

    /// Device-local thumbnails written by the app's profile photo cache.
    public static let cachedPhotoScheme = "plozz-profile-photo"

    public static func isCachedPhotoURL(_ url: String?) -> Bool {
        guard let url, let scheme = URLComponents(string: url)?.scheme else { return false }
        return scheme.lowercased() == cachedPhotoScheme
    }
}

/// Translates photo sources between this device's account IDs and the
/// device-independent account identity used in synced profile records.
/// Unknown accounts pass through unchanged so a round trip is exact.
public struct ProfilePhotoSourceSyncMap: Sendable {
    private let toSynced: [String: String]
    private let toLocal: [String: String]

    public static let identity = Self(accounts: [])

    public init(accounts: [Account]) {
        var toSynced: [String: String] = [:]
        var toLocal: [String: String] = [:]
        for account in accounts {
            let shared = account.mediaLinkSourceID
            toSynced[account.id] = shared
            if toLocal[shared] == nil { toLocal[shared] = account.id }
        }
        self.toSynced = toSynced
        self.toLocal = toLocal
    }

    public func synced(_ source: ProfilePhotoSource?) -> ProfilePhotoSource? {
        guard let source, let shared = toSynced[source.accountID] else { return source }
        return .init(accountID: shared, homeUserID: source.homeUserID)
    }

    public func local(_ source: ProfilePhotoSource?) -> ProfilePhotoSource? {
        guard let source, let id = toLocal[source.accountID] else { return source }
        return .init(accountID: id, homeUserID: source.homeUserID)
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
