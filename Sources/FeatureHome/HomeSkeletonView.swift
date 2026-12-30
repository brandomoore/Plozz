#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

struct HomeSkeletonView: View {
    let layout: [HomeRowLayout]
    var visibility = HomeLibraryVisibility()
    var heroActive: Bool = false
    var continueWatchingShowsSeriesArtwork: Bool = true
    var continueWatchingLayout: ContinueWatchingCardLayout = .landscape
    var appearDelay: Duration = .milliseconds(150)

    @State private var visible = false

    @Environment(\.plozzMetrics) private var metrics

    private var rows: [HomeRowLayout] {
        layout.isEmpty ? HomeRowKind.defaultSkeletonLayout : layout
    }

    var body: some View {
        Group {
            if heroActive {
                heroLayout
            } else {
                classicLayout
            }
        }
        .allowsHitTesting(false)
        .opacity(visible ? 1 : 0)
        .animation(.easeOut(duration: 0.2), value: visible)
        .task {
            try? await Task.sleep(for: appearDelay)
            visible = true
        }
    }

    private var classicLayout: some View {
        ScrollView {
            rowsStack
                .padding(.vertical, PlozzTheme.Metrics.screenVerticalPadding)
        }
        .scrollClipDisabled()
        .scrollDisabled(true)
    }

    private var heroLayout: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HomeHeroSkeletonView()
                rowsStack
                    .padding(.top, -HomeHeroLayout.rowOverlap)
                    .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
            }
        }
        .scrollClipDisabled()
        .scrollDisabled(true)
        .ignoresSafeArea(.container, edges: .top)
    }

    private var rowsStack: some View {
        VStack(alignment: .leading, spacing: metrics.rowSpacing) {
            ForEach(rows, id: \.kind) { row in
                let style = visibility.homeRowAppearance(for: row.kind.rowID).style
                if style == .featured {
                    FeaturedMediaRowPresentation(title: Text(row.kind.title), isLoading: true) { _ in EmptyView() }
                } else {
                    HomeSkeletonRowView(
                        row: row, layoutOverride: style,
                        continueWatchingShowsSeriesArtwork: continueWatchingShowsSeriesArtwork,
                        continueWatchingLayout: continueWatchingLayout
                    )
                }
            }
        }
    }
}

struct HomeSkeletonRowView: View {
    @Environment(\.plozzCardCaptionSettings) private var captions
    @Environment(\.plozzCardCaptionIsShowcase) private var isShowcase
    @Environment(\.plozzCardCaptionsHidden) private var captionsHidden
    @Environment(\.plozzContinueWatchingCaptionsHidden) private var continueWatchingCaptionsHidden
    @Environment(\.plozzContinueWatchingCaptionsHiddenWithArtworkTitle) private var continueWatchingArtworkCaptionsHidden
    let row: HomeRowLayout
    var layoutOverride: CollectionSection.CardStyle?
    var continueWatchingShowsSeriesArtwork: Bool = true
    var continueWatchingLayout: ContinueWatchingCardLayout = .landscape
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset

