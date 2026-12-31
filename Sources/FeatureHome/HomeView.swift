#if canImport(SwiftUI)
import Observation
import SwiftUI
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import HeroUI
import MetadataKit

/// Profile-scoped Hero state owned above the transient Home tab subtree. tvOS may
/// recreate a tab's view when switching away and back; retaining the last curated
/// items here prevents loaded content from regressing to a non-focusable skeleton.
@MainActor
@Observable
public final class HomeHeroRuntimeState {
    var items: [MediaItem] = []
    var completedKey: HeroRecomputeKey? {
        didSet {
            if completedKey?.lineup != completedLineup { completedLineup = completedKey?.lineup }
        }
    }
    /// A refresh completing is not a change to the already displayed lineup.
    private(set) var completedLineup: HeroRecomputeKey.Lineup?
    /// Last launch's curated hero, hydrated once from the profile-scoped Home
    /// cache so the carousel paints in the first frame instead of a skeleton —
    /// before Seerr, the random draw, artwork validation and metadata enrichment
    /// have done anything. Holds no Continue Watching slides; see
    /// ``HeroCurationResult/durableItems``. Cleared once a real curation lands.
    var cachedItems: [MediaItem] = []
    var cachedKey: HeroConfigurationKey?
    var cachedDisabledLibraryKeys: Set<String> = []
    var hasHydratedCache = false
    var externalRefreshRevision = 0
    var identityIndexRevision = 0
    var requestStatusContext: String?
    /// The Random source's retained draw, so a background recomputation reuses the
    /// titles already on screen instead of re-shuffling every library on every
    /// connected server. See ``HeroRandomRollStore``.
    @ObservationIgnored let randomRolls = HeroRandomRollStore()
    @ObservationIgnored var freshnessRefresh = HeroFreshnessRefreshDriver()
    /// Which profile/server scope the hero is currently built for. Part of the
    /// random draw's key, so a scope change can't be raced by the curation it
    /// triggers — the old draw simply stops matching.
    @ObservationIgnored private(set) var scopeRevision = 0
    /// The slides on screen: the fronted one, plus whatever a committed swipe is
    /// landing on. Written by `HomeHeroView` as it pages, and read only when
    /// folding a fresh curation in, so a slide the viewer is looking at is never
    /// the one evicted, retired, or swapped for a different record.
    /// Deliberately unobserved: it changes on every page and nothing renders from
    /// it, so observing it would invalidate Home for no reason.
    @ObservationIgnored var pinnedItemIDs: Set<String> = []
    /// Only the rendered, unreceded hero can receive its own trailer on return.
    /// Kept while detail covers Home; cleared when that hero leaves the tree.
    @ObservationIgnored public internal(set) var trailerReturnItemID: String?
    /// How many consecutive curations have failed to offer each retained title, so
    /// a deleted or un-watchlisted one eventually leaves rather than haunting the
    /// carousel. See ``HeroLiveMerge``. Unobserved: only the fold reads it.
    @ObservationIgnored var retainedMisses: [String: Int] = [:]
    @ObservationIgnored var candidatePool: HeroFreshnessCandidatePool = .empty
    @ObservationIgnored var sourceEligibility: HeroSourceEligibility = .unrestricted
    @ObservationIgnored let supportingSourceIndex = HeroSupportingSourceIndex()
    /// Live, in-session watched/unwatched intents replayed onto the hero until the
    /// durable snapshot catches up. Kept bounded via ``registerWatchMutation(_:)``.
    var watchMutations: [MediaItemMutation] = []
    var durableWatchMutations: [MediaItemMutation] = []
    var hasHydratedDurableMutations = false

    /// Safety cap on retained session overlays, beyond the per-target coalescing in
    /// ``registerWatchMutation(_:)`` — a pathological session still can't grow the
    /// list without bound. Realistic sessions stay far below this.
    static let maxSessionWatchMutations = 128

    public init() {}

    func hydrateLaunchHero(
        from model: HomeViewModel, settings: HeroSettings?, disabledKeys: Set<String>, language: String
    ) {
        guard !hasHydratedCache, completedKey == nil, items.isEmpty else { return }
        if let settings, let cached = model.cachedHeroItems(for: settings, language: language) {
            cachedKey = HeroConfigurationKey(settings: settings, language: language)
            cachedDisabledLibraryKeys = disabledKeys
            cachedItems = cached
            hasHydratedCache = true
        } else {
            hasHydratedCache = !model.needsLaunchPreparation
        }
    }

    func synchronizeRequestContext(_ context: String) {
        guard requestStatusContext != context else { return }
        items = HeroDiscoveryStatus.clearingRequestStatus(in: items)
        cachedItems = HeroDiscoveryStatus.clearingRequestStatus(in: cachedItems)
        requestStatusContext = context
    }

    func resetForLibraryVisibility(
        disabledKeys: Set<String>, cached: [MediaItem], settings: HeroSettings?, requestContext: String,
        language: String = "en"
    ) {
        let previous = items
        let sameRequestContext = requestStatusContext == requestContext
        resetForSourceScopeChange()
        hasHydratedCache = !cached.isEmpty
        cachedDisabledLibraryKeys = disabledKeys
        cachedItems = HeroDiscoveryStatus.retainingRequestStatus(
            in: cached, from: previous, sameRequestContext: sameRequestContext
        )
        cachedKey = HeroConfigurationKey(settings: settings, language: language)
        requestStatusContext = requestContext
    }

    public func resetForSourceScopeChange() {
        items = []
        completedKey = nil
        cachedItems = []
        cachedKey = nil
        cachedDisabledLibraryKeys = []
        hasHydratedCache = false
        freshnessRefresh = HeroFreshnessRefreshDriver()
        pinnedItemIDs = []
        trailerReturnItemID = nil
        retainedMisses = [:]
        candidatePool = .empty
        sourceEligibility = .unrestricted
        supportingSourceIndex.reset()
        externalRefreshRevision &+= 1
        identityIndexRevision = 0
        requestStatusContext = nil
        scopeRevision &+= 1
    }

    /// Records a live watched/unwatched intent for hero replay, collapsing any
    /// prior intent covering the same target set. This bounds the overlay by the
    /// number of *distinct* titles toggled this session rather than every toggle,
    /// so a long session can't inflate every reconcile fold. Last-write-wins per
    /// target, which is exactly what folding the full history would resolve to.
    func registerWatchMutation(_ mutation: MediaItemMutation) {
        let key = Self.targetKey(for: mutation)
        watchMutations.removeAll { Self.targetKey(for: $0) == key }
        watchMutations.append(mutation)
        if watchMutations.count > Self.maxSessionWatchMutations {
            watchMutations.removeFirst(watchMutations.count - Self.maxSessionWatchMutations)
        }
    }

    private static func targetKey(for mutation: MediaItemMutation) -> String {
        let scoped = mutation.scopedItemIDs.sorted().joined(separator: ",")
        let bare = mutation.itemIDs.sorted().joined(separator: ",")
        return "\(scoped)|\(bare)"
    }
}

@MainActor
@Observable
final class HomeHeroRecedeModel {
    static let animationDuration: TimeInterval = 0.9
    var isReceded = false
}

public enum HomeBrowseDestination: Hashable {
    case row(HomeRowBrowseModel)
    case watchlist
    case upcoming

    @MainActor
    public func push(onto path: Binding<NavigationPath>, chrome: NavigationChromeModel? = nil) {
        chrome?.setStackDepth(path.wrappedValue.count + 1)
        path.wrappedValue.append(self)
    }
}

public struct HomeDetailSelection: Hashable {
    public let item: MediaItem
    public let initialEpisode: MediaItem?

    init(item: MediaItem) {
        self.item = item
        initialEpisode = nil
    }

    init(carouselItem: MediaItem) {
        if carouselItem.kind == .episode, let seriesID = carouselItem.seriesID {
            item = SeriesEpisodeEntry.seriesSeed(
                from: carouselItem, seriesID: seriesID, sourceAccountID: carouselItem.sourceAccountID
            )
            initialEpisode = carouselItem
        } else {
            item = carouselItem.watchlistSubject
            initialEpisode = nil
        }
    }

    @MainActor
    public func open(in path: Binding<NavigationPath>, browse: (MediaItem) -> Void) {
        if initialEpisode != nil {
            withCinematicDetailNavigation(for: item) { path.wrappedValue.append(self) }
        } else {
            browse(item)
        }
    }
}

/// The Home screen: an optional cinematic **hero** carousel followed by
/// Continue Watching, Latest, and library shortcuts.
public struct HomeView: View {
    @Environment(\.homeLiveTVSnapshot) private var liveTV
    @Environment(LibraryPresentationSettingsModel.self) private var libraryPresentation: LibraryPresentationSettingsModel?
    private let viewModel: HomeViewModel
    private var visibility: HomeLibraryVisibilityModel
    private let spoilerSettings: SpoilerSettings
    private let openDetail: (HomeDetailSelection) -> Void
    private struct RowActions {
        let select: (HomeDetailSelection) -> Void
        let play: (MediaItem) -> Void
        let library: (MediaLibrary) -> Void
        let browse: (HomeBrowseDestination) -> Void
    }

    // The shell can replace its navigation closures without changing any cards.
    // Retained shelf hosts must still dispatch to the current navigation stack.
    @MainActor private final class RowRouter {
        var actions: RowActions
        init(_ actions: RowActions) { self.actions = actions }
    }

    private let rowActions: RowActions
    @State private var rowRouter: RowRouter
    private func onSelectItem(_ item: MediaItem) { rowRouter.actions.select(HomeDetailSelection(item: item)) }
    private func onPlayItem(_ item: MediaItem) { rowRouter.actions.play(item) }
    private func onSelectLibrary(_ library: MediaLibrary) { rowRouter.actions.library(library) }
    private func onBrowse(_ destination: HomeBrowseDestination) { rowRouter.actions.browse(destination) }
    /// Servers added to the device, and how many this profile has switched on.
    /// Both are needed to tell "no servers yet" from "all of them turned off".
    private let configuredServerCount: Int
    private let enabledServerCount: Int

    /// Per-profile hero configuration. `nil` (or an inactive config) leaves Home
    /// rendering its classic rows unchanged.
    private var heroSettings: HeroSettingsModel?

    /// The carousel's settings, or `nil` when Home isn't showing the carousel.
    /// That includes a hero that follows focus: its titles are the rows, so none
    /// of the carousel's curation, caching or refresh has anything to do.
    private var carouselSettings: HeroSettings? {
        guard let settings = heroSettings?.effectiveSettings else { return nil }
        #if os(tvOS)
        if settings.style == .followsFocus { return nil }
        #endif
        return settings
    }

    /// What the curator runs on. The carousel's settings, or — for the Showcase
    /// layout's Discover row — the same settings narrowed to the Featured source,
    /// so the row holds exactly the discovery picks the Fullscreen Hero would. `nil`
    /// when nothing on screen needs curating.
    private var curationSettings: HeroSettings? {
        Self.curationSettings(for: heroSettings?.effectiveSettings)
    }

    static func curationSettings(for settings: HeroSettings?) -> HeroSettings? {
        #if os(tvOS)
        if let settings, settings.style == .followsFocus {
            guard settings.showsDiscoverRow else { return nil }
            var discover = settings
            discover.isEnabled = true
            discover.sources = [.featured]
            return discover
        }
        #endif
        return settings
    }
    private var heroBackground: HeroBackgroundSettingsModel
    private let heroTrailerController: HeroTrailerController
    /// Lets Home give the media shares a chance to notice new files while the
    /// viewer sits on it. `nil` disables polling (previews, hosts with no shares).
    private let onPollShares: () -> Void
    @State private var featuredTrailers = FeaturedTrailerCoordinator()
    private let heroTrailerResolver: HeroTrailerResolving
    private let heroIsFrontmost: Bool
    private let heroCurator: HeroCurator
    private let heroFeaturedProvider: FeaturedContentProviding
    private let heroDiscoveryProvider: HeroDiscoveryContentProviding?
    private let heroIdentityRevision: @Sendable () -> Int
    private let heroRequestIdentity: @MainActor (MediaItem) -> Bool
    /// Lightweight Seerr-only status polling. Kept separate from the curated
    /// provider so the 30-second CTA refresh never repeats live watch-state lookups.
    private let heroFeaturedStatusProvider: HeroFeaturedStatusProviding
    private let heroRandomProvider: RandomLibraryContentProviding
    private let heroArtworkProvider: HeroArtworkProviding
    /// Confirms a hero candidate's art actually loads before it becomes a slide, so
    /// a title with only a broken/missing backdrop is dropped rather than shown over
    /// the bare app background. Defaults to a real image-load check; tests/previews
    /// can inject a deterministic one.
    private let heroArtworkValidator: HeroArtworkValidating
    /// Re-checks an already-curated set's watch-state without re-fetching or
    /// re-validating it — used by the external-refresh fast path so a warmed identity
    /// index / cross-device watch doesn't trigger a full (multi-second) re-curate.
    /// Defaults to a passthrough (tests + the no-op case); the app injects a bounded
    /// provider watch-state re-enrichment.
    private let heroWatchStateRefresher: @Sendable ([MediaItem]) async -> [MediaItem]
    /// Fills sparse hero list records from their provider's full item endpoint
    /// (notably Plex series certifications) without changing identity/order.
    private let heroMetadataEnricher: @Sendable ([MediaItem]) async -> [MediaItem]
    /// Whether the on-device Home performance HUD is shown (Settings ▸ Diagnostics).
    /// A power-user/debug aid for validating smoothness on older hardware; off by
    /// default and fully inert when off.
    private let homePerfOverlayEnabled: Bool
    /// Live frame/hitch/thermal sampler backing the HUD. Runs only while the
    /// overlay is enabled (started/stopped from the body lifecycle).
    @State private var perfSampler = HomePerfSampler()
    /// Whether Seerr is currently connected — threaded to the hero so a not-owned
    /// featured title only offers a Request CTA when a server is reachable.
    private let heroSeerConnected: Bool
    /// One-tap request for a not-owned featured title (Seerr), threaded to the
    /// hero's Request button. Returns the new availability for an optimistic flip.
    private let onRequestItem: ((MediaItem) async -> MediaAvailabilityStatus?)?
    /// Loads Seerr season-request availability for a featured series, so the home
    /// hero's Request can present a season picker. `nil` disables the picker
    /// (series then request as a whole, like movies).
    private let onRequestAvailability: ((MediaItem) async -> MediaRequestAvailability?)?
    /// Requests the chosen seasons of a featured series from the home hero picker.
    private let onRequestSeasonsItem: ((MediaItem, [Int]) async -> MediaAvailabilityStatus?)?
    /// The app-wide navigation style, so the carousel's left-edge behaviour
    /// (escape to sidebar vs. wrap) matches the surrounding chrome.
    private let navigationStyle: NavigationStyle

    /// Retained above the tab so switching away and back never throws away a
    /// completed curation or its durable/session-local watch overlays.
    private let heroRuntime: HomeHeroRuntimeState

    /// Whether the hero is receded (focus moved down onto the Continue Watching
    /// row). Driven by the page scroll crossing `recedeScrollThreshold` (see
    /// `.onScrollGeometryChange`). When set, the hero's backdrop artwork glides UP
    /// and the content column (logo/buttons/dots) plus the rows below lift toward
    /// the top — the Apple TV recede. Every lift is expressed as a cheap `.offset`
    /// while the rows below remain vertically lazy.
    @State private var heroRecedeModel = HomeHeroRecedeModel()
    /// Invalidates only the cheap Watchlist card projection when a press is accepted.
    @State private var watchlistIntentRevision = 0

    /// How long the content/row recede lifts take. Slow and cinematic — the
    /// buttons and paging dots ease up rather than snapping. Because the lifts are
    /// `.offset` transforms (not layout), a long duration costs nothing extra. The
    /// backdrop artwork uses its OWN, even slower curve (see HomeHeroBackdrop) so
    /// it lags behind and settles last — the Apple TV parallax feel.
    private static let recedeAnimationDuration = HomeHeroRecedeModel.animationDuration

    /// Page-scroll distance (points) past which the hero is considered "receded".
    /// The focus engine scrolls the page ~480pt in a single frame the instant
    /// focus lands on Continue Watching, so any threshold comfortably below that
    /// (and above the few-pixel jitter at rest) flips the recede exactly on a
    /// genuine downward move and clears it when focus scrolls back to the top.
    private static let recedeScrollThreshold: CGFloat = 120

