#if canImport(SwiftUI)
import CoreGraphics
import Foundation
import SharedRendering

public enum HeroStageMetrics {
    public static let portraitHomeHeightShare: CGFloat = 0.76

    public static let portraitHomeMinimumHeight: CGFloat = 520

    public static let portraitHomeMaximumHeight: CGFloat = 900

    public static let minimumPeek = DesktopHomeHero.minimumPeek

    /// Measure the full window, not the safe area. Even at accessibility text sizes, leave room
    /// below the hero so the floating tab bar cannot cover its actions.
    public static func portraitHomeHeight(
        windowHeight: CGFloat?,
        fallback: CGFloat,
        accessibilityExtra: CGFloat = 0
    ) -> CGFloat {
        guard let windowHeight, windowHeight > 0 else {
            return fallback + accessibilityExtra
        }
        let share = windowHeight * portraitHomeHeightShare
        let clamped = min(
            max(share, portraitHomeMinimumHeight),
            portraitHomeMaximumHeight
        )
        let ceiling = max(windowHeight - minimumPeek, clamped)
        return min(clamped + accessibilityExtra, ceiling)
    }

    public static let portraitPictureAspectRatio: CGFloat = 5.0 / 7.0

    public static let topReflectionHeight: CGFloat = 24

    public static let maximumReflectionShare: CGFloat = 0.24

    public static func geometry(
        width: CGFloat,
        height: CGFloat,
        topBand: CGFloat = topReflectionHeight
    ) -> ExtendedArtworkGeometry {
        let contentHeight = max(0, height - topBand)
        return ExtendedArtworkGeometry(
            slot: CGSize(width: width, height: contentHeight),
            artworkAspectRatio: portraitPictureAspectRatio,
            sideCrop: sideCrop(width: width, height: contentHeight)
        )
    }

    static func sideCrop(width: CGFloat, height: CGFloat) -> CGFloat {
        guard width > 0, height > 0, portraitPictureAspectRatio > 0 else {
            return 0
        }
        let natural = width / portraitPictureAspectRatio
        let floor = height * (1 - maximumReflectionShare)
        guard natural < floor else { return 0 }
        let visible = natural / floor
        return max(0, (1 - visible) / 2)
    }

    /// On narrow phones the picture can fill the hero, leaving no reflection and no room for a
    /// fade that starts at the mirror line.
    public static let minimumMeltSpan: CGFloat = 130

    public static func compactDetailMeltStart(
        width: CGFloat,
        height: CGFloat,
        isLight: Bool,
        topBand: CGFloat = topReflectionHeight
    ) -> CGFloat {
        let start = meltStart(
            width: width,
            height: height,
            mirrorScale: isLight ? 0.86 : 1,
            floor: isLight ? 0.38 : 0.62,
            topBand: topBand
        )
        return max(0, min(start, 0.5) - (isLight ? 0.1 : 0))
    }

    public static func meltStart(
        width: CGFloat,
        height: CGFloat,
        mirrorScale: CGFloat,
        floor: CGFloat,
        topBand: CGFloat = topReflectionHeight
    ) -> CGFloat {
        guard width > 0, height > 0 else { return floor }
        let pictureHeight = geometry(width: width, height: height, topBand: topBand).pictureHeight
        let mirrorLine = min(1, (topBand + pictureHeight) / height)
        let latest = 1 - min(minimumMeltSpan / height, 0.5)
        return min(max(mirrorLine * mirrorScale, floor), latest)
    }
}
#endif
