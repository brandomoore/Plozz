import CoreModels
import Foundation

/// Quick Connect and authorization tokens depend on a stable install ID.
public struct JellyfinDeviceProfile: Sendable, Hashable {
    public var client: String
    public var device: String
    public var deviceID: String
    public var version: String

    public static var defaultDevice: String { // l10n:content — protocol device name sent to the server
        let name = DeviceDisplayName.serverName
        let model = ClientDevice.modelName
        return name.contains(model) ? name : "\(name) (\(model))"
    }

    public init(
        client: String = ClientDevice.current.sessionProduct,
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
        let deviceName = device.addingPercentEncoding(withAllowedCharacters: Self.deviceCharacters) ?? ClientDevice.modelName
        var parts = [
            "Client=\(quoted(client))",
            "Device=\(quoted(deviceName))",
            "DeviceId=\(quoted(deviceID))",
            "Version=\(quoted(version))"
        ]
        if let token, !token.isEmpty {
            parts.append("Token=\(quoted(token))")
        }
        return "MediaBrowser " + parts.joined(separator: ", ")
    }

    private static let deviceCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 -._~()'")

    private func quoted(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "") + "\""
    }
}
