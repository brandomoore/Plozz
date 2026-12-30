#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

struct PlozziOSHomeSkeletonRail: View {
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isVisible = false

    let title: Text
    let style: PosterCardView.Style
    var cardCount: Int = 8
    var showsCaption: Bool = CardCaptionSettings.default.showsLabels
    var showsSeriesArtwork: Bool = false
    var isLibraryRow = false
    var isContinueWatching = false

    var body: some View {
        PlozziOSHomeRailLayout(
            isContinueWatching: style == .landscape && (isContinueWatching || showsSeriesArtwork)
        ) { metrics in
            PlozziOSRailViewport { viewport in rail(metrics: metrics, viewport: viewport) }
        }
        .environment(\.plozzShimmerEnabled, isVisible)
        .onScrollVisibilityChange(threshold: 0.01) { isVisible = $0 }
    }

    private func rail(metrics: PlozzMetrics, viewport: CGFloat) -> some View {
        let spacing = isLibraryRow ? PlozziOSMediaRailLayout.visibleGap(metrics: metrics)
            : PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
        let width = isLibraryRow ? PlozziOSMediaLayout.libraryWidth(
            in: viewport, metrics: metrics, sizeClass: horizontalSizeClass, cardStyle: cardStyle, isPoster: style == .poster
        ) : metrics.cardSlotWidth(for: style, cardStyle: cardStyle, showsSeriesArtwork: showsSeriesArtwork)
        let pitch = width + spacing + (isLibraryRow && cardStyle == .framed ? 2 * metrics.cardInset : 0)
        let count = metrics.alignsHomeRails ? max(cardCount, Int(ceil(viewport / pitch))) : cardCount
        return PlozziOSMediaSection(
            title: title, artworkInset: !isLibraryRow && cardStyle == .framed ? metrics.cardInset : 0,
            reservesBrowseSpace: !isLibraryRow
        ) {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: spacing) {
                    ForEach(0..<count, id: \.self) { _ in
                        if isLibraryRow {
                            PlozziOSHomeLibraryCard(library: nil, artworkSource: nil, width: width, isPoster: style == .poster)
                                .environment(\.plozzCardCaptionSettings, CardCaptionSettings(showsLabels: showsCaption))
                        } else {
                            SkeletonCardView(
                                style: style == .landscape ? .landscape : .poster,
                                showsCaption: showsCaption,
                                showsSeriesArtwork: showsSeriesArtwork
                            )
                            .frame(width: width)
                        }
                    }
                }
            }
            .contentMargins(
                .horizontal,
                isLibraryRow ? PlozziOSPageLayout.horizontalInset(
                    for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing
                ) - (metrics.usesDesktopSizing && cardStyle == .framed ? metrics.cardInset : 0)
                : PlozziOSMediaRailLayout.artworkAlignedInset(
                    PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing),
                    metrics: metrics, cardStyle: cardStyle),
                for: .scrollContent
            )
            .plozziOSMediaRailClearance()
            .scrollDisabled(true)
            .accessibilityHidden(true)
        }
    }
}

struct PlozziOSHomeHeroSkeleton: View {
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozziOSHeroContainerHeight) private var heroContainerHeight
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac

    let style: HeroArtworkStyle
    var logoSize: HeroLogoSize = .default

    private var isCompact: Bool { style == .compactPortrait }

    var body: some View {
        Color.clear
            .frame(
                height: PlozziOSHeroMetrics.height(
                    style: style,
                    surfaceRole: .home,
                    dynamicTypeSize: dynamicTypeSize,
                    containerHeight: heroContainerHeight,
                    isRunningOnMac: isRunningOnMac,
                    usesVerticalToolbar: usesVerticalToolbar
                )
            )
            .overlay {
                column
                    .plozziOSHeroForegroundPlacement(style: style, logoSize: logoSize)
            }
            .shimmering()
            .accessibilityHidden(true)
    }

    private var column: some View {
        VStack(alignment: isCompact ? .center : .leading, spacing: 12) {
            metadataBlock
            actionRow
        }
    }

    private var metadataBlock: some View {
        VStack(alignment: isCompact ? .center : .leading, spacing: 9) {
            if isRunningOnMac {
                let budget = HeroLogoSizing.Layout.desktop.budget
                bar(width: budget.width * logoSize.scale, height: budget.height * logoSize.scale)
            } else {
                bar(width: isCompact ? 260 : 380, height: isCompact ? 95 : 130)
            }
            textBar(font: .subheadline, width: isCompact ? 220 : 300)
            textBar(font: .subheadline, width: isRunningOnMac ? 360 : (isCompact ? 300 : 460))
            textBar(font: .subheadline, width: isRunningOnMac ? 320 : (isCompact ? 280 : 430))
            if !isRunningOnMac {
                textBar(font: .subheadline, width: isCompact ? 200 : 320)
            }
        }
    }

    private var actionRow: some View {
        HStack(spacing: 12) {
            pill(width: 150)
            pill(width: 48)
        }
    }

    private func textBar(font: Font, width: CGFloat) -> some View {
        Text(verbatim: " ")
            .font(font)
            .hidden()
            .frame(width: width)
            .background {
                Capsule(style: .continuous).fill(palette.fill)
            }
    }

    private func pill(width: CGFloat) -> some View {
        Text(verbatim: " ")
            .font(.headline.weight(.semibold))
            .hidden()
            .padding(.vertical, 12)
            .frame(width: width)
            .frame(minHeight: 48)
            .background {
                Capsule(style: .continuous).fill(palette.fill)
            }
    }

    private func bar(width: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(palette.fill)
            .frame(width: width, height: height)
    }

    private func capsule(width: CGFloat, height: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(palette.fill)
            .frame(width: width, height: height)
    }
}
#endif