    /// Focus scope spanning the hero + rows; lets the hero's Play button be the
    /// preferred initial focus (see `.focusScope`/`prefersDefaultFocus`).
    @Namespace private var heroFocusScope

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    /// How far the navigation rail insets page content, so the libraries row can
    /// carry the same gutter as every media row.
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    @Environment(\.mediaItemActionHandler) private var mediaItemActionHandler
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.locale) private var locale
    @Environment(\.seasonRequestContextID) private var seasonRequestContextID
    @Environment(NavigationStyleSettingsModel.self) private var navigation: NavigationStyleSettingsModel?

    public init(
        viewModel: HomeViewModel,
        visibility: HomeLibraryVisibilityModel,
        metadataLanguage: String = "en",
        spoilerSettings: SpoilerSettings = .default,
        heroSettings: HeroSettingsModel? = nil,
        heroBackground: HeroBackgroundSettingsModel,
        heroTrailerController: HeroTrailerController,
        onPollShares: @escaping () -> Void = {},
        heroIsFrontmost: Bool,
        heroRuntime: HomeHeroRuntimeState,
        heroCurator: HeroCurator = HeroCurator(),
        heroFeaturedProvider: @escaping FeaturedContentProviding = HeroFeaturedProvider.none,
        heroDiscoveryProvider: HeroDiscoveryContentProviding? = nil,
        heroIdentityRevision: @escaping @Sendable () -> Int = { 0 },
        heroRequestIdentity: @escaping @MainActor (MediaItem) -> Bool = { _ in true },
        heroFeaturedStatusProvider: HeroFeaturedStatusProviding? = nil,
        heroRandomProvider: @escaping RandomLibraryContentProviding = HeroRandomProvider.none,
        heroArtworkProvider: @escaping HeroArtworkProviding = { item in
            switch item.kind {
            case .mixedLibrary, .folder, .collection, .unknown:
                return nil
            default:
                return await ArtworkRouter.shared.artworkURL(.hero, for: item)
            }
        },
        heroArtworkValidator: HeroArtworkValidating? = nil,
        heroWatchStateRefresher: @escaping @Sendable ([MediaItem]) async -> [MediaItem] = { $0 },
        heroMetadataEnricher: @escaping @Sendable ([MediaItem]) async -> [MediaItem] = { $0 },
        heroTrailerResolver: @escaping HeroTrailerResolving = { _ in nil },
        homePerfOverlayEnabled: Bool = false,
        seerConnected: Bool = false,
        onRequestItem: ((MediaItem) async -> MediaAvailabilityStatus?)? = nil,
        onRequestAvailability: ((MediaItem) async -> MediaRequestAvailability?)? = nil,
        onRequestSeasonsItem: ((MediaItem, [Int]) async -> MediaAvailabilityStatus?)? = nil,
        navigationStyle: NavigationStyle = .default,
        onSelectItem: @escaping (HomeDetailSelection) -> Void,
        onPlayItem: @escaping (MediaItem) -> Void,
        onSelectLibrary: @escaping (MediaLibrary) -> Void,
        onBrowse: @escaping (HomeBrowseDestination) -> Void,
        configuredServerCount: Int = 1,
        enabledServerCount: Int = 1
    ) {
        self.viewModel = viewModel
        self.visibility = visibility
        self.spoilerSettings = spoilerSettings
        self.heroSettings = heroSettings
        self.heroBackground = heroBackground
        self.heroTrailerController = heroTrailerController
        self.onPollShares = onPollShares
        self.heroTrailerResolver = heroTrailerResolver
        self.heroIsFrontmost = heroIsFrontmost
        self.heroRuntime = heroRuntime
        self.heroCurator = heroCurator
        self.heroFeaturedProvider = heroFeaturedProvider
        self.heroDiscoveryProvider = heroDiscoveryProvider
        self.heroIdentityRevision = heroIdentityRevision
        self.heroRequestIdentity = heroRequestIdentity
        self.heroFeaturedStatusProvider = heroFeaturedStatusProvider ?? { items in
            await heroFeaturedProvider(items.count)
        }
        self.heroRandomProvider = heroRandomProvider
        self.heroArtworkProvider = heroArtworkProvider
        // Confirm art actually loads (real image fetch/decode, cache-first) unless a
        // test/preview injects a deterministic validator. Set here rather than as a
        // default argument because the public init can't reference the internal
        // `HeroBackdropArtworkPolicy` from a default-argument value.
        self.heroArtworkValidator = heroArtworkValidator ?? { urls in
            await HeroBackdropArtworkPolicy.warmFirstUsablePreview(
                for: urls.map(ArtworkReference.remote)
            )
        }
        self.heroWatchStateRefresher = heroWatchStateRefresher
        self.heroMetadataEnricher = heroMetadataEnricher
        self.homePerfOverlayEnabled = homePerfOverlayEnabled
        self.heroSeerConnected = seerConnected
        self.onRequestItem = onRequestItem
        self.onRequestAvailability = onRequestAvailability
        self.onRequestSeasonsItem = onRequestSeasonsItem
        self.navigationStyle = navigationStyle
        self.openDetail = onSelectItem
        let actions = RowActions(select: onSelectItem, play: onPlayItem, library: onSelectLibrary, browse: onBrowse)
        self.rowActions = actions
        _rowRouter = State(initialValue: RowRouter(actions))
        self.configuredServerCount = configuredServerCount
        self.enabledServerCount = enabledServerCount
        heroRuntime.hydrateLaunchHero(
            from: viewModel, settings: Self.curationSettings(for: heroSettings?.effectiveSettings),
            disabledKeys: visibility.visibility.disabledKeys, language: metadataLanguage
        )
    }

    public var body: some View {
        let _ = rowRouter.actions = rowActions
        GeometryReader { geometry in
            screen
                #if os(tvOS)
                .environment(\.plozzMetrics, homeRailMetrics(viewportHeight: geometry.size.height))
                #endif
                .environment(\.mediaRowHeaderTrailingInset,
                             navigationStyle == .rail ? geometry.safeAreaInsets.trailing : 0)
                .id(ObjectIdentifier(viewModel))
        }
    }

    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    #if os(tvOS)
    @Environment(\.plozzCardFocusStyle) private var railFocusStyle
    @Environment(\.plozzCardStyle) private var railCardStyle
    @Environment(\.plozzCardCaptionSettings) private var railCaptions
    @Environment(\.plozzHeroBaseTextScale) private var heroBaseTextScale

    private func homeRailMetrics(viewportHeight: CGFloat) -> PlozzMetrics {
        let height: CGFloat
        let featuredHeight: CGFloat?
        if let focusHeroSettings {
            // The scrolling shelf and the stationary details must fit at the same time.
            let local = focusHeroSettings.showcaseTextSize.scale
            let scale = PlozzTypography.scale(local: local, app: heroBaseTextScale)
            let metadataScale = PlozzTypography.heroMetadataScale(local: local, app: heroBaseTextScale)
            height = FocusHeroLayout.rowsBottom(rowSpacing: FocusHeroLayout.rowSpacing) - FocusHeroLayout.lowestSlotTop
                + FocusHeroLayout.rowTitleTightening + FocusHeroLayout.rowBottomTightening - FocusHeroLayout.activeTitleLift
                - FocusHeroLayout.additionalMetadataHeight(scale: scale, metadataScale: metadataScale)
            featuredHeight = nil
        } else {
            let lift = carouselSettings?.isActive == true ? Self.recedeRowLift : 0
            let nextRow = metrics.rowSpacing + FocusHeroLayout.nextRowPeek
            height = viewportHeight - lift - nextRow
            // Classic scrolls past the navigation chrome. Keep the same Featured
            // budget without a hero, when the first row starts below navigation.
            featuredHeight = HomeHeroLayout.screenHeight - Self.recedeRowLift - nextRow
        }
        return metrics.fittingRailHeight(height, focusStyle: railFocusStyle, featuredHeight: featuredHeight)
            .matchingHomePosters(
                cardStyle: railCardStyle,
                showsCaption: railCaptions.showsLabels(in: .home, isShowcase: focusHeroSettings != nil)
            )
    }
    #endif

    private var screen: some View {
        let _ = PlozzBodyRate.tick("HomeView")
        return ContentStateView(
            state: HomePresentationRow.displayState(
                viewModel.state, liveTV: liveTV, visibility: visibility.visibility,
                upcoming: viewModel.upcoming.homeReleases()
            ),
            emptyMessage: "Your libraries are empty. Add media on your media server to see it here.",
            onRetry: { Task { await viewModel.load() } },
            loadingContent: {
                if focusHeroSettings != nil {
                    focusHeroSkeleton(
                        continueWatchingCount: viewModel.skeletonLayout
                            .first { $0.kind == .continueWatching }?.count ?? 0
                    )
                } else {
                    HomeSkeletonView(
                        layout: viewModel.skeletonLayout, visibility: visibility.visibility, heroActive: carouselSettings?.isActive ?? false,
                        continueWatchingShowsSeriesArtwork: visibility.continueWatchingUsesSeriesArtwork,
                        continueWatchingLayout: visibility.continueWatchingLayout
                    )
                }
            }
        ) { content in
            let content = viewModel.presentedContent(content)
            // The screen is a data-driven list of rows. Both this loaded view and
            // the skeleton render from the same ordered `HomeRow`/`HomeRowKind`
            // structure. Discovery follows live library visibility; global
            // viewing history remains account-wide.
            let rows = HomeRow.rows(
                for: content,
                libraryOrder: navigation?.libraryOrderingKeys ?? [],
                isLibraryVisible: { visibility.isVisible($0) },
                isLibraryTileVisible: visibility.isVisibleOnHome,
                isGlobalRowEnabled: { visibility.visibility.isGlobalRowEnabled($0) },
                includesEmptyWatchlist:
                    viewModel.watchlistLoadingPlaceholderCount > 0,
                loadingRows: viewModel.loadingRows,
                failures: viewModel.rowFailures,
                skeletonLayout: viewModel.skeletonLayout
            )
            let presentationRows = viewModel.presentationRows(
                rows: rows, content: content, visibility: visibility.visibility, liveTV: liveTV,
                presentation: libraryPresentation?.settings ?? .default,
                showsEmptySectionMessages: focusHeroSettings == nil
            )
            let heroContent = HomeHeroLaunchPolicy.content(
                content,
                awaitingLiveContinueWatching: !viewModel.hasLiveContinueWatching,
                loadingRows: viewModel.loadingRows
            )
            // The descriptor the next launch's skeleton renders from: each row's
            // kind, order *and* how many cards it actually showed, so the skeleton
            // matches a full row and a sparse one alike.
            let layout = rows.map { HomeRowLayout(kind: $0.kind, count: $0.cardCount) }
            let randomLibraries = HeroRandomLibrarySelection.resolve(
                content.libraries,
                settings: curationSettings,
                isVisible: { visibility.isVisible($0) }
            )
            let awaitingHeroFeeds = viewModel.isShowingCachedSnapshot
                ? !viewModel.loadingRows.isEmpty
                : curationSettings.map {
                    HomeHeroLaunchPolicy.isAwaitingSources(
                        settings: $0, loadingRows: viewModel.loadingRows, isShowingTrackerPreview: viewModel.isShowingTrackerPreview
                    )
                } ?? false
            let displayKey = HeroRecomputeKey(
                content: heroContent,
                settings: curationSettings,
                randomLibraries: randomLibraries,
                externalRefreshRevision: heroRuntime.externalRefreshRevision,
                identityIndexRevision: heroRuntime.identityIndexRevision,
                requestContextID: seasonRequestContextID,
                watchlistMembershipRevision: watchlistIntentRevision,
                disabledLibraryKeys: visibility.visibility.disabledKeys,
                discoveryUsesWatchlist: heroDiscoveryProvider != nil,
                awaitingLiveHome: awaitingHeroFeeds,
                pendingHeroFeeds: viewModel.pendingHeroFeeds,
                language: locale.identifier
            )
            let resolveHero = {
                HomeHeroDisplayResolver.resolve(
                    runtime: heroRuntime,
                    key: displayKey,
                    settings: curationSettings,
                    continueWatching: heroContent.continueWatching,
                    watchlist: heroContent.watchlist,
                    recentlyAdded: heroContent.latest,
                    curator: heroCurator,
                    sourceEligibility: heroSourceEligibility(
                        content: heroContent, randomLibraries: randomLibraries,
                        candidates: heroRuntime.items + heroRuntime.cachedItems,
                        supportingCandidates: heroRuntime.candidatePool
                    )
                )
            }
            let isComplete = {
                heroRuntime.completedKey == displayKey.withFreshness(heroRuntime.freshnessRefresh.revision)
            }
            // Only Discover uses the slides as shelf data. The featured stage
            // observes them itself, without invalidating the loaded page.
            let separateStage = focusHeroSettings?.style == .heroShowcase
            let displayHeroItems = separateStage ? [] : resolveHero()
            let emptyAndComplete = !separateStage && displayHeroItems.isEmpty && isComplete()
            let heroSlotState = HomeHeroSlotState.resolve(
                isConfigured: carouselSettings?.isActive ?? false,
                hasItems: !displayHeroItems.isEmpty,
                recomputeComplete: !displayKey.awaitingLiveHome && emptyAndComplete
            )
            let heroActive = heroSlotState == .content
            let heroLayoutActive = heroSlotState != .hidden
            let ignoredScrollEdges: Edge.Set = (
                heroLayoutActive ? Edge.Set.top : []
            ).union(
                // Gate on STYLE, not the live inset. The rail publishes inset 0
                // while hidden for a detail push, but Home stays rendered beneath
                // that transition and must not change horizontal geometry.
                navigationStyle == .rail ? Edge.Set.trailing : []
            )
            // Account-scoped ids of every watchlisted title, so the hero can show
            // the *series'* watchlist state on an episode/season slide.
            let watchlistedKeys = Set(content.watchlist.map {
                HomeHeroView.watchlistKey(accountID: $0.sourceAccountID, itemID: $0.id)
            })
            // The recede is driven by the page scroll (see
            // `.onScrollGeometryChange`). Going DOWN, the focus engine scrolls the
            // page to reveal Continue Watching and the recede arms itself. Going
            // back UP, though, the hero's action row is still on-screen at that
            // scroll offset, so the focus engine has no reason to scroll back — the
            // page would stay stuck mid-recede. So on focus RETURNING to the hero
            // we programmatically scroll `heroTopID` back to the top (see
            // `onFocusGained`); nothing competes on the way up, so it sticks.
            Group {
                if let focusHeroSettings {
                    focusHeroHome(
                        rows: presentationRows, content: content, settings: focusHeroSettings,
                        discoverItems: displayHeroItems,
                        featuredItems: resolveHero,
                        featuredComplete: { !displayKey.awaitingLiveHome && isComplete() },
                        discoverState: HomeHeroSlotState.resolve(
                            isConfigured: focusHeroSettings.style == .followsFocus && focusHeroSettings.showsDiscoverRow,
                            hasItems: !displayHeroItems.isEmpty,
                            recomputeComplete: emptyAndComplete
                        )
                    )
                } else {
                    ScrollViewReader { heroScrollProxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                // Kill the Siri Remote **touch-surface pan** so a light touch
                                // (or a resting thumb) can't free-scroll the page out from
                                // under a pinned hero — the "view drifts down even though
                                // focus never moved" bug. tvOS has no `DragGesture` to absorb,
                                // and `.scrollDisabled` would also disable the focus-driven
                                // auto-scroll that reveals lower rows. Instead we reach the
                                // enclosing `UIScrollView` and disable its pan gesture
                                // recognizers: touch-swipe scrolling is driven by the pan,
                                // while focus auto-scroll and `ScrollViewReader.scrollTo` use
                                // `setContentOffset` directly, so navigation and our hero
                                // expand/recede animations keep working. The probe is a real
                                // child of this VStack (not a `.background`) so it is
                                // unambiguously inside the scroll content and its superview
                                // walk reaches the UIScrollView. Gated to the hero layout.
                                #if canImport(UIKit)
                                if heroLayoutActive {
                                    ScrollPanDisabler()
                                        .frame(width: 1, height: 0)
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                                #endif
                                if heroActive, let heroSettings {
                                    HomeHeroView(
                                        items: displayHeroItems,
                                        settings: heroSettings.effectiveSettings,
                                        backgroundSettings: heroBackground.settings,
                                        trailerController: heroTrailerController,
                                        trailerResolver: heroTrailerResolver,
                                        isFrontmost: heroIsFrontmost,
                                        spoilerSettings: spoilerSettings,
                                        navigationStyle: navigationStyle,
                                        watchlistedKeys: watchlistedKeys,
                                        focusScope: heroFocusScope,
                                        onSelect: openDetail,
                                        onPlay: onPlayItem,
                                        seerConnected: heroSeerConnected,
                                        canRequestDiscoveryItem: heroRequestIdentity,
                                        onRequest: onRequestItem,
                                        requestAvailability: onRequestAvailability,
                                        onRequestSeasons: onRequestSeasonsItem,
                                        // When focus returns to the hero from a row below,
                                        // un-recede: the content expands back to full-screen
                                        // and the backdrop settles back down. A SINGLE flag
                                        // drives both; the backdrop's slower timing is a
                                        // scoped `.animation` override inside HomeHeroView, so
                                        // there's no second `withAnimation` whose state change
                                        // could get dropped (the bug where the content
                                        // receded but the artwork stayed full-screen).
                                        // Recede is driven by the page scroll (see
                                        // `.onScrollGeometryChange` below). Focus returning
                                        // to the hero must scroll the page back to the top —
                                        // the focus engine won't, because the action row is
                                        // still visible mid-recede. We clear `heroReceded`
                                        // HERE, in the same animation as the scroll-to-top,
                                        // so the content un-recedes in PARALLEL with the
                                        // return scroll. (If we waited for the scroll to drop
                                        // back under the threshold — letting the Bool observer
                                        // clear it — the un-recede would only START partway up,
                                        // stacking scroll-time + un-recede-time and making the
                                        // way UP feel much slower than the way down. The
                                        // observer still clears it as a backstop.)
                                        onFocusGained: {
                                            #if os(tvOS)
                                            guard !DetailTransitionNavigation.isRestoringSourcePage else { return }
                                            #endif
                                            HomePerfDiagnostics.emitLine("HOME-TRANSITION hero-focus UP")
                                            if heroRecedeModel.isReceded {
                                                HomePerfDiagnostics.recordNavigationAnimation(receding: false)
                                            }
                                            withAnimation(.smooth(duration: Self.recedeAnimationDuration)) {
                                                heroRecedeModel.isReceded = false
                                                heroScrollProxy.scrollTo(Self.heroTopID, anchor: .top)
                                            }
                                        },
                                        onPinnedItemsChanged: { heroRuntime.pinnedItemIDs = $0 },
                                        onTrailerReturnItemChanged: { heroRuntime.trailerReturnItemID = $0 },
                                        onItemExposed: { viewModel.recordHeroExposure($0) },
                                        exposureScopeID: ObjectIdentifier(viewModel),
                                        recedeModel: heroRecedeModel
                                    )
                                    .id(Self.heroTopID)
                                    // (touch-pan disabler lives as a sibling below so it is
                                    //  unambiguously inside the scroll content — see note.)
                                } else if heroSlotState == .placeholder {
                                    // Cached Home rows can paint before Random/Featured hero
                                    // curation. Reserve the exact final hero geometry now so
                                    // rows never appear "finished" and then jump down seconds
                                    // later when the hero arrives.
                                    HomeHeroSkeletonView()
                                        .id(Self.heroTopID)
                                        .contentShape(Rectangle())
                                        .focusable(true)
                                        .prefersDefaultFocus(true, in: heroFocusScope)
                                        .focusEffectDisabled()
                                        .accessibilityLabel("Loading Home content")
                                        .navigationEntryFocus(presentationRows.contains(where: \.showsHomeMedia)
                                            ? .content : .pending)
                                }
                                LazyVStack(alignment: .leading, spacing: metrics.rowSpacing) {
                                    // Shown ABOVE the rows, not instead of them. A
                                    // watchlist is durable and deliberately
                                    // server-independent, so titles saved earlier keep
                                    // appearing after every server is switched off — which
                                    // makes the silence around them more confusing, not
                                    // less. The notice names the setting responsible.
                                    //
                                    // It is also focusable, which is what keeps the screen
                                    // escapable: with everything hidden Home can otherwise
                                    // have nothing to focus at all, and on tvOS that
                                    // strands the viewer — focus has nowhere to land, the
                                    // remote stops responding, and the tab bar back to
                                    // Settings can't be reached.
                                    if let notice = contentNotice {
                                        HomeContentNoticeView(
                                            notice: notice,
                                            onReload: { Task { await viewModel.load() } }
                                        )
                                    }
                                    ForEach(presentationRows) { presentation in
                                        switch presentation.source {
                                        case let .home(row):
                                            rowView(
                                                row,
                                                reservesLoadingFocus: !heroLayoutActive
                                                    && presentation.id == presentationRows.first?.id,
                                                onBrowse: browseAction(for: presentation)
                                            )
                                            .environment(\.plozzLandscapeTitleLogo, presentation.appearance.titleLogo)
                                            .mediaItemActionContext(.init(isWatchHistoryRow: presentation.isWatchHistoryRow))
                                        case let .releases(releases):
                                            UpcomingHomeRow(title: presentation.choice.displayName, releases: releases,
                                                            layout: presentation.appearance.style, spoilers: spoilerSettings) {
                                                onBrowse(.upcoming)
                                            }
                                            .environment(\.plozzLandscapeTitleLogo, presentation.appearance.titleLogo)
                                        case let .library(row):
                                            libraryRowView(row, onBrowse: browseAction(for: presentation),
                                                           isCustom: presentation.choice.collectionSection != nil)
                                                .mediaItemActionContext(.init(isWatchHistoryRow: presentation.isWatchHistoryRow))
                                                .environment(\.plozzLandscapeTitleLogo, presentation.appearance.titleLogo)
                                        case let .liveTV(channels):
                                            if presentation.appearance.style == .featured {
                                                HomeFeaturedLiveTVRow(title: liveTVTitle, channels: channels)
                                            } else {
                                                MediaRowView(
                                                    title: liveTVTitle, items: [], style: presentation.appearance.style == .poster ? .poster : .landscape,
                                                    liveChannels: channels, onSelect: { _ in }
                                                )
                                            }
                                        }
                                    }
                                }
                                // When the hero is present, pull the rows up so the first row
                                // (Continue Watching) overlaps the hero's lower edge — the
                                // Apple TV look. Otherwise keep the classic top padding. This
                                // padding is STATIC (never animated) — the recede lift is a
                                // separate `.offset` below so it never changes row geometry.
                                // The vertical stack is lazy, so off-screen glass rows stay
                                // unmounted instead of joining every focus-scroll update.
                                .padding(.top, heroLayoutActive
                                    ? -Self.heroRowOverlap
                                    : PlozzTheme.Metrics.screenVerticalPadding)
                                .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
                                // A loading rail is a geometric gap, not a focus
                                // destination. Down can enter the next ready row.
                                .focusSection()
                                // tvOS focus scrolling already moves Continue Watching into
                                // view; this finishing lift centers it under the receded hero.
                                .modifier(
                                    HomeRowsRecedeModifier(
                                        active: heroLayoutActive,
                                        model: heroRecedeModel,
                                        lift: Self.recedeRowLift
                                    )
                                )
                            }
                            // Span the hero and rows in one focus scope so the hero's
                            // Play button can be the scope's preferred default — tvOS
                            // then lands initial focus on the hero instead of a Continue
                            // Watching card, with no visible focus steal-back.
                            .focusScope(heroFocusScope)
                        }
                        // Never clip a focused card's lift, shadow or border.
                        .scrollClipDisabled()
                        .scrollsTopNavigation { heroRecedeModel.isReceded = false }
                        // Drive the recede off the SCROLL, observed as a BOOL so this fires
                        // ONLY when the threshold is crossed — never on every scroll frame.
                        // (The old per-frame CGFloat capture wrote @State each frame, forcing
                        // a full HomeView re-evaluation — and thus broad row updates —
                        // dozens of times a second: a major cause of the recede
                        // stutter.) When focus moves DOWN to a lower row the tvOS focus
                        // engine instantly scrolls the page past this threshold in one frame;
                        // moving UP to the tab bar or LEFT to the sidebar never scrolls the
                        // page down, so the hero only recedes on a genuine downward move —
                        // robust where `.onMoveCommand` was not (a Down that relocates focus
                        // is consumed by the engine and never delivered to the hero).
                        .onScrollGeometryChange(for: Bool.self) { geometry in
                            heroLayoutActive && geometry.contentOffset.y > Self.recedeScrollThreshold
                        } action: { _, shouldRecede in
                            #if os(tvOS)
                            guard !DetailTransitionNavigation.isRestoringSourcePage else { return }
                            #endif
                            HomePerfDiagnostics.emitLine("HOME-TRANSITION receded=\(shouldRecede)")
                            if shouldRecede {
                                HomePerfDiagnostics.recordNavigationAnimation(receding: true)
                            }
                            withAnimation(.smooth(duration: Self.recedeAnimationDuration)) {
                                heroRecedeModel.isReceded = shouldRecede
                            }
                        }
                        // When the hero is active, let it bleed into the top overscan
                        // inset instead of the ScrollView reserving it as a blank bar
                        // above the backdrop (the gap that made the hero sit too low).
                        // An empty edge set is a no-op, so the classic rows layout keeps
                        // its normal top inset under the tab bar.
                        // The custom rail alone needs `.trailing`: its content inset
                        // otherwise leaves each row short of the physical edge. Native
                        // top/sidebar styles retain their original safe-area behavior.
                        .ignoresSafeArea(.container, edges: ignoredScrollEdges)
                    }
                }
            }
            // Remember the structure we actually rendered (post-visibility), keyed
            // on kinds *and* counts so a changed card count re-persists too. Only in
            // merged mode — unmerged rows are dynamic/per-library and must not
            // overwrite the persisted merged skeleton (the loading placeholder stays
            // a sensible generic set; see plan).
            .task(id: viewModel.isRefreshing ? [] : layout) {
                if content.mergeLibraries { viewModel.rememberLayout(layout) }
            }
            .background {
                HomeHeroRefresh(
                    clock: heroRuntime.freshnessRefresh, key: displayKey, preparing: viewModel.needsLaunchPreparation,
                    statusKey: { heroStatusRefreshKey }, refreshStatus: { await refreshFeaturedStatusLoop() }
                ) { key in
                    guard !Task.isCancelled, !viewModel.needsLaunchPreparation else { return }
                    heroRuntime.hydrateLaunchHero(
                        from: viewModel, settings: curationSettings,
                        disabledKeys: visibility.visibility.disabledKeys, language: locale.identifier
                    )
                    await recomputeHero(content: heroContent, randomLibraries: randomLibraries, key: key)
                }
            }
        }
        .environment(\.plozzCardCaptionView, .home)
        .task(id: discoveryPreload) {
            guard let preload = discoveryPreload, let heroDiscoveryProvider else { return }
            heroRuntime.hydrateLaunchHero(
                from: viewModel, settings: curationSettings,
                disabledKeys: visibility.visibility.disabledKeys, language: locale.identifier
            )
            await preload.prepare(in: heroRuntime, provider: heroDiscoveryProvider)
        }
        .task(id: heroRuntime.freshnessRefresh.activityID(
            isActive: heroIsFrontmost && scenePhase == .active && (curationSettings?.isActive ?? false)
        )) {
            guard heroIsFrontmost, scenePhase == .active,
                  curationSettings?.isActive == true else { return }
            await heroRuntime.freshnessRefresh.runWhileVisible()
        }
        .onChange(of: visibility.visibility.disabledKeys) { _, disabled in
            let cached = curationSettings.flatMap { viewModel.cachedHeroItems(for: $0, language: locale.identifier) } ?? []
            heroRuntime.resetForLibraryVisibility(
                disabledKeys: disabled, cached: cached, settings: curationSettings,
                requestContext: seasonRequestContextID, language: locale.identifier
            )
        }
        .onChange(of: seasonRequestContextID) { _, context in
            heroRuntime.synchronizeRequestContext(context)
        }
        .task(id: visibility.visibility.intent) {
            // First appearance loads; thereafter any change to the visibility
            // snapshot — a hidden/disabled library, or the merged↔unmerged flip —
            // re-aggregates so library-scoped providers (Jellyfin) re-fetch with the
            // new visible set and the merged/unmerged layout rebuilds. `loadIfNeeded`
            // skips the reload on a bare reappearance (tvOS restarts this `.task`
            // every time Home returns from a pushed detail), so back-navigation no
            // longer flashes the skeleton or resets focus. Providers that tag items
            // inline (Plex) are also filtered live above, so their toggles feel
            // instant even before the reload settles.
            await viewModel.loadIfNeeded(for: visibility.visibility)
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            if let mutation = MediaItemMutation.from(note) {
                if mutation.played != nil {
                    heroRuntime.registerWatchMutation(mutation)
                    if shouldRefreshAsyncWatchHistory {
                        heroRuntime.externalRefreshRevision &+= 1
                    }
                }
            }
        }
        .background {
            HomeWatchlistRefreshObserver(viewModel: viewModel) {
                refreshHeroSourceEligibility()
                watchlistIntentRevision &+= 1
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .watchlistIntentDidChange
            )
        ) { _ in
            refreshHeroSourceEligibility()
            watchlistIntentRevision &+= 1
        }
        #if os(tvOS)
        .background {
            // The featured handoff commits with an empty focus heading. Count
            // the press itself too, before the next main-actor refresh can run.
            if heroIsFrontmost {
                TVFocusActivityObserver(onActivity: {
                    viewModel.noteHomeNavigationInteraction()
                    if legacyTV {
                        viewModel.upcoming.deferHomeUpdates(until: .now + HomeNavigationActivity.settleInterval)
                    }
                }, ignoresProgrammaticFocusChanges: true)
            }
        }
        #else
        .onMoveCommand { _ in
            viewModel.noteHomeNavigationInteraction()
        }
        #endif
        .artworkGradientBackground(
            scope: ObjectIdentifier(viewModel), isVisible: heroIsFrontmost,
            tintSaturation: carouselSettings?.isActive == true
                ? AmbientGradientBackground.fullscreenHeroTintSaturation : 1,
            isHome: true
        )
        .background(
            HomeShareScanRefreshObserver(
                onRefresh: { viewModel.setNeedsRefresh() },
                isTrailerPlaying: heroTrailerController.isPlaying,
                isFrontmost: heroIsFrontmost,
                onPollShares: onPollShares,
                navigationActivity: viewModel.navigationActivity
            )
        )
        .refreshHomeAtContentBoundaries(viewModel, visibility: visibility.visibility, isVisible: heroIsFrontmost && scenePhase == .active)
        .contentRefreshSurface(
            id: ContentRefreshSurfaceID(kind: .home),
            isVisible: heroIsFrontmost
        ) { request in
            switch request.action {
            case .reloadHome:
                await viewModel.loadIfNeeded(
                    for: visibility.visibility,
                    trigger: request.reason.diagnosticTrigger,
                    forceRefresh: true
                )
            case .reloadSeriesContext, .refreshWatchStateOnly:
                break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .identityIndexDidUpdate)) { _ in
            // The cross-server index warmed further; re-fold the fuller source set
            // into the loaded cards in place so a title that cold-loaded before its
            // local twin was known can now route playback to that local copy. No
            // refetch, and a no-op when no visible card gained a source. Coalesced:
            // the index publishes once per warmed account, so this arrives in a
            // burst on a multi-server boot — debounce to a single fold.
            let refreshAsyncHistory = shouldRefreshAsyncWatchHistory
            viewModel.scheduleReenrich {
                heroRuntime.identityIndexRevision = heroIdentityRevision()
                if refreshAsyncHistory {
                    heroRuntime.externalRefreshRevision &+= 1
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if homePerfOverlayEnabled {
                HomePerfOverlay(sampler: perfSampler)
                    .padding(.top, 60)
                    .padding(.trailing, 80)
            }
        }
        .onAppear {
            heroRuntime.identityIndexRevision = heroIdentityRevision()
            heroRuntime.synchronizeRequestContext(seasonRequestContextID)
            MainThreadStallProbe.context = "home"
            if homePerfOverlayEnabled || HomePerfDiagnostics.isStdoutMirrorEnabled {
                perfSampler.start()
            }
        }
        .onDisappear {
            // The console stream keeps sampling screens pushed over Home, such as a library grid.
            if !HomePerfDiagnostics.isStdoutMirrorEnabled { perfSampler.stop() }
        }
        .onChange(of: homePerfOverlayEnabled) { _, enabled in
            if enabled || HomePerfDiagnostics.isStdoutMirrorEnabled {
                perfSampler.start()
            } else {
                perfSampler.stop()
            }
        }
    }

    /// Why Home is sparse, when a SETTING is the reason rather than an empty
    /// library. `nil` when there is nothing to explain.
    ///
    /// The two "nothing is on" cases are told apart deliberately: a viewer who
    /// has never added a server needs a different instruction from one who
    /// switched their servers off, and offering the wrong one sends them looking
    /// in the wrong place.
    private var contentNotice: HomeContentNotice? {
        if HomePresentationRow.hasLiveTVRows(liveTV, visibility: visibility.visibility) { return nil }
        if configuredServerCount == 0 { return .noServersConfigured }
        if enabledServerCount == 0 { return .allServersSwitchedOff }
        if visibility.visibility.rowCustomization != nil, let content = viewModel.state.value {
            let choices = HomeRowChoice.shared + visibility.visibility.upcomingCopies
                + content.libraries.filter { visibility.isEnabled($0.key) }.flatMap(HomeRowChoice.baseRows)
                + content.librarySections.flatMap { group in
                    group.sections.map { HomeRowChoice(section: $0, library: group.library) }
                }
            let rows = HomeRow.rows(
                for: content, libraryOrder: navigation?.libraryOrderingKeys ?? [],
                isLibraryVisible: visibility.isVisible,
                isLibraryTileVisible: visibility.isVisibleOnHome,
                isGlobalRowEnabled: visibility.isGlobalRowEnabled,
                loadingRows: viewModel.loadingRows, failures: viewModel.rowFailures
            )
            if viewModel.presentationRows(
                rows: rows, content: content, visibility: visibility.visibility, liveTV: liveTV,
                presentation: libraryPresentation?.settings ?? .default
            ).isEmpty, visibility.visibility.rowSections(choices: choices).enabled.isEmpty {
                return .noHomeRows
            }
        }
        return nil
    }

    private var shouldRefreshAsyncWatchHistory: Bool {
        curationSettings?.requiresExternalWatchHistory ?? false
    }

    /// How far the rows are pulled up so the first row (Continue Watching) peeks
    /// in just below the hero's paging dots — the Apple TV look. Paired with
    /// `HomeHeroView.contentBottomInset` (132): pulling up by slightly less than
    /// that inset lands the Continue Watching title ~40px below the dots, with the
    /// tops of its cards peeking over the hero's lower edge. Tuned on-device. Shared
    /// via ``HomeHeroLayout`` so the loading skeleton pulls its rows up identically.
    private static let heroRowOverlap: CGFloat = HomeHeroLayout.rowOverlap

    /// Extra upward lift applied to the rows when the hero recedes, placing
    /// Continue Watching in its intended centered reading position.
    private static let recedeRowLift: CGFloat = 110

    /// Scroll anchor for the hero, so focus returning to it can snap the scroll
    /// back to the top and re-expand the hero to full-screen.
    private static let heroTopID = "home-hero-top"

    private var discoveryPreload: HomeDiscoveryPreload? {
        guard heroIsFrontmost, scenePhase == .active, heroDiscoveryProvider != nil,
              !viewModel.needsLaunchPreparation, viewModel.recommendationScope?.isActive == true,
              let settings = curationSettings else { return nil }
        return HomeDiscoveryPreload(settings: settings, pending: viewModel.pendingHeroFeeds, locale: locale)
    }

    @MainActor
    private func refreshHeroSourceEligibility() {
        guard let content = viewModel.state.value else { return }
        let libraries = HeroRandomLibrarySelection.resolve(
            content.libraries, settings: curationSettings,
            isVisible: { visibility.isVisible($0) }
        )
        heroRuntime.sourceEligibility = heroSourceEligibility(
            content: content, randomLibraries: libraries,
            candidates: heroRuntime.items + heroRuntime.cachedItems
                + Array(content.watchlist.prefix(HeroFreshnessCandidatePool.maximumItemsPerSource)),
            supportingCandidates: heroRuntime.candidatePool
        )
    }

    @MainActor
    private func heroSourceEligibility(
        content: HomeViewModel.Content,
        randomLibraries: [HeroRandomLibrary],
        candidates: [MediaItem],
        supportingCandidates: HeroFreshnessCandidatePool = .empty
    ) -> HeroSourceEligibility {
        let handler = mediaItemActionHandler
        let membershipIsReady = handler?.isDurableWatchlistPresentationReady() == true
            && handler?.durableWatchlistLoadingTargetCount() == nil
        return HeroSourceEligibility.capture(
            settings: curationSettings,
            candidates: candidates,
            continueWatching: content.continueWatching,
            recentlyAdded: content.latest,
            randomLibraries: randomLibraries,
            supportingCandidates: supportingCandidates,
            previous: heroRuntime.sourceEligibility,
            supportingIndex: heroRuntime.supportingSourceIndex
        ) { item in
            guard let handler else { return nil }
            let subject = item.watchlistSubject
            if handler.isActivelyRemovingFromWatchlist(subject) { return false }
            // Ask the membership ledger, not a potentially empty/loading row.
            return membershipIsReady ? handler.isWatchlisted(subject) : nil
        }
    }

    /// Recomputes the curated hero items for the current Home `content` and the
    /// active hero settings, via the injected curator + content seams. Clears the
    /// set when the hero is disabled so Home falls back to its classic layout.
    @MainActor
    private func recomputeHero(
        content: HomeViewModel.Content,
        randomLibraries: [HeroRandomLibrary],
        key: HeroRecomputeKey
    ) async {
        guard HeroRecomputePolicy.shouldRun(
            key: key,
            completedKey: heroRuntime.completedKey
        ) else {
            PlozzLog.boot("HomeHero.curate SKIP unchanged input")
            return
        }
        let sourceScope = heroRuntime.scopeRevision
        guard let configured = curationSettings, configured.isActive else {
            heroRuntime.items = []
            heroRuntime.completedKey = key
            return
        }
        let seedMatchesConfiguration = heroRuntime.cachedKey == key.configuration
            && heroRuntime.cachedDisabledLibraryKeys == key.disabledLibraryKeys
        if heroRuntime.items.isEmpty || heroRuntime.completedKey?.canRetainLineup(for: key) == false,
           !seedMatchesConfiguration || heroRuntime.cachedItems.isEmpty,
           key.awaitingLiveHome || configured.sources.contains(where: {
               $0 == .randomFromLibrary || $0 == .featured || $0 == .collection
           }),
           let source = key.availableOpener, source != .featured || key.openingSource == .featured {
            let opening = HomeHeroLaunchPolicy.openingSettings(configured, source: source)
            await curateHero(content: content, randomLibraries: randomLibraries, settings: opening,
                             key: key.openingKey(for: source), seedMatchesConfiguration: seedMatchesConfiguration)
            guard !Task.isCancelled, sourceScope == heroRuntime.scopeRevision else { return }
        }
        // A slow hero provider need not change any Home row. Continue in this task
        // when the local feeds are ready, even if no opener survived validation.
        guard key.openingSource == nil, !key.awaitingLiveHome else { return }
        await curateHero(content: content, randomLibraries: randomLibraries, settings: configured,
                         key: key, seedMatchesConfiguration: seedMatchesConfiguration)
    }

    @MainActor
    private func curateHero(
        content: HomeViewModel.Content, randomLibraries: [HeroRandomLibrary], settings: HeroSettings,
        key: HeroRecomputeKey, seedMatchesConfiguration: Bool
    ) async {
        let started = Date()
        let sourceScope = heroRuntime.scopeRevision
        let refreshingLineup = (heroRuntime.completedLineup?.canRetain(for: key) == true && !heroRuntime.items.isEmpty)
            || (seedMatchesConfiguration && !heroRuntime.cachedItems.isEmpty)

        // An input can arrive while a provider is working. Wait on the refresh
        // side of each handoff, never on the native focus or viewport path.
        func canContinue(includeInitialDelay: Bool = false) async -> Bool {
            if refreshingLineup {
                do { try await viewModel.waitForHomeNavigationToSettle(includeInitialDelay: includeInitialDelay) }
                catch is CancellationError { return false }
                catch { assertionFailure("Unexpected Home navigation error: \(error)"); return false }
            }
            return !Task.isCancelled && sourceScope == heroRuntime.scopeRevision
        }

        // Successive live feeds supersede each other at launch. Only coalesce
        // replacement of an existing seed, never the first usable slide.
        let coalesceLaunch = legacyTV && settings.style == .heroShowcase && heroRuntime.completedKey == nil
        guard await canContinue(includeInitialDelay: coalesceLaunch) else { return }

        // External-refresh-only fast path. When the candidate structure is unchanged
        // and only watch history may have moved (a watch mutation / warmed identity
        // index bumped `externalRefreshRevision`), re-check the EXISTING curated
        // items' watch-state instead of re-fetching Seerr/random and re-validating
        // artwork. On-device profiling showed the full re-curate cost 2–8.5s and drove
        // the main-thread hitches while browsing; reusing the loaded set avoids the
        // network re-fetch, the artwork re-decode, and the hero's visual rebuild.
        // Discovery identity changes must take the full verification path, not
        // watch-history enrichment of the previously unverified source list.
        if let completed = heroRuntime.completedKey,
           completed != key,
           completed.matchesIgnoringExternalRefresh(key),
           !heroRuntime.items.isEmpty {
            let refreshed = await HomePerfDiagnostics.measureCurate {
                await heroWatchStateRefresher(heroRuntime.items)
            }
            guard await canContinue() else { return }
            let durable = await viewModel.pendingHeroWatchMutations()
            guard await canContinue() else { return }
            heroRuntime.durableWatchMutations = durable
            heroRuntime.hasHydratedDurableMutations = true
            let sourceEligibility = heroSourceEligibility(
                content: content, randomLibraries: randomLibraries,
                candidates: refreshed, supportingCandidates: heroRuntime.candidatePool
            )
            let refreshedLineup = settings.style == .followsFocus ? HeroLiveMerge.merge(
                showing: heroRuntime.items, fresh: refreshed, limit: settings.maxItems,
                preservesLineup: true, sourceEligibility: sourceEligibility
            ).items : refreshed
            let reconciled = heroCurator.reconcile(
                refreshedLineup,
                settings: settings,
                watchMutations: durable + heroRuntime.watchMutations,
                preservesLineup: settings.style == .followsFocus,
                sourceEligibility: sourceEligibility
            )
            heroRuntime.sourceEligibility = sourceEligibility
            if reconciled != heroRuntime.items { heroRuntime.items = reconciled }
            heroRuntime.completedKey = key
            PlozzLog.boot("HomeHero.curate REFRESH-ONLY items=\(reconciled.count)")
            return
        }

        PlozzLog.boot(
            "HomeHero.curate START max=\(settings.maxItems) sources=\(settings.sources.count)"
        )
        if key.openingSource == nil { heroRuntime.freshnessRefresh.beganCuration() }
        let durableWatchMutations = await viewModel.pendingHeroWatchMutations()
        guard await canContinue() else { return }
        heroRuntime.durableWatchMutations = durableWatchMutations
        heroRuntime.hasHydratedDurableMutations = true
        // The seed's own slides stand in for Seerr while it is unreachable. Only
        // the ones it actually supplied: a watchlist title handed to the Featured
        // source would arrive with no availability and render the wrong CTA.
        let cachedFeatured = seedMatchesConfiguration
            ? HeroDiscoveryStatus.attributedFeaturedCandidates(
                heroRuntime.cachedItems, sources: settings.discoverySources
            )
            : []
        // Reuse the Random source's retained draw. Recomputation is triggered by
        // things the viewer never asked for, and re-shuffling every visible library
        // on every connected server for each of them is both the slowest part of a
        // curation and the reason the carousel's contents kept moving on their own.
        let randomRolls = heroRuntime.randomRolls
        let rollKey = HeroRandomRollStore.Key(
            libraries: randomLibraries,
            limit: HeroFreshnessSnapshot.rawDiscoveryLimit,
            hideWatched: settings.hideWatched,
            scope: String(heroRuntime.scopeRevision)
        )
        let retainedRandomProvider = heroRandomProvider
        let initialEligibility = heroSourceEligibility(
            content: content,
            randomLibraries: randomLibraries,
            candidates: heroRuntime.items + heroRuntime.cachedItems
                + Array(content.watchlist.prefix(HeroFreshnessCandidatePool.maximumItemsPerSource)),
            supportingCandidates: heroRuntime.candidatePool
        )
        heroRuntime.sourceEligibility = initialEligibility
        let enrichMetadata = heroMetadataEnricher
        let runtime = heroRuntime
        let enrich: @Sendable ([MediaItem]) async -> [MediaItem] = { items in
            await HeroMetadataEnricher.withPinnedSeries({
                (runtime.items + runtime.cachedItems).filter {
                    $0.kind == .series && runtime.pinnedItemIDs.contains($0.id)
                }
            }) {
                await enrichMetadata(items)
            }
        }
        let result = await HomePerfDiagnostics.measureCurate {
            await heroCurator.curateResult(
                settings: settings,
                continueWatching: content.continueWatching,
                watchlist: content.watchlist,
                recentlyAdded: content.latest,
                randomLibraries: randomLibraries,
                watchMutations: durableWatchMutations + heroRuntime.watchMutations,
                freshness: viewModel.heroFreshnessSnapshot(),
                preparesCandidatePool: key.openingSource == nil,
                prepareOpening: key.openingSource == .featured ? enrich : nil,
                sourceEligibility: initialEligibility,
                featuredProvider: { [locale] limit in
                    let fresh: [MediaItem]
                    if let heroDiscoveryProvider {
                        guard !settings.discoverySources.isEmpty else { return [] }
                        var request = HeroDiscoveryRequest(
                            limit: limit,
                            language: Locale.canonicalLanguageIdentifier(from: locale.identifier),
                            region: locale.region?.identifier ?? "US",
                            seeds: content.watchlist
                        )
                        if key.openingSource == .featured { request.pass = .opening }
                        fresh = await heroDiscoveryProvider(request, settings.discoverySources)
                    } else {
                        fresh = await heroFeaturedProvider(limit)
                    }
                    return fresh.isEmpty
                        ? Array(cachedFeatured.prefix(limit))
                        : fresh
                },
                randomProvider: { libraries, limit in
                    await randomRolls.items(for: rollKey) {
                        await retainedRandomProvider(libraries, limit)
                    }
                },
                collectionProvider: { selection, limit in
                    try await viewModel.heroCollectionContent(selection, limit: limit, hideWatched: settings.hideWatched)
                },
                artworkProvider: heroArtworkProvider,
                artworkValidator: heroArtworkValidator
            )
        }
        guard await canContinue() else {
            let elapsedMS = Int(Date().timeIntervalSince(started) * 1_000)
            PlozzLog.boot("HomeHero.curate CANCEL ms=\(elapsedMS)")
            return
        }
        let freshIsAuthoritative = HeroEmptyCuration.isAuthoritative(
            settings: settings,
            continueWatching: content.continueWatching,
            watchlist: content.watchlist,
            recentlyAdded: content.latest,
            randomLibraries: randomLibraries,
            seerConnected: heroSeerConnected,
            featuredDiscoveryEnabled: heroDiscoveryProvider == nil
                ? nil : !settings.discoverySources.isEmpty,
            collectionState: result.collectionState
        )
        let fallbackEligibility = heroSourceEligibility(
            content: content, randomLibraries: randomLibraries,
            candidates: heroRuntime.cachedItems, supportingCandidates: result.candidatePool
        )
        heroRuntime.sourceEligibility = fallbackEligibility
        if result.items.isEmpty,
           !freshIsAuthoritative,
           seedMatchesConfiguration,
           !fallbackEligibility.filtering(heroRuntime.cachedItems).isEmpty {
            // Featured/Random are network sources. A transient empty refresh must
            // not tear down a good launch snapshot; retain it for this session and
            // try again on the next cold launch. Gated on the emptiness being
            // inconclusive: when every enabled source genuinely has nothing left,
            // the snapshot is wrong and keeping it would repaint titles the viewer
            // no longer has, on this launch and every one after it.
            heroRuntime.completedKey = key
            let elapsedMS = Int(Date().timeIntervalSince(started) * 1_000)
            PlozzLog.boot("HomeHero.curate KEEP-CACHED ms=\(elapsedMS)")
            return
        }
        // Finish presentation metadata, including ratings, before revealing a slide.
        let enriched = await heroCurator.enrichingLineup(result, enrich: enrich)
        guard await canContinue() else { return }
        let stableItems = heroCurator.reconcile(
            heroCurator.deduplicating(enriched), settings: settings,
            watchMutations: durableWatchMutations + heroRuntime.watchMutations,
            preservesLineup: settings.style == .followsFocus
        )
        if let source = key.openingSource {
            // An empty opening pass cannot settle the slot or erase the launch cache.
            guard !stableItems.isEmpty else { return }
            heroRuntime.items = stableItems
            heroRuntime.completedKey = key
            HandoffDiagnostics.emit("HOME_HERO opener=\(source.rawValue) ms=\(Int(Date().timeIntervalSince(started) * 1_000))")
            return
        }
        // Fold the fresh curation into whatever is already on screen instead of
        // replacing it, so a background refresh the viewer never asked for cannot
        // reshuffle the carousel, wipe the backdrop or move what they were looking
        // at. Titles already showing keep their slot; new media takes spare
        // capacity first and only then the stalest slot that isn't fronted.
        //
        // What is on screen is last session's seed at launch and a curated set
        // thereafter; both fold the same way, which is exactly what lets the seed
        // be shown at all — the slides the viewer can already browse keep their
        // slots instead of being swapped out from under them.
        //
        // Nothing is folded into when the viewer changed the hero's own
        // configuration: that is a direct instruction, the display has already
        // retired the old set (see `HomeHeroDisplayResolver`), and the answer is
        // the fresh curation rather than a reshaped old one.
        let foldsIntoLoadedSet =
            heroRuntime.completedKey?.canRetainLineup(for: key) ?? false
        let onScreen = foldsIntoLoadedSet && !heroRuntime.items.isEmpty
            ? heroRuntime.items
            : (seedMatchesConfiguration ? heroRuntime.cachedItems : [])
        let updatedPool = result.candidatePool.updatingItems(enriched)
        let sourceEligibility = heroSourceEligibility(
            content: content,
            randomLibraries: randomLibraries,
            candidates: onScreen + stableItems + updatedPool.buckets
                .filter { $0.source == .watchlist }.flatMap(\.items),
            supportingCandidates: updatedPool
        )
        let current: [MediaItem]
        if settings.style == .followsFocus, !onScreen.isEmpty {
            let refreshed = await heroWatchStateRefresher(onScreen)
            guard await canContinue() else { return }
            current = HeroLiveMerge.merge(
                showing: onScreen, fresh: refreshed, limit: settings.maxItems,
                preservesLineup: true, sourceEligibility: sourceEligibility
            ).items
        } else {
            current = onScreen
        }
        let showing = heroCurator.reconcile(
            current,
            settings: settings,
            watchMutations: durableWatchMutations + heroRuntime.watchMutations,
            preservesLineup: settings.style == .followsFocus,
            verifiedWatchItems: enriched
        )
        let merge = HeroLiveMerge.merge(
            showing: showing,
            fresh: stableItems,
            limit: settings.maxItems,
            pinnedItemIDs: heroRuntime.pinnedItemIDs,
            misses: foldsIntoLoadedSet ? heroRuntime.retainedMisses : [:],
            freshIsAuthoritative: freshIsAuthoritative,
            preservesPinnedItems: true,
            preservesLineup: settings.style == .followsFocus,
            preservesRequestStatus: heroRuntime.requestStatusContext == seasonRequestContextID,
            sourceEligibility: sourceEligibility
        )
        heroRuntime.sourceEligibility = sourceEligibility
        heroRuntime.retainedMisses = merge.misses
        if merge.items != heroRuntime.items { heroRuntime.items = merge.items }
        heroRuntime.requestStatusContext = seasonRequestContextID
        heroRuntime.cachedItems = []
        heroRuntime.cachedKey = nil
        heroRuntime.completedKey = key
        heroRuntime.candidatePool = sourceEligibility.filtering(updatedPool)
        // Persist what the next launch may repaint instead of a skeleton: the
        // curated set minus its Continue Watching slides, whose resume positions go
        // stale the moment anything is watched anywhere.
        let durablePool = heroRuntime.candidatePool.durable()
        if durablePool.isEmpty, freshIsAuthoritative {
            // Nothing durable left to promise the next launch. Saying so takes an
            // explicit clear: `cacheHeroItems` refuses to write an empty set, so
            // that a failed refresh can never erase a good snapshot.
            viewModel.clearCachedHeroItems()
        } else {
            viewModel.cacheHeroCandidatePool(
                durablePool, for: settings, preservingUnseen: settings.style == .followsFocus,
                language: locale.identifier
            )
        }
        let elapsedMS = Int(Date().timeIntervalSince(started) * 1_000)
        PlozzLog.boot(
            "HomeHero.curate DONE ms=\(elapsedMS) items=\(merge.items.count)"
                + " new=\(merge.admitted.count) retired=\(merge.retired.count)"
        )
    }

    /// Interval between in-place featured-status refreshes while Home is visible.
    /// Matches the cadence order of Overseerr's own download-sync (~1 min); 30s
    /// keeps the CTA responsive without hammering the server.
    private static let featuredRefreshInterval: Duration = .seconds(30)

    /// Periodically re-fetches featured (Seerr) content and folds each fresh
    /// title's `availability` + `downloadProgress` back onto the matching on-screen
    /// hero item **in place**, so the featured CTA tracks the server
    /// (Request → "Downloading n%" → Play) as downloads start and finish.
    ///
    /// Deliberately surgical: it mutates only request status fields on items whose id
    /// still matches a fresh featured result, never changing the array's contents
    /// order or any item's id. That's what guarantees the hero carousel doesn't
    /// re-seat, re-wipe its backdrop, restart its dwell, or move focus — only the
    /// primary button re-derives. Reassigns `heroItems` only when something
    /// actually changed. The task is inactive without requestable Featured
    /// titles and is cancelled when its published identities or scope change.
    @MainActor
    private var heroStatusRefreshKey: HeroStatusRefreshKey {
        HeroStatusRefreshKey(
            requestableItems: heroRuntime.items.filter {
                $0.availability != nil && heroRequestIdentity($0)
            },
            settings: curationSettings,
            isConfigured: heroSeerConnected,
            contextID: "\(seasonRequestContextID)|\(heroRuntime.scopeRevision)",
            scopeID: ObjectIdentifier(heroRuntime)
        )
    }

    @MainActor
    private func refreshFeaturedStatusLoop() async {
        while !Task.isCancelled {
            let key = heroStatusRefreshKey
            guard key.isActive else { return }
            let fresh = await heroFeaturedStatusProvider(
                heroRuntime.items.filter { $0.availability != nil && heroRequestIdentity($0) }
            )
            guard !Task.isCancelled, key == heroStatusRefreshKey else { return }
            let updated = HeroDiscoveryStatus.merging(fresh, into: heroRuntime.items)
            if updated != heroRuntime.items { heroRuntime.items = updated }
            heroRuntime.requestStatusContext = seasonRequestContextID
            try? await Task.sleep(for: Self.featuredRefreshInterval)
        }
    }

    /// Renders one resolved `HomeRow`. The per-kind wiring (card style, and
    /// whether selecting a card plays it or opens its detail) is exactly what the
    /// view used inline before the row model existed.
    @ViewBuilder
    private func rowView(
        _ row: HomeRow, reservesLoadingFocus: Bool = false, onBrowse: (() -> Void)? = nil
    ) -> some View {
        if let failure = row.failure, row.items.isEmpty, row.libraries.isEmpty {
            rowFailureView(
                title: row.displayName, error: failure,
                report: row.kind == .continueWatching
                    ? viewModel.continueWatchingDiagnostic.map(PlaybackDiagnosticReport.library) : nil
            )
        } else if row.layoutOverride == .featured, row.kind == .libraries {
            FeaturedMediaRowPresentation(title: row.displayName, isLoading: row.loadingPlaceholderCount > 0) { size in
                ForEach(row.libraries) { library in
                    Button { onSelectLibrary(library.library) } label: {
                        HomeFeaturedLibraryArtwork(library: library, source: viewModel.libraryArtworkSource(for: library), size: size)
                    }
                    #if os(tvOS)
                    .buttonStyle(.card)
                    #endif
                }
            }
        } else if row.layoutOverride == .featured {
            featuredRow(
                title: row.displayName, items: row.items, isLoading: row.items.isEmpty && row.loadingPlaceholderCount > 0,
                onBrowse: onBrowse, pendingRemovalIDs: row.pendingRemovalIDs(handler: mediaItemActionHandler, revision: watchlistIntentRevision),
                onSelect: onSelectItem
            )
        } else {
            homeRowContent(row, reservesLoadingFocus: reservesLoadingFocus, onBrowse: onBrowse)
        }
    }

    private func browseAction(for row: HomePresentationRow) -> (() -> Void)? {
        guard row.canBrowse else { return nil }
        if row.id == .global(.watchlist) { return { onBrowse(.watchlist) } }
        return { onBrowse(.row(viewModel.browseRow(row))) }
    }

    private var continueWatchingRefreshStatus: MediaRowRefreshStatus {
        .init(
            isRefreshing: viewModel.isRefreshingContinueWatching,
            failure: viewModel.rowFailures[.continueWatching],
            report: viewModel.continueWatchingDiagnostic.map(PlaybackDiagnosticReport.library),
            onRetry: { Task { await viewModel.load(showLoadingState: false) } }
        )
    }

    @ViewBuilder
    private func homeRowContent(
        _ row: HomeRow, reservesLoadingFocus: Bool, onBrowse: (() -> Void)?
    ) -> some View {
        switch row.kind {
        case .continueWatching:
            MediaRowView(
                title: row.displayName, items: row.items, style: visibility.continueWatchingLayout.cardStyle,
                spoilerSettings: spoilerSettings, showsSeriesArtwork: visibility.continueWatchingUsesSeriesArtwork,
                loadingPlaceholderCount: row.loadingPlaceholderCount,
                reservesLoadingFocus: reservesLoadingFocus,
                playsOnSelect: row.playsOnSelect(continueWatchingAction: visibility.continueWatchingAction),
                showsResumeChip: true,
                onPlay: onPlayItem,
                onSelect: row.playsOnSelect(continueWatchingAction: visibility.continueWatchingAction)
                    ? onPlayItem : onSelectItem
            )
            .browsingRow(row.items.isEmpty ? nil : onBrowse)
            .environment(\.plozzArtworkArea, .continueWatching)
            .environment(\.mediaRowRefreshStatus, continueWatchingRefreshStatus)
        case .watchlist:
            MediaRowView(
                title: row.displayName,
                items: row.items,
                style: posterStyle(row.style),
                spoilerSettings: spoilerSettings,
                pendingRemovalIDs: row.pendingRemovalIDs(handler: mediaItemActionHandler, revision: watchlistIntentRevision),
                loadingPlaceholderCount:
                    max(row.loadingPlaceholderCount, viewModel.watchlistLoadingPlaceholderCount),
                reservesLoadingFocus: reservesLoadingFocus,
                onSelect: onSelectItem
            )
            .browsingRow(row.items.isEmpty ? nil : onBrowse)
        case .recentlyAdded:
            MediaRowView(
                title: row.displayName, items: row.items, style: posterStyle(row.style),
                spoilerSettings: spoilerSettings, loadingPlaceholderCount: row.loadingPlaceholderCount,
                reservesLoadingFocus: reservesLoadingFocus,
                onSelect: onSelectItem
            )
            .adaptingPersonalVideoSlots(row.layoutOverride == nil)
            .browsingRow(row.items.isEmpty ? nil : onBrowse)
        case .libraries:
            if row.loadingPlaceholderCount > 0 {
                HomeSkeletonRowView(row: HomeRowLayout(kind: .libraries, count: row.loadingPlaceholderCount), layoutOverride: row.layoutOverride)
            } else {
                librariesRow(row.libraries, isPoster: row.layoutOverride == .poster)
            }
        }
    }

    private func rowFailureView(
        title: Text, error: AppError, report: PlaybackDiagnosticReport? = nil,
        onFocusEntered: (() -> Void)? = nil
    ) -> some View {
        MediaRowSection(title: title, insetsContent: true) {
            MediaRowStatusContent(message: error.userMessage, symbol: "exclamationmark.triangle") {
                EmptyView()
            } actions: {
                ProfileUnlockButton(error).plozzActionButton()
                ContentFailureActions(report: report) {
                    Task { await viewModel.load(showLoadingState: false) }
                }
            }
            .disabled(viewModel.isRefreshing)
        }
        .background {
            #if os(tvOS)
            if let onFocusEntered {
                NativeFocusRegionObserver(onFocusEntered: onFocusEntered)
            }
            #endif
        }
    }

    // MARK: - Hero that follows focus

    /// The hero settings when Apple TV's Home follows focus, otherwise `nil`.
    private var focusHeroSettings: HeroSettings? {
        #if os(tvOS)
        guard let settings = heroSettings?.effectiveSettings, settings.followsFocus else { return nil }
        return settings
        #else
        return nil
        #endif
    }

    enum FocusHomeRowSource: Equatable {
        case home(HomeRow, HomePresentationRow?)
        case section(HomeLibrarySectionGroup.Row, HomePresentationRow)
        case releases(HomePresentationRow, [UpcomingRelease])
        case liveTV([HomeLiveTVChannel])
        case discover([MediaItem], isLoading: Bool)
        case notice(HomeContentNotice)

        var isWatchHistoryRow: Bool {
            switch self {
            case .home(let row, _): row.kind == .continueWatching
            case .section(_, let presentation): presentation.isWatchHistoryRow
            default: false
            }
        }
    }

    #if os(tvOS)
    struct ShowcaseShelfInput: Equatable {
        let owner: ObjectIdentifier
        let source: FocusHomeRowSource
        let artwork: ArtworkPresentationPolicy
        let actionHandler: ObjectIdentifier?
        var spoilers: SpoilerSettings = .default
        var discoveryIsActive = false
    }
    #endif

    /// Home's rows in the order the classic layout shows them, merged or per
    /// library, each paired with what the hero needs to know about it.
    private func focusHomeRows(
        rows: [HomePresentationRow],
        discoverItems: [MediaItem],
        discoverState: HomeHeroSlotState
    ) -> [(row: FocusHeroRow, source: FocusHomeRowSource)] {
        let seriesArtwork = visibility.continueWatchingUsesSeriesArtwork
        func entry(_ row: HomeRow, presentation: HomePresentationRow) -> (row: FocusHeroRow, source: FocusHomeRowSource) {
            (
                FocusHeroRow(
                    id: "home-\(row.kind)",
                    itemIDs: row.items.map(\.stablePresentationID),
                    leadItem: row.items.first,
                    items: row.items,
                    isPlaceholder: row.loadingPlaceholderCount > 0,
                    hasFocusableControls: (row.kind == .libraries && !row.libraries.isEmpty && row.loadingPlaceholderCount == 0)
                        || (row.failure != nil && !viewModel.isRefreshing),
                    cardArtwork: row.style == .landscape
                        && !(row.kind == .continueWatching && visibility.continueWatchingLayout == .portrait)
                        ? { PosterCardView.leadingLandscapeArtwork(
                            for: $0, showsSeriesArtwork: row.kind == .continueWatching && seriesArtwork,
                            presentationPolicy: artworkPolicy.forArea(row.kind == .continueWatching ? .continueWatching : .homeRows)
                        ) }
                        : nil,
                    libraries: row.libraries
                ),
                .home(row, presentation)
            )
        }
        var result: [(row: FocusHeroRow, source: FocusHomeRowSource)] = []
        for presentation in rows {
            switch presentation.source {
            case let .home(row): result.append(entry(row, presentation: presentation))
            case let .releases(releases):
                let items = releases.map(\.item)
                result.append((
                    FocusHeroRow(
                        id: presentation.id.presentationID, itemIDs: items.map(\.stablePresentationID),
                        leadItem: items.first, items: items, releases: releases
                    ),
                    .releases(presentation, releases)
                ))
            case let .liveTV(channels):
                result.append((
                    FocusHeroRow(
                        id: presentation.id.presentationID, itemIDs: [], leadItem: nil,
                        liveChannels: channels
                    ),
                    .liveTV(channels)
                ))
            case let .library(row):
                let section = row.section
                result.append((
                    FocusHeroRow(
                        id: presentation.id.presentationID,
                        itemIDs: section.items.map(\.stablePresentationID),
                        leadItem: section.items.first, items: section.items,
                        isPlaceholder: row.isLoading,
                        hasFocusableControls: (row.issue != nil || row.failure != nil) && !viewModel.isRefreshing,
                        cardArtwork: row.showcaseCardStyle == .landscape
                            ? { PosterCardView.leadingLandscapeArtwork(
                                for: $0, showsSeriesArtwork: false, presentationPolicy: artworkPolicy.forArea(.homeRows)
                            ) }
                            : nil
                    ),
                    .section(row, presentation)
                ))
            }
        }
        // First, as in the classic layout: it names the setting hiding everything
        // else, and is what keeps a Home with nothing else to focus escapable.
        if let notice = contentNotice {
            result.insert((
                FocusHeroRow(id: "home-notice", itemIDs: [], leadItem: nil, hasFocusableControls: true),
                .notice(notice)
            ), at: 0)
        }
        // After Continue Watching, or first when there is none.
        if discoverState != .hidden {
            let discover = discoverItems
            let continueWatching = result.firstIndex { $0.row.id == "home-\(HomeRowKind.continueWatching)" }
            let index = continueWatching.map { $0 + 1 } ?? result.firstIndex { $0.row.id != "home-notice" } ?? result.count
            result.insert((
                FocusHeroRow(
                    id: "home-discover", itemIDs: discover.map(\.stablePresentationID),
                    leadItem: discover.first, items: discover,
                    isPlaceholder: discoverState == .placeholder
                ),
                .discover(discover, isLoading: discoverState == .placeholder)
            ), at: index)
        }
        return result
    }

    /// The Showcase layout while Continue Watching is loading: the real view,
    /// with the rows' own loading placeholders in them, so they sit exactly
    /// where the loaded rows will. Nothing in it is focusable, and the hero stays
    /// empty until a real title arrives.
    @ViewBuilder
    private func focusHeroSkeleton(continueWatchingCount: Int) -> some View {
        #if os(tvOS)
        if let settings = focusHeroSettings {
            let continueWatching = FocusHeroRow(id: "placeholder-continue", itemIDs: [], leadItem: nil)
            let next = FocusHeroRow(id: "placeholder-next", itemIDs: [], leadItem: nil)
            FocusHeroHomeView(
                rows: [continueWatching, next],
                settings: settings,
                spoilerSettings: spoilerSettings,
                navigationStyle: navigationStyle,
                isFrontmost: heroIsFrontmost,
                featuredHero: settings.style == .heroShowcase && settings.hasFeaturedHero
                    ? { _, _ in AnyView(HomeHeroSkeletonView()) } : nil
            ) { row, _ in
                // Redacted rows draw their names as skeleton pills at a real
                // title's exact height.
                if row.id == continueWatching.id {
                    MediaRowView(
                        title: Text(verbatim: "Continue Watching"),
                        items: [],
                        style: visibility.continueWatchingLayout.cardStyle,
                        showsSeriesArtwork: visibility.continueWatchingUsesSeriesArtwork,
                        loadingPlaceholderCount: continueWatchingCount > 0 ? continueWatchingCount : 8,
                        onSelect: { _ in }
                    )
                    .redacted(reason: .placeholder)
                } else {
                    MediaRowView(
                        title: settings.showsDiscoverRow ? Text(LocalizedStringResource(
                            "home.row.discovery",
                            defaultValue: "Discovery",
                            comment: "Name of a Home row of recommended titles from outside the user's libraries."
                        )) : Text(verbatim: "Recently Added"),
                        items: [],
                        style: .poster,
                        loadingPlaceholderCount: 8,
                        onSelect: { _ in }
                    )
                    .redacted(reason: .placeholder)
                }
            }
            .accessibilityLabel("Loading")
        }
        #endif
    }

    @ViewBuilder
    private func focusHeroHome(
        rows: [HomePresentationRow],
        content: HomeViewModel.Content,
        settings: HeroSettings,
        discoverItems: [MediaItem],
        featuredItems: @escaping () -> [MediaItem],
        featuredComplete: @escaping () -> Bool,
        discoverState: HomeHeroSlotState
    ) -> some View {
        #if os(tvOS)
        let entries = focusHomeRows(
            rows: rows,
            discoverItems: discoverItems,
            discoverState: discoverState
        )
        let shelves = entries.map { row, source in
            var shelf = row
            shelf.homeInput = ShowcaseShelfInput(
                owner: ObjectIdentifier(visibility), source: source, artwork: artworkPolicy,
                actionHandler: mediaItemActionHandler.map(ObjectIdentifier.init),
                spoilers: spoilerSettings, discoveryIsActive: row.id == "home-discover" && heroIsFrontmost
            )
            return shelf
        }
        let home = FocusHeroHomeView(
            rows: shelves,
            settings: settings,
            spoilerSettings: spoilerSettings,
            navigationStyle: navigationStyle,
            isFrontmost: heroIsFrontmost,
            enrich: heroMetadataEnricher,
            navigationActivity: viewModel.navigationActivity,
            featuredHero: settings.style == .heroShowcase && settings.hasFeaturedHero
                ? { suspended, onActionFocused in
                    AnyView(showcaseFeaturedHero(
                        items: featuredItems(), settings: settings, suspended: suspended,
                        content: content, canEnterRows: entries.contains { $0.row.hasUsableContent },
                        onActionFocused: onActionFocused
                    ))
                } : nil
        ) { row, reporter in
            if let source = row.homeInput?.source {
                focusHomeRowView(
                    source, reporter: reporter,
                    reservesLoadingFocus: row.id == entries.first?.row.id
                )
                .mediaItemActionContext(.init(isWatchHistoryRow: source.isWatchHistoryRow))
            }
        }
        HomeShowcaseSlot(home: home, hideFeatured: { featuredItems().isEmpty && featuredComplete() })
            .id(ObjectIdentifier(viewModel))
        #endif
    }

    #if os(tvOS)
    @ViewBuilder
    private func showcaseFeaturedHero(
        items: [MediaItem], settings: HeroSettings, suspended: Bool, content: HomeViewModel.Content, canEnterRows: Bool,
        onActionFocused: @escaping () -> Void
    ) -> some View {
        if items.isEmpty {
            HomeHeroSkeletonView()
                .contentShape(Rectangle())
                .focusable(true)
                .prefersDefaultFocus(true, in: heroFocusScope)
                .focusEffectDisabled()
                .accessibilityLabel("Loading Home content")
                .navigationEntryFocus(canEnterRows ? .content : .pending)
                .focusScope(heroFocusScope)
        } else {
            HomeHeroView(
                items: items, settings: settings, backgroundSettings: heroBackground.settings,
                trailerController: heroTrailerController, trailerResolver: heroTrailerResolver,
                isFrontmost: heroIsFrontmost, spoilerSettings: spoilerSettings,
                navigationStyle: navigationStyle,
                watchlistedKeys: Set(content.watchlist.map {
                    HomeHeroView.watchlistKey(accountID: $0.sourceAccountID, itemID: $0.id)
                }),
                focusScope: heroFocusScope, onSelect: openDetail, onPlay: onPlayItem,
                seerConnected: heroSeerConnected, canRequestDiscoveryItem: heroRequestIdentity,
                onRequest: onRequestItem, requestAvailability: onRequestAvailability,
                onRequestSeasons: onRequestSeasonsItem,
                onFocusGained: {
                    if legacyTV { viewModel.noteHomeNavigationInteraction() }
                    onActionFocused()
                },
                onPinnedItemsChanged: { heroRuntime.pinnedItemIDs = $0 },
                onTrailerReturnItemChanged: { heroRuntime.trailerReturnItemID = $0 },
                onItemExposed: { viewModel.recordHeroExposure($0) },
                exposureScopeID: ObjectIdentifier(viewModel),
                recedeModel: heroRecedeModel, showcaseSuspended: suspended
            )
            .focusScope(heroFocusScope)
        }
    }
    #endif

    /// The same rows as ``rowView(_:)``, reporting focus to the hero.
    @ViewBuilder
    func focusHomeRowView(
        _ source: FocusHomeRowSource, reporter: FocusHeroRowReporter, reservesLoadingFocus: Bool
    ) -> some View {
        let onFocusChange: (MediaItem?) -> Void = { item in
            if let item { reporter.focusedItem(item) }
        }
        switch source {
        case .liveTV(let channels):
            MediaRowView(
                title: liveTVTitle, items: [], style: visibility.visibility.homeRowAppearance(for: .liveTV).style?.showcaseStyle == .poster ? .poster : .landscape,
                onFocusEntered: reporter.entered,
                liveChannels: channels, onLiveChannelFocused: reporter.focusedLiveChannel,
                onSelect: { _ in }
            )
        case .home(let row, let presentation):
            let onBrowse = presentation.flatMap { browseAction(for: $0) }
            if let failure = row.failure, row.items.isEmpty, row.libraries.isEmpty {
                rowFailureView(
                    title: row.displayName, error: failure,
                    report: row.kind == .continueWatching
                        ? viewModel.continueWatchingDiagnostic.map(PlaybackDiagnosticReport.library) : nil,
                    onFocusEntered: reporter.entered
                )
            } else {
                switch row.kind {
                case .continueWatching:
                    MediaRowView(
                        title: row.displayName,
                        items: row.items,
                        style: visibility.continueWatchingLayout.cardStyle,
                        spoilerSettings: spoilerSettings,
                        showsSeriesArtwork: visibility.continueWatchingUsesSeriesArtwork,
                        onFocusEntered: reporter.entered,
                        onFocusChange: onFocusChange,
                        onCardFocused: { item in
                            viewModel.noteHomeNavigationInteraction()
                            reporter.cardFocused(item)
                        },
                        loadingPlaceholderCount: row.loadingPlaceholderCount,
                        reservesLoadingFocus: reservesLoadingFocus,
                        playsOnSelect: row.playsOnSelect(continueWatchingAction: visibility.continueWatchingAction),
                        showsResumeChip: true,
                        onPlay: onPlayItem,
                        onSelect: row.playsOnSelect(continueWatchingAction: visibility.continueWatchingAction)
                            ? onPlayItem : onSelectItem
                    )
                    .browsingRow(row.items.isEmpty ? nil : onBrowse)
                    .environment(\.plozzArtworkArea, .continueWatching)
                    .environment(\.mediaRowRefreshStatus, continueWatchingRefreshStatus)
                case .watchlist:
                    MediaRowView(
                        title: row.displayName,
                        items: row.items,
                        style: posterStyle(row.style),
                        spoilerSettings: spoilerSettings,
                        onFocusEntered: reporter.entered,
                        onFocusChange: onFocusChange,
                        onCardFocused: reporter.cardFocused,
                        pendingRemovalIDs: row.pendingRemovalIDs(handler: mediaItemActionHandler, revision: watchlistIntentRevision),
                        loadingPlaceholderCount:
                            max(row.loadingPlaceholderCount, viewModel.watchlistLoadingPlaceholderCount),
                        reservesLoadingFocus: reservesLoadingFocus,
                        onSelect: onSelectItem
                    )
                    .browsingRow(row.items.isEmpty ? nil : onBrowse)
                    .environment(\.plozzLandscapeTitleLogo, presentation?.appearance.titleLogo ?? .off)
                case .recentlyAdded:
                    MediaRowView(
                        title: row.displayName,
                        items: row.items,
                        style: posterStyle(row.style),
                        spoilerSettings: spoilerSettings,
                        onFocusEntered: reporter.entered,
                        onFocusChange: onFocusChange,
                        onCardFocused: reporter.cardFocused,
                        loadingPlaceholderCount: row.loadingPlaceholderCount,
                        reservesLoadingFocus: reservesLoadingFocus,
                        onSelect: onSelectItem
                    )
                    .adaptingPersonalVideoSlots(row.layoutOverride == nil)
                    .browsingRow(row.items.isEmpty ? nil : onBrowse)
                    .environment(\.plozzLandscapeTitleLogo, presentation?.appearance.titleLogo ?? .off)
                case .libraries:
                    if row.loadingPlaceholderCount > 0 {
                        HomeSkeletonRowView(row: HomeRowLayout(kind: .libraries, count: row.loadingPlaceholderCount),
                                            layoutOverride: row.layoutOverride?.showcaseStyle)
                    } else {
                        librariesRow(row.libraries, isPoster: row.layoutOverride?.showcaseStyle == .poster, onFocused: reporter.focusedLibrary)
                    }
                }
            }
        case .notice(let notice):
            HomeContentNoticeView(
                notice: notice,
                onReload: { Task { await viewModel.load() } }
            )
            .background { NativeFocusRegionObserver(onFocusEntered: reporter.entered) }
        case .discover(let items, let isLoading):
            let appearance = visibility.visibility.homeRowAppearance(for: .discovery)
            MediaRowView(
                title: visibility.visibility.homeRowName(for: .discovery).map { Text(verbatim: $0) } ?? HomeRowChoice.discovery.displayName,
                items: items,
                style: appearance.style == .landscape ? .landscape : .poster,
                spoilerSettings: spoilerSettings,
                onFocusEntered: reporter.entered,
                onFocusChange: onFocusChange,
                onCardFocused: reporter.cardFocused,
                onItemExposed: { viewModel.recordHeroExposure($0) },
                isExposureActive: heroIsFrontmost,
                loadingPlaceholderCount: isLoading ? 8 : 0,
                reservesLoadingFocus: reservesLoadingFocus,
                onSelect: onSelectItem
            )
            .environment(\.plozzLandscapeTitleLogo, appearance.titleLogo)
        case .releases(let presentation, let releases):
            UpcomingHomeRow(
                title: presentation.choice.displayName, releases: releases,
                layout: presentation.appearance.style, spoilers: spoilerSettings, isShowcase: true,
                onFocusEntered: reporter.entered, onFocusChange: onFocusChange,
                onCardFocused: reporter.cardFocused
            ) { onBrowse(.upcoming) }
            .environment(\.plozzLandscapeTitleLogo, presentation.appearance.titleLogo)
        case .section(let row, let presentation):
            let onBrowse = browseAction(for: presentation)
            let section = row.section
            let playsOnSelect = row.browseItem == nil && section.style == .landscape && presentation.choice.collectionSection?.cardStyle != .featured
                && !CollectionCoverLayout.isCollectionGroup(section.items)
            if let issue = row.issue {
                sectionStatusView(issue, browseItem: row.browseItem)
                    .background { NativeFocusRegionObserver(onFocusEntered: reporter.entered) }
            } else if let failure = row.failure {
                rowFailureView(
                    title: section.displayName, error: failure, onFocusEntered: reporter.entered
                )
            } else {
                MediaRowView(
                    title: section.displayName,
                    items: section.items,
                    style: cardStyle(row.showcaseCardStyle),
                    spoilerSettings: spoilerSettings,
                    onFocusEntered: reporter.entered,
                    onFocusChange: onFocusChange,
                    onCardFocused: reporter.cardFocused,
                    loadingPlaceholderCount: row.isLoading ? 8 : 0,
                    reservesLoadingFocus: reservesLoadingFocus,
                    playsOnSelect: playsOnSelect,
                    onSeeAll: row.browseItem.map { item in { onSelectItem(item) } },
                    onSelect: playsOnSelect ? onPlayItem : onSelectItem
                )
                .adaptingPersonalVideoSlots(row.usesPersonalVideoLayout)
                .browsingRow(row.isLoading ? nil : onBrowse)
                .environment(\.plozzLandscapeTitleLogo, presentation.appearance.titleLogo)
            }
        }
    }

    /// Maps the SwiftUI-free `HomeRowStyle` back to the concrete card style.
    private func posterStyle(_ style: HomeRowStyle) -> PosterCardView.Style {
        switch style {
        case .poster: return .poster
        case .landscape: return .landscape
        }
    }

    /// Maps a `LibrarySection.Style` (CoreModels) to the concrete card style.
    private func cardStyle(_ style: LibrarySection.Style) -> PosterCardView.Style {
        switch style {
        case .poster: return .poster
        case .landscape: return .landscape
        }
    }

    /// One unmerged library's block: its opted-in rows rendered as normal media
    /// rows, each already titled ("Recently Added in Movies", "More in Drama").
    /// There's no tappable section header — the Libraries tiles below are the
    /// browse entry points into each library's full grid. Poster rows open detail
    /// on select; a landscape row plays — matching the merged rows' behaviour.
    @ViewBuilder
    func libraryRowView(_ row: HomeLibrarySectionGroup.Row, onBrowse: (() -> Void)?, isCustom: Bool = true) -> some View {
            let section = row.section
            let playsOnSelect = row.browseItem == nil && section.style == .landscape
                && !CollectionCoverLayout.isCollectionGroup(section.items)
            if let issue = row.issue {
                sectionStatusView(issue, browseItem: row.browseItem)
            } else if let failure = row.failure {
                rowFailureView(title: section.displayName, error: failure)
            } else if row.collectionCardStyle == .featured {
                featuredRow(
                    title: section.displayName, items: section.items, isLoading: row.isLoading,
                    onBrowse: onBrowse, onSeeAll: row.browseItem.map { item in { onSelectItem(item) } },
                    onSelect: !isCustom && playsOnSelect ? onPlayItem : onSelectItem
                )
            } else {
                MediaRowView(
                    title: section.displayName,
                    items: section.items,
                    style: cardStyle(row.cardStyle),
                    spoilerSettings: spoilerSettings,
                    loadingPlaceholderCount: row.isLoading ? 8 : 0,
                    playsOnSelect: playsOnSelect,
                    onSeeAll: row.browseItem.map { item in { onSelectItem(item) } },
                    onSelect: playsOnSelect ? onPlayItem : onSelectItem
                )
                .adaptingPersonalVideoSlots(row.usesPersonalVideoLayout)
                .browsingRow(row.isLoading ? nil : onBrowse)
        }
    }

    private func featuredRow(
        title: Text, items: [MediaItem], isLoading: Bool, onBrowse: (() -> Void)?,
        onSeeAll: (() -> Void)? = nil, pendingRemovalIDs: Set<String> = [], onSelect: @escaping (MediaItem) -> Void
    ) -> some View {
        FeaturedMediaRow(
            title: title, items: items,
            scope: ObjectIdentifier(viewModel),
            coordinator: featuredTrailers, controller: heroTrailerController,
            settings: heroBackground.settings, resolver: heroTrailerResolver,
            isActive: heroIsFrontmost, spoilers: spoilerSettings, pendingRemovalIDs: pendingRemovalIDs,
            onSeeAll: onSeeAll, onSelect: onSelect
        )
        .browsingRow(onBrowse)
        .loading(isLoading)
    }

    private func sectionStatusView(_ issue: HomeSectionIssue, browseItem: MediaItem?) -> some View {
        HomeSectionStatusRow(
            issue: issue, onSeeAll: browseItem.map { item in { onSelectItem(item) } },
            onDismissEmpty: { visibility.setEmptyHomeRowDismissed(true, id: issue.id) }
        ) {
            Task { await viewModel.load(showLoadingState: false) }
        }
        .disabled(viewModel.isRefreshing)
    }

    private var liveTVTitle: Text {
        visibility.visibility.homeRowName(for: .liveTV).map { Text(verbatim: $0) } ?? Text("Live TV")
    }

    private func librariesRow(
        _ libraries: [AggregatedLibrary], isPoster: Bool = false,
        onFocused: ((AggregatedLibrary) -> Void)? = nil
    ) -> some View {
        HomeLibrariesRow(
            libraries: libraries, isPoster: isPoster, onSelectLibrary: onSelectLibrary, onFocused: onFocused,
            artworkSource: viewModel.libraryArtworkSource,
            title: visibility.visibility.homeRowName(for: .libraries).map { Text(verbatim: $0) } ?? Text("Libraries")
        )
    }

    /// The tile's secondary line. Library TILES are never merged across servers,
    /// so two same-named libraries (e.g. "Movies" on two Plex servers, or two
    /// Jellyfin logins on one box) appear as distinct tiles — this surfaces enough
    /// of `serverName`/`accountName` to tell them apart. Shows the server name,
    /// and appends the account/user when another visible tile shares that server
    /// name (so the server alone is ambiguous); falls back to the account name
    /// when the server name is missing.
    static func librarySubtitle(for aggregated: AggregatedLibrary, in libraries: [AggregatedLibrary]) -> String {
        let server = aggregated.serverName.trimmingCharacters(in: .whitespacesAndNewlines)
        let account = aggregated.accountName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !server.isEmpty else { return account }
        let serverIsAmbiguous = libraries.contains {
            $0.id != aggregated.id
                && $0.serverName == aggregated.serverName
                && $0.accountID != aggregated.accountID
        }
        if serverIsAmbiguous, !account.isEmpty, account != server {
            return "\(server) · \(account)"
        }
        return server
    }
}

