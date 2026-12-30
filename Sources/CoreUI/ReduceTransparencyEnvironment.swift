#if canImport(SwiftUI)
import CoreModels
import SwiftUI

private struct PlozzReduceTransparencyKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct PlozzReducePanelGlassKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

private struct PlozzHDRDisplayActiveKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct PlozzHardwareTierKey: EnvironmentKey {
    static let defaultValue: HardwarePerformanceTier = .standard
}

public extension EnvironmentValues {
    var plozzReduceTransparency: Bool {
        get { self[PlozzReduceTransparencyKey.self] }
        set { self[PlozzReduceTransparencyKey.self] = newValue }
    }

    var plozzReducePanelGlass: Bool {
        get { self[PlozzReducePanelGlassKey.self] ?? plozzReduceTransparency }
        set { self[PlozzReducePanelGlassKey.self] = newValue }
    }

    var plozzHDRDisplayActive: Bool {
        get { self[PlozzHDRDisplayActiveKey.self] }
        set { self[PlozzHDRDisplayActiveKey.self] = newValue }
    }

    var plozzHardwareTier: HardwarePerformanceTier {
        get { self[PlozzHardwareTierKey.self] }
        set { self[PlozzHardwareTierKey.self] = newValue }
    }

    var plozzPrefersFlatCompositing: Bool {
        plozzHardwareTier.isLegacy
    }
}

public extension View {
    /// Material samples the video every frame and can flash its base color before the first
    /// sample arrives. Use a translucent fill here.
    func plozzFrostedBackground<S: InsettableShape>(
        _ shape: S,
        raised: Bool = false
    ) -> some View {
        modifier(PlozzFrostedBackgroundModifier(shape: shape, raised: raised))
    }

    func plozzFrostedBorder<S: InsettableShape>(_ shape: S, visible: Bool = true) -> some View {
        modifier(PlozzFrostedBorderModifier(shape: shape, visible: visible))
    }
}

private struct PlozzFrostedBackgroundModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let raised: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.background {
            shape.fill(PlozzFrostedSurface.fill(colorScheme: colorScheme, raised: raised))
        }
    }
}

private struct PlozzFrostedBorderModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let visible: Bool

    @Environment(\.plozzHDRDisplayActive) private var hdrDisplayActive
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.overlay(
            shape.strokeBorder(
                visible
                    ? PlozzFrostedSurface.borderColor(hdrDisplayActive: hdrDisplayActive, colorScheme: colorScheme)
                    : .clear,
                lineWidth: PlozzFrostedSurface.borderWidth
            )
        )
    }
}

public enum PlozzFrostedSurface {
    public static let transportOpacity = 0.22

    public static let base = Color(white: 0.10).opacity(0.85)
    public static let raised = Color(white: 0.24).opacity(0.8)

    public static func fill(colorScheme: ColorScheme, raised: Bool = false) -> Color {
        if colorScheme == .light {
            return Color(white: raised ? 0.78 : 0.94).opacity(raised ? 0.9 : 0.92)
        }
        return raised ? Self.raised : base
    }

    public static let borderWidth: CGFloat = 1

    public static func borderColor(hdrDisplayActive: Bool, colorScheme: ColorScheme = .dark) -> Color {
        (colorScheme == .light ? Color.black : .white).opacity(hdrDisplayActive ? 0.10 : 0.16)
    }

    public static let borderColor = Color.white.opacity(0.16)

    public static let dividerColor = borderColor
    public static func dividerColor(hdrDisplayActive: Bool) -> Color {
        borderColor(hdrDisplayActive: hdrDisplayActive)
    }
    public static let dividerHeight: CGFloat = borderWidth
}

#endif
