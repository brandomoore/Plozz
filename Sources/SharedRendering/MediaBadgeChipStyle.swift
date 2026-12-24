#if canImport(SwiftUI)
import SwiftUI
import CoreModels
#if canImport(UIKit)
import UIKit
#endif

/// Design tokens for the text-only capability chips (`MediaFormatBadge`).
///
/// A chip is plain text in the system typeface inside a small rounded rectangle, with
/// the format name written out ("Dolby Vision", "TrueHD", "DTS:X") the way a file
/// names it. There are no tints: text and fill are drawn in the full ink of the
/// appearance (white or black), and only the outline is quieter.
///
/// - `solid`: picture quality (resolution). A filled chip with knocked-out text.
/// - `outlined`: everything else (dynamic range, audio formats, codecs, channel
///   layouts, accessibility marks, languages and the age rating). A thin stroke
///   and text.
///
/// The tokens are plain values so contrast can be computed and tested without
/// rendering. They are `package` so the UIKit hero draws its rating chip from the same numbers.
package enum MediaBadgeChipStyle {
    package enum Treatment: Equatable {
        case solid
        case outlined
    }

    /// Geometry shared by every chip, in points at scale 1. The age rating multiplies it by
    /// `ratingScale`.
    package enum Metrics {
        #if os(tvOS)
        package static let height: CGFloat = 28
        /// The age rating is read from across the room on TV, so it is drawn larger there:
        /// 20 pt text in a 34 pt chip.
        package static let ratingScale: CGFloat = 34 / 28
        #else
        package static let height: CGFloat = 22
        package static let ratingScale: CGFloat = 1
        #endif
        /// The age rating's chip height at scale 1.
        package static var ratingHeight: CGFloat { height * ratingScale }
        /// Label size relative to the chip height, so a scaled chip stays proportional.
        package static var labelSize: CGFloat { height * 0.59 }
        package static var detailSize: CGFloat { height * 0.53 }
        package static var cornerRadius: CGFloat { height * 0.27 }
        /// Long classification text is cut here, as before.
        package static let maxTextWidth: CGFloat = 150
        package static var horizontalPadding: CGFloat { height * 0.32 }
        package static var detailPadding: CGFloat { height * 0.26 }
        package static let borderWidth: CGFloat = 1
        package static let tracking: CGFloat = -0.15
    }

    package static func treatment(for badge: MediaBadge) -> Treatment {
        badge.style == .prominent ? .solid : .outlined
    }

    /// An sRGB colour with straight alpha, kept as numbers so contrast is testable.
    package struct RGBA: Equatable {
        package var red: Double
        package var green: Double
        package var blue: Double
        package var alpha: Double = 1

        package init(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        package var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }

        #if canImport(UIKit)
        package var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: alpha) }
        #endif

        package func with(alpha: Double) -> RGBA { RGBA(red, green, blue, alpha) }

        /// This colour painted over an opaque backdrop.
        package func over(_ backdrop: RGBA) -> RGBA {
            RGBA(
                red * alpha + backdrop.red * (1 - alpha),
                green * alpha + backdrop.green * (1 - alpha),
                blue * alpha + backdrop.blue * (1 - alpha)
            )
        }

        /// WCAG relative luminance.
        package var luminance: Double {
            func linear(_ value: Double) -> Double {
                value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        }

        /// WCAG contrast ratio between two opaque colours.
        package static func contrast(_ first: RGBA, _ second: RGBA) -> Double {
            let high = max(first.luminance, second.luminance)
            let low = min(first.luminance, second.luminance)
            return (high + 0.05) / (low + 0.05)
        }
    }

    package struct Tokens: Equatable {
        package var fill: RGBA
        /// Alpha 0 draws no stroke.
        package var border: RGBA
        package var borderWidth: CGFloat
        package var text: RGBA
        /// Laid over the chip behind an attached detail ("7.1", "HDR10"): a deeper well on dark
        /// surfaces and a lighter one on light surfaces, so the detail text keeps its contrast.
        package var detailFill: RGBA

        /// The effective text colour over `backdrop`.
        package func contrast(over backdrop: RGBA) -> Double {
            let base = fill.over(backdrop)
            return RGBA.contrast(text.over(base), base)
        }

        /// Contrast of the attached detail text against its own segment.
        package func detailContrast(over backdrop: RGBA) -> Double {
            let segment = detailFill.over(fill.over(backdrop))
            return RGBA.contrast(text.over(segment), segment)
        }
    }

    package static func tokens(
        for treatment: Treatment,
        isLight: Bool,
        increasedContrast: Bool = false,
        reduceTransparency: Bool = false
    ) -> Tokens {
        // Text and fill use the full ink so the small letters stay readable on glass over bright
        // artwork. The outline alone is held back to 60 %.
        let ink: RGBA = isLight ? RGBA(0, 0, 0) : RGBA(1, 1, 1)
        let opaqueInk: RGBA = isLight ? RGBA(0.30, 0.30, 0.32) : RGBA(0.70, 0.70, 0.72)
        let quiet: RGBA = reduceTransparency ? opaqueInk : ink.with(alpha: 0.60)
        let line: RGBA = increasedContrast ? ink : quiet
        switch treatment {
        case .solid:
            return Tokens(
                fill: ink, border: .clear, borderWidth: 0,
                text: isLight ? RGBA(0.99, 0.98, 0.96) : RGBA(0.05, 0.05, 0.07),
                detailFill: .clear
            )
        case .outlined:
            return Tokens(
                fill: .clear, border: line, borderWidth: increasedContrast ? 1.5 : 1,
                text: ink,
                detailFill: isLight ? RGBA(1, 1, 1, 0.30) : RGBA(0, 0, 0, 0.22)
            )
        }
    }
}

extension MediaBadgeChipStyle.RGBA {
    package static let clear = MediaBadgeChipStyle.RGBA(0, 0, 0, 0)
}
#endif
