import SwiftUI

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
