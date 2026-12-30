#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private enum CardFocusPreviewColors {
    static let bgTop = Color(red: 0.17, green: 0.17, blue: 0.19)
    static let bgBottom = Color(red: 0.10, green: 0.10, blue: 0.12)
    static let haloFill = Color.white.opacity(0.30)
    static let haloEdge = Color.white.opacity(0.95)
    static let tileBorder = Color.white.opacity(0.12)
    static let titlePrimary = Color.white.opacity(0.72)
    static let titleSecondary = Color.white.opacity(0.30)

    static let tileArt: [Color] = [
        Color(red: 0.24, green: 0.52, blue: 0.62),
        Color(red: 0.14, green: 0.28, blue: 0.44)
    ]
}

private struct CardFocusMini: View {
    let style: CardFocusStyle

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let margin = min(w, h) * 0.07
            let availW = max(0, w - margin * 2)
            let availH = max(0, h - margin * 2)

            content(availW: availW, availH: availH)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .frame(width: w, height: h)
                .background(
                    LinearGradient(
                        colors: [CardFocusPreviewColors.bgTop, CardFocusPreviewColors.bgBottom],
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
    private var tileGapRatio: CGFloat { 0.20 }
    private var outlineBandRatio: CGFloat { 0.105 }

    private var focusedScale: CGFloat { style.drawsFocusOutline ? 1.08 : 1.20 }

    @ViewBuilder
    private func content(availW: CGFloat, availH: CGFloat) -> some View {
        let widthBound = availW / (3 + tileGapRatio * 2)
        let heightBound = availH / unitHeightRatio / focusedScale
        let tileW = min(widthBound, heightBound)

        HStack(alignment: .top, spacing: tileW * tileGapRatio) {
            mediaUnit(tileW: tileW, isFocused: false)
            mediaUnit(tileW: tileW, isFocused: true)
                .zIndex(1)
            mediaUnit(tileW: tileW, isFocused: false)
        }
    }

    private func mediaUnit(tileW: CGFloat, isFocused: Bool) -> some View {
        let posterH = tileW * 1.5
        let corner = tileW * 0.10
        let barH = max(3, tileW * barHeightRatio)
        let pad = tileW * outlineBandRatio
        let captionPush = tileW * (style.drawsFocusOutline ? 0.06 : 0.12)

        return VStack(alignment: .leading, spacing: tileW * captionGapRatio) {
            poster(tileW: tileW, posterH: posterH, corner: corner, pad: pad, isFocused: isFocused)

            VStack(alignment: .leading, spacing: tileW * barGapRatio) {
                Capsule().fill(CardFocusPreviewColors.titlePrimary)
                    .frame(width: tileW * 0.68, height: barH)
                Capsule().fill(CardFocusPreviewColors.titleSecondary)
                    .frame(width: tileW * 0.44, height: barH)
            }
            .offset(y: isFocused ? captionPush : 0)
            .opacity(isFocused ? 1 : 0.55)
        }
        .frame(width: tileW)
        .scaleEffect(isFocused ? focusedScale : 1)
    }

    @ViewBuilder
    private func poster(
        tileW: CGFloat,
        posterH: CGFloat,
        corner: CGFloat,
        pad: CGFloat,
        isFocused: Bool
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        let art = shape
            .fill(
                LinearGradient(
                    colors: CardFocusPreviewColors.tileArt,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .saturation(0.5)
            .overlay(shape.strokeBorder(CardFocusPreviewColors.tileBorder, lineWidth: 1))
            .frame(width: tileW, height: posterH)

        if isFocused && style.drawsFocusOutline {
            art.background {
                RoundedRectangle(cornerRadius: corner + pad, style: .continuous)
                    .fill(CardFocusPreviewColors.haloFill)
                    .overlay {
                        RoundedRectangle(cornerRadius: corner + pad, style: .continuous)
                            .strokeBorder(CardFocusPreviewColors.haloEdge, lineWidth: max(1, pad * 0.34))
                    }
                    .padding(-pad)
            }
        } else if isFocused {
            art.overlay {
                shape.fill(
                    LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.20), location: 0),
                            .init(color: .white.opacity(0.12), location: 0.45),
                            .init(color: .white.opacity(0.07), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            }
            .shadow(color: .black.opacity(0.5), radius: tileW * 0.13, y: tileW * 0.055)
            .rotation3DEffect(.degrees(4), axis: (x: 0, y: 1, z: 0), perspective: 0.4)
        } else {
            art.opacity(0.62)
        }
    }
}

public struct CardFocusStyleSwatch: View {
    private let style: CardFocusStyle
    private let cornerRadius: CGFloat

    public init(style: CardFocusStyle, cornerRadius: CGFloat = 16) {
        self.style = style
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        Group {
            if style.usesSystemEffect {
                Image(systemName: "appletv")
                    .font(.system(size: 64, weight: .regular))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(
                        LinearGradient(
                            colors: [CardFocusPreviewColors.bgTop, CardFocusPreviewColors.bgBottom],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
            } else {
                CardFocusMini(style: style)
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
