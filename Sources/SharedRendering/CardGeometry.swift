#if canImport(SwiftUI)
import SwiftUI

/// Nested previews keep the same corner center as the card around them.
package enum CardGeometry {
    package static let touchMediaCornerRadius: CGFloat = 12

    package static func searchPosterWidth(for posterWidth: CGFloat) -> CGFloat {
        (posterWidth * 0.8).rounded()
    }

    /// Scale the standard iPad search mask down for compact desktop rows.
    package static func compactSearchRadius(width: CGFloat) -> CGFloat {
        let referenceWidth = searchPosterWidth(for: MediaWatchIndicatorStyle.posterWidth / 2)
        return touchMediaCornerRadius * min(1, width / referenceWidth)
    }

    package static let groupRadius: CGFloat = 26
    package static let gridInset: CGFloat = 8
    package static let inset: CGFloat = 8
    package static let radius = groupRadius - gridInset
    package static let contentRadius = radius - inset

    package static var card: RoundedRectangle { .init(cornerRadius: radius, style: .continuous) }
    package static var content: RoundedRectangle { .init(cornerRadius: contentRadius, style: .continuous) }
}
#endif
