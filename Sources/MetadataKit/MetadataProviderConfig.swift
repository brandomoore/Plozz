import Foundation
import CryptoKit

public enum TMDbAccess: Sendable, Equatable {
    case proxy(baseURL: URL)
    case directToken(String)
    case userToken(String)
    case disabled

    public var isEnabled: Bool {
        if case .disabled = self { return false }
        return true
    }

    /// Scope cached results and circuit breakers by the user's credential so one key's private
    /// data or authentication failures cannot affect another.
    public var credentialID: String? {
        guard case .userToken(let token) = self else { return nil }
        return TMDbAccess.credentialID(forToken: token)
    }

    static func credentialID(forToken token: String) -> String {
        let digest = SHA256.hash(data: Data(token.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

public struct MetadataProviderConfig: Sendable {
    public var tmdb: TMDbAccess

    public init(tmdb: TMDbAccess) {
        self.tmdb = tmdb
    }

    public static func resolved(bundle: Bundle = .main) -> MetadataProviderConfig {
        if let proxy = sanitized(bundle.object(forInfoDictionaryKey: "TMDBProxyBaseURL") as? String),
           let url = URL(string: proxy), url.scheme != nil {
            return MetadataProviderConfig(tmdb: .proxy(baseURL: url))
        }
        if let token = sanitized(bundle.object(forInfoDictionaryKey: "TMDBBearerToken") as? String) {
            return MetadataProviderConfig(tmdb: .directToken(token))
        }
        return MetadataProviderConfig(tmdb: .disabled)
    }

    private static func sanitized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty, !trimmed.hasPrefix("$(")
        else { return nil }
        return trimmed
    }

    public func withUserToken(_ token: String?) -> MetadataProviderConfig {
        guard let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return self }
        var copy = self
        copy.tmdb = .userToken(trimmed)
        return copy
    }
}
