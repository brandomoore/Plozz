import Foundation

/// Optional, isolated seam onto tvOS's *system* multi-user support.
///
/// The user-management entitlement gives each Apple TV user separate defaults
/// for their selection. The household profile list and sign-ins live in the
/// user-independent Keychain. Neither the selection nor this preference signal
/// authorizes entry; `ProfileFlowModel.prepareLaunchPicker()` handles that.
public protocol SystemProfileBridging: Sendable {
    /// Whether tvOS recommends storing preferences for the current user.
    var mayRememberProfileSelection: Bool { get }
}

/// Fallback when TVServices is unavailable.
public struct AppOwnedProfileBridge: SystemProfileBridging {
    public init() {}
    public var mayRememberProfileSelection: Bool { true }
}

#if canImport(TVServices)
import TVServices

/// Reads the system preference without identifying the Apple TV user.
public struct TVSystemProfileBridge: SystemProfileBridging {
    public init() {}

    public var mayRememberProfileSelection: Bool {
        TVUserManager().shouldStorePreferencesForCurrentUser
    }
}
#endif
