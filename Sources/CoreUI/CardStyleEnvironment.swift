#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private struct PlozzCardStyleKey: EnvironmentKey {
    static let defaultValue: CardStyle = .default
}

private struct PlozzGradientCardSurfaceKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PlozzGradientCardFillOpacityKey: EnvironmentKey {
    static let defaultValue = ThemePalette.gradientSurfaceFillOpacity
}

extension EnvironmentValues {
    var plozzGradientCardSurface: Bool {
        get { self[PlozzGradientCardSurfaceKey.self] }
        set { self[PlozzGradientCardSurfaceKey.self] = newValue }
    }

    var plozzRestingCardSurface: SurfaceStyle {
        plozzGradientCardSurface
            ? themePalette.gradientSurface(fillOpacity: plozzGradientCardFillOpacity)
            : themePalette.raised
    }

    var plozzGradientCardFillOpacity: Double {
        get { self[PlozzGradientCardFillOpacityKey.self] }
        set { self[PlozzGradientCardFillOpacityKey.self] = newValue }
    }
}

public extension EnvironmentValues {
    var plozzCardStyle: CardStyle {
        get { self[PlozzCardStyleKey.self] }
        set { self[PlozzCardStyleKey.self] = newValue }
    }
}

private struct AdaptiveCardSurface: ViewModifier {
    let fillOpacity: Double
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        content.environment(\.plozzGradientCardSurface, gradientEnabled && !reduceTransparency)
            .environment(\.plozzGradientCardFillOpacity, fillOpacity)
    }
}

public extension View {
    func plozzAdaptiveCardSurface(fillOpacity: Double = ThemePalette.gradientSurfaceFillOpacity) -> some View {
        modifier(AdaptiveCardSurface(fillOpacity: min(1, max(0, fillOpacity))))
    }
}
#endif
