#if canImport(SwiftUI)
import SwiftUI
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
import EngineTransport
import FeatureHome
import FeatureHomeCore
import FeatureMusic
import FeaturePlayback
import MediaTransportCore
import MetadataKit
import FeatureSearch
import FeatureSettings
import FeatureProfiles
import RatingsService
import TraktService
import SeerService
import SimklService
import AniListService
import MALService
import LastFmService
import TopShelfKit

enum HomeTabRoot {
    case home
    case watchlist
    case upcoming
    case library(MediaLibrary)
    case allLibraries([AggregatedLibrary])
}

struct TVRowBrowser: View {
    @Environment(\.plozzMetrics) private var metrics
    let browser: HomeRowBrowseModel
    let spoilerSettings: SpoilerSettings
    let depth: DetailStackDepth
    let onSelect: (MediaItem) -> Void

    static func tagResults(
        _ tag: String, excluding subject: MediaItem,
        accounts: @escaping @MainActor () -> [ResolvedAccount], visibility: HomeLibraryVisibilityModel,
        identitySources: @escaping @Sendable (MediaItem) -> [MediaSourceRef],
        authorized: @escaping @MainActor () -> Bool
    ) -> HomeRowBrowseModel? {
        guard authorized() else { return nil }
        let owners = accounts()
        let disabled = visibility.visibility.disabledKeys
        return .tagged(tag, excluding: subject, accounts: owners, disabledKeys: disabled, identitySources: identitySources) {
            authorized() && visibility.visibility.disabledKeys == disabled && accounts().elementsEqual(owners) {
                $0.account.id == $1.account.id && $0.credentialRevision == $1.credentialRevision
                    && $0.plexHomeUserID == $1.plexHomeUserID && $0.provider.session.userID == $1.provider.session.userID
            }
        }
    }

    var body: some View {
        HomeRowBrowseView(
            model: browser,
            columns: browser.style == .landscape
                ? Array(metrics.posterColumns.prefix(max(1, metrics.posterColumns.count / 2)))
                : metrics.posterColumns
        ) { item in
            PosterCardView(
                item: item, style: browser.style == .landscape ? .landscape : .poster,
                spoilerSettings: spoilerSettings
            ) {
                onSelect(item)
            }
            .navigationEntryFocus(.content)
        }
        .tvListBrowsing(spoilers: spoilerSettings, select: onSelect)
        .onAppear { depth.pageAppeared(browser.id) }
        .onDisappear { depth.pageDismissed(browser.id) }
    }
}

private struct PlaylistDetailRoute: Hashable {
    let origin: VideoPlaylistPlaybackOrigin
}

