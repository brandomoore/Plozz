import Foundation

public struct MDBListConfig: Sendable, Equatable {
    public let deviceClientID: String?
    public let pkceClientID: String?
    public static let redirectURI = URL(string: "https://plozz.app/auth/mdblist/callback")!
    static let authorizationEndpoint = URL(string: "https://mdblist.com/oauth/authorize/")!
    static let apiBaseURL = URL(string: "https://api.mdblist.com")!

    public init(deviceClientID: String? = nil, pkceClientID: String? = nil) {
        self.deviceClientID = Self.sanitize(deviceClientID)
        self.pkceClientID = Self.sanitize(pkceClientID)
    }

    public var isConfigured: Bool { deviceClientID != nil || pkceClientID != nil }

    public static func resolved(
        bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Self {
        Self(
            deviceClientID: sanitize(bundle.object(forInfoDictionaryKey: "MDBListDeviceClientID") as? String)
                ?? environment["MDBLIST_DEVICE_CLIENT_ID"],
            pkceClientID: sanitize(bundle.object(forInfoDictionaryKey: "MDBListPKCEClientID") as? String)
                ?? environment["MDBLIST_PKCE_CLIENT_ID"]
        )
    }

    private static func sanitize(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, !value.contains("$("), !value.contains("${") else { return nil }
        return value
    }
}
