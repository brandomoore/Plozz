#if canImport(SwiftUI)
import SwiftUI

/// Dimming the picture alone cannot separate dark ink from a dark scene.
/// Restore saturation alongside brightness so coloured wordmarks keep their hue.
package struct LogoToneLift: ViewModifier {
    let needsHelp: Double?
    let luminance: Double
    let active: Bool

    package init(needsHelp: Double?, luminance: Double, active: Bool) {
        self.needsHelp = needsHelp
        self.luminance = luminance
        self.active = active
    }

    package static let maximumLift: Double = 0.45
    package static let liftCap: Double = 0.20
    package static let saturationPerLift: Double = 2.2

    /// Unmeasured artwork gets no lift. Near-white ink has little headroom,
    /// even when its colour is close to the background.
    package static func lift(needsHelp: Double?, luminance: Double) -> Double {
        guard let needsHelp, needsHelp > 0 else { return 0 }
        let headroom = max(0, 1 - luminance)
        return min(liftCap, maximumLift * needsHelp * headroom)
    }

    package func body(content: Content) -> some View {
        let lift = active ? Self.lift(needsHelp: needsHelp, luminance: luminance) : 0
        if lift <= 0.002 {
            content
        } else {
            content
                .brightness(lift)
                .saturation(1 + lift * Self.saturationPerLift)
        }
    }
}

/// Scale both shadows to the logo rather than applying a hero-sized blur to a small card.
package struct LogoLegibilityHalo: ViewModifier {
    let active: Bool
    let scale: CGFloat
    let isGentle: Bool

    @Environment(\.colorScheme) private var colorScheme

    package init(active: Bool, scale: CGFloat = 1, isGentle: Bool = false) {
        self.active = active
        self.scale = scale
        self.isGentle = isGentle
    }

    private static let referenceHeight: CGFloat = 200

    package static func scale(forLogoHeight height: CGFloat) -> CGFloat {
        guard height > 0 else { return 1 }
        return min(1, max(0.25, height / referenceHeight))
    }

    package func body(content: Content) -> some View {
        if !active {
            content
        } else if isGentle {
            // The card dims its own artwork. Only soften where the letterforms meet it.
            content
                .shadow(color: .black.opacity(0.16), radius: 14 * scale)
                .shadow(color: .black.opacity(0.10), radius: 30 * scale)
        } else if colorScheme == .light {
            content
                .shadow(color: .black.opacity(0.26), radius: 9 * scale)
                .shadow(color: .black.opacity(0.18), radius: 22 * scale)
        } else {
            content
                .shadow(color: .black.opacity(0.42), radius: 8 * scale)
                .shadow(color: .black.opacity(0.30), radius: 20 * scale)
        }
    }
}
#endif
