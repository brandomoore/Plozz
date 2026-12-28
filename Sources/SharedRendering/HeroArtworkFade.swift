#if canImport(SwiftUI)
import SwiftUI

public enum HomeHeroMotion {
    public static let duration = 0.34
    public static let slide = Animation.easeInOut(duration: duration)
    public static let reveal = Animation.easeInOut(duration: 0.24)

    public static func offsets(width: CGFloat, progress: CGFloat, forward: Bool) -> (incoming: CGFloat, outgoing: CGFloat) {
        let travel = width * (forward ? -0.35 : 0.35)
        return (travel * (progress - 1), travel * progress)
    }

    /// Mirror the cropped edges instead of zooming the picture during a slide.
    public static func panel(
        size: CGSize, offset: CGFloat, @ViewBuilder artwork: () -> some View, @ViewBuilder edge: () -> some View
    ) -> some View {
        let extensionWidth = size.width * 0.45
        let mirror = edge().frame(width: size.width, height: size.height).scaleEffect(x: -1)
        return HStack(spacing: 0) {
            mirror.frame(width: extensionWidth, alignment: .trailing).clipped()
            artwork().frame(width: size.width, height: size.height).clipped()
            mirror.frame(width: extensionWidth, alignment: .leading).clipped()
        }
        .frame(width: size.width + extensionWidth * 2, height: size.height)
        .offset(x: offset)
        .frame(width: size.width, height: size.height)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

package enum LandscapeDetailHero {
    package static let contentTopInset: CGFloat = 24

    package static func height(in viewport: CGFloat?, accessibilityExtra: CGFloat = 0) -> CGFloat {
        let preferred = 760 + contentTopInset + accessibilityExtra
        guard let viewport, viewport.isFinite, viewport > 0 else { return preferred }
        return min(preferred, viewport)
    }
}

/// Home on both native Mac and Designed for iPad leaves the next row in sight.
public enum DesktopHomeHero {
    public static let minimumPeek: CGFloat = 96
    public static let arrowInset: CGFloat = 8
    public static let arrowSize = CGSize(width: 44, height: 64)

    public static func height(in viewport: CGFloat, accessibilityExtra: CGFloat = 0) -> CGFloat {
        let preferred = min(max(viewport * 0.82, 480), 1_020)
        return min(preferred + accessibilityExtra, max(viewport - minimumPeek, 1))
    }

    public static func artwork(_ image: Image) -> some View {
        GeometryReader { proxy in
            image.resizable().scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
                .clipped()
        }
    }
}

/// Mask the artwork and its scrim together, leaving the real page surface visible underneath.
public enum HeroArtworkFade {
    public static func start(isLight: Bool) -> CGFloat {
        isLight ? 0.38 : 0.62
    }

    public static func gradient(isLight: Bool, start: CGFloat) -> LinearGradient {
        let span = max(1 - start, 0.0001)
        let stops: [Gradient.Stop] = isLight ? [
            .init(color: .black, location: 0),
            .init(color: .black, location: start),
            .init(color: .black.opacity(0.98), location: start + span * 0.12),
            .init(color: .black.opacity(0.90), location: start + span * 0.28),
            .init(color: .black.opacity(0.72), location: start + span * 0.47),
            .init(color: .black.opacity(0.46), location: start + span * 0.67),
            .init(color: .black.opacity(0.22), location: start + span * 0.84),
            .init(color: .black.opacity(0.07), location: start + span * 0.94),
            .init(color: .clear, location: 1)
        ] : [
            .init(color: .black, location: 0),
            .init(color: .black, location: start),
            .init(color: .black.opacity(0.72), location: start + span * 0.32),
            .init(color: .black.opacity(0.36), location: start + span * 0.60),
            .init(color: .black.opacity(0.10), location: start + span * 0.83),
            .init(color: .clear, location: 1)
        ]
        return LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
    }
}
#endif
