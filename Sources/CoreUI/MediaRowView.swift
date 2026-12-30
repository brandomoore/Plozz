#if canImport(SwiftUI)
import Observation
import SwiftUI
import CoreModels
import CoreNetworking

public enum PlozzRailTitle {
    public static func font(sectionHeaderFontSize: CGFloat) -> Font {
        #if os(tvOS)
        return .system(size: sectionHeaderFontSize, weight: .bold)
        #else
        return .title2.bold()
        #endif
    }
}

private struct MediaRowHeaderTrailingInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    @Entry package var firstCardFocusRequest: UUID?
}

public extension EnvironmentValues {
    var mediaRowHeaderTrailingInset: CGFloat {
        get { self[MediaRowHeaderTrailingInsetKey.self] }
        set { self[MediaRowHeaderTrailingInsetKey.self] = newValue }
    }
}

public struct MediaRowHeader: View {
    private let title: Text
    private let leadingInset: CGFloat
    private let onSeeAll: (() -> Void)?
    private let onFocusEntered: (() -> Void)?
    @FocusState private var seeAllFocused: Bool
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.redactionReasons) private var redactionReasons
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.mediaRowHeaderTrailingInset) private var trailingInset
    @Environment(\.mediaRowHeaderAccessory) private var accessory

    public init(
        title: Text, leadingInset: CGFloat = PlozzTheme.Metrics.screenPadding,
        onSeeAll: (() -> Void)? = nil, onFocusEntered: (() -> Void)? = nil
    ) {
        self.title = title
        self.leadingInset = leadingInset
        self.onSeeAll = onSeeAll
        self.onFocusEntered = onFocusEntered
    }

    public var body: some View {
        Group {
            if let onSeeAll {
                HStack {
                    headingWithStatus
                    Spacer()
                    Button("See all", action: onSeeAll)
                        .font(.callout)
                        .plozzActionButton(role: .secondary)
                        .focused($seeAllFocused)
                        .onChange(of: seeAllFocused) { _, focused in
                            if focused { onFocusEntered?() }
                        }
                }
                .accessibilityIdentifier("media-row-title")
                .padding(.trailing, leadingInset + trailingInset)
            } else if let accessory {
                HStack {
                    headingWithStatus.accessibilityIdentifier("media-row-title")
                    Spacer()
                    accessory
                }
                .padding(.trailing, leadingInset + trailingInset)
            } else {
                headingWithStatus.accessibilityIdentifier("media-row-title")
            }
        }
        .padding(.leading, leadingInset + navigationContentInset)
        .modifier(PlozzRowTitlePosition())
    }

    private var headingWithStatus: some View {
        HStack(spacing: MediaRowRefreshIndicator.headingSpacing) {
            heading
            MediaRowRefreshIndicator()
        }
    }

    private var heading: some View {
        let header = title.font(PlozzRailTitle.font(sectionHeaderFontSize: metrics.sectionHeaderFontSize))
            #if os(tvOS)
            .minimumScaleFactor(1)
            .fixedSize(horizontal: false, vertical: true)
            #endif
            .accessibilityAddTraits(.isHeader)
        return Group {
            if redactionReasons.contains(.placeholder) {
                header
                    .hidden()
                    .overlay(alignment: .leading) {
                        Capsule(style: .continuous)
                            .fill(palette.fill)
                            .frame(width: 220, height: 26)
                    }
                    .shimmering()
            } else {
                header
            }
        }
    }
}

extension EnvironmentValues {
    @Entry public var mediaRowHeaderAccessory: AnyView?
    @Entry public var plozzStagedPosterShelf: StagedPosterShelf? = nil
}

@MainActor
public final class StagedPosterShelf {
    private var physicalDirection: Int?
    private let isDistant: @MainActor () -> Bool
    let waitForUpgrade: @MainActor () async throws -> Void

    public init(
        isDistant: @escaping @MainActor () -> Bool = { false },
        waitForUpgrade: @escaping @MainActor () async throws -> Void = {}
    ) {
        self.isDistant = isDistant
        self.waitForUpgrade = waitForUpgrade
    }

    func waitUntilNearby() async throws {
        while isDistant() {
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
    }

    #if os(tvOS)
    public func record(
        _ heading: UIFocusHeading, from previous: (any UIFocusItem)?, to next: (any UIFocusItem)?, in shelf: UIView
    ) {
        // At a lazy edge UIKit can transfer focus from a virtual item to its button before
        // the row consumes the original direction.
        if heading.isEmpty, physicalDirection != nil, let previous, let next,
           shelf.contains(previous), shelf.contains(next) { return }
        physicalDirection = nil
        guard heading == .left || heading == .right, let previous, let next, previous !== next,
              shelf.contains(previous), shelf.contains(next) else { return }
        physicalDirection = heading == .right ? 1 : -1
    }
    #endif

    func takeDirection(in layout: LayoutDirection) -> Int? {
        defer { physicalDirection = nil }
        return physicalDirection.map { layout == .rightToLeft ? -$0 : $0 }
    }
}

public struct MediaRowView: View {
    package static func focusReportMilliseconds(legacyShowcase: Bool) -> Int {
        legacyShowcase ? 280 : 80
    }

    @Environment(\.plozzStagedPosterShelf) private var stagedShelf
    @Environment(\.layoutDirection) private var layoutDirection
    private var stagedPosterShelf: StagedPosterShelf? {
        (presentation == .poster && !showsSeriesArtwork) || (isLegacyShowcase && usesResumeWindow) ? stagedShelf : nil
    }
    @Environment(\.plozzPrefersFlatCompositing) private var prefersFlatCompositing
    @Environment(\.plozzCardCaptionIsShowcase) private var isShowcase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    private var observesPosterFocus: Bool {
        #if os(tvOS)
        isLegacyShowcase && !voiceOver && focusStyle.usesSystemEffect && cardStyle == .borderless
            && initialFocusID == nil && !tracksLoadingFocus && !usesFocusEntryGate
            && presentation != .episodeColumn && onRefocusComplete == nil
        #else
        false
        #endif
    }
    private var isLegacyShowcase: Bool {
        onCardFocused != nil && isShowcase && prefersFlatCompositing
    }
    private var usesResumeWindow: Bool {
        #if os(tvOS)
        // Recycling the button where a directional hold starts stops native repeats on
        // every hardware tier.
        showsResumeChip && (usesRowBrowsing || isLegacyShowcase)
            && !voiceOver && !hasWidePersonalVideoSlots && defaultFocusID == nil
        #else
        false
        #endif
    }

    public enum Presentation: Equatable, Sendable {
        case poster
        case landscape
        case episodeColumn
    }

    public enum PresentationElement: Identifiable {
        public enum ID: Hashable {
            case item(String)
            case loadingPlaceholder(Int)
        }

        case item(MediaItem)
        case loadingPlaceholder(Int)

        public var id: ID {
            switch self {
            case .item(let item):
                .item(item.stablePresentationID)
            case .loadingPlaceholder(let index):
                .loadingPlaceholder(index)
            }
        }
    }

