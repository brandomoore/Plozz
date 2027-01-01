import Foundation
import CoreModels

/// Plex binds PIN-issued tokens to `clientIdentifier`, so it must stay stable for the lifetime of
/// the installation.
public struct PlexDeviceProfile: Sendable, Hashable {
    public var product: String
    public var version: String
    public var device: String
    public var platform: String
    public var platformVersion: String
    public var deviceName: String
    public var clientIdentifier: String

    public init(
        product: String = ClientDevice.current.sessionProduct,
        version: String = AppVersionIdentity.current.marketingVersion,
        device: String? = nil,
        platform: String? = nil,
        platformVersion: String? = nil,
        deviceName: String? = nil,
        clientIdentifier: String
    ) {
        self.product = product
        self.version = version
        self.device = device ?? ClientDevice.modelName
        self.platform = platform ?? ClientDevice.current.platform
        let osVersion = ProcessInfo.processInfo.operatingSystemVersion
        self.platformVersion = platformVersion ?? (osVersion.patchVersion == 0
            ? "\(osVersion.majorVersion).\(osVersion.minorVersion)"
            : "\(osVersion.majorVersion).\(osVersion.minorVersion).\(osVersion.patchVersion)")
        self.deviceName = deviceName ?? DeviceDisplayName.serverName
        self.clientIdentifier = clientIdentifier
    }

    public func headers(token: String? = nil) -> [String: String] {
        var headers = [
            "Accept": "application/json",
            "X-Plex-Product": product,
            "X-Plex-Version": version,
            "X-Plex-Client-Identifier": clientIdentifier,
            "X-Plex-Device": device,
            "X-Plex-Device-Name": deviceName,
            "X-Plex-Platform": platform,
            "X-Plex-Platform-Version": platformVersion
        ]
        if let token, !token.isEmpty {
            headers["X-Plex-Token"] = token
        }
        return headers
    }
}
