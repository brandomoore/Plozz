#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

struct PlozziOSHomeReleasePosition: ViewModifier {
    let releases: [UpcomingRelease]
    @Binding var leadingID: UpcomingRelease.ID?

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onAppear {
                    if let leadingID, releases.contains(where: { $0.id == leadingID }) {
                        proxy.scrollTo(leadingID, anchor: .leading)
                    }
                }
                .onScrollTargetVisibilityChange(idType: UpcomingRelease.ID.self) { visible in
                    if let first = releases.first(where: { visible.contains($0.id) }), leadingID != first.id {
                        leadingID = first.id
                    }
                }
        }
    }
}

/// Content changes inside a row's reserved footprint, never the other way around.
struct PlozziOSHomeRowSlot<Content: View>: View {
    let presentation: HomePresentationRow
    let captions: CardCaptionSettings
    let continueWatchingLayout: ContinueWatchingCardLayout
    let continueWatchingUsesSeriesArtwork: Bool
    @ViewBuilder var content: Content

    private var isLibraryRow: Bool { presentation.id == .libraries }
    private var isLiveTV: Bool { presentation.id == .liveTV }
    private var isContinueWatching: Bool { presentation.id == .global(.continueWatching) }
    private var showsSeriesArtwork: Bool { isContinueWatching && continueWatchingUsesSeriesArtwork }
    private var isFeatured: Bool { presentation.appearance.style == .featured }
    private var usesReleaseCards: Bool { presentation.id.isUpcoming && presentation.appearance.style == nil }
    private var style: PosterCardView.Style {
        if isContinueWatching { return continueWatchingLayout.cardStyle }
        if let override = presentation.appearance.style { return override == .landscape ? .landscape : .poster }
        if isLibraryRow { return .landscape }
        switch presentation.source {
        case let .home(row): return row.style == .landscape ? .landscape : .poster
        case let .library(row): return row.cardStyle == .landscape ? .landscape : .poster
        case .liveTV: return .landscape
        case .releases: return .poster
        }
    }

    private var title: Text {
        switch presentation.source {
        case let .home(row): row.displayName
        case let .library(row): row.section.displayName
        case .liveTV, .releases: presentation.choice.displayName
        }
    }

    private var scrollsStatus: Bool {
        switch presentation.source {
        case let .home(row): row.failure != nil && row.items.isEmpty && row.libraries.isEmpty
        case let .library(row):
            row.failure != nil || (row.issue != nil && !(presentation.id.isUpcoming && row.issue?.reason == .empty))
        case .liveTV, .releases: false
        }
    }

    private var isPendingPreview: Bool {
        switch presentation.source {
        case let .releases(releases): releases.isEmpty
        case let .liveTV(channels): channels.isEmpty
        case .home, .library: false
        }
    }

    var body: some View {
        PlozziOSHomeRailLayout(isContinueWatching: isContinueWatching && style == .landscape, alignsHomeRails: true) { metrics in
            PlozziOSHomeRowFootprint(
                metrics: metrics, title: title, style: style, captions: captions,
                isLibraryRow: isLibraryRow, isLiveTV: isLiveTV, isFeatured: isFeatured,
                isContinueWatching: isContinueWatching, showsSeriesArtwork: showsSeriesArtwork, usesReleaseCards: usesReleaseCards
            )
            .environment(\.plozzShimmerEnabled, false)
            .hidden()
            .accessibilityHidden(true)
            .overlay(alignment: .topLeading) {
                // Measure every footprint, but mount rail content only near
                // the viewport. The lazy content never determines row height.
                GeometryReader { geometry in
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Group {
                            if isPendingPreview {
                                if usesReleaseCards || isFeatured {
                                    FeaturedMediaRowPresentation(
                                        title: title, isLoading: true, releaseCards: usesReleaseCards
                                    ) { _ in EmptyView() }
                                } else {
                                    PlozziOSHomeSkeletonRail(
                                        title: title, style: style,
                                        showsCaption: !isLiveTV && captions.showsLabels(in: .home)
                                    )
                                }
                            } else if scrollsStatus {
                                // Keep long diagnostics reachable within the reserved row.
                                ScrollView { content }
                                    .scrollBounceBehavior(.basedOnSize)
                            } else {
                                content
                            }
                        }
                        .frame(height: geometry.size.height, alignment: .top)
                    }
                }
            }
        }
    }
}

/// Item updates do not invalidate the row's unchanged sizing template.
private struct PlozziOSHomeRowFootprint: View {
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.plozziOSHomeViewportWidth) private var viewportWidth
    let metrics: PlozzMetrics
    let title: Text
    let style: PosterCardView.Style
    let captions: CardCaptionSettings
    let isLibraryRow: Bool
    let isLiveTV: Bool
    let isFeatured: Bool
    let isContinueWatching: Bool
    let showsSeriesArtwork: Bool
    let usesReleaseCards: Bool

    var body: some View {
        sizing(metrics: metrics)
    }

    @ViewBuilder
    private func sizing(metrics: PlozzMetrics) -> some View {
        if usesReleaseCards {
            FeaturedMediaRowPresentation(title: title, isLoading: true, releaseCards: true) { _ in EmptyView() }
        } else if isFeatured {
            VStack(alignment: .leading, spacing: PlozziOSMediaRailLayout.headingSpacing(metrics: metrics)) {
                BrowseRowHeading(title: title, action: nil)
                    .font(metrics.usesDesktopSizing ? .title3.weight(.semibold) : .title2.bold())
                    .padding(.horizontal, metrics.usesDesktopSizing ? DesktopMediaRailLayout.pageInset : 20)
                Color.clear.frame(height: (metrics.usesDesktopSizing
                    ? DesktopMediaRailLayout.featuredSize(in: viewportWidth, metrics: metrics)
                    : FeaturedCardLayout.rail(
                        viewportWidth: viewportWidth > 0 ? viewportWidth : 390, television: false,
                        peekWidth: metrics.homeFeaturedPeekWidth
                    ).size
                ).height + (metrics.usesDesktopSizing ? 8 : 4))
            }
        } else {
            PlozziOSMediaSection(
                title: title, artworkInset: !isLibraryRow && cardStyle == .framed ? metrics.cardInset : 0,
                reservesBrowseSpace: !isLibraryRow,
                reservesRefreshStatusSpace: isContinueWatching
            ) {
                Group {
                    if isLibraryRow {
                        PlozziOSHomeLibraryCard(
                            library: nil, artworkSource: nil,
                            width: PlozziOSMediaLayout.libraryWidth(
                                in: viewportWidth, metrics: metrics, sizeClass: sizeClass, cardStyle: cardStyle,
                                isPoster: style == .poster
                            ), isPoster: style == .poster
                        )
                        .environment(\.plozzCardCaptionSettings, captions)
                    } else if isLiveTV {
                        Color.clear.frame(height: style == .poster ? metrics.posterWidth * 1.5 : metrics.landscapeWidth * 9 / 16)
                    } else {
                        SkeletonCardView(
                            style: style == .landscape ? .landscape : .poster,
                            showsCaption: captions.showsLabels(
                                in: .home, hasArtworkTitle: showsSeriesArtwork,
                                isContinueWatching: isContinueWatching
                            ),
                            showsSeriesArtwork: showsSeriesArtwork
                        )
                        .frame(width: metrics.cardSlotWidth(
                            for: style, cardStyle: cardStyle, showsSeriesArtwork: showsSeriesArtwork
                        ))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

#endif
