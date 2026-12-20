#if canImport(SwiftUI)
import SwiftUI

/// Nested previews keep the same corner center as the card around them.
package enum CardGeometry {
    package static let groupRadius: CGFloat = 26
    package static let gridInset: CGFloat = 8
    package static let inset: CGFloat = 8
    package static let radius = groupRadius - gridInset
    package static let contentRadius = radius - inset

    package static var card: RoundedRectangle { .init(cornerRadius: radius, style: .continuous) }
    package static var content: RoundedRectangle { .init(cornerRadius: contentRadius, style: .continuous) }
}
#endif
