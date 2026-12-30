#if canImport(SwiftUI)
import Observation
import SwiftUI
import CoreModels
import CoreNetworking

/// A horizontally-scrolling, focusable row of media cards with a title.
/// Reused by Home (Continue Watching, Latest) and detail (episodes, related).
/// The one definition of a rail heading's type.
///
/// Shared so a skeleton standing in for a rail can reserve exactly the height the
/// real heading will take. A placeholder that guesses is a placeholder that
/// shifts the page when the content lands.
public enum PlozzRailTitle {
    /// The platform's own section header, not a tvOS size shrunk down.
    /// tvOS metrics resolve viewing-distance sizing and system text size;
    /// iOS uses its native Dynamic Type title.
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
    /// One explicit entry request scoped to a single detail rail.
    @Entry package var firstCardFocusRequest: UUID?
}

public extension EnvironmentValues {
    /// Title-safe space restored by a page whose artwork ignores the trailing safe area.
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

/// One native row host, not a remembered card index. SwiftUI focus may briefly
/// be nil on a fast hold, or return to a different index after vertical travel.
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
        // At the lazy edge UIKit can transfer focus from a virtual item to its
        // realized button before the row consumes the original heading.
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
        // Callback-only Home rows can use the poster's existing focus event.
        // A placeholder handoff or an explicit focus request needs a writable binding.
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
        // Home opts into row browsing even without a See All card. On every
        // hardware tier, recycling the button that began a hold ends native repeats.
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

    /// Pre-built: a row heading is either a row-kind name (copy) or a library
    /// name (provider content), and only the caller knows which. `nil` renders no
    /// heading (previously spelled as an empty string).
    private let title: Text?
    private let onSeeAll: (() -> Void)?
    private let loadingPlaceholderCount: Int
    /// Gives the first pending Home row a visible waiting destination. Other
    /// skeletons stay inert; data arriving below must not choose initial focus.
    private let reservesLoadingFocus: Bool
    private let episodeEntry: MediaRowEpisodeEntry?
    /// Row contents, guaranteed to hold each `id` once.
    ///
    /// `ForEach` over `Identifiable` requires unique ids; duplicates are
    /// undefined behaviour and render as a blank slot where a card should be —
    /// the row reserves space for the repeat and then draws nothing in it.
    ///
    /// This is reachable in normal use, not a theoretical guard. Two media shares
    /// can point at the *same* storage — the same server over NFS and over SMB,
    /// say — and identical relative paths then produce identical catalog ids.
    /// Cross-server merging unions by external identity (TMDb and the like), so
    /// until enrichment has supplied those ids it has nothing to match on and
    /// both copies survive into the row.
    package let items: [MediaItem]
    private let liveChannels: [HomeLiveTVChannel]
    private let onLiveChannelFocused: ((HomeLiveTVChannel) -> Void)?
    private let presentation: Presentation
    private let artworkPolicy: CardArtworkPolicy
    private let spoilerSettings: SpoilerSettings
    /// Identify each card by its show — the show's artwork with its logo over it
    /// — rather than by the item's own thumbnail. Continue Watching opts in.
    private let showsSeriesArtwork: Bool
    /// When set, the row scrolls to and moves focus onto the matching item the
    /// first time it appears (used by series/season detail to surface the
    /// "next up" episode). `nil` keeps the platform's default focus behaviour.
    private let initialFocusID: String?
    @Environment(\.firstCardFocusRequest) private var firstCardFocusRequest
    /// When set, the row scrolls so the matching item is leading-aligned the first
    /// time it appears, **without** moving focus onto it. Used when focus should
    /// stay elsewhere (e.g. the hero's Play button) while the row is still
    /// pre-positioned at a chosen episode. Ignored when `initialFocusID` is set.
    private let initialScrollID: String?
    /// When set, the matching item becomes the row's *default focus* — the card
    /// focus lands on when focus first moves **into** the row from outside (e.g.
    /// pressing down from the hero Play button), regardless of which card is
    /// geometrically nearest. Used so the episode the Play button resumes is the
    /// one focused on entry, even when it's far down a long season.
    private let defaultFocusID: String?
    /// Bumped by the parent whenever focus moves to a sibling control *above* the
    /// row (e.g. the season tab bar). This is the deterministic signal that focus
    /// has genuinely left the row, so the entry gate re-arms *only* here — never by
    /// inferring "focus left" from a transient `nil`, which a fast horizontal hold
    /// produces constantly (the focused card is recycled between frames) and which
    /// would otherwise disable cards mid-browse and strand the focus indicator.
    private let focusResetToken: Int
    /// Bumped to actively move focus back onto this row's gate target (the card
    /// focus was last on). Used when returning from a pushed page: tvOS restores
    /// focus by geometry and can land anywhere, so the row has to reclaim it
    /// rather than merely re-arm its entry gate.
    /// Whether another page is currently covering this row's page. On the way in
    /// the row snapshots the card focus was on; on the way out it restores focus
    /// to that snapshot, because tvOS hands focus to the page's hero instead and
    /// can overwrite the row's live memory in the process.
    private let isCovered: Bool
    /// Called once the row has finished reclaiming focus, so the caller can stop
    /// suppressing the side effects of the system's own focus moves.
    private let onRefocusComplete: (() -> Void)?
    /// Leading inset for the row's title and first card. Defaults to the standard
    /// screen padding (Home rows); detail pages pass the larger hero leading
    /// padding so the row aligns with the hero text above it.
    private let leadingInset: CGFloat
    /// How far the navigation chrome insets page content. Added to `leadingInset`
    /// so the row's FIRST card clears the rail, while the scroll viewport still
    /// spans the full width — which is what lets cards scroll *under* the rail and
    /// fade out there instead of being cut off at a narrowed viewport edge.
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
    /// Keeps branch-specific masking completely out of native navigation styles.
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    #if os(tvOS)
    @Environment(\.mediaRowHeaderTrailingInset) private var pageTrailingSafeInset
    @State private var rowViewportWidth: CGFloat = 0
    @Environment(\.mediaRowSizingViewportWidth) private var sizingViewportWidth
    @State private var trailingSafeInset: CGFloat = 0
    #endif

