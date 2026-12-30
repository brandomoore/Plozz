#if canImport(SwiftUI)
import SwiftUI
import CoreModels

private enum DisplaySizePreviewColors {
    static let bgTop = Color(red: 0.17, green: 0.17, blue: 0.19)
    static let bgBottom = Color(red: 0.10, green: 0.10, blue: 0.12)
    static let tileTop = Color(white: 0.30)
    static let tileBottom = Color(white: 0.22)
    static let tileBorder = Color.white.opacity(0.10)
    static let sectionTitle = Color.white.opacity(0.5)
}

private struct DisplaySizeMini: View {
    let density: UIDensity

    private static let landscapeCountAtDefault: CGFloat = 3.3
    private static let posterCountAtDefault: CGFloat = 6.0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let pad = min(w, h) * 0.09
            let availW = max(0, w - pad * 2)
            let availH = max(0, h - pad * 2)
            let s = CGFloat(density.scale)
            let gap = availW * 0.018

            let lCount = Self.landscapeCountAtDefault / s
            let pCount = Self.posterCountAtDefault / s
            let lW = max(1, availW / lCount - gap)
            let lH = lW * 9.0 / 16.0
            let pW = max(1, availW / pCount - gap)
            let pH = pW * 1.5
            let lDraw = Int(lCount.rounded(.up)) + 1
            let pDraw = Int(pCount.rounded(.up)) + 1

            let headerH = max(2.5, availH * 0.05)
            let headerGap = availH * 0.035
            let railGap = availH * 0.085
            let pRailUnit = headerH + headerGap + pH + railGap
            let pRails = max(1, Int(ceil(availH / pRailUnit)) + 1)

            VStack(alignment: .leading, spacing: railGap) {
                rail(count: lDraw, cardW: lW, cardH: lH,
                     corner: max(1.5, lW * 0.07), gap: gap,
                     headerW: availW * 0.32, headerH: headerH, headerGap: headerGap)
                ForEach(0..<pRails, id: \.self) { _ in
                    rail(count: pDraw, cardW: pW, cardH: pH,
                         corner: max(1.5, pW * 0.1), gap: gap,
                         headerW: availW * 0.22, headerH: headerH, headerGap: headerGap)
                }
            }
            .frame(width: availW, height: availH, alignment: .topLeading)
            .clipped()
            .frame(width: w, height: h, alignment: .center)
            .background(
                LinearGradient(
                    colors: [DisplaySizePreviewColors.bgTop, DisplaySizePreviewColors.bgBottom],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
    }

    private func rail(count: Int, cardW: CGFloat, cardH: CGFloat, corner: CGFloat,
                      gap: CGFloat, headerW: CGFloat, headerH: CGFloat,
                      headerGap: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: headerGap) {
            Capsule()
                .fill(DisplaySizePreviewColors.sectionTitle)
                .frame(width: headerW, height: headerH)
            HStack(spacing: gap) {
                ForEach(0..<count, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [DisplaySizePreviewColors.tileTop, DisplaySizePreviewColors.tileBottom],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: corner, style: .continuous)
                                .strokeBorder(DisplaySizePreviewColors.tileBorder, lineWidth: 1)
                        )
                        .frame(width: cardW, height: cardH)
                }
            }
        }
    }
}

public struct DisplaySizeSwatch: View {
    private let density: UIDensity
    private let cornerRadius: CGFloat

    public init(density: UIDensity, cornerRadius: CGFloat = 16) {
        self.density = density
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        DisplaySizeMini(density: density)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(white: 0.5).opacity(0.35), lineWidth: 1)
            )
    }
}
#endif