/// Only the public, unseeded feed can run ahead of live history. The actual
/// opener joins the same provider requests and verifies ownership as usual.
struct HomeDiscoveryPreload: Equatable {
    let sources: [HeroDiscoverySource]
    let locale: Locale

    init?(settings: HeroSettings, pending: Set<HomeRowKind>, locale: Locale) {
        guard settings.allowsDiscovery, settings.requiresDiscoveryVerification,
              settings.sources.first == .featured, settings.hideWatched,
              settings.isEnabled(.continueWatching), pending.contains(.continueWatching),
              !settings.usesDiscoveryWatchlistSeeds else { return nil }
        sources = settings.discoverySources
        self.locale = locale
    }

    @MainActor
    func prepare(in runtime: HomeHeroRuntimeState, provider: HeroDiscoveryContentProviding) async {
        guard !Task.isCancelled, runtime.items.isEmpty, runtime.cachedItems.isEmpty else { return }
        var request = HeroDiscoveryRequest(
            limit: HeroFreshnessSnapshot.rawDiscoveryLimit,
            language: Locale.canonicalLanguageIdentifier(from: locale.identifier),
            region: locale.region?.identifier ?? "US"
        )
        request.pass = .publicPreload
        _ = await provider(request, sources)
    }
}

/// The `.task(id:)` key that drives hero recomputation. It intentionally depends
/// ONLY on the inputs the enabled hero sources actually consume — keyed by item
/// identity plus watch-state fields that affect filtering/presentation, not the
/// full value. View-only settings (auto-advance/trailers) and content backing
/// disabled sources are deliberately excluded. This is important because:
/// keying on the whole `Content` re-ran the recompute on every unrelated content
/// republish (e.g. `latest`/artwork enrichment updating every ~second), and each
/// re-run re-fetched the Random + Featured sources fresh, churning the hero's item
/// ids. That id churn tore down and rebuilt the hero's focusable views — and when
/// a rebuild landed during a tvOS focus transition (e.g. moving up to the tab bar)
/// the focus engine crashed sending `setToViewXFlippedScreenShot:` to the freed
/// view (`NSInvalidArgumentException`). Scoping the key to the real hero inputs
/// stops the needless re-rolls, so the set only changes on genuine, infrequent
/// updates. `Equatable` so SwiftUI restarts the task only on a real curation change.
struct HeroRecomputeKey: Equatable {
    let continueWatching: [HeroCandidateSignature]
    let watchlist: [HeroCandidateSignature]
    let recentlyAdded: [HeroCandidateSignature]
    let randomLibraries: [HeroRandomLibrary]
    let collectionLibraries: [AggregatedLibrary]
    let sources: [HeroSourceKind]
    let maxItems: Int
    let hideWatched: Bool
    /// What the viewer chose, separated from what the world supplied. See
    /// ``HeroConfigurationKey``.
    let configuration: HeroConfigurationKey
    let externalRefreshRevision: Int
    let identityIndexRevision: Int
    let requestContextID: String
    private(set) var freshnessRevision: Int
    let watchlistMembershipRevision: Int
    let disabledLibraryKeys: Set<String>
    let discoverySeeds: [HeroDiscoveryRequest.SeedIdentity]
    let awaitingLiveHome: Bool
    let availableOpener: HeroSourceKind?
    private(set) var openingSource: HeroSourceKind?

