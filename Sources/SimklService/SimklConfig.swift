import Foundation

/// Simkl forbids shipping a client secret, and the PIN flow needs only the client ID.
public struct SimklConfig: Sendable, Equatable {
    public var clientID: String?
    public var apiBaseURL: URL

    public init(
        clientID: String? = nil,
        apiBaseURL: URL = URL(string: "https://api.simkl.com")!
    ) {
        self.clientID = Self.sanitize(clientID)
        self.apiBaseURL = apiBaseURL
    }

    public var isConfigured: Bool {
        clientID != nil
    }

    public static func resolved(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> SimklConfig {
        let plistID = bundle.object(forInfoDictionaryKey: "SimklClientID") as? String
        return SimklConfig(
            clientID: sanitize(plistID) ?? sanitize(environment["SIMKL_CLIENT_ID"])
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
