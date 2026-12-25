#if canImport(UIKit)
import CoreModels
import SwiftUI

/// Featured library tiles keep library artwork and navigation; they are not playable titles.
public struct HomeFeaturedLibraryArtwork: View {
    let library: AggregatedLibrary
    let source: LibraryArtworkSource?
    let size: CGSize
    @Environment(\.plozzMetrics) private var metrics

    public init(library: AggregatedLibrary, source: LibraryArtworkSource?, size: CGSize) {
        self.library = library
        self.source = source
        self.size = size
    }

    public var body: some View {
        LibraryCardArtwork(library: library, source: source)
            .frame(width: size.width, height: size.height)
            .overlay {
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                HStack {
                    ProviderBrandMark(provider: library.providerKind, size: 24, mediaShareTransport: library.transportKind)
                    VStack(alignment: .leading) {
                        library.library.displayName.font(.headline)
                        Text(verbatim: library.serverName).font(.caption)
                    }
                }
                .foregroundStyle(.white)
                .padding()
            }
            .clipShape(RoundedRectangle(cornerRadius: metrics.borderlessLandscapeCornerRadius, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(library.library.displayName)
            .accessibilityValue(Text(verbatim: library.serverName))
    }
}

/// Shared featured-row chrome; playback and selection remain with the caller.
public struct FeaturedMediaRowPresentation<Cards: View>: View {
    private let title: Text
    private let isEmpty: Bool
    private let isLoading: Bool
    private let releaseCards: Bool
    private let usesRowBrowsing: Bool
    private let onBrowse: (() -> Void)?
    private let onSeeAll: (() -> Void)?
    private let onSettled: (Bool) -> Void
    private let cards: (CGSize) -> Cards
    @Binding private var selectedID: String?
    @State private var viewportWidth: CGFloat = 390
    #if os(tvOS)
    @Environment(\.mediaRowSizingViewportWidth) private var sizingViewportWidth
    #else
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.plozziOSHomeViewportWidth) private var homeViewportWidth
    #endif
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzRowTitleTightening) private var titleTightening
    @Environment(\.mediaRowHeaderTrailingInset) private var pageTrailingInset
    @Environment(\.themePalette) private var palette

    public init(
        title: Text, isEmpty: Bool = false, isLoading: Bool = false, releaseCards: Bool = false,
        usesRowBrowsing: Bool = true, onBrowse: (() -> Void)? = nil,
        onSeeAll: (() -> Void)? = nil, selectedID: Binding<String?> = .constant(nil),
        onSettled: @escaping (Bool) -> Void = { _ in },
        @ViewBuilder cards: @escaping (CGSize) -> Cards
    ) {
        self.title = title
        self.isEmpty = isEmpty
        self.isLoading = isLoading
        self.releaseCards = releaseCards
        self.usesRowBrowsing = usesRowBrowsing
        self.onBrowse = onBrowse
        self.onSeeAll = onSeeAll
        self._selectedID = selectedID
        self.onSettled = onSettled
        self.cards = cards
    }