    func withFreshness(_ revision: Int) -> Self {
        var key = self
        key.freshnessRevision = sources.isEmpty ? 0 : revision
        return key
    }

    func openingKey(for source: HeroSourceKind) -> Self {
        var key = self
        key.openingSource = source
        return key
    }

    init(
        content: HomeViewModel.Content,
        settings: HeroSettings?,
        randomLibraries: [HeroRandomLibrary],
        externalRefreshRevision: Int = 0,
        identityIndexRevision: Int = 0,
        requestContextID: String = "",
        freshnessRevision: Int = 0,
        watchlistMembershipRevision: Int = 0,
        disabledLibraryKeys: Set<String> = [],
        discoveryUsesWatchlist: Bool = false,
        awaitingLiveHome: Bool = false,
        pendingHeroFeeds: Set<HomeRowKind> = [],
        language: String = "en"
    ) {
        let activeSources = settings?.isActive == true ? settings?.sources ?? [] : []
        self.availableOpener = settings.flatMap {
            HomeHeroLaunchPolicy.openingSource(for: $0, content: content, pending: pendingHeroFeeds,
                                               supportsDiscoveryOpener: discoveryUsesWatchlist)
        }
        self.sources = activeSources
        self.maxItems = activeSources.isEmpty ? 0 : settings?.maxItems ?? 0
        self.hideWatched = activeSources.isEmpty ? false : settings?.hideWatched ?? false
        self.configuration = HeroConfigurationKey(settings: settings, language: language)
        let includeSourceIDs = settings?.hideWatched == true
        self.continueWatching = activeSources.contains(.continueWatching)
            ? content.continueWatching.map {
                HeroCandidateSignature($0, includeSourceIDs: includeSourceIDs)
            }
            : []
        self.watchlist = activeSources.contains(.watchlist)
            ? content.watchlist.map {
                HeroCandidateSignature($0, includeSourceIDs: includeSourceIDs)
            }
            : []
        self.recentlyAdded = activeSources.contains(.recentlyAdded)
            ? content.latest.map {
                HeroCandidateSignature($0, includeSourceIDs: includeSourceIDs)
            }
            : []
        self.randomLibraries = activeSources.contains(.randomFromLibrary)
            ? randomLibraries
            : []
        self.collectionLibraries = activeSources.contains(.collection)
            ? content.libraries.filter { library in
                settings?.collections.contains { collection in
                    library.accountID == collection.accountID
                        && (collection.libraryID == nil || library.library.id == collection.libraryID)
                } == true
            } : []
        self.externalRefreshRevision = settings?.requiresExternalWatchHistory == true
            ? externalRefreshRevision : 0
        self.identityIndexRevision = settings?.requiresDiscoveryVerification == true
            ? identityIndexRevision : 0
        self.requestContextID = settings?.requiresDiscoveryVerification == true ? requestContextID : ""
        self.freshnessRevision = activeSources.isEmpty ? 0 : freshnessRevision
        self.watchlistMembershipRevision = activeSources.contains(.watchlist) ? watchlistMembershipRevision : 0
        self.disabledLibraryKeys = activeSources.isEmpty ? [] : disabledLibraryKeys
        discoverySeeds = discoveryUsesWatchlist && settings?.usesDiscoveryWatchlistSeeds == true
            ? HeroDiscoveryRequest(seeds: content.watchlist).seedIdentities : []
        self.awaitingLiveHome = activeSources == [.featured]
            ? false
            : awaitingLiveHome
    }

