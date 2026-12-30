#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private struct PlozzCardFocusStyleKey: EnvironmentKey {
    static let defaultValue: CardFocusStyle = .default
}

public extension EnvironmentValues {
    var plozzCardFocusStyle: CardFocusStyle {
        get { self[PlozzCardFocusStyleKey.self] }
        set { self[PlozzCardFocusStyleKey.self] = newValue }
    }
}

public extension View {
    func plozzCircularFocusStyle() -> some View {
        modifier(CircularFocusStyleScope())
    }
}

enum CircularControlFocusStyle {
    static func resolve(_ selected: CardFocusStyle) -> CardFocusStyle {
        selected.usesSystemEffect ? .outlined : selected
    }
}

private struct CircularFocusStyleScope: ViewModifier {
    @Environment(\.plozzCardFocusStyle) private var selected

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.environment(\.plozzCardFocusStyle, CircularControlFocusStyle.resolve(selected))
        #else
        content
        #endif
    }
}
#endif
