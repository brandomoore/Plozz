#if canImport(SwiftUI)
import SwiftUI

public enum PlozzCardCaption {
    public static func usesLiftText(isFocused: Bool, reduceTransparency: Bool) -> Bool {
        guard isFocused else { return false }
        if reduceTransparency { return true }
        if #available(iOS 26.0, tvOS 26.0, *) { return false }
        return true
    }

    public static func titleColor(isFocused: Bool, reduceTransparency: Bool) -> Color {
        usesLiftText(isFocused: isFocused, reduceTransparency: reduceTransparency)
            ? .black.opacity(0.9)
            : .primary
    }

    public static func subtitleColor(isFocused: Bool, reduceTransparency: Bool) -> Color {
        usesLiftText(isFocused: isFocused, reduceTransparency: reduceTransparency)
            ? .black.opacity(0.6)
            : .secondary
    }
}
#endif