    /// Extra scroll margin beyond the fade, so a FOCUSED card — which grows
    /// outward past its layout frame — still parks entirely clear of the feather.
    /// Parking a card exactly at the fade's end looks correct at rest and clipped
    /// the moment it takes focus, which is the symptom this exists to prevent.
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
    /// When `true`, selecting a card starts playback immediately, so its cards
    /// show the resume chip (play glyph + progress bar + time). Threaded to
    /// `PosterCardView.playsOnSelect`.
    private let playsOnSelect: Bool
    /// Shows resume progress when selection opens details rather than playing.
    private let showsResumeChip: Bool
    /// Called whenever focus moves onto a card (with that item). Used by series
    /// detail to mirror the focused episode into the page hero. When set, every
    /// card becomes individually focus-tracked.
    private let onFocusChange: ((MediaItem?) -> Void)?
    /// Fires synchronously when focus reaches any card in the row. Unlike
    /// `onFocusChange`, this is not settle-debounced and is intended for lightweight
    /// cosmetic state such as the series hero recede.
    private let onFocusEntered: (() -> Void)?
    /// Fires synchronously every time focus lands on a card, with no settle
    /// debounce and no once-per-entry gate. For layout that has to follow focus
    /// immediately, such as a Home that pins the focused row.
    private let onCardFocused: ((MediaItem) -> Void)?
    private let onItemExposed: ((MediaItem) -> Void)?
    private let isExposureActive: Bool
    /// Optional cue drawn on selected card kinds (e.g. a Related row
    /// marks sequels/spin-offs as "Continues"). The row owns card construction,
    /// so callers need this seam rather than rebuilding the whole rail.
    private let statusCue: ((MediaItem) -> Text?)?
    private var captionSubtitle: ((MediaItem) -> LocalizedStringResource?)?
    /// Cards retained by a stale Watchlist row after their removal was accepted.
    private let pendingRemovalIDs: Set<String>
    /// Stable lookup tables so focus/prefetch hot paths avoid repeated linear scans.
    private let itemIDSet: Set<String>
    private let itemIndexByID: [String: Int]
    private let itemByID: [String: MediaItem]

