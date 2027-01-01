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

struct SearchTab: View {
    @Environment(\.locale) private var locale
    @State private var trailerOpening = YouTubeTrailerOpening()
    @Environment(HeroBackgroundSettingsModel.self) private var heroBackground
    @State private var externalOpening = ExternalMediaOpening()
    @Environment(ProfilesModel.self) private var profilesModel: ProfilesModel?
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
    let detailSnapshotCache: DetailSnapshotCache
    let authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving
    let networkFileResolver: any MediaTransportNetworkFileResolving
    let seer: SeerService
    let activeSeerrIdentity: SeerRequestIdentity
    let activeSeerrUserName: String?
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
    let onSubtitleStyleChanged: (SubtitleStyle) -> Void
    @Binding var playRequest: PlayRequest?
    @Binding var resumePrompt: PlaybackResumeIntent?
    @Binding var pendingPersonRoute: PersonRoute?
    @Binding var pendingTitleRoute: MediaItem?
    /// SwiftUI cannot compare closure-backed bindings across updates. Gate shared routes in the
    /// handlers so only the visible tab pushes without forcing repeated body updates.
    let isActiveTab: Bool
    @Binding var dictatedTerm: String?

    @State private var path = NavigationPath()
    @State private var tabIsPresented = false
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
                        owningSource: accounts.first { $0.account.id == route.sourceAccountID }.map { .init($0, scope: scope) },
                        otherSources: accounts
                            .filter { $0.account.id != route.sourceAccountID }
                            .map { .init($0, scope: scope) },
                        searchSources: route.searchSources,
                        biographyProviders: allowsExternalCredits ? [WikipediaPersonBiographyProvider()] : [],
                        creditsProviders: allowsExternalCredits ? PlayerCastCredits.providers : [],
                        artworkResolver: allowsExternalCredits ? PlayerCastCredits.artworkResolver : nil,
                        // Server person queries can omit owned shows that
                        // list only the main cast, so guest credits need a
                        // separate library lookup.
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
        .reportsNavigationDepth(path.count, to: navigationChrome)
    }

    private func navigateToItem(_ item: MediaItem) {
        withCinematicDetailNavigation(for: item) {
            if item.kind == .season, item.seriesID != nil {
                path.append(SeasonContextRoute(season: item, originAccountID: nil))
            } else {
                path.append(item)
            }
        }
    }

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