    // Finishing an unrelated shelf must not cancel discovery, artwork or metadata
    // already in flight for the first slide. Viewer and verification changes must.
    struct DiscoveryOpening: Equatable {
        let configuration: HeroConfigurationKey
        let disabledLibraryKeys: Set<String>
        let seeds: [HeroDiscoveryRequest.SeedIdentity]
        let identityIndexRevision: Int
        let externalRefreshRevision: Int
        let requestContextID: String
    }

    var discoveryOpening: DiscoveryOpening? {
        guard availableOpener == .featured else { return nil }
        return DiscoveryOpening(configuration: configuration, disabledLibraryKeys: disabledLibraryKeys,
                                seeds: discoverySeeds, identityIndexRevision: identityIndexRevision,
                                externalRefreshRevision: externalRefreshRevision, requestContextID: requestContextID)
    }

    /// Whether the loaded candidate set is still structurally valid while only
    /// external watch-history enrichment is being refreshed.
    func matchesIgnoringExternalRefresh(_ other: HeroRecomputeKey) -> Bool {
        continueWatching == other.continueWatching
            && watchlist == other.watchlist
            && recentlyAdded == other.recentlyAdded
            && randomLibraries == other.randomLibraries
            && collectionLibraries == other.collectionLibraries
            && sources == other.sources
            && maxItems == other.maxItems
            && hideWatched == other.hideWatched
            && configuration == other.configuration
            && identityIndexRevision == other.identityIndexRevision
            && requestContextID == other.requestContextID
            && freshnessRevision == other.freshnessRevision
            && watchlistMembershipRevision == other.watchlistMembershipRevision
            && disabledLibraryKeys == other.disabledLibraryKeys
            && discoverySeeds == other.discoverySeeds
            && awaitingLiveHome == other.awaitingLiveHome
            && availableOpener == other.availableOpener
            && openingSource == other.openingSource
    }