    private let title: Text?
    private let onSeeAll: (() -> Void)?
    private let loadingPlaceholderCount: Int
    private let reservesLoadingFocus: Bool
    private let episodeEntry: MediaRowEpisodeEntry?
    /// Shares of the same storage can yield duplicate catalog IDs before enrichment supplies
    /// IDs for merging. Duplicate ForEach IDs can leave blank slots.
    package let items: [MediaItem]
    private let liveChannels: [HomeLiveTVChannel]
    private let onLiveChannelFocused: ((HomeLiveTVChannel) -> Void)?
    private let presentation: Presentation
    private let artworkPolicy: CardArtworkPolicy
    private let spoilerSettings: SpoilerSettings
    private let showsSeriesArtwork: Bool
    private let initialFocusID: String?
    @Environment(\.firstCardFocusRequest) private var firstCardFocusRequest
    private let initialScrollID: String?
    private let defaultFocusID: String?
    private let focusResetToken: Int
    private let isCovered: Bool
    private let onRefocusComplete: (() -> Void)?
    private let leadingInset: CGFloat
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.plozzCardCaptionsHidden) private var captionsHidden
    @Environment(\.plozzContinueWatchingCaptionsHidden) private var continueWatchingCaptionsHidden
    @Environment(\.plozzContinueWatchingCaptionsHiddenWithArtworkTitle) private var artworkCaptionsHidden
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzArtworkPolicy) private var presentationArtworkPolicy
    private var showsRailCaption: Bool {
        if showsSeriesArtwork { return !artworkCaptionsHidden }
        return !(presentationArtworkPolicy.area == .continueWatching ? continueWatchingCaptionsHidden : captionsHidden)
    }
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    #if os(tvOS)
    @Environment(\.mediaRowHeaderTrailingInset) private var pageTrailingSafeInset
    @State private var rowViewportWidth: CGFloat = 0
    @Environment(\.mediaRowSizingViewportWidth) private var sizingViewportWidth
    @State private var trailingSafeInset: CGFloat = 0
    #endif

    private var focusLiftAllowance: CGFloat { 28 }
    private let onSelect: (MediaItem) -> Void
    #if os(iOS)
    private var onSelectArtwork: ((MediaItem, MediaArtworkZoomSource) -> Void)?

    public func artworkNavigation(
        _ action: ((MediaItem, MediaArtworkZoomSource) -> Void)?
    ) -> Self {
        var copy = self
        copy.onSelectArtwork = action
        return copy
    }
    #endif
    private let onPlay: ((MediaItem) -> Void)?
    private let playsOnSelect: Bool
    private let showsResumeChip: Bool
    private let onFocusChange: ((MediaItem?) -> Void)?
    private let onFocusEntered: (() -> Void)?
    private let onCardFocused: ((MediaItem) -> Void)?
    private let onItemExposed: ((MediaItem) -> Void)?
    private let isExposureActive: Bool
    private let statusCue: ((MediaItem) -> Text?)?
    private var captionSubtitle: ((MediaItem) -> LocalizedStringResource?)?
    private let pendingRemovalIDs: Set<String>
    private let itemIDSet: Set<String>
    private let itemIndexByID: [String: Int]
    private let itemByID: [String: MediaItem]

    @Environment(\.plozzMetrics) private var metrics
    @State private var activity = MediaRowActivity()
    @State private var resumeWindowAnchor: (id: String, index: Int)?
    private static let resumeWindowStep = 4
    private var resumeAnchorIndex: Int {
        guard let anchor = resumeWindowAnchor else { return 0 }
        return itemIndexByID[anchor.id] ?? min(anchor.index, max(0, items.count - 1))
    }
    private var resumeWindowCenter: Int {
        let anchor = resumeAnchorIndex
        if let id = coveredFocusID ?? activity.lastFocusedID, let index = itemIndexByID[id],
           abs(index - anchor) >= Self.resumeWindowStep { return index }
        return anchor
    }
    @State private var coveredFocusID: String?
    @Namespace private var episodeEntrySpace
    @PlozzCardFocus private var entryPlaceholderFocused: Bool
    @State private var entryLayout = MediaRowEntryLayout()
    @State private var pendingEntryHandoff = false
    @State private var alignedEntryTarget: String?
    @PlozzCardFocus private var loadingCardFocused: Bool
    @State private var tracksLoadingFocus = false
    private var onBrowse: (() -> Void)?
    private var usesRowBrowsing = false
    private var hasWidePersonalVideoSlots = false
    private var onLoadMore: (@MainActor () async -> Void)?

    public func loadingMore(_ action: (@MainActor () async -> Void)?) -> Self {
        var copy = self
        copy.onLoadMore = action
        return copy
    }

    public func browsingRow(_ action: (() -> Void)?) -> Self {
        var copy = self
        copy.onBrowse = action
        copy.usesRowBrowsing = true
        return copy
    }

    public func adaptingPersonalVideoSlots(_ enabled: Bool) -> Self {
        var copy = self
        copy.hasWidePersonalVideoSlots = enabled && presentation == .poster && items.contains(where: \.isPersonalVideo)
        return copy
    }

    public func cardSubtitles(_ subtitle: @escaping (MediaItem) -> LocalizedStringResource?) -> Self {
        var copy = self
        copy.captionSubtitle = subtitle
        return copy
    }

    public init(
        title: Text?,
        items: [MediaItem],
        style: PosterCardView.Style = .poster,
        artworkPolicy: CardArtworkPolicy = .standard,
        spoilerSettings: SpoilerSettings = .default,
        showsSeriesArtwork: Bool = false,
        initialFocusID: String? = nil,
        initialScrollID: String? = nil,
        defaultFocusID: String? = nil,
        focusResetToken: Int = 0,
        isCovered: Bool = false,
        onRefocusComplete: (() -> Void)? = nil,
        leadingInset: CGFloat = PlozzTheme.Metrics.screenPadding,
        onFocusEntered: (() -> Void)? = nil,
        onFocusChange: ((MediaItem?) -> Void)? = nil,
        onCardFocused: ((MediaItem) -> Void)? = nil,
        onItemExposed: ((MediaItem) -> Void)? = nil,
        isExposureActive: Bool = true,
        statusCue: ((MediaItem) -> Text?)? = nil,
        pendingRemovalIDs: Set<String> = [],
        loadingPlaceholderCount: Int = 0,
        reservesLoadingFocus: Bool = false,
        episodeEntry: MediaRowEpisodeEntry? = nil,
        playsOnSelect: Bool = false,
        showsResumeChip: Bool = false,
        liveChannels: [HomeLiveTVChannel] = [],
        onLiveChannelFocused: ((HomeLiveTVChannel) -> Void)? = nil,
        onPlay: ((MediaItem) -> Void)? = nil,
        onSeeAll: (() -> Void)? = nil,
        onSelect: @escaping (MediaItem) -> Void
    ) {
        self.init(
            title: title,
            items: items,
            presentation: style == .poster ? .poster : .landscape,
            artworkPolicy: artworkPolicy,
            spoilerSettings: spoilerSettings,
            showsSeriesArtwork: showsSeriesArtwork,
            initialFocusID: initialFocusID,
            initialScrollID: initialScrollID,
            defaultFocusID: defaultFocusID,
            focusResetToken: focusResetToken,
            isCovered: isCovered,
            onRefocusComplete: onRefocusComplete,
            leadingInset: leadingInset,
            onFocusEntered: onFocusEntered,
            onFocusChange: onFocusChange,
            onCardFocused: onCardFocused,
            onItemExposed: onItemExposed,
            isExposureActive: isExposureActive,
            statusCue: statusCue,
            pendingRemovalIDs: pendingRemovalIDs,
            loadingPlaceholderCount: loadingPlaceholderCount,
            reservesLoadingFocus: reservesLoadingFocus,
            episodeEntry: episodeEntry,
            playsOnSelect: playsOnSelect,
            showsResumeChip: showsResumeChip,
            liveChannels: liveChannels,
            onLiveChannelFocused: onLiveChannelFocused,
            onPlay: onPlay,
            onSeeAll: onSeeAll,
            onSelect: onSelect
        )
    }

    public init(
        title: Text?,
        items: [MediaItem],
        presentation: Presentation,
        artworkPolicy: CardArtworkPolicy = .standard,
        spoilerSettings: SpoilerSettings = .default,
        showsSeriesArtwork: Bool = false,
        initialFocusID: String? = nil,
        initialScrollID: String? = nil,
        defaultFocusID: String? = nil,
        focusResetToken: Int = 0,
        isCovered: Bool = false,
        onRefocusComplete: (() -> Void)? = nil,
        leadingInset: CGFloat = PlozzTheme.Metrics.screenPadding,
        onFocusEntered: (() -> Void)? = nil,
        onFocusChange: ((MediaItem?) -> Void)? = nil,
        onCardFocused: ((MediaItem) -> Void)? = nil,
        onItemExposed: ((MediaItem) -> Void)? = nil,
        isExposureActive: Bool = true,
        statusCue: ((MediaItem) -> Text?)? = nil,
        pendingRemovalIDs: Set<String> = [],
        loadingPlaceholderCount: Int = 0,
        reservesLoadingFocus: Bool = false,
        episodeEntry: MediaRowEpisodeEntry? = nil,
        playsOnSelect: Bool = false,
        showsResumeChip: Bool = false,
        liveChannels: [HomeLiveTVChannel] = [],
        onLiveChannelFocused: ((HomeLiveTVChannel) -> Void)? = nil,
        onPlay: ((MediaItem) -> Void)? = nil,
        onSeeAll: (() -> Void)? = nil,
        onSelect: @escaping (MediaItem) -> Void
    ) {
        self.title = title
        self.onSeeAll = onSeeAll
        self.loadingPlaceholderCount = max(loadingPlaceholderCount, 0)
        self.reservesLoadingFocus = reservesLoadingFocus
        self.episodeEntry = episodeEntry
        let uniqueItems = Self.uniqued(items)
        self.items = uniqueItems
        self.liveChannels = liveChannels
        self.onLiveChannelFocused = onLiveChannelFocused
        self.presentation = presentation
        self.artworkPolicy = artworkPolicy
        self.spoilerSettings = spoilerSettings
        self.showsSeriesArtwork = showsSeriesArtwork
        self.initialFocusID = Self.presentationID(
            matching: initialFocusID,
            in: uniqueItems
        )
        self.initialScrollID = Self.presentationID(
            matching: initialScrollID,
            in: uniqueItems
        )
        self.defaultFocusID = Self.presentationID(
            matching: defaultFocusID,
            in: uniqueItems
        )
        self.focusResetToken = focusResetToken
        self.isCovered = isCovered
        self.onRefocusComplete = onRefocusComplete
        self.leadingInset = leadingInset
        self.onFocusEntered = onFocusEntered
        self.onFocusChange = onFocusChange
        self.onCardFocused = onCardFocused
        self.onItemExposed = onItemExposed
        self.isExposureActive = isExposureActive
        self.statusCue = statusCue
        self.pendingRemovalIDs = pendingRemovalIDs
        self.playsOnSelect = playsOnSelect
        self.showsResumeChip = showsResumeChip
        self.onPlay = onPlay
        self.onSelect = onSelect
        self.itemIDSet = Set(uniqueItems.map(\.stablePresentationID))
        var indexByID: [String: Int] = [:]
        var byID: [String: MediaItem] = [:]
        for (offset, item) in uniqueItems.enumerated() {
            indexByID[item.stablePresentationID] = offset
            byID[item.stablePresentationID] = item
        }
        self.itemIndexByID = indexByID
        self.itemByID = byID
    }

    private var tracksFocus: Bool {
        usesResumeWindow || tracksLoadingFocus || episodeEntry != nil || MediaRowFocusPolicy.observesFocus(
            initialFocusID: initialFocusID,
            defaultFocusID: defaultFocusID,
            hasOnFocusEntered: onFocusEntered != nil,
            hasOnFocusChange: onFocusChange != nil
        )
    }

    private var usesFocusEntryGate: Bool {
        episodeEntry != nil || MediaRowFocusPolicy.usesEntryGate(defaultFocusID: defaultFocusID)
    }

    private var gateTarget: String? {
        guard usesFocusEntryGate else { return nil }
        if episodeEntry != nil {
            return MediaRowEpisodeEntryPolicy.target(
                rememberedID: activity.entryTargetID, defaultID: defaultFocusID,
                itemIDs: itemIDSet, firstID: items.first?.stablePresentationID
            )
        }
        if let entryTargetID = activity.entryTargetID, itemIDSet.contains(entryTargetID) {
            return entryTargetID
        }
        guard let defaultFocusID, itemIDSet.contains(defaultFocusID) else { return nil }
        return defaultFocusID
    }

    private var gatesFocus: Bool {
        guard let gateTarget else { return false }
        return itemIDSet.contains(gateTarget)
    }

    private func cardIsDisabled(_ item: MediaItem) -> Bool {
        if episodeEntry?.isEnabled == false { return true }
        if let coveredFocusID {
            return item.stablePresentationID != coveredFocusID
        }
        if episodeEntry != nil {
            if showsEntryPlaceholder { return true }
            if episodeEntry?.isActive == true {
                return item.stablePresentationID != gateTarget
            }
        }
        return gatesFocus
            && !activity.focusEngaged
            && !activity.hasBrowsedSinceTargetChange
            && item.stablePresentationID != gateTarget
    }

    public static func uniqued(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter {
            seen.insert($0.stablePresentationID).inserted
        }
    }

    public static func presentationElements(
        items: [MediaItem],
        loadingPlaceholderCount: Int
    ) -> [PresentationElement] {
        presentationElementsFromUniqueItems(
            uniqued(items),
            loadingPlaceholderCount: loadingPlaceholderCount
        )
    }

    static func presentationElementsFromUniqueItems(
        _ uniqueItems: [MediaItem],
        loadingPlaceholderCount: Int
    ) -> [PresentationElement] {
        uniqueItems.map(PresentationElement.item)
            + (0..<max(loadingPlaceholderCount, 0)).map(
                PresentationElement.loadingPlaceholder
            )
    }

    static func presentationID(
        matching suppliedID: String?,
        in items: [MediaItem]
    ) -> String? {
        guard let suppliedID else { return nil }
        return items.first {
            $0.stablePresentationID == suppliedID || $0.id == suppliedID
        }?.stablePresentationID ?? suppliedID
    }

    @ViewBuilder
    private func rowElement(_ element: PresentationElement) -> some View {
        switch element {
        case .item(let item):
            tappableCard(for: item)
        case .loadingPlaceholder(let index):
            if index == 0, reservesLoadingFocus, items.isEmpty {
                loadingFocusEntry.frame(width: cardSlotWidth)
            } else {
                loadingPlaceholder
                    .frame(width: cardSlotWidth)
                    .opacity(episodeEntry == nil ? 1 : 0)
            }
        }
    }

    public var body: some View {
        if !items.isEmpty || !liveChannels.isEmpty || loadingPlaceholderCount > 0 || episodeEntry != nil
            || onSeeAll != nil || onBrowse != nil {
            MediaRowSection(
                title: title, leadingInset: leadingInset, spacing: layoutMetrics.sectionTitleSpacing,
                onSeeAll: usesRowBrowsing ? nil : onSeeAll, onFocusEntered: onFocusEntered
            ) {
                if items.isEmpty && loadingPlaceholderCount == 0 && onSeeAll != nil {
                    Text("No titles in this collection.")
                        .plozzForeground(.secondary)
                        .padding(.leading, leadingInset + navigationContentInset)
                }

                PinnedSidebarLeadingFade(
                    isActive: pinnedSidebarActive,
                    inset: navigationContentInset,
                    verticalOverhang: layoutMetrics.railShadowClearance,
                    cardPitch: hasWidePersonalVideoSlots ? nil : cardSlotWidth + layoutMetrics.cardSpacing
                ) {
                    ScrollViewReader { proxy in
                        MediaRowScroll(
                            metrics: layoutMetrics,
                            leadingInset: cardsLeadingInset, trailingInset: cardsTrailingInset,
                            windowed: usesPosterStrip || usesResumeWindow
                        ) {
                            let elements = Self.presentationElementsFromUniqueItems(
                                items,
                                loadingPlaceholderCount: max(
                                    loadingPlaceholderCount,
                                    episodeEntry != nil && items.isEmpty ? 1 : 0
                                )
                            )
                            #if os(tvOS)
                            if usesPosterStrip {
                                ShowcasePosterStrip(
                                    items: items, slotWidth: cardSlotWidth,
                                    viewportWidth: sizingViewportWidth ?? rowViewportWidth,
                                    spoilers: spoilerSettings, activity: activity, onSelect: onSelect
                                )
                                .background { MediaRowPressOrigin(activity: activity) }
                            } else if usesResumeWindow {
                                let center = resumeWindowCenter
                                let width = cardSlotWidth
                                let spacing = layoutMetrics.cardSpacing
                                let pitch = width + spacing
                                let slots = MediaRailLayout.wholeCards(
                                    available: sizingViewportWidth ?? rowViewportWidth,
                                    preferredSlot: width, spacing: spacing, rounding: .up, peekWidth: 0
                                )
                                let radius = slots + Self.resumeWindowStep
                                let start = max(0, center - radius)
                                let initial = max(Self.resumeWindowStep + 1, slots + 1)
                                let end = min(elements.count, center == 0 && resumeWindowAnchor == nil
                                    ? initial : center + radius)
                                let window = MediaRowFocusWindow(
                                    range: start..<end, count: elements.count,
                                    origin: activity.pressOriginID.flatMap { itemIndexByID[$0] }
                                )
                                let beforeGap = window.beforeGap.map { elements[$0].id }
                                HStack(spacing: spacing) {
                                    ForEach(window.indices.map { elements[$0] }) { element in
                                        rowElement(element)
                                            .padding(.trailing, element.id == beforeGap ? CGFloat(window.gap) * pitch : 0)
                                    }
                                }
                                .padding(.leading, CGFloat(window.leading) * pitch)
                                .padding(.trailing, CGFloat(window.trailing) * pitch)
                                .background { MediaRowPressOrigin(activity: activity) }
                            } else {
                                ForEach(elements) { rowElement($0) }
                            }
                            #else
                            ForEach(elements) { rowElement($0) }
                            #endif
                            ForEach(liveChannels) { channel in
                                HomeLiveTVCard(channel: channel, width: cardSlotWidth, isPoster: presentation == .poster) { focused in
                                    activity.pendingReport?.cancel()
                                    activity.pendingReport = nil
                                    onFocusEntered?()
                                    onLiveChannelFocused?(focused)
                                }
                            }
                            #if os(tvOS)
                            if let onBrowse, loadingPlaceholderCount == 0 {
                                MediaRowBrowseCard(
                                    width: cardSlotWidth,
                                    style: presentation == .poster ? .poster : .landscape,
                                    showsSeriesArtwork: showsSeriesArtwork,
                                    onFocus: {
                                        activity.pendingReport?.cancel()
                                        activity.pendingReport = nil
                                        onFocusEntered?()
                                        onFocusChange?(nil)
                                    }, action: onBrowse
                                )
                            }
                            #endif
                    }
                    .loadingMoreOnScroll(
                        onLoadMore,
                        trailingPlaceholderWidth: CGFloat(loadingPlaceholderCount)
                            * (cardSlotWidth + layoutMetrics.cardSpacing)
                    )
                    #if os(tvOS)
                    // On tvOS 26 an underfilled right-to-left scroll view can
                    // report content width as container width, shrinking cards
                    // on each layout pass.
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.size.width
                    } action: { _, width in
                        rowViewportWidth = width
                    }
                    .ignoresSafeArea(.container, edges: .trailing)
                    #endif
                    #if os(tvOS)
                    .modifier(HomeRowPreviewScrollViewport())
                    .onPlayPauseCommand(perform: observesPosterFocus && onPlay != nil ? playFocusedPoster : nil)
                    #endif
                    .padding(.top, layoutMetrics.railTopClearanceOffset)
                    .padding(.bottom, layoutMetrics.railBottomClearanceOffset)
                    .coordinateSpace(name: episodeEntrySpace)
                    .background {
                        if episodeEntry != nil, !activity.focusEngaged {
                            GeometryReader { geometry in
                                Color.clear.preference(
                                    key: MediaRowEntryLayoutKey.self,
                                    value: MediaRowEntryLayout(viewportWidth: geometry.size.width)
                                )
                            }
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if showsEntryPlaceholder {
                            episodeEntryPlaceholder
                        }
                    }
                    #if os(tvOS)
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.safeAreaInsets.trailing
                    } action: { _, inset in
                        trailingSafeInset = inset
                    }
                    #endif
                    .background {
                        #if os(tvOS)
                        if episodeEntry != nil {
                            NativeFocusRegionObserver(isEnabled: !isCovered && episodeEntry?.isEnabled != false) {
                                if showsEntryPlaceholder {
                                    pendingEntryHandoff = true
                                    reportEpisodeEntry()
                                } else {
                                    onFocusEntered?()
                                }
                            }
                        }
                        #endif
                    }
                    .observeEpisodeEntryLayout(episodeEntry != nil) { layout in
                        acceptEntryLayout(layout, using: proxy)
                    }
                    .onChange(of: episodeEntry?.phase) { _, _ in
                        acceptEntryLayout(entryLayout, using: proxy)
                    }
                    .onChange(of: episodeEntry?.isEnabled) { _, enabled in
                        guard enabled == true else { return }
                        applyInitialFocus(using: proxy)
                        acceptEntryLayout(entryLayout, using: proxy)
                    }
                    .onChange(of: entryPlaceholderFocused) { _, focused in
                        if focused {
                            pendingEntryHandoff = true
                            reportEpisodeEntry()
                        } else if !entryTargetReady {
                            pendingEntryHandoff = false
                        }
                    }
                    .onChange(of: episodeEntry?.isActive) { _, active in
                        guard active == true else { return }
                        pendingEntryHandoff = false
                        activity.focusEngaged = false
                        alignedEntryTarget = nil
                    }
                    // tvOS only enters a focus section in the swipe path. Put
                    // it on the full viewport so Down from any season reaches
                    // the gated episode, not on the moving stack.
                    .focusSectionIf(gatesFocus || episodeEntry != nil)
                    .navigationEntryFocus(reservesLoadingFocus && !items.isEmpty ? .content : nil)
                    .onAppear { applyInitialFocus(using: proxy) }
                    .onChange(of: itemIDSet) { previous, _ in
                        if reservesLoadingFocus, previous.isEmpty, loadingCardFocused,
                           let first = items.first?.stablePresentationID {
                            activity.requestFocus(first)
                        }
                        applyInitialFocus(using: proxy)
                    }
                    .modifier(MediaRowFocusObserver(activity: activity, observesPosterFocus: observesPosterFocus) { newValue in
                        handleFocusChange(to: newValue, using: proxy)
                    })
                    .onChange(of: defaultFocusID) { _, newTarget in
                        let remembersCurrentRow = episodeEntry != nil
                            && activity.lastFocusedID.map(itemIDSet.contains) == true
                        if remembersCurrentRow, episodeEntry?.isActive == false { return }
                        if activity.focusEngaged { activity.focusEngaged = false }
                        if !remembersCurrentRow {
                            activity.clearRememberedFocus()
                        } else {
                            activity.syncEntryTarget()
                        }
                        if activity.hasBrowsedSinceTargetChange != remembersCurrentRow {
                            activity.hasBrowsedSinceTargetChange = remembersCurrentRow
                        }
                        alignedEntryTarget = nil
                        if remembersCurrentRow { return }
                        guard let target = episodeEntry != nil ? gateTarget : newTarget,
                              itemIDSet.contains(target) else { return }
                        activity.didApplyInitialFocus = true
                        scrollToInitialPosition(target, using: proxy)
                    }
                    .onChange(of: isCovered) { _, covered in
                        guard covered else {
                            reclaimFocusAfterCovering(using: proxy)
                            return
                        }
                        coveredFocusID = activity.focusEngaged ? activity.lastFocusedID : nil
                        pendingEntryHandoff = false
                    }
                    .onChange(of: items.count) { old, new in
                    }
                    .onChange(of: itemIDSet) { _, _ in
                    }
                    .onChange(of: focusResetToken) { _, _ in
                        if activity.focusEngaged { activity.focusEngaged = false }
                        activity.syncEntryTarget()
                        if episodeEntry != nil {
                            pendingEntryHandoff = false
                            alignedEntryTarget = nil
                        } else if let target = gateTarget {
                            scrollToIfNeeded(target, using: proxy)
                        }
                    }
                }
                .environment(\.episodeColumnArtworkSize, episodeColumnArtworkSize)
                .environment(\.plozzMetrics, layoutMetrics)
                .task(id: seriesArtworkPrefetchIdentity) {
                    activity.seriesArtworkPrefetch.cancelAll()
                    guard showsSeriesArtwork, stagedPosterShelf == nil, !items.isEmpty else { return }
                    let index = min(activity.lastArtworkPrefetchIndex ?? 0, items.count - 1)
                    prefetchArtwork(around: items[index])
                }
                .onDisappear {
                    activity.pendingReport?.cancel()
                    activity.pendingReport = nil
                    activity.artworkPrefetchTasks.cancelAll()
                    activity.prefetchedIDs.removeAll(keepingCapacity: true)
                    activity.prefetchedPreviewIDs.removeAll(keepingCapacity: true)
                    activity.lastArtworkPrefetchIndex = nil
                    activity.seriesArtworkPrefetch.cancelAll()
                    pendingEntryHandoff = false
                }
            }
            .background {
                #if os(tvOS)
                if let onItemExposed {
                    MediaRowExposureDriver(
                        tracker: activity.exposure,
                        isActive: isExposureActive,
                        onExposure: onItemExposed
                    )
                }
                #endif
            }
        }
    }
    }

    /// On iOS a gesture in `focusableCard` can swallow taps inside a NavigationLink. Only this
    /// row needs its own tap handler.
    @ViewBuilder
    private func tappableCard(for item: MediaItem) -> some View {
        #if os(tvOS)
        if let onPlay, !observesPosterFocus {
            card(for: item)
                .onPlayPauseCommand { onPlay(item) }
        } else {
            card(for: item)
        }
        #elseif os(iOS)
        MediaArtworkZoomButton(id: item.stablePresentationID) { source in
            if let onSelectArtwork {
                onSelectArtwork(item, source)
            } else {
                onSelect(item)
            }
        } label: { card(for: item) }
            .buttonStyle(.plain)
        #else
        Button { onSelect(item) } label: { card(for: item) }
            .buttonStyle(.plain)
        #endif
    }

    private func playFocusedPoster() {
        guard let id = activity.focusedPosterID, let item = itemByID[id] else { return }
        onPlay?(item)
    }

    private var usesPosterStrip: Bool {
        #if os(tvOS)
        observesPosterFocus && stagedPosterShelf != nil && presentation == .poster && !showsSeriesArtwork
            && !items.isEmpty && loadingPlaceholderCount == 0
            && !hasWidePersonalVideoSlots && !showsResumeChip && !playsOnSelect && !isCovered
            && liveChannels.isEmpty && onItemExposed == nil && pendingRemovalIDs.isEmpty
            && statusCue == nil && captionSubtitle == nil && artworkPolicy == .standard
            && initialScrollID == nil && defaultFocusID == nil
            && items.allSatisfy { ($0.kind == .movie || $0.kind == .series || $0.kind == .episode) && !$0.isPersonalVideo }
        #else
        false
        #endif
    }

    @ViewBuilder
    private func card(for item: MediaItem) -> some View {
        switch presentation {
        case .poster, .landscape:
            trackedCard(
                PosterCardView(
                    item: item,
                    style: artworkStyle(for: item),
                    artworkPolicy: artworkPolicy,
                    spoilerSettings: spoilerSettings,
                    showsSeriesArtwork: showsSeriesArtwork,
                    captionSubtitle: captionSubtitle?(item),
                    statusCue: statusCue?(item),
                    playsOnSelect: playsOnSelect,
                    showsResumeChip: showsResumeChip,
                    isPendingRemoval: pendingRemovalIDs.contains(
                        item.stablePresentationID
                    ),
                    focusRequest: firstCardFocusRequest != nil && item.stablePresentationID == items.first?.stablePresentationID
                        ? firstCardFocusRequest : nil
                ) { onSelect(item) },
                for: item
            )
        case .episodeColumn:
            trackedCard(
                EpisodeColumnCard(
                    item: item,
                    spoilerSettings: spoilerSettings
                ) { onSelect(item) }
                .equatable()
                .environment(\.plozzMetrics, .standard),
                for: item
            )
        }
    }

    @ViewBuilder
    private func trackedCard<Card: View>(_ content: Card, for item: MediaItem) -> some View {
        let card = content
            .opacity(showsEntryPlaceholder ? 0 : 1)
            .accessibilityHidden(showsEntryPlaceholder)
            .frame(width: hasWidePersonalVideoSlots && item.isPersonalVideo ? landscapeSlotWidth : cardSlotWidth)
            .id(item.stablePresentationID)
            .background {
                #if os(tvOS)
                if onItemExposed != nil {
                    MediaRowExposureAnchor(tracker: activity.exposure, item: item)
                }
                #endif
                if episodeEntry != nil, !activity.focusEngaged, item.stablePresentationID == gateTarget {
                    GeometryReader { geometry in
                        Color.clear.preference(
                            key: MediaRowEntryLayoutKey.self,
                            value: MediaRowEntryLayout(target: .init(
                                id: item.stablePresentationID,
                                frame: geometry.frame(in: .named(episodeEntrySpace))
                            ))
                        )
                    }
                }
            }
            .onAppear {
                activity.visibleIDs.insert(item.stablePresentationID)
                if stagedPosterShelf == nil { prefetchArtwork(around: item) }
            }
            .onDisappear {
                activity.visibleIDs.remove(item.stablePresentationID)
            }
        if tracksFocus {
            card
                .modifier(MediaRowCardFocus(id: item.stablePresentationID))
                .disabled(cardIsDisabled(item))
        } else {
            card
        }
    }

    private var cardsLeadingInset: CGFloat {
        guard presentation != .episodeColumn else { return leadingInset }
        #if os(iOS)
        if presentation == .poster {
            return PlozziOSMediaRailLayout.artworkAlignedInset(leadingInset, metrics: layoutMetrics, cardStyle: cardStyle)
        }
        #endif
        return layoutMetrics.cardRowLeadingPadding(leadingInset, cardStyle: cardStyle)
    }

    private var cardsTrailingInset: CGFloat {
        #if os(tvOS)
        PlozzTheme.Metrics.screenPadding + max(trailingSafeInset, pageTrailingSafeInset)
        #elseif os(iOS)
        presentation == .poster ? cardsLeadingInset : PlozzTheme.Metrics.screenPadding
        #else
        PlozzTheme.Metrics.screenPadding
        #endif
    }

    private var cardSlotWidth: CGFloat {
        switch presentation {
        case .poster:
            #if os(tvOS)
            return metrics.portraitRowSlotWidth(
                viewportWidth: sizingViewportWidth ?? rowViewportWidth,
                leadingInset: leadingInset,
                cardStyle: cardStyle, showsCaption: showsRailCaption
            )
            #elseif os(iOS)
            return layoutMetrics.cardSlotWidth(for: .poster, cardStyle: cardStyle)
            #else
            return metrics.posterWidth
            #endif
        case .landscape:
            return landscapeSlotWidth
        case .episodeColumn:
            return episodeColumnArtworkSize.width + EpisodeColumnCard.trailingSpacing
        }
    }

    private var episodeColumnArtworkSize: CGSize {
        let original = EpisodeColumnCard.artworkSize
        #if os(tvOS)
        let available = (sizingViewportWidth ?? rowViewportWidth) - leadingInset
        guard presentation == .episodeColumn, available > 0 else { return original }
        let gap = layoutMetrics.cardSpacing + EpisodeColumnCard.trailingSpacing
        let count = MediaRailLayout.wholeCards(available: available, preferredSlot: original.width, spacing: gap)
        let width = MediaRailLayout.slotWidth(available: available, count: count, spacing: gap)
        return CGSize(width: width, height: width * original.height / original.width)
        #else
        return original
        #endif
    }

    private var landscapeSlotWidth: CGFloat {
        #if os(tvOS)
        layoutMetrics.cardSlotWidth(for: .landscape, cardStyle: cardStyle, showsSeriesArtwork: showsSeriesArtwork)
        #else
        metrics.cardSlotWidth(for: .landscape, cardStyle: .framed, showsSeriesArtwork: showsSeriesArtwork)
        #endif
    }

    private var loadingPlaceholder: some View {
        skeletonPlaceholder()
    }

    @ViewBuilder
    private func skeletonPlaceholder(
        isFocused: Bool = false, showsProgress: Bool = false, focus: PlozzCardFocus.Binding? = nil
    ) -> some View {
        switch presentation {
        case .poster:
            SkeletonCardView(
                style: .poster, showsSeriesArtwork: showsSeriesArtwork,
                isFocused: isFocused, showsProgress: showsProgress, focus: focus
            )
        case .landscape:
            SkeletonCardView(
                style: .landscape,
                showsSeriesArtwork: showsSeriesArtwork,
                isFocused: isFocused, showsProgress: showsProgress, focus: focus
            )
        case .episodeColumn:
            if let focus {
                EpisodeRowEntryPlaceholder(
                    showsStatus: showsProgress, isFocused: isFocused, nativeFocus: focus
                )
                .focusableCard(
                    isFocused: focus, cornerRadius: layoutMetrics.landscapeCardCornerRadius,
                    nativeFocusInContent: true, action: {}
                )
            } else {
                EpisodeRowEntryPlaceholder()
            }
        }
    }

    private var loadingFocusEntry: some View {
        skeletonPlaceholder(isFocused: loadingCardFocused, showsProgress: true, focus: $loadingCardFocused)
            #if os(tvOS)
            .onChange(of: firstCardFocusRequest, initial: true) { _, request in
                if request != nil { $loadingCardFocused.requestFocus() }
            }
            #endif
            .onChange(of: loadingCardFocused) { _, focused in
                guard focused else { return }
                tracksLoadingFocus = true
                onFocusEntered?()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading")
            .accessibilityIdentifier("media-row-loading-entry")
            .navigationEntryFocus(.pending)
    }

    private var layoutMetrics: PlozzMetrics {
        #if os(tvOS)
        if presentation == .landscape {
            return metrics.fittingLandscapeRow(
                viewportWidth: sizingViewportWidth ?? rowViewportWidth, leadingInset: leadingInset,
                cardStyle: cardStyle, showsSeriesArtwork: showsSeriesArtwork, showsCaption: showsRailCaption
            )
        }
        #endif
        return presentation == .episodeColumn ? .standard : metrics
    }

    private var artworkStyle: PosterCardView.Style {
        presentation == .poster ? .poster : .landscape
    }

    private func artworkStyle(for item: MediaItem) -> PosterCardView.Style {
        hasWidePersonalVideoSlots && item.isPersonalVideo ? .landscape : artworkStyle
    }

    private var entryTargetReady: Bool {
        MediaRowEpisodeEntryPolicy.targetReady(gateTarget, layout: entryLayout)
    }

    private var showsEntryPlaceholder: Bool {
        guard let episodeEntry else { return false }
        return MediaRowEpisodeEntryPolicy.showsPlaceholder(
            phase: episodeEntry.phase, targetReady: entryTargetReady, focusEngaged: activity.focusEngaged,
            hasBrowsedTarget: activity.entryTargetID.map(itemIDSet.contains) == true
        )
    }

    private func selectEpisodeEntryPlaceholder() {
        guard episodeEntry?.isEnabled != false else { return }
        if episodeEntry?.phase == .failed { episodeEntry?.onRetry?() }
    }

    private var episodeEntryPlaceholder: some View {
        HStack(alignment: .top, spacing: layoutMetrics.cardSpacing) {
                EpisodeRowEntryPlaceholder(
                    phase: episodeEntry?.phase ?? .loading,
                    showsStatus: true, isFocused: entryPlaceholderFocused,
                    nativeFocus: $entryPlaceholderFocused,
                    onSelect: selectEpisodeEntryPlaceholder
                )
                #if os(tvOS)
                .focusableCard(
                    isFocused: $entryPlaceholderFocused,
                    cornerRadius: layoutMetrics.landscapeCardCornerRadius,
                    isEnabled: episodeEntry?.isEnabled != false,
                    nativeFocusInContent: true,
                    action: selectEpisodeEntryPlaceholder
                )
                #else
                .focusable(episodeEntry?.isEnabled != false)
                .plozzCardFocusEffect()
                .focused($entryPlaceholderFocused.focusState)
                .onTapGesture(perform: selectEpisodeEntryPlaceholder)
                #endif
                .accessibilityIdentifier("episode-entry-placeholder")
                .environment(\.plozzCardStyle, .borderless)
                if episodeEntry?.phase == .loading || episodeEntry?.phase == .ready {
                    ForEach(0..<3, id: \.self) { _ in
                        EpisodeRowEntryPlaceholder().accessibilityHidden(true)
                    }
                }
        }
        .padding(.leading, leadingInset)
        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
        .padding(.vertical, layoutMetrics.railShadowClearance)
        .padding(.top, layoutMetrics.railTopClearanceOffset)
        .padding(.bottom, layoutMetrics.railBottomClearanceOffset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusSectionIf(true)
    }

    private func reportEpisodeEntry() {
        if let onPlaceholderFocus = episodeEntry?.onPlaceholderFocus {
            onPlaceholderFocus()
        } else {
            onFocusEntered?()
        }
    }

    private func acceptEntryLayout(_ layout: MediaRowEntryLayout, using proxy: ScrollViewProxy) {
        guard episodeEntry != nil, !activity.focusEngaged else { return }
        if entryLayout != layout { entryLayout = layout }
        guard episodeEntry?.phase == .ready,
              let target = gateTarget, itemIDSet.contains(target), !isCovered else { return }
        if MediaRowEpisodeEntryPolicy.targetReady(target, layout: layout) {
            guard pendingEntryHandoff, episodeEntry?.isEnabled != false else { return }
            pendingEntryHandoff = false
            onFocusEntered?()
            activity.requestFocus(target)
        } else if (layout.viewportWidth ?? 0) > 0, alignedEntryTarget != target {
            alignedEntryTarget = target
            if activity.lastFocusedID == target {
                proxy.scrollTo(target)
            } else {
                scrollToInitialPosition(target, using: proxy)
            }
        }
    }

    private func prefetchArtwork(around item: MediaItem, browseDirection: Int? = nil) {
        #if canImport(UIKit)
        guard let index = itemIndexByID[item.stablePresentationID] else {
            return
        }
        let direction = browseDirection ?? MediaRowPrefetchWindow.direction(
            from: activity.lastArtworkPrefetchIndex,
            to: index,
            fallback: activity.artworkPrefetchDirection
        )
        if direction != activity.artworkPrefetchDirection {
            activity.artworkPrefetchTasks.cancelAll()
            activity.prefetchedIDs.removeAll(keepingCapacity: true)
            activity.prefetchedPreviewIDs.removeAll(keepingCapacity: true)
        }
        activity.artworkPrefetchDirection = direction
        activity.lastArtworkPrefetchIndex = index
        let fullIndices = MediaRowPrefetchWindow.indices(
            from: index,
            direction: direction,
            count: items.count,
            lookahead: MediaRowPrefetchWindow.fullArtworkLookahead
        )
        if showsSeriesArtwork, presentation != .episodeColumn {
            activity.seriesArtworkPrefetch.update(fullIndices.map {
                let source = seriesArtworkSource(for: items[$0])
                return .init(id: source.identity) { await source.prepare() }
            })
            return
        }
        for i in fullIndices {
            let candidate = items[i]
            if browseDirection != nil, activity.visibleIDs.contains(candidate.stablePresentationID) { continue }
            if presentation == .episodeColumn {
                if activity.prefetchedIDs.insert(candidate.stablePresentationID).inserted {
                    let source = EpisodeArtworkSource(
                        item: candidate, spoilerSettings: spoilerSettings,
                        policy: presentationArtworkPolicy.forArea(.episodes)
                    )
                    activity.artworkPrefetchTasks.track(Task {
                        await ArtworkSession.warmLimiter.run {
                            guard !Task.isCancelled else { return }
                            await source.prepare()
                        }
                    })
                }
                continue
            }
            let style = artworkStyle(for: candidate)
            let variant: ArtworkImageVariant = style == .poster ? .posterCard : .landscapeCard
            let candidates = MediaArtworkPrefetchPolicy.candidates(
                for: candidate,
                style: style,
                spoilerSettings: spoilerSettings,
                showsSeriesArtwork: showsSeriesArtwork,
                artworkPolicy: artworkPolicy, policy: presentationArtworkPolicy
            )
            if style == .poster,
               let preview = candidates.first,
               MediaArtworkPrefetchPolicy.claimPreview(
                   for: candidate.stablePresentationID,
                   prefetchedIDs: &activity.prefetchedPreviewIDs,
                   isDistinct: ArtworkImageVariant.posterPreview.hasDistinctRequestURL(
                       from: variant, for: preview
                   )
               ) {
                trackPrefetch(preview, variant: .posterPreview)
            }
            if activity.prefetchedIDs.insert(candidate.stablePresentationID).inserted {
                for url in candidates.prefix(2) {
                    trackPrefetch(url, variant: variant)
                }
            }
        }
        if presentation == .poster {
            let near = Set(fullIndices)
            for i in MediaRowPrefetchWindow.indices(
                from: index,
                direction: direction,
                count: items.count,
                lookahead: MediaRowPrefetchWindow.previewArtworkLookahead
            ) where !near.contains(i) {
                let candidate = items[i]
                if browseDirection != nil, activity.visibleIDs.contains(candidate.stablePresentationID) { continue }
                guard artworkStyle(for: candidate) == .poster,
                      let preview = MediaArtworkPrefetchPolicy.candidates(
                          for: candidate,
                          style: .poster,
                          spoilerSettings: spoilerSettings,
                          showsSeriesArtwork: showsSeriesArtwork,
                          artworkPolicy: artworkPolicy, policy: presentationArtworkPolicy
                      ).first,
                      MediaArtworkPrefetchPolicy.claimPreview(
                          for: candidate.stablePresentationID,
                          prefetchedIDs: &activity.prefetchedPreviewIDs,
                          isDistinct: ArtworkImageVariant.posterPreview.hasDistinctRequestURL(
                              from: .posterCard, for: preview
                          )
                      )
                else { continue }
                trackPrefetch(preview, variant: .posterPreview)
            }
        }
        #endif
    }

    private var seriesArtworkPrefetchIdentity: [String] {
        showsSeriesArtwork && stagedPosterShelf == nil ? items.map { seriesArtworkSource(for: $0).identity } : []
    }

    private func seriesArtworkSource(for item: MediaItem) -> ContinueWatchingArtworkSource {
        ContinueWatchingArtworkSource(
            item: item, style: artworkStyle, policy: presentationArtworkPolicy, cardPolicy: artworkPolicy
        )
    }

    private func trackPrefetch(
        _ url: URL,
        variant: ArtworkImageVariant
    ) {
        if let task = ArtworkImageCache.shared.prefetch(
            url,
            variant: variant
        ) {
            activity.artworkPrefetchTasks.track(task)
        }
    }

    private func applyInitialFocus(using proxy: ScrollViewProxy) {
        guard !isCovered else { return }
        if initialFocusID != nil, episodeEntry?.isEnabled == false { return }
        if episodeEntry != nil, initialFocusID != nil,
           !activity.didApplyInitialFocus, showsEntryPlaceholder {
            activity.didApplyInitialFocus = true
            entryPlaceholderFocused = true
            return
        }
        if let target = initialFocusID,
           !activity.didApplyInitialFocus,
           itemIDSet.contains(target) {
            activity.didApplyInitialFocus = true
            scrollToInitialPosition(target, using: proxy)
            DispatchQueue.main.async { activity.requestFocus(target) }
            return
        }
        if let target = initialScrollID,
           !activity.didApplyInitialFocus,
           itemIDSet.contains(target) {
            activity.didApplyInitialFocus = true
            DispatchQueue.main.async { scrollToInitialPosition(target, using: proxy) }
        }
    }

    /// LazyHStack calls `onAppear` for offscreen buffer cards, so `visibleIDs` cannot tell
    /// whether the opening target is aligned.
    private func scrollToInitialPosition(_ target: String, using proxy: ScrollViewProxy) {
        proxy.scrollTo(target, anchor: .leading)
    }

    private func handleFocusChange(to newValue: String?, using proxy: ScrollViewProxy) {
        // During a horizontal hold, recycling can briefly set focus to nil. Re-arming the
        // gate then disables cards mid-scroll and strands focus.
        guard let newValue else { return }
        if usesResumeWindow, let index = itemIndexByID[newValue],
           abs(index - resumeAnchorIndex) >= Self.resumeWindowStep
            || resumeWindowAnchor.map({ itemIndexByID[$0.id] == nil }) == true {
            resumeWindowAnchor = (newValue, index)
        }
        if !activity.hasBrowsedSinceTargetChange { activity.hasBrowsedSinceTargetChange = true }
        if let direction = stagedPosterShelf?.takeDirection(in: layoutDirection), let item = itemByID[newValue] {
            prefetchArtwork(around: item, browseDirection: direction)
        }
        if let onCardFocused, let item = itemByID[newValue] { onCardFocused(item) }
        let wasEngaged = activity.focusEngaged
        if !wasEngaged { onFocusEntered?() }
        activity.recordFocusedCard(newValue, gateActive: false)
        if !wasEngaged,
           let target = gateTarget,
           newValue != target,
           itemIDSet.contains(target) {
            activity.focusEngaged = true
            activity.recordFocusedCard(target, gateActive: false)
            redirectFocus(to: target, using: proxy)
            return
        }
        if !activity.focusEngaged { activity.focusEngaged = true }
        scheduleFocusReport(for: newValue)
    }

    /// Claim focus immediately to avoid flashing the wrong card, then reassert it once because
    /// tvOS restoration can arrive later and override it.
    private func reclaimFocusAfterCovering(using proxy: ScrollViewProxy) {
        guard let target = coveredFocusID, itemIDSet.contains(target) else {
            coveredFocusID = nil
            onRefocusComplete?()
            return
        }
        scrollToIfNeeded(target, using: proxy)
        claimFocus(target)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            claimFocus(target)
            coveredFocusID = nil
            onRefocusComplete?()
        }
    }

    private func claimFocus(_ target: String) {
        guard activity.focus?.wrappedValue != target else { return }
        activity.requestFocus(target)
        activity.recordFocusedCard(target, gateActive: false)
        if !activity.focusEngaged { activity.focusEngaged = true }
    }

    private func scheduleFocusReport(for id: String) {
        let item = itemByID[id]
        activity.pendingReport?.cancel()
        let work = DispatchWorkItem {
            guard (observesPosterFocus ? activity.focusedPosterID : activity.focus?.wrappedValue) == id else { return }
            prefetchHeroPreview(for: item)
            onFocusChange?(item)
        }
        activity.pendingReport = work
        let delay = Self.focusReportMilliseconds(legacyShowcase: isLegacyShowcase)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }

    private func prefetchHeroPreview(for item: MediaItem?) {
        #if canImport(UIKit)
        guard artworkPolicy == .standard,
              let item,
              !activity.prefetchedHeroIDs.contains(item.stablePresentationID) else {
            return
        }
        #if os(tvOS)
        if item.kind == .movie || item.kind == .series { return }
        #endif
        let references = presentationArtworkPolicy.forArea(.details)
            .references(for: item, placement: .detailBackdrop)
        guard let reference = references.first else { return }
        activity.prefetchedHeroIDs.insert(item.stablePresentationID)
        ArtworkImageCache.shared.prefetch(reference, variant: .heroPreview)
        #endif
    }

    private func redirectFocus(to target: String, using proxy: ScrollViewProxy) {
        scrollToIfNeeded(target, using: proxy, animated: true)
        DispatchQueue.main.async { activity.requestFocus(target) }
    }

    private func scrollToIfNeeded(
        _ target: String,
        using proxy: ScrollViewProxy,
        anchor: UnitPoint = .leading,
        animated: Bool = false
    ) {
        guard !activity.visibleIDs.contains(target) else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(target, anchor: anchor)
            }
        } else {
            proxy.scrollTo(target, anchor: anchor)
        }
    }
}

