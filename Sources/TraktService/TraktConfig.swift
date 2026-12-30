import Foundation

public struct TraktConfig: Sendable, Equatable {
    public var clientID: String?
    public var apiBaseURL: URL
    public var authBaseURL: URL
    public var redirectURI: URL

    public init(
        clientID: String? = nil,
        apiBaseURL: URL = URL(string: "https://api.trakt.tv")!,
        authBaseURL: URL = URL(string: "https://auth.trakt.tv")!,
        redirectURI: URL = URL(string: "https://plozz.app/auth/trakt/callback")!
    ) {
        self.clientID = Self.sanitize(clientID)
        self.apiBaseURL = apiBaseURL
        self.authBaseURL = authBaseURL
        self.redirectURI = redirectURI
    }

    public var isConfigured: Bool {
        clientID != nil
    }

    public static func resolved(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TraktConfig {
        let plistID = bundle.object(forInfoDictionaryKey: "TraktClientID") as? String
        return TraktConfig(
            clientID: sanitize(plistID) ?? sanitize(environment["TRAKT_CLIENT_ID"])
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
