#if canImport(SwiftUI)
import SwiftUI

public enum PlozzTextTier: Sendable {
    case primary
    case secondary
    case tertiary
}

private struct PlozzForegroundModifier: ViewModifier {
    @Environment(\.themePalette) private var palette
    @Environment(\.settingsRowIsDestructive) private var isDestructiveAction
    @Environment(\.settingsRowIsFocused) private var isRowFocused
    @Environment(\.settingsRowFocusForeground) private var rowFocusForeground
    let tier: PlozzTextTier

    func body(content: Content) -> some View {
        content.foregroundStyle(color)
    }

    private var color: Color {
        if isDestructiveAction, case .primary = tier {
            return .red
        }
        if isRowFocused {
            switch tier {
            case .primary: return rowFocusForeground
            case .secondary: return rowFocusForeground.opacity(0.72)
            case .tertiary: return rowFocusForeground.opacity(0.56)
            }
        }
        switch tier {
        case .primary: return palette.primaryText
        case .secondary: return palette.secondaryText
        case .tertiary: return palette.tertiaryText
        }
    }
}

public extension View {
    func plozzForeground(_ tier: PlozzTextTier) -> some View {
        modifier(PlozzForegroundModifier(tier: tier))
    }
}
#endif
