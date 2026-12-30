import Foundation
import CoreNetworking

/// User sessions must omit both the API key and acting-user headers. Only API-key connections may
/// impersonate a user.
public struct SeerConfig: Sendable, Equatable {
    public var baseURL: URL?
    public var apiKey: String?
    public var userId: Int?
    public var session: SeerSessionCredential?

    public init(baseURL: URL? = nil, apiKey: String? = nil, userId: Int? = nil, session: SeerSessionCredential? = nil) {
        self.baseURL = baseURL
        self.apiKey = session == nil ? Self.sanitize(apiKey) : nil
        self.userId = session == nil ? userId : nil
        self.session = session
    }

    public var isConfigured: Bool {
        baseURL != nil && (apiKey != nil || session != nil)
    }

    private static func sanitize(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else { return nil }
        return trimmed
    }

    public static func normalizedBaseURL(from raw: String) -> URL? {
        ServerURLNormalizer.normalize(raw, defaultPort: 5055)
    }
}