    /// Whether both keys describe the same hero *configuration* — see
    /// ``HeroConfigurationKey``. Content moving through an unchanged configuration
    /// keeps the loaded hero on screen; a configuration change retires it at once.
    func matchesConfiguration(_ other: HeroRecomputeKey) -> Bool {
        configuration == other.configuration && disabledLibraryKeys == other.disabledLibraryKeys
    }

    struct Lineup: Equatable {
        let configuration: HeroConfigurationKey
        let disabledLibraryKeys: Set<String>
        let opener: HeroSourceKind?
        let candidates: [HeroCandidateSignature]
        let watchlistMembershipRevision: Int

        func canRetain(for key: HeroRecomputeKey) -> Bool {
            // A higher-priority feed may have become available since the opening slide.
            if let opener, opener != key.availableOpener { return false }
            if opener == .continueWatching {
                return configuration == key.configuration && disabledLibraryKeys == key.disabledLibraryKeys
                    && key.continueWatching.starts(with: candidates)
            }
            return self == key.lineup(for: opener)
        }
    }

    var lineup: Lineup { lineup(for: openingSource) }

    // Only a provisional slide depends on its live feed. An unrelated refresh
    // must not invalidate the displayed lineup or the shelves around it.
    private func lineup(for opener: HeroSourceKind?) -> Lineup {
        let candidates: [HeroCandidateSignature] = switch opener {
        case .continueWatching: continueWatching
        case .recentlyAdded: recentlyAdded
        case .watchlist: watchlist
        case .featured, .randomFromLibrary, .collection, nil: []
        }
        return Lineup(
            configuration: configuration, disabledLibraryKeys: disabledLibraryKeys,
            opener: opener, candidates: candidates,
            watchlistMembershipRevision: opener == .watchlist ? watchlistMembershipRevision : 0
        )
    }

