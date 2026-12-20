#if canImport(SwiftUI)
import CoreModels
import SwiftUI

package extension MediaBadge {
    var compactDisplayLabel: String {  // l10n:content - technical format/codec names and standard abbreviations
        switch label {
        case "Dolby Vision": "DV"
        case "Dolby Digital+": "DD+"
        case "Dolby Digital": "DD"
        case "Dolby TrueHD": "TrueHD"
        case "Dolby Atmos": "Atmos"
        default: label
        }
    }

    var compactFormatScale: CGFloat { 18 / (style == .prominent ? 22 : 26) }
}

/// Resolution, range and sound share one silhouette and scale across platforms.
package struct MediaFormatBadge: View {
    let badge: MediaBadge
    let scale: CGFloat
    private let labelFont: Font
    private let detailFont: Font
    @Environment(\.themePalette) private var palette

    package init(badge: MediaBadge, scale: CGFloat, font: (CGFloat, CGFloat) -> Font) {
        self.badge = badge
        self.scale = scale
        labelFont = font(15 * scale, 650)
        detailFont = font(12.5 * scale, 600)
    }

    package var body: some View {
        let label = Text(verbatim: badge.compactDisplayLabel)
            .font(labelFont)
            .tracking(-0.2 * scale)
            .lineLimit(1)
            .environment(\.layoutDirection, .leftToRight)
        if badge.style == .prominent {
            label
                .foregroundStyle(palette.backgroundBase)
                .padding(.horizontal, 6 * scale)
                .frame(height: 22 * scale)
                .background(palette.primaryText, in:
                    RoundedRectangle(cornerRadius: 6 * scale, style: .continuous))
        } else {
            HStack(spacing: 0) {
                label
                    .padding(.leading, 8 * scale)
                    .padding(.trailing, (badge.detail?.isEmpty == false ? 4 : 8) * scale)
                if let detail = badge.detail, !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(detailFont)
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.leading, 4 * scale)
                        .padding(.trailing, 7 * scale)
                        .frame(height: 26 * scale)
                        .background(palette.primaryText.opacity(0.11))
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(palette.primaryText.opacity(0.28))
                                .frame(width: scale)
                        }
                }
            }
            .foregroundStyle(palette.primaryText)
            .frame(height: 26 * scale)
            .background(badge.isAudio ? Color.clear : palette.primaryText.opacity(0.15))
            .overlay {
                Capsule().strokeBorder(palette.primaryText.opacity(0.72), lineWidth: scale)
            }
            .clipShape(Capsule())
            .environment(\.layoutDirection, .leftToRight)
        }
    }
}
#endif