public enum MediaRowPrefetchWindow {
    public static let fullArtworkLookahead = 8
    public static let previewArtworkLookahead = 16

    public static func direction(
        from previousIndex: Int?,
        to index: Int,
        fallback: Int
    ) -> Int {
        guard let previousIndex, previousIndex != index else {
            return fallback < 0 ? -1 : 1
        }
        return index < previousIndex ? -1 : 1
    }

    public static func indices(
        from index: Int,
        direction: Int,
        count: Int,
        lookahead: Int
    ) -> [Int] {
        guard count > 0, index >= 0, index < count else { return [] }
        if direction < 0 {
            let lower = max(0, index - max(lookahead, 0))
            return Array(stride(from: index, through: lower, by: -1))
        }
        let upper = min(count - 1, index + max(lookahead, 0))
        return Array(index...upper)
    }
}

private struct MediaRowFocusObserver: ViewModifier {
    let activity: MediaRowActivity
    let observesPosterFocus: Bool
    let onChange: (String?) -> Void
    @FocusState private var focusedID: String?

    func body(content: Content) -> some View {
        activity.focus = $focusedID
        return content
            .environment(\.mediaRowFocus, $focusedID)
            .environment(\.mediaRowPosterFocus, observesPosterFocus ? posterFocusChanged : nil)
            .onChange(of: focusedID) { _, value in onChange(value) }
    }

