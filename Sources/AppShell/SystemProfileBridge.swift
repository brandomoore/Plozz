import Foundation

/// tvOS keeps profile selection per system user but shares household sign-ins across users. Neither
/// a remembered selection nor the system preference authorizes entry.
public protocol SystemProfileBridging: Sendable {
    var mayRememberProfileSelection: Bool { get }
}

public struct AppOwnedProfileBridge: SystemProfileBridging {
    public init() {}
    public var mayRememberProfileSelection: Bool { true }
}

#if canImport(TVServices)
import TVServices

public struct TVSystemProfileBridge: SystemProfileBridging {
    public init() {}

    public var mayRememberProfileSelection: Bool {
        TVUserManager().shouldStorePreferencesForCurrentUser
    }
}
#endif
