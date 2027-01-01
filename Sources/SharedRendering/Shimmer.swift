#if canImport(SwiftUI)
import SwiftUI

public extension EnvironmentValues {
    @Entry var plozzShimmerEnabled = true
}

private struct ShimmerModifier: ViewModifier {
    var active: Bool
    var duration: Double = 2.3
    var lightIntensity: Double = 0.45
    var darkIntensity: Double = 0.035

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.shimmerAnimationsEnabled) private var animationsEnabled
    @Environment(\.plozzShimmerEnabled) private var shimmerEnabled
    @State private var phase: CGFloat = -1

    private var intensity: Double {
        colorScheme == .dark ? darkIntensity : lightIntensity
    }

    func body(content: Content) -> some View {
        guard active && animationsEnabled else { return AnyView(content) }
        if reduceMotion || !ThemeMesh.supportsMesh {
            return AnyView(content.opacity(0.65))
        }
        guard shimmerEnabled else { return AnyView(content) }
        return AnyView(
            content
                .overlay {
                    GeometryReader { geo in
                        let width = geo.size.width
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: .white.opacity(intensity), location: 0.5),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: max(width, 1) * 0.95)
                        .drawingGroup()
                        .offset(x: phase * max(width, 1) * 2.0)
                        .animation(
                            .easeInOut(duration: duration).repeatForever(autoreverses: false),
                            value: phase
                        )
                        .blendMode(.plusLighter)
                        .allowsHitTesting(false)
                    }
                    .mask(content)
                }
                .onAppear {
                    phase = 1
                }
                .onDisappear { phase = -1 }
        )
    }
}

private struct ShimmerAnimationsEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

public extension EnvironmentValues {
    var shimmerAnimationsEnabled: Bool {
        get { self[ShimmerAnimationsEnabledKey.self] }
        set { self[ShimmerAnimationsEnabledKey.self] = newValue }
    }
}

public extension View {
    func shimmering(active: Bool = true) -> some View {
        modifier(ShimmerModifier(active: active))
    }
}

#endif
