import SwiftUI

private struct PlaybackReflectionColorSchemeKey: EnvironmentKey {
    static let defaultValue: ColorScheme = .dark
}

public extension EnvironmentValues {
    var playbackReflectionColorScheme: ColorScheme {
        get { self[PlaybackReflectionColorSchemeKey.self] }
        set { self[PlaybackReflectionColorSchemeKey.self] = newValue }
    }
}
