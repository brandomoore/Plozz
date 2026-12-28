#if os(iOS)
import CoreModels
import SwiftUI

public enum PlozziOSPageHeaderLayout {
    public static let actionDiameter: CGFloat = 44
    public static let profileInset: CGFloat = 2
    public static let horizontalInset: CGFloat = 20
    public static let actionSpacing: CGFloat = 12
}

public extension ToolbarContent {
    func plozziOSPageActions() -> some ToolbarContent {
        PlozziOSPageActions(content: self)
    }
}

// Keep SwiftUI's availability-dependent builder type inside CoreUI. Exposing it
// to other modules leaves an unresolved opaque type descriptor in iOS archives.
private struct PlozziOSPageActions<Content: ToolbarContent>: ToolbarContent {
    let content: Content

    var body: some ToolbarContent {
        #if canImport(SwiftUI, _version: 8.0.85)
        if #available(iOS 27.1, *) {
            content.axisBehavior(.verticalPreferred)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

public struct PlozziOSPageHeading: View {
    private let title: Text
    @Environment(\.themePalette) private var palette

    public init(_ title: Text) { self.title = title }

    public var body: some View {
        title
            .font(.largeTitle.bold())
            .foregroundStyle(palette.primaryText)
            .accessibilityAddTraits(.isHeader)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

public struct PlozziOSPageHeader<Actions: View>: View {
    private let title: Text
    private let actions: Actions

    public init(_ title: Text, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.actions = actions()
    }

    public var body: some View {
        HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) {
            PlozziOSPageHeading(title)
            HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) { actions }.fixedSize()
        }
        .frame(minHeight: PlozziOSPageHeaderLayout.actionDiameter)
        .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
    }
}

public extension View {
    func plozziOSPageAction(diameter: CGFloat = PlozziOSPageHeaderLayout.actionDiameter) -> some View {
        modifier(PlozziOSPageActionStyle(diameter: diameter))
    }
}

private struct PlozziOSPageActionStyle: ViewModifier {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    let diameter: CGFloat

    func body(content: Content) -> some View {
        let action = content
            .labelStyle(PlozziOSPageActionLabelStyle(diameter: diameter))
            .buttonStyle(.plain)
            .fixedSize()
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        if #available(iOS 26.0, *), !reduceTransparency {
            action.glassEffect(.regular.interactive(), in: .circle)
        } else {
            action
                .plozzFrostedBackground(Circle())
                .plozzFrostedBorder(Circle())
        }
    }
}

private struct PlozziOSPageActionLabelStyle: LabelStyle {
    let diameter: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Label(configuration)
            .labelStyle(.iconOnly)
            .font(.system(size: 20))
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
    }
}

public enum PlozziOSMediaRailLayout {
    public static let headingFont: Font = .title3.weight(.semibold)
    public static let sectionSpacing: CGFloat = 32
    public static func headingSpacing(metrics: PlozzMetrics) -> CGFloat {
        metrics.usesDesktopSizing ? 12 : 10
    }
    public static let visibleSpacing: CGFloat = 12
    public static let shadowClearance: CGFloat = 10
    public static let desktopBrowseThreshold = DesktopMediaRailLayout.browseThreshold

    public static func pageInset(
        for sizeClass: UserInterfaceSizeClass?, usesDesktopSizing: Bool = false
    ) -> CGFloat {
        usesDesktopSizing ? DesktopMediaRailLayout.pageInset : (sizeClass == .compact ? 22 : 36)
    }

    public static func sectionGap(metrics: PlozzMetrics) -> CGFloat {
        metrics.usesDesktopSizing ? metrics.rowSpacing : sectionSpacing
    }

    public static func visibleGap(metrics: PlozzMetrics) -> CGFloat {
        metrics.usesDesktopSizing ? metrics.cardSpacing : visibleSpacing
    }

    /// Standalone tiles (cast, libraries, episode stills) fill their slot;
    /// unlike poster cards they have no invisible slot margins.
    public static func tileWidth(
        viewport: CGFloat, leadingInset: CGFloat, preferred: CGFloat, spacing: CGFloat, peekWidth: CGFloat? = nil
    ) -> CGFloat {
        let available = viewport - leadingInset
        guard available > spacing else { return preferred }
        let count = MediaRailLayout.wholeCards(available: available, preferredSlot: preferred, spacing: spacing)
        return MediaRailLayout.slotWidth(available: available, count: count, spacing: spacing, peekWidth: peekWidth)
    }

