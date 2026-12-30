import Foundation
import CoreModels

public protocol LastServerStoring: Sendable {
    var recentServers: [MediaServer] { get set }
}

/// Provider setup must not expose another viewer's server address history.
public struct DiscoveryOnlyServerStore: LastServerStoring {
    public init() {}
    public var recentServers: [MediaServer] { get { [] } set {} }
}

public extension LastServerStoring {
    var lastServer: MediaServer? { recentServers.first }

    mutating func remember(_ server: MediaServer, limit: Int = 8) {
        var list = recentServers.filter { !ServerIdentity.isSame($0, server) }
        list.insert(server, at: 0)
        if list.count > limit { list = Array(list.prefix(limit)) }
        recentServers = list
    }
}

public enum ServerIdentity {
    public static func isSame(_ a: MediaServer, _ b: MediaServer) -> Bool {
        guard a.provider == b.provider else { return false }
        if !a.id.isEmpty, !b.id.isEmpty, a.id == b.id { return true }
        if a.provider == .silo {
            guard let first = siloIdentityURL(a.baseURL), let second = siloIdentityURL(b.baseURL) else { return false }
            return MediaProviderURLIdentity.relativeResourcePath(of: first, under: second) == "/"
                && MediaProviderURLIdentity.relativeResourcePath(of: second, under: first) == "/"
        }
        return a.baseURL.host == b.baseURL.host && a.baseURL.port == b.baseURL.port
    }

    public static func key(for server: MediaServer) -> String {
        "\(server.provider.rawValue):\(server.identityKey)"
    }

    private static func siloIdentityURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        if components.path.isEmpty { components.path = "/" }
        return components.url
    }
}

public final class UserDefaultsLastServerStore: LastServerStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let recentsKey = "com.plozz.recentServers"
    private let legacyKey = "com.plozz.lastServer"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var recentServers: [MediaServer] {
        get {
            if let data = defaults.data(forKey: recentsKey),
               let list = try? JSONDecoder().decode([MediaServer].self, from: data) {
                return list
            }
            if let data = defaults.data(forKey: legacyKey),
               let one = try? JSONDecoder().decode(MediaServer.self, from: data) {
                return [one]
            }
            return []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: recentsKey)
            } else {
                defaults.removeObject(forKey: recentsKey)
            }
            defaults.removeObject(forKey: legacyKey)
        }
    }
}