struct HomeTab: View {
    private var navigationTitles = NavigationTitles()
    @State private var trailerOpening = YouTubeTrailerOpening()
    @State private var externalOpening = ExternalMediaOpening()
    @Environment(ProfilesModel.self) private var profilesModel: ProfilesModel?
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.detailPlaybackPreparationAllowed) private var playbackPreparationAllowed
    @Environment(LibraryPresentationSettingsModel.self) private var libraryPresentation
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.mediaItemActionHandler) private var mediaItemActionHandler
    @Environment(NavigationChromeModel.self) private var navigationChrome: NavigationChromeModel?
    var root: HomeTabRoot = .home
    let accounts: [ResolvedAccount]
    var upcomingAccounts: @MainActor () -> [ResolvedAccount] = { [] }
    var upcomingWatchlist: @MainActor () -> ([MediaItem], MediaAliasSnapshot) = { ([], .empty) }
    var refreshWatchlist: @MainActor () async -> Void = {}
    var isProfileAuthorized: @MainActor () -> Bool = { false }
    let configuredServerCount: Int
    var libraryPreferencesNamespace: String? = nil
    let detailSnapshotCache: DetailSnapshotCache
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    let networkFileResolver: any MediaTransportNetworkFileResolving
    let seer: SeerService
    let activeSeerrIdentity: SeerRequestIdentity
    let activeSeerrUserName: String?
    let confirmAdminRequest: Bool
    let homeVisibility: HomeLibraryVisibilityModel
    let homeLayoutStore: HomeLayoutStoring
    let homeContentStore: HomeContentStoring
    let heroSettings: HeroSettingsModel
    let heroBackground: HeroBackgroundSettingsModel
    let heroTrailerController: HeroTrailerController
    let onPollShares: () -> Void
    let heroRuntime: HomeHeroRuntimeState
    let navigationStyle: NavigationStyle

    private var requestActingName: String? {
        guard activeSeerrIdentity.userID != nil,
              !activeSeerrIdentity.requiresRelink(to: seer.serverIdentity) else {
            return nil
        }
        return activeSeerrUserName
    }
    let behavior: SubtitleBehavior
    let style: SubtitleStyle
    let playbackSettings: PlaybackSettings
    let subtitlePolicy: SubtitlePolicy
    let audioPolicy: AudioPolicy
    let seriesTrackStore: any SeriesTrackPreferenceStoring
    let spoilerSettings: SpoilerSettings
    let showDiagnostics: Bool
    let homePerfOverlayEnabled: Bool
    let themePalette: ThemePalette
    let ratingsProvider: any ExternalRatingsProviding
    let scrobbler: any TraktScrobbling
    let enqueueWatchMutation: (WatchMutation) -> Void
    let watchBridge: WatchOutboxBridge
    let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    var identityRevision: @Sendable () -> Int = { 0 }
    let pendingWatchMutations: @Sendable () async -> [WatchMutation]
    let appliedWatchRecency: @Sendable () async -> [String: AppliedResumeRecord]
    let onSubtitleStyleChanged: (SubtitleStyle) -> Void
    @Binding var playRequest: PlayRequest?
    @Binding var resumePrompt: PlaybackResumeIntent?
    @Binding var pendingPlaylistOrigin: VideoPlaylistPlaybackOrigin?
    @Binding var pendingPersonRoute: PersonRoute?
    @Binding var pendingTitleRoute: MediaItem?
    let isActiveTab: Bool
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV

    @State private var path = NavigationPath()
    @State private var heroRequestFailure: SeerRequestFailure?
    @State private var linkedPlaybackError: AppError?
    @State private var heroRequestConfirmation: LocalizedStringResource?
    let runtime: HomeTabRuntime
    @State private var detailViewModels = KeyedViewStateCache<DetailViewModelCacheKey, ItemDetailViewModel>()
    @State private var personViewModels = KeyedViewStateCache<String, PersonDetailViewModel>()
    @State private var detailStackDepth = DetailStackDepth()

    private func makeHeroTrailerResolver() -> HeroTrailerResolving {
        { item in
            await FastHeroTrailerResolver.resolve(
                item: item,
                identitySources: identitySources(item),
                providerForAccountID: { [accounts, isProfileAuthorized] in
                    isProfileAuthorized() ? resolveOptionalProvider($0, in: accounts) : nil
                },
                authenticatedHTTPResolver: authenticatedHTTPResolver, networkFileResolver: networkFileResolver
            )
        }
    }

    private func preservesHeroTrailerOnReturn(itemID: String) -> Bool {
        guard case .home = root else { return false }
        return isActiveTab && path.isEmpty && playRequest == nil && resumePrompt == nil
            && heroBackground.settings.homeTrailerPlaybackEnabled
            && heroRuntime.trailerReturnItemID.map {
                $0 == itemID || (
                    heroTrailerController.isShowing($0)
                        && heroTrailerController.isShowing(itemID)
                )
            } == true
    }

    @ViewBuilder
    private var rootContent: some View {
        switch root {
        case .home:
            homeRoot
        case .watchlist:
            watchlistRoot
        case .upcoming:
            UpcomingView(model: sharedHomeViewModel.upcoming, interval: UpcomingFeedLoader.window())
        case let .library(library):
            libraryBrowse(for: library, isNavigationRoot: true)
        case let .allLibraries(libraries):
            allLibrariesBrowse(libraries)
        }
    }

    private var upcomingScopeKey: String {
        UpcomingFeedLoader.scopeKey(
            profileID: profilesModel?.activeProfileID ?? runtime.scopeKey,
            accounts: upcomingAccounts(), requestIdentity: activeSeerrIdentity,
            connectionRevision: seer.connectionRevision, language: locale.identifier,
            regionCode: Locale.current.region?.identifier
        )
    }

    private struct UpcomingRefreshObserver: View {
        let home: HomeViewModel
        let scope: String
        let isActive: Bool
        let refresh: @MainActor () async -> Void

        var body: some View {
            Color.clear.frame(width: 0, height: 0)
                .task(id: "\(scope)|\(home.upcoming.refreshRevision)|\(isActive)") {
                    if isActive { await refresh() }
                }
        }
    }

    private func refreshUpcoming() async {
        let home = sharedHomeViewModel
        let revision = home.upcoming.refreshRevision
        let gate: StartupBackgroundWorkGate? = if case .home = root, legacyTV {
            runtime.startupWorkGate
        } else { nil }
        let scope = upcomingScopeKey
        let profileID = profilesModel?.activeProfileID
        let accounts = upcomingAccounts()
        let watchlist = upcomingWatchlist
        let region = Locale.current.region?.identifier
        let language = locale.identifier
        let identity = activeSeerrIdentity
        let cacheScope = UpcomingFeedLoader.scopeKey(
            profileID: profileID ?? runtime.scopeKey, accounts: accounts,
            requestIdentity: identity, connectionRevision: nil, language: language,
            regionCode: region, requestServerURL: seer.savedBaseURLString
        )
        let isCurrent: @MainActor @Sendable () -> Bool = {
            isProfileAuthorized() && profilesModel?.activeProfileID == profileID
                && upcomingScopeKey == scope
                && seer.requestIdentity == identity
        }
        await home.upcoming.refresh(
            scope: scope, namespace: libraryPreferencesNamespace, cacheScope: cacheScope,
            rehydrate: { mediaItemActionHandler?.rehydratePersistedArtwork($0) ?? $0 },
            isCurrent: isCurrent
        ) { progress in
            if let gate {
                await gate.waitUntilReleased()
                try await home.waitForHomeNavigationToSettle()
            }
            let (saved, aliases) = try await MainActor.run {
                try Task.checkCancellation()
                guard home.upcoming.refreshRevision == revision, isCurrent() else { throw CancellationError() }
                return watchlist()
            }
            return try await UpcomingFeedLoader.load(
                accounts: accounts, watchlist: saved, aliases: aliases, regionCode: region,
                interval: UpcomingFeedLoader.window(),
                requestedTitles: {
                    try await seer.personallyRequestedTitles(identity: identity, language: language)
                },
                isCurrent: isCurrent, onProgress: progress
            )
        }
    }

    private var sharedHomeViewModel: HomeViewModel {
        HomeTabRuntime.resolveHomeViewModel(
            box: runtime.homeViewModel,
            scopeKey: runtime.scopeKey,
            updateHomeCatalog: runtime.updateHomeCatalog,
            accounts: accounts,
            profileNamespace: libraryPreferencesNamespace,
            trackerWatchHistory: runtime.trackerWatchHistory,
            homeVisibility: homeVisibility,
            homeLayoutStore: homeLayoutStore,
            homeContentStore: homeContentStore,
            identitySources: identitySources,
            pendingWatchMutations: pendingWatchMutations,
            appliedWatchRecency: appliedWatchRecency,
            mediaItemActionHandler: mediaItemActionHandler,
            allowsHomeAccess: runtime.allowsHomeAccess,
            topShelf: runtime.topShelf,
            startupWorkGate: runtime.startupWorkGate,
            locale: locale
        )
    }

    private var homeRoot: some View {
            HomeView(
                viewModel: sharedHomeViewModel,
                visibility: homeVisibility,
                metadataLanguage: locale.identifier,
                spoilerSettings: spoilerSettings,
                heroSettings: heroSettings,
                heroBackground: heroBackground,
                heroTrailerController: heroTrailerController,
                onPollShares: onPollShares,
                heroIsFrontmost: isActiveTab && path.isEmpty
                    && playRequest == nil && resumePrompt == nil,
                heroRuntime: heroRuntime,
                heroDiscoveryProvider: makeHeroDiscoveryProvider(
                    accounts: accounts,
                    hideWatched: heroSettings.settings.hideWatched,
                    visibility: homeVisibility,
                    heroSettings: heroSettings,
                    identitySources: identitySources
                ),
                heroIdentityRevision: identityRevision,
                heroRequestIdentity: { seer.hasRequestIdentity(for: $0) },
                heroFeaturedStatusProvider: makeHeroFeaturedStatusProvider(
                    seer: seer
                ),
                heroRandomProvider: makeHeroRandomProvider(
                    accounts: accounts,
                    hideWatched: heroSettings.settings.hideWatched,
                    identitySources: identitySources
                ),
                heroWatchStateRefresher: makeHeroWatchStateRefresher(
                    accounts: accounts,
                    hideWatched: heroSettings.settings.hideWatched,
                    identitySources: identitySources
                ),
                heroMetadataEnricher: makeHeroMetadataEnricher(
                    accounts: accounts,
                    identitySources: identitySources,
                    ratingsProvider: ratingsProvider,
                    seer: seer,
                    hideWatched: !heroSettings.effectiveSettings.followsFocus
                        && heroSettings.effectiveSettings.hideWatched,
                    visibility: { [homeVisibility] in await homeVisibility.visibility },
                    allowsDiscovery: { [heroSettings] in await heroSettings.allowsDiscovery }
                ),
                heroTrailerResolver: makeHeroTrailerResolver(),
                homePerfOverlayEnabled: homePerfOverlayEnabled,
                seerConnected: seer.hasRequestDestination,
                onRequestItem: { item in
                    await requestFromHero(item)
                },
                onRequestAvailability: { await seer.requestAvailability(for: $0) },
                onRequestSeasonsItem: { item, seasons in
                    await requestFromHero(item, seasons: seasons)
                },
                navigationStyle: navigationStyle,
                onSelectItem: { selection in
                    let item = selection.item
                    let trailerItemID = selection.initialEpisode?.id ?? item.id
                    if heroBackground.settings.detailTrailerEnabled,
                       heroTrailerController.isShowing(trailerItemID) {
                        do {
                            let destination = try titleDetailViewModel(for: item, libraryOrigin: nil)
                            heroTrailerController.handoffToDetail(
                                itemID: trailerItemID,
                                destinationItemID: destination.state.value?.item.id
                            )
                        } catch {
                            PlozzLog.app.error("Could not prepare hero trailer detail handoff: \(String(describing: error))")
                        }
                    }
                    let handsOffTrailer = heroTrailerController.isClaimed(by: .detail, itemID: trailerItemID)
                        && heroTrailerController.isPlaying
                    #if os(tvOS)
                    DetailTransitionNavigation.prepare(
                        for: item,
                        preservingVideo: handsOffTrailer
                    )
                    #endif
                    if handsOffTrailer {
                        Task { @MainActor in
                            await heroTrailerController.captureHandoffFrame()
                        }
                    }
                    selection.open(in: $path) { navigate($0) }
                },
                onPlayItem: { requestPlay($0) },
                onSelectLibrary: { library in
                    path.append(library)
                },
                onBrowse: { $0.push(onto: $path, chrome: navigationChrome) },
                configuredServerCount: configuredServerCount,
                enabledServerCount: accounts.count
            )
            .id(runtime.scopeKey)
            .externalMediaOpeningFailures(externalOpening)
            .alert(
                heroRequestConfirmation == nil ? Text("Request Failed") : Text(verbatim: "Seerr"),
                isPresented: Binding(
                    get: { heroRequestFailure != nil || heroRequestConfirmation != nil },
                    set: { if !$0 { heroRequestFailure = nil; heroRequestConfirmation = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                if let confirmation = heroRequestConfirmation { Text(confirmation) }
                else if let failure = heroRequestFailure { Text(failure.userMessage) }
            }
    }

    private func requestFromHero(
        _ item: MediaItem,
        seasons: [Int]? = nil
    ) async -> MediaAvailabilityStatus? {
        let outcome = await seer.request(item, seasons: seasons, identity: activeSeerrIdentity)
        switch outcome {
        case let .successElsewhere(message):
            heroRequestConfirmation = message
            return nil
        case .failure(.cancelled):
            return nil
        case let .success(status):
            return status
        case let .failure(reason):
            heroRequestFailure = reason
            return nil
        }
    }

    private var watchlistRoot: some View {
        WatchlistBrowseView(
            viewModel: sharedHomeViewModel,
            visibility: homeVisibility.visibility,
            spoilerSettings: spoilerSettings,
            onSelect: { navigate($0) }
        )
        .task { await refreshWatchlist() }
    }

    @ViewBuilder
    private func libraryBrowse(for library: MediaLibrary, isNavigationRoot: Bool = false) -> some View {
        if let browse = try? resolveLibraryBrowse(
            for: library,
            in: accounts,
            identitySources: identitySources,
            identityRevision: identityRevision
        ) {
            LibraryBrowseView(
                viewModel: LibraryBrowseViewModel(
                    provider: browse.provider,
                    containerID: library.id,
                    containerKind: library.kind,
                    sourceAccountID: browse.sourceAccountID,
                    settingsNamespace: libraryPreferencesNamespace,
                    presentation: libraryPresentation,
                    pendingWatchMutations: pendingWatchMutations
                ),
                title: navigationTitles(
                    "\(browse.sourceAccountID ?? library.sourceAccountID ?? ""):\(library.id)",
                    default: library.displayName
                ),
                isNavigationRoot: isNavigationRoot,
                spoilerSettings: spoilerSettings,
                continueWatchingShowsSeriesArtwork: homeVisibility.continueWatchingUsesSeriesArtwork,
                continueWatchingLayout: homeVisibility.continueWatchingLayout,
                onSelect: {
                    navigate(
                        $0,
                        libraryOrigin: browse.sourceAccountID ?? library.sourceAccountID
                    )
                }
            )
        } else {
            MediaSourceUnavailableView()
        }
    }

    @ViewBuilder
    private func allLibrariesBrowse(_ libraries: [AggregatedLibrary]) -> some View {
        if let provider = resolveAllLibrariesBrowse(
            libraries: libraries,
            in: accounts,
            identitySources: identitySources,
            identityRevision: identityRevision
        ) {
            LibraryBrowseView(
                viewModel: LibraryBrowseViewModel(
                    provider: provider,
                    containerID: AllLibrariesBrowse.containerID,
                    containerKind: .unknown,
                    sortKeySuffix: AllLibrariesBrowse.sortKeySuffix,
                    sourceAccountID: nil,
                    settingsNamespace: libraryPreferencesNamespace,
                    presentation: libraryPresentation,
                    pendingWatchMutations: pendingWatchMutations
                ),
                title: navigationTitles(NavigationLibraryLayout.allLibrariesKey, default: Text(AllLibrariesBrowse.title)),
                isNavigationRoot: true,
                spoilerSettings: spoilerSettings,
                onSelect: { navigate($0) }
            )
        } else {
            ContentUnavailableView {
                Label {
                    Text(AllLibrariesBrowse.emptyTitle)
                } icon: {
                    Image(systemName: "square.stack.3d.up.slash")
                }
            } description: {
                Text(AllLibrariesBrowse.emptyMessage)
            }
        }
    }

    var body: some View {
        let _ = plozzPrintChanges { Self._printChanges() }
        let _ = PlozzBodyRate.tick("HomeTab")
        NavigationStack(path: $path) {
            rootContent
            .modifier(NavigationRailRootContentInset())
            .navigationDestination(for: HomeBrowseDestination.self) { destination in
                Group {
                    switch destination {
                    case let .row(browser):
                        TVRowBrowser(browser: browser, spoilerSettings: spoilerSettings, depth: detailStackDepth) {
                            navigate($0)
                        }
                    case .watchlist:
                        watchlistRoot
                    case .upcoming:
                        UpcomingView(model: sharedHomeViewModel.upcoming, interval: UpcomingFeedLoader.window())
                    }
                }
                .toolbar(.hidden, for: .tabBar)
                .environment(\.plozzTopNavigationScroll, nil)
            }
            .navigationDestination(for: MediaLibrary.self) { library in
                libraryBrowse(for: library)
            }
            .navigationDestination(for: MediaItem.self) { item in
                itemDetail(for: item, libraryOrigin: nil)
            }
            .onChange(of: pendingTitleRoute) { _, _ in consumePendingTitleRoute() }
            .background {
                UpcomingRefreshObserver(home: sharedHomeViewModel, scope: upcomingScopeKey,
                                        isActive: isActiveTab, refresh: refreshUpcoming)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, isActiveTab { sharedHomeViewModel.upcoming.refreshIfStale() }
            }
            .youTubeTrailerOpeningFailures(trailerOpening)
            .onChange(of: artworkPolicy.forArea(.topShelf).identity) { _, _ in
                if case .home = root { sharedHomeViewModel.publishCurrentContent() }
            }
            .onChange(of: showsContentRatings) { _, _ in
                if case .home = root { sharedHomeViewModel.publishCurrentContent() }
            }
            .onChange(of: isActiveTab, initial: true) { _, _ in consumePendingTitleRoute() }
            .onChange(of: pendingPersonRoute) { _, route in
                guard isActiveTab, let route else { return }
                pendingPersonRoute = nil
                path.append(route)
            }
            .navigationDestination(for: PersonRoute.self) { route in
                PersonDetailView(
                    person: route.person,
                    viewModel: personViewModels.value(
                        forKey: "person:\(route.person.id)#\(route.sourceAccountID ?? "")"
                    ) {
                        PersonDetailViewModel(
                            person: route.person,
                            // Person IDs are server-local. Falling back
                            // to the primary account can request
                            // another person's credits.
                            provider: route.sourceAccountID.flatMap {
                                resolveOptionalProvider($0, in: accounts)
                            },
                            otherProviders: accounts
                                .filter { $0.account.id != route.sourceAccountID }
                                .map(\.provider),
                            biographyProviders: [WikipediaPersonBiographyProvider()],
                            creditsProviders: PlayerCastCredits.providers,
                            artworkResolver: PlayerCastCredits.artworkResolver,
                            librarySources: identitySources
                        )
                    },
                    onSelectItem: { navigate($0, libraryOrigin: route.sourceAccountID) }
                )
            }
            .navigationDestination(for: LibraryDetailRoute.self) { route in
                if let scope = route.mediaLinkScope {
                    if runtime.pendingPlay.scope(for: runtime.scopeKey) == scope {
                        titleDetail(for: route.item, libraryOrigin: route.originAccountID, mediaLinkScope: scope)
                    } else {
                        MediaSourceUnavailableView()
                    }
                } else {
                    itemDetail(for: route.item, libraryOrigin: route.originAccountID)
                }
            }
            .navigationDestination(for: PlaylistDetailRoute.self) { route in
                titleDetail(
                    for: route.origin.item, libraryOrigin: route.origin.accountID,
                    playlistOrigin: route.origin
                )
            }
            .navigationDestination(for: EpisodeContextRoute.self) { route in
                if let model = try? detailViewModels.value(
                    forKey: DetailViewModelCacheKey(route),
                    {
                        try detailEnvironment.makeSeriesContextViewModel(
                            seriesID: route.seriesID,
                            seed: route.episode,
                            sourceAccountID: route.sourceAccountID,
                            originAccountID: route.originAccountID
                        )
                    })
                {
                    ItemDetailView(
                        viewModel: model,
                        spoilerSettings: spoilerSettings,
                        onPlay: { requestPlay($0) },
                        onSelectChild: { navigate($0, libraryOrigin: route.originAccountID) },
                        onNavigate: { navigate($0, asOwnSubject: $0.kind == .episode) },
                        onSelectPerson: { person, accountID in
                            path.append(PersonRoute(person: person, sourceAccountID: accountID))
                        },
                        onSelectTag: openTag,
                        stackDepth: detailStackDepth,
                        heroTrailerResolver: makeHeroTrailerResolver(),
                        preservesHeroTrailerOnDisappear: preservesHeroTrailerOnReturn,
                        seerConnected: seer.hasRequestDestination,
                        requestAvailabilityRefresh: { await seer.requestAvailability(for: $0) },
                        onRequestSeasons: { item, seasons in
                            let outcome = await seer.request(
                                item,
                                seasons: seasons,
                                identity: activeSeerrIdentity
                            )
                            return seerRequestResult(outcome, actingName: requestActingName)
                        },
                        requestActingName: requestActingName,
                        confirmAdminRequest: confirmAdminRequest
                    )
                    .externalMediaOpeningFailures(externalOpening)
                } else {
                    MediaSourceUnavailableView()
                }
            }
            .navigationDestination(for: HomeDetailSelection.self) { selection in
                titleDetail(for: selection.item, libraryOrigin: nil, initialEpisode: selection.initialEpisode)
            }
            .navigationDestination(for: SeasonContextRoute.self) { route in
                if let model = try? detailViewModels.value(
                    forKey: DetailViewModelCacheKey(route),
                    {
                        try detailEnvironment.makeSeriesContextViewModel(
                            seriesID: route.seriesID,
                            seed: route.season,
                            sourceAccountID: route.sourceAccountID,
                            originAccountID: route.originAccountID
                        )
                    })
                {
                    ItemDetailView(
                        viewModel: model,
                        spoilerSettings: spoilerSettings,
                        onPlay: { requestPlay($0) },
                        onSelectChild: { navigate($0, libraryOrigin: route.originAccountID) },
                        onNavigate: { navigate($0, asOwnSubject: $0.kind == .episode) },
                        onSelectPerson: { person, accountID in
                            path.append(PersonRoute(person: person, sourceAccountID: accountID))
                        },
                        onSelectTag: openTag,
                        stackDepth: detailStackDepth,
                        heroTrailerResolver: makeHeroTrailerResolver(),
                        preservesHeroTrailerOnDisappear: preservesHeroTrailerOnReturn,
                        initialSeasonID: route.season.id,
                        seerConnected: seer.hasRequestDestination,
                        requestAvailabilityRefresh: { await seer.requestAvailability(for: $0) },
                        onRequestSeasons: { item, seasons in
                            let outcome = await seer.request(
                                item,
                                seasons: seasons,
                                identity: activeSeerrIdentity
                            )
                            return seerRequestResult(outcome, actingName: requestActingName)
                        },
                        requestActingName: requestActingName,
                        confirmAdminRequest: confirmAdminRequest
                    )
                    .externalMediaOpeningFailures(externalOpening)
                } else {
                    MediaSourceUnavailableView()
                }
            }
            // Outside the NavigationStack this navigator reaches only the root, leaving
            // pushed pages unable to open Episode Info.
            .mediaItemNavigator { navigate($0, asOwnSubject: $0.kind == .episode) }
            .environment(\.detailPlaybackPreparationAllowed, playbackPreparationAllowed && isActiveTab)
        }
        .cinematicDetailNavigation(path: $path)
        .onChange(of: path) { _, _ in externalOpening.cancel() }
        .onChange(of: accounts.map(\.account.id)) { _, _ in externalOpening.cancel() }
        .onChange(of: isActiveTab) { _, active in if !active { externalOpening.cancel() } }
        .reportsNavigationDepth(path.count, to: navigationChrome)
        .background {
            DeepLinkPlayRouter(
                pendingPlay: runtime.pendingPlay,
                accounts: accounts,
                scopeKey: runtime.scopeKey,
                isActive: isActiveTab,
                mediaPresentationReady: runtime.mediaLinkPresentationReady,
                resolveMediaLink: runtime.resolveMediaLink,
                trailerPolicy: { heroBackground.settings.trailerSources },
                watchlistHandler: mediaItemActionHandler,
                onMediaBegin: {
                    playRequest = nil
                    resumePrompt = nil
                },
                onMediaResolved: { item, playback, request in
                    let queue = runtime.pendingPlay
                    let key = runtime.scopeKey
                    guard let scope = queue.scope(for: key) else { return }
                    withCinematicDetailNavigation(for: item) {
                        path.append(LibraryDetailRoute(item: item, originAccountID: item.sourceAccountID, mediaLinkScope: scope))
                    }
                    guard let playback else { return }
                    Task { @MainActor in
                        await Task.yield()
                        guard queue.allowsPresentation(request, scope: key) else { return }
                        if playback.isTrailer {
                            guard heroBackground.settings.trailerSources.allows(playback) else { return }
                            if playback.isYouTubeTrailer {
                                await trailerOpening.open(playback)
                                return
                            }
                        }
                        presentPlay(playback, linkAuthorization: { queue.allowsPresentation(request, scope: key) })
                    }
                },
                onResolved: { item, action in
                    if action == .details {
                        navigate(item, libraryOrigin: item.sourceAccountID)
                        return
                    }
                    #if os(tvOS)
                    DetailTransitionNavigation.suppressNextEntranceForPlayback()
                    #endif
                    navigate(item)
                    // tvOS can drop a cover presented while the navigation push
                    // underneath it is still settling.
                    Task { @MainActor in
                        await Task.yield()
                        requestPlay(item)
                    }
                }
            )
            ScreenshotRouter(
                director: runtime.screenshotDirector,
                accounts: accounts,
                isActive: isActiveTab,
                findSeerrMovie: { [seer] title in
                    try? await seer.search(title).first { $0.kind == .movie }
                },
                onHome: {
                    playRequest = nil
                    resumePrompt = nil
                    path = NavigationPath()
                },
                onPush: { path.append($0) },
                onPlay: { item, seconds in
                    let target = bestSourcePlayItem(
                        item, accounts: accounts, identitySources: identitySources
                    )
                    guard target.kind.needsPlaybackTargetResolution else {
                        resumePrompt = nil
                        playRequest = PlayRequest(item: target, startPosition: seconds)
                        return
                    }
                    Task { @MainActor in
                        guard let episode = await resolveSeriesNextUpEpisode(target) else { return }
                        resumePrompt = nil
                        playRequest = PlayRequest(
                            item: bestSourcePlayItem(
                                episode, accounts: accounts, identitySources: identitySources
                            ),
                            startPosition: seconds
                        )
                    }
                }
            )
        }
    }

    private struct ScreenshotRouter: View {
        let director: ScreenshotDirector
        let accounts: [ResolvedAccount]
        let isActive: Bool
        let findSeerrMovie: (String) async -> MediaItem?
        let onHome: () -> Void
        let onPush: (any Hashable) -> Void
        let onPlay: (MediaItem, Double) -> Void

        var body: some View {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .task(id: RouteRequest(
                    request: director.request,
                    isActive: isActive
                )) { await perform() }
        }

        private struct RouteRequest: Equatable {
            let request: ScreenshotDirector.Request?
            let isActive: Bool
        }

        private func perform() async {
            guard isActive else { return }
            guard let request = director.request else { return }
            let outcome = await reach(request)
            guard !Task.isCancelled, director.request == request else { return }
            director.finish(outcome)
            director.request = nil
        }

        private func reach(_ request: ScreenshotDirector.Request) async -> String {
            switch request {
            case .home:
                await popToRoot()

            case let .detail(title):
                guard let item = await find(title) else { return notFound }
                await popToRoot()
                onPush(route(for: item))

            case let .seerr(title):
                guard let item = await findSeerrMovie(title) else { return notFound }
                await popToRoot()
                onPush(route(for: item))

            case let .person(title, name):
                guard let item = await find(title) else { return notFound }
                await popToRoot()
                onPush(route(for: item))
                guard let person = await person(named: name, in: item) else { return notFound }
                await settlePush()
                onPush(PersonRoute(person: person, sourceAccountID: item.sourceAccountID))

            case let .library(name, sort):
                guard let library = await library(named: name) else { return notFound }
                applySort(sort)
                await popToRoot()
                onPush(library)

            case let .play(title, seconds, panel, pause, subtitles):
                guard let item = await find(title) else { return notFound }
                await popToRoot()
                PlayerScreenshotHook.pendingPanel =
                    panel.flatMap(PlayerScreenshotHook.Panel.init(rawValue:))
                ScreenshotSeed.pausesPlayback = pause
                ScreenshotSeed.pendingPlayerSeek = pause ? seconds : nil
                ScreenshotSeed.setSubtitleMode?(subtitles ? .all : .off)
                await settlePush()
                onPlay(item, seconds)

            case let .probe(title):
                var found: [String] = []
                for resolved in accounts {
                    guard let results = try? await resolved.provider.search(query: title, limit: 25)
                    else { continue }
                    found.append(contentsOf: results.map { "\($0.title) [\($0.kind.rawValue)]" })
                }
                return found.isEmpty ? notFound : found.joined(separator: "\n")
            }
            return ScreenshotDirector.Outcome.ok.rawValue
        }

        private var notFound: String { ScreenshotDirector.Outcome.notFound.rawValue }

        private func applySort(_ field: String?) {
            guard let field, let sortField = SortField(rawValue: field) else { return }
            let descriptor = SortDescriptor(
                field: sortField,
                direction: sortField == .name ? .ascending : .descending
            )
            guard let data = try? JSONEncoder().encode(descriptor) else { return }
            for kind in [MediaItemKind.movie, .series] {
                UserDefaults.standard.set(data, forKey: "LibraryBrowse.sort.\(kind.rawValue)")
            }
        }

        /// NavigationStack can coalesce a pop and push in one run loop turn into no change,
        /// leaving the previous capture on screen.
        private func popToRoot() async {
            onHome()
            await settlePush()
        }

        private func settlePush() async {
            try? await Task.sleep(for: .milliseconds(700))
        }

        private func route(for item: MediaItem) -> any Hashable {
            if item.kind == .episode, item.seriesID != nil {
                return EpisodeContextRoute(episode: item, originAccountID: nil)
            }
            if item.kind == .season, item.seriesID != nil {
                return SeasonContextRoute(season: item, originAccountID: nil)
            }
            return item
        }

        private func find(_ title: String) async -> MediaItem? {  // l10n:content — a media title from the server
            var fallback: MediaItem?
            for query in Self.queries(for: title) {
                for resolved in accounts {
                    guard let results = try? await resolved.provider.search(query: query, limit: 40),
                          !results.isEmpty
                    else { continue }
                    let tagged = results.map { $0.taggingSource(resolved.account.id) }
                    if let exact = tagged.first(where: {
                        $0.title.compare(title, options: .caseInsensitive) == .orderedSame
                    }) {
                        return exact
                    }
                    fallback = fallback ?? tagged.first
                }
            }
            return fallback
        }

        private static func queries(for title: String) -> [String] {  // l10n:content — a media title from the server
            let words = title.split(separator: " ").map(String.init)
            guard words.count > 1 else { return [title] }
            var seen = Set<String>()
            return (1...words.count)
                .reversed()
                .map { words.prefix($0).joined(separator: " ") }
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " :-,.")) }
                .filter { !$0.isEmpty && seen.insert($0).inserted }
        }

        private func person(named name: String, in item: MediaItem) async -> MediaPerson? {
            guard let provider = try? resolveProvider(item.sourceAccountID, in: accounts) else { return nil }
            let detailed = (try? await provider.item(id: item.id)) ?? item
            let cast = detailed.cast.isEmpty ? detailed.people : detailed.cast
            return cast.first {
                $0.name.compare(name, options: .caseInsensitive) == .orderedSame
            } ?? cast.first { $0.name.localizedCaseInsensitiveContains(name) }
        }

        private func library(named name: String?) async -> MediaLibrary? {
            for resolved in accounts {
                guard let libraries = try? await resolved.provider.libraries(),
                      !libraries.isEmpty
                else { continue }
                guard let name else { return libraries.first }
                if let match = libraries.first(where: {
                    $0.title.localizedCaseInsensitiveContains(name)
                }) {
                    return match
                }
            }
            return nil
        }
    }

    struct DeepLinkPlayRouter: View {
        let pendingPlay: PendingPlayRequest
        let accounts: [ResolvedAccount]
        let scopeKey: String
        let isActive: Bool
        var mediaPresentationReady = true
        var resolveMediaLink: @MainActor (MediaDeepLink, [ResolvedAccount], LibraryMatchScope) async throws -> [MediaItem] = { _, _, _ in
            throw AppError.notFound
        }
        var trailerPolicy: () -> TrailerSourcePolicy = { .off }
        var watchlistHandler: (any MediaItemActionHandling)?
        var onMediaBegin: () -> Void = {}
        var onMediaResolved: (MediaItem, MediaItem?, PendingPlayRequest.Request) -> Void = { _, _, _ in }
        let onResolved: (MediaItem, TopShelf.ItemReference.Action) -> Void
        @State private var failure: AppError?
        @State private var choice: Choice?

        private struct Choice {
            let request: PendingPlayRequest.Request
            let items: [MediaItem]
            let scope: String
        }

        private var currentChoice: Choice? {
            guard isActive, mediaPresentationReady, let choice, choice.scope == scopeKey,
                  pendingPlay.allowsPresentation(choice.request, scope: scopeKey) else { return nil }
            return choice
        }

        var body: some View {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                // A cold Top Shelf launch can deliver the link before providers
                // exist, so the task must retry when accounts arrive even if the
                // link is unchanged.
                .task(id: RouteRequest(
                    request: pendingPlay.request,
                    accountIDs: accounts.map(\.account.id),
                    scopeKey: scopeKey,
                    mediaScope: mediaPresentationReady && pendingPlay.request?.isMediaLink == true
                        ? pendingPlay.scope(for: scopeKey) : nil,
                    isActive: isActive
                )) { await route() }
                .confirmationDialog("Choose a title", isPresented: Binding(
                    get: { currentChoice != nil }, set: { if !$0 { choice = nil } }
                ), titleVisibility: .visible, presenting: currentChoice) { selection in
                    ForEach(selection.items.indices, id: \.self) { index in
                        let item = selection.items[index]
                        Button {
                            guard isActive, pendingPlay.allowsPresentation(selection.request, scope: selection.scope)
                            else { return }
                            pendingPlay.select(item, for: selection.request, scope: selection.scope)
                        } label: { choiceLabel(item) }
                    }
                    Button("Cancel", role: .cancel) {}
                }
                .alert(
                    "Unable to Open Title",
                    isPresented: Binding(
                        get: { failure != nil },
                        set: { if !$0 { failure = nil } }
                    ),
                    presenting: failure
                ) { _ in
                    Button("OK", role: .cancel) {}
                } message: { error in
                    Text(error.userMessage)
                }
        }

        private struct RouteRequest: Equatable {
            let request: PendingPlayRequest.Request?
            let accountIDs: [String]
            let scopeKey: String
            let mediaScope: PendingPlayRequest.Scope?
            let isActive: Bool
        }

        private func route() async {
            guard isActive, let request = pendingPlay.request else { return }
            guard !accounts.isEmpty else { return }

            choice = nil
            failure = nil
            do {
                switch request.destination {
                case .shelf(let reference):
                    let item = try await TopShelfItemResolver.resolve(reference, accounts: accounts)
                    try Task.checkCancellation()
                    guard pendingPlay.consume(request) else { return }
                    onResolved(item, reference.action)
                case .media(let link, let selection):
                    guard mediaPresentationReady, let scope = pendingPlay.beginMedia(request, scope: scopeKey) else { return }
                    onMediaBegin()
                    let libraries = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)),
                                                      disabledKeys: scope.hiddenLibraries)
                    let items = try await resolveMediaLink(link, accounts, libraries)
                        .filter { libraries.allows(accountID: $0.sourceAccountID, libraryID: $0.libraryID) }
                    try Task.checkCancellation()
                    guard pendingPlay.allowsPresentation(request, scope: scopeKey) else { return }
                    if selection == nil, items.count > 1 {
                        guard pendingPlay.consume(request) else { return }
                        choice = Choice(request: request, items: items, scope: scopeKey)
                        return
                    }
                    guard let match = items.first(where: { selection?.matches($0) ?? true }),
                          let account = accounts.first(where: { $0.account.id == match.sourceAccountID })
                    else { throw AppError.notFound }
                    let item = match.pinningMediaLinkSource(account.account.id)
                    var playback: MediaItem?
                    if link.play {
                        let target = try await HeroPlayTargetResolver.linkedPlaybackTarget(
                            for: item, provider: account.provider, scope: libraries
                        )
                        playback = target.pinningMediaLinkSource(account.account.id)
                    } else if link.videoAction == .trailer {
                        playback = try await VideoIntentAction.trailer(
                            for: item, provider: account.provider, scope: libraries, policy: trailerPolicy,
                            isCurrent: { pendingPlay.allowsPresentation(request, scope: scopeKey) }
                        )
                    }
                    try Task.checkCancellation()
                    guard pendingPlay.allowsPresentation(request, scope: scopeKey) else { return }
                    if link.videoAction == .addToWatchlist || link.videoAction == .removeFromWatchlist {
                        try VideoIntentAction.setWatchlist(link.videoAction == .addToWatchlist, item: item, handler: watchlistHandler)
                    }
                    guard pendingPlay.consume(request) else { return }
                    onMediaResolved(item, playback, request)
                }
            } catch {
                if case .media = request.destination,
                   !pendingPlay.allowsPresentation(request, scope: scopeKey) { return }
                guard !Task.isCancelled, !(error is CancellationError),
                      (error as? AppError) != .cancelled, pendingPlay.consume(request) else { return }
                PlozzLog.app.error("Unable to resolve a title link in the active account scope.")
                failure = error as? AppError ?? (request.isMediaLink ? .notFound : .unknown("Top Shelf item unavailable"))
            }
        }

        private func choiceLabel(_ item: MediaItem) -> Text {
            let server = accounts.first { $0.account.id == item.sourceAccountID }?.account.server.name
            let separator = Text(verbatim: " · ")
            var title = Text(verbatim: item.title)
            if let kind = item.kind.mediaLinkChoiceLabel { title = title + separator + Text(kind) }
            let details = [item.productionYear.map { String($0) }, item.edition, server]
                .compactMap { $0 }.joined(separator: " · ")
            return details.isEmpty ? title : title + separator + Text(verbatim: details)
        }
    }

    private func openTag(_ tag: String, subject: MediaItem) {
        let profile = profilesModel?.activeProfileID
        guard let browser = TVRowBrowser.tagResults(
            tag, excluding: subject, accounts: upcomingAccounts, visibility: homeVisibility,
            identitySources: identitySources, authorized: { [profilesModel, isProfileAuthorized] in
                isProfileAuthorized() && profilesModel?.activeProfileID == profile
            }
        ) else { return }
        HomeBrowseDestination.row(browser).push(onto: $path, chrome: navigationChrome)
    }

    private func navigate(
        _ item: MediaItem,
        libraryOrigin: String? = nil,
        asOwnSubject: Bool = false
    ) {
        withCinematicDetailNavigation(for: item) {
            if item.kind == .episode, asOwnSubject {
                path.append(item)
            } else if item.kind == .episode, item.seriesID != nil {
                path.append(EpisodeContextRoute(
                    episode: item,
                    originAccountID: libraryOrigin
                ))
            } else if item.kind == .season, item.seriesID != nil {
                path.append(SeasonContextRoute(
                    season: item,
                    originAccountID: libraryOrigin
                ))
            } else if let libraryOrigin {
                path.append(LibraryDetailRoute(item: item, originAccountID: libraryOrigin))
            } else {
                path.append(item)
            }
        }
    }

    private func consumePendingTitleRoute() {
        guard isActiveTab, let item = pendingTitleRoute else { return }
        pendingTitleRoute = nil
        withCinematicDetailNavigation(for: item) { path.append(item) }
    }

    @ViewBuilder
    private var detailEnvironment: DetailOpenEnvironment {
        let accounts = self.accounts
        let identitySources = self.identitySources
        let accountIDs = Set(accounts.map(\.account.id))
        let profileID = profilesModel?.activeProfileID
        let scope = LibraryMatchScope(accountIDs: accountIDs, disabledKeys: homeVisibility.visibility.disabledKeys)
        let libraryScope: @MainActor @Sendable () -> LibraryMatchScope? = { [profilesModel, isProfileAuthorized, homeVisibility] in
            guard isProfileAuthorized(), profilesModel?.activeProfileID == profileID else { return nil }
            return LibraryMatchScope(accountIDs: accountIDs, disabledKeys: homeVisibility.visibility.disabledKeys)
        }
        let seer = self.seer
        let runtime = self.runtime
        let metadataLanguage = locale.identifier
        return DetailOpenEnvironment(
            resolveProvider: { try resolveProvider($0, in: accounts) },
            resolveOptionalProvider: { resolveOptionalProvider($0, in: accounts) },
            identitySources: scope.scopedIndex(identitySources),
            crossServerSourceResolver: crossServerSourceResolver(in: accounts, identitySources: identitySources, libraryScope: libraryScope),
            continueWatchingSnapshot: { runtime.continueWatchingForDetail },
            ratingsProvider: ratingsProvider,
            metadataLanguage: metadataLanguage,
            localizedDetailMetadataResolver: {
                await DetailMetadataResolver.household.resolve($0, language: $1)
            },
            seasonOverviewLoader: {
                await DetailMetadataResolver.household.seasonOverviews(for: $0, season: $1, missing: $2, language: $3)
            },
            onlineTrailerResolver: { await DetailMetadataResolver.household.trailers(for: $0) },
            trailerSettings: heroBackground,
            discoveryStatusRefresh: { await seer.requestAvailability(for: $0) },
            loadSeasonEpisodeRoster: { await seer.seasonEpisodeRoster(for: $0, seasonNumber: $1) },
            makeRelatedTitlesLoader: {
                makeRelatedTitlesLoader(
                    in: accounts,
                    identitySources: identitySources,
                    libraryScope: libraryScope,
                    displayMode: $0
                )
            },
            snapshotCache: detailSnapshotCache
        )
    }

    @ViewBuilder
    private func itemDetail(for item: MediaItem, libraryOrigin: String?) -> some View {
        let provider = try? resolveProvider(libraryOrigin ?? item.sourceAccountID, in: accounts)
        if provider != nil, let route = CollectionBrowseRoute(
            item: item,
            fallbackAccountID: libraryOrigin ?? accounts.first?.account.id
        ), let collectionProvider = try? resolveProvider(route.accountID, in: accounts) {
            LibraryBrowseView(
                viewModel: LibraryBrowseViewModel(
                    provider: collectionProvider,
                    containerID: route.collectionID,
                    containerKind: route.kind,
                    sourceAccountID: route.accountID,
                    browseScope: route.kind == .playlist ? .playlistMembers : .collectionMembers,
                    settingsNamespace: libraryPreferencesNamespace
                ),
                title: Text(verbatim: route.title),
                spoilerSettings: spoilerSettings,
                onSelect: { navigate($0, libraryOrigin: route.accountID) },
                onSelectAtIndex: { item, origin in
                    if let origin {
                        path.append(PlaylistDetailRoute(origin: origin))
                    } else {
                        navigate(item, libraryOrigin: route.accountID)
                    }
                }
            )
        } else if let provider, let library = MediaFolderNavigation.library(
            for: item,
            providerKind: provider.kind,
            sourceAccountID: libraryOrigin ?? item.sourceAccountID ?? accounts.first?.account.id
        ) {
            MediaFolderBrowseView(
                library: library,
                provider: provider,
                spoilerSettings: spoilerSettings,
                onSelect: { navigate($0, libraryOrigin: library.sourceAccountID) }
            )
        } else {
            titleDetail(for: item, libraryOrigin: libraryOrigin)
        }
    }

    private func titleDetailViewModel(
        for item: MediaItem, libraryOrigin: String?
    ) throws -> ItemDetailViewModel {
        try detailViewModels.value(forKey: .title(for: item, libraryOrigin: libraryOrigin)) {
            try detailEnvironment.makeViewModel(for: item, libraryOrigin: libraryOrigin)
        }
    }

    @ViewBuilder
    private func titleDetail(
        for item: MediaItem, libraryOrigin: String?,
        initialEpisode: MediaItem? = nil,
        playlistOrigin: VideoPlaylistPlaybackOrigin? = nil, mediaLinkScope: PendingPlayRequest.Scope? = nil
    ) -> some View {
        let detailSeed = if mediaLinkScope != nil, item.kind == .season, let seriesID = item.seriesID {
            SeriesEpisodeEntry.seriesSeed(from: item, seriesID: seriesID, sourceAccountID: item.sourceAccountID)
        } else { item }
        if let model = try? titleDetailViewModel(for: detailSeed, libraryOrigin: libraryOrigin) {
            ItemDetailView(
                viewModel: model,
                spoilerSettings: spoilerSettings,
                onPlay: { target in
                    if let scope = mediaLinkScope, target.explicitSourceSelection {
                        playLinkedDetail(target.retainingLinkedLibrary(from: item), scope: scope)
                    } else {
                        requestPlay(target, playlistOrigin: playlistOrigin)
                    }
                },
                onSelectChild: { navigate($0, libraryOrigin: libraryOrigin) },
                onNavigate: { navigate($0, asOwnSubject: $0.kind == .episode) },
                onSelectPerson: { person, accountID in
                    path.append(PersonRoute(person: person, sourceAccountID: accountID))
                },
                onSelectTag: openTag,
                stackDepth: detailStackDepth,
                heroTrailerResolver: makeHeroTrailerResolver(),
                preservesHeroTrailerOnDisappear: preservesHeroTrailerOnReturn,
                initialSeasonID: detailSeed.seasonID,
                initialEpisode: initialEpisode,
                linkedPlaybackItem: mediaLinkScope != nil ? item : nil,
                seerConnected: seer.hasRequestDestination,
                onRequest: { item in
                    let outcome = await seer.request(item, identity: activeSeerrIdentity)
                    return seerRequestResult(outcome, actingName: requestActingName)
                },
                requestAvailabilityRefresh: { await seer.requestAvailability(for: $0) },
                onRequestSeasons: { item, seasons in
                    let outcome = await seer.request(
                        item,
                        seasons: seasons,
                        identity: activeSeerrIdentity
                    )
                    return seerRequestResult(outcome, actingName: requestActingName)
                },
                requestActingName: requestActingName,
                confirmAdminRequest: confirmAdminRequest
            )
            .externalMediaOpeningFailures(externalOpening)
            .alert("Unable to Open Title", isPresented: Binding(
                get: { linkedPlaybackError != nil }, set: { if !$0 { linkedPlaybackError = nil } }
            ), presenting: linkedPlaybackError) { _ in Button("OK", role: .cancel) {} } message: { Text($0.userMessage) }
        } else {
            MediaSourceUnavailableView()
        }
    }

    private func playLinkedDetail(_ item: MediaItem, scope: PendingPlayRequest.Scope) {
        let queue = runtime.pendingPlay
        let key = runtime.scopeKey
        let isCurrent = { @MainActor in queue.scope(for: key) == scope }
        guard isCurrent(), let source = accounts.first(where: { $0.account.id == item.sourceAccountID }) else { return }
        let libraries = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: scope.hiddenLibraries)
        Task { @MainActor in
            do {
                let target = try await HeroPlayTargetResolver.linkedPlaybackTarget(for: item, provider: source.provider, scope: libraries)
                guard !Task.isCancelled, isCurrent() else { return }
                presentPlay(target.pinningMediaLinkSource(source.account.id), linkAuthorization: isCurrent)
            } catch {
                if !Task.isCancelled, isCurrent() { linkedPlaybackError = error as? AppError ?? .notFound }
            }
        }
    }

    private func requestPlay(
        _ item: MediaItem, playlistOrigin: VideoPlaylistPlaybackOrigin? = nil
    ) {
        guard !item.isTrailer || heroBackground.settings.trailerSources.allows(item) else {
            PlozzLog.app.info("Trailer action suppressed by profile settings")
            return
        }
        if item.isYouTubeTrailer {
            Task { await trailerOpening.open(item) }
            return
        }
        let origin = playlistOrigin?.containsSelection(item) == true ? playlistOrigin : nil
        let target = origin == nil
            ? bestSourcePlayItem(item, accounts: accounts, identitySources: identitySources)
            : item
        if target.kind.needsPlaybackTargetResolution {
            Task { @MainActor in
                if let episode = await resolveSeriesNextUpEpisode(target) {
                    presentPlay(
                        bestSourcePlayItem(
                            episode,
                            accounts: accounts,
                            identitySources: identitySources
                        )
                    )
                } else {
                    navigate(target)
                }
            }
            return
        }
        presentPlay(target, playlistOrigin: origin)
    }

    private func presentPlay(
        _ target: MediaItem, playlistOrigin: VideoPlaylistPlaybackOrigin? = nil,
        linkAuthorization: (@MainActor () -> Bool)? = nil
    ) {
        if target.opensExternalSource {
            do {
                let provider = try resolveProvider(target.sourceAccountID, in: accounts)
                let profileID = profilesModel?.activeProfileID
                Task {
                    await externalOpening.open(target, provider: provider) {
                        profilesModel?.activeProfileID == profileID && isProfileAuthorized()
                            && linkAuthorization?() != false
                    }
                }
            } catch {
                externalOpening.failed = true
            }
            return
        }
        let intent = PlaybackResumeIntent(target, linkAuthorization: linkAuthorization)
        guard intent.isAuthorized else { return }
        pendingPlaylistOrigin = playlistOrigin
        intent.present(settings: playbackSettings, playRequest: $playRequest, resumePrompt: $resumePrompt) {
            playlistOrigin.flatMap { origin in
                guard let provider = try? resolveProvider(origin.accountID, in: accounts) else { return nil }
                return VideoPlaylistPlaybackContext(origin: origin, provider: provider)
            }
        }
        if resumePrompt != nil {
            HandoffDiagnostics.emit(
                "tap RESUME_PROMPT item=\(target.id) provider=\(target.sourceAccountID ?? "nil")"
            )
        } else if let request = playRequest {
            pendingPlaylistOrigin = nil
            HandoffDiagnostics.emit(
                "tap PLAY trace=\(request.traceID.uuidString.prefix(8)) item=\(target.id) "
                    + "provider=\(target.sourceAccountID ?? "nil")"
            )
        }
    }

    private func resolveSeriesNextUpEpisode(_ series: MediaItem) async -> MediaItem? {
        guard let provider = try? resolveProvider(series.sourceAccountID, in: accounts) else { return nil }
        return await HeroPlayTargetResolver.playbackTarget(
            for: series,
            provider: provider
        )
    }
}
#endif
