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
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAppeared = false

    private var intensity: Double {
        colorScheme == .dark ? darkIntensity : lightIntensity
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if !active || !animationsEnabled {
            content
        } else if reduceMotion || !ThemeMesh.supportsMesh {
            content.opacity(0.65)
        } else {
            content
                .overlay {
                    if shimmerEnabled && isAppeared && scenePhase == .active {
                        ShimmerSweep(duration: duration, intensity: intensity, mask: content)
                    }
                }
                .onAppear { isAppeared = true }
                .onDisappear { isAppeared = false }
        }
    }
}

private struct ShimmerSweep<Mask: View>: View {
    let duration: Double
    let intensity: Double
    let mask: Mask
    @State private var phase: CGFloat = -1

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: .white.opacity(intensity), location: 0.5),
                    .init(color: .clear, location: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: width * 0.95)
            #if !os(iOS)
            .drawingGroup()
            #endif
            .offset(x: phase * width * 2.0)
            .animation(
                phase == 1 ? .easeInOut(duration: duration).repeatForever(autoreverses: false) : nil,
                value: phase
            )
            .blendMode(.plusLighter)
            .allowsHitTesting(false)
        }
        .mask(mask)
        .onAppear { phase = 1 }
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