    public static func artworkAlignedInset(_ pageInset: CGFloat, metrics: PlozzMetrics, cardStyle: CardStyle) -> CGFloat {
        pageInset - (cardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin)
    }

    /// Release cards have no frame or invisible side margins; use the same painted gap as Continue Watching.
    public static func continueWatchingRail(
        in width: CGFloat, inset: CGFloat, metrics: PlozzMetrics, cardStyle: CardStyle, isPhone: Bool
    ) -> (metrics: PlozzMetrics, artworkGap: CGFloat) {
        let spacing = stackSpacing(metrics: metrics, cardStyle: cardStyle)
        let margin = cardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin
        let fitted = metrics.fittingContinueWatchingRail(
            in: width, leadingInset: inset, spacing: spacing, cardStyle: cardStyle,
            isPhone: isPhone
        )
        return (fitted, spacing + 2 * margin)
    }

    /// Exclude the card's invisible side margins from the visible artwork gap.
    public static func stackSpacing(
        metrics: PlozzMetrics, cardStyle: CardStyle,
        visibleSpacing: CGFloat? = nil
    ) -> CGFloat {
        let visibleSpacing = visibleSpacing ?? visibleGap(metrics: metrics)
        return switch cardStyle {
        case .framed:
            visibleSpacing
        case .borderless:
            max(0, visibleSpacing - metrics.borderlessCardSideMargin * 2)
        }
    }
}

public struct PlozziOSPosterGridLayout {
    public let columns: Int
    public let metrics: PlozzMetrics
    public let spacing: CGFloat

    /// The compact agenda's existing preferred size selects whole grid columns.
    /// Do not use a horizontal rail's scroll/peek breakpoints to lay out a grid.
    public static func compactAgendaMetrics(
        viewport: CGFloat, inset: CGFloat, metrics: PlozzMetrics, cardStyle: CardStyle
    ) -> PlozzMetrics {
        if metrics.usesDesktopSizing { return metrics.fittingDesktopRail(in: viewport, cardStyle: cardStyle) }
        guard viewport > 0 else { return metrics }
        let gap = PlozziOSMediaRailLayout.visibleSpacing + (cardStyle == .framed ? 2 * metrics.cardInset : 0)
        let columns = max(viewport < 375 ? 2 : 3, floor((viewport - inset + gap) / 164))
        let preferred = (viewport - inset - columns * gap) / (columns + 0.28)
        return metrics.scalingPosters(by: max(44, preferred * metrics.scale) / metrics.posterWidth)
    }

    public init(contentWidth: CGFloat, metrics: PlozzMetrics, cardStyle: CardStyle) {
        spacing = PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
        let slot = metrics.cardSlotWidth(for: .poster, cardStyle: cardStyle)
        let width = contentWidth > 0 ? contentWidth : slot
        columns = max(1, Int(floor((width + spacing) / (slot + spacing))))
        let margin = slot - metrics.posterWidth
        let artworkWidth = (width - CGFloat(columns - 1) * spacing) / CGFloat(columns) - margin
        self.metrics = metrics.sizingPosters(width: max(1, artworkWidth))
    }
}

public struct PlozziOSMediaSection<Content: View>: View {
    @Environment(\.mediaRowRefreshStatus) private var refreshStatus
    @Environment(\.homeRowEditAction) private var editAction
    @Environment(\.themePalette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozzMetrics) private var metrics
    let title: Text
    var horizontalInset: CGFloat?
    var artworkInset: CGFloat = 0
    var reservesBrowseSpace = false
    var reservesRefreshStatusSpace = false
    var onSeeAll: (() -> Void)? = nil
    var onBrowse: (() -> Void)? = nil
    var onHeadingTap: (() -> Void)? = nil
    @ViewBuilder var content: Content

    public init(
        title: Text, horizontalInset: CGFloat? = nil, artworkInset: CGFloat = 0,
        reservesBrowseSpace: Bool = false, reservesRefreshStatusSpace: Bool = false,
        onSeeAll: (() -> Void)? = nil,
        onBrowse: (() -> Void)? = nil, onHeadingTap: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.horizontalInset = horizontalInset
        self.artworkInset = artworkInset
        self.reservesBrowseSpace = reservesBrowseSpace
        self.reservesRefreshStatusSpace = reservesRefreshStatusSpace
        self.onSeeAll = onSeeAll
        self.onBrowse = onBrowse
        self.onHeadingTap = onHeadingTap
        self.content = content()
    }

