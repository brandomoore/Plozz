#if canImport(SwiftUI)
import SwiftUI

/// Whether Seerr/Jellyseerr is connected for the active profile, injected at the
/// app root (`RootView` / `PlozziOSRootView`) alongside `\.plozzCardStyle` and
/// `\.plozzWatchStatusIndicator`.
///
/// Shared by poster text and the marks inside `MediaCardPlaybackIndicators`
/// without threading a connection flag through every row, grid and shelf.
///
/// Defaults to `false`, which is both the safe answer and the common one: most
/// people never install Seerr, and with it absent an unowned title is still
/// marked — just as information rather than an invitation.
private struct PlozzSeerConnectedKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

public extension EnvironmentValues {
    /// Search and its Discover rails have room to spell out an informational
    /// mark. Seerr request marks still use the standard poster corner.
    @Entry var plozzShowsLibraryStatusText = false

    var plozzSeerConnected: Bool {
        get { self[PlozzSeerConnectedKey.self] }
        set { self[PlozzSeerConnectedKey.self] = newValue }
    }
}
#endif