    @Environment(\.plozzMetrics) private var metrics
    @State private var activity = MediaRowActivity()
    @State private var resumeWindowAnchor: (id: String, index: Int)?
    private static let resumeWindowStep = 4
    private var resumeAnchorIndex: Int {
        guard let anchor = resumeWindowAnchor else { return 0 }
        // Removing the anchor leaves the scroll offset in place. Keep its
        // neighbours mounted there instead of rendering only the first screen.
        return itemIndexByID[anchor.id] ?? min(anchor.index, max(0, items.count - 1))
    }
    private var resumeWindowCenter: Int {
        let anchor = resumeAnchorIndex
        // A history refresh can reorder the focused item while its detail is open.
        if let id = coveredFocusID ?? activity.lastFocusedID, let index = itemIndexByID[id],
           abs(index - anchor) >= Self.resumeWindowStep { return index }
        return anchor
    }
    /// The card focus was on when this row's page was covered — see `isCovered`.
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
        // Every derived table is built from the DEDUPED array, never from the
        // caller's. Building them from the original left indices pointing at
        // pre-collapse offsets — with [A, A, B], B rendered at 1 but was recorded
        // at 2, which aborted artwork prefetch — and `byID` holding the *discarded*
        // duplicate, so focusing the surviving card reported the wrong item.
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

    /// Whether each card needs an individual focus binding installed — required
    /// to move the resume window, drive initial/default focus or update the hero.
    private var tracksFocus: Bool {
        usesResumeWindow || tracksLoadingFocus || episodeEntry != nil || MediaRowFocusPolicy.observesFocus(
            initialFocusID: initialFocusID,
            defaultFocusID: defaultFocusID,
            hasOnFocusEntered: onFocusEntered != nil,
            hasOnFocusChange: onFocusChange != nil
        )
    }

    /// Focus observation and directional entry gating are separate concerns.
    /// A callback-only row needs per-card bindings, but must retain tvOS's normal
    /// column-aligned navigation rather than becoming a remembered focus section.
    private var usesFocusEntryGate: Bool {
        episodeEntry != nil || MediaRowFocusPolicy.usesEntryGate(defaultFocusID: defaultFocusID)
    }

    /// The card the entry gate targets: the card focus last settled on in this row
    /// once the user has browsed (`entryTargetID`, synced from `lastFocusedID`
    /// only when the gate is armed), otherwise the externally supplied
    /// `defaultFocusID` (the resume/came-in episode). Reading `entryTargetID`
    /// rather than `lastFocusedID` keeps horizontal browsing from invalidating
    /// `MediaRowView.body` while the gate is inactive.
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

    /// Whether the row restricts entry focus to a single target card — only when a
    /// `gateTarget` is set *and* it exists in the row. We keep that card scrolled
    /// into view whenever the row isn't engaged (see `handleFocusChange` /
    /// `onChange(of: defaultFocusID)`), so it's always realised in the lazy stack
    /// and the row never becomes unreachable while the others are disabled.
    private var gatesFocus: Bool {
        guard let gateTarget else { return false }
        return itemIDSet.contains(gateTarget)
    }

    /// While the row is gated and not yet engaged, every card *except* the target
    /// is removed from the focus system, so focus entering the row can only ever
    /// land on the target — no transient highlight on the geometrically-nearest
    /// card. `PosterCardView` ignores `isEnabled`, so this affects focusability
    /// only, never appearance.
    private func cardIsDisabled(_ item: MediaItem) -> Bool {
        if episodeEntry?.isEnabled == false { return true }
        // While the page is covered, the only focusable card is the one focus
        // will be restored to. The system re-establishes focus by geometry as
        // the page reappears, and leaving the other cards focusable let it land
        // on one of them (or the row below) visibly before we corrected it.
        if let coveredFocusID {
            return item.stablePresentationID != coveredFocusID
        }
        if episodeEntry != nil {
            if showsEntryPlaceholder { return true }
            if episodeEntry?.isActive == true {
                return item.stablePresentationID != gateTarget
            }
        }
        // The gate stops disabling cards for good once the row has been browsed.
        //
        // Disabling exists ONLY to avoid a transient highlight on the
        // geometrically-nearest card as focus enters the row; the real targeting
        // is `handleFocusChange` redirecting to `gateTarget`, which still runs on
        // every re-entry. So the cost of dropping it is cosmetic, and the cost of
        // keeping it turned out not to be.
        //
        // Keying it on `focusEngaged` was the bug. That flag is reset by
        // `focusResetToken`, which the page bumps on season-bar and hero focus
        // events — and during a fast horizontal hold `focusedID` blips to nil
        // between cards (see `handleFocusChange`). A bump landing in one of those
        // blips disabled every card but the target WHILE THE USER WAS BROWSING:
        // tvOS lost its focus candidate, scrambled for focusable content, and the
        // lazy stack realised from the beginning. Measured on device: holding LEFT
        // from #114 walked to #109, then the row teleported to #0...#4 and the
        // gate dragged it back — the "bounce".
        //
        // `hasBrowsedSinceTargetChange` only ever resets at the discrete moments
        // the row is genuinely re-entered from scratch (a new `defaultFocusID`,
        // i.e. season switch or open), so no token churn can revive the gate
        // under the user.
        return gatesFocus
            && !activity.focusEngaged
            && !activity.hasBrowsedSinceTargetChange
            && item.stablePresentationID != gateTarget
    }