    public var body: some View {
        let hasStatusSlot = refreshStatus != nil || reservesRefreshStatusSpace
        VStack(alignment: .leading, spacing: PlozziOSMediaRailLayout.headingSpacing(metrics: metrics)) {
            HStack {
                Group {
                    if onBrowse != nil || reservesBrowseSpace || editAction != nil {
                        BrowseRowHeading(title: title, action: onBrowse, reservesChevronSpace: !hasStatusSlot)
                    }
                    else if let onHeadingTap { title.onTapGesture(perform: onHeadingTap) }
                    else { title }
                }
                    .font(PlozziOSMediaRailLayout.headingFont)
                    // Resolve from the active theme, not the hosting view's
                    // inherited primary colour: the offscreen Mac snapshot hosted
                    // this section with a light primary while the rest of the page
                    // was dark, leaving the heading nearly invisible.
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    // Reserve the control's width, not its tap-target height, in the title line.
                    .padding(.trailing, hasStatusSlot ? MediaRowRefreshIndicator.size + MediaRowRefreshIndicator.headingSpacing : 0)
                    .overlay(alignment: .trailing) { MediaRowRefreshIndicator(compact: !metrics.usesDesktopSizing) }
                if onBrowse == nil, let onSeeAll {
                    Spacer()
                    Button("See all", action: onSeeAll)
                        .font(.subheadline)
                }
            }
                .frame(minHeight: metrics.usesDesktopSizing && hasStatusSlot ? MediaRowRefreshIndicator.size : nil)
                .padding(.horizontal, horizontalInset ?? PlozziOSMediaRailLayout.pageInset(
                    for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing
                ))
            content
                .environment(\.homeRowEditAction, nil)
                .environment(\.mediaRowRefreshStatus, nil)
                .padding(.vertical, -artworkInset)
        }
    }
}

public extension View {
    func plozziOSMediaRailClearance() -> some View {
        // Preserve shadow/press-effect room without inflating visible section gaps.
        contentMargins(.vertical, PlozziOSMediaRailLayout.shadowClearance, for: .scrollContent)
            .padding(.vertical, -PlozziOSMediaRailLayout.shadowClearance)
            .scrollIndicators(.hidden)
    }
}

private struct PlozziOSHomeViewportWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

public extension EnvironmentValues {
    var plozziOSHomeViewportWidth: CGFloat {
        get { self[PlozziOSHomeViewportWidthKey.self] }
        set { self[PlozziOSHomeViewportWidthKey.self] = newValue }
    }
}

public struct PlozziOSRailViewport<Content: View>: View {
    @Environment(\.plozziOSHomeViewportWidth) private var viewportWidth
    @State private var width: CGFloat = 0
    @ViewBuilder let content: (CGFloat) -> Content

    public init(@ViewBuilder content: @escaping (CGFloat) -> Content) { self.content = content }

    public var body: some View {
        if viewportWidth > 0 {
            content(viewportWidth)
        } else {
            content(width)
                .environment(\.plozziOSHomeViewportWidth, width)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        }
    }
}

extension EnvironmentValues {
    @Entry package var homeRailColumnViewport: CGFloat?
    @Entry package var homeRailToolbarInset: CGFloat = 0
}

public struct PlozziOSHomeRailLayout<Content: View>: View {
    @Environment(\.homeRailColumnViewport) private var columnViewport
    @Environment(\.homeRailToolbarInset) private var toolbarInset
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var sizeClass
    private let pageInset: CGFloat?
    private let isContinueWatching: Bool
    private let alignsHomeRails: Bool
    private let content: (PlozzMetrics) -> Content

    public init(
        pageInset: CGFloat? = nil, isContinueWatching: Bool = false, alignsHomeRails: Bool = false,
        @ViewBuilder content: @escaping (PlozzMetrics) -> Content
    ) {
        self.pageInset = pageInset
        self.isContinueWatching = isContinueWatching
        self.alignsHomeRails = alignsHomeRails
        self.content = content
    }