    private func posterFocusChanged(_ id: String, focused: Bool) {
        if focused {
            activity.focusedPosterID = id
            DispatchQueue.main.async {
                guard activity.focusedPosterID == id else { return }
                onChange(id)
            }
        } else if activity.focusedPosterID == id {
            activity.focusedPosterID = nil
        }
    }
}

private struct MediaRowFocusKey: EnvironmentKey {
    static let defaultValue: FocusState<String?>.Binding? = nil
}

extension EnvironmentValues {
    @Entry var mediaRowPosterFocus: ((String, Bool) -> Void)?
    var mediaRowFocus: FocusState<String?>.Binding? {
        get { self[MediaRowFocusKey.self] }
        set { self[MediaRowFocusKey.self] = newValue }
    }
}

private struct MediaRowCardFocus: ViewModifier {
    let id: String
    @Environment(\.mediaRowFocus) private var focus
    @Environment(\.mediaRowPosterFocus) private var report

    func body(content: Content) -> some View {
        if let report {
            content.environment(\.mediaPosterFocus, { report(id, $0) })
        } else if let focus {
            content.focused(focus, equals: id)
        } else {
            content
        }
    }
}

@MainActor
@Observable
final class MediaRowActivity {
    @ObservationIgnored var focusedPosterID: String?
    @ObservationIgnored var pressOriginID: String?
    #if os(tvOS)
    @ObservationIgnored let exposure = MediaRowExposureTracker()
    #endif
    var focusEngaged = false
    @ObservationIgnored var lastFocusedID: String?
    var entryTargetID: String?
    var hasBrowsedSinceTargetChange = false

