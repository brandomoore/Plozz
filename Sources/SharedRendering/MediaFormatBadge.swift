#if canImport(SwiftUI)
import CoreModels
import SwiftUI

package extension MediaBadge {
    /// The name a chip draws. Dolby Vision and Dolby Atmos are written out in full.
    var chipLabel: String {  // l10n:content - technical format/codec names and standard abbreviations
        switch label {
        case "Dolby Digital+": "DD+"
        case "Dolby Digital": "DD"
        case "Dolby TrueHD": "TrueHD"
        default: label
        }
    }

    /// The narrower names of the Mac detail row and the iPhone and iPad detail header, which
    /// also shorten Vision and Atmos.
    var compactDisplayLabel: String {  // l10n:content - technical format/codec names and standard abbreviations
        switch label {
        case "Dolby Vision": "DV"
        case "Dolby Atmos": "Atmos"
        default: chipLabel
        }
    }

    var compactFormatScale: CGFloat { 18 / MediaBadgeChipStyle.Metrics.height }
}

/// One text-only chip for every badge, shared across platforms: filled for resolution and a
/// thin outline for everything else (an age rating included), at one height except that TV draws
/// the age rating larger. Text and fill use the full ink and the outline is quieter. Colours and
/// metrics live in `MediaBadgeChipStyle`.
package struct MediaFormatBadge: View {
    let badge: MediaBadge
    let scale: CGFloat
    private let reduceTransparency: Bool
    private let focusInk: Color?
    private let abbreviated: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency

    /// - Parameters:
    ///   - reduceTransparency: the app's own panel-glass preference, on top of the system one.
    ///   - focusInk: the foreground of a focused, colour-inverted row, which replaces the
    ///     palette ink so the chip stays visible there.
    ///   - abbreviated: draw `compactDisplayLabel` instead of `chipLabel`.
    package init(
        badge: MediaBadge, scale: CGFloat, reduceTransparency: Bool = false, focusInk: Color? = nil,
        abbreviated: Bool = false
    ) {
        self.badge = badge
        self.scale = scale
        self.reduceTransparency = reduceTransparency
        self.focusInk = focusInk
        self.abbreviated = abbreviated
    }

    package var body: some View {
        typealias Metrics = MediaBadgeChipStyle.Metrics
        let isRating = badge.style == .rating
        // The outline stays at the row's scale, so a larger rating keeps the same hairline.
        let lineScale = self.scale
        let scale = isRating ? self.scale * Metrics.ratingScale : self.scale
        let rating = ContentRatingPresentation(badge.label)
        let name = isRating ? rating.label : abbreviated ? badge.compactDisplayLabel : badge.chipLabel
        let treatment = MediaBadgeChipStyle.treatment(for: badge)
        let tokens = MediaBadgeChipStyle.tokens(
            for: treatment,
            isLight: palette.isLight,
            increasedContrast: colorSchemeContrast == .increased,
            reduceTransparency: reduceTransparency || systemReduceTransparency
        )
        let detail: String? = (badge.detail?.isEmpty == false) ? badge.detail : nil
        let shape = RoundedRectangle(cornerRadius: Metrics.cornerRadius * scale, style: .continuous)
        let strokeColor = focusInk?.opacity(tokens.border.alpha) ?? tokens.border.color
        let fillColor = treatment == .solid ? (focusInk ?? tokens.fill.color) : tokens.fill.color
        // A solid chip in a focused row is filled with the row ink, so its text is knocked out.
        let inkColor = focusInk.map { treatment == .solid ? palette.primaryText : $0 } ?? tokens.text.color
        return HStack(spacing: 0) {
            HStack(spacing: 3 * scale) {
                Text(verbatim: name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    // The cap stays at the row's scale: long wording should not widen the row on TV.
                    .frame(maxWidth: isRating ? Metrics.maxTextWidth * lineScale : nil)
                if isRating, rating.hasWarning {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: Metrics.labelSize * 0.9 * scale, weight: .semibold))
                }
            }
            .font(.system(size: Metrics.labelSize * scale, weight: treatment == .solid ? .heavy : .semibold))
            .tracking(Metrics.tracking * scale)
            .padding(.leading, Metrics.horizontalPadding * scale)
            .padding(.trailing, (detail == nil ? Metrics.horizontalPadding : Metrics.detailPadding) * scale)
            .frame(height: Metrics.height * scale)
            if let detail {
                Text(verbatim: detail)
                    .font(.system(size: Metrics.detailSize * scale, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.horizontal, Metrics.detailPadding * scale)
                    .frame(height: Metrics.height * scale)
                    .background(tokens.detailFill.color)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(strokeColor)
                            .frame(width: tokens.borderWidth * lineScale * 0.5)
                    }
            }
        }
        .foregroundStyle(inkColor)
        .background(fillColor, in: shape)
        .clipShape(shape)
        .overlay {
            if tokens.borderWidth > 0 {
                shape.strokeBorder(strokeColor, lineWidth: tokens.borderWidth * lineScale)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
    }
}
#endif
