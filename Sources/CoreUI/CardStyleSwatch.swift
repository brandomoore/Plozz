#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private enum CardStylePreviewColors {
    static let bgTop = Color(red: 0.17, green: 0.17, blue: 0.19)
    static let bgBottom = Color(red: 0.10, green: 0.10, blue: 0.12)
    static let cardSurface = Color(red: 0.27, green: 0.27, blue: 0.30)
    static let cardBorder = Color.white.opacity(0.16)
    static let titlePrimary = Color.white.opacity(0.72)
    static let titleSecondary = Color.white.opacity(0.30)
    static let tileBorder = Color.white.opacity(0.12)

    static let tileArt: [Color] = [
        Color(red: 0.24, green: 0.52, blue: 0.62),
        Color(red: 0.14, green: 0.28, blue: 0.44)
    ]
}

private struct CardStyleMini: View {
    let style: CardStyle
    let showsCaptions: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let margin = min(w, h) * 0.09
            let availW = max(0, w - margin * 2)
            let availH = max(0, h - margin * 2)

            content(availW: availW, availH: availH)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(width: w, height: h)
                .background(
                    LinearGradient(
                        colors: [CardStylePreviewColors.bgTop, CardStylePreviewColors.bgBottom],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
    }

    private var captionGapRatio: CGFloat { 0.16 }
    private var barGapRatio: CGFloat { 0.11 }
    private var barHeightRatio: CGFloat { 0.085 }
    private var unitHeightRatio: CGFloat { 1.5 + captionGapRatio + barHeightRatio * 2 + barGapRatio }
    private var cardPadRatio: CGFloat { 0.16 }

    @ViewBuilder
    private func content(availW: CGFloat, availH: CGFloat) -> some View {
        switch style {
        case .framed:
            let heightBound = availH / (unitHeightRatio + cardPadRatio * 2)
            let widthBound = availW / (1 + cardPadRatio * 2)
            framedCard(tileW: min(heightBound, widthBound))
        case .borderless:
            let tileW = min(availH / unitHeightRatio, availW)
            mediaUnit(tileW: tileW)
        }
    }

    private func mediaUnit(tileW: CGFloat) -> some View {
        let posterH = tileW * 1.5
        let corner = tileW * 0.10
        let barH = max(4, tileW * barHeightRatio)

        return VStack(alignment: .leading, spacing: tileW * captionGapRatio) {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: CardStylePreviewColors.tileArt,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .saturation(0.5)
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(CardStylePreviewColors.tileBorder, lineWidth: 1)
                )
                .frame(width: tileW, height: posterH)

            VStack(alignment: .leading, spacing: tileW * barGapRatio) {
                Capsule().fill(CardStylePreviewColors.titlePrimary)
                    .frame(width: tileW * 0.68, height: barH)
                Capsule().fill(CardStylePreviewColors.titleSecondary)
                    .frame(width: tileW * 0.44, height: barH)
            }
            .opacity(showsCaptions ? 1 : 0)
        }
        .frame(width: tileW)
    }

    private func framedCard(tileW: CGFloat) -> some View {
        let cardPad = tileW * cardPadRatio
        let cardCorner = tileW * 0.20
        return mediaUnit(tileW: tileW)
            .padding(cardPad)
            .background(
                RoundedRectangle(cornerRadius: cardCorner, style: .continuous)
                    .fill(CardStylePreviewColors.cardSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cardCorner, style: .continuous)
                    .strokeBorder(CardStylePreviewColors.cardBorder, lineWidth: 1)
            )
    }
}

public struct CardStyleSwatch: View {
    private let style: CardStyle
    private let cornerRadius: CGFloat
    private let showsCaptions: Bool
    private let showsMixedCaptions: Bool

    public init(
        style: CardStyle, cornerRadius: CGFloat = 16,
        showsCaptions: Bool = true, showsMixedCaptions: Bool = false
    ) {
        self.style = style
        self.cornerRadius = cornerRadius
        self.showsCaptions = showsCaptions
        self.showsMixedCaptions = showsMixedCaptions
    }

    public var body: some View {
        HStack(spacing: 0) {
            CardStyleMini(style: style, showsCaptions: showsCaptions)
            if showsMixedCaptions {
                CardStyleMini(style: style, showsCaptions: false)
            }
        }
            .overlay {
                if showsMixedCaptions {
                    Rectangle()
                        .fill(Color.white.opacity(0.16))
                        .frame(width: 1)
                        .padding(.vertical, 14)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(white: 0.5).opacity(0.35), lineWidth: 1)
            )
    }
}
#endif
