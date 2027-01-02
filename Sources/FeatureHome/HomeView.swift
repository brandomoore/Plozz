#if canImport(SwiftUI)
import Observation
import SwiftUI
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import HeroUI
import MetadataKit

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

    // Navigation closures can change even when retained shelf cards compare equal.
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
    private let configuredServerCount: Int
    private let enabledServerCount: Int

    private var heroSettings: HeroSettingsModel?

    private var carouselSettings: HeroSettings? {
        guard let settings = heroSettings?.effectiveSettings else { return nil }
        #if os(tvOS)
        if settings.style == .followsFocus { return nil }
        #endif
        return settings
    }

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
    private let onPollShares: () -> Void
    @State private var featuredTrailers = FeaturedTrailerCoordinator()
    private let heroTrailerResolver: HeroTrailerResolving
    private let heroIsFrontmost: Bool
    private let heroCurator: HeroCurator
    private let heroFeaturedProvider: FeaturedContentProviding
    private let heroDiscoveryProvider: HeroDiscoveryContentProviding?
    private let heroIdentityRevision: @Sendable () -> Int
    private let heroRequestIdentity: @MainActor (MediaItem) -> Bool
    /// Refreshing request status must not trigger another full curation.
    private let heroFeaturedStatusProvider: HeroFeaturedStatusProviding
    private let heroRandomProvider: RandomLibraryContentProviding
    private let heroArtworkProvider: HeroArtworkProviding
    private let heroArtworkValidator: HeroArtworkValidating
    private let heroWatchStateRefresher: @Sendable ([MediaItem]) async -> [MediaItem]
    private let heroMetadataEnricher: @Sendable ([MediaItem]) async -> [MediaItem]
    private let homePerfOverlayEnabled: Bool
    @State private var perfSampler = HomePerfSampler()
    private let heroSeerConnected: Bool
    private let onRequestItem: ((MediaItem) async -> MediaAvailabilityStatus?)?
    private let onRequestAvailability: ((MediaItem) async -> MediaRequestAvailability?)?
    private let onRequestSeasonsItem: ((MediaItem, [Int]) async -> MediaAvailabilityStatus?)?
    private let navigationStyle: NavigationStyle

    private let heroRuntime: HomeHeroRuntimeState

    @State private var heroRecedeModel = HomeHeroRecedeModel()
    @State private var watchlistIntentRevision = 0

    private static let recedeAnimationDuration = HomeHeroRecedeModel.animationDuration

    private static let recedeScrollThreshold: CGFloat = 120

    @Namespace private var heroFocusScope

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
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
                // Detail pushes temporarily clear the inset, not the viewer's
                // chosen navigation style.
                navigationStyle == .rail ? Edge.Set.trailing : []
            )
            let watchlistedKeys = Set(content.watchlist.map {
                HomeHeroView.watchlistKey(accountID: $0.sourceAccountID, itemID: $0.id)
            })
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
                                // A resting thumb can pan the page
                                // independently of native focus.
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
                                } else if heroSlotState == .placeholder {
                                    // Cached rows can arrive before curation. Reserve the final hero height.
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
                                    // Server unavailability
                                    // doesn't make a durable
                                    // watchlist empty.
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
                                            UpcomingHomeRow(title: presentation.choice.displayName, releases: releases, model: viewModel.upcoming,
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
                                .padding(.top, heroLayoutActive
                                    ? -Self.heroRowOverlap
                                    : PlozzTheme.Metrics.screenVerticalPadding)
                                .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
                                .focusSection()
                                .modifier(
                                    HomeRowsRecedeModifier(
                                        active: heroLayoutActive,
                                        model: heroRecedeModel,
                                        lift: Self.recedeRowLift
                                    )
                                )
                            }
                            // The preferred default and the rows need a
                            // common focus scope.
                            .focusScope(heroFocusScope)
                        }
                        .scrollClipDisabled()
                        .scrollsTopNavigation { heroRecedeModel.isReceded = false }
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
                        .ignoresSafeArea(.container, edges: ignoredScrollEdges)
                    }
                }
            }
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

    private static let heroRowOverlap: CGFloat = HomeHeroLayout.rowOverlap

    private static let recedeRowLift: CGFloat = 110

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
            return membershipIsReady ? handler.isWatchlisted(subject) : nil
        }
    }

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
           key.openingSource != nil || key.awaitingLiveHome || configured.sources.contains(where: {
               $0 == .randomFromLibrary || $0 == .featured || $0 == .collection
           }),
           let source = key.availableOpener, key.opening == nil || key.openingSource == source {
            let opening = HomeHeroLaunchPolicy.openingSettings(configured, source: source)
            await curateHero(content: content, randomLibraries: randomLibraries, settings: opening,
                             key: key.openingKey(for: source), seedMatchesConfiguration: seedMatchesConfiguration)
            guard !Task.isCancelled, sourceScope == heroRuntime.scopeRevision else { return }
        }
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

        // An input can arrive mid-request. Defer the refresh, never navigation.
        func canContinue(includeInitialDelay: Bool = false) async -> Bool {
            if refreshingLineup {
                do { try await viewModel.waitForHomeNavigationToSettle(includeInitialDelay: includeInitialDelay) }
                catch is CancellationError { return false }
                catch { assertionFailure("Unexpected Home navigation error: \(error)"); return false }
            }
            return !Task.isCancelled && sourceScope == heroRuntime.scopeRevision
        }

        // Coalesce replacements, never the first usable slide.
        let coalesceLaunch = legacyTV && settings.style == .heroShowcase && heroRuntime.completedKey == nil
        guard await canContinue(includeInitialDelay: coalesceLaunch) else { return }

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
        let cachedFeatured = seedMatchesConfiguration
            ? HeroDiscoveryStatus.attributedFeaturedCandidates(
                heroRuntime.cachedItems, sources: settings.discoverySources
            )
            : []
        // An unrelated refresh must not redraw Random.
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
            // A transient empty network result cannot invalidate a good launch
            // snapshot.
            heroRuntime.completedKey = key
            let elapsedMS = Int(Date().timeIntervalSince(started) * 1_000)
            PlozzLog.boot("HomeHero.curate KEEP-CACHED ms=\(elapsedMS)")
            return
        }
        let enriched = await heroCurator.enrichingLineup(result, enrich: enrich)
        guard await canContinue() else { return }
        let stableItems = heroCurator.reconcile(
            heroCurator.deduplicating(enriched), settings: settings,
            watchMutations: durableWatchMutations + heroRuntime.watchMutations,
            preservesLineup: settings.style == .followsFocus
        )
        if let source = key.openingSource {
            guard !stableItems.isEmpty else { return }
            heroRuntime.items = stableItems
            heroRuntime.completedKey = key
            HandoffDiagnostics.emit("HOME_HERO opener=\(source.rawValue) ms=\(Int(Date().timeIntervalSince(started) * 1_000))")
            return
        }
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
        // Continue Watching is volatile and must not become tomorrow's cached hero.
        let durablePool = heroRuntime.candidatePool.durable()
        if durablePool.isEmpty, freshIsAuthoritative {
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

    private static let featuredRefreshInterval: Duration = .seconds(30)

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
        if let notice = contentNotice {
            result.insert((
                FocusHeroRow(id: "home-notice", itemIDs: [], leadItem: nil, hasFocusableControls: true),
                .notice(notice)
            ), at: 0)
        }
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
                title: presentation.choice.displayName, releases: releases, model: viewModel.upcoming,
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

    private func posterStyle(_ style: HomeRowStyle) -> PosterCardView.Style {
        switch style {
        case .poster: return .poster
        case .landscape: return .landscape
        }
    }

    private func cardStyle(_ style: LibrarySection.Style) -> PosterCardView.Style {
        switch style {
        case .poster: return .poster
        case .landscape: return .landscape
        }
    }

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

#if os(tvOS)
/// Replacing a slide doesn't change row geometry. Adding or removing the stage does.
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

private struct HomeHeroRefresh: View {
    let clock: HeroFreshnessRefreshDriver
    let key: HeroRecomputeKey
    let preparing: Bool
    let statusKey: () -> HeroStatusRefreshKey
    let refreshStatus: () async -> Void
    let refresh: (HeroRecomputeKey) async -> Void
    @State private var attemptedOpening: HeroRecomputeKey.Opening?

    var body: some View {
        let input = preparing ? nil : key.withFreshness(clock.revision)
        let opening = input?.opening
        let full = opening == attemptedOpening || opening == nil ? input : nil
        let status = statusKey()
        Color.clear.frame(width: 0, height: 0)
            .task(id: opening) {
                guard let opening, opening != attemptedOpening, let input, let source = input.availableOpener else { return }
                await refresh(input.openingKey(for: source))
                if !Task.isCancelled { attemptedOpening = opening }
            }
            .task(id: full) {
                if let full { await refresh(full) }
            }
            .task(id: status) {
                if status.isActive { await refreshStatus() }
            }
    }
}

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

struct HomeShareScanRefreshObserver: View {
    let onRefresh: () -> Void
    let isTrailerPlaying: Bool
    let isFrontmost: Bool
    let onPollShares: () -> Void

    @Environment(ShareScanStatusModel.self) private var status: ShareScanStatusModel?
    @Environment(\.scenePhase) private var scenePhase

    var pollInterval: Duration = .seconds(120)

    let navigationActivity: HomeNavigationActivity

    @State private var hasPendingChange = false

    /// The first scan establishes the baseline rather than announcing a change.
    @State private var hasChangeBaseline = false

    @State private var nextPollAt: ContinuousClock.Instant?

    private func refreshIfSafe() {
        guard isFrontmost, scenePhase == .active else { return }
        guard hasPendingChange && isSafeToRefresh else { return }
        hasPendingChange = false
        onRefresh()
    }

    private var isSafeToRefresh: Bool {
        !isTrailerPlaying && navigationActivity.isIdle(for: Self.idleGrace)
    }

    /// A scan without changes must not invalidate Home.
    private var latestChangeAt: Date? {
        status?.byShare.values.compactMap(\.lastChangeAt).max()
    }

    private var hasShares: Bool { !(status?.byShare.isEmpty ?? true) }
    private var pollingEnabled: Bool { hasShares && isFrontmost && scenePhase == .active }

    private struct PollingState: Hashable {
        let enabled: Bool
        let trailerPlaying: Bool
    }

    private static let idleGrace: Duration = .seconds(30)

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: latestChangeAt) { oldValue, newValue in
                guard newValue != nil, newValue != oldValue else { return }
                guard hasChangeBaseline else {
                    hasChangeBaseline = true
                    return
                }
                // Keep changes that arrive during interaction. They may not be
                // announced again.
                hasPendingChange = true
                refreshIfSafe()
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { refreshIfSafe() }
            }
            .onChange(of: isFrontmost) { _, frontmost in
                if frontmost { refreshIfSafe() }
            }
            .task(id: PollingState(enabled: pollingEnabled, trailerPlaying: isTrailerPlaying)) {
                guard pollingEnabled else { return }
                while !Task.isCancelled {
                    // Retain the deadline while covered so an overdue poll runs
                    // only once on return.
                    let deadline = nextPollAt ?? .now.advanced(by: pollInterval)
                    nextPollAt = deadline
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    guard !Task.isCancelled, pollingEnabled else { return }
                    nextPollAt = .now.advanced(by: pollInterval)
                    onPollShares()
                    refreshIfSafe()
                }
            }

            .accessibilityHidden(true)
    }
}

#if canImport(UIKit)
import UIKit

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

        var ancestor = view.superview
        while let current = ancestor {
            if let found = current as? UIScrollView {
                scrollView = found
                apply(to: found)
                return
            }
            ancestor = current.superview
        }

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
