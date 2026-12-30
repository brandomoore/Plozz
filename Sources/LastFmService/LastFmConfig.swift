import Foundation

public struct LastFmConfig: Sendable, Equatable {
    public var apiKey: String?
    public var sharedSecret: String?
    public var apiBaseURL: URL
    public var authPageURL: URL

    public init(
        apiKey: String? = nil,
        sharedSecret: String? = nil,
        apiBaseURL: URL = URL(string: "https://ws.audioscrobbler.com")!,
        authPageURL: URL = URL(string: "https://www.last.fm/api/auth/")!
    ) {
        self.apiKey = Self.sanitize(apiKey)
        self.sharedSecret = Self.sanitize(sharedSecret)
        self.apiBaseURL = apiBaseURL
        self.authPageURL = authPageURL
    }

    public var isConfigured: Bool {
        apiKey != nil && sharedSecret != nil
    }

    public static func resolved(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LastFmConfig {
        let plistKey = bundle.object(forInfoDictionaryKey: "LastFmAPIKey") as? String
        let plistSecret = bundle.object(forInfoDictionaryKey: "LastFmSharedSecret") as? String
        return LastFmConfig(
            apiKey: sanitize(plistKey) ?? sanitize(environment["LASTFM_API_KEY"]),
            sharedSecret: sanitize(plistSecret) ?? sanitize(environment["LASTFM_SHARED_SECRET"])
        )
    }

    private static func sanitize(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              !trimmed.contains("$(")
        else { return nil }
        return trimmed
    }
}
