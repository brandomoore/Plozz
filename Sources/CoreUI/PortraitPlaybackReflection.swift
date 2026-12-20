import SwiftUI

private struct PlaybackReflectionColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme = .dark
}

public extension EnvironmentValues {
    /// The surrounding page's appearance, independent of dark video controls.
    var playbackReflectionColorScheme: ColorScheme {
        get { self[PlaybackReflectionColorSchemeKey.self] }
        set { self[PlaybackReflectionColorSchemeKey.self] = newValue }
    }
}