    func recordFocusedCard(_ id: String?, gateActive: Bool) {
        lastFocusedID = id
        if gateActive, entryTargetID != id {
            entryTargetID = id
        }
    }

    func syncEntryTarget() {
        if entryTargetID != lastFocusedID {
            entryTargetID = lastFocusedID
        }
    }

    func clearRememberedFocus() {
        lastFocusedID = nil
        if entryTargetID != nil {
            entryTargetID = nil
        }
    }

    @ObservationIgnored var didApplyInitialFocus = false
    @ObservationIgnored var visibleIDs: Set<String> = []
    @ObservationIgnored var pendingReport: DispatchWorkItem?
    @ObservationIgnored var prefetchedIDs: Set<String> = []
    @ObservationIgnored var prefetchedPreviewIDs: Set<String> = []
    @ObservationIgnored var lastArtworkPrefetchIndex: Int?
    @ObservationIgnored var artworkPrefetchDirection = 1
    @ObservationIgnored fileprivate let artworkPrefetchTasks = ArtworkPrefetchTasks()
    @ObservationIgnored var prefetchedHeroIDs: Set<String> = []
    @ObservationIgnored let seriesArtworkPrefetch = ArtworkPrefetchWindow.homeTitles()
    @ObservationIgnored var focus: FocusState<String?>.Binding?

