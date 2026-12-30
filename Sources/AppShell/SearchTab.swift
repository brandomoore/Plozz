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

/// Search tab with its own navigation stack: Search → Detail and full-screen
/// player presentation, mirroring `HomeTab`'s wiring. Search is aggregated
/// across every active account; results route to their owning provider.
struct SearchTab: View {
    @Environment(\.locale) private var locale
    @State private var trailerOpening = YouTubeTrailerOpening()
    @Environment(HeroBackgroundSettingsModel.self) private var heroBackground
    @State private var externalOpening = ExternalMediaOpening()
    @Environment(ProfilesModel.self) private var profilesModel: ProfilesModel?
    /// The rail's chrome model, present only under ``NavigationStyle/rail``. This
    /// stack reports its depth so the rail steps aside on a detail page.
    @Environment(NavigationChromeModel.self) private var navigationChrome: NavigationChromeModel?
    @Environment(\.detailPlaybackPreparationAllowed) private var playbackPreparationAllowed
    let accounts: [ResolvedAccount]
    let musicAvailability: MusicAvailabilityModel
    let audioController: AudioPlaybackController
    @Binding var showNowPlaying: Bool
    var isProfileAuthorized: @MainActor () -> Bool = { false }
    let profileID: String
    let navigationStyleModel: NavigationStyleSettingsModel
    let libraryPreferencesNamespace: String?
    let upcomingAccounts: @MainActor () -> [ResolvedAccount]
    let pendingWatchMutations: @Sendable () async -> [WatchMutation]
    /// Detail-snapshot cache scoped to the active content identity, threaded from
    /// `MainTabView` so revisit paints never cross a profile/account/credential.
    let detailSnapshotCache: DetailSnapshotCache
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    /// Seerr discovery service, backing the "Not in Your Library" search section
    /// and the discovery detail page's one-tap Request.
    let seer: SeerService
    /// The active profile's complete Seerr request identity.
    let activeSeerrIdentity: SeerRequestIdentity
    /// Display name of the active profile's linked Seerr user, for "Request as
    /// <name>". `nil` when requesting as admin.
    let activeSeerrUserName: String?
    /// Whether an unmapped (admin) request should confirm first (multi-profile).
    let confirmAdminRequest: Bool
    let homeVisibility: HomeLibraryVisibilityModel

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
    let themePalette: ThemePalette
    let ratingsProvider: any ExternalRatingsProviding
    let scrobbler: any TraktScrobbling
    let enqueueWatchMutation: (WatchMutation) -> Void
    let watchBridge: WatchOutboxBridge
    let identitySources: @Sendable (MediaItem) -> [MediaSourceRef]
    var searchTitleIndex: IdentityIndexSnapshotStore?
    let continueWatchingSnapshot: @MainActor () -> [MediaItem]
    /// Persist an in-player subtitle-appearance edit to the profile store.
    let onSubtitleStyleChanged: (SubtitleStyle) -> Void
    /// Hosted on the root `TabView` (see `MainTabView`) for reliable presentation,
    /// exactly like `HomeTab` — see the note there.
    @Binding var playRequest: PlayRequest?
    @Binding var resumePrompt: PlaybackResumeIntent?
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
    @Binding var dictatedTerm: String?

    @State private var path = NavigationPath()
    @State private var tabIsPresented = false
    /// Lets a detail page tell whether a child page is pushed on top of it, so
    /// focus and hero state survive a push/pop. Per-stack, so this tab needs its
    /// own — see `DetailStackDepth`.
    @State private var detailStackDepth = DetailStackDepth()

    private func makeHeroTrailerResolver() -> HeroTrailerResolving {
        { item in
            await FastHeroTrailerResolver.resolve(
                item: item,
                identitySources: identitySources(item),
                providerForAccountID: { resolveOptionalProvider($0, in: accounts) },
                authenticatedHTTPResolver: authenticatedHTTPResolver
            )
        }
    }

    private var allowsDiscovery: Bool {
        isProfileAuthorized() && profilesModel?.activeProfileID == profileID
            && profilesModel?.activeProfile.isKids == false && navigationStyleModel.showsDiscoverInSearch
    }

