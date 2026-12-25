import Foundation
#if os(macOS) && canImport(SwiftUI)
import SwiftUI

public extension DesktopMediaRailLayout {
    static let headingSpacing: CGFloat = 12
    static let headingHeight: CGFloat = 24
}

public extension View {
    func macRailHeading() -> some View {
        font(.title2.bold())
            .frame(minHeight: DesktopMediaRailLayout.headingHeight)
            .accessibilityAddTraits(.isHeader)
    }
}
#endif

public enum MediaRailLayout {
    public static let peekFraction: CGFloat = 0.25

    /// Measure from the leading edge of the first visible card surface. The
    /// peek is a fraction of the next surface unless the page supplies a shared width.
    public static func slotWidth(
        available: CGFloat, count: Int, spacing: CGFloat, sideMargin: CGFloat = 0, peekWidth: CGFloat? = nil
    ) -> CGFloat {
        let whole = CGFloat(max(1, count))
        if let peekWidth { return max(1, (available - peekWidth) / whole - spacing) }
        return max(1, (available - whole * spacing + peekFraction * 2 * sideMargin) / (whole + peekFraction))
    }

    /// At larger text sizes, prefer fewer columns over squeezing their content.
    public static func wholeCards(
        available: CGFloat, preferredSlot: CGFloat, spacing: CGFloat, sideMargin: CGFloat = 0,
        rounding: FloatingPointRoundingRule = .toNearestOrAwayFromZero, peekWidth: CGFloat? = nil
    ) -> Int {
        guard available.isFinite, preferredSlot > 0, preferredSlot + spacing > 0 else { return 1 }
        let peek = peekWidth ?? peekFraction * (preferredSlot - 2 * sideMargin)
        return max(1, Int(((available - peek) / (preferredSlot + spacing)).rounded(rounding)))
    }

    package static func fittingCount(
        _ preferred: Int, available: CGFloat, spacing: CGFloat, sideMargin: CGFloat = 0,
        maximumArtworkWidth: CGFloat?, peekWidth: CGFloat? = nil
    ) -> Int {
        guard let maximumArtworkWidth else { return preferred }
        // Add a whole column rather than clamping the final width and losing the peek.
        return max(preferred, wholeCards(
            available: available, preferredSlot: maximumArtworkWidth + 2 * sideMargin,
            spacing: spacing, sideMargin: sideMargin, rounding: .up, peekWidth: peekWidth
        ))
    }

    public static func fit(
        available: CGFloat, preferredCount: Int, spacing: CGFloat, maximumArtworkWidth: CGFloat?,
        peekWidth: CGFloat?, featured: Bool
    ) -> (count: Int, width: CGFloat, spacing: CGFloat) {
        // Select Featured columns with their own quarter-card reveal. A smaller
        // Home peek can widen those cards or their gaps, not add another column.
        let count = fittingCount(
            preferredCount, available: available, spacing: spacing, maximumArtworkWidth: maximumArtworkWidth,
            peekWidth: featured ? nil : peekWidth
        )
        let width = slotWidth(available: available, count: count, spacing: spacing, peekWidth: peekWidth)
        if let maximumArtworkWidth, width > maximumArtworkWidth {
            return (count, maximumArtworkWidth, spacing + (width - maximumArtworkWidth))
        }
        return (count, width, spacing)
    }
}

public enum DesktopMediaRailLayout {
    public static let browseThreshold = 10
    public static let pageInset: CGFloat = 52
    public static let posterMaximum: CGFloat = 212
    public static let landscapeMaximum: CGFloat = 360
    public static let castMaximum: CGFloat = 160

    /// Fit complete cards and the trailing peek within the width limit.
    public static func width(
        in viewportWidth: CGFloat, maximum: CGFloat,
        leadingInset: CGFloat = pageInset, spacing: CGFloat, peekWidth: CGFloat? = nil
    ) -> CGFloat {
        guard viewportWidth.isFinite, viewportWidth > leadingInset + 2 * spacing else { return maximum }
        let available = viewportWidth - leadingInset
        let count = MediaRailLayout.wholeCards(
            available: available, preferredSlot: maximum, spacing: spacing, rounding: .up, peekWidth: peekWidth
        )
        return MediaRailLayout.slotWidth(available: available, count: count, spacing: spacing, peekWidth: peekWidth)
    }
}
