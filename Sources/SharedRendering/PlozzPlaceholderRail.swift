import SwiftUI

/// How many placeholder cards actually fit a rail.
///
/// A fixed count either over-renders on a phone (eight cards laid out for a
/// tablet, most of them clipped) or leaves a gap on a wide screen. The count is
/// geometry, not preference, so every rail derives it the same way.
public enum PlozzPlaceholderCapacity {
    public static func cards(
        forWidth width: CGFloat,
        cardWidth: CGFloat,
        spacing: CGFloat,
        rounding: FloatingPointRoundingRule = .up
    ) -> Int {
        guard width.isFinite, width > 0, cardWidth.isFinite, cardWidth > 0 else { return 0 }
        let pitch = cardWidth + max(0, spacing)
        return max(1, Int(((width + max(0, spacing)) / pitch).rounded(rounding)))
    }
}