    private var discoveryScope: String {
        UpcomingFeedLoader.scopeKey(
            profileID: profileID, accounts: upcomingAccounts(), requestIdentity: seer.requestIdentity,
            connectionRevision: seer.connectionRevision, language: locale.identifier,
            regionCode: Locale.current.region?.identifier, observesHistoryInPlace: true
        )
    }

    private var discoveryAccess: SearchDiscoveryAccess {
        let scope = discoveryScope
        let visibility = homeVisibility.visibility
        return SearchDiscoveryAccess(
            seer: seer, identity: activeSeerrIdentity, actingName: requestActingName,
            isCurrent: {
                allowsDiscovery && discoveryScope == scope && homeVisibility.visibility == visibility
                    && seer.requestIdentity == activeSeerrIdentity
            },
            rootIsVisible: { tabIsPresented && path.isEmpty }
        )
    }

    private var musicContext: MusicContext {
        musicAvailability.searchContext(accounts: accounts, profileID: profileID, visibility: homeVisibility.visibility)
    }

    private func openMusic(_ hit: MusicSearchHit) {
        let context = musicContext
        let scope = context.landingCacheKey
        MusicSearchSelection.open(
            hit, context: context, controller: audioController, authenticatedHTTPResolver: authenticatedHTTPResolver,
            isAuthorized: { [weak profilesModel, weak musicAvailability, homeVisibility, profileID, isProfileAuthorized, accounts] in
                isProfileAuthorized() && profilesModel?.activeProfileID == profileID
                    && musicAvailability?.searchContext(accounts: accounts, profileID: profileID,
                                                        visibility: homeVisibility.visibility).landingCacheKey == scope
            }, showNowPlaying: { showNowPlaying = true }, push: { path.append($0) }
        )
    }

    @ViewBuilder private func searchRoot(_ access: SearchDiscoveryAccess) -> some View {
        if isProfileAuthorized(), profilesModel?.activeProfileID == profileID {
            let allowed = allowsDiscovery
            let searchesSeerr = allowed && seer.hasRequestDestination
            let scope = discoveryScope
            let visibility = homeVisibility.visibility
            SearchView(viewModel: SearchViewModel(
                accounts: accounts,
                identitySources: identitySources,
                titleIndex: searchTitleIndex,
                disabledLibraryKeys: { homeVisibility.visibility.disabledKeys },
                musicLibraries: { musicContext.visibleLibraryIDs ?? [:] },
                libraryIsCurrent: {
                    isProfileAuthorized() && profilesModel?.activeProfileID == profileID && discoveryScope == scope
                },
                seerSearch: searchesSeerr ? { @Sendable query in try await access.search(query) } : nil,
                seerRequestAvailability: searchesSeerr ? { @Sendable item in await access.searchAvailability(item) } : nil
            ), spoilerSettings: spoilerSettings, isActive: isActiveTab && path.isEmpty, hasBrowse: allowed,
               submittedTerm: $dictatedTerm, onSelectPerson: { hit in
                   path.append(PersonRoute(person: hit.person, sourceAccountID: hit.accountID, searchSources: hit.sources))
               }, musicCard: { hit in
                   AnyView(MusicSearchResultView(hit: hit, accounts: accounts) { openMusic(hit) })
               }) { browsing in
                DiscoverBrowseView(model: DiscoverRuntime.makeModel(
                    namespace: libraryPreferencesNamespace, accounts: accounts, identitySources: identitySources,
                    visibility: visibility, seer: seer, language: locale.identifier,
                    pendingWatchMutations: pendingWatchMutations, isCurrent: access.isCurrent
                ), isActive: browsing, embeddedInSearch: true) { feed, items, loading, loadMore in
                    MediaRowView(
                        title: Text(feed.title), items: items, spoilerSettings: spoilerSettings,
                        isCovered: !browsing, loadingPlaceholderCount: loading ? 6 : 0,
                        onSelect: { if browsing, access.isCurrent() { open($0) } }
                    ).loadingMore(loadMore)
                }
            } onSelect: { open($0) }
            .id(SearchIdentity(scope: scope, disabledLibraries: visibility.disabledKeys, discovery: allowed))
        }
    }

