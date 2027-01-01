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
    @State private var start = Date()

    static func phase(at date: Date, since start: Date, duration: Double) -> CGFloat {
        let elapsed = max(0, date.timeIntervalSince(start))
        let progress = elapsed.truncatingRemainder(dividingBy: duration) / duration
        return CGFloat(UnitCurve.easeInOut.value(at: progress)) * 2 - 1
    }

    private var intensity: Double {
        colorScheme == .dark ? darkIntensity : lightIntensity
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if !active || !animationsEnabled {
            content
        } else if reduceMotion || !ThemeMesh.supportsMesh {
            content.opacity(0.65)
        } else if !shimmerEnabled {
            content
        } else {
            content
                .overlay {
                    TimelineView(.animation) { timeline in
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
                            .offset(x: Self.phase(at: timeline.date, since: start, duration: duration) * max(width, 1) * 2.0)
                            .blendMode(.plusLighter)
                            .allowsHitTesting(false)
                        }
                    }
                    .mask(content)
                }
        }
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