    func canRetainLineup(for other: HeroRecomputeKey) -> Bool {
        lineup.canRetain(for: other)
    }
}

struct HeroCandidateSignature: Equatable {
    let accountID: String?
    let id: String
    let isPlayed: Bool
    let hasBeenPlayed: Bool
    let resumePosition: TimeInterval?
    let playedPercentage: Double?
    let sourceIDs: [String]

    init(_ item: MediaItem, includeSourceIDs: Bool = true) {
        accountID = item.sourceAccountID
        id = item.id
        isPlayed = item.isPlayed
        hasBeenPlayed = item.hasBeenPlayed
        resumePosition = item.resumePosition
        playedPercentage = item.playedPercentage
        sourceIDs = includeSourceIDs ? item.sources.map(\.id).sorted() : []
    }
}

/// SwiftUI restarts a view's `.task(id:)` when it reappears even if its id did
/// not change. A NavigationStack push therefore must not be treated as a request
/// to fetch a fresh Random/Featured set; only a genuinely new curation input may
/// replace the completed hero.
enum HeroRecomputePolicy {
    static func shouldRun(
        key: HeroRecomputeKey,
        completedKey: HeroRecomputeKey?
    ) -> Bool {
        completedKey != key
    }
}

/// Resolves which hero items to render *this pass* from the retained runtime
/// snapshot, the current recompute key, and the already-loaded page content —
/// pulled out of `HomeView.body` so the (non-trivial) branching is unit-testable
/// in isolation, exactly like ``HomeHeroSlotState/resolve(isConfigured:hasItems:recomputeComplete:)``.
///
/// Priority:
/// 1. **A completed curation keeps rendering while the next one runs.** Home
///    re-curates for reasons the viewer never asked for — a silent
///    re-aggregation, a warmed identity index, a watch mutation, a share scan —
///    and a full re-curation takes seconds. Dropping back to the placeholder for
///    each of those is what made the hero look like it reloaded constantly, most
///    of all with several servers connected. So the loaded set stays on screen,
///    reconciled against the live watch overlays so a just-watched title still
///    drops out, and the fresh curation folds in when it lands (see
///    ``HeroLiveMerge``) rather than replacing what is showing.
///
///    The one thing that *does* retire it immediately is the viewer changing the
///    hero's own configuration — sources, size, Hide Watched, or the Random
///    library selection. That is a direct instruction, and it must be obeyed at
///    once rather than after a re-curation.
/// 2. Otherwise, last session's persisted hero paints instead of a skeleton, so a
///    launch looks like the app was never closed. It holds no Continue Watching
///    slides (see ``HeroCurationResult/durableItems``), because a resume position
///    restored from disk can offer to resume something already finished — the
///    same reason Home does not repaint its cached Continue Watching row. The
///    fresh curation folds into this seed rather than replacing it, so the slides
///    the viewer can already see do not move when it lands.
enum HomeHeroDisplayResolver {
    @MainActor
    static func resolve(
        runtime: HomeHeroRuntimeState,
        key: HeroRecomputeKey,
        settings: HeroSettings?,
        continueWatching: [MediaItem],
        watchlist: [MediaItem],
        recentlyAdded: [MediaItem] = [],
        curator: HeroCurator,
        sourceEligibility: HeroSourceEligibility = .unrestricted
    ) -> [MediaItem] {
        let watchMutations = runtime.durableWatchMutations + runtime.watchMutations
        let canReuseLoadedItems = runtime.completedLineup?.canRetain(for: key) == true
            && !runtime.items.isEmpty
        if canReuseLoadedItems {
            let reconciled = curator.reconcile(
                runtime.items,
                settings: settings,
                watchMutations: watchMutations,
                preservesLineup: settings?.style == .followsFocus,
                sourceEligibility: sourceEligibility
            )
            if !reconciled.isEmpty { return reconciled }
        }
        guard let settings,
              runtime.cachedKey == key.configuration,
              runtime.cachedDisabledLibraryKeys == key.disabledLibraryKeys,
              !runtime.cachedItems.isEmpty else {
            return []
        }
        return curator.reconcile(
            runtime.cachedItems,
            settings: settings,
            watchMutations: watchMutations,
            preservesLineup: settings.style == .followsFocus,
            sourceEligibility: sourceEligibility
        )
    }
}

#if os(tvOS)
/// Only adding or removing the stage changes row geometry. Pass through the
/// same row builders when a refresh changes the slides inside that stage.
private struct HomeShowcaseSlot<RowContent: View>: View {
    let home: FocusHeroHomeView<RowContent>
    let hideFeatured: () -> Bool

    var body: some View {
        var layout = home
        if layout.featuredHero != nil && hideFeatured() { layout.featuredHero = nil }
        return layout
    }
}
#endif

/// Keep both clock and request-status observation outside the loaded page.
private struct HomeHeroRefresh: View {
    let clock: HeroFreshnessRefreshDriver
    let key: HeroRecomputeKey
    let preparing: Bool
    let statusKey: () -> HeroStatusRefreshKey
    let refreshStatus: () async -> Void
    let refresh: (HeroRecomputeKey) async -> Void
    @State private var attemptedDiscovery: HeroRecomputeKey.DiscoveryOpening?

    var body: some View {
        let input = preparing ? nil : key.withFreshness(clock.revision)
        let opening = input?.discoveryOpening
        let full = opening == attemptedDiscovery || opening == nil ? input : nil
        let status = statusKey()
        Color.clear.frame(width: 0, height: 0)
            .task(id: opening) {
                guard let opening, opening != attemptedDiscovery, let input else { return }
                await refresh(input.openingKey(for: .featured))
                if !Task.isCancelled { attemptedDiscovery = opening }
            }
            .task(id: full) {
                if let full { await refresh(full) }
            }
            .task(id: status) {
                if status.isActive { await refreshStatus() }
            }
    }
}

/// Remote membership updates can arrive in bursts during startup. Keep their
/// invalidations off the focused row; local button intent stays immediate.
private struct HomeWatchlistRefreshObserver: View {
    let viewModel: HomeViewModel
    let refreshMembership: @MainActor () -> Void
    @Environment(\.mediaItemActionHandler) private var handler
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    @State private var revision: Int?

    var body: some View {
        Color.clear.frame(width: 0, height: 0)
            .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistDidChange)) { _ in
                membershipChanged()
                viewModel.scheduleDurableWatchlistRefresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistCacheDidLoad)) { _ in
                membershipChanged()
                viewModel.scheduleDurableWatchlistRefresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: .universalWatchlistLoadingProgressDidChange)) { _ in
                if handler?.isDurableWatchlistPresentationReady() == true,
                   handler?.durableWatchlistLoadingTargetCount() == nil {
                    membershipChanged()
                }
                viewModel.refreshWatchlistLoadingProgress()
            }
            .task(id: revision) {
                guard revision != nil else { return }
                do { try await viewModel.waitForHomeNavigationToSettle() } catch is CancellationError { return }
                catch { assertionFailure("Unexpected Home navigation error: \(error)"); return }
                revision = nil
                refreshMembership()
            }
    }

    private func membershipChanged() {
        if legacyTV { revision = (revision ?? 0) &+ 1 } else { refreshMembership() }
    }
}

/// Keeps Home current while the viewer sits on it: polls the share catalogs, and
/// reloads when a scan finishes.
///
/// Both halves are needed, and neither works alone. A media-share scan only
/// spawns when something *queries* the catalog, and Home queries once when it
/// loads — so an idle home screen never triggered a scan at all, and a download
/// that finished while the viewer sat there stayed invisible indefinitely, not
/// merely for the ten-minute throttle. `LibraryBrowseView` has reloaded on scan
/// completion for a while; Home never did either.
///
/// Polling is honest here rather than wasteful: an unchanged pass costs a
/// handful of directory listings and a few seconds of background work, and it
/// stops early on its own when nothing moved. The re-query is what spawns the
/// scan; the scanner's own throttle still decides whether a walk actually runs,
/// so this can't cause one to run more often than the interval allows.
///
/// Render-isolated for the same reason as the browse observer: scan and
/// enrichment progress mutate the status dictionary many times a second, and
/// observing that from Home's own body would rebuild every rail on each tick.
/// This view draws nothing, so the invalidation stops here.
///
/// Keyed on the newest completion across all shares rather than one id, since
/// Home aggregates every account.
struct HomeShareScanRefreshObserver: View {
    /// Marks the next Home visit stale without replacing the visible lineup.
    let onRefresh: () -> Void
    /// Preserves the scanner's delivery debounce while a hero trailer is playing.
    let isTrailerPlaying: Bool
    let isFrontmost: Bool
    /// Gives the shares a chance to notice new files. Deliberately separate from
    /// `onRefresh`: polling must cost no UI work, so this pokes the scanner and
    /// nothing else. Only a real change invalidates the next Home visit.
    let onPollShares: () -> Void

    @Environment(ShareScanStatusModel.self) private var status: ShareScanStatusModel?
    @Environment(\.scenePhase) private var scenePhase

    /// Slightly under the scanner's own throttle, so a poll is never the reason a
    /// walk is declined for being too soon.
    var pollInterval: Duration = .seconds(120)

    /// Updated by the ancestor's move handler, read only when deciding to refresh.
    /// A background view cannot receive the focused rails' move commands itself.
    let navigationActivity: HomeNavigationActivity

    /// A catalogue change awaiting delivery through the observer's debounce.
    @State private var hasPendingChange = false

    /// Whether a change time has been seen at all yet.
    ///
    /// The first non-nil observation is the shares telling us what is already on
    /// disk, not news — and Home's own load is fetching exactly that, right now.
    /// Treating it as a change made every cold launch run the whole 5-account
    /// fan-out a second time (measured at 11s of duplicated network and CPU).
    @State private var hasChangeBaseline = false

    @State private var nextPollAt: ContinuousClock.Instant?

    /// Invalidate the next visit after the observer's debounce. Foreground and
    /// surface-return refreshes belong to `ContentRefreshCoordinator`; this
    /// observer only reports changes the share scanner actually found.
    private func refreshIfSafe() {
        guard isFrontmost, scenePhase == .active else { return }
        guard hasPendingChange && isSafeToRefresh else { return }
        hasPendingChange = false
        onRefresh()
    }

    private var isSafeToRefresh: Bool {
        !isTrailerPlaying && navigationActivity.isIdle(for: Self.idleGrace)
    }

    /// The newest *change*, not the newest scan. A pass that found nothing must
    /// not move this, or Home reloads on every poll for no reason.
    private var latestChangeAt: Date? {
        status?.byShare.values.compactMap(\.lastChangeAt).max()
    }

    /// Only poll where there is something to poll. A viewer with no media share
    /// gets no timer at all — server-backed accounts report their own changes.
    private var hasShares: Bool { !(status?.byShare.isEmpty ?? true) }
    private var pollingEnabled: Bool { hasShares && isFrontmost && scenePhase == .active }

    private struct PollingState: Hashable {
        let enabled: Bool
        let trailerPlaying: Bool
    }