    private var television: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }

    private var inset: CGFloat {
        #if os(iOS)
        if releaseCards { return PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing) }
        #endif
        return metrics.usesDesktopSizing ? DesktopMediaRailLayout.pageInset
            : (television ? PlozzTheme.Metrics.screenPadding : 20)
    }

    private var cardSpacing: CGFloat {
        metrics.usesDesktopSizing && !releaseCards ? metrics.cardSpacing : featuredGeometry.spacing
    }

    private var fittedViewportWidth: CGFloat {
        #if os(tvOS)
        sizingViewportWidth ?? viewportWidth
        #else
        (releaseCards || metrics.alignsHomeRails) && homeViewportWidth > 0 ? homeViewportWidth : viewportWidth
        #endif
    }

    private var featuredGeometry: (size: CGSize, spacing: CGFloat) {
        if releaseCards {
            return FeaturedCardLayout.releaseRail(
                viewportWidth: fittedViewportWidth, leadingInset: inset, metrics: metrics,
                cardStyle: cardStyle, isPhone: UIDevice.current.userInterfaceIdiom == .phone
            )
        }
        #if os(tvOS)
        let peek = metrics.homePosterPeek(in: fittedViewportWidth, leadingInset: inset)
        #else
        let peek = metrics.homeFeaturedPeekWidth
        #endif
        return FeaturedCardLayout.rail(
            viewportWidth: fittedViewportWidth, television: television,
            textWidthScale: metrics.railTextWidthScale,
            maximumArtworkWidth: metrics.maximumRailArtworkWidth(aspect: 4 / 5, cardStyle: .borderless, showsCaption: false),
            desktop: metrics.usesDesktopSizing, leadingInset: inset, peekWidth: peek
        )
    }

    private var size: CGSize {
        if metrics.usesDesktopSizing && !releaseCards {
            return DesktopMediaRailLayout.featuredSize(in: fittedViewportWidth, metrics: metrics)
        }
        return featuredGeometry.size
    }

    public var body: some View {
        #if os(iOS)
        if releaseCards {
            PlozziOSMediaSection(title: title, reservesBrowseSpace: true, onBrowse: onBrowse) { railContent }
        } else {
            featuredSection
        }
        #else
        featuredSection
        #endif
    }

    private var headingSpacing: CGFloat {
        #if os(iOS)
        PlozziOSMediaRailLayout.headingSpacing(metrics: metrics)
        #else
        metrics.sectionTitleSpacing - titleTightening
        #endif
    }

    private var featuredSection: some View {
        VStack(alignment: .leading, spacing: headingSpacing) {
            #if os(tvOS)
            MediaRowHeader(title: title, onSeeAll: usesRowBrowsing ? nil : onSeeAll)
            #else
            HStack {
                BrowseRowHeading(title: title, action: onBrowse)
                    .font(metrics.usesDesktopSizing ? .title3.weight(.semibold) : .title2.bold())
                Spacer()
                if !usesRowBrowsing, let onSeeAll { Button("See all", action: onSeeAll) }
            }
            .padding(.horizontal, inset)
            #endif
            railContent
        }
    }

    @ViewBuilder private var railContent: some View {
        if isEmpty && !isLoading {
            Text("No titles in this collection.")
                .plozzForeground(.secondary)
                .padding(.leading, inset + (television ? navigationInset : 0))
                .padding(.trailing, inset)
        }
        if isLoading {
            ScrollView(.horizontal) {
                HStack(spacing: cardSpacing) {
                    ForEach(0..<max(2, Int(ceil(fittedViewportWidth / (size.width + cardSpacing))) + 1), id: \.self) { _ in
                        RoundedRectangle(cornerRadius: metrics.borderlessLandscapeCornerRadius, style: .continuous)
                            .fill(palette.fill)
                            .frame(width: size.width, height: size.height)
                    }
                }
                .padding(television || metrics.usesDesktopSizing ? .vertical : .bottom, television ? metrics.railShadowClearance : 4)
            }
            .contentMargins(.horizontal, inset, for: .scrollContent)
            #if os(tvOS)
            .safeAreaPadding(.leading, navigationInset)
            .ignoresSafeArea(.container, edges: .trailing)
            #endif
            .mediaRailViewportWidth($viewportWidth, horizontalContentMargins: 2 * inset)
            .scrollDisabled(true)
            .shimmering()
            .accessibilityHidden(true)
        } else if !isEmpty || onBrowse != nil {
            rail.environment(\.homeRowEditAction, nil)
        }
    }

    @ViewBuilder private var rail: some View {
        #if os(tvOS)
        PinnedSidebarLeadingFade(
            isActive: pinnedSidebarActive, inset: navigationInset,
            verticalOverhang: metrics.railShadowClearance, cardPitch: size.width + cardSpacing
        ) { scroll }
        #else
        scroll
        #endif
    }

    private var scroll: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: cardSpacing) { cards(size) }
                .scrollTargetLayout()
                #if os(tvOS)
                .padding(.leading, inset)
                .padding(.trailing, max(inset + pageTrailingInset, metrics.railShadowClearance))
                #endif
                .padding(television || metrics.usesDesktopSizing ? .vertical : .bottom, television ? metrics.railShadowClearance : 4)
        }
        #if os(iOS)
        .contentMargins(.horizontal, inset, for: .scrollContent)
        #endif
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        #if os(tvOS)
        .ignoresSafeArea(.container, edges: .trailing)
        .modifier(HomeRowPreviewScrollViewport())
        .padding(.vertical, metrics.railClearanceOffset(for: 24))
        #endif
        .mediaRailViewportWidth($viewportWidth)
        #if os(iOS)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: $selectedID, anchor: .leading)
        .onScrollPhaseChange { _, phase in onSettled(phase == .idle) }
        #endif
    }
}
#endif