    func requestFocus(_ id: String) {
        guard let focus else {
            PlozzLog.app.error("Media row focus requested before its focus scope was installed")
            return
        }
        focus.wrappedValue = id
    }
}

private final class ArtworkPrefetchTasks {
    private var tasks: [Task<Void, Never>] = []

    func track(_ task: Task<Void, Never>) {
        tasks.append(task)
    }

    func cancelAll() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll(keepingCapacity: true)
    }

    deinit {
        tasks.forEach { $0.cancel() }
    }
}

enum MediaRowFocusPolicy {
    static func observesFocus(
        initialFocusID: String?,
        defaultFocusID: String?,
        hasOnFocusEntered: Bool,
        hasOnFocusChange: Bool
    ) -> Bool {
        initialFocusID != nil
            || defaultFocusID != nil
            || hasOnFocusEntered
            || hasOnFocusChange
    }

    static func usesEntryGate(defaultFocusID: String?) -> Bool {
        defaultFocusID != nil
    }
}

public enum MediaArtworkPrefetchPolicy {
    public static func claimPreview(
        for id: String,
        prefetchedIDs: inout Set<String>,
        isDistinct: @autoclosure () -> Bool
    ) -> Bool {
        !prefetchedIDs.contains(id) && isDistinct() && prefetchedIDs.insert(id).inserted
    }

