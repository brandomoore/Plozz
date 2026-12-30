import CoreModels
import Foundation

/// Persist one device ID for the install. Quick Connect and authorization tokens depend on stable
/// device identity.
public struct JellyfinDeviceProfile: Sendable, Hashable {
    public var client: String
    public var device: String
    public var deviceID: String
    public var version: String

    public static var defaultDevice: String { // l10n:content — protocol device name sent to the server
        ClientDevice.current.rawValue
    }

    public init(
        client: String = "Plozz",
        device: String = JellyfinDeviceProfile.defaultDevice,
        deviceID: String,
        version: String = AppVersionIdentity.current.marketingVersion
    ) {
        self.client = client
        self.device = device
        self.deviceID = deviceID
        self.version = version
    }

    /// The MediaBrowser authorization header may contain a token. Redact the entire value
    /// before logging.
    public func authorizationHeaderValue(token: String? = nil) -> String {  // l10n:content — HTTP header value, not user-facing text
        var parts = [
            "Client=\(quoted(client))",
            "Device=\(quoted(device))",
            "DeviceId=\(quoted(deviceID))",
            "Version=\(quoted(version))"
        ]
        if let token, !token.isEmpty {
            parts.append("Token=\(quoted(token))")
        }
        return "MediaBrowser " + parts.joined(separator: ", ")
    }

    private func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "") + "\""
    }
}
