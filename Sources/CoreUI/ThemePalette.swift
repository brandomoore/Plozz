#if canImport(SwiftUI)
import SwiftUI

/// Shared page background, independently configurable from the selected theme.
public struct AppBackground: View {
    private let palette: ThemePalette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled
    @Environment(\.plozzDialogBackgroundOwned) private var dialogBackgroundOwned

    public init(palette: ThemePalette) {
        self.palette = palette
    }

    public var body: some View {
        if dialogBackgroundOwned {
            Color.clear
        } else if gradientEnabled {
            AmbientGradientBackground(palette: palette)
        } else {
            palette.backgroundBase.ignoresSafeArea()
        }
    }
}

#endif
