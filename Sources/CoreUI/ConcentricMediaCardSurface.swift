#if canImport(SwiftUI)
import SwiftUI

public extension View {
    func plozzFramedMediaCard(
        innerCornerRadius: CGFloat,
        isFocused: Bool = false,
        glassAtRest: Bool = true
    ) -> some View {
        modifier(
            ConcentricMediaCardSurface(
                innerCornerRadius: innerCornerRadius,
                isFocused: isFocused,
                glassAtRest: glassAtRest
            )
        )
    }
}

private struct ConcentricMediaCardSurface: ViewModifier {
    @Environment(\.plozzMetrics) private var metrics
    let innerCornerRadius: CGFloat
    let isFocused: Bool
    let glassAtRest: Bool

    func body(content: Content) -> some View {
        content
            .padding(metrics.cardInset)
            .plozzGlassCard(
                cornerRadius: innerCornerRadius + metrics.cardInset,
                isFocused: isFocused,
                glassAtRest: glassAtRest
            )
    }
}
#endif