    @State private var availableWidth: CGFloat = 0
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzCardStyle) private var profileCardStyle
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    private static let fallbackWidth: CGFloat = 1920
    private var measuredWidth: CGFloat {
        availableWidth > 0 ? availableWidth : Self.fallbackWidth
    }

    var body: some View {
        let kind = row.kind
        let style = kind == .libraries && focusStyle.usesSystemEffect ? CardStyle.borderless : profileCardStyle
        let leading = PlozzTheme.Metrics.screenPadding + navigationContentInset
        let rowMetrics = cardStyle(for: kind) == .landscape
            ? metrics.fittingLandscapeRow(viewportWidth: measuredWidth, leadingInset: leading,
                                          cardStyle: style, showsSeriesArtwork: usesSeriesArtwork(kind),
                                          showsCaption: showsCaption(for: kind))
            : metrics
        let width = cardStyle(for: kind) == .poster
            ? metrics.portraitRowSlotWidth(viewportWidth: measuredWidth, leadingInset: leading,
                                          cardStyle: style, showsCaption: showsCaption(for: kind))
            : rowMetrics.cardSlotWidth(for: .landscape, cardStyle: style, showsSeriesArtwork: usesSeriesArtwork(kind))
        VStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
            Text(verbatim: " ")
                .font(.system(size: metrics.sectionHeaderFontSize, weight: .bold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .hidden()
                .overlay(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(palette.fill)
                        .frame(width: 220, height: 26)
                        .padding(.leading, PlozzTheme.Metrics.screenPadding + navigationContentInset)
                }
                .shimmering()
            
            // Even with scrolling disabled, the ScrollView constrains the wide
            // placeholder stack to the viewport so it cannot push the first card
            // outside the tvOS safe area.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: metrics.cardSpacing) {
                    ForEach(0..<cardCount(slot: width, leadingInset: leading), id: \.self) { _ in
                        SkeletonCardView(
                            style: cardStyle(for: kind),
                            showsCaption: showsCaption(for: kind),
                            showsSeriesArtwork: usesSeriesArtwork(kind)
                        )
                        .environment(\.plozzMetrics, rowMetrics)
                        .environment(\.plozzCardStyle, style)
                        .frame(width: width)
                    }
                }
                .padding(
                    .leading,
                    metrics.cardRowLeadingPadding(leading, cardStyle: style)
                )
                .padding(.trailing, PlozzTheme.Metrics.screenPadding)
                .padding(.top, metrics.railTopPadding)
                .padding(.bottom, metrics.railVerticalPadding)
            }
            .scrollClipDisabled()
            .ignoresSafeArea(.container, edges: .trailing)
            .mediaRailViewportWidth($availableWidth)
            .scrollDisabled(true)
        }
        .allowsHitTesting(false)
    }

    private func showsCaption(for kind: HomeRowKind) -> Bool {
        if kind == .continueWatching {
            return !(usesSeriesArtwork(kind) ? continueWatchingArtworkCaptionsHidden : continueWatchingCaptionsHidden)
        }
        return kind == .libraries
            ? captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase) : !captionsHidden
    }

    private func cardStyle(for kind: HomeRowKind) -> SkeletonCardView.Style {
        if let layoutOverride { return layoutOverride == .landscape ? .landscape : .poster }
        switch kind {
        case .continueWatching: return continueWatchingLayout == .portrait ? .poster : .landscape
        case .libraries: return .landscape
        case .watchlist, .recentlyAdded: return .poster
        }
    }

    private func usesSeriesArtwork(_ kind: HomeRowKind) -> Bool {
        kind == .continueWatching && continueWatchingShowsSeriesArtwork
    }

    /// A cached count of zero means the row size is unknown, not that the row is empty.
    private func cardCount(slot: CGFloat, leadingInset: CGFloat) -> Int {
        let usable = max(0, measuredWidth - leadingInset)
        let fits = max(1, Int(ceil((usable + metrics.cardSpacing) / (slot + metrics.cardSpacing))))
        return row.count > 0 ? min(row.count, fits) : fits
    }
}

struct HomeHeroSkeletonView: View {
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.themePalette) private var palette
    private static let pillHeight: CGFloat = 70
    private static let playPillWidth: CGFloat = 180
    private static let iconPillWidth: CGFloat = 94

    var body: some View {
        contentColumn
            .frame(maxWidth: .infinity, minHeight: HomeHeroLayout.screenHeight, alignment: .bottomLeading)
    }

    private var contentColumn: some View {
        VStack(alignment: .leading, spacing: HomeHeroLayout.contentColumnSpacing) {
            capsule(width: 150, height: 26)

            VStack(alignment: .leading, spacing: 10) {
                capsule(width: 880, height: 20)
                capsule(width: 600, height: 20)
            }
            .padding(.top, 2)

            HStack(spacing: 24) {
                capsule(width: Self.playPillWidth, height: Self.pillHeight)
                capsule(width: Self.iconPillWidth, height: Self.pillHeight)
                capsule(width: Self.iconPillWidth, height: Self.pillHeight)
                capsule(width: Self.iconPillWidth, height: Self.pillHeight)
            }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, PlozzTheme.Metrics.screenVerticalPadding)
        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
        .padding(.leading, HomeHeroLayout.contentLeadingPadding + navigationContentInset)
        .padding(.bottom, HomeHeroLayout.contentBottomInset)
        .shimmering()
    }

    private func capsule(width: CGFloat, height: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(palette.fill)
            .frame(width: width, height: height)
    }
}

#endif