    private struct SearchIdentity: Hashable {
        let scope: String
        let disabledLibraries: Set<String>
        let discovery: Bool
    }

    var body: some View {
        let access = discoveryAccess
        let availability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? =
            allowsDiscovery ? { @Sendable item in await access.availability(item) } : nil
        let requestSeasons: ((MediaItem, [Int]) async -> MediaRequestActionResult)? =
            allowsDiscovery ? { await access.request($0, seasons: $1) } : nil
        NavigationStack(path: $path) {
            searchRoot(access)
            .modifier(NavigationRailSearchRootInset())
            .youTubeTrailerOpeningFailures(trailerOpening)
            .navigationDestination(for: MusicSearchSelection.self) { selection in
                if isProfileAuthorized(), profilesModel?.activeProfileID == profileID {
                    MusicSearchDestination(selection: selection, context: musicContext, controller: audioController,
                                           authenticatedHTTPResolver: authenticatedHTTPResolver, showNowPlaying: $showNowPlaying)
                }
            }
            .navigationDestination(for: HomeRowBrowseModel.self) { browser in
                TVRowBrowser(browser: browser, spoilerSettings: spoilerSettings, depth: detailStackDepth, onSelect: open)
                    .toolbar(.hidden, for: .tabBar)
                    .environment(\.plozzTopNavigationScroll, nil)
            }
            .navigationDestination(for: MediaItem.self) { item in
                let provider = try? resolveProvider(item.sourceAccountID, in: accounts)
                if let provider, let route = CollectionBrowseRoute(
                    item: item, fallbackAccountID: accounts.first?.account.id
                ) {
                    LibraryBrowseView(
                        viewModel: LibraryBrowseViewModel(
                            provider: provider,
                            containerID: route.collectionID,
                            containerKind: .collection,
                            sourceAccountID: route.accountID,
                            browseScope: .collectionMembers
                        ),
                        title: Text(verbatim: route.title),
                        spoilerSettings: spoilerSettings,
                        onSelect: { open($0) }
                    )
                } else if let provider, let library = MediaFolderNavigation.library(
                    for: item,
                    providerKind: provider.kind,
                    sourceAccountID: item.sourceAccountID ?? accounts.first?.account.id
                ) {
                    MediaFolderBrowseView(
                        library: library,
                        provider: provider,
                        spoilerSettings: spoilerSettings,
                        onSelect: { open($0) }
                    )
                } else if let model = try? detailEnvironment.makeViewModel(for: item, libraryOrigin: nil),
                          !model.isDiscoveryItem || allowsDiscovery {
                    // Discovery titles keep their request-focused detail page.
                    ItemDetailView(
                        viewModel: model,
                        spoilerSettings: spoilerSettings,
                        onPlay: { requestPlay($0) },
                        onSelectChild: { open($0) },
                        onNavigate: { navigateToItem($0) },
                        onSelectPerson: { person, accountID in
                            path.append(PersonRoute(person: person, sourceAccountID: accountID))
                        },
                        onSelectTag: openTag,
                        stackDepth: detailStackDepth,
                        heroTrailerResolver: makeHeroTrailerResolver(),
                        initialSeasonID: item.seasonID,
                        seerConnected: allowsDiscovery && seer.hasRequestDestination,
                        onRequest: allowsDiscovery ? { await access.request($0) } : nil,
                        requestAvailabilityRefresh: availability,
                        onRequestSeasons: requestSeasons,
                        requestActingName: requestActingName,
                        confirmAdminRequest: confirmAdminRequest
                    )
                    .externalMediaOpeningFailures(externalOpening)
                } else {
                    MediaSourceUnavailableView()
                }
            }
            .onChange(of: pendingTitleRoute) { _, item in
                guard isActiveTab, let item else { return }
                pendingTitleRoute = nil
                withCinematicDetailNavigation(for: item) { path.append(item) }
            }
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
                let scope = LibraryMatchScope(accountIDs: Set(accounts.map(\.account.id)), disabledKeys: homeVisibility.visibility.disabledKeys)
                let allowsExternalCredits = profilesModel?.activeProfile.isKids == false
                PersonDetailView(
                    person: route.person,
                    viewModel: PersonDetailViewModel(
                        person: route.person,
                        // Never the primary-account fallback — see HomeTab.
                        owningSource: accounts.first { $0.account.id == route.sourceAccountID }.map { .init($0, scope: scope) },
                        // Every other signed-in server — see HomeTab.
                        otherSources: accounts
                            .filter { $0.account.id != route.sourceAccountID }
                            .map { .init($0, scope: scope) },
                        searchSources: route.searchSources,
                        // Only reached when no server stored a biography.
                        // Wikipedia needs no key or account, so this rung
                        // works for every user out of the box.
                        biographyProviders: allowsExternalCredits ? [WikipediaPersonBiographyProvider()] : [],
                        // The same ladder the in-player Cast card uses, and
                        // for the same reason: without it this page can only
                        // answer with what the viewer already owns, which is
                        // not what "known for" means.
                        //
                        // TMDb leads where a key is available — it alone
                        // knows how prominent a person was in a title rather
                        // than only how famous the title is. Wikidata and
                        // TVmaze are keyless and carry the rest.
                        creditsProviders: allowsExternalCredits ? PlayerCastCredits.providers : [],
                        // Artwork only, applied after ranking. Never a
                        // ranking input: letting the source with the best
                        // artwork reach further down the row was measured
                        // making the order worse.
                        artworkResolver: allowsExternalCredits ? PlayerCastCredits.artworkResolver : nil,
                        // So a credit the viewer owns isn't marked absent:
                        // a server's person query only returns titles whose
                        // own People list names the person, and a series
                        // records its main cast rather than a guest voice
                        // part — so owned shows arrive from TMDb flagged
                        // `.unknown` with nothing else able to tell.
                        librarySources: scope.scopedIndex(identitySources)
                    ),
                    onSelectItem: { navigateToItem($0) }
                )
                    .onChange(of: discoveryScope) { _, _ in
                        if route.searchSources != nil { path = NavigationPath() }
                    }
                    .onChange(of: homeVisibility.visibility.disabledKeys) { _, _ in
                        if route.searchSources != nil { path = NavigationPath() }
                    }
            }
            .navigationDestination(for: EpisodeContextRoute.self) { route in
                if let model = try? detailEnvironment.makeSeriesContextViewModel(
                    seriesID: route.seriesID,
                    seed: route.episode,
                    sourceAccountID: route.sourceAccountID,
                    originAccountID: nil
                ) {
                    ItemDetailView(
                        viewModel: model,
                        spoilerSettings: spoilerSettings,
                        onPlay: { requestPlay($0) },
                        onSelectChild: { open($0) },
                        onNavigate: { navigateToItem($0) },
                        onSelectPerson: { person, accountID in
                            path.append(PersonRoute(person: person, sourceAccountID: accountID))
                        },
                        onSelectTag: openTag,
                        stackDepth: detailStackDepth,
                        heroTrailerResolver: makeHeroTrailerResolver(),
                        seerConnected: allowsDiscovery && seer.hasRequestDestination,
                        requestAvailabilityRefresh: availability,
                        onRequestSeasons: requestSeasons,
                        requestActingName: requestActingName,
                        confirmAdminRequest: confirmAdminRequest
                    )
                    .externalMediaOpeningFailures(externalOpening)
                } else {
                    MediaSourceUnavailableView()
                }
            }
            .navigationDestination(for: SeasonContextRoute.self) { route in
                if let model = try? detailEnvironment.makeSeriesContextViewModel(
                    seriesID: route.seriesID,
                    seed: route.season,
                    sourceAccountID: route.sourceAccountID,
                    originAccountID: nil
                ) {
                    ItemDetailView(
                        viewModel: model,
                        spoilerSettings: spoilerSettings,
                        onPlay: { requestPlay($0) },
                        onSelectChild: { open($0) },
                        onNavigate: { navigateToItem($0) },
                        onSelectPerson: { person, accountID in
                            path.append(PersonRoute(person: person, sourceAccountID: accountID))
                        },
                        onSelectTag: openTag,
                        stackDepth: detailStackDepth,
                        heroTrailerResolver: makeHeroTrailerResolver(),
                        initialSeasonID: route.season.id,
                        seerConnected: allowsDiscovery && seer.hasRequestDestination,
                        requestAvailabilityRefresh: availability,
                        onRequestSeasons: requestSeasons,
                        requestActingName: requestActingName,
                        confirmAdminRequest: confirmAdminRequest
                    )
                    .externalMediaOpeningFailures(externalOpening)
                } else {
                    MediaSourceUnavailableView()
                }
            }
            // Inside the stack, after the destinations — see HomeTab. Outside it,
            // pushed pages never see the router.
            .mediaItemNavigator { navigateToItem($0) }
            .environment(\.detailPlaybackPreparationAllowed, playbackPreparationAllowed && isActiveTab)
        }
        .cinematicDetailNavigation(path: $path)
        .onChange(of: path) { _, _ in externalOpening.cancel() }
        .onChange(of: accounts.map(\.account.id)) { _, _ in externalOpening.cancel() }
        .onChange(of: isActiveTab, initial: true) { _, active in
            tabIsPresented = active
            if !active { externalOpening.cancel() }
        }
        .onChange(of: isActiveTab && dictatedTerm != nil, initial: true) { _, hasSubmission in
            if hasSubmission && !path.isEmpty { path = NavigationPath() }
        }
        .onDisappear { tabIsPresented = false }
        .onChange(of: allowsDiscovery) { _, allowed in
            if !allowed, !path.isEmpty { path = NavigationPath() }
        }
        // See HomeTab: reports detail-page depth so the custom rail steps aside.
        .reportsNavigationDepth(path.count, to: navigationChrome)
    }

    /// Routes a context-menu navigation action to this tab's stack. An episode
    /// arriving through the *menu* is "Episode Info", which wants the episode's
    /// own page; "Go to Season" hands over a season, so the two are
    /// distinguishable by kind.
    private func navigateToItem(_ item: MediaItem) {
        withCinematicDetailNavigation(for: item) {
            if item.kind == .season, item.seriesID != nil {
                path.append(SeasonContextRoute(season: item, originAccountID: nil))
            } else {
                path.append(item)
            }
        }
    }

    /// Selecting a search result always opens its detail page rather than
    /// playing immediately; episodes/seasons route through their series context
    /// so the detail page has the surrounding show, mirroring `mediaItemNavigator`.
    /// The shared detail-open environment built from this tab's app model, so
    /// every detail destination constructs its view model through the one factory
    /// (see ``DetailOpenEnvironment``) rather than hand-rolling it.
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
        let access = discoveryAccess
        let metadataLanguage = locale.identifier
        return DetailOpenEnvironment(
            resolveProvider: { try resolveProvider($0, in: accounts) },
            resolveOptionalProvider: { resolveOptionalProvider($0, in: accounts) },
            identitySources: scope.scopedIndex(identitySources),
            crossServerSourceResolver: crossServerSourceResolver(in: accounts, identitySources: identitySources, libraryScope: libraryScope),
            continueWatchingSnapshot: continueWatchingSnapshot,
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
            discoveryStatusRefresh: allowsDiscovery ? { @Sendable item in await access.availability(item) } : nil,
            loadSeasonEpisodeRoster: allowsDiscovery ? { @Sendable item, season in await access.roster(item, season: season) } : nil,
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

    private func openTag(_ tag: String, subject: MediaItem) {
        guard let browser = TVRowBrowser.tagResults(
            tag, excluding: subject, accounts: upcomingAccounts, visibility: homeVisibility,
            identitySources: identitySources, authorized: { [profilesModel, profileID, isProfileAuthorized] in
                isProfileAuthorized() && profilesModel?.activeProfileID == profileID
            }
        ) else { return }
        path.append(browser)
    }

    private func open(_ item: MediaItem) {
        guard isProfileAuthorized(), profilesModel?.activeProfileID == profileID else { return }
        withCinematicDetailNavigation(for: item) {
            switch item.kind {
            case .episode where item.seriesID != nil:
                path.append(EpisodeContextRoute(
                    episode: item,
                    originAccountID: nil
                ))
            case .season where item.seriesID != nil:
                path.append(SeasonContextRoute(
                    season: item,
                    originAccountID: nil
                ))
            default:
                path.append(item)
            }
        }
    }

    /// In-progress items resume directly unless the profile asks for a choice.
    private func requestPlay(_ item: MediaItem) {
        guard !item.isTrailer || heroBackground.settings.trailerSources.allows(item) else {
            PlozzLog.app.info("Trailer action suppressed by profile settings")
            return
        }
        if item.isYouTubeTrailer {
            Task { await trailerOpening.open(item) }
            return
        }
        let target = bestSourcePlayItem(item, accounts: accounts, identitySources: identitySources)
        if target.opensExternalSource {
            do {
                let provider = try resolveProvider(target.sourceAccountID, in: accounts)
                let profileID = profilesModel?.activeProfileID
                Task {
                    await externalOpening.open(target, provider: provider) {
                        profilesModel?.activeProfileID == profileID && isProfileAuthorized()
                    }
                }
            } catch {
                externalOpening.failed = true
            }
            return
        }
        if target.effectiveDiscPlayback(default: playbackSettings.discPlayback) != .openMenu,
           playbackSettings.shouldAskBeforeResuming(at: target.resumePosition) {
            playRequest = nil
            resumePrompt = PlaybackResumeIntent(target)
        } else {
            resumePrompt = nil
            playRequest = PlayRequest(item: target, startPosition: target.resumePosition ?? 0)
        }
    }
}