    public static func candidates(
        for item: MediaItem,
        style: PosterCardView.Style,
        spoilerSettings: SpoilerSettings,
        showsSeriesArtwork: Bool = false,
        artworkPolicy: CardArtworkPolicy = .standard,
        policy: ArtworkPresentationPolicy = .init()
    ) -> [URL] {
        if showsSeriesArtwork {
            guard item.kind == .episode else {
                return item.artworkCandidates(for: style, artworkPolicy: artworkPolicy, policy: policy)
            }
            return seriesArtworkCandidates(for: item, style: style)
        }
        if item.kind == .episode,
           spoilerSettings.shouldHideThumbnail(for: item),
           spoilerSettings.mode == .placeholder || style == .poster {
            return seriesArtworkCandidates(for: item, style: style)
        }
        return item.artworkCandidates(for: style, artworkPolicy: artworkPolicy, policy: policy)
    }

    private static func seriesArtworkCandidates(
        for item: MediaItem,
        style: PosterCardView.Style
    ) -> [URL] {
        let candidates = style == .poster
            ? [item.seriesPosterURL, item.fallbackArtworkURL]
            : [item.fallbackArtworkURL, item.seriesPosterURL]
        return candidates.compactMap { $0 }
    }
}

private extension View {
    @ViewBuilder
    func observeEpisodeEntryLayout(_ enabled: Bool, action: @escaping (MediaRowEntryLayout) -> Void) -> some View {
        if enabled {
            onPreferenceChange(MediaRowEntryLayoutKey.self, perform: action)
        } else {
            self
        }
    }

    @ViewBuilder
    func focusSectionIf(_ enabled: Bool) -> some View {
        #if os(tvOS)
        if enabled {
            focusSection()
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#endif