    public var body: some View {
        PlozziOSRailViewport { width in
            let resolved = Self.posterMetrics(
                in: width, inset: pageInset ?? PlozziOSMediaRailLayout.pageInset(for: sizeClass),
                metrics: metrics, cardStyle: cardStyle, isContinueWatching: isContinueWatching,
                columnViewport: columnViewport, toolbarInset: toolbarInset, alignsHomeRails: alignsHomeRails
            )
            content(resolved).environment(\.plozzMetrics, resolved)
        }
    }

    public static func posterMetrics(
        in width: CGFloat, inset: CGFloat, metrics: PlozzMetrics, cardStyle: CardStyle,
        isContinueWatching: Bool = false, columnViewport: CGFloat? = nil, toolbarInset: CGFloat = 0,
        alignsHomeRails: Bool = false
    ) -> PlozzMetrics {
        if metrics.usesDesktopSizing {
            var desktop = metrics
            if alignsHomeRails { desktop.homeRailFit = .poster }
            return desktop.fittingDesktopRail(in: width, cardStyle: cardStyle)
        }
        let padding = cardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin
        // The frame starts before the keyline; the painted picture starts on it.
        let available = width - inset
        let spacing = PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
        guard available.isFinite, available > spacing else { return metrics }
        let artworkGap = spacing + 2 * padding
        // The toolbar underlap fits another poster beyond the safe-area columns.
        let pageWidth = columnViewport ?? width
        let safeWidth = pageWidth - toolbarInset
        let minimumColumns: CGFloat = safeWidth < 375 ? 2 : 3
        let standardCount = max(minimumColumns + (toolbarInset > 0 ? 1 : 0),
                                floor((pageWidth - inset + PlozziOSMediaRailLayout.visibleSpacing) / 164))
        let preferredScale = max(metrics.scale, metrics.cardTitleFontSize / 15)
        let count = max(1, Int((standardCount / preferredScale).rounded()))
        let posterWidth = MediaRailLayout.slotWidth(available: available, count: count, spacing: artworkGap)
        var resolved = metrics.sizingPosters(width: posterWidth)
        if alignsHomeRails {
            resolved.homeRailFit = UIDevice.current.userInterfaceIdiom == .pad && safeWidth >= 600 ? .poster : .compact
        }
        let landscapeCount = MediaRailLayout.wholeCards(
            available: pageWidth - inset, preferredSlot: max(metrics.landscapeWidth, 14 * metrics.cardTitleFontSize),
            spacing: artworkGap
        )
        resolved = resolved.sizingLandscape(width: MediaRailLayout.slotWidth(
            available: available, count: landscapeCount, spacing: artworkGap, peekWidth: resolved.homeRailPeekWidth
        ))
        guard isContinueWatching else { return resolved }
        return PlozziOSMediaRailLayout.continueWatchingRail(
            in: width, inset: inset, metrics: resolved, cardStyle: cardStyle,
            isPhone: UIDevice.current.userInterfaceIdiom == .phone
        ).metrics
    }
}

public struct PlozziOSMediaRailScroll<Content: View>: View {
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.plozzMetrics) private var metrics
    private let content: Content
    private let onLoadMore: (@MainActor () async -> Void)?
    private let trailingPlaceholderWidth: CGFloat
    private let onNavigationInteraction: () -> Void

    public init(
        onLoadMore: (@MainActor () async -> Void)? = nil, trailingPlaceholderWidth: CGFloat = 0,
        onNavigationInteraction: @escaping () -> Void = {},
        @ViewBuilder content: () -> Content
    ) {
        self.onLoadMore = onLoadMore
        self.trailingPlaceholderWidth = trailingPlaceholderWidth
        self.onNavigationInteraction = onNavigationInteraction
        self.content = content()
    }

    public var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(
                alignment: .top,
                spacing: PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
            ) { content }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        .loadingMoreOnScroll(onLoadMore, trailingPlaceholderWidth: trailingPlaceholderWidth)
        .contentMargins(
            .horizontal,
            PlozziOSMediaRailLayout.artworkAlignedInset(
                PlozziOSMediaRailLayout.pageInset(for: sizeClass, usesDesktopSizing: metrics.usesDesktopSizing),
                metrics: metrics, cardStyle: cardStyle
            ),
            for: .scrollContent
        )
        .plozziOSMediaRailClearance()
        .onScrollPhaseChange { _, phase in
            if phase == .interacting || phase == .idle { onNavigationInteraction() }
        }
    }
}
#endif