@MainActor
private struct SearchDiscoveryAccess {
    let seer: SeerService
    let identity: SeerRequestIdentity
    let actingName: String?
    let isCurrent: @MainActor @Sendable () -> Bool
    let rootIsVisible: @MainActor @Sendable () -> Bool

    func search(_ query: String) async throws -> MediaSearchPage {
        guard !Task.isCancelled, isCurrent(), rootIsVisible() else { throw CancellationError() }
        let items = try await seer.searchWithPeople(query)
        guard !Task.isCancelled, isCurrent(), rootIsVisible() else { throw CancellationError() }
        return items
    }

    func searchAvailability(_ item: MediaItem) async -> MediaRequestAvailability? {
        guard rootIsVisible() else { return nil }
        let result = await availability(item)
        return rootIsVisible() ? result : nil
    }

    func availability(_ item: MediaItem) async -> MediaRequestAvailability? {
        guard !Task.isCancelled, isCurrent() else { return nil }
        let result = await seer.requestAvailability(for: item)
        return !Task.isCancelled && isCurrent() ? result : nil
    }

    func roster(_ item: MediaItem, season: Int) async -> SeasonEpisodeRosterResult {
        guard !Task.isCancelled, isCurrent() else { return .unavailable }
        let result = await seer.seasonEpisodeRoster(for: item, seasonNumber: season)
        return !Task.isCancelled && isCurrent() ? result : .unavailable
    }

    func request(_ item: MediaItem, seasons: [Int]? = nil) async -> MediaRequestActionResult {
        guard !Task.isCancelled, isCurrent() else { return .init() }
        let generation = seer.requestAuthorizationGeneration
        let result = await seer.request(item, seasons: seasons, identity: identity, isCurrent: isCurrent)
        // Saving the first destination changes the search revision after acceptance.
        guard !Task.isCancelled, generation == seer.requestAuthorizationGeneration else { return .init() }
        if !isCurrent(), case .failure = result { return .init() }
        return seerRequestResult(result, actingName: actingName)
    }
}
#endif
