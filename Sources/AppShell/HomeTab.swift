#if canImport(SwiftUI)
import SwiftUI
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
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

/// What a ``HomeTab`` stack is rooted at.
///
/// The rail promotes libraries to **top-level destinations**, so a library grid has
/// to be a stack root (chrome visible, nothing to go Back to) rather than a page
/// pushed on top of Home. Rather than duplicate the ~500 lines of detail/person/
/// episode destinations, `HomeTab` takes its root as data: everything below the
/// root — navigation, playback, deep links, the cross-server picker — is shared
/// verbatim, so a library opened from Home and one opened from the rail can never
/// drift apart.
enum HomeTabRoot {
    case home
    case watchlist
    case upcoming
    /// One library's grid.
    case library(MediaLibrary)
    /// The combined grid over every browsable library the profile can see.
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

/// Home tab with its own navigation stack: Home → Library (paged) → Detail and
/// full-screen player presentation. Every destination resolves its provider from
/// the tapped item/library's `sourceAccountID`.
struct HomeTab: View {
    private var navigationTitles = NavigationTitles()
    @State private var trailerOpening = YouTubeTrailerOpening()
    @State private var externalOpening = ExternalMediaOpening()
    @Environment(ProfilesModel.self) private var profilesModel: ProfilesModel?
    /// The app's effective language, injected by `AppLanguageScope`. Read here
    /// only to hand to the Top Shelf publisher: that snapshot crosses into
    /// another process, so its titles have to be resolved on this side.
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.detailPlaybackPreparationAllowed) private var playbackPreparationAllowed
    @Environment(LibraryPresentationSettingsModel.self) private var libraryPresentation
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.mediaItemActionHandler) private var mediaItemActionHandler
    /// Custom navigation observes this stack's depth to step aside on pushed pages.
    @Environment(NavigationChromeModel.self) private var navigationChrome: NavigationChromeModel?
    /// What this stack is rooted at: `.home` for the Home destination, a library
    /// for one of the rail's library slots.
    var root: HomeTabRoot = .home
    let accounts: [ResolvedAccount]
    var upcomingAccounts: @MainActor () -> [ResolvedAccount] = { [] }
    var upcomingWatchlist: @MainActor () -> [MediaItem] = { [] }
    var refreshWatchlist: @MainActor () async -> Void = {}
    var isProfileAuthorized: @MainActor () -> Bool = { false }
    /// Every server added to the device, regardless of what this profile has
    /// switched on. Home needs it to tell "no servers yet" from "all off".
    let configuredServerCount: Int
    var libraryPreferencesNamespace: String? = nil
    /// Detail-snapshot cache scoped to the active content identity, threaded from
    /// `MainTabView` so revisit paints never cross a profile/account/credential.
    let detailSnapshotCache: DetailSnapshotCache
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    /// Seerr discovery service backing the hero's featured content seam.
    let seer: SeerService
    /// The active profile's complete Seerr request identity. A server-bound user
    /// stays distinct from both admin and a legacy/mismatched mapping.
    let activeSeerrIdentity: SeerRequestIdentity
    /// Display name of the active profile's linked Seerr user, for the pre-press
    /// "Request as <name>" label. `nil` when requesting as admin.
    let activeSeerrUserName: String?
    /// Whether an unmapped (admin) request should confirm first — true in a
    /// multi-profile household.
    let confirmAdminRequest: Bool
    let homeVisibility: HomeLibraryVisibilityModel
    let homeLayoutStore: HomeLayoutStoring
    /// Per-profile Home snapshot store (stable-row paint + fresh volatile rows).
    /// Same lifecycle as `homeLayoutStore`.
    let homeContentStore: HomeContentStoring
    /// Per-profile hero carousel settings driving the Home featured section.
    let heroSettings: HeroSettingsModel
    let heroBackground: HeroBackgroundSettingsModel
    let heroTrailerController: HeroTrailerController
    /// Lets Home poke the media shares while the viewer sits on it.
    let onPollShares: () -> Void
    let heroRuntime: HomeHeroRuntimeState
    /// App-wide navigation style, so the carousel's left-edge focus behaviour
    /// (escape to sidebar vs. wrap) matches the surrounding chrome.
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
    /// Whether the on-device Home performance HUD is shown (Settings ▸ Diagnostics).
    let homePerfOverlayEnabled: Bool
    let themePalette: ThemePalette
    let ratingsProvider: any ExternalRatingsProviding
    let scrobbler: any TraktScrobbling
    let enqueueWatchMutation: (WatchMutation) -> Void
    let watchBridge: WatchOutboxBridge
    let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    /// The identity index's publish counter, handed to the cross-server browse so a
    /// running merge re-folds when the index grows. Defaulted so previews/tests can
    /// omit it.
    var identityRevision: @Sendable () -> Int = { 0 }
    /// Snapshot of the durable outbox's not-yet-confirmed plays, folded into the
    /// Continue Watching row so a reload reflects in-app plays the servers haven't
    /// recorded yet (r8-cw-outbox-patch).
    let pendingWatchMutations: @Sendable () async -> [WatchMutation]
    /// Recently-applied in-progress resume writes, folded into the Continue Watching
    /// row so a server's drain-time timestamp inflation can't re-float a stale play
    /// (h2-cw-clamp).
    let appliedWatchRecency: @Sendable () async -> [String: AppliedResumeRecord]
    /// Persist an in-player subtitle-appearance edit to the profile store.
    let onSubtitleStyleChanged: (SubtitleStyle) -> Void
    /// The video player is hosted on the root `TabView` (see `MainTabView`), not
    /// inside this tab's navigation stack — a `fullScreenCover` attached inside a
    /// stack presents unreliably (it only appears after a stray Back press, which
    /// is why "play from a media-share folder" only fired once you backed out to
    /// Home). These bindings drive that root-level host.
    @Binding var playRequest: PlayRequest?
    @Binding var resumePrompt: PlaybackResumeIntent?
    @Binding var pendingPlaylistOrigin: VideoPlaylistPlaybackOrigin?
    /// A person page raised by the in-player Cast card, to push once the player
    /// has closed. Non-nil only while THIS tab is the one on screen, so the two
    /// tabs that observe it can never both push the same page.
    @Binding var pendingPersonRoute: PersonRoute?
    /// A title raised by the in-player Cast card, pushed once the player has
    /// closed. Non-nil only while THIS tab is on screen — see the person route.
    @Binding var pendingTitleRoute: MediaItem?
    /// Whether this tab is the one on screen.
    ///
    /// Replaces a tab-gated `Binding(get:set:)` that used to be synthesised per
    /// evaluation. That binding was non-comparable — SwiftUI cannot prove two
    /// closure-backed bindings equal — so it could never skip this view's body,
    /// and a device capture showed exactly that: `_pendingPersonRoute,
    /// _pendingTitleRoute changed` reported 1,399 times with no `@self`, i.e. the
    /// view value was never rebuilt yet the body re-ran anyway, dragging Home and
    /// any pushed detail page with it at display refresh rate.
    ///
    /// A `Bool` and a plain `@State` binding are both comparable, so an unchanged
    /// pass is now genuinely skippable. The tab gate moves into the handlers,
    /// which is where it was always doing its real work: only the visible tab may
    /// consume a pending route, so the hidden one never pushes the same page.
    let isActiveTab: Bool
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV

    @State private var path = NavigationPath()
    @State private var heroRequestFailure: SeerRequestFailure?
    @State private var linkedPlaybackError: AppError?
    @State private var heroRequestConfirmation: LocalizedStringResource?
    /// Handles owned above the tab so tab re-hosting cannot destroy them.
    let runtime: HomeTabRuntime
    /// Detail view models, kept across `navigationDestination` re-evaluations.
    /// Those closures re-run on every render pass while their page is on the
    /// stack, and `ItemDetailView` keeps only the first value in `@State` — so
    /// building one inline meant constructing and discarding a view model (and
    /// re-resolving the item's cross-server sources) several times per push.
    @State private var detailViewModels = KeyedViewStateCache<DetailViewModelCacheKey, ItemDetailViewModel>()
    /// Person view models, cached for the same reason as `detailViewModels`: the
    /// destination closure re-runs on every render pass, so building one inline
    /// constructs and discards a model (and re-issues its credits fetch) on each.
    @State private var personViewModels = KeyedViewStateCache<String, PersonDetailViewModel>()
    /// Lets a detail page tell whether a child page is pushed on top of it.
    /// See `DetailStackDepth`.
    @State private var detailStackDepth = DetailStackDepth()

    /// Resolves only a FAST hero trailer: a real local/server extra from any
    /// cross-server copy. Online YouTube ids are deliberately rejected on Home.
    private func makeHeroTrailerResolver() -> HeroTrailerResolving {
        { item in
            await FastHeroTrailerResolver.resolve(
                item: item,
                identitySources: identitySources(item),
                providerForAccountID: {
                    resolveOptionalProvider($0, in: accounts)
                },
                authenticatedHTTPResolver: authenticatedHTTPResolver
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

    /// The stack's root screen, chosen by ``root``. Home, Watchlist, one library's
    /// grid, or the combined grid over every library all sit under the same set of
    /// pushed destinations below.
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

    /// A change in watchlist interests should restart the feed, not rebuild the navigation stack.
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
            let saved = try await MainActor.run {
                try Task.checkCancellation()
                guard home.upcoming.refreshRevision == revision, isCurrent() else { throw CancellationError() }
                return watchlist()
            }
            return try await UpcomingFeedLoader.load(
                accounts: accounts, watchlist: saved, regionCode: region,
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
                    // "More Info" opens the detail for the item the user selected —
                    // NOT a play-time best-source retarget. Retargeting here can hop
                    // to a bad cross-server twin (a mis-indexed same-kind source that
                    // survives the kind filter because the episode split-guard is
                    // inactive), opening an unrelated title. The detail page owns its
                    // own multi-server source resolution (crossServerSourceResolver +
                    // server picker), so best-source selection still happens there and
                    // at play time (requestPlay).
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
                    // Frame capture must not delay navigation. The shared router
                    // suppresses native motion only for an opted-in zoom.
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

    /// One library's paged grid. Shared by the pushed `MediaLibrary` destination
    /// and by the stack root, so a library looks and behaves the
    /// same however it was opened.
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

    /// The combined "All Libraries" grid. Falls back to an unavailable state if no
    /// source resolves (every account signed out mid-flight), which is the only way
    /// the aggregate can end up with nothing to page.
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
                    // The aggregate ignores the container id (each source carries its
                    // own), but the kind still keys the remembered sort — so this grid
                    // gets its own key rather than sharing one with real libraries.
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
                // Home/Search rows: cross-server-merged, so the detail picker
                // defaults to the smart best version (no library origin).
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
                // Raised by the in-player Cast card and pushed once the player
                // has gone. Cleared immediately so the same person can be
                // opened again later — and so the other tab, which watches the
                // same value, never sees it.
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
                            // The person's own source, never the cross-server
                            // aggregate: credits are answered with that server's
                            // own person id, and a bare id isn't unique across
                            // servers.
                            // `resolveOptionalProvider`, never
                            // `resolveProvider`: the latter falls back to the
                            // primary account, which sent Jellyfin and share
                            // person ids to Plex and got nothing back. No
                            // account means no credits, not wrong credits.
                            provider: route.sourceAccountID.flatMap {
                                resolveOptionalProvider($0, in: accounts)
                            },
                            // Every OTHER signed-in server, asked by name because
                            // person ids don't cross servers. Empty for the
                            // single-server case, where this stays one request.
                            otherProviders: accounts
                                .filter { $0.account.id != route.sourceAccountID }
                                .map(\.provider),
                            // Only reached when no server stored a biography.
                            // Wikipedia needs no key or account, so this rung
                            // works for every user out of the box.
                            biographyProviders: [WikipediaPersonBiographyProvider()],
                            // The same ladder the in-player Cast card uses, and
                            // for the same reason: without it this page can only
                            // answer with what the viewer already owns, which is
                            // not what "known for" means.
                            //
                            // TMDb leads where a key is available — it alone
                            // knows how prominent a person was in a title rather
                            // than only how famous the title is. Wikidata and
                            // TVmaze are keyless and carry the rest.
                            creditsProviders: PlayerCastCredits.providers,
                            // Artwork only, applied after ranking. Never a
                            // ranking input: letting the source with the best
                            // artwork reach further down the row was measured
                            // making the order worse.
                            artworkResolver: PlayerCastCredits.artworkResolver,
                            // So a credit the viewer owns isn't marked absent:
                            // a server's person query only returns titles whose
                            // own People list names the person, and a series
                            // records its main cast rather than a guest voice
                            // part — so owned shows arrive from TMDb flagged
                            // `.unknown` with nothing else able to tell.
                            librarySources: identitySources
                        )
                    },
                    onSelectItem: { navigate($0, libraryOrigin: route.sourceAccountID) }
                )
            }
            .navigationDestination(for: LibraryDetailRoute.self) { route in
                // Opened from a library tile: default detail + playback to THAT
                // library's server (the picker still lets the user switch).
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
            // Installed *inside* the stack, after the destinations, so pushed
            // pages inherit it too. Applied outside the `NavigationStack` it only
            // reaches the root content — "Episode Info" worked on Continue
            // Watching and was silently dropped in every pushed detail page.
            .mediaItemNavigator { navigate($0, asOwnSubject: $0.kind == .episode) }
            .environment(\.detailPlaybackPreparationAllowed, playbackPreparationAllowed && isActiveTab)
        }
        .cinematicDetailNavigation(path: $path)
        .onChange(of: path) { _, _ in externalOpening.cancel() }
        .onChange(of: accounts.map(\.account.id)) { _, _ in externalOpening.cancel() }
        .onChange(of: isActiveTab) { _, active in if !active { externalOpening.cancel() } }
        // All pushed pages, including Home row browsers, share this path so
        // custom chrome and Back agree about whether Home is still the root.
        .reportsNavigationDepth(path.count, to: navigationChrome)
        // The deep-link watcher lives in its own leaf view. Reading the pending
        // id in *this* body subscribed the whole tab to it, and every publish
        // re-ran `HomeTab.body` — 1,619 times in 50s on device while the id
        // never left `nil` — rebuilding the navigation stack and every pushed
        // destination's view model each pass, until the watchdog killed the app.
        // The leaf reads it and renders nothing, so the invalidation is free.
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
                // Open the title's page, then start it. Playing straight from the
                // shelf left the viewer on Home the moment they backed out — the
                // title they had just been watching nowhere in sight, and no way
                // to reach its episodes or its description without finding it
                // again. Pushing first means Back lands somewhere that makes
                // sense, and costs nothing on the way in: the player is presented
                // over the stack, so the page is simply already there underneath.
                onResolved: { item, action in
                    if action == .details {
                        navigate(item, libraryOrigin: item.sourceAccountID)
                        return
                    }
                    #if os(tvOS)
                    DetailTransitionNavigation.suppressNextEntranceForPlayback()
                    #endif
                    navigate(item)
                    // Next runloop turn, so the push is committed before the
                    // player is presented over it. Presenting into a navigation
                    // change that is still settling drops the cover on tvOS.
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
                onHome: {
                    // The player is presented over the stack, not pushed onto
                    // it, so emptying the path leaves it up — and every request
                    // after a `play` then photographs the still-running video.
                    playRequest = nil
                    resumePrompt = nil
                    path = NavigationPath()
                },
                onPush: { path.append($0) },
                // Straight to the player, NOT through `requestPlay`: an item
                // with progress can raise the Resume/Start Over prompt, and a
                // capture of the player is then a capture of that alert.
                //
                // A series still has to be resolved to an episode first. Series
                // and seasons are containers with no media of their own, so
                // handing one to the player answers "Can't play this right now"
                // — which is exactly what a shot of a show's player looked like
                // until this went through the same next-up resolver Play uses.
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

    /// Performs the capture rig's screen requests. A leaf for the same reason as
    /// ``DeepLinkPlayRouter``: reading the request in `HomeTab.body` would
    /// subscribe the whole tab to it, so every request would rebuild the
    /// navigation stack and every pushed page.
    ///
    /// Each request is resolved by *searching the real library* for the named
    /// title and pushing the value a tap would have pushed, so the resulting
    /// screen is the same one a person would reach — only reached by name
    /// instead of by counting remote presses.
    private struct ScreenshotRouter: View {
        let director: ScreenshotDirector
        let accounts: [ResolvedAccount]
        let isActive: Bool
        let onHome: () -> Void
        let onPush: (any Hashable) -> Void
        let onPlay: (MediaItem, Double) -> Void

        var body: some View {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                // Active state is part of identity so a request that arrived while
                // this tab was hidden runs when the tab becomes visible.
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
            // Clearing the task's identity before awaiting cancels network-backed lookups.
            let outcome = await reach(request)
            guard !Task.isCancelled, director.request == request else { return }
            director.finish(outcome)
            director.request = nil
        }

        /// Reaches the requested screen and answers with what the capture script
        /// should see in the ack. Returns text rather than an enum so a probe can
        /// answer with the titles it found; every other request answers `ok` or
        /// `notFound`.
        private func reach(_ request: ScreenshotDirector.Request) async -> String {
            switch request {
            case .home:
                await popToRoot()

            case let .detail(title):
                guard let item = await find(title) else { return notFound }
                await popToRoot()
                onPush(route(for: item))

            case let .person(title, name):
                guard let item = await find(title) else { return notFound }
                await popToRoot()
                onPush(route(for: item))
                // The cast list belongs to the *detail* page's fetch, so read
                // the person off the item's own credits rather than waiting on
                // the page to render one.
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
                // Set before the play so the player finds it already waiting;
                // the player is built by the request below.
                PlayerScreenshotHook.pendingPanel =
                    panel.flatMap(PlayerScreenshotHook.Panel.init(rawValue:))
                ScreenshotSeed.pausesPlayback = pause
                ScreenshotSeed.pendingPlayerSeek = pause ? seconds : nil
                // The subtitle track is picked while the player loads, so the
                // mode has to be settled *and observed* before the request goes
                // out — hence the settle. Setting it in the same turn as
                // `onPlay` handed the player the previous shot's value.
                ScreenshotSeed.setSubtitleMode?(subtitles ? .all : .off)
                await settlePush()
                // Starting partway in is what puts real progress in the scrubber
                // and real artwork behind the overlay — a shot taken at 0:00 is a
                // black frame under a full-width empty bar.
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

        /// Points the library grid at a named ``SortField`` before it opens.
        ///
        /// The browse view model reads its sort from `UserDefaults` when it is
        /// built, so setting the key here takes effect on the push that follows.
        /// Left alone when no sort is asked for, so a run never quietly
        /// rearranges a library that was opened by hand.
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

        /// Empties the stack and lets the pop finish.
        ///
        /// Resetting the path and appending to it in the same runloop turn nets
        /// out to no change at all as far as `NavigationStack` is concerned: the
        /// second capture run photographed the *first* title four times over,
        /// because every later request popped and pushed within one turn and the
        /// stack never noticed it had been asked to go anywhere. Separating them
        /// by a turn — and giving the pop transition time to land — is what makes
        /// each request actually move the stack.
        private func popToRoot() async {
            onHome()
            await settlePush()
        }

        private func settlePush() async {
            try? await Task.sleep(for: .milliseconds(700))
        }

        /// The value `navigate` would append for `item` — kept in step with it
        /// so a captured page is the page a tap opens, not a near neighbour.
        private func route(for item: MediaItem) -> any Hashable {
            if item.kind == .episode, item.seriesID != nil {
                return EpisodeContextRoute(episode: item, originAccountID: nil)
            }
            if item.kind == .season, item.seriesID != nil {
                return SeasonContextRoute(season: item, originAccountID: nil)
            }
            return item
        }

        /// The best match for `title` across every signed-in account.
        ///
        /// Searched by shortening rather than by the full title, because a full
        /// title is often the one query that fails. Asking the share catalog for
        /// "The Lord of the Rings: The Fellowship of the Ring" returns nothing,
        /// while "Lord of the Rings" returns all four films — long queries with
        /// punctuation fall through whatever tokenisation it does. So the query
        /// is shortened a word at a time until something comes back, and the
        /// *full* requested title is then matched against those results.
        ///
        /// That ordering matters: shortening only widens what is searched, and
        /// the exact match still decides, so "Mario" cannot come back as a
        /// documentary about Mario Puzo when the requested film exists.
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

        /// The full title, then progressively shorter leading phrases, down to
        /// one word.
        ///
        /// Every level is tried even after one of them returns results, because
        /// returning *something* is not the same as returning the right thing:
        /// stopping at the first non-empty level answered "Dune: Part Two" with
        /// whatever the two-word query "Dune: Part" happened to surface. Only an
        /// exact title match short-circuits.
        private static func queries(for title: String) -> [String] {  // l10n:content — a media title from the server
            let words = title.split(separator: " ").map(String.init)
            guard words.count > 1 else { return [title] }
            var seen = Set<String>()
            return (1...words.count)
                .reversed()
                .map { words.prefix($0).joined(separator: " ") }
                // Trailing punctuation has to go or the shortening does nothing
                // useful: "Dune: Part Two" shortens to "Dune:", and the catalog
                // answers that with nothing while the bare "Dune" finds it.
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

    /// Resolves a Top Shelf action against its owning account, then consumes it
    /// once. Unscoped links from older builds retain their provider search.
    ///
    /// Lives on ``DeepLinkPlayRouter`` rather than on the tab so that watching
    /// the pending id cannot invalidate the tab's body.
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
                // Keyed on the accounts as well as the id. A launch straight from a
                // Top Shelf card delivers the link before any provider exists, so a
                // task watching only the id runs once, against nothing, and never
                // again — the app opens and sits there, which is exactly what the
                // shelf looked like from the sofa.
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

        /// What a routing attempt depends on. Any change re-runs it.
        private struct RouteRequest: Equatable {
            let request: PendingPlayRequest.Request?
            let accountIDs: [String]
            let scopeKey: String
            let mediaScope: PendingPlayRequest.Scope?
            let isActive: Bool
        }

        private func route() async {
            guard isActive, let request = pendingPlay.request else { return }
            // Nothing to ask yet. Deliberately keeps the request pending: accounts
            // arriving is a change this task is watching, so it will run again with
            // something to resolve against.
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

    /// Pushes a detail page for any item — movies get a Movie Details page (with a
    /// Play button); series/seasons get their children list. A tapped episode is
    /// redirected to its *series* page so the user never
    /// lands on a single-episode page unless that is the requested destination.
    /// Playback remains available through the detail page and the optional
    /// Continue Watching Play action.
    ///
    /// `libraryOrigin` carries the owning `Account.id` when the navigation springs
    /// from a single-server library tile, so the pushed detail (and any movie/
    /// collection children it spawns) defaults its cross-server picker to that
    /// server. `nil` for Home/Search rows, which keep the smart best-version
    /// default. Episode/season routes carry the same origin because their series
    /// page can discover alternate servers after opening.
    /// Routes a navigation to `item`.
    ///
    /// `asOwnSubject` distinguishes the two ways an episode can be navigated to.
    /// A menu's "Go to Episode" opens the episode's own page. Ordinary browsing,
    /// including Continue Watching, lets the series page resolve its current resume target.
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

    /// Builds the item-detail page, threading the optional `libraryOrigin` into the
    /// view model (so the picker defaults origin-aware) and forwarding it to child
    /// navigation so a movie/collection opened deeper inside a library stays
    /// pinned to its library's server.
    @ViewBuilder
    /// The shared detail-open environment built from this tab's app model. Every
    /// detail-open destination constructs its view model through this one factory
    /// (see ``DetailOpenEnvironment``) instead of hand-rolling
    /// `ItemDetailViewModel(...)`, so the item→viewModel glue can't drift.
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
        // A discovery (Seerr) title that isn't in the library — e.g. a "More Info"
        // tap on a *not-owned* featured hero slide — routes to the request-focused
        // discovery detail page instead of a doomed library fetch. Owned featured
        // titles (available/partiallyAvailable) are NOT discovery: they resolve to
        // a real library copy via the identity index, so they keep the normal
        // playable detail page.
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

    /// In-progress items resume directly unless the profile asks for a choice.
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
        // A series OR season can't be direct-played (the container has no media,
        // so `playbackInfo` for its ratingKey returns notFound). Resolve the
        // next-up / resume EPISODE and play that — matching Apple TV's hero Play.
        // If we can't resolve an episode (e.g. the show isn't really in the library
        // or the fetch fails), fall back to opening the detail page.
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

    /// Presents the player for an already-resolved, directly-playable `target`
    /// (movie or episode), honoring the profile's resume confirmation preference.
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

    /// Resolves a series to the episode Play should start, via the shared
    /// resolver both shells use, so tvOS and iOS front the same episode and a
    /// series can never reach the player on either platform.
    private func resolveSeriesNextUpEpisode(_ series: MediaItem) async -> MediaItem? {
        guard let provider = try? resolveProvider(series.sourceAccountID, in: accounts) else { return nil }
        return await HeroPlayTargetResolver.playbackTarget(
            for: series,
            provider: provider
        )
    }
}
#endif