    /// First occurrence wins, order otherwise preserved: callers have already
    /// sorted these (Recently Added by date, Continue Watching by progress), so
    /// the survivor must be the one the ordering chose.
    public static func uniqued(_ items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        return items.filter {
            seen.insert($0.stablePresentationID).inserted
        }
    }

    /// One stable collection for a row or grid boundary. Real items retain their
    /// presentation identity, duplicates collapse first-wins, and placeholders are
    /// siblings rather than being repeated once per item.
    public static func presentationElements(
        items: [MediaItem],
        loadingPlaceholderCount: Int
    ) -> [PresentationElement] {
        presentationElementsFromUniqueItems(
            uniqued(items),
            loadingPlaceholderCount: loadingPlaceholderCount
        )
    }

    /// Builds presentation elements from items that were already deduplicated
    /// upstream (e.g. in `MediaRowView.init`), avoiding a redundant second
    /// `uniqued(_:)` pass on every `body` evaluation.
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
                                // Crossing a lazy group can consume a remote press on its
                                // focus filler. Keep both neighbours in one stable stack
                                // and reserve the exact scroll width of the omitted cards.
                                let center = resumeWindowCenter
                                let width = cardSlotWidth
                                let spacing = layoutMetrics.cardSpacing
                                let pitch = width + spacing
                                // Keep a viewport on either side even just before a
                                // window shift, when focus can reverse at either edge.
                                let slots = MediaRailLayout.wholeCards(
                                    available: sizingViewportWidth ?? rowViewportWidth,
                                    preferredSlot: width, spacing: spacing, rounding: .up, peekWidth: 0
                                )
                                let radius = slots + Self.resumeWindowStep
                                let start = max(0, center - radius)
                                // Until the first horizontal shift there is no
                                // reverse travel to cover. Include the clipped
                                // poster and one real target just beyond it.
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
                    // On tvOS 26, an underfilled RTL scroll view can report its content
                    // width as the container width, shrinking the cards on every layout.
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.size.width
                    } action: { _, width in
                        rowViewportWidth = width
                    }
                    .ignoresSafeArea(.container, edges: .trailing)
                    #endif
                    #if os(tvOS)
                    .modifier(HomeRowPreviewScrollViewport())
                    // Native Showcase posters report directly to their rail.
                    // Keep Play/Pause on that same focus path, not the skipped card wrapper.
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
                        // The next measured layout reveals an offscreen target.
                        // Re-entry must not leading-align an already-visible card.
                    }
                    // The navigation gutter is the scroll view's SAFE AREA — the
                    // same mechanism that lets a row scroll under the system tab bar
                    // on tvOS, and the reason that has never needed any of this.
                    //
                    // A safe area is the one inset the focus engine parks a focused
                    // card against, while the viewport stays full width so the card
                    // still DRAWS in the gutter on its way past and can be feathered
                    // there. Padding inside the stack scrolls away; `contentMargins`
                    // is ignored by focus scrolling (only the first card landed);
                    // insetting the viewport puts the gutter outside the scroll view
                    // entirely, so it either hard-cuts or the engine scrolls cards
                    // back in. The safe area is the only one that does all three.
                    // Section the whole rail VIEWPORT (the full-width horizontal
                    // ScrollView) — NOT the scrolled inner LazyHStack — but ONLY for
                    // the gated single-target flow (the episode rail). tvOS only enters
                    // a focus section if part of its FRAME sits in the swipe's path, and
                    // then forwards focus to the section's sole enabled focusable
                    // regardless of where that card is scrolled. On the inner LazyHStack
                    // the section only spanned the scrolled/visible cards, so pressing
                    // DOWN from a horizontally-distant season chip found no rail geometry
                    // in its corridor and either missed the target (landing on the cast
                    // avatar below) or didn't move at all when the target was scrolled to
                    // the opposite side. At the ScrollView level the section is the full,
                    // static viewport width — directly below the season bar for every
                    // chip position — so DOWN reliably reaches the gated target wherever
                    // it sits (last far-right, first far-left, or middle), with no
                    // repositioning. This mirrors the season bar's own ScrollView-level
                    // `.focusSection()` (which makes UP work the same way) and the hero
                    // action row (commit eddd937e). Ordinary rows leave this inner
                    // viewport unsectioned so vertical navigation
                    // keeps tvOS's column-aligned X-projection (the "focus jumps to the
                    // opposite side" bug, commit f812fe64). Showcase bridges empty
                    // gutters to the nearest edge card with native focus guides.
                    .focusSectionIf(gatesFocus || episodeEntry != nil)
                    .navigationEntryFocus(reservesLoadingFocus && !items.isEmpty ? .content : nil)
                    .onAppear { applyInitialFocus(using: proxy) }
                    // The opening alignment usually CAN'T run on first layout: a
                    // season page loads its episodes asynchronously, so `onAppear`
                    // fires with an empty row and the target not yet in `itemIDSet`.
                    // Retry when the items land, otherwise the row simply opens
                    // un-aligned and the target only snaps into place much later,
                    // when focus leaves and the re-entry scroll runs.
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
                        // The supplied target changed (e.g. switching seasons). Drop
                        // any remembered focus from the previous set, re-arm the gate,
                        // and bring the new target into view so it's realised and is
                        // the only focusable card on the next entry.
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
                        // Hard-align rather than going through `scrollToIfNeeded`.
                        // The caller only re-points this at discrete moments — open,
                        // season change, cross-server switch — never while browsing,
                        // so there is no snap to protect against here. The "already
                        // visible, skip it" shortcut actively breaks these cases: the
                        // lazy stack has usually "appeared" the target already, off to
                        // the right, so the row would open (or switch seasons) with the
                        // episode stranded mid-row instead of leading.
                        activity.didApplyInitialFocus = true
                        scrollToInitialPosition(target, using: proxy)
                    }
                    .onChange(of: isCovered) { _, covered in
                        guard covered else {
                            reclaimFocusAfterCovering(using: proxy)
                            return
                        }
                        // Snapshot on the way IN. Reading the live value on the
                        // way out is too late: the system's own focus moves can
                        // land on another card first and overwrite it.
                        coveredFocusID = activity.focusEngaged ? activity.lastFocusedID : nil
                        pendingEntryHandoff = false
                    }
                    // Does the ITEMS ARRAY change mid-browse? If it does, the
                    // LazyHStack rebuilds and the scroll offset resets to the
                    // start — which would explain the row teleporting to #0
                    // without any scroll call of ours.
                    .onChange(of: items.count) { old, new in
                    }
                    .onChange(of: itemIDSet) { _, _ in
                    }
                    .onChange(of: focusResetToken) { _, _ in
                        // Focus genuinely left the row for a sibling above (the season
                        // bar told us). Re-arm the entry gate so the next down-press
                        // lands on the episode you were last on (`lastFocusedID`, kept
                        // so re-entry returns there — not the came-in episode), and
                        // make sure it's realised/in view for the gate to target.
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

    /// The card, plus whatever it takes to select it on this platform.
    ///
    /// tvOS drives selection through the card's own `.focusable` + tap, which
    /// `focusableCard` installs — deliberately not a `Button`, because a Button
    /// paints the system focus platter behind it. That branch does nothing off
    /// tvOS, though: it applies a content shape and no gesture, because every
    /// other iOS surface wraps its cards in a `NavigationLink` and supplies the
    /// tap that way. This row does not — it takes an `onSelect` closure — so its
    /// cards did nothing at all when tapped.
    ///
    /// Wrapped HERE rather than fixed in `focusableCard`, which those
    /// NavigationLink surfaces also use: a tap gesture added there would sit
    /// inside the link's label and could swallow the link's own tap.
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
            // Plain, so the card keeps its own colours and chrome.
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
                // Skips the body when the card's inputs are unchanged. Without
                // it the stored `action` closure makes every card compare
                // unequal, so the whole rail re-rendered on each parent update.
                .equatable()
                .environment(\.plozzMetrics, .standard),
                for: item
            )
        }
    }

    @ViewBuilder
    private func trackedCard<Card: View>(_ content: Card, for item: MediaItem) -> some View {
        // Pin every card to its true rendered width so a `LazyHStack` can compute
        // the offset of a far-off initial-focus target (e.g. episode 132 of a long
        // season) without first realising every card in between — which is what
        // made focusing the "next up" episode lag on huge seasons.
        //
        // The pinned width must equal the card's *glass surface* width, not just
        // its artwork width, or the layout slot is narrower than what's drawn and
        // the surfaces overhang into the inter-card gap. A poster's artwork is
        // flexible, so its glass equals `posterWidth`. A landscape card's artwork
        // is fixed and sits inside a `cardInset` glass margin, so its glass
        // is `landscapeWidth + 2 * cardInset` — pin to that so `cardSpacing`
        // is a real gap and adjacent cards never overlap at rest.
        let card = content
            // Hide only the card drawing: the lazy stack and target measurement
            // must remain live while the transparent loading overlay is present.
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

    /// Where the first card's slot starts, so its visible edge lines up with the
    /// row's title.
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
        // Full-bleed artwork still needs a scrollable tail for the last card's
        // native focus lift. A parent may already have consumed the safe area.
        PlozzTheme.Metrics.screenPadding + max(trailingSafeInset, pageTrailingSafeInset)
        #elseif os(iOS)
        presentation == .poster ? cardsLeadingInset : PlozzTheme.Metrics.screenPadding
        #else
        PlozzTheme.Metrics.screenPadding
        #endif
    }

    /// The layout width reserved for one card in the rail — its full glass-surface
    /// width, so `cardSpacing` lands as a true visible gap between cards.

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
        // The same shape and caption the real cards will have, so nothing in
        // the row moves when they arrive.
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
        // Focus lift and halo deliberately overflow this viewport, just like
        // the real episode cards. The overlay must not crop them at its edge.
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
            // The real target is already laid out. Remove the loading leaf and
            // assign its replacement in one update, not after focusing a neighbor.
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

    /// Warms the decoded-image cache in the direction the row is moving.
    ///
    /// A 181-poster Watchlist is much larger than the 96 MB decoded cache. By the
    /// far right, early posters have correctly been evicted. The old prefetcher
    /// only looked toward larger indexes and remembered every card forever, so the
    /// return trip did no work until an evicted card was already visible.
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
            // Realised posters already own their preview and full display requests.
            // Do not claim them: after recycling they may need a later warm.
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
            // Queue a tiny nearest-first frame before this card's heavier full
            // decode. One preview candidate is enough; if the primary is invalid,
            // the full two-candidate ladder below still handles the fallback.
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

    /// Scrolls to and focuses `initialFocusID`, or — when only `initialScrollID`
    /// is set — scrolls to the target without moving focus onto it. Runs exactly
    /// once, after the row first lays out. The focus assignment is deferred a
    /// runloop tick so SwiftUI has installed the focusable cards before we move
    /// focus onto one.
    private func applyInitialFocus(using proxy: ScrollViewProxy) {
        guard !isCovered else { return }
        // Entrance gates restrict focus, not the unfocused episode preview.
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
            // Defer a tick so the LazyHStack has realised enough cards to compute
            // the target's offset before we scroll; focus is deliberately left
            // wherever it currently is (typically the hero Play button).
            DispatchQueue.main.async { scrollToInitialPosition(target, using: proxy) }
        }
    }

    /// The one-shot opening scroll, which must ALWAYS align the target to the
    /// leading edge — unlike `scrollToIfNeeded`, which skips the work when the
    /// target is already on screen.
    ///
    /// That skip is right for re-entry (it's what stops the row snapping while you
    /// browse) but wrong here. `visibleIDs` is fed by the LazyHStack's `onAppear`,
    /// which fires for a buffer of cards beyond the viewport, so an early episode
    /// counts as "visible" while still sitting mid-row. The opening scroll was
    /// therefore skipped and the row opened un-aligned; the episode only snapped
    /// into first position later, when focus left the row and the re-entry scroll
    /// finally ran with the target genuinely off screen. That's the "teleport".
    private func scrollToInitialPosition(_ target: String, using proxy: ScrollViewProxy) {
        proxy.scrollTo(target, anchor: .leading)
    }

    /// Responds to focus moving onto a card (`newValue` non-nil) or off the row
    /// (`nil`). When focus *enters* the row and a gate target is set, the first
    /// card tvOS picks (the geometrically-nearest one) is overridden by moving
    /// focus to the target — the episode you came in on, or the one you last
    /// looked at — so down-from-the season tabs always lands on the right episode
    /// regardless of geometry. Once engaged, normal left/right browsing is
    /// untouched; leaving the row (debounced) re-arms entry targeting on the card
    /// you were last on.
    private func handleFocusChange(to newValue: String?, using proxy: ScrollViewProxy) {
        // A fast horizontal hold constantly blips focus to `nil` between cards (the
        // focused card is recycled out of the lazy stack for a frame). Ignore it
        // entirely: re-arming here is what used to disable every card mid-scroll and
        // strand the focus indicator. The gate now re-arms only on `focusResetToken`
        // (focus actually left the row, up to the season bar).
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
            // Safety net: if focus somehow lands on a non-target card while gated
            // (e.g. a frame before `.disabled` applied), redirect to the target and
            // don't report the transient card to the hero.
            activity.focusEngaged = true
            activity.recordFocusedCard(target, gateActive: false)
            redirectFocus(to: target, using: proxy)
            return
        }
        if !activity.focusEngaged { activity.focusEngaged = true }
        scheduleFocusReport(for: newValue)
    }

    /// Restores focus to the card the row was on before its page was covered.
    ///
    /// Claimed immediately so the target is focused in the same frame the page
    /// reappears — deferring it entirely let the system's own restoration land
    /// visibly first (on the cast row, or the wrong card) before jumping. It is
    /// then re-asserted once, because that restoration can still arrive after
    /// ours and overwrite it.
    private func reclaimFocusAfterCovering(using proxy: ScrollViewProxy) {
        guard let target = coveredFocusID, itemIDSet.contains(target) else {
            coveredFocusID = nil
            onRefocusComplete?()
            return
        }
        scrollToIfNeeded(target, using: proxy)
        claimFocus(target)
        // Hold the other cards non-focusable across the system's own restoration
        // (`coveredFocusID` still set), then release them. Re-asserting after it
        // has already moved focus is what produced the visible jump.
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

    /// Coalesces hero updates: each focus change schedules a deferred report and
    /// cancels the previous one, so blasting RIGHT through a long season rebuilds
    /// the hero once — when focus settles — instead of once per card passed.
    private func scheduleFocusReport(for id: String) {
        let item = itemByID[id]
        activity.pendingReport?.cancel()
        let work = DispatchWorkItem {
            // Only report the card focus actually settled on, skipping every card
            // blown past during a rapid hold.
            guard (observesPosterFocus ? activity.focusedPosterID : activity.focus?.wrappedValue) == id else { return }
            prefetchHeroPreview(for: item)
            onFocusChange?(item)
        }
        activity.pendingReport = work
        // On A10X, a repeat can arrive after 80 ms. Coalesce the hero work,
        // not the native focus change or selection of the current card.
        let delay = Self.focusReportMilliseconds(legacyShowcase: isLegacyShowcase)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay), execute: work)
    }

    /// Warms the focused card's DETAIL BACKDROP at preview size, so opening it
    /// paints a real image on the first frame instead of a scrim.
    ///
    /// The forward-window prefetch above warms each card's own artwork — a poster,
    /// at poster size. A detail page's hero wants a different image entirely, so
    /// none of that helps it and every open started cold.
    ///
    /// Three things keep this from becoming the kind of unbounded work that
    /// overheats the device: it runs only for the card focus SETTLES on (the same
    /// coalescing the hero report uses, so holding RIGHT through a row warms
    /// one image rather than fifty), only at `.heroPreview` — 768px, a fraction of
    /// the 2000px the page eventually shows — and only once per card. The cache
    /// itself also skips anything already resident or in flight, and decodes off
    /// the main thread.
    ///
    /// Deliberately no TMDb fallback here: that is a network round trip to decide
    /// what to fetch, which is far too much to spend on a card the viewer may
    /// simply be scrolling past. A title with no local backdrop keeps the
    /// progressive load it already had.
    ///
    /// Only the FIRST reference is warmed, while the hero picks the first that is
    /// also ≤ 3:1 once loaded. A server backdrop is 16:9, so these agree in
    /// practice; when they don't, the hero simply loads as it did before — a miss
    /// costs nothing, where warming every candidate would cost on every card.
    private func prefetchHeroPreview(for item: MediaItem?) {
        #if canImport(UIKit)
        guard artworkPolicy == .standard,
              let item,
              !activity.prefetchedHeroIDs.contains(item.stablePresentationID) else {
            return
        }
        #if os(tvOS)
        // Movie/show cards warm the policy-selected backdrop themselves. Do not
        // compete with that request by also warming a different library image.
        if item.kind == .movie || item.kind == .series { return }
        #endif
        let references = presentationArtworkPolicy.forArea(.details)
            .references(for: item, placement: .detailBackdrop)
        guard let reference = references.first else { return }
        activity.prefetchedHeroIDs.insert(item.stablePresentationID)
        ArtworkImageCache.shared.prefetch(reference, variant: .heroPreview)
        #endif
    }

    /// Scrolls the target card into view (realising it in the lazy stack if needed)
    /// then moves focus onto it a runloop tick later, once it exists.
    private func redirectFocus(to target: String, using proxy: ScrollViewProxy) {
        scrollToIfNeeded(target, using: proxy, animated: true)
        DispatchQueue.main.async { activity.requestFocus(target) }
    }

    /// Avoids unnecessary `scrollTo` calls when the target is already realised and
    /// visible in the row, eliminating jumpy re-entry and extra layout churn.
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
            // The button gets focus before its shelf records the direction.
            // Commands need the ID now; consume the heading after both callbacks.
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
    // Only gated episode rows render these values. Ordinary Home rows report
    // focus without rebuilding every card and its context menu.
    var focusEngaged = false
    /// Unobserved live memory of the focused card. Mutating this during normal
    /// horizontal browsing never invalidates `MediaRowView.body`.
    @ObservationIgnored var lastFocusedID: String?
    /// Observed entry-gate target, synced from `lastFocusedID` only when the
    /// focus-entry gate is active (re-armed / not engaged).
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
        // Series-artwork mode paints show art on every card regardless of watch
        // state, so warm that rather than a thumbnail the card will never draw.
        // Movies and series keep their own art — they already *are* the show.
        if showsSeriesArtwork {
            guard item.kind == .episode else {
                return item.artworkCandidates(for: style, artworkPolicy: artworkPolicy, policy: policy)
            }
            return seriesArtworkCandidates(for: item, style: style)
        }
        if item.kind == .episode,
           spoilerSettings.shouldHideThumbnail(for: item),
           spoilerSettings.mode == .placeholder || style == .poster {
            // Mirrors `PosterCardView`'s two spoiler-safe paths: `.placeholder`
            // mode on any shape, and every poster-shaped episode card regardless
            // of mode (see `showsSpoilerSafePoster` — those draw series art sharp
            // rather than blurring it). Series-level art only, ordered for the
            // card's shape. Kept in step with that ladder so the image warmed here
            // is the one the card actually paints — warming only
            // `fallbackArtworkURL` meant Plex and direct-share cards prefetched
            // nothing at all, since neither ever set it.
            //
            // The `.episode` test is redundant today (`shouldHideThumbnail` only
            // ever answers true for an episode) and is here anyway, because the
            // view's `showsSpoilerSafePoster` checks it independently. Without it
            // the two sides are only correct by coupling: widen the spoiler rule
            // to another kind — as `shouldHideRatings` was widened to series and
            // seasons — and this would warm series art for a movie whose own
            // poster the card is still drawing.
            return seriesArtworkCandidates(for: item, style: style)
        }
        return item.artworkCandidates(for: style, artworkPolicy: artworkPolicy, policy: policy)
    }

    /// Spoiler-safe show art for an episode, ordered for the card's shape: a wide
    /// card wants the show's backdrop, a poster card its vertical poster, each
    /// keeping the other as a last resort.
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
    // Listening makes SwiftUI fold the preference across the entire rail,
    // even on Home shelves that have no episode-entry measurements.
    @ViewBuilder
    func observeEpisodeEntryLayout(_ enabled: Bool, action: @escaping (MediaRowEntryLayout) -> Void) -> some View {
        if enabled {
            onPreferenceChange(MediaRowEntryLayoutKey.self, perform: action)
        } else {
            self
        }
    }

    /// Applies `.focusSection()` only when `enabled`. Used so the gated episode
    /// rail keeps its single-section entry behavior while ordinary rows stay plain
    /// focusable scrollers whose vertical navigation is column-aligned by tvOS's
    /// geometric X-projection (no per-section last-focus memory).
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
