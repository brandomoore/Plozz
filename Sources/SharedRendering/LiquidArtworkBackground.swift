#if canImport(SwiftUI)
import SwiftUI

public struct LiquidArtworkBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    public var palette: [Color]
    public var animate: Bool = true
    public var style: Style = .dark
    public var paletteCrossfade: Double = 1.2
    public var showsBackdrop: Bool = true

    public enum Style { case dark, light, pureBlack }

    public init(palette: [Color], animate: Bool = true, style: Style = .dark, paletteCrossfade: Double = 1.2, showsBackdrop: Bool = true) {
        self.palette = palette
        self.animate = animate
        self.style = style
        self.paletteCrossfade = paletteCrossfade
        self.showsBackdrop = showsBackdrop
    }

    public var body: some View {
        ZStack {
            if showsBackdrop { base }
            gradientLayer
                .ignoresSafeArea()
                .opacity(gradientOpacity)
            if showsBackdrop { scrim }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: paletteCrossfade), value: palette)
    }

    private var base: some View {
        (style == .light ? Color.white : Color.black)
    }

    private var gradientOpacity: Double {
        switch style {
        case .dark: return 1.0
        case .light: return 0.95
        case .pureBlack: return 0.5
        }
    }

    @ViewBuilder
    private var scrim: some View {
        switch style {
        case .dark:
            Color.black.opacity(0.32)
            RadialGradient(colors: [.clear, Color.black.opacity(0.45)],
                           center: .center, startRadius: 200, endRadius: 1400)
            LinearGradient(colors: [.clear, .clear, Color.black.opacity(0.35)],
                           startPoint: .top, endPoint: .bottom)
        case .pureBlack:
            Color.black.opacity(0.6)
            RadialGradient(colors: [.clear, Color.black.opacity(0.78)],
                           center: .center, startRadius: 160, endRadius: 1400)
            LinearGradient(colors: [.clear, .clear, Color.black.opacity(0.55)],
                           startPoint: .top, endPoint: .bottom)
        case .light:
            Color.white.opacity(0.32)
            RadialGradient(colors: [.clear, Color.white.opacity(0.18)],
                           center: .center, startRadius: 240, endRadius: 1400)
            LinearGradient(colors: [.clear, .clear, Color.white.opacity(0.2)],
                           startPoint: .top, endPoint: .bottom)
        }
    }

    @ViewBuilder
    private var gradientLayer: some View {
        let colors = resolvedColors
        let shouldAnimate = animate && !reduceMotion && scenePhase == .active
        if #available(tvOS 18.0, *), ThemeMesh.supportsMesh {
            MeshLiquidLayer(colors: colors, animate: shouldAnimate)
        } else {
            BlobLiquidLayer(colors: colors, animate: shouldAnimate)
        }
    }

    private var resolvedColors: [Color] {
        let base = palette.isEmpty ? Self.neutral : palette
        guard base.count < 5 else { return base }
        var padded = base
        var i = 0
        while padded.count < 5 {
            padded.append(base[i % base.count])
            i += 1
        }
        return padded
    }

    private static let neutral: [Color] = [
        Color(red: 0.10, green: 0.11, blue: 0.14),
        Color(red: 0.16, green: 0.17, blue: 0.22),
        Color(red: 0.08, green: 0.09, blue: 0.12),
        Color(red: 0.13, green: 0.14, blue: 0.18)
    ]
}

// MARK: - tvOS 18+ mesh

@available(tvOS 18.0, *)
private struct MeshLiquidLayer: View {
    var colors: [Color]
    var animate: Bool

    var body: some View {
        if animate {
            TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
                mesh(at: context.date.timeIntervalSinceReferenceDate)
            }
        } else {
            mesh(at: 0)
        }
    }

    private func mesh(at t: TimeInterval) -> some View {
        MeshGradient(
            width: 3,
            height: 3,
            points: points(at: t),
            colors: meshColors,
            smoothsColors: true
        )
    }

    private var meshColors: [Color] {
        let c = colors
        return [
            c[1], c[2], c[3],
            c[4], c[0], c[1],
            c[2], c[3], c[4]
        ]
    }

    private func points(at t: TimeInterval) -> [SIMD2<Float>] {
        func osc(_ period: Double, _ phase: Double) -> Float {
            Float(sin(t / period + phase))
        }
        return [
            SIMD2(0, 0),
            SIMD2(0.5 + 0.20 * osc(9, 0.0), 0.0),
            SIMD2(1, 0),

            SIMD2(0.0, 0.5 + 0.20 * osc(10.5, 1.3)),
            SIMD2(0.5 + 0.26 * osc(7.5, 0.7), 0.5 + 0.26 * osc(9.5, 2.1)),
            SIMD2(1.0, 0.5 + 0.20 * osc(8, 3.4)),

            SIMD2(0, 1),
            SIMD2(0.5 + 0.20 * osc(11, 4.2), 1.0),
            SIMD2(1, 1)
        ]
    }
}

// MARK: - Pre-tvOS 18 fallback

private struct BlobLiquidLayer: View {
    var colors: [Color]
    var animate: Bool

    var body: some View {
        GeometryReader { proxy in
            if animate {
                TimelineView(.animation(minimumInterval: 1.0 / 15.0)) { context in
                    blobs(in: proxy.size, at: context.date.timeIntervalSinceReferenceDate)
                }
            } else {
                blobs(in: proxy.size, at: 0)
            }
        }
    }

    private func blobs(in size: CGSize, at t: TimeInterval) -> some View {
        ZStack {
            ForEach(Array(colors.prefix(5).enumerated()), id: \.offset) { index, color in
                Circle()
                    .fill(color)
                    .frame(width: size.width * 0.85, height: size.width * 0.85)
                    .position(position(index: index, in: size, t: t))
                    .blendMode(.plusLighter)
            }
        }
        .blur(radius: 140)
        .opacity(0.85)
    }

    private func position(index: Int, in size: CGSize, t: TimeInterval) -> CGPoint {
        let period = 10.0 + Double(index) * 2.5
        let phase = Double(index) * 1.7
        let x = 0.5 + 0.32 * sin(t / period + phase)
        let y = 0.5 + 0.32 * cos(t / (period * 1.2) + phase)
        return CGPoint(x: x * size.width, y: y * size.height)
    }
}
#endif