    /// Coalesces catalogue changes; delivery invalidates but never reloads Home.
    private static let idleGrace: Duration = .seconds(30)

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: latestChangeAt) { oldValue, newValue in
                guard newValue != nil, newValue != oldValue else { return }
                guard hasChangeBaseline else {
                    // First sighting: this is the state Home is loading anyway.
                    hasChangeBaseline = true
                    return
                }
                // Latched, not dropped. A change arriving while the viewer is
                // busy must not be discarded: `latestChangeAt` won't move again
                // until the *next* real change, and unchanged scans never move
                // it, so returning here left new content invisible indefinitely.
                hasPendingChange = true
                refreshIfSafe()
            }
            .onChange(of: scenePhase) { _, phase in
                // Share changes can land while the app is inactive. This only
                // flushes that pending catalog work; foreground content refresh
                // belongs to ContentRefreshCoordinator.
                if phase == .active { refreshIfSafe() }
            }
            .onChange(of: isFrontmost) { _, frontmost in
                if frontmost { refreshIfSafe() }
            }
            .task(id: PollingState(enabled: pollingEnabled, trailerPlaying: isTrailerPlaying)) {
                guard pollingEnabled else { return }
                while !Task.isCancelled {
                    // Retain the due time while covered: an overdue poll runs
                    // once on return, not repeatedly behind playback or 2m later.
                    let deadline = nextPollAt ?? .now.advanced(by: pollInterval)
                    nextPollAt = deadline
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    guard !Task.isCancelled, pollingEnabled else { return }
                    nextPollAt = .now.advanced(by: pollInterval)
                    // Re-querying starts a scan, not a visible Home reload.
                    onPollShares()
                    // Deliver anything that arrived while the viewer was busy.
                    refreshIfSafe()
                }
            }

            .accessibilityHidden(true)
    }
}

/// Home's Libraries row: tiles beside a pinned sidebar park where the first
/// tile opened, and focus is reported for a Home that follows it.
struct HomeLibrariesRow: View {
    let libraries: [AggregatedLibrary]
    var isPoster = false
    let onSelectLibrary: (MediaLibrary) -> Void
    var onFocused: ((AggregatedLibrary) -> Void)?
    var artworkSource: ((AggregatedLibrary) -> LibraryArtworkSource?)? = nil
    var title: Text = Text("Libraries")

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzRowTitleTightening) private var titleTightening
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.plozzPinnedSidebarActive) private var pinnedSidebarActive
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.plozzCardCaptionSettings) private var captions
    @Environment(\.plozzCardCaptionIsShowcase) private var isShowcase
    @Environment(\.mediaRowHeaderTrailingInset) private var pageTrailingInset
    @State private var viewportWidth: CGFloat = 0

    private var usesBorderlessSurface: Bool { focusStyle.usesSystemEffect || cardStyle == .borderless }
    private var leadingInset: CGFloat {
        metrics.cardRowLeadingPadding(PlozzTheme.Metrics.screenPadding, cardStyle: usesBorderlessSurface ? .borderless : .framed)
    }
    private var slotWidth: CGFloat {
        let style: CardStyle = usesBorderlessSurface ? .borderless : .framed
        if isPoster {
            return metrics.portraitRowSlotWidth(
                viewportWidth: viewportWidth, leadingInset: PlozzTheme.Metrics.screenPadding, cardStyle: style,
                showsCaption: captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase)
            )
        }
        return metrics.fittingLandscapeRow(
            viewportWidth: viewportWidth, leadingInset: PlozzTheme.Metrics.screenPadding,
            cardStyle: style, showsSeriesArtwork: false,
            showsCaption: captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase)
        ).cardSlotWidth(for: .landscape, cardStyle: style)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: metrics.sectionTitleSpacing - titleTightening) {
            title
                .accessibilityIdentifier("media-row-title")
                .font(PlozzRailTitle.font(sectionHeaderFontSize: metrics.sectionHeaderFontSize))
                .minimumScaleFactor(1)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .padding(.leading, PlozzTheme.Metrics.screenPadding + navigationContentInset)
                .modifier(PlozzRowTitlePosition())
            PinnedSidebarLeadingFade(
                isActive: pinnedSidebarActive,
                inset: navigationContentInset,
                verticalOverhang: metrics.railShadowClearance,
                cardPitch: slotWidth + metrics.cardSpacing
            ) {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: metrics.cardSpacing) {
                        ForEach(libraries) { aggregated in
                            LibraryCardView(
                                aggregated: aggregated,
                                subtitle: HomeView.librarySubtitle(for: aggregated, in: libraries),
                                railSlotWidth: slotWidth,
                                aspectRatio: isPoster ? 2 / 3 : 16 / 9,
                                action: { onSelectLibrary(aggregated.library) },
                                onFocusChange: { focused in
                                    if focused { onFocused?(aggregated) }
                                },
                                artworkSource: artworkSource?(aggregated)
                            )
                        }
                    }
                    .padding(.leading, leadingInset)
                    .padding(.trailing, max(pageTrailingInset, metrics.railShadowClearance))
                    // Reserve room *inside* the clip for the focused tile's lift +
                    // shadow. The negative outer padding cancels that room in layout, so
                    // the row's height and spacing are unchanged — only the clip grows.
                    .padding(.vertical, metrics.railShadowClearance)
                }
                .ignoresSafeArea(.container, edges: .trailing)
                .mediaRailViewportWidth($viewportWidth)
                .scrollClipDisabled()
                .padding(.top, metrics.railTopClearanceOffset)
                .padding(.bottom, metrics.railBottomClearanceOffset)
            }
        }
    }
}

/// A Home "Libraries" tile. Mirrors `PosterCardView`'s landscape (medium-card)
/// chrome exactly — same glass surface, media inset, corner radii and focus
/// lift — so a library tile sits flush with the Continue Watching / Latest cards
/// and with the loading skeleton (which renders the same medium card). This is
/// what makes a library's corner radius match every other card on Home.
///
/// Libraries frequently ship **no** artwork (notably Plex sections, which return
/// a bare gray box), so the empty state is a themed accent→surface gradient with
/// a large, low-contrast per-kind glyph rather than a flat fill — an imageless
/// library still reads as an intentional, on-brand tile.
struct LibraryCardView: View {
    let aggregated: AggregatedLibrary
    let subtitle: String   // l10n:content — library card subtitle from the server
    var railSlotWidth: CGFloat?
    var aspectRatio: CGFloat = 16 / 9
    /// When `true`, the card wears a subtle corner spinner — this library belongs
    /// to a media share that's currently scanning/enriching, so its contents and
    /// artwork are still filling in. Purely decorative (non-focusable).
    var isUpdating: Bool = false
    let action: () -> Void
    /// Fired when the tile gains or loses focus.
    var onFocusChange: ((Bool) -> Void)? = nil
    var artworkSource: LibraryArtworkSource? = nil

    @PlozzCardFocus private var isFocused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardCaptionSettings) private var captions
    @Environment(\.plozzCardCaptionIsShowcase) private var isShowcase
    /// Per-profile card presentation, so a Home "Libraries" tile switches between
    /// the framed glass card and the borderless "Posters" look with every other
    /// card on Home.
    @Environment(\.plozzCardStyle) private var cardStyle
    /// Per-profile focus treatment — with the outline off the tile keeps its
    /// resting surface on focus and grows/glistens instead (see
    /// `plozzCardFocusLift`).
    @Environment(\.plozzCardFocusStyle) private var focusStyle

    /// Whether the card's surface should read as focused: the glass lift is the
    /// framed card's focus outline, so it stays at rest when the outline is off —
    /// and the caption keeps its resting ink, since the lift's white plate is
    /// what dark text needed to stay legible.
    private var surfaceFocused: Bool { isFocused && focusStyle.drawsFocusOutline }
    private var slotWidth: CGFloat { railSlotWidth ?? metrics.landscapeCardSlotWidth }

    /// Title/subtitle colour, flipped to dark ink over a focused card's opaque
    /// "lift" surface — shared with every other card via `PlozzCardCaption` so the
    /// Libraries tile flips contrast on focus just like Continue Watching / Latest.
    private var titleColor: Color {
        PlozzCardCaption.titleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }
    private var subtitleColor: Color {
        PlozzCardCaption.subtitleColor(isFocused: surfaceFocused, reduceTransparency: reduceTransparency)
    }

    var body: some View {
        card.onPlozzCardFocusChange($isFocused) { focused in
            onFocusChange?(focused)
        }
    }

    @ViewBuilder
    private var card: some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            NativeArtworkPoster(
                width: max(1, slotWidth - metrics.borderlessCardSideMargin * 2),
                aspectRatio: aspectRatio,
                title: aggregated.library.title,
                subtitle: subtitle.isEmpty ? nil : subtitle,
                localizedTitle: aggregated.library.localizedTitle,
                placeholderSymbol: librarySymbol,
                placeholderTint: aggregated.library.imageURL == nil
                    ? ProviderBrandMark.brandTint(aggregated.providerKind) : nil,
                providerKind: aggregated.providerKind,
                mediaShareTransport: aggregated.transportKind,
                showsCaption: captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase),
                focus: $isFocused,
                action: action
            ) {
                LibraryCardArtwork(library: aggregated, source: artworkSource)
            }
        } else {
            customCard
        }
        #else
        customCard
        #endif
    }

    @ViewBuilder
    private var customCard: some View {
        switch cardStyle {
        case .framed:
            framedCard
        case .borderless:
            borderlessCard
        }
    }

    private var framedCard: some View {
        VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            artwork
                .frame(width: framedArtworkWidth, height: framedArtworkWidth / aspectRatio)
                // Keep fill-scaled artwork inside its inset rounded bounds.
                .clipShape(RoundedRectangle(cornerRadius: PlozzTheme.Metrics.mediumMediaCornerRadius, style: .continuous))
                .plozzMediaEdge(cornerRadius: PlozzTheme.Metrics.mediumMediaCornerRadius)

            if captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase) {
                framedCaption
            }
        }
        .padding(metrics.cardInset)
        .plozzGlassCard(cornerRadius: metrics.landscapeCardCornerRadius, isFocused: surfaceFocused)
        .plozzCardRasterize(reduceTransparency: reduceTransparency)
        .plozzRestingCardShadow(isFocused: isFocused)
        .plozzCardFocusLift(
            isFocused: isFocused,
            cornerRadius: metrics.landscapeCardCornerRadius,
            outlineScale: PlozzTheme.Metrics.mediumFocusedCardScale
        )
        .focusableCard(isFocused: $isFocused, cornerRadius: metrics.landscapeCardCornerRadius,
                       accessibilityLabel: aggregated.library.displayName(in: locale), accessibilityValue: subtitle,
                       action: action)
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    private var framedCaption: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: PlozzTheme.Spacing.small) {
                ProviderBrandMark(
                    provider: aggregated.providerKind, size: metrics.cardTitleFontSize,
                    mediaShareTransport: aggregated.transportKind
                )
                .environment(\.settingsRowIsFocused, surfaceFocused)
                .accessibilityHidden(true)
                PlozzMarqueeText(
                    text: aggregated.library.displayName,
                    font: .system(size: metrics.cardTitleFontSize, weight: .semibold),
                    color: titleColor,
                    inset: 0,
                    fadeWidth: metrics.landscapeCaptionInset * PlozzTheme.Metrics.marqueeFadeRatio,
                    isFocused: isFocused
                )
            }
            .padding(.horizontal, metrics.landscapeCaptionInset)
            PlozzMarqueeText(
                text: Text(subtitle.isEmpty ? " " : subtitle),
                font: .system(size: metrics.cardSubtitleFontSize),
                color: subtitleColor,
                inset: metrics.landscapeCaptionInset,
                isFocused: isFocused
            )
            .opacity(subtitle.isEmpty ? 0 : 1)
        }
        .padding(.bottom, metrics.landscapeCaptionInset)
        .frame(width: framedArtworkWidth, alignment: .leading)
    }

    private var framedArtworkWidth: CGFloat { max(1, slotWidth - 2 * metrics.cardInset) }

    /// The borderless ("Posters") Libraries tile: the library artwork with no glass
    /// surface, rounded at the outer radius, wearing the shared `plozzFocusHalo`
    /// focus ring and dropping its caption on focus — exactly like the borderless
    /// Continue Watching / Latest landscape cards, so a Libraries tile stays flush
    /// with them in either card style.
    private var borderlessCard: some View {
        let width = max(1, slotWidth - metrics.borderlessCardSideMargin * 2)
        let push = metrics.focusCaptionPush(for: focusStyle)
        return VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing + push) {
            Color.clear
                .aspectRatio(aspectRatio, contentMode: .fit)
                .frame(width: width)
                .overlay { artwork }
                .clipShape(RoundedRectangle(cornerRadius: metrics.landscapeCardCornerRadius, style: .continuous))
                .plozzMediaEdge(cornerRadius: metrics.landscapeCardCornerRadius)
                .plozzFocusHalo(
                    cornerRadius: metrics.landscapeCardCornerRadius,
                    focusScale: PlozzTheme.Metrics.mediumFocusedCardScale,
                    isFocused: isFocused
                )

            if captions.showsLabels(in: .homeLibraries, isShowcase: isShowcase) {
                BorderlessCardCaption(
                    title: aggregated.library.displayName,
                    subtitle: subtitle.isEmpty ? nil : subtitle,
                    horizontalInset: metrics.landscapeCaptionInset,
                    isFocused: isFocused,
                    providerKind: aggregated.providerKind,
                    mediaShareTransport: aggregated.transportKind
                )
                .frame(width: width)
                .offset(y: focusStyle.usesSystemEffect || isFocused ? 0 : -push)
            }
        }
        .padding(.horizontal, metrics.borderlessCardSideMargin)
        .focusableCard(isFocused: $isFocused, cornerRadius: metrics.landscapeCardCornerRadius,
                       accessibilityLabel: aggregated.library.displayName(in: locale), accessibilityValue: subtitle,
                       action: action)
        .compositingGroup()
        .plozzCardFocusTransition(isFocused: isFocused)
    }

    @ViewBuilder
    private var artwork: some View {
        LibraryCardArtwork(library: aggregated, source: artworkSource)
    }

    /// A per-kind SF Symbol for the empty-state watermark. Plex/Jellyfin map
    /// movie and TV sections to `.movie`/`.series`; music and other sections come
    /// through as `.folder`, so the default covers music libraries too.
    private var librarySymbol: String {
        switch aggregated.library.kind {
        case .movie: return "film.stack.fill"
        case .series: return "tv.fill"
        case .collection: return "rectangle.stack.fill"
        default: return "square.stack.3d.up.fill"
        }
    }
}

#if canImport(UIKit)
import UIKit

/// A probe view controller that walks up to its enclosing `UIScrollView` and
/// disables every pan gesture recognizer on it, killing Siri Remote
/// touch-surface (swipe) scrolling while leaving focus-driven auto-scroll and
/// `ScrollViewReader.scrollTo` intact (those move content via `setContentOffset`,
/// not the pan).
///
/// Why a `UIViewController` (via `viewDidLayoutSubviews`) rather than a
/// `UIViewRepresentable`: the representable's `updateUIView` only runs when
/// SwiftUI state changes, so a single `DispatchQueue.main.async` superview-walk
/// there can fire *before* the view is attached beneath the scroll view, find
/// nothing, and never retry. `viewDidLayoutSubviews` runs on every layout pass,
/// so it reliably finds the scroll view once attached AND re-asserts the disable
/// if SwiftUI ever re-enables it.
private struct ScrollPanDisabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> ScrollPanDisablerController {
        ScrollPanDisablerController()
    }

    func updateUIViewController(_ controller: ScrollPanDisablerController, context: Context) {}
}

private final class ScrollPanDisablerController: UIViewController {
    private weak var scrollView: UIScrollView?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        disablePan()
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        disablePan()
    }

    private func disablePan() {
        if let scrollView {
            apply(to: scrollView)
            return
        }

        // 1) Preferred: walk up the view hierarchy to the enclosing UIScrollView.
        var ancestor = view.superview
        while let current = ancestor {
            if let found = current as? UIScrollView {
                scrollView = found
                apply(to: found)
                return
            }
            ancestor = current.superview
        }

        // 2) Fallback (in case SwiftUI hosts this probe outside the scroll
        //    content's superview chain): find the vertical page scroll view under
        //    our window and disable it. We identify it as a scroll view whose
        //    content is taller than its bounds and NOT wider (so we never touch
        //    the horizontal card rows, whose contentSize.width exceeds bounds).
        guard let window = view.window else { return }
        if let found = Self.findVerticalScrollView(in: window) {
            scrollView = found
            apply(to: found)
        }
    }

    private func apply(to scrollView: UIScrollView) {
        scrollView.panGestureRecognizer.isEnabled = false
        for recognizer in scrollView.gestureRecognizers ?? [] where recognizer is UIPanGestureRecognizer {
            recognizer.isEnabled = false
        }
    }

    private static func findVerticalScrollView(in root: UIView) -> UIScrollView? {
        if let scrollView = root as? UIScrollView,
           scrollView.contentSize.height > scrollView.bounds.height + 1,
           scrollView.contentSize.width <= scrollView.bounds.width + 1 {
            return scrollView
        }
        for subview in root.subviews {
            if let match = findVerticalScrollView(in: subview) {
                return match
            }
        }
        return nil
    }
}

private struct HomeRowsRecedeModifier: ViewModifier {
    let active: Bool
    let model: HomeHeroRecedeModel
    let lift: CGFloat

    func body(content: Content) -> some View {
        content.modifier(HomeVerticalMotion(y: active && model.isReceded ? -lift : 0))
    }
}

#endif

#endif
