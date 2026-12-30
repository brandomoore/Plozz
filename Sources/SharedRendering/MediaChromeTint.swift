#if canImport(SwiftUI)
import SwiftUI

private struct PlozzChromeFocusedKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    var plozzChromeIsFocused: Bool {
        get { self[PlozzChromeFocusedKey.self] }
        set { self[PlozzChromeFocusedKey.self] = newValue }
    }
}

public extension View {
    func plozzChromeFocused(_ isFocused: Bool) -> some View {
        environment(\.plozzChromeIsFocused, isFocused)
    }
}

public enum PlozzMediaChrome {
    public static func foreground(isFocused: Bool) -> Color {
        #if os(tvOS)
        isFocused ? .white : restForeground
        #else
        .white
        #endif
    }

    public static func track(isFocused: Bool) -> Color {
        #if os(tvOS)
        isFocused ? focusedTrack : restTrack
        #else
        focusedTrack
        #endif
    }

    private static let restForeground = Color(white: 0.72)
    private static let focusedTrack = Color.white.opacity(0.32)
    private static let restTrack = Color.white.opacity(0.24)
}
#endif
