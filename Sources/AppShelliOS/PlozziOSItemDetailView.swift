#if os(iOS)
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import FeaturePlayback
import MediaDownloads
import MetadataKit
import SeerService
import SwiftUI
import UIKit

private struct PlozziOSDetailViewModelKey: Hashable {
    let itemID: String
    let libraryOrigin: String?
}

struct PlozziOSItemDetailView: View {
    /// One view model per title/origin, retained across body re-evaluations. The
    /// factory used to run inside `canonicalDetail`'s view builder, so every render
    /// pass could construct another `ItemDetailViewModel` and start its loads again
    /// — the entering freeze and the metadata/play label repopulating in place.
    @State private var detailViewModels =
        KeyedViewStateCache<PlozziOSDetailViewModelKey, ItemDetailViewModel>()

    @Environment(HomeViewModel.self) private var homeViewModel: HomeViewModel?
    @Environment(\.locale) private var locale
    let appModel: PlozziOSAppModel
    let provider: (any MediaProvider)?
    let item: MediaItem
    let seerService: SeerService?
    let originSourceAccountID: String?
    let playlistOrigin: VideoPlaylistPlaybackOrigin?
    let openingArtwork: PlozziOSHeroArtworkSeed?
    let linkedItem: MediaItem?
    /// Show this episode as the page's own subject instead of redirecting to its
    /// series.
    ///
    /// "Go to Episode" opens the standalone episode page. Ordinary browsing,
    /// including Continue Watching, opens the series with its current resume target.
    let presentsEpisodeAsSubject: Bool

    init(
        appModel: PlozziOSAppModel,
        provider: (any MediaProvider)?,
        item: MediaItem,
        seerService: SeerService? = nil,
        originSourceAccountID: String? = nil,
        presentsEpisodeAsSubject: Bool = false,
        playlistOrigin: VideoPlaylistPlaybackOrigin? = nil,
        openingArtwork: PlozziOSHeroArtworkSeed? = nil,
        linkedItem: MediaItem? = nil
    ) {
        self.appModel = appModel
        self.provider = provider
        self.item = item
        self.seerService = seerService ?? appModel.seerService
        self.presentsEpisodeAsSubject = presentsEpisodeAsSubject
        self.originSourceAccountID = originSourceAccountID
        self.playlistOrigin = playlistOrigin
        self.openingArtwork = openingArtwork
        self.linkedItem = linkedItem
    }

    var body: some View {
        detailBody
            .environment(\.plozziOSDetailArtworkReplay, appModel.detailArtworkReplay)
            .modifier(PlozziOSDetailScrollEdge())
            // Detail-path telemetry anchor (PLZXFAN-gated; kind only). Deliberately
            // at the page body: the episode browser sits inside a lazy container, so
            // an anchor there never fires unless the viewer scrolls it into view —
            // which is why the series fixture produced zero detail lines. This fires
            // on every detail open, which is what the return-path capture needs.
            .onAppear {
                if FanoutDiagnostics.isEnabled {
                    FanoutDiagnostics.emit(
                        "DETAILVIEW t=\(Int(ProcessInfo.processInfo.systemUptime * 1000)) appeared kind=\(item.kind.rawValue) "
                        + "series=\(item.kind == .series)"
                    )
                }
            }
            .detailOpenFeedback()
            .environment(\.plozzArtworkArea, .details)
            // Each detail page installs its own router. A pushed destination —
            // whether from an inline `NavigationLink` or a
            // `navigationDestination` — does not inherit environment installed
            // on the stack that owns it, so the tab-level router is nil here and
            // navigation actions ("Episode Info") were filtered out of every
            // menu on this page.
            .plozziOSItemNavigation(appModel: appModel)
    }

    @ViewBuilder
    private var detailBody: some View {
        if let collection = CollectionBrowseRoute(
            item: item,
            fallbackAccountID: originSourceAccountID ?? provider?.session.server.id
        ) {
            PlozziOSLibraryDestinationView(
                appModel: appModel,
                route: PlozziOSLibraryRoute(collection: collection)
            )
        } else if let provider, let library = MediaFolderNavigation.library(
            for: item,
            providerKind: provider.kind,
            sourceAccountID: originSourceAccountID ?? item.sourceAccountID ?? provider.session.server.id
        ) {
            PlozziOSLibraryGridView(
                viewModel: LibraryBrowseViewModel(
                    provider: provider,
                    containerID: library.id,
                    containerKind: library.kind,
                    sourceAccountID: library.sourceAccountID
                ),
                title: library.title,
                provider: provider,
                settings: appModel.settings,
                scanStatus: appModel.shareScanStatus
            )
        } else if shouldResolveSeries {
            canonicalDetail(for: SeriesEpisodeEntry.seriesSeed(
                from: item, seriesID: item.seriesID ?? item.id,
                sourceAccountID: item.sourceAccountID ?? originSourceAccountID
            ))
        } else {
            canonicalDetail(for: item)
        }
    }

    private var shouldResolveSeries: Bool {
        guard !(presentsEpisodeAsSubject && item.kind == .episode) else { return false }
        return !item.isNotInLibraryDiscovery
            && (item.kind == .episode || item.kind == .season)
            && item.seriesID != nil
    }

    @ViewBuilder
    private func canonicalDetail(for resolvedItem: MediaItem) -> some View {
        let contextItem = item
        let key = PlozziOSDetailViewModelKey(
            itemID: resolvedItem.stablePresentationID,
            libraryOrigin: originSourceAccountID
        )
        let model = try? detailViewModels.value(forKey: key) {
            try detailEnvironment.makeViewModel(
                for: resolvedItem, libraryOrigin: originSourceAccountID
            )
        }
        if let model {
            PlozziOSCanonicalItemDetailView(
                provider: provider,
                viewModel: model,
                openingKind: resolvedItem.kind,
                seerService: seerService,
                playlistOrigin: playlistOrigin,
                initialSeasonID: contextItem.kind == .season
                    ? contextItem.id
                    : contextItem.kind == .episode ? nil : contextItem.seasonID,
                initialEpisode: presentsEpisodeAsSubject && contextItem.kind == .episode
                    ? contextItem
                    : nil,
                presentsEpisodeAsSubject: presentsEpisodeAsSubject,
                openingArtwork: openingArtwork,
                linkedItem: linkedItem
            )
        } else {
            MediaSourceUnavailableView()
        }
    }

    private var detailEnvironment: DetailOpenEnvironment {
        let accounts = appModel.accountsProviders.homeAccounts
        let identitySources = appModel.identityIndex.identitySourcesProvider
        let accountIDs = Set(accounts.map(\.account.id))
        let owner = appModel.navigationLibrariesScopeKey
        let libraryScope: @MainActor @Sendable () -> LibraryMatchScope? = { [appModel] in
            guard appModel.allowsHomeContentAccess, appModel.navigationLibrariesScopeKey == owner else { return nil }
            return LibraryMatchScope(accountIDs: accountIDs, disabledKeys: appModel.settings.homeVisibility.visibility.disabledKeys)
        }
        let scope = LibraryMatchScope(
            accountIDs: accountIDs, disabledKeys: appModel.settings.homeVisibility.visibility.disabledKeys
        )
        let language = locale.identifier
        return DetailOpenEnvironment(
            resolveProvider: { accountID in
                if let accountID {
                    guard let resolved = appModel.accountsProviders.provider(forAccountID: accountID) else {
                        throw AppError.unauthorized
                    }
                    return resolved
                }
                guard let provider else { throw AppError.unauthorized }
                return provider
            },
            resolveOptionalProvider: { appModel.accountsProviders.provider(forAccountID: $0) },
            identitySources: scope.scopedIndex(identitySources),
            crossServerSourceResolver: crossServerSourceResolver(in: accounts, identitySources: identitySources, libraryScope: libraryScope),
            continueWatchingSnapshot: { homeViewModel?.continueWatchingForDetail ?? [] },
            ratingsProvider: appModel.ratingsProvider,
            metadataLanguage: language,
            localizedDetailMetadataResolver: {
                await DetailMetadataResolver.household.resolve($0, language: $1)
            },
            onlineTrailerResolver: {
                guard !OfflineMode.shared.isEnabled else { return [] }
                return await DetailMetadataResolver.household.trailers(for: $0)
            },
            trailerSettings: appModel.settings.heroBackground,
            discoveryStatusRefresh: { await seerService?.requestAvailability(for: $0) },
            loadSeasonEpisodeRoster: { [seer = appModel.seerService] item, number in
                guard !OfflineMode.shared.isEnabled else { return .unavailable }
                return await seer.seasonEpisodeRoster(for: item, seasonNumber: number)
            },
            makeRelatedTitlesLoader: { mode in
                guard !appModel.isOfflineMode else { return nil }
                return makeRelatedTitlesLoader(
                    in: accounts, identitySources: identitySources, libraryScope: libraryScope, displayMode: mode
                )
            },
            snapshotCache: appModel.detailSnapshotCache
        )
    }
}


/// First-paint schedule text only; the resolver still owns freshness and corrections.
@MainActor
final class PlozziOSDetailScheduleReplay {
    private struct Entry {
        let subject: String
        let scope: String
        let account: String?
        let title: String // l10n:content — provider-supplied series title
        let ids: [String: String]
        let record: SeriesScheduleRecord
    }
    private var entries: [Entry] = []

    func remember(_ record: SeriesScheduleRecord?, for item: MediaItem, scope: String) {
        guard let record, item.kind == .series else { return }
        let subject = item.stablePresentationID
        entries.removeAll { $0.subject == subject && $0.scope == scope && $0.account == item.sourceAccountID }
        guard record.upcomingEpisode != nil, !record.isRefreshDue() else { return }
        if entries.count >= 32 { entries.removeFirst() }
        entries.append(Entry(subject: subject, scope: scope, account: item.sourceAccountID, title: item.title,
                             ids: MetadataQuery(item).logoSubjectIDs, record: record))
    }

    func record(for item: MediaItem, scope: String, now: Date = .now) -> SeriesScheduleRecord? {
        guard item.kind == .series, let entry = entries.last(where: {
            $0.subject == item.stablePresentationID && $0.scope == scope && $0.account == item.sourceAccountID
        }) else { return nil }
        let ids = MetadataQuery(item).logoSubjectIDs
        guard !entry.record.isRefreshDue(now: now), entry.title == item.title,
              ids.allSatisfy({ entry.ids[$0.key] == nil || entry.ids[$0.key] == $0.value }) else { return nil }
        return entry.record
    }
}

private struct PlozziOSCanonicalItemDetailView: View {
    @Environment(\.plozziOSMediaLinkIsCurrent) private var isMediaLinkCurrent
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.locale) private var locale
    @State private var trailerOpening = YouTubeTrailerOpening()
    @State private var externalOpening = ExternalMediaOpening()
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.themePalette) private var palette
    @Environment(HeroTrailerController.self) private var trailerController
    @Environment(\.themeMusicController) private var themeMusicController
    @Environment(PlozziOSAppModel.self) private var appModel
    /// Pushes another title from the Related row. Read here rather than only in a
    /// subview because a `navigationDestination` is hosted by the stack, so it
    /// inherits the STACK's environment — the router has to be read where the page
    /// itself is declared.
    @Environment(\.mediaItemArtworkNavigator) private var artworkItemNavigator
    @State private var viewModel: ItemDetailViewModel
    @State private var isPageVisible = false
    @State private var playbackPreparation = DetailPlaybackPreparationCoordinator()
    @State private var preparationSourceSwitch = UUID()
    @State private var isPreparationSourceSwitching = false
    @State private var playbackRequest: PlozziOSPlaybackRequest?
    @State private var pendingResumeRequest: PlozziOSPlaybackRequest?
    @State private var downloadRecord: DownloadedMediaRecord?
    @State private var downloadError: String?
    @State private var requestError: LocalizedStringResource?
    @State private var isRequesting = false
    @State private var requestConfirmationItem: MediaItem?
    @State private var requestConfirmationSeasons: [Int]?
    @State private var requestConfirmationContext: String?
    @State private var seasonRequestState = SeasonRequestState()
    @State private var seasonRequestScope: String?
    @State private var seasonRequestRefreshID = UUID()
    @State private var seasonRequestRefreshFailed = false
    @State private var caughtUpSeasonNumbers = Set<Int>()
    @State private var isRefreshingSeasonRequests = false
    @State private var seasonRequestRetryToken = 0
    @State private var requestStatusOverride: MediaAvailabilityStatus?
    @State private var sourceOverride: String?
    @State private var versionOverride: String?
    @State private var seriesPlayTarget: MediaItem?
    @State private var hasResolvedSeriesPlayTarget = false
    @State private var seasonSheet: PlozziOSSeasonPickerMode?
    @State private var heroPullDistance: CGFloat = 0
    /// True for the duration of a native edge back-swipe. A small vertical
    /// component of that pan used to reach the scroll view and stretch the hero
    /// while the page was leaving, so the picture appeared to resize/bounce.
    @State private var isInteractivePopActive = false
    /// Whether the page's own scroll view is moving. Pull-stretch is a vertical
    /// scroll gesture; geometry changes from a navigation or inset update must not
    /// move the hero.
    @State private var isHeroScrollActive = false
    private let seerService: SeerService?
    private let openingKind: MediaItemKind
    private var isDiscoveryItem: Bool { viewModel.isDiscoveryItem }
    private let initialSeasonID: String?
    private let initialEpisode: MediaItem?
    private let playlistOrigin: VideoPlaylistPlaybackOrigin?
    private let originProvider: (any MediaProvider)?
    /// Whether the episode is this page's own subject rather than a season/series
    /// page's fronted child — see `showsEpisodeSubjectHero`.
    private let presentsEpisodeAsSubject: Bool
    private let openingArtwork: PlozziOSHeroArtworkSeed?
    private let linkedItem: MediaItem?
    private let capabilities = MediaCapabilities.detected()

    init(
        provider: (any MediaProvider)?,
        viewModel: ItemDetailViewModel,
        openingKind: MediaItemKind,
        seerService: SeerService? = nil,
        playlistOrigin: VideoPlaylistPlaybackOrigin? = nil,
        initialSeasonID: String? = nil,
        initialEpisode: MediaItem? = nil,
        presentsEpisodeAsSubject: Bool = false,
        openingArtwork: PlozziOSHeroArtworkSeed? = nil,
        linkedItem: MediaItem? = nil
    ) {
        self.seerService = seerService
        self.openingKind = openingKind
        self.initialSeasonID = initialSeasonID
        self.initialEpisode = initialEpisode
        self.playlistOrigin = playlistOrigin
        self.originProvider = provider
        self.presentsEpisodeAsSubject = presentsEpisodeAsSubject
        self.openingArtwork = openingArtwork
        self.linkedItem = linkedItem
        _viewModel = State(initialValue: viewModel)
        if let selectedItem = viewModel.state.value?.item {
            _seriesPlayTarget = State(initialValue:
                SeriesEpisodeEntry.openingSeed(
                    for: selectedItem, initialEpisode: initialEpisode,
                    initialSeasonID: initialSeasonID, resumeEpisode: viewModel.serverResumeEpisode
                )
            )
        }
    }

    private var contentRefreshSurfaceID: ContentRefreshSurfaceID? {
        guard !viewModel.isDiscoveryItem, let item = viewModel.state.value?.item else { return nil }
        let kind: ContentRefreshSurfaceKind
        switch item.kind {
        case .series: kind = .seriesDetail
        case .episode: kind = .episodeDetail
        case .movie, .video: kind = .movieDetail
        default: return nil
        }
        return ContentRefreshSurfaceID(
            kind: kind,
            accountID: item.sourceAccountID,
            itemID: item.id
        )
    }

    private var contentRefreshSurfaceIsVisible: Bool {
        guard isPageVisible, playbackRequest == nil, pendingResumeRequest == nil,
              seasonSheet == nil,
              let kind = viewModel.state.value?.item.kind else { return false }
        switch kind {
        case .series, .episode, .movie, .video: return true
        default: return false
        }
    }

    var body: some View {
        Group {
            switch viewModel.state {
            case .idle, .loading:
                ProgressView("Loading details…")
            case .empty:
                ContentUnavailableView(
                    "Details unavailable",
                    systemImage: "film.stack"
                )
            case let .loaded(detail):
                detailContent(detail)
            case let .failed(error):
                ContentUnavailableView {
                    Label("Unable to load details", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.userMessage)
                } actions: {
                    Button("Try Again") {
                        Task { await viewModel.reload() }
                    }
                }

            }
        }
        .artworkGradientBackground(scope: ObjectIdentifier(viewModel), isVisible: isPageVisible)
        .task(id: appModel.settings.heroBackground.settings.trailerSources) {
            await viewModel.refreshTrailerPolicy()
        }
        .background(palette.backgroundBase.ignoresSafeArea())
        .onAppear {
            isPageVisible = true
            viewModel.resumeEnrichmentIfNeeded()
        }
        .onDisappear {
            isPageVisible = false
            viewModel.suspendEnrichment()
        }
        .onChange(of: viewModel.relatedTitlesLoader?.libraryScope) { _, _ in
            if isPageVisible { viewModel.refreshRelatedLibraryScope() }
        }
        .themeMusicPlayback(
            playbackID: viewModel.themeMusicPlaybackID,
            source: viewModel.currentSourceForDisplay,
            isActive: isPageVisible && playbackRequest == nil
        )
        .navigationTitle(Text(verbatim: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                PlozziOSDetailAudioMuteControl(
                    trailer: trailerController, themeMusic: themeMusicController,
                    itemID: viewModel.state.value?.item.id,
                    themePlaybackID: viewModel.themeMusicPlaybackID,
                    isActive: isPageVisible && playbackRequest == nil
                )

                if let detail = viewModel.state.value {
                    if detail.item.kind == .series {
                        PlozziOSSeasonRequestToolbarButton(
                            availability: currentSeasonRequestRefreshFailed(for: detail)
                                ? nil : currentSeasonRequestAvailability(for: detail),
                            caughtUpSeasons: caughtUpSeasonNumbers,
                            isUnavailable: currentSeasonRequestRefreshFailed(for: detail)
                                || seerService?.isConfigured != true
                                || (detail.item.requestTMDbID == nil && (detail.childrenLoaded || isDiscoveryItem))
                        ) { seasonSheet = .requests }
                        Button {
                            seasonSheet = .downloads
                        } label: {
                            Image(systemName: "arrow.down.circle")
                        }
                        .accessibilityLabel("Downloads")
                    } else if detail.item.kind == .movie {
                        movieRequestButton(for: detail.item)
                    }
                    if let downloadItem = detailPlayableItem(for: detail.item), !downloadItem.opensExternalSource {
                        let options = detailPlaybackOptions(for: detail.item)
                        PlozziOSDetailDownloadButton(
                            downloadItem: downloadItem,
                            selectedSource: options.sources.first {
                                $0.accountID == options.selectedSourceAccountID
                            },
                            selectedVersion: options.versions.first {
                                $0.id == options.selectedVersionID
                            }
                        )
                        // Recreate download state when the selected server, item or version changes.
                        .id("\(downloadItem.sourceAccountID ?? "")|\(downloadItem.id)|\(downloadItem.selectedVersionID ?? "")")
                    } else if detail.item.kind == .movie {
                        Button { seasonSheet = .downloads } label: { Image(systemName: "arrow.down.circle") }
                            .accessibilityLabel("Downloads")
                    }
                } else if openingKind == .movie || openingKind == .series {
                    if openingKind == .series {
                        let isUnavailable = switch viewModel.state {
                        case .empty, .failed: true
                        default: seerService?.isConfigured != true
                        }
                        PlozziOSSeasonRequestToolbarButton(
                            availability: nil, caughtUpSeasons: [], isUnavailable: isUnavailable
                        ) {}.disabled(true)
                    } else {
                        Button("Requests", systemImage: "plus.circle") {}.disabled(true)
                    }
                    Button("Downloads", systemImage: "arrow.down.circle") {}.disabled(true)
                }
            }
        }
        .plozzSheet(item: $seasonSheet) { mode in
            if let detail = viewModel.state.value {
                switch mode {
                case .downloads:
                    if detail.item.kind == .series {
                        seriesPicker(for: detail, mode: .downloads)
                    } else {
                        actionInfoSheet(title: "Downloads") {
                            ContentUnavailableView("No Downloads Available", systemImage: "arrow.down.circle",
                                description: Text("This movie has no downloadable library source."))
                        }
                    }
                case .requests:
                    Group {
                        if seerService?.isConfigured != true || detail.item.requestTMDbID == nil {
                            actionInfoSheet(title: "Requests") {
                                ContentUnavailableView("Requests Unavailable", systemImage: "plus.circle",
                                    description: seerService?.isConfigured == true
                                        ? Text("This title has no matching TMDb ID.")
                                        : Text("Connect Seerr in Settings to request titles."))
                            }
                        } else if !isDiscoveryItem {
                            seriesPicker(for: detail, mode: .requests)
                        } else {
                            PlozziOSSeasonRequestSheet(
                                series: detail.item,
                                availability: currentSeasonRequestAvailability(for: detail),
                                isRequesting: isRequesting,
                                isRefreshing: seasonRequestScope == seasonRequestScopeKey(for: detail)
                                    && isRefreshingSeasonRequests,
                                refreshFailed: currentSeasonRequestRefreshFailed(for: detail),
                                actingName: appModel.activeSeerrRequestActingName,
                                onRefresh: { seasonRequestRetryToken &+= 1 },
                                onRequest: { beginRequest(detail.item, seasons: $0) }
                            )
                        }
                    }
                    .modifier(requestPresentation(inRequestSheet: true))
                }
            }
        }
        .onChange(of: seasonSheet) { _, mode in
            if mode == .requests { seasonRequestRetryToken &+= 1 }
        }
        .onChange(of: appModel.plozziOSSeasonRequestContextID) {
            if seasonSheet == .requests { seasonSheet = nil }
            requestConfirmationItem = nil
            requestConfirmationSeasons = nil
            requestConfirmationContext = nil
            requestStatusOverride = nil
            requestError = nil
        }
        .task(id: locale.identifier) {
            viewModel.updateMetadataLanguage(locale.identifier)
            await viewModel.load()
        }
        .contentRefreshSurface(
            id: contentRefreshSurfaceID,
            isVisible: contentRefreshSurfaceIsVisible
        ) { request in
            switch request.action {
            case .reloadSeriesContext:
                await viewModel.refreshSeriesContextAfterReturn()
            case .refreshWatchStateOnly:
                await viewModel.refreshWatchStateOnly()
            case .reloadHome:
                break
            }
        }
        .detailPlaybackPreparation(
            for: preparationItem,
            isActive: isPageVisible && playbackRequest == nil && pendingResumeRequest == nil
                && !isPreparationSourceSwitching,
            coordinator: playbackPreparation
        )
        .onChange(of: viewModel.serverResumeEpisode) { _, resume in
            guard seriesPlayTarget == nil,
                  let series = viewModel.state.value?.item,
                  let seed = SeriesEpisodeEntry.openingSeed(
                      for: series, initialEpisode: initialEpisode,
                      initialSeasonID: initialSeasonID, resumeEpisode: resume
                  ) else { return }
            seriesPlayTarget = seed
        }
        .modifier(requestPresentation(inRequestSheet: false))
        .youTubeTrailerOpeningFailures(trailerOpening)
        .externalMediaOpeningFailures(externalOpening)
        .alert("Couldn't load versions", isPresented: Binding(
            get: { viewModel.playbackInventoryRetryError != nil },
            set: { if !$0 { viewModel.playbackInventoryRetryError = nil } }
        )) {
            Button("OK", role: .cancel) { viewModel.playbackInventoryRetryError = nil }
        } message: {
            if let error = viewModel.playbackInventoryRetryError { Text(error) }
        }
        .resumePrompt(request: $pendingResumeRequest, mediaItem: { $0.item }) { request, position in
            var request = request
            request.startPosition = position
            pendingResumeRequest = nil
            playbackRequest = request
        }
        .onChange(of: appModel.profiles.activeProfileID) { _, _ in pendingResumeRequest = nil }
        .onChange(of: appModel.isActiveProfileAuthorized) { _, authorized in
            if !authorized { pendingResumeRequest = nil }
        }
        .onDisappear { pendingResumeRequest = nil }
        .plozziOSPlayerCover(
            item: $playbackRequest, orientation: appModel.settings.playback.settings.orientation
        ) { request, orientation in
            if let playbackProvider = appModel.provider(for: request.item) {
                PlozziOSPlayerView(request: request, provider: playbackProvider, orientation: orientation)
            } else {
                ContentUnavailableView(
                    "Server unavailable",
                    systemImage: "server.rack",
                    description: Text("Reconnect the selected server and try again.")
                )
                .onAppear { trailerController.suspendForPlayback(owner: request.id) }
                .onDisappear { trailerController.resumeAfterPlayback(owner: request.id) }
            }
        }
    }

    private func detailContent(_ detail: ItemDetailViewModel.Detail) -> some View {
        let versionTarget = viewModel.episodeWithEnrichedBadges(seriesPlayTarget ?? detail.item)
        let heroTarget = HeroContentPolicy.detailSubject(focused: versionTarget, root: detail.item)
        let playableHeroTarget = seriesPlayTarget.map(playbackItem(for:))
            ?? detailPlayableItem(for: detail.item)
        let seasons = detail.children.filter { $0.kind == .season }
        let openingSeasonID = SeriesResume.openingSeasonID(
            seasons: seasons, episodes: [],
            selectedSeasonID: nil, preserveSelection: false,
            initialSeasonID: initialSeasonID, initialEpisode: initialEpisode,
            resumeEpisode: viewModel.serverResumeEpisode
        )
        let showsPlayPlaceholder = !isDiscoveryItem && !hasResolvedSeriesPlayTarget
            && DetailPlaybackSelection.showsPlayPlaceholder(
                for: detail.item, hasPlayTarget: playableHeroTarget != nil,
                childrenLoaded: detail.childrenLoaded,
                seasonLoadState: openingSeasonID.map { viewModel.seasonLoadState(for: $0) }
            )
        let options = isDiscoveryItem
            ? DetailPlaybackOptions(
                sources: [],
                selectedSourceAccountID: nil,
                versions: [],
                selectedVersionID: nil
            )
            : detailPlaybackOptions(for: versionTarget)
        let heroStyle: HeroArtworkStyle = horizontalSizeClass == .compact
            ? .compactPortrait
            : .landscape
        let headerPresentation = HeroPresentation(item: heroTarget, artworkStyle: heroStyle, surface: .detail)
        let rootPresentation = HeroPresentation(item: detail.item, artworkStyle: heroStyle, surface: .detail)
        let trailerPauseThreshold = PlozziOSHeroMetrics.height(
            style: heroStyle,
            surfaceRole: .detail,
            dynamicTypeSize: dynamicTypeSize
        ) / 2
        return ScrollView {
            // Only the hero and the first sections exist on the push frame. The
            // information grid, cast, extras and related rows are offscreen work;
            // building them synchronously during the transition is what made the
            // page feel locked while it "loaded everything".
            // Each section is type-erased deliberately. Built concretely, the
            // LazyVStack's content closure carries the whole section tuple in one
            // stack frame; on device that frame and the surrounding SwiftUI update
            // overflow the main thread's stack while the page is being built
            // (SIGSEGV in __chkstk_darwin / the type-metadata demangler). Keeping
            // the builder's value type small is what makes the page open.
            LazyVStack(alignment: .leading, spacing: PlozziOSMediaRailLayout.sectionGap(metrics: metrics)) {
                AnyView(PlozziOSDetailHeroSection(
                    item: heroTarget,
                    backdropItem: detail.item,
                    seedArtwork: openingArtwork?.image(
                        for: detail.item, profileID: appModel.profiles.activeProfileID,
                        policy: artworkPolicy.forPlacement(rootPresentation.artworkPlacement),
                        style: heroStyle
                    ),
                    playableItem: playableHeroTarget,
                    showsPlayPlaceholder: showsPlayPlaceholder,
                    onRetryPlaybackInventory: viewModel.hasNoPlaybackStreams(for: versionTarget) ? {
                        Task { await viewModel.retryPlaybackInventory(for: versionTarget) }
                    } : nil,
                    isRetryingPlaybackInventory: viewModel.isRetryingPlaybackInventory(for: versionTarget),
                    sources: options.sources,
                    scheduleLine: isDiscoveryItem
                        ? (
                            detail.item.kind == .series
                                ? upcomingHeroLine(for: detail)
                                : detail.externalAvailability?.primaryLine()
                        )
                        : upcomingHeroLine(for: detail),
                    selectedSourceAccountID: options.selectedSourceAccountID,
                    versions: options.versions,
                    selectedVersionID: options.selectedVersionID,
                    onSelectSource: selectSource,
                    onSelectVersion: {
                        selectVersion($0, for: versionTarget)
                    },
                    loadVersions: viewModel.playbackVersionsLoader(for: versionTarget),
                    copyLink: copyLinkAction(for: detail.item, target: versionTarget),
                    actionHandler: appModel.mediaItemActionHandler,
                    // Re-resolve the play target at FIRE time rather than using
                    // the one captured when the body was evaluated. A tap that
                    // races a discovery/snapshot update would otherwise fire the
                    // stale capture: the picker has already moved on to a richer
                    // version set, so it highlights 4K while the play target
                    // still points at the originally-opened 720p. Reading the
                    // live state here guarantees playback derives from the same
                    // source of truth the UI most recently showed. (tvOS's
                    // ItemDetailView does this and documents it as CRITICAL.)
                    onPlay: { selection, fromBeginning in
                        let liveTarget = seriesPlayTarget ?? detail.item
                        let fresh = playbackItem(for: liveTarget)
                        var selected = selection.discPlaybackOverride.map {
                            fresh.requestingDiscPlayback($0)
                        } ?? fresh
                        if let player = selection.externalPlayerOverride {
                            selected = selected.requestingExternalPlayer(player)
                        }
                        play(selected, fromBeginning: fromBeginning)
                    },
                    trailerItem: viewModel.trailers.first,
                    onPlayTrailer: { play($0) },
                    heroRequest: heroRequest(
                        for: detail,
                        hasPlayAction: playableHeroTarget != nil || showsPlayPlaceholder
                    ),
                    // "Go to Episode" opens the episode's own page, so offer
                    // a way over to its show.
                    offersParentNavigation: showsEpisodeSubjectHero(detail.item),
                    presentsEpisodeStill: showsEpisodeSubjectHero(detail.item),
                    pullDistance: heroPullDistance
                )
                .environment(\.plozzArtworkSourceReady, viewModel.artworkSourceIsReady)
                .detailHeroLogoVisit(scope: appModel.detailArtworkScopeID, subject: detail.item.stablePresentationID)
                .onChange(of: detail.upcomingSchedule, initial: true) { _, record in
                    appModel.detailSchedules.remember(record, for: detail.item, scope: detailScheduleScope)
                }
                .environment(\.openingHeroLogo, openingArtwork?.logo(
                    for: detail.item, profileID: appModel.profiles.activeProfileID
                )))

                if detail.item.kind == .series, !isDiscoveryItem {
                    AnyView(PlozziOSInlineSeriesBrowser(
                        viewModel: viewModel,
                        seasons: detail.children.filter { $0.kind == .season },
                        looseEpisodes: detail.children.filter { $0.kind == .episode },
                        initialSeasonID: initialSeasonID,
                        initialEpisode: initialEpisode,
                        onPlayTargetChange: {
                            seriesPlayTarget = $0
                            hasResolvedSeriesPlayTarget = true
                        },
                        onPlay: play
                    ))
                }

                if isDiscoveryItem, detail.item.kind != .movie, detail.item.kind != .series {
                    AnyView(PlozziOSRequestAction(
                        item: detail.item,
                        availability: requestStatusOverride ?? detail.item.availability ?? .unknown,
                        isRequesting: isRequesting,
                        errorMessage: requestError,
                        actingName: appModel.activeSeerrRequestActingName,
                        onRequest: { beginRequest($0) }
                    )
                    .padding(.horizontal, pageInset))
                }

                AnyView(PlozziOSExtrasSection(
                    state: viewModel.extrasState,
                    inset: pageInset,
                    onSelect: { play($0.playbackItem) },
                    onRetry: {
                        Task { await viewModel.retryExtras() }
                    }
                ))

                if !detail.item.detailCredits.isEmpty {
                    AnyView(PlozziOSCastSection(
                        people: detail.item.people,
                        sourceAccountID: detail.item.sourceAccountID
                    ))
                }

                if let loader = viewModel.relatedTitlesLoader, !loader.entries.isEmpty {
                    AnyView(PlozziOSRelatedSection(
                        entries: loader.entries,
                        inset: pageInset,
                        onSelect: { item, source in artworkItemNavigator?(item, source) }
                    ))
                }

                AnyView(DetailInformationSections(
                    item: detail.item,
                    horizontalInset: pageInset,
                    selectedSource: options.sources.first {
                        $0.accountID == options.selectedSourceAccountID
                    } ?? (isDiscoveryItem ? nil : viewModel.currentSourceForDisplay),
                    selectedVersion: isDiscoveryItem
                        ? nil
                        : options.versions.first {
                            $0.id == options.selectedVersionID
                        } ?? MediaVersion.synthesized(from: versionTarget),
                    externalAvailability: detail.externalAvailability,
                    spoilerSettings: appModel.settings.spoilers.settings,
                    overviewAlreadyShown: heroStyle == .compactPortrait
                        ? HeroContentPolicy.detailDescription(focused: headerPresentation, root: rootPresentation)
                        : nil
                ))
            }
            // No trailing padding here. The information band is the last thing in
            // this stack and paints its own tint, so a gap added out here is page
            // background sitting under the band: the tint stopped short of the
            // bottom of the page. The band carries the trailing space itself.
            .frame(maxWidth: .infinity, alignment: .leading)
            .plozzDesktopMediaRailLayout()
        }

        .scrollClipDisabled()
        .scrollDisabled(isInteractivePopActive)
        .background {
            PlozziOSInteractivePopObserver(isActive: $isInteractivePopActive)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .onChange(of: isInteractivePopActive) { _, active in
            if active { heroPullDistance = 0 }
        }
        .onScrollPhaseChange { _, phase in
            isHeroScrollActive = phase == .interacting || phase == .decelerating
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y > trailerPauseThreshold
        } action: { _, isPastHalfHero in
            trailerController.setPaused(isPastHalfHero, surfaceRole: .detail)
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            let topOffset = geometry.contentOffset.y
                + geometry.contentInsets.top
            return max(0, -topOffset)
        } action: { _, pullDistance in
            // Only a vertical overscroll stretches the hero. While the native
            // back-swipe owns the touch, the page must stay fixed.
            guard !isInteractivePopActive else { return }
            guard pullDistance == 0 || isHeroScrollActive else { return }
            heroPullDistance = pullDistance
        }
        .ignoresSafeArea(.container, edges: .top)
        .modifier(PlozziOSNavigationBackground())
        .modifier(PlozziOSReducedTransparencyScrollFade())
        .task(id: seasonRequestRefreshKey(for: detail)) {
            await refreshVisibleSeasonRequests(for: detail)
        }
        .task(id: viewModel.episodeBadgeEnrichmentKey(for: playableHeroTarget)) {
            guard let episode = playableHeroTarget, episode.kind == .episode else { return }
            _ = await viewModel.enrichEpisodeBadgesIfNeeded(episode)
        }
        .task(id: isDiscoveryItem) {
            await pollDiscoveryStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            guard let mutation = MediaItemMutation.from(note) else { return }
            viewModel.applyWatchedState(mutation)
        }
    }

    /// Polls a discovery title's live Seerr status while the detail page is open
    /// so a request made here (or elsewhere) reflects in the hero CTA
    /// (Request → Requested → Downloading % → Play) — mirroring the Home hero.
    /// Fast while a request is still spinning up, relaxed once downloading/idle.
    private func pollDiscoveryStatus() async {
        guard isDiscoveryItem else { return }
        while !Task.isCancelled {
            await viewModel.refreshDiscoveryStatusNow()
            if Task.isCancelled { return }
            let item = viewModel.state.value?.item
            let transitional: Bool
            switch item?.availability {
            case .pending: transitional = true
            case .processing: transitional = item?.downloadProgress == nil
            default: transitional = requestStatusOverride != nil
            }
            try? await Task.sleep(for: transitional ? .seconds(4) : .seconds(20))
        }
    }

    /// The hero's air-schedule line ("New episode every Wednesday"), or `nil`.
    private func upcomingHeroLine(for detail: ItemDetailViewModel.Detail) -> LocalizedStringResource? {
        guard let schedule = detail.upcomingSchedule ?? appModel.detailSchedules.record(for: detail.item, scope: detailScheduleScope) else { return nil }
        return SeriesUpcoming.heroLine(nextEpisode: schedule.upcomingEpisode, cadence: schedule.cadence, schedule: schedule.upcomingEpisodes)
    }

    private var detailScheduleScope: String {
        "\(appModel.detailArtworkScopeID)|\(locale.identifier)"
    }

    private var pageInset: CGFloat {
        PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
    }

    /// Whether this page's subject is an episode in its own right, rather than a
    /// season/series page fronting one. iOS carries an explicit flag for this
    /// (set only by the menu's "Episode Info" route), unlike tvOS which infers
    /// it — here `initialEpisode` is set in *both* cases and can't separate them.
    private func showsEpisodeSubjectHero(_ item: MediaItem) -> Bool {
        presentsEpisodeAsSubject && item.kind == .episode
    }

    /// Request-only series expose their season picker in the hero as well as the toolbar.
    private func heroRequest(
        for detail: ItemDetailViewModel.Detail,
        hasPlayAction: Bool
    ) -> PlozziOSHeroRequest? {
        let item = detail.item
        if seriesDownloadPresentation(for: detail).showsHeroRequest(hasPlayAction: hasPlayAction) {
            return PlozziOSHeroRequest(
                cta: .request,
                isRequesting: isRequesting,
                actingName: appModel.activeSeerrRequestActingName,
                onRequest: { beginRequest($0) },
                seasonAvailability: currentSeasonRequestAvailability(for: detail),
                onOpenSeasonRequests: { seasonSheet = .requests }
            )
        }
        guard isDiscoveryItem, item.kind == .movie else { return nil }
        let availability = requestStatusOverride ?? item.availability
        return PlozziOSHeroRequest(
            cta: MediaItem.heroCTA(
                availability: availability,
                downloadProgress: item.downloadProgress,
                hasValidatedPlayableSource:
                    item.hasPlayableLibraryTarget(
                        additionalSources: availableSources
                    ),
                seerConnected: appModel.seerService.isConfigured,
                releaseDate: item.releaseDate,
                hasDownloadActivity: item.hasRequestDownloadActivity == true
            ),
            isRequesting: isRequesting,
            actingName: appModel.activeSeerrRequestActingName,
            onRequest: { beginRequest($0) }
        )
    }

    private func seriesDownloadPresentation(
        for detail: ItemDetailViewModel.Detail
    ) -> SeriesDownloadPresentation {
        SeriesDownloadPresentation(
            item: detail.item,
            children: viewModel.seriesLibraryChildren(for: detail),
            isDiscoveryItem: isDiscoveryItem,
            seerConnected: seerService?.isConfigured == true
        )
    }

    private func movieRequestStatus(for item: MediaItem) -> MediaAvailabilityStatus {
        item.hasPlayableLibraryTarget(additionalSources: availableSources)
            ? .available : requestStatusOverride ?? item.availability ?? .unknown
    }

    @ViewBuilder
    private func movieRequestButton(for item: MediaItem) -> some View {
        let status = movieRequestStatus(for: item)
        if status.isRequestable, seerService?.isConfigured == true, item.requestTMDbID != nil {
            Button { beginRequest(item) } label: {
                if isRequesting { ProgressView() } else { Image(systemName: "plus.circle") }
            }
            .accessibilityLabel("Request Movie")
            .disabled(isRequesting)
        } else {
            let info = movieRequestInfo(for: item, status: status)
            Button {
                appModel.transientStatusPresenter.present(icon: info.icon, text: info.text)
            } label: {
                Label(info.text, systemImage: info.icon)
            }
            .labelStyle(.iconOnly)
        }
    }

    private func movieRequestInfo(
        for item: MediaItem, status: MediaAvailabilityStatus
    ) -> (text: LocalizedStringResource, icon: String) {
        switch status {
        case .available:
            (item.hasPlayableLibraryTarget(additionalSources: availableSources)
                ? "Available in your library" : "Available on Server", "checkmark.circle")
        case .partiallyAvailable: ("Partially available", "circle.lefthalf.filled")
        case .pending: ("Requested — awaiting approval", "clock")
        case .processing:
            if MediaItem.heroCTA(
                availability: status, downloadProgress: item.downloadProgress,
                hasValidatedPlayableSource: false, seerConnected: true, releaseDate: item.releaseDate,
                hasDownloadActivity: item.hasRequestDownloadActivity == true
            ) == .awaitingRelease {
                (HeroCTA.awaitingRelease.requestStatusTitle, "calendar")
            } else {
                ("Library Request Processing", "clock")
            }
        case .unknown, .deleted:
            (seerService?.isConfigured == true ? "This title has no matching TMDb ID."
                : "Connect Seerr in Settings to request titles.", "info.circle")
        }
    }

    private func actionInfoSheet(title: LocalizedStringResource, @ViewBuilder content: () -> some View) -> some View {
        NavigationStack {
            content()
                .navigationTitle(Text(title))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { seasonSheet = nil }
                    }
                }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private func seriesPicker(for detail: ItemDetailViewModel.Detail, mode: PlozziOSSeasonPickerMode) -> some View {
        let children = viewModel.seriesLibraryChildren(for: detail)
        let virtualSeasons = isDiscoveryItem ? [] : detail.children.filter { $0.kind == .season && !$0.locallyValidatedPlayableSource }
        return PlozziOSSeriesDownloadPicker(
            series: detail.item,
            seasons: children.filter { $0.kind == .season },
            looseEpisodes: children.filter { $0.kind == .episode },
            isLoadingLibrary: (!isDiscoveryItem && !detail.childrenLoaded) || virtualSeasons.contains {
                viewModel.seasonLoadState(for: $0.id) == .notLoaded
            },
            libraryLoadFailed: detail.childrenLoadFailed || virtualSeasons.contains {
                viewModel.seasonLoadState(for: $0.id) == .failed
            },
            onRetryLibrary: {
                if detail.childrenLoadFailed {
                    await viewModel.reload()
                } else {
                    await loadVirtualSeasons(in: detail)
                }
            },
            viewModel: viewModel,
            mode: mode,
            seasonRequestAvailability: mode == .requests ? currentSeasonRequestAvailability(for: detail) : nil,
            isRequestingSeasons: mode == .requests && isRequesting,
            isRefreshingSeasons: mode == .requests && seasonRequestScope == seasonRequestScopeKey(for: detail)
                && isRefreshingSeasonRequests,
            seasonRequestRefreshFailed: mode == .requests && currentSeasonRequestRefreshFailed(for: detail),
            requestActingName: mode == .requests ? appModel.activeSeerrRequestActingName : nil,
            onRefreshSeasonRequests: { seasonRequestRetryToken &+= 1 },
            onRequestSeasons: { beginRequest(detail.item, seasons: $0) },
            onDownloadBatch: downloadBatch, onDownloadSeason: downloadSeason, onDownloadEpisode: downloadEpisode
        )
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .task(id: virtualSeasons.map(\.stablePresentationID)) {
            await loadVirtualSeasons(in: detail)
        }
    }

    private func loadVirtualSeasons(in detail: ItemDetailViewModel.Detail) async {
        guard !isDiscoveryItem else { return }
        let profile = appModel.profiles.activeProfileID
        for season in detail.children where season.kind == .season && !season.locallyValidatedPlayableSource {
            guard !Task.isCancelled, appModel.profiles.activeProfileID == profile, appModel.isActiveProfileAuthorized,
                  viewModel.state.value?.item.stablePresentationID == detail.item.stablePresentationID else { return }
            await viewModel.loadEpisodes(for: season.id, rememberSeason: false)
        }
    }

    private func requestPresentation(inRequestSheet: Bool) -> PlozziOSRequestPresentation {
        PlozziOSRequestPresentation(
            isEnabled: inRequestSheet ? seasonSheet == .requests : seasonSheet == nil,
            error: $requestError,
            confirmationItem: $requestConfirmationItem,
            confirmationSeasons: $requestConfirmationSeasons,
            confirmationContext: $requestConfirmationContext,
            onConfirm: { item, seasons, context in
                Task { await request(item, seasons: seasons, context: context) }
            }
        )
    }

    private struct DetailPlaybackOptions {
        let sources: [MediaSourceRef]
        let selectedSourceAccountID: String?
        let versions: [MediaVersion]
        let selectedVersionID: String?
    }

    private func detailPlaybackOptions(
        for item: MediaItem
    ) -> DetailPlaybackOptions {
        let item = viewModel.episodeWithEnrichedBadges(item)
        let selection = playbackSelection(for: item)
        return DetailPlaybackOptions(
            sources: selection.serverChoices,
            selectedSourceAccountID: selection.source?.accountID
                ?? item.sourceAccountID,
            versions: selection.versions,
            selectedVersionID: selection.selectedVersionID
        )
    }

    private func detailPlayableItem(for item: MediaItem) -> MediaItem? {
        guard !isDiscoveryItem,
              item.kind == .movie
                || item.kind == .episode
                || item.kind == .video else {
            return nil
        }
        return playbackItem(for: item)
    }

    private func downloadSeason(
        _ season: MediaItem,
        episodes: [MediaItem],
        batchID: String?,
        batchKind: DownloadBatchKind,
        batchTitle: String,
        batchExpectedCount: Int,
        quality: DownloadQuality?
    ) async throws -> Int {
        let playableEpisodes = episodes
        guard let first = playableEpisodes.first,
              let provider = appModel.provider(for: first)
                ?? appModel.provider(for: season) else {
            throw PlozziOSSeasonDownloadError.serverUnavailable
        }
        let records = try await appModel.downloads.enqueueSeason(
            season: season,
            episodes: playableEpisodes,
            provider: provider,
            batchID: batchID,
            batchKind: batchKind,
            batchTitle: batchTitle,
            batchExpectedCount: batchExpectedCount,
            quality: quality
        )
        return records.count
    }

    private func downloadBatch(
        _ batches: [PlozziOSSeasonDownloadPrompt.Batch],
        batchID: String,
        batchKind: DownloadBatchKind,
        batchTitle: String,
        batchExpectedCount: Int,
        quality: DownloadQuality?
    ) async throws -> Int {
        let groups = try batches.map { batch in
            guard let first = batch.episodes.first,
                  let provider = appModel.provider(for: first)
                    ?? appModel.provider(for: batch.season) else {
                throw PlozziOSSeasonDownloadError.serverUnavailable
            }
            return PlozziOSDownloadsModel.BatchGroup(
                season: batch.season,
                episodes: batch.episodes,
                provider: provider
            )
        }
        let records = try await appModel.downloads.enqueueBatch(
            groups: groups,
            batchID: batchID,
            batchKind: batchKind,
            batchTitle: batchTitle,
            batchExpectedCount: batchExpectedCount,
            quality: quality
        )
        return records.count
    }

    private func downloadEpisode(
        _ episode: MediaItem,
        quality: DownloadQuality? = nil
    ) async throws {
        guard let provider = appModel.provider(for: episode) else {
            throw PlozziOSSeasonDownloadError.serverUnavailable
        }
        _ = try await appModel.downloads.enqueue(
            item: episode,
            provider: provider,
            quality: quality
        )
    }

    @ViewBuilder
    private func sourceAndVersionControls(for item: MediaItem) -> some View {
        let selection = playbackSelection(for: item)
        if selection.serverChoices.count > 1 || selection.versions.count > 1 {
            PlozziOSSourceVersionControls(
                sources: selection.serverChoices,
                selectedSourceID: selection.source?.accountID ?? item.sourceAccountID,
                versions: selection.versions,
                selectedVersionID: selection.selectedVersionID,
                onSelectSource: selectSource,
                onSelectVersion: { selectVersion($0, for: item) },
                loadVersions: viewModel.playbackVersionsLoader(for: item)
            )
        }
    }

    private struct PlozziOSDetailManagementActions: View {
        let item: MediaItem
        let handler: any MediaItemActionHandling

        private var actions: [MediaItemAction] {
            handler.actions(for: item, context: .none)
                .filter { !$0.isNavigation }
        }

        var body: some View {
            if !actions.isEmpty {
                Menu {
                    ForEach(actions) { action in
                        Button(action.title, systemImage: action.systemImage) {
                            handler.perform(action, on: item, context: .none)
                        }
                    }
                } label: {
                    Label("More Actions", systemImage: "ellipsis.circle")
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private func play(_ item: MediaItem, fromBeginning: Bool = false) {
        guard isMediaLinkCurrent() else { return }
        guard !appModel.isOfflineMode || !item.isTrailer else { return }
        guard !item.isTrailer || appModel.settings.heroBackground.settings.trailerSources.allows(item) else {
            PlozzLog.app.info("Trailer action suppressed by profile settings")
            return
        }
        if !item.opensExternalSource { playbackPreparation.handoff(item) }
        if item.isYouTubeTrailer {
            Task { await trailerOpening.open(item) }
            return
        }
        let origin = playlistOrigin?.containsSelection(item) == true ? playlistOrigin : nil
        let playlist: VideoPlaylistPlaybackContext?
        if let origin {
            guard let originProvider else {
                PlozzLog.app.error("Playlist playback has no authorized source provider")
                return
            }
            playlist = VideoPlaylistPlaybackContext(origin: origin, provider: originProvider)
        } else {
            playlist = nil
        }
        // A series can't be played directly (see `playbackTarget`), so resolve
        // its next-up episode first. Every other kind plays as-is.
        guard !item.kind.needsPlaybackTargetResolution else {
            if usesLinkedSelection(for: item), let linkedItem {
                guard linkAllowsPlayback(item, from: linkedItem) else { return }
                var request = PlozziOSPlaybackRequest(resolvedLinkItem: item)
                if fromBeginning { request.startPosition = 0 }
                presentPlay(request)
                return
            }
            presentPlay(PlozziOSPlaybackRequest(
                item: item,
                startPosition: fromBeginning ? 0 : (item.resumePosition ?? 0),
                versionPreferences: appModel.versionPreferences,
                playlist: playlist
            ))
            return
        }
        guard let provider = appModel.provider(for: item) else { return }
        let scope = appModel.navigationLibrariesScopeKey
        Task { @MainActor in
            guard let episode = await HeroPlayTargetResolver.playbackTarget(
                for: item,
                provider: provider
            ), !Task.isCancelled, appModel.navigationLibrariesScopeKey == scope,
               appModel.isActiveProfileAuthorized, isMediaLinkCurrent() else { return }
            if usesLinkedSelection(for: item) {
                guard linkAllowsPlayback(episode, from: item) else { return }
                var request = PlozziOSPlaybackRequest(resolvedLinkItem: episode)
                if fromBeginning { request.startPosition = 0 }
                presentPlay(request)
                return
            }
            presentPlay(PlozziOSPlaybackRequest(
                item: episode,
                startPosition: fromBeginning ? 0 : (episode.resumePosition ?? 0),
                versionPreferences: appModel.versionPreferences
            ))
        }
    }

    private func presentPlay(_ request: PlozziOSPlaybackRequest) {
        if request.item.opensExternalSource {
            guard let provider = appModel.provider(for: request.item) else {
                externalOpening.failed = true
                return
            }
            let profileID = appModel.profiles.activeProfileID
            Task {
                await externalOpening.open(request.item, provider: provider) {
                    appModel.profiles.activeProfileID == profileID && appModel.isActiveProfileAuthorized
                        && appModel.provider(for: request.item)?.session == provider.session && isMediaLinkCurrent()
                }
            }
            return
        }
        if request.item.effectiveDiscPlayback(default: appModel.settings.playback.settings.discPlayback) != .openMenu,
           appModel.settings.playback.settings.shouldAskBeforeResuming(at: request.startPosition) {
            pendingResumeRequest = request
        } else {
            playbackRequest = request
        }
    }

    private var availableSources: [MediaSourceRef] {
        viewModel.playbackSources
    }

    private func playbackSelection(for item: MediaItem) -> DetailPlaybackSelection.Resolution {
        DetailPlaybackSelection.resolve(
            for: item,
            sources: availableSources,
            sourceOverride: sourceOverride,
            versionOverride: versionOverride ?? (usesLinkedSelection(for: item) ? linkedItem?.selectedVersionID : nil),
            libraryOrigin: viewModel.originSourceAccountID,
            isLibraryOriginPinned: viewModel.isLibraryOriginPinned,
            preferences: appModel.versionPreferences,
            capabilities: capabilities
        )
    }

    private func playbackItem(for item: MediaItem) -> MediaItem {
        let item = viewModel.episodeWithEnrichedBadges(item)
        if sourceOverride == nil, versionOverride == nil, let linkedItem {
            if item.kind == .episode, linkedItem.kind.needsPlaybackTargetResolution,
               usesLinkedSelection(for: item) { return item }
            // Detail refresh and merged snapshots cannot substitute a sibling
            // edition. Only the user's own source/file picker releases the pin.
            return linkedItem
        }
        let selected = playbackSelection(for: item).playItem
        return PlaybackSourceSelection.bestPlayItem(
            selected,
            accounts: appModel.accountsProviders.resolvedActiveAccounts,
            identitySources: appModel.identityIndex.identitySourcesProvider
        )
    }

    private func usesLinkedSelection(for item: MediaItem) -> Bool {
        guard sourceOverride == nil, versionOverride == nil, let linkedItem,
              item.sourceAccountID == linkedItem.sourceAccountID else { return false }
        return item.id == linkedItem.id || (item.kind == .episode &&
            (linkedItem.kind == .series && item.seriesID == linkedItem.id
             || linkedItem.kind == .season && item.seasonID == linkedItem.id))
    }

    private func linkAllowsPlayback(_ target: MediaItem, from item: MediaItem) -> Bool {
        let scope = LibraryMatchScope(accountIDs: Set(appModel.accountsProviders.resolvedActiveAccounts.map(\.account.id)),
                                      disabledKeys: appModel.settings.homeVisibility.visibility.disabledKeys)
        return scope.allowsPlaybackTarget(target, for: item)
    }

    private func copyLinkAction(for root: MediaItem, target: MediaItem) -> (() -> Void)? {
        guard !isDiscoveryItem, !isPreparationSourceSwitching, appModel.allowsHomeContentAccess else { return nil }
        if sourceOverride == nil, versionOverride == nil, let linkedItem {
            return copyLink(for: linkedItem, source: nil, target: linkedItem,
                            versions: linkedItem.versions, explicitFile: linkedItem.selectedVersionID)
        }
        let selection = playbackSelection(for: target)
        let selectedFile = versionOverride ?? (target.explicitVersionSelection ? target.selectedVersionID : nil)
        return copyLink(for: root, source: selection.source, target: target,
                        versions: selection.versions, explicitFile: selectedFile)
    }

    private func copyLink(for root: MediaItem, source: MediaSourceRef?, target: MediaItem,
                          versions: [MediaVersion], explicitFile: String?) -> (() -> Void)? {
        guard let url = PlozziOSDetailLink.url(
            root: root, target: target, source: source,
            versions: versions, explicitVersionID: explicitFile,
            sourceID: { id in
                appModel.accountsProviders.resolvedActiveAccounts.first { $0.account.id == id }?.account.mediaLinkSourceID
            }
        ) else { return nil }
        let scope = appModel.navigationLibrariesScopeKey
        return {
            guard appModel.allowsHomeContentAccess, appModel.navigationLibrariesScopeKey == scope else { return }
            UIPasteboard.general.url = url
        }
    }

    private func downloadLookupID(for item: MediaItem) -> String {
        let playable = playbackItem(for: item)
        return [
            playable.sourceAccountID ?? "_",
            playable.id,
            playable.selectedVersionID ?? "_"
        ].joined(separator: "|")
    }

    private func selectSource(_ accountID: String) {
        playbackPreparation.invalidate()
        sourceOverride = accountID
        versionOverride = nil
        let generation = UUID()
        preparationSourceSwitch = generation
        isPreparationSourceSwitching = true
        Task { @MainActor in
            await viewModel.switchToSource(accountID: accountID)
            if preparationSourceSwitch == generation { isPreparationSourceSwitching = false }
        }
    }

    private func selectVersion(_ id: String, for item: MediaItem) {
        playbackPreparation.invalidate()
        versionOverride = id
        guard appModel.versionPreferences.shouldRememberVersion(for: item) else { return }
        let key = DetailPlaybackSelection.versionPreferenceKey(for: item)
        guard let version = detailPlaybackOptions(for: item).versions.first(where: { $0.id == id })
        else {
            appModel.versionPreferences.setPreferredVersionID(id, forTitle: key)
            appModel.versionPreferences.setPreferredVersionDescriptor(nil, forTitle: key)
            return
        }
        appModel.versionPreferences.rememberVersion(version, forTitle: key)
    }

    private var preparationItem: MediaItem? {
        guard !isDiscoveryItem, let detail = viewModel.state.value,
              let target = detail.item.kind == .series ? seriesPlayTarget : detail.item,
              !target.isUpcomingUnaired, !viewModel.hasNoPlaybackStreams(for: target),
              target.sourceAccountID == viewModel.currentSourceForDisplay?.accountID,
              detail.item.kind != .series || target.seriesID == detail.item.id else { return nil }
        return playbackItem(for: target)
    }

    private func beginRequest(_ item: MediaItem, seasons: [Int]? = nil) {
        guard !isRequesting, requestConfirmationItem == nil else { return }
        let context = appModel.plozziOSSeasonRequestContextID
        let selectedSeasons: [Int]?
        if let seasons {
            guard let detail = viewModel.state.value,
                  seasonRequestScope == seasonRequestScopeKey(for: detail),
                  SeasonRequestState.itemKey(for: item) == SeasonRequestState.itemKey(for: detail.item) else {
                seasonRequestRetryToken &+= 1
                return
            }
            let eligible = Set(
                seasonRequestState.availability?.requestableSeasonNumbers ?? []
            )
            let selected = Set(seasons).intersection(eligible).sorted()
            guard !selected.isEmpty else {
                seasonRequestRetryToken &+= 1
                return
            }
            selectedSeasons = selected
        } else {
            selectedSeasons = nil
        }
        if appModel.seerService.needsAdminConfirmation,
           appModel.profiles.profiles.count > 1 {
            requestConfirmationItem = item
            requestConfirmationSeasons = selectedSeasons
            requestConfirmationContext = context
        } else {
            Task { await request(item, seasons: selectedSeasons, context: context) }
        }
    }

    private func request(
        _ item: MediaItem,
        seasons: [Int]? = nil,
        context: String
    ) async {
        guard !isRequesting, item.kind != .movie || movieRequestStatus(for: item).isRequestable else { return }
        guard context == appModel.plozziOSSeasonRequestContextID else {
            requestError = "The request server or profile changed. Review the request and try again."
            return
        }
        guard let seerService else {
            requestError = "Connect Overseerr or Jellyseerr in Settings first."
            return
        }
        isRequesting = true
        requestError = nil
        defer { isRequesting = false }
        let requestScope = seasonRequestScope
        let requestProfileID = appModel.profiles.activeProfileID
        let requestGeneration = seerService.requestAuthorizationGeneration
        let outcome = await seerService.request(
            item,
            seasons: seasons,
            identity: appModel.activeSeerrRequestIdentity
        )
        guard requestProfileID == appModel.profiles.activeProfileID,
              requestGeneration == seerService.requestAuthorizationGeneration else { return }
        if case let .successElsewhere(message) = outcome {
            appModel.transientStatusPresenter.present(icon: "checkmark", text: message)
            return
        }
        guard context == appModel.plozziOSSeasonRequestContextID else { return }
        switch outcome {
        case .successElsewhere: break
        case let .success(status):
            if let seasons {
                guard requestScope == seasonRequestScope else { return }
                seasonRequestState.accept(seasons)
                seasonRequestRetryToken &+= 1
                await refreshSeasonRequestAvailability(for: item)
            } else {
                requestStatusOverride = status
                await viewModel.load()
            }
        case .failure(.alreadyRequested):
            if let seasons {
                guard requestScope == seasonRequestScope else { return }
                let refreshed = await refreshSeasonRequestAvailability(for: item)
                if refreshed { seasonRequestRetryToken &+= 1 }
                let stillRequestable = Set(
                    seasonRequestState.availability?
                        .requestableSeasonNumbers ?? []
                ).isDisjoint(with: seasons) == false
                if !refreshed || stillRequestable {
                    requestError =
                        "This season is already requested. Refresh status to see the latest state."
                }
            } else {
                // Seerr already tracks this title — the seeded availability was
                // stale. Pull the real status so the CTA reflects reality instead of
                // showing a misleading error.
                if let status = await appModel.seerService.availability(for: item) {
                    requestStatusOverride = status.0
                }
                await viewModel.load()
            }
        case .failure(.cancelled):
            break
        case let .failure(reason):
            requestError = reason.userMessage
        }
    }

    private func refreshVisibleSeasonRequests(
        for detail: ItemDetailViewModel.Detail
    ) async {
        let scope = seasonRequestScopeKey(for: detail)
        if seasonRequestScope != scope {
            if seasonRequestScope != nil, seasonSheet == .requests { seasonSheet = nil }
            seasonRequestScope = scope
            seasonRequestState.reset()
            caughtUpSeasonNumbers = []
            seasonRequestRefreshFailed = false
            isRefreshingSeasonRequests = false
            requestConfirmationItem = nil
            requestConfirmationSeasons = nil
            requestConfirmationContext = nil
        }
        guard scope != "disabled", scenePhase == .active, isDiscoveryItem || detail.childrenLoaded else { return }
        repeat {
            await refreshSeasonRequestAvailability(for: detail.item)
            guard !seasonRequestRefreshFailed,
                  let availability = seasonRequestState.availability,
                  availability.hasDownloadActivity || availability.seasons.contains(where: \.isInFlight),
                  !Task.isCancelled else {
                return
            }
            do {
                try await Task.sleep(for: .seconds(20))
            } catch {
                return
            }
        } while !Task.isCancelled
    }

    @discardableResult
    private func refreshSeasonRequestAvailability(
        for item: MediaItem
    ) async -> Bool {
        guard let detail = viewModel.state.value,
              detail.item.id == item.id else {
            return false
        }
        let scope = seasonRequestScopeKey(for: detail)
        let refreshID = UUID()
        seasonRequestRefreshID = refreshID
        guard scope != "disabled",
              let seerService,
              seerService.isConfigured else {
            seasonRequestState.reset()
            seasonRequestRefreshFailed = false
            isRefreshingSeasonRequests = false
            return false
        }
        isRefreshingSeasonRequests = true
        defer {
            if seasonRequestRefreshID == refreshID {
                isRefreshingSeasonRequests = false
            }
        }
        let refreshed = await seerService.requestAvailability(for: item)
        guard !Task.isCancelled,
              seasonRequestScope == scope,
              viewModel.state.value.map({ seasonRequestScopeKey(for: $0) }) == scope,
              seasonRequestRefreshID == refreshID,
              viewModel.state.value?.item.id == item.id else {
            return false
        }
        guard let refreshed else {
            seasonRequestRefreshFailed = true
            return false
        }
        guard let caughtUp = await verifiedCaughtUpSeasons(for: refreshed, detail: detail, scope: scope, refreshID: refreshID),
              !Task.isCancelled, seasonRequestRefreshID == refreshID,
              viewModel.state.value.map({ seasonRequestScopeKey(for: $0) }) == scope else { return false }
        // Publish the server status and the local evidence in the same update.
        seasonRequestState.apply(
            refreshed,
            presentInLibrary: viewModel.seriesLibraryChildren(for: detail).compactMap(\.seasonNumber)
        )
        caughtUpSeasonNumbers = caughtUp
        seasonRequestRefreshFailed = false
        return true
    }

    private func verifiedCaughtUpSeasons(
        for availability: MediaRequestAvailability, detail: ItemDetailViewModel.Detail, scope: String, refreshID: UUID
    ) async -> Set<Int>? {
        let pendingCoverage = availability.canonicalNumberedSeasons.filter { $0.status != .available }
        guard !pendingCoverage.isEmpty, !availability.hasDownloadActivity, availability.downloadProgress == nil,
              !isDiscoveryItem, pendingCoverage.allSatisfy(\.canVerifyReleasedEpisodes) else {
            return []
        }
        var caughtUp = Set<Int>()
        for season in pendingCoverage {
            var episodes = detail.children.filter { $0.kind == .episode && $0.seasonNumber == season.number }
            for container in detail.children where container.kind == .season && container.seasonNumber == season.number {
                await viewModel.loadEpisodes(for: container.id, rememberSeason: false)
                guard !Task.isCancelled, seasonRequestRefreshID == refreshID,
                      viewModel.state.value.map({ seasonRequestScopeKey(for: $0) }) == scope
                else { return nil }
                episodes += viewModel.seasonLoadState(for: container.id).authoritativeEpisodes ?? []
            }
            guard season.ownsReleasedEpisodes(in: episodes, for: detail.item) else { break }
            caughtUp.insert(season.number)
        }
        return caughtUp
    }

    private func seasonRequestScopeKey(
        for detail: ItemDetailViewModel.Detail
    ) -> String {
        guard seriesDownloadPresentation(for: detail).canRequestSeasons else {
            return "disabled"
        }
        return [
            appModel.plozziOSSeasonRequestContextID,
            detail.item.sourceAccountID ?? "_",
            detail.item.id,
            detail.item.providerIDs["Tmdb"] ?? "_"
        ].joined(separator: "|")
    }

    private func currentSeasonRequestAvailability(
        for detail: ItemDetailViewModel.Detail
    ) -> MediaRequestAvailability? {
        seasonRequestScope == seasonRequestScopeKey(for: detail)
            ? seasonRequestState.availability?.markingPresentInLibrary(
                viewModel.seriesLibraryChildren(for: detail).compactMap(\.seasonNumber)
            )
            : nil
    }

    private func currentSeasonRequestRefreshFailed(
        for detail: ItemDetailViewModel.Detail
    ) -> Bool {
        seasonRequestScope == seasonRequestScopeKey(for: detail)
            && seasonRequestRefreshFailed
    }

    private func seasonRequestRefreshKey(
        for detail: ItemDetailViewModel.Detail
    ) -> String {
        let seasons = detail.children.compactMap(\.seasonNumber)
            .map(String.init)
            .joined(separator: ",")
        return [
            seasonRequestScopeKey(for: detail),
            String(detail.childrenLoaded),
            seasons,
            String(seasonRequestRetryToken),
            scenePhase == .active ? "active" : "inactive"
        ].joined(separator: "|")
    }

    private func requestFailureMessage(_ reason: SeerRequestFailure) -> LocalizedStringResource {
        reason.userMessage
    }

    private var currentDownloadRecord: DownloadedMediaRecord? {
        guard let downloadRecord else { return nil }
        return appModel.downloads.records.first {
            $0.identityKey == downloadRecord.identityKey
        } ?? downloadRecord
    }

    private func download(_ item: MediaItem) async {
        do {
            guard let downloadProvider = appModel.provider(for: item) else {
                downloadError = "The selected server is no longer available."
                return
            }
            downloadRecord = try await appModel.downloads.enqueue(
                item: item,
                provider: downloadProvider
            )
            downloadError = nil
        } catch {
            downloadError = error.localizedDescription
        }
    }

    private func pauseDownload() async {
        guard let downloadRecord else { return }
        await appModel.downloads.pause(downloadRecord)
        self.downloadRecord = appModel.downloads.records.first {
            $0.identityKey == downloadRecord.identityKey
        }
    }

    private func resumeDownload() async {
        guard let downloadRecord else { return }
        await appModel.downloads.resume(downloadRecord)
        self.downloadRecord = appModel.downloads.records.first {
            $0.identityKey == downloadRecord.identityKey
        }
    }

    private func removeDownload(_ item: MediaItem) async {
        guard let downloadRecord else { return }
        await appModel.downloads.remove(downloadRecord)
        self.downloadRecord = await appModel.downloads
            .record(forSelectedVersionOf: item)
    }
}

/// Renders a `MediaVersion` title: the joined technical facts (or provider
/// name) verbatim when known, otherwise our own generic "Version" copy —
/// kept as a real resource here rather than baked into a `String` so it
/// translates like everything else.
private func versionTitleText(_ displayLabel: String?) -> Text {
    if let displayLabel {
        return Text(verbatim: displayLabel)
    }
    return Text("Version", comment: "Generic label for a playback version/source with no distinguishing facts (resolution, edition, etc.) known.")
}

private struct PlozziOSSourceVersionControls: View {
    let sources: [MediaSourceRef]
    let selectedSourceID: String?
    let versions: [MediaVersion]
    let selectedVersionID: String?
    let onSelectSource: (String) -> Void
    let onSelectVersion: (String) -> Void
    var loadVersions: MediaVersionInventoryLoader? = nil
    @State private var isVersionPickerPresented = false

    var body: some View {
        HStack(spacing: 12) {
            if sources.count > 1 {
                Menu {
                    ForEach(sources) { source in
                        Button {
                            onSelectSource(source.accountID)
                        } label: {
                            sourceSelectionLabel(
                                source,
                                selected: source.accountID == selectedSourceID
                            )
                        }
                    }
                } label: {
                    sourceMenuLabel(selectedSource)
                }
                .buttonStyle(.bordered)
            }

            if versions.count > 1 {
                Button {
                    isVersionPickerPresented = true
                } label: {
                    Label {
                        versionTitleText(selectedVersion?.displayLabel)
                    } icon: {
                        Image(systemName: "film.stack")
                    }
                }
                .buttonStyle(.bordered)
                .popover(
                    isPresented: $isVersionPickerPresented,
                    attachmentAnchor: .rect(.bounds),
                    arrowEdge: .top
                ) {
                    if let loadVersions {
                        MediaVersionPicker(
                            versions: versions, selectedVersionID: selectedVersionID,
                            loadVersions: loadVersions, onSelect: onSelectVersion
                        )
                        .presentationCompactAdaptation(.popover)
                    } else if let selectedVersion {
                        PlozziOSVersionPickerPopover(
                            versions: versions.sortedForPicker(),
                            selectedVersionID: selectedVersion.id,
                            onSelectVersion: onSelectVersion
                        )
                        .presentationCompactAdaptation(.popover)
                    }
                }
            }
        }
    }

    private var selectedSource: MediaSourceRef? {
        sources.first { $0.accountID == selectedSourceID }
    }

    private var selectedVersion: MediaVersion? {
        versions.first { $0.id == selectedVersionID } ?? versions.first
    }

    private func sourceMenuLabel(
        _ source: MediaSourceRef?
    ) -> some View {
        HStack(spacing: 8) {
            if let provider = source?.providerKind {
                ProviderBrandMark(
                    provider: provider,
                    size: 20,
                    showsBackground: false
                )
            }
            source.map { Text(verbatim: $0.displayName) } ?? Text("Server")
        }
    }

    private func sourceSelectionLabel(
        _ source: MediaSourceRef,
        selected: Bool
    ) -> some View {
        HStack(spacing: 8) {
            if let provider = source.providerKind {
                ProviderBrandMark(
                    provider: provider,
                    size: 18,
                    showsBackground: false
                )
            }
            Text(source.displayName)
            if selected {
                Image(systemName: "checkmark")
            }
        }
    }

}

struct PlozziOSVersionPickerPopover: View {
    let versions: [MediaVersion]
    let selectedVersionID: String
    let onSelectVersion: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(versions.sortedForPicker()) { version in
                    MediaVersionChoiceButton(
                        presentation: .init(version, locale: locale),
                        isSelected: version.id == selectedVersionID
                    ) {
                        onSelectVersion(version.id)
                        dismiss()
                    }
                    .accessibilityIdentifier("version-choice-\(version.id)")
                }
            }
            .padding(16)
        }
        .frame(minWidth: 320, idealWidth: 380, maxWidth: 440, maxHeight: 440)
    }
}

private struct PlozziOSRequestAction: View {
    let item: MediaItem
    let availability: MediaAvailabilityStatus
    let isRequesting: Bool
    let errorMessage: LocalizedStringResource?
    let actingName: String?
    let onRequest: (MediaItem) -> Void

    private var requestCTA: HeroCTA {
        MediaItem.heroCTA(
            availability: availability, downloadProgress: item.downloadProgress,
            hasValidatedPlayableSource: item.hasPlayableLibraryTarget(), seerConnected: true,
            releaseDate: item.releaseDate,
            hasDownloadActivity: item.hasRequestDownloadActivity == true
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch availability {
            case .unknown, .deleted:
                Button {
                    onRequest(item)
                } label: {
                    if isRequesting {
                        ProgressView()
                    } else {
                        Label(
                            item.kind == .series ? "Request Series" : "Request Movie",
                            systemImage: "plus.rectangle.on.folder"
                        )
                    }
                }
                .plozzActionButton(role: .primary)
                .disabled(isRequesting)
                if let actingName {
                    Text("Request as \(actingName)")
                        .font(.footnote)
                        .plozzForeground(.secondary)
                }
            case .pending:
                Label("Requested — awaiting approval", systemImage: "clock")
                    .foregroundStyle(.orange)
            case .processing:
                Label(
                    requestCTA == .awaitingRelease
                        ? HeroCTA.awaitingRelease.requestStatusTitle : "Library Request Processing",
                    systemImage: requestCTA == .awaitingRelease
                        ? "calendar" : "arrow.down.circle"
                )
                    .foregroundStyle(.secondary)
            case .partiallyAvailable:
                Label("Partially available", systemImage: "circle.lefthalf.filled")
                    .foregroundStyle(.green)
            case .available:
                Label("Available in your library", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }
}

struct PlozziOSRequestPresentation: ViewModifier {
    let isEnabled: Bool
    @Binding var error: LocalizedStringResource?
    @Binding var confirmationItem: MediaItem?
    @Binding var confirmationSeasons: [Int]?
    @Binding var confirmationContext: String?
    let onConfirm: (MediaItem, [Int]?, String) -> Void
    var errorTitle = Text(verbatim: "Seerr")

    func body(content: Content) -> some View {
        content
            .alert(
                errorTitle,
                isPresented: Binding(
                    get: { isEnabled && error != nil },
                    set: { if isEnabled && !$0 { error = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                error.map { Text($0) } ?? Text(verbatim: "")
            }
            .alert(
                "Request as Administrator?",
                isPresented: Binding(
                    get: { isEnabled && confirmationItem != nil },
                    set: { if isEnabled && !$0 { clearConfirmation() } }
                )
            ) {
                Button("Request as Administrator") {
                    guard let item = confirmationItem,
                          let context = confirmationContext else { return }
                    let seasons = confirmationSeasons
                    clearConfirmation()
                    onConfirm(item, seasons, context)
                }
                Button("Cancel", role: .cancel, action: clearConfirmation)
            } message: {
                Text(
                    """
                    This profile isn’t linked to a Seerr user. \
                    The request will use the unrestricted administrator account.
                    """
                )
            }
    }

    private func clearConfirmation() {
        confirmationItem = nil
        confirmationSeasons = nil
        confirmationContext = nil
    }
}

private struct PlozziOSDownloadAction: View {
    let item: MediaItem
    let record: DownloadedMediaRecord?
    let errorMessage: String?
    let onDownload: () -> Void
    let onPause: () -> Void
    let onResume: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if let record {
                    statusControl(record)
                } else {
                    Button(action: onDownload) {
                        Label("Download", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private func statusControl(_ record: DownloadedMediaRecord) -> some View {
        switch record.status {
        case .queued:
            Label("Queued", systemImage: "clock")
            Button("Cancel", role: .destructive, action: onRemove)
        case .preparing:
            Label("Preparing on server", systemImage: "gearshape.2")
            Button("Pause", action: onPause)
        case .downloading:
            ProgressView(value: record.fractionCompleted ?? 0)
                .frame(maxWidth: 240)
            Button("Pause", action: onPause)
        case .paused:
            Button("Resume Download", action: onResume)
            Button("Remove", role: .destructive, action: onRemove)
        case .failed:
            Button("Try Download Again", action: onResume)
            Button("Remove", role: .destructive, action: onRemove)
        case .completed:
            Label("Available Offline", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Button("Remove Download", role: .destructive, action: onRemove)
        }
    }
}

struct PlozziOSInlineSeriesBrowser: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedSeasonID: String?
    @State private var railTargetID: String?
    /// The season the resting target was settled from, so browsing elsewhere
    /// leaves the hero where the viewer actually is.
    @State private var resolvedSeasonID: String?
    /// Set only for an explicit opening route or a season-tab tap. Scrolling the
    /// episode rail is browsing, not a season choice, so a return refresh may
    /// still move to the server's current resume season.
    @State private var hasExplicitSeasonSelection: Bool

    let viewModel: ItemDetailViewModel
    let seasons: [MediaItem]
    let looseEpisodes: [MediaItem]
    let initialEpisode: MediaItem?
    let initialSeasonID: String?
    let onPlayTargetChange: (MediaItem?) -> Void
    let onPlay: (MediaItem, Bool) -> Void

    init(
        viewModel: ItemDetailViewModel,
        seasons: [MediaItem],
        looseEpisodes: [MediaItem],
        initialSeasonID: String?,
        initialEpisode: MediaItem?,
        onPlayTargetChange: @escaping (MediaItem?) -> Void,
        onPlay: @escaping (MediaItem, Bool) -> Void
    ) {
        self.viewModel = viewModel
        self.seasons = seasons
        self.looseEpisodes = looseEpisodes
        self.initialEpisode = initialEpisode
        self.initialSeasonID = initialSeasonID
        self.onPlayTargetChange = onPlayTargetChange
        self.onPlay = onPlay
        _selectedSeasonID = State(
            initialValue: SeriesEpisodeEntry.seasonID(
                initialEpisode: initialEpisode,
                initialSeasonID: initialSeasonID,
                seasons: seasons
            )
        )
        _railTargetID = State(initialValue: initialEpisode?.id)
        _hasExplicitSeasonSelection = State(
            initialValue: initialSeasonID != nil || initialEpisode != nil
        )
    }

    var body: some View {
        if !seasons.isEmpty || !looseEpisodes.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                // Detail-path telemetry anchor (PLZXFAN-gated; counts only). Fires
                // whenever a series page actually builds its episode browser, which
                // is the surface the "detail reflow" report is about; the return
                // refresh itself is logged by `DETAILRETURN`.
                Color.clear
                    .frame(width: 0, height: 0)
                    .onAppear {
                        if FanoutDiagnostics.isEnabled {
                            FanoutDiagnostics.emit(
                                "DETAILRAIL appeared seasons=\(seasons.count) "
                                + "loose=\(looseEpisodes.count) "
                                + "episodes=\(displayedEpisodes?.count ?? -1)"
                            )
                        }
                    }
                if !seasons.isEmpty {
                    PlozzContentTabs(
                        options: seasons, id: \.id, selection: selectedSeasonID,
                        horizontalInset: pageInset,
                        title: { Text(verbatim: $0.title) },
                        tabIdentifier: { "season-\($0.id)" }
                    ) { season in
                        hasExplicitSeasonSelection = true
                        selectedSeasonID = season.id
                    }
                    .accessibilityLabel("Season")
                    .accessibilityIdentifier("series-season-tabs")
                }

                PlozziOSInlineEpisodeRail(
                    episodes: displayedEpisodes,
                    isLoading: !seasons.isEmpty
                        && selectedSeasonID != nil
                        && displayedEpisodes == nil
                        // A cached page is being restored from disk: hold rather than
                        // paint a skeleton that would be replaced a moment later.
                        && !viewModel.isRestoringSnapshot,
                    // Reserve the rail's height on every load AND paint the
                    // shimmering placeholder cards while the episodes are in flight:
                    // an empty reserved band reads as broken, and the sweep is the
                    // only affordance saying the row is coming. The placeholder is
                    // present from the rail's first frame, so nothing appears or
                    // disappears mid-page — it is replaced in place by the cards.
                    showsSkeleton: true,
                    currentEpisodeID: railTargetID,
                    onInteraction: {},
                    onPlay: onPlay
                )
            }
            .onChange(of: openingSelectionKey, initial: true) { _, _ in
                let ids = seasons.map(\.id)
                selectedSeasonID = SeriesResume.openingSeasonID(
                    seasons: seasons,
                    episodes: looseEpisodes,
                    selectedSeasonID: selectedSeasonID,
                    preserveSelection: hasExplicitSeasonSelection,
                    initialSeasonID: initialSeasonID,
                    initialEpisode: initialEpisode,
                    resumeEpisode: viewModel.serverResumeEpisode
                )
                // A different set of season ids means a different server backing
                // this show, so the resume point has to be resolved again against
                // the new source. Leaving the pin in place left the Play button
                // stuck on the previous server's target — or missing entirely,
                // since none of those episode ids exist here.
                if !ids.contains(resolvedSeasonID ?? "") {
                    resolvedSeasonID = nil
                    railTargetID = nil
                }
                if !hasExplicitSeasonSelection, initialEpisode == nil {
                    resolvedSeasonID = nil
                    if let series = viewModel.state.value?.item,
                       let seed = SeriesEpisodeEntry.openingSeed(
                           for: series, initialEpisode: initialEpisode,
                           initialSeasonID: initialSeasonID, resumeEpisode: viewModel.serverResumeEpisode
                       ) {
                        onPlayTargetChange(seed)
                    } else {
                        publishPlayTarget()
                    }
                }
            }
            // Key the load to the season *and* the season list. The first task can
            // run before the children publish (the browser is mounted as soon as the
            // hero does), in which case the container check returns without loading;
            // the id then never changed, so the rail stayed on its skeleton until the
            // viewer switched seasons and back. Re-run when the season set lands too.
            .task(id: seasonEpisodeLoadKey) {
                if let selectedSeasonID {
                    await viewModel.loadEpisodes(for: selectedSeasonID)
                    // A transient failed/aborted first request leaves the season
                    // unloaded with the same task key; retry once so the rail does
                    // not require switching seasons to recover.
                    if !Task.isCancelled, viewModel.episodes(for: selectedSeasonID) == nil {
                        await viewModel.loadEpisodes(for: selectedSeasonID, forceRefresh: true)
                    }
                }
                publishPlayTarget()
            }
            .onAppear {
                // Returning from the player (or any covered state) resumes the model
                // after a season task may already have exited while suspended.
                if let selectedSeasonID, viewModel.episodes(for: selectedSeasonID) == nil {
                    Task { await viewModel.loadEpisodes(for: selectedSeasonID) }
                }
            }
            .onChange(of: displayedEpisodes, initial: true) {
                publishPlayTarget()
            }
            // Rail telemetry (PLZXFAN-gated; counts only). The detail half of the
            // reported reflow is unmeasured, and this is its gate: the rail paints a
            // skeleton exactly when `displayedEpisodes == nil`, and a return refresh
            // that clears the season list would make it reappear under the viewer.
            // Cards-arrived trace: pairs with DETAILVIEW's timestamp to give the
            // real open latency (item -> seasons -> episodes) instead of a guess.
            .onChange(of: displayedEpisodes?.count ?? -1, initial: true) { _, count in
                guard FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit("DETAILCARDS t=\(stamp) count=\(count)")
            }
            // Cast and Related arrive from their own network round trips, so they get
            // their own arrival timestamps: "cast is slow" is only actionable with a
            // number next to DETAILVIEW's.
            .onChange(of: viewModel.state.value?.item.detailCredits.count ?? -1, initial: true) { _, count in
                guard FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit("DETAILCAST t=\(stamp) count=\(count)")
            }
            .onChange(of: viewModel.relatedTitlesLoader?.entries.count ?? -1, initial: true) { _, count in
                guard FanoutDiagnostics.isEnabled else { return }
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit("DETAILRELATED t=\(stamp) count=\(count)")
            }
            .onChange(
                of: !seasons.isEmpty && selectedSeasonID != nil && displayedEpisodes == nil
                    && !viewModel.isRestoringSnapshot && hasExplicitSeasonSelection,
                initial: true
            ) { _, skeleton in
                if FanoutDiagnostics.isEnabled {
                    FanoutDiagnostics.emit(
                        "DETAILRAIL t=\(Int(ProcessInfo.processInfo.systemUptime * 1000)) skeleton=\(skeleton) "
                        + "episodes=\(displayedEpisodes?.count ?? -1) "
                        + "seasons=\(seasons.count) "
                        + "loose=\(looseEpisodes.count)"
                    )
                }
            }
        }
    }

    private var seasonEpisodeLoadKey: String {
        "\(selectedSeasonID ?? "-")#\(seasons.map(\.id).joined(separator: ","))"
    }

    private var openingSelectionKey: String {
        let resume = viewModel.serverResumeEpisode
        return "\(seasons.map(\.id).joined(separator: ","))#\(resume?.id ?? "")#\(resume?.resumePosition ?? 0)"
    }

    private var displayedEpisodes: [MediaItem]? {
        guard let owned = ownedEpisodes else { return nil }
        return owned + upcomingPlaceholders(after: owned)
    }

    private var ownedEpisodes: [MediaItem]? {
        if seasons.isEmpty {
            return looseEpisodes
        }
        guard let selectedSeasonID else { return nil }
        return viewModel.episodes(for: selectedSeasonID)
    }

    /// The selected season's unreleased episodes, appended after the owned ones as
    /// non-playable entries — the same treatment tvOS gives them, so a show mid-run
    /// shows what is still to come rather than ending at the last file on disk.
    private func upcomingPlaceholders(after owned: [MediaItem]) -> [MediaItem] {
        guard let schedule = viewModel.state.value?.upcomingSchedule,
              !schedule.upcomingEpisodes.isEmpty else { return [] }
        let seasonNumber = selectedSeasonID
            .flatMap { id in seasons.first { $0.id == id } }?
            .seasonNumber
        guard let series = viewModel.state.value?.item else { return [] }
        return SeriesUpcoming.placeholders(
            for: seasonNumber,
            seriesID: series.id,
            seriesTitle: series.title,
            ownedEpisodes: owned,
            schedule: schedule.upcomingEpisodes,
            seriesArtwork: series
        )
    }

    private var pageInset: CGFloat {
        PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass)
    }

    /// Browsing another season does not change the pinned Play/Resume target.
    private func publishPlayTarget() {
        // `displayedEpisodes` is nil only while a season is loading — switching
        // season or server passes through it. Publishing nil there cleared the
        // Play button, and the pin below then prevented it ever coming back, so
        // the button stayed gone until the original season was revisited. Hold
        // the last good target across the gap instead; an *empty* season is a
        // loaded empty array, which still publishes.
        guard let displayedEpisodes else { return }
        // An explicitly opened episode outranks the resume point.
        if let loaded = SeriesEpisodeEntry.resolvedOpeningEpisode(
            initialEpisode: initialEpisode,
            initialSeasonID: initialSeasonID,
            resumeEpisode: viewModel.serverResumeEpisode,
            in: displayedEpisodes
        ) {
            resolvedSeasonID = selectedSeasonID
            railTargetID = loaded.id
            onPlayTargetChange(loaded)
            return
        }
        // Already settled from the opening season: a later season change is
        // browsing, not a new resume point.
        if let resolvedSeasonID, resolvedSeasonID != selectedSeasonID { return }
        resolvedSeasonID = selectedSeasonID

        let hasResumePoint = SeriesResume.hasStarted(seasons: seasons, episodes: displayedEpisodes)
            && !SeriesResume.isFinished(seasons: seasons, episodes: displayedEpisodes)
        // Both "never started" and "finished" mean start from the beginning, so
        // Play takes the first episode rather than `nextUp`, which returns the
        // finale once everything is played.
        let target = hasResumePoint
            ? SeriesResume.nextUp(in: displayedEpisodes)
            : displayedEpisodes.first
        railTargetID = target?.id
        onPlayTargetChange(target)
    }
}

private enum PlozziOSSeasonDownloadError: LocalizedError {
    case serverUnavailable

    var errorDescription: LocalizedStringResource? {
        switch self {
        case .serverUnavailable:
            return "The selected server is no longer available."
        }
    }
}

private enum PlozziOSSeasonPickerMode: Identifiable {
    case requests, downloads
    var id: Self { self }
}

private struct PlozziOSSeriesDownloadPicker: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(PlozziOSAppModel.self) private var appModel
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var prompt: PlozziOSSeasonDownloadPrompt?

    let series: MediaItem
    let seasons: [MediaItem]
    let looseEpisodes: [MediaItem]
    let isLoadingLibrary: Bool
    let libraryLoadFailed: Bool
    let onRetryLibrary: () async -> Void
    let viewModel: ItemDetailViewModel
    let mode: PlozziOSSeasonPickerMode
    let seasonRequestAvailability: MediaRequestAvailability?
    let isRequestingSeasons: Bool
    let isRefreshingSeasons: Bool
    let seasonRequestRefreshFailed: Bool
    let requestActingName: String?
    let onRefreshSeasonRequests: () -> Void
    let onRequestSeasons: ([Int]) -> Void
    let onDownloadBatch: (
        [PlozziOSSeasonDownloadPrompt.Batch],
        String,
        DownloadBatchKind,
        String,
        Int,
        DownloadQuality?
    ) async throws -> Int
    let onDownloadSeason: (
        MediaItem,
        [MediaItem],
        String?,
        DownloadBatchKind,
        String,
        Int,
        DownloadQuality?
    ) async throws -> Int
    let onDownloadEpisode: (MediaItem, DownloadQuality?) async throws -> Void

    private var seasonList: SeriesDownloadSeasons {
        SeriesDownloadSeasons(
            librarySeasons: seasons, looseEpisodes: looseEpisodes,
            requestAvailability: mode == .requests ? seasonRequestAvailability : nil
        )
    }

    private var isPreparingBulkDownload: Bool {
        isBusy && prompt?.isBulk != false
    }

    private var preparingEpisodeIDs: Set<String> {
        prompt?.preparingEpisodeIDs ?? []
    }

    var body: some View {
        let seasonList = self.seasonList
        NavigationStack {
            SettingsGroupedSheetList {
                SeriesDownloadActions(
                    hasDownloads: mode == .downloads && (!seasonList.rows.isEmpty || !seasonList.unassignedEpisodes.isEmpty
                        || activeShowBatchID != nil || pausedShowBatchID != nil),
                    canRequestSeasons: mode == .requests && !isLoadingLibrary && !libraryLoadFailed,
                    availability: seasonList.requestAvailability,
                    isSubmitting: isRequestingSeasons,
                    isRefreshing: isRefreshingSeasons,
                    refreshFailed: seasonRequestRefreshFailed,
                    actingName: requestActingName,
                    onRefresh: onRefreshSeasonRequests,
                    onRequest: onRequestSeasons
                ) {
                    PlozziOSShowDownloadAction(
                        series: series, seasons: seasons, looseEpisodes: looseEpisodes,
                        viewModel: viewModel, isBusy: isPreparingBulkDownload, onDownload: beginShowDownload
                    )
                    .disabled((isLoadingLibrary || libraryLoadFailed) && activeShowBatchID == nil && pausedShowBatchID == nil)
                }

                if libraryLoadFailed {
                    InlineErrorMessage(Text("Unable to load episodes"))
                    Button("Retry") { Task { await onRetryLibrary() } }
                } else if isLoadingLibrary {
                    ProgressView("Loading episodes")
                } else if mode == .downloads && seasonList.rows.isEmpty && seasonList.unassignedEpisodes.isEmpty {
                    ContentUnavailableView("No Downloads Available", systemImage: "arrow.down.circle")
                }

                if !seasonList.rows.isEmpty {
                    Section {
                        ForEach(seasonList.rows) { row in
                            seasonRow(row)
                        }
                    } header: {
                        Text("Seasons")
                    }
                }

                if !seasonList.unassignedEpisodes.isEmpty {
                    Section("Episodes") {
                        let groups = EpisodeDownloadSelection.groupedItems(seasonList.unassignedEpisodes)
                        ForEach(groups.indices, id: \.self) { index in
                            if let episode = groups[index].first {
                                PlozziOSEpisodeDownloadRow(
                                    episode: episode, alternatives: groups[index],
                                    preparingEpisodeIDs: preparingEpisodeIDs,
                                    isBusy: isBusy, onDownload: mode == .downloads ? beginEpisodeDownload : nil
                                )
                            }
                        }
                    }
                }
            }
            .contentMargins(.top, 12, for: .scrollContent)
            .listSectionSpacing(16)
            .navigationTitle(mode == .downloads ? Text("Downloads") : Text("Requests"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        dismiss()
                    }
                    .disabled(isBusy)
                }
                if mode == .requests {
                    ToolbarItem(placement: .topBarTrailing) {
                        SeasonRequestRefreshButton(
                            isRefreshing: isRefreshingSeasons,
                            isSubmitting: isRequestingSeasons,
                            onRefresh: onRefreshSeasonRequests
                        )
                    }
                }
            }
        }
        .interactiveDismissDisabled(isBusy)
        .background {
            if let prompt {
                PlozziOSDownloadSelectionSheet(
                    title: prompt.title, items: prompt.batches.flatMap(\.episodes),
                    resolvesSingleItem: !prompt.isBulk, isBulk: prompt.isBulk,
                    onFinish: { self.prompt = nil }
                ) { options, quality in
                    try await performDownload(prompt, options: options, quality: quality)
                }
                .id(prompt.id)
            }
        }
        .alert(
            "Download Failed",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func seasonRow(_ row: SeriesDownloadSeason) -> some View {
        if row.hasLibraryContent {
            NavigationLink {
                seasonDestination(row)
            } label: {
                if mode == .downloads {
                    PlozziOSSeasonDownloadRow(row: row, series: series, viewModel: viewModel)
                } else {
                    PlozziOSSeasonRequestRow(row: row, series: series, isRequesting: isRequestingSeasons, onRequest: onRequestSeasons)
                }
            }
        } else {
            PlozziOSSeasonRequestRow(
                row: row, series: series, isRequesting: isRequestingSeasons, onRequest: onRequestSeasons
            )
            .disabled(isLoadingLibrary || libraryLoadFailed)
        }
    }

    @ViewBuilder
    private func seasonDestination(_ row: SeriesDownloadSeason) -> some View {
        if row.librarySeasons.count > 1
            || (!row.librarySeasons.isEmpty && !row.looseEpisodes.isEmpty) {
            SettingsGroupedSheetList {
                NavigationLink("All Episodes and Versions") {
                    seasonPicker(row)
                }
                ForEach(row.librarySeasons, id: \.stablePresentationID) { librarySeason in
                    NavigationLink {
                        seasonPicker(row, selection: .library(librarySeason.stablePresentationID))
                    } label: {
                        Text(verbatim: librarySeason.title)
                    }
                }
                if !row.looseEpisodes.isEmpty {
                    NavigationLink("Other Episodes") {
                        seasonPicker(row, selection: .loose)
                    }
                }
            }
            .navigationTitle(Text(row.title))
            .navigationBarTitleDisplayMode(.inline)
        } else {
            seasonPicker(row)
        }
    }

    private func seasonPicker(
        _ row: SeriesDownloadSeason,
        selection: PlozziOSSeasonDownloadSelection = .all
    ) -> some View {
        let container: MediaItem
        switch selection {
        case .all: container = row.librarySeasons.first ?? series
        case .loose: container = series
        case .library(let id):
            container = row.librarySeasons.first { $0.stablePresentationID == id } ?? series
        }
        return PlozziOSSeasonDownloadPicker(
            series: series,
            season: row,
            selection: selection,
            viewModel: viewModel,
            isBusy: isBusy,
            isPreparingBulkDownload: isPreparingBulkDownload,
            preparingEpisodeIDs: preparingEpisodeIDs,
            mode: mode,
            requestState: seasonList.rows.first { $0.id == row.id }?.requestState,
            isRequestingSeasons: isRequestingSeasons,
            isRefreshingSeasons: isRefreshingSeasons,
            seasonRequestRefreshFailed: seasonRequestRefreshFailed,
            requestActingName: requestActingName,
            onRefreshSeasonRequests: onRefreshSeasonRequests,
            onRequestSeason: {
                if let number = row.number { onRequestSeasons([number]) }
            },
            onDownloadSeason: {
                beginSeasonDownload(container, title: row.title, episodes: $0)
            },
            onDownloadEpisode: mode == .downloads ? beginEpisodeDownload : nil
        )
    }

    private func beginShowDownload() {
        guard prompt == nil, !isBusy else { return }
        if let batchID = activeShowBatchID {
            Task { await appModel.downloads.pauseBatch(batchID) }
            return
        }
        if let batchID = pausedShowBatchID {
            Task { await appModel.downloads.resumeBatch(batchID) }
            return
        }
        isBusy = true
        Task {
            let profileID = appModel.profiles.activeProfileID
            defer { isBusy = false }
            var batches: [PlozziOSSeasonDownloadPrompt.Batch] = []
            var seen = Set<String>()
            for season in seasons where season.locallyValidatedPlayableSource {
                await viewModel.loadEpisodes(for: season.id)
                guard appModel.profiles.activeProfileID == profileID,
                      appModel.isActiveProfileAuthorized, !Task.isCancelled else { return }
                guard let episodes = viewModel.seasonLoadState(for: season.id)
                    .authoritativeEpisodes else {
                    errorMessage =
                        "Couldn’t load \(season.title). Check the server and try again."
                    return
                }
                let available = SeasonEpisodeList.downloadableEpisodes(from: episodes, for: series)
                    .filter { seen.insert($0.stablePresentationID).inserted }
                if !available.isEmpty {
                    batches.append(.init(season: season, episodes: available))
                }
            }
            let availableLoose = SeasonEpisodeList.downloadableEpisodes(from: looseEpisodes, for: series)
                .filter { seen.insert($0.stablePresentationID).inserted }
            if !availableLoose.isEmpty {
                batches.append(.init(season: series, episodes: availableLoose))
            }

            guard appModel.profiles.activeProfileID == profileID,
                  appModel.isActiveProfileAuthorized, !Task.isCancelled else { return }
            guard !batches.isEmpty else {
                errorMessage = "This show has no episodes available to download."
                return
            }
            prompt = PlozziOSSeasonDownloadPrompt(
                scope: .show(series.title),
                batches: batches
            )
        }
    }

    private func beginSeasonDownload(
        _ season: MediaItem,
        title: SeriesDownloadSeasonTitle,
        episodes: [MediaItem]
    ) {
        guard !episodes.isEmpty, prompt == nil else { return }
        prompt = PlozziOSSeasonDownloadPrompt(
            scope: .season(title), batches: [.init(season: season, episodes: episodes)]
        )
    }

    private func beginEpisodeDownload(_ episodes: [MediaItem]) {
        guard let episode = episodes.first, prompt == nil else { return }
        let spoilers = appModel.settings.spoilers.settings
        let title = spoilers.shouldHideText(for: episode)
            ? String(localized: spoilers.maskedTitle(for: episode)) // l10n:content - stored prompt title
            : episode.title
        prompt = PlozziOSSeasonDownloadPrompt(
            scope: .episode(title),
            batches: [.init(season: series, episodes: episodes)]
        )
    }

    private func performDownload(
        _ prompt: PlozziOSSeasonDownloadPrompt,
        options: [EpisodeDownloadSelection.Option],
        quality: DownloadQuality
    ) async throws {
        guard !options.isEmpty else {
            throw PlozziOSDownloadError.unavailable("Select at least one version.")
        }
        isBusy = true
        defer { isBusy = false }
        if case .episode = prompt.scope, options.count == 1, let option = options.first {
            try await onDownloadEpisode(option.item, quality)
            return
        }
        let batchKind: DownloadBatchKind
        let batchTitle: String
        switch prompt.scope {
        case .season(let title):
            batchKind = .season
            switch title {
            case .content(let value):
                batchTitle = value
            case .localized(var resource):
                resource.locale = locale
                batchTitle = String(localized: resource) // l10n:content - persisted batch label
            }
        case .episode(let title):
            batchKind = .season
            batchTitle = title
        case .show(let title):
            batchKind = .show
            batchTitle = title
        }
        var seen = Set<String>()
        let batches: [PlozziOSSeasonDownloadPrompt.Batch]
        if case .episode = prompt.scope, let batch = prompt.batches.first {
            batches = [.init(season: batch.season, episodes: options.map(\.item))]
        } else {
            batches = prompt.batches.compactMap { batch -> PlozziOSSeasonDownloadPrompt.Batch? in
                let origins = Set(batch.episodes.map(\.stablePresentationID))
                let episodes = options.filter {
                    origins.contains($0.originID) && seen.insert($0.id).inserted
                }.map(\.item)
                return episodes.isEmpty ? nil : .init(season: batch.season, episodes: episodes)
            }
        }
        guard batches.reduce(0, { $0 + $1.episodes.count }) == options.count else {
            throw PlozziOSDownloadError.unavailable("The episode selection changed. Open Downloads and try again.")
        }
        _ = try await onDownloadBatch(
            batches, UUID().uuidString, batchKind, batchTitle, options.count, quality
        )
    }

    private var showBatchRecords: [DownloadedMediaRecord] {
        matchingDownloadRecords(
            downloads: appModel.downloads, episodes: nil, seriesID: series.id,
            sourceAccountID: series.sourceAccountID, seasonNumber: nil
        ).filter { $0.batchKind == .show }
    }

    private var activeShowBatchID: String? {
        showBatchRecords.first { $0.status.isActive }?.batchID
    }

    private var pausedShowBatchID: String? {
        guard activeShowBatchID == nil else { return nil }
        return showBatchRecords.first { $0.status == .paused }?.batchID
    }
}

private struct PlozziOSShowDownloadAction: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let series: MediaItem
    let seasons: [MediaItem]
    let looseEpisodes: [MediaItem]
    let viewModel: ItemDetailViewModel
    let isBusy: Bool
    let onDownload: () -> Void

    private var episodes: [MediaItem]? {
        let librarySeasons = seasons.filter(\.locallyValidatedPlayableSource)
        if librarySeasons.allSatisfy({
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes != nil
        }) {
            let candidates = librarySeasons.flatMap {
                viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes ?? []
            } + looseEpisodes
            return SeasonEpisodeList.downloadableEpisodes(from: candidates, for: series)
        } else {
            return nil
        }
    }

    var body: some View {
        let episodes = self.episodes
        let records = matchingDownloadRecords(
            downloads: appModel.downloads,
            episodes: episodes,
            seriesID: series.id,
            sourceAccountID: series.sourceAccountID,
            seasonNumber: nil
        )
        let state = downloadCollectionBadgeState(
            records: records,
            expectedCount: episodes?.count,
            scopeKind: .show,
            allEpisodesDownloaded: episodes.map { allDownloadEpisodesCompleted($0, downloads: appModel.downloads) }
        )
        let allRecords = matchingDownloadRecords(
            downloads: appModel.downloads, episodes: nil, seriesID: series.id,
            sourceAccountID: series.sourceAccountID, seasonNumber: nil
        )
        let batch = allRecords.filter { $0.batchKind == .show }
        let action: SeriesDownloadAction = isBusy ? .preparing
            : batch.contains { $0.status.isActive && $0.batchID != nil } ? .pause
            : batch.contains { $0.status == .paused && $0.batchID != nil } ? .resume : .download
        let completedCount = allRecords.filter { $0.status == .completed }.count
        let seasonCount = SeriesDownloadSeasons(
            librarySeasons: seasons, looseEpisodes: looseEpisodes, requestAvailability: nil
        ).rows.count
        PlozziOSShowDownloadActionLabel(
            title: Text(verbatim: series.title),
            seasonCount: seasonCount,
            completedCount: state == nil ? completedCount : 0
        ) {
            PlozziOSDownloadThumbnail(item: series, style: .season)
        } accessory: {
            if state == .completed, !isBusy {
                PlozziOSBulkDownloadActionControl(action: action, state: state)
            } else {
                Button(action: onDownload) {
                    PlozziOSBulkDownloadActionControl(action: action, state: state)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(action.title))
                .disabled(!action.isEnabled)
            }
        }
    }
}

private struct PlozziOSSeasonDownloadRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel

    let row: SeriesDownloadSeason
    let series: MediaItem
    let viewModel: ItemDetailViewModel

    var body: some View {
        let downloadState = self.downloadState
        SeasonDownloadRowContent(
            title: Text(row.title),
            status: row.statusTitle,
            statusSystemImage: row.statusSystemImage,
            showsRequestAction: row.canRequest,
            completedDownloadCount: downloadState == nil ? completedEpisodeCount : 0
        ) {
            PlozziOSSeasonRowArtwork(row: row, series: series)
        } accessory: {
            if let downloadState {
                PlozziOSDownloadControl(state: downloadState)
            }
        }
    }

    private var episodes: [MediaItem]? {
        guard row.librarySeasons.allSatisfy({
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes != nil
        }) else { return nil }
        let candidates = row.librarySeasons.flatMap {
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes ?? []
        } + row.looseEpisodes
        return SeasonEpisodeList.downloadableEpisodes(from: candidates, for: series)
    }

    private var downloadRecords: [DownloadedMediaRecord] {
        guard row.hasLibraryContent else { return [] }
        guard row.number != nil || episodes != nil else { return [] }
        return matchingDownloadRecords(
            downloads: appModel.downloads,
            episodes: episodes,
            seriesID: row.librarySeasons.first?.seriesID ?? series.id,
            sourceAccountID: row.librarySeasons.first?.sourceAccountID ?? series.sourceAccountID,
            seasonNumber: row.number
        )
    }

    private var downloadState: MediaDownloadBadgeState? {
        downloadCollectionBadgeState(
            records: downloadRecords,
            expectedCount: episodes?.count,
            scopeKind: .season,
            allEpisodesDownloaded: episodes.map { allDownloadEpisodesCompleted($0, downloads: appModel.downloads) }
        )
    }

    private var completedEpisodeCount: Int {
        downloadRecords.filter { $0.status == .completed }.count
    }
}

private enum PlozziOSSeasonDownloadSelection: Equatable {
    case all
    case library(String)
    case loose
}

private enum PlozziOSSeasonEpisodeEntry: Identifiable {
    case roster(SeasonEpisodeRow)
    case library([MediaItem])
    case unavailable(MediaItem)

    var id: String {
        switch self {
        case .roster(let row): "roster:\(row.id)"
        case .library(let items): "library:\(items.first?.stablePresentationID ?? "")"
        case .unavailable(let episode): "unavailable:\(episode.stablePresentationID)"
        }
    }

    var episodeNumber: Int? {
        switch self {
        case .roster(let row): row.episodeNumber
        case .library(let items): items.first?.episodeNumber
        case .unavailable(let episode): episode.episodeNumber
        }
    }
}

private struct PlozziOSSeasonDownloadPicker: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var loadedMetadataContext: String?
    @State private var isRefreshingEpisodes = false

    let series: MediaItem
    let season: SeriesDownloadSeason
    let selection: PlozziOSSeasonDownloadSelection
    let viewModel: ItemDetailViewModel
    let isBusy: Bool
    let isPreparingBulkDownload: Bool
    let preparingEpisodeIDs: Set<String>
    let mode: PlozziOSSeasonPickerMode
    let requestState: MediaSeasonRequestState?
    let isRequestingSeasons: Bool
    let isRefreshingSeasons: Bool
    let seasonRequestRefreshFailed: Bool
    let requestActingName: String?
    let onRefreshSeasonRequests: () -> Void
    let onRequestSeason: () -> Void
    let onDownloadSeason: ([MediaItem]) -> Void
    let onDownloadEpisode: (([MediaItem]) -> Void)?

    private var selectedLibrarySeasons: [MediaItem] {
        switch selection {
        case .all: season.librarySeasons
        case .library(let id): season.librarySeasons.filter { $0.stablePresentationID == id }
        case .loose: []
        }
    }

    private var selectionIsAvailable: Bool {
        if case .library = selection { return !selectedLibrarySeasons.isEmpty }
        return true
    }

    private var episodeContainerKey: String {
        let containers = season.librarySeasons.map(\.stablePresentationID).joined(separator: "|")
        return "\(series.stablePresentationID)|\(season.id)|\(containers)|\(needsLooseEpisodeLoad)"
    }

    private var hasLoadedLibrary: Bool {
        season.librarySeasons.allSatisfy {
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes != nil
        } && (!needsLooseEpisodeLoad || viewModel.seasonLoadState(for: series.id).authoritativeEpisodes != nil)
    }

    private var needsLooseEpisodeLoad: Bool {
        !season.looseEpisodes.isEmpty || season.librarySeasons.isEmpty
    }

    private var libraryLoadFailed: Bool {
        let containers = season.librarySeasons.map(\.id) + (needsLooseEpisodeLoad ? [series.id] : [])
        return containers.contains {
            if case .failed = viewModel.seasonLoadState(for: $0) { return true }
            return false
        }
    }

    private var libraryEpisodes: [MediaItem] {
        let nested = season.librarySeasons.flatMap {
            viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes ?? []
        }
        let loose = needsLooseEpisodeLoad
            ? (viewModel.seasonLoadState(for: series.id).authoritativeEpisodes ?? []).filter {
                $0.kind == .episode && $0.seasonNumber == season.number
            }
            : []
        return nested + loose
    }

    private var selectedEpisodeIDs: Set<String> {
        let candidates: [MediaItem]
        switch selection {
        case .all:
            candidates = libraryEpisodes
        case .library:
            candidates = selectedLibrarySeasons.flatMap {
                viewModel.seasonLoadState(for: $0.id).authoritativeEpisodes ?? []
            }
        case .loose:
            candidates = (viewModel.seasonLoadState(for: series.id).authoritativeEpisodes ?? [])
                .filter { $0.kind == .episode && $0.seasonNumber == season.number }
        }
        return Set(SeasonEpisodeList.downloadableEpisodes(from: candidates, for: series).map(\.stablePresentationID))
    }

    private var navigationTitle: Text {
        switch selection {
        case .all: Text(season.title)
        case .loose: Text("Other Episodes")
        case .library:
            selectedLibrarySeasons.first.map { Text(verbatim: $0.title) } ?? Text(season.title)
        }
    }

    private var metadataContext: String {
        "\(appModel.plozziOSSeasonRequestContextID)|\(SeasonRequestState.itemKey(for: series))|\(season.id)"
    }

    private var isCurrentSeries: Bool {
        viewModel.state.value.map {
            SeasonRequestState.itemKey(for: $0.item) == SeasonRequestState.itemKey(for: series)
        } == true
    }

    private var metadataState: SeasonEpisodeRosterLoadState {
        guard mode == .requests, let number = season.number else { return .unavailable }
        guard loadedMetadataContext == metadataContext else { return .loading }
        return viewModel.seasonEpisodeRosterState(for: number)
    }

    var body: some View {
        Group {
            if !selectionIsAvailable {
                ContentUnavailableView(
                    "Season Changed", systemImage: "arrow.clockwise",
                    description: Text("Go back and select a current season version.")
                )
            } else if libraryLoadFailed {
                ContentUnavailableView {
                    Label("Couldn’t Load Episodes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Check the server and try again.")
                } actions: {
                    Button("Try Again") {
                        Task { await loadLibrary(forceRefresh: true) }
                    }
                }
            } else if !hasLoadedLibrary {
                ProgressView("Loading Episodes")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let episodes = SeasonEpisodeList(
                    series: series, seasonNumber: season.number,
                    libraryEpisodes: libraryEpisodes, roster: metadataState.roster
                )
                let downloadable = mode == .downloads ? downloadableEpisodes(in: episodes) : []
                let entries = episodeEntries(in: episodes)
                SettingsGroupedSheetList {
                    Section {
                        if !downloadable.isEmpty {
                            PlozziOSSeasonDownloadAction(
                                episodes: downloadable,
                                series: series,
                                artworkItem: selectedLibrarySeasons.first ?? series,
                                seasonNumber: season.number,
                                title: Text(season.title),
                                episodeCount: episodes.coverage?.total ?? entries.count,
                                isBusy: isPreparingBulkDownload,
                                isRefreshing: isRefreshingEpisodes,
                                onDownload: onDownloadSeason
                            )
                        }
                        if mode == .requests, (season.number ?? 0) > 0 {
                            SeasonEpisodeRequestControls(
                                state: requestState,
                                hasUnavailableEpisodes: episodes.coverage?.hasGapsOtherThanUnaired == true,
                                isSubmitting: isRequestingSeasons,
                                isRefreshing: isRefreshingSeasons || isRefreshingEpisodes,
                                refreshFailed: seasonRequestRefreshFailed,
                                actingName: requestActingName,
                                managementURL: appModel.seerService.mediaManagementURL(for: series),
                                onRefresh: onRefreshSeasonRequests,
                                onRequest: onRequestSeason
                            )
                        }
                        if case .failed(let reason, let status) = metadataState {
                            VStack(alignment: .leading, spacing: 12) {
                                InlineErrorMessage(Text(reason.message))
                                ContentFailureActions(report: .seasonEpisodes(reason, httpStatus: status)) {
                                    Task { await loadMetadata(forceRefresh: true) }
                                }
                                .labelStyle(.titleAndIcon)
                            }
                        }
                    } header: {
                        SeasonEpisodeCoverageHeader(
                            coverage: episodes.coverage,
                            isLoading: metadataState == .loading || metadataState == .notLoaded,
                            hasNumberingConflict: episodes.hasNumberingConflict
                        )
                    }
                    Section("Episodes") {
                        ForEach(entries) { entry in
                            switch entry {
                            case .roster(let row):
                                PlozziOSSeasonEpisodeRow(
                                    row: row,
                                    selectedEpisodeIDs: selectedEpisodeIDs,
                                    preparingEpisodeIDs: preparingEpisodeIDs,
                                    isBusy: isBusy || isRefreshingEpisodes,
                                    onDownload: onDownloadEpisode
                                )
                            case .library(let items):
                                if let episode = items.first {
                                    PlozziOSEpisodeDownloadRow(
                                        episode: episode, alternatives: items,
                                        preparingEpisodeIDs: preparingEpisodeIDs,
                                        isBusy: isBusy || isRefreshingEpisodes,
                                        onDownload: onDownloadEpisode
                                    )
                                }
                            case .unavailable(let episode):
                                PlozziOSUnavailableEpisodeRow(episode: episode)
                            }
                        }
                        if entries.isEmpty {
                            Text("No episode information is available for this season.")
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .contentMargins(.top, 12, for: .scrollContent)
                .listSectionSpacing(16)
            }
        }
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                SeasonRequestRefreshButton(
                    isRefreshing: isRefreshingEpisodes || isRefreshingSeasons,
                    isSubmitting: isBusy || isRequestingSeasons,
                    onRefresh: { Task { await refresh() } }
                )
                .accessibilityLabel(mode == .requests ? Text("Refresh Episodes and Season Status") : Text("Refresh Episodes"))
            }
        }
        .task(id: "\(episodeContainerKey)|\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            await loadLibrary(forceRefresh: false)
        }
        .task(id: "\(metadataContext)|\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            await loadMetadata(forceRefresh: loadedMetadataContext != metadataContext)
        }
    }

    private func downloadableEpisodes(in list: SeasonEpisodeList) -> [MediaItem] {
        var seen = Set<String>()
        let selection = selectedEpisodeIDs
        return list.rows.flatMap(\.libraryEpisodes).filter {
            !$0.opensExternalSource && selection.contains($0.stablePresentationID)
                && seen.insert($0.stablePresentationID).inserted
        }
    }

    private func episodeEntries(in list: SeasonEpisodeList) -> [PlozziOSSeasonEpisodeEntry] {
        let libraryRows: [PlozziOSSeasonEpisodeEntry]
        if list.coverage == nil {
            libraryRows = EpisodeDownloadSelection.groupedItems(
                downloadableEpisodes(in: list)
            ).map(PlozziOSSeasonEpisodeEntry.library)
        } else {
            libraryRows = list.rows.map(PlozziOSSeasonEpisodeEntry.roster)
        }
        let entries = libraryRows
            + upcomingPlaceholders(in: list).map(PlozziOSSeasonEpisodeEntry.unavailable)
        return entries.sorted {
            let lhs = $0.episodeNumber ?? Int.max
            let rhs = $1.episodeNumber ?? Int.max
            return lhs == rhs ? $0.id < $1.id : lhs < rhs
        }
    }

    private func upcomingPlaceholders(in list: SeasonEpisodeList) -> [MediaItem] {
        guard list.coverage == nil else { return [] }
        let unavailable = libraryEpisodes.filter {
            $0.kind == .episode && !$0.locallyValidatedPlayableSource
        }
        let scheduled = SeriesUpcoming.placeholders(
            for: season.number, seriesID: series.id, seriesTitle: series.title,
            ownedEpisodes: libraryEpisodes,
            schedule: viewModel.state.value?.upcomingSchedule?.upcomingEpisodes ?? [], seriesArtwork: series
        )
        var seen = Set<String>()
        return (unavailable + scheduled).filter { seen.insert($0.stablePresentationID).inserted }
    }

    private func loadLibrary(forceRefresh: Bool) async {
        let context = metadataContext
        guard isCurrentSeries, !Task.isCancelled else { return }
        if needsLooseEpisodeLoad {
            await viewModel.loadEpisodes(for: series.id, forceRefresh: forceRefresh)
        }
        for librarySeason in season.librarySeasons {
            guard !Task.isCancelled, isCurrentSeries, context == metadataContext else { return }
            await viewModel.loadEpisodes(for: librarySeason.id, forceRefresh: forceRefresh)
        }
    }

    private func loadMetadata(forceRefresh: Bool) async {
        guard mode == .requests, let number = season.number, isCurrentSeries, !Task.isCancelled else { return }
        let context = metadataContext
        await viewModel.loadSeasonEpisodeRoster(for: number, forceRefresh: forceRefresh)
        guard !Task.isCancelled, isCurrentSeries, context == metadataContext else { return }
        loadedMetadataContext = context
    }

    private func refresh() async {
        let context = metadataContext
        isRefreshingEpisodes = true
        defer { isRefreshingEpisodes = false }
        if mode == .requests { onRefreshSeasonRequests() }
        await loadLibrary(forceRefresh: true)
        guard !Task.isCancelled, isCurrentSeries, context == metadataContext else { return }
        await loadMetadata(forceRefresh: true)
    }
}

private struct PlozziOSSeasonDownloadAction: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let episodes: [MediaItem]
    let series: MediaItem
    let artworkItem: MediaItem
    let seasonNumber: Int?
    let title: Text
    let episodeCount: Int
    let isBusy: Bool
    let isRefreshing: Bool
    let onDownload: ([MediaItem]) -> Void

    var body: some View {
        let records = matchingDownloadRecords(
            downloads: appModel.downloads,
            episodes: episodes,
            seriesID: series.id,
            sourceAccountID: series.sourceAccountID,
            seasonNumber: seasonNumber
        )
        let batchRecords = records.filter { $0.batchKind == .season }
        let activeBatchID = batchRecords.first { $0.status.isActive }?.batchID
        let pausedBatchID = batchRecords.first { $0.status == .paused }?.batchID
        let action: SeriesDownloadAction = isBusy ? .preparing
            : activeBatchID != nil ? .pause
            : pausedBatchID != nil ? .resume : .download
        let state = downloadCollectionBadgeState(
            records: records, expectedCount: episodes.count, scopeKind: .season,
            allEpisodesDownloaded: allDownloadEpisodesCompleted(episodes, downloads: appModel.downloads)
        )
        PlozziOSSeasonDownloadActionLabel(title: title, episodeCount: episodeCount) {
            PlozziOSDownloadThumbnail(item: artworkItem, style: .season)
        } accessory: {
            if state == .completed, !isBusy {
                PlozziOSBulkDownloadActionControl(action: action, state: state)
            } else {
                Button {
                    if let activeBatchID {
                        Task { await appModel.downloads.pauseBatch(activeBatchID) }
                    } else if let pausedBatchID {
                        Task { await appModel.downloads.resumeBatch(pausedBatchID) }
                    } else {
                        onDownload(episodes)
                    }
                } label: {
                    PlozziOSBulkDownloadActionControl(action: action, state: state)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(action.title))
                .disabled(!action.isEnabled || isRefreshing)
            }
        }
    }
}

struct PlozziOSSeasonDownloadActionLabel<Artwork: View, Accessory: View>: View {
    let title: Text
    let episodeCount: Int
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let accessory: Accessory

    var body: some View {
        PlozziOSBulkDownloadActionLabel(title: title) {
            Text(
                "Episodes: \(episodeCount.formatted())",
                comment: "Episode count in the season download header. %@ is the total number of episodes in the season."
            )
        } artwork: {
            artwork
        } accessory: {
            accessory
        }
    }
}

struct PlozziOSShowDownloadActionLabel<Artwork: View, Accessory: View>: View {
    let title: Text
    let seasonCount: Int
    let completedCount: Int
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let accessory: Accessory

    var body: some View {
        PlozziOSBulkDownloadActionLabel(title: title) {
            if seasonCount > 0 {
                Text(
                    "Seasons: \(seasonCount.formatted())",
                    comment: "Season count in the whole-show download header. %@ is the number of distinct seasons available in the library, including specials."
                )
            }
            if completedCount > 0 {
                Text("Downloaded: \(completedCount.formatted())")
            }
        } artwork: {
            artwork
        } accessory: {
            accessory
        }
    }
}

private struct PlozziOSBulkDownloadActionLabel<Details: View, Artwork: View, Accessory: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: Text
    @ViewBuilder let details: Details
    @ViewBuilder let artwork: Artwork
    @ViewBuilder let accessory: Accessory

    var body: some View {
        let summary = VStack(alignment: .leading, spacing: 3) {
            title
                .foregroundStyle(.primary)
            details
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: 12) {
                    artwork.accessibilityHidden(true)
                    summary
                    accessory.fixedSize(horizontal: true, vertical: true)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    artwork.accessibilityHidden(true)
                    summary
                }
                ViewThatFits(in: .horizontal) {
                    accessory.fixedSize(horizontal: true, vertical: true)
                    accessory
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

struct PlozziOSBulkDownloadActionControl: View {
    let action: SeriesDownloadAction
    let state: MediaDownloadBadgeState?

    var body: some View {
        HStack(spacing: 0) {
            PlozziOSDownloadControl(
                state: state, isPreparing: action == .preparing,
                showsPauseIcon: action == .pause, showsResumeIcon: action == .resume
            )
            Group {
                if state == .completed, action != .preparing {
                    Text("Downloaded")
                } else {
                    switch action {
                    case .download:
                        Text(
                            "Download All",
                            comment: "Button to download every available episode in the selected show, season, or season version."
                        )
                    case .pause: Text("Pause All")
                    case .resume: Text("Resume All")
                    case .preparing: Text("Preparing Download")
                    }
                }
            }
            .font(.subheadline)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.primary)
    }
}

struct PlozziOSSeasonEpisodeRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let row: SeasonEpisodeRow
    let selectedEpisodeIDs: Set<String>
    let preparingEpisodeIDs: Set<String>
    let isBusy: Bool
    let onDownload: (([MediaItem]) -> Void)?

    var body: some View {
        let selected = row.libraryEpisodes.filter { selectedEpisodeIDs.contains($0.stablePresentationID) }
        if selected.isEmpty {
            let spoilers = appModel.settings.spoilers.settings
            SeasonEpisodeRowContent(
                number: row.episodeNumber,
                title: spoilers.isEnabled ? nil : row.metadata?.title
            ) {
                SeasonEpisodeRowArtwork(showsMediaEdge: false) {
                    if row.libraryEpisodes.isEmpty {
                        PlozziOSSeasonPickerArtwork(
                            references: row.metadata?.stillURL.map { [.remote($0)] } ?? [],
                            variant: .landscapeCard, isMissing: true,
                            spoilerMode: spoilers.isEnabled ? spoilers.mode : nil
                        )
                    } else {
                        MediaArtworkPlaceholder(glyphSize: 16, symbol: .media)
                    }
                }
                .environment(\.plozzArtworkArea, .episodes)
            } status: {
                if row.libraryEpisodes.isEmpty {
                    SeasonEpisodeAvailabilityLabel(
                        availability: row.availability,
                        airDate: row.metadata?.airDate
                    )
                } else {
                    SeasonEpisodeAvailabilityLabel(
                        availability: .inLibrary, title: "Available in Another Version"
                    )
                }
            } accessory: {}
        } else {
            VStack(alignment: .leading, spacing: 12) {
                let groups = EpisodeDownloadSelection.groupedItems(selected)
                ForEach(groups.indices, id: \.self) { index in
                    if let episode = groups[index].first {
                        PlozziOSEpisodeDownloadRow(
                            episode: episode, alternatives: groups[index],
                            displayedEpisodeNumber: row.episodeNumber,
                            preparingEpisodeIDs: preparingEpisodeIDs,
                            isBusy: isBusy, onDownload: onDownload
                        )
                    }
                }
            }
        }
    }
}

private struct PlozziOSUnavailableEpisodeRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let episode: MediaItem

    private var stillReferences: [ArtworkReference] {
        // Backdrops and the series poster can be inherited, even on provider episode records.
        var references = episode.artworkSelections.first { $0.placement == .episodeThumbnail }?.references ?? []
        if let poster = episode.posterURL, poster != episode.seriesPosterURL {
            references.append(.remote(poster))
        }
        return episode.libraryArtworkReferences(references)
    }

    var body: some View {
        let spoilers = appModel.settings.spoilers.settings
        SeasonEpisodeRowContent(
            number: episode.episodeNumber,
            title: spoilers.shouldHideText(for: episode) ? nil : episode.title
        ) {
            SeasonEpisodeRowArtwork(showsMediaEdge: false) {
                PlozziOSSeasonPickerArtwork(
                    references: stillReferences,
                    variant: .landscapeCard, isMissing: true,
                    spoilerMode: spoilers.shouldHideThumbnail(for: episode) ? spoilers.mode : nil
                )
            }
            .environment(\.plozzArtworkArea, .episodes)
        } status: {
            SeasonEpisodeAvailabilityLabel(
                availability: .scheduled(
                    airDate: episode.scheduledAirDate ?? episode.releaseDate,
                    hasTime: episode.scheduledAirDateHasTime,
                    calendarDayStoredInUTC: episode.scheduledAirDate == nil
                ),
                airDate: episode.scheduledAirDate ?? episode.releaseDate,
                calendarDayStoredInUTC: episode.scheduledAirDate == nil
            )
        } accessory: {}
    }
}

private struct PlozziOSEpisodeDownloadRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let episode: MediaItem
    var alternatives: [MediaItem] = []
    var displayedEpisodeNumber: Int? = nil
    var preparingEpisodeIDs: Set<String> = []
    let isBusy: Bool
    let onDownload: (([MediaItem]) -> Void)?

    var body: some View {
        let record = onDownload == nil ? nil : currentDownloadRecord
        let isPreparing = !preparingEpisodeIDs.isEmpty && downloadItems.contains { preparingEpisodeIDs.contains($0.stablePresentationID) }
        SeasonEpisodeRowContent(
            number: displayedEpisodeNumber ?? episode.episodeNumber,
            title: appModel.settings.spoilers.settings.shouldHideText(for: episode) ? nil : episode.title,
            reservesStatusSpace: true,
            showsStatus: onDownload == nil || isPreparing || record != nil
        ) {
            PlozziOSDownloadThumbnail(
                item: episode,
                style: .episode
            )
        } status: {
            if isPreparing {
                Text("Preparing Download")
            } else if let record {
                downloadStatusText(for: record)
            } else {
                SeasonEpisodeAvailabilityLabel(availability: .inLibrary)
            }
        } accessory: {
            if let onDownload {
                downloadAccessory(record: record, isPreparing: isPreparing, onDownload: onDownload)
            }
        }
        .task(id: "\(episode.sourceAccountID ?? "")|\(episode.id)") {
            guard onDownload != nil, let provider = appModel.provider(for: episode) else { return }
            await appModel.downloads.refreshReducedQualitySupport(for: episode, provider: provider)
        }
    }

    @ViewBuilder
    private func downloadAccessory(
        record: DownloadedMediaRecord?, isPreparing: Bool, onDownload: @escaping ([MediaItem]) -> Void
    ) -> some View {
        if isPreparing {
            PlozziOSDownloadControl(isPreparing: true)
        } else if let record {
            if record.status == .queued || record.status == .preparing || record.status == .downloading {
                Button {
                    Task { await appModel.downloads.pause(record) }
                } label: {
                    PlozziOSDownloadControl(state: record.badgeState, showsPauseIcon: true)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel("Pause Download")
            } else if record.status == .paused || record.status == .failed {
                Button {
                    Task { await appModel.downloads.resume(record) }
                } label: {
                    PlozziOSDownloadControl(
                        state: record.badgeState, showsResumeIcon: true, fallbackSystemImage: "arrow.clockwise"
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityLabel("Resume Download")
            } else if let state = record.badgeState {
                let profileID = appModel.profiles.activeProfileID
                PlozziOSRemoveDownloadButton {
                    Task { await appModel.removeConfirmedDownload(record, profileID: profileID) }
                } label: {
                    PlozziOSDownloadControl(state: state)
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .id("\(profileID):\(record.identityKey)")
                .contextMenu {
                    if alternatives.count > 1 || episode.hasMultipleVersions {
                        Button("Choose Versions") { onDownload(downloadItems) }
                    }
                }
            }
        } else {
            Button {
                onDownload(downloadItems)
            } label: {
                PlozziOSDownloadControl()
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel(Text("Download \(displayTitle)"))
        }
    }

    private var displayTitle: Text {
        let spoilers = appModel.settings.spoilers.settings
        if spoilers.shouldHideText(for: episode) {
            if let number = displayedEpisodeNumber ?? episode.episodeNumber {
                return Text("Episode \(number)")
            }
            return Text(spoilers.maskedTitle(for: episode))
        }
        return Text(verbatim: episode.title)
    }

    private var currentDownloadRecord: DownloadedMediaRecord? {
        downloadItems.lazy.compactMap {
            appModel.downloads.cachedRecord(forSelectedVersionOf: $0)
        }.first
    }

    private var downloadItems: [MediaItem] { alternatives.isEmpty ? [episode] : alternatives }

    @ViewBuilder
    private func downloadStatusText(
        for record: DownloadedMediaRecord
    ) -> some View {
        switch record.status {
        case .queued:
            Text("Queued")
        case .preparing:
            if let fraction = record.preparationFraction {
                Text("Preparing on server ") + Text(
                    fraction,
                    format: .percent.precision(.fractionLength(0))
                )
            } else {
                Text("Preparing on server")
            }
        case .downloading:
            downloadingStatusText(for: record)
        case .paused:
            Text("Paused")
        case .failed:
            Text("Download Failed")
        case .completed:
            Text("Downloaded")
        }
    }

    @ViewBuilder
    private func downloadingStatusText(
        for record: DownloadedMediaRecord
    ) -> some View {
        // Metrics are formatted data, not another translatable status template.
        if let fraction = record.fractionCompleted {
            Text(fraction, format: .percent.precision(.fractionLength(0)))
                + (transferMetricsText(for: record, includesSeparator: true) ?? Text(verbatim: ""))
        } else {
            transferMetricsText(for: record, includesSeparator: false) ?? Text("Downloading")
        }
    }

    private func transferMetricsText(
        for record: DownloadedMediaRecord,
        includesSeparator: Bool
    ) -> Text? {
        guard let metrics = appModel.downloads.transferMetrics(for: record),
              metrics.bytesPerSecond > 0 else {
            return nil
        }
        var detail = metrics.bytesPerSecond.formatted(
            .byteCount(style: .file)
        ) + "/s"
        if let eta = metrics.estimatedTimeRemaining, eta >= 1 {
            detail += " • " + Duration.seconds(eta).formatted(
                .units(
                    allowed: [.hours, .minutes],
                    width: .abbreviated,
                    maximumUnitCount: 2
                )
            ) + " remaining"
        }
        return Text(verbatim: (includesSeparator ? " • " : "") + detail)
    }
}

struct PlozziOSDownloadThumbnail: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.locale) private var locale

    enum Style {
        case season
        case episode
    }

    let item: MediaItem
    let style: Style
    var fallbackPoster: URL? = nil

    @ViewBuilder
    var body: some View {
        let showsMediaEdge = MediaArtworkPlaceholder.Symbol(for: item) == .playback
        switch style {
        case .season:
            SeasonDownloadRowArtwork(showsMediaEdge: showsMediaEdge) {
                FallbackAsyncImage(
                    references: item.artworkReferences(for: .poster) + (fallbackPoster.map { [.remote($0)] } ?? []),
                    variant: .posterCard,
                    asyncFallbackURL: { [language = locale.identifier] in
                        await ArtworkRouter.shared.artworkURL(.poster, for: item, language: language)
                    },
                    pinIdentity: item.stablePresentationID
                ) {
                    MediaArtworkPlaceholder(glyphSize: 16, symbol: .init(for: item))
                }
            }

        case .episode:
            let spoilers = appModel.settings.spoilers.settings
            SeasonEpisodeRowArtwork(showsMediaEdge: showsMediaEdge) {
                if spoilers.shouldHideThumbnail(for: item), spoilers.mode == .placeholder {
                    MediaArtworkPlaceholder(glyphSize: 16, symbol: .init(for: item))
                } else {
                    FallbackAsyncImage(
                        references: item.artworkReferences(for: .episodeThumbnail),
                        variant: .landscapeCard,
                        asyncFallbackURL: {
                            await ArtworkRouter.shared.artworkURL(.thumbnail, for: item)
                        },
                        pinIdentity: item.stablePresentationID
                    ) {
                        MediaArtworkPlaceholder(glyphSize: 16, symbol: .init(for: item))
                    }
                    .blur(radius: spoilers.shouldHideThumbnail(for: item) ? 10 : 0)
                }
            }
            .environment(\.plozzArtworkArea, .episodes)
        }
    }
}

struct PlozziOSDownloadControl: View {
    var state: MediaDownloadBadgeState?
    var isPreparing = false
    var showsPauseIcon = false
    var showsResumeIcon = false
    var fallbackSystemImage = "arrow.down"

    var body: some View {
        ZStack {
            if isPreparing {
                ProgressView()
                    .controlSize(.small)
                    .tint(.primary)
                    .accessibilityLabel("Preparing Download")
            } else if let state {
                statusIcon(state)
                    .overlay {
                        if showsPauseIcon, case .inProgress = state {
                            Image(systemName: "pause.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.primary)
                                .accessibilityHidden(true)
                        } else if showsResumeIcon, case .paused = state {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.primary)
                                .accessibilityHidden(true)
                        }
                    }
            } else {
                Image(systemName: "\(fallbackSystemImage).circle")
                    .font(.system(size: 25, weight: .regular))
                    .foregroundStyle(.primary)
                    .accessibilityLabel("Download")
            }
        }
        .frame(width: 44, height: 44)
        .contentShape(Circle())
    }

    @ViewBuilder
    private func statusIcon(_ state: MediaDownloadBadgeState) -> some View {
        switch state {
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 25, weight: .regular))
                .foregroundStyle(.green)
                .accessibilityLabel("Downloaded")
        case .inProgress(let fraction):
            if let fraction {
                PlozziOSTransferProgressRing(fraction: fraction)
                    .frame(width: 25, height: 25)
                    .accessibilityLabel(Text(MediaDownloadDestination.current.downloadingTitle))
                    .accessibilityValue(
                        Text(
                            fraction,
                            format: .percent.precision(.fractionLength(0))
                        )
                    )
            } else if showsPauseIcon {
                Circle()
                    .stroke(Color.primary.opacity(0.25), lineWidth: 3)
                    .frame(width: 25, height: 25)
                    .accessibilityLabel(Text(MediaDownloadDestination.current.downloadingTitle))
            } else {
                ProgressView()
                    .controlSize(.small)
                    .tint(.primary)
                    .accessibilityLabel(Text(MediaDownloadDestination.current.downloadingTitle))
            }
        case .paused(let fraction):
            if let fraction {
                PlozziOSTransferProgressRing(fraction: fraction)
                    .frame(width: 25, height: 25)
                    .accessibilityLabel("Download Paused")
                    .accessibilityValue(
                        Text(
                            fraction,
                            format: .percent.precision(.fractionLength(0))
                        )
                    )
            } else {
                if showsResumeIcon {
                    Circle()
                        .stroke(Color.primary.opacity(0.25), lineWidth: 3)
                        .frame(width: 25, height: 25)
                        .accessibilityLabel("Download Paused")
                } else {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 25, weight: .regular))
                        .foregroundStyle(.primary)
                        .accessibilityLabel("Download Paused")
                }
            }
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 25, weight: .regular))
                .foregroundStyle(.orange)
                .accessibilityLabel("Download Failed")
        }
    }

}

private struct PlozziOSTransferProgressRing: View {
    let fraction: Double
    var lineWidth: CGFloat = 3

    var body: some View {
        ZStack {
            Circle()
                .stroke(.primary.opacity(0.25), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(fraction, 0.02))
                .stroke(
                    .primary,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.25), value: fraction)
        }
    }
}

private struct PlozziOSSeasonRequestToolbarButton: View {
    let availability: MediaRequestAvailability?
    let caughtUpSeasons: Set<Int>
    let isUnavailable: Bool
    let onOpen: () -> Void

    var body: some View {
        let presentation = availability.map { SeasonRequestPresentation(availability: $0) }
        let complete = presentation?.allSeasonsAvailable == true
        let seasons = availability?.canonicalNumberedSeasons ?? []
        let caughtUp = !complete && !seasons.isEmpty && availability?.hasDownloadActivity == false
            && availability?.downloadProgress == nil && seasons.allSatisfy {
                $0.status == .available || (caughtUpSeasons.contains($0.number) && $0.canVerifyReleasedEpisodes)
            }
        let progress = complete ? nil : availability?.downloadProgress
        Button(action: onOpen) {
            if availability == nil && !isUnavailable {
                Image(systemName: "circle").hidden().overlay { ProgressView().controlSize(.small) }
            } else if let progress, progress > 0 {
                Image(systemName: "plus.circle")
                    .hidden()
                    .overlay {
                        PlozziOSTransferProgressRing(fraction: progress, lineWidth: 2)
                            .padding(2)
                    }
            } else {
                Image(systemName: caughtUp ? "checkmark.circle" : presentation?.systemImage ?? "exclamationmark.circle")
            }
        }
        .accessibilityLabel("Season Requests")
        .accessibilityValue(
            complete ? Text("All seasons available")
                : caughtUp ? Text("All released episodes in library")
                : progress.map { Text("Server download: \($0, format: .percent.precision(.fractionLength(0)))") }
                    ?? (presentation?.systemImage == "list.bullet" ? Text("Status")
                        : presentation.map { Text($0.title) } ?? (isUnavailable ? Text("Requests Unavailable") : Text("Loading…")))
        )
    }
}

@MainActor
private func matchingDownloadRecords(
    downloads: PlozziOSDownloadsModel,
    episodes: [MediaItem]?,
    seriesID: String?,
    sourceAccountID: String?,
    seasonNumber: Int?
) -> [DownloadedMediaRecord] {
    if let episodes {
        let candidates = episodes.flatMap { episode in
            [episode] + PlayerVersionSelection.versions(for: episode).compactMap {
                PlayerVersionSelection.selecting($0.id, in: episode)
            }
        }
        var seen = Set<String>()
        return candidates.compactMap {
            downloads.cachedRecord(forSelectedVersionOf: $0)
        }.filter { seen.insert($0.identityKey).inserted }
    }
    guard let seriesID else { return [] }
    return downloads.records.filter { record in
        record.snapshot.seriesID == seriesID
            && (sourceAccountID == nil
                || record.snapshot.sourceAccountID == sourceAccountID)
            && (seasonNumber == nil
                || record.snapshot.seasonNumber == seasonNumber)
    }
}

@MainActor
private func allDownloadEpisodesCompleted(
    _ episodes: [MediaItem], downloads: PlozziOSDownloadsModel
) -> Bool {
    let groups = EpisodeDownloadSelection.groupedItems(episodes)
    return !groups.isEmpty && groups.allSatisfy {
        matchingDownloadRecords(
            downloads: downloads, episodes: $0, seriesID: nil,
            sourceAccountID: nil, seasonNumber: nil
        ).contains { $0.status == .completed }
    }
}

private func downloadCollectionBadgeState(
    records: [DownloadedMediaRecord],
    expectedCount: Int?,
    scopeKind: DownloadBatchKind,
    allEpisodesDownloaded: Bool? = nil
) -> MediaDownloadBadgeState? {
    guard !records.isEmpty else { return nil }
    let explicitBatch = records.filter {
        $0.batchKind == scopeKind && $0.batchID != nil
    }
    let activeBatchID = explicitBatch.first(where: {
        $0.status == .queued
            || $0.status == .preparing
            || $0.status == .downloading
            || $0.status == .paused
            || $0.status == .failed
    })?.batchID
    let progressRecords = activeBatchID.map { id in
        records.filter { $0.batchID == id }
    } ?? []
    let progressExpectedCount =
        progressRecords.first?.batchExpectedCount
        ?? expectedCount
        ?? progressRecords.count
    func visibleFraction(_ record: DownloadedMediaRecord) -> Double? {
        record.status == .preparing
            ? record.preparationFraction
            : record.fractionCompleted
    }
    let hasUnknownProgress = progressRecords.contains {
        $0.status != .completed && visibleFraction($0) == nil
    }
    let fraction: Double? = hasUnknownProgress
        ? nil
        : progressRecords.reduce(0.0) { partial, record in
            partial + (visibleFraction(record)
                ?? (record.status == .completed ? 1 : 0))
        } / Double(max(1, progressExpectedCount))

    if progressRecords.contains(where: { $0.status == .failed }) {
        return .failed
    }
    if progressRecords.contains(where: {
        $0.status == .queued
            || $0.status == .preparing
            || $0.status == .downloading
    }) {
        return .inProgress(fraction: fraction)
    }
    if progressRecords.contains(where: { $0.status == .paused }) {
        return .paused(fraction: fraction)
    }
    if allEpisodesDownloaded == true, records.allSatisfy({ $0.status == .completed }) {
        return .completed
    }
    if allEpisodesDownloaded == nil, let expectedCount,
       expectedCount > 0,
       records.count == expectedCount,
       records.allSatisfy({ $0.status == .completed }) {
        return .completed
    }
    return nil
}

/// Backing data for a bulk season/show download confirmation.
struct PlozziOSSeasonDownloadPrompt: Identifiable {
    var isBulk: Bool {
        if case .episode = scope { return false }
        return true
    }

    var preparingEpisodeIDs: Set<String> {
        guard !isBulk else { return [] }
        return Set(batches.flatMap(\.episodes).map(\.stablePresentationID))
    }

    struct Batch {
        let season: MediaItem
        let episodes: [MediaItem]
    }

    enum Scope {
        case season(SeriesDownloadSeasonTitle)
        case show(String)
        case episode(String)
    }

    let scope: Scope
    let batches: [Batch]

    var id: String { batches.map(\.season.id).joined(separator: "|") }

    var title: Text {
        switch scope {
        case .season(let title):
            Text(title)
        case .show(let title), .episode(let title):
            Text(verbatim: title)
        }
    }

}

struct PlozziOSInlineEpisodeRail: View {
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var scrollPositionID: String?
    let episodes: [MediaItem]?
    let isLoading: Bool
    /// Whether the reserved rail shows its skeleton or only holds the space.
    ///
    /// A first load holds the geometry invisibly: the cards must not push the page
    /// down when they arrive (the same reflow Home's preallocated hero avoids), but
    /// the viewer has not asked for anything, so there is nothing to animate. An
    /// explicit season switch shows the skeleton as feedback.
    var showsSkeleton: Bool = true
    var currentEpisodeID: String? = nil
    let onInteraction: () -> Void
    let onPlay: (MediaItem, Bool) -> Void

    init(
        episodes: [MediaItem]?,
        isLoading: Bool,
        showsSkeleton: Bool = true,
        currentEpisodeID: String? = nil,
        onInteraction: @escaping () -> Void = {},
        onPlay: @escaping (MediaItem, Bool) -> Void
    ) {
        self.episodes = episodes
        self.isLoading = isLoading
        self.showsSkeleton = showsSkeleton
        self.currentEpisodeID = currentEpisodeID
        self.onInteraction = onInteraction
        self.onPlay = onPlay
        _scrollPositionID = State(initialValue: currentEpisodeID)
    }

    var body: some View {
        // Shared guardrail (CoreUI): the placeholder always reserves the rail's real
        // height, and is only painted when the viewer asked for the change. A local
        // copy of this rule is how the page ended up reflowing when cards arrived.
        PlozziOSRailViewport { _ in
            PlozzReservedPlaceholder(isPending: isLoading, revealsPlaceholder: showsSkeleton) {
                PlozziOSInlineEpisodeSkeletonRail()
            } content: {
                railContent
            }
        }
    }

    @ViewBuilder private var railContent: some View {
        if let episodes, episodes.isEmpty {
            ContentUnavailableView(
                "No episodes",
                systemImage: "play.rectangle"
            )
            .frame(minHeight: 180)
        } else if let episodes {
            ScrollView(.horizontal) {
                LazyHStack(
                    alignment: .top,
                    spacing: PlozziOSMediaRailLayout.visibleGap(metrics: metrics)
                ) {
                    ForEach(episodes) { episode in
                        PlozziOSInlineEpisodeEntry(
                            episode: episode,
                            episodes: episodes,
                            onPlay: onPlay
                        )
                        .environment(\.plozzArtworkArea, .episodes)
                        .id(episode.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .scrollPosition(id: $scrollPositionID, anchor: .leading)
            .contentMargins(
                .horizontal,
                PlozziOSPageLayout.horizontalInset(
                    for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing
                ) - (metrics.usesDesktopSizing && cardStyle == .framed ? metrics.cardInset : 0),
                for: .scrollContent
            )
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .onScrollPhaseChange { _, phase in
                if phase == .tracking || phase == .interacting {
                    onInteraction()
                }
            }
            .onChange(of: currentEpisodeID, initial: true) { _, target in
                guard let target else { return }
                scrollPositionID = target
            }
        }
    }
}

private struct PlozziOSInlineEpisodeSkeletonRail: View {
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        ScrollView(.horizontal) {
            HStack(
                alignment: .top,
                spacing: PlozziOSMediaRailLayout.visibleGap(metrics: metrics)
            ) {
                ForEach(0..<6, id: \.self) { _ in
                    PlozziOSInlineEpisodeSkeleton()
                }
            }
        }
        .contentMargins(
            .horizontal,
            PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
                - (metrics.usesDesktopSizing && cardStyle == .framed ? metrics.cardInset : 0),
            for: .scrollContent
        )
        .scrollIndicators(.hidden)
        .scrollDisabled(true)
        .accessibilityLabel("Loading episodes")
    }
}

private struct PlozziOSInlineEpisodeSkeleton: View {
    @Environment(\.plozziOSHomeViewportWidth) private var viewportWidth
    @Environment(\.plozzCardCaptionSettings) private var captionSettings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette

    @ViewBuilder
    var body: some View {
        if cardStyle == .framed {
            content
                .plozzFramedMediaCard(
                    innerCornerRadius: metrics.landscapeArtworkCornerRadius
                )
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            RoundedRectangle(
                cornerRadius: metrics.landscapeArtworkCornerRadius,
                style: .continuous
            )
            .fill(palette.fill)
            .frame(width: cardWidth, height: cardWidth * 9 / 16)
            .plozzMediaEdge(
                cornerRadius: metrics.landscapeArtworkCornerRadius
            )

            if captionSettings.showsLabels(in: .episodes) {
                VStack(alignment: .leading, spacing: 6) {
                    skeletonLine(width: 72, height: 10)
                    skeletonLine(width: cardWidth * 0.64, height: 17)
                    skeletonLine(width: cardWidth * 0.88, height: 13)
                    skeletonLine(width: cardWidth * 0.72, height: 13)
                }
                .frame(maxWidth: .infinity, minHeight: 66, alignment: .topLeading)
                .padding(.horizontal, metrics.landscapeCaptionHorizontalInset)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        .padding(cardStyle == .framed && !metrics.usesDesktopSizing ? 10 : 0)
        .shimmering()
    }

    private func skeletonLine(width: CGFloat, height: CGFloat) -> some View {
        Capsule()
            .fill(palette.fill)
            .frame(width: width, height: height)
    }

    private var cardWidth: CGFloat {
        PlozziOSMediaLayout.episodeWidth(
            metrics: metrics, sizeClass: horizontalSizeClass, viewport: viewportWidth, cardStyle: cardStyle
        )
    }
}

struct PlozziOSInlineEpisodeEntry: View {
    @Environment(\.plozziOSHomeViewportWidth) private var viewportWidth
    @ScaledMetric(relativeTo: .subheadline) private var overviewFontSize: CGFloat = 15
    @Environment(\.plozzCardCaptionSettings) private var captionSettings
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.mediaItemNavigator) private var navigator
    @State private var pendingNavigationTarget: MediaItem?
    @State private var downloadRecord: DownloadedMediaRecord?
    @State private var downloadError: String?

    let episode: MediaItem
    let episodes: [MediaItem]
    let onPlay: (MediaItem, Bool) -> Void

    var body: some View {
        Group {
            if cardStyle == .framed {
                content
                    .plozzFramedMediaCard(
                        innerCornerRadius: metrics.landscapeArtworkCornerRadius
                    )
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            } else {
                content
            }
        }
        .mediaArtworkZoomOrigin(id: episode.stablePresentationID)
    }

    private var content: some View {
        let spoilers = appModel.settings.spoilers.settings
        let hidesText = spoilers.shouldHideText(for: episode)
        let title = hidesText ? Text(spoilers.maskedTitle(for: episode)) : Text(verbatim: episode.title)
        return VStack(alignment: .leading, spacing: metrics.landscapeCaptionTopSpacing) {
            artworkControl(title: title)

            if captionSettings.showsLabels(in: .episodes) {
                VStack(alignment: .leading, spacing: 3) {
                    if !hidesText, let number = episode.episodeNumber {
                        Text("Episode \(number)")
                            .font(.caption2.weight(.semibold))
                            .textCase(.uppercase)
                            .plozzForeground(.secondary)
                    }
                    title
                        .font(.headline)
                        .lineLimit(1)
                    if let overview = episode.overview, !overview.isEmpty {
                        Group {
                            if hidesText {
                                SpoilerSafeOverviewText(
                                    overview: overview, hidesSpoilers: true, mode: spoilers.mode,
                                    lineCount: 2, fontSize: overviewFontSize, reservesSpace: false
                                )
                            } else {
                                Text(overview.overviewMarkdown ?? AttributedString(overview))
                                    .font(.subheadline)
                                    .plozzForeground(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
                    } else {
                        Color.clear.frame(height: 40).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, metrics.landscapeCaptionHorizontalInset)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        .padding(cardStyle == .framed && !metrics.usesDesktopSizing ? 10 : 0)
        .contextMenu { if !episode.isUpcomingUnaired { episodeMenuActions } }
        .mediaItemMenuNavigation(target: $pendingNavigationTarget)
        .task(id: "\(episode.id)|\(episode.selectedVersionID ?? "")") {
            guard !episode.isUpcomingUnaired else { return }
            downloadRecord = await appModel.downloads
                .record(forSelectedVersionOf: episode)
        }
        .alert(
            "Download Failed",
            isPresented: Binding(
                get: { downloadError != nil },
                set: { if !$0 { downloadError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: downloadError ?? "")
        }
    }

    @ViewBuilder
    private func artworkControl(title: Text) -> some View {
        if episode.isUpcomingUnaired {
            let release = episode.upcomingReleaseText.map { Text($0) }
            episodeArtwork
                .overlay {
                    if let release {
                        UpcomingEpisodeReleaseOverlay(
                            release: release, title: captionSettings.showsLabels(in: .episodes) ? nil : title
                        )
                        .font(.subheadline.weight(.semibold))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(release ?? Text(verbatim: ""))
        } else {
            Button { onPlay(episode, false) } label: { episodeArtwork }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .overlay(alignment: .topLeading) {
                    Menu {
                        episodeMenuActions
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: metrics.artworkMenuGlyphSize, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: metrics.artworkMenuTargetSize, height: metrics.artworkMenuTargetSize)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel("More actions for \(title)")
                }
                .overlay(alignment: .topTrailing) {
                    MediaCardPlaybackIndicators(
                        item: episode, showsProgressBar: false, badgeInset: 8,
                        artworkCornerRadius: metrics.landscapeArtworkCornerRadius
                    )
                    .clipShape(RoundedRectangle(cornerRadius: metrics.landscapeArtworkCornerRadius, style: .continuous))
                }
                .overlay(alignment: .bottom) {
                    HStack(alignment: .center, spacing: 8) {
                        EpisodeWatchStatePill(item: episode, showsWatched: false, showsBackground: false)
                            .font(.caption.weight(.semibold))
                            .frame(height: 24)
                        Spacer(minLength: 8)
                        if let state = currentDownloadRecord?.badgeState {
                            MediaDownloadBadge(state: state, size: metrics.resumeChipAccessorySize)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
        }
    }

    private var cardWidth: CGFloat {
        PlozziOSMediaLayout.episodeWidth(
            metrics: metrics, sizeClass: horizontalSizeClass, viewport: viewportWidth, cardStyle: cardStyle
        )
    }

    private var episodeArtwork: some View {
        PlozziOSEpisodeStill(
            item: episode, spoilers: appModel.settings.spoilers.settings,
            showsPlaceholderWhileLoading: !captionSettings.showsLabels(in: .episodes)
        ) {
            // Shared with the tvOS cards so a missing episode still looks the same
            // on every platform; this was a bare filled rectangle with no glyph.
            MediaArtworkPlaceholder(
                glyphSize: 32, symbol: .init(for: episode),
                cornerRadius: metrics.landscapeArtworkCornerRadius,
                title: captionSettings.showsLabels(in: .episodes) || episode.upcomingReleaseText != nil ? nil : EpisodeColumnPresentation(
                    item: episode, spoilerSettings: appModel.settings.spoilers.settings
                ).titleLine
            )
        }
        .frame(width: cardWidth, height: cardWidth * 9 / 16)
        .plozzUpcomingEpisodeArtwork(episode.isUpcomingUnaired)
        .background { if episode.isUpcomingUnaired { palette.cardSurface } }
        .overlay {
            if !episode.isUpcomingUnaired {
                MediaArtworkChromeScrim(top: true, bottom: true)
            }
        }
        .clipShape(
            RoundedRectangle(
                cornerRadius: metrics.landscapeArtworkCornerRadius,
                style: .continuous
            )
        )
        .plozzMediaEdge(
            cornerRadius: metrics.landscapeArtworkCornerRadius,
            isEnabled: MediaArtworkPlaceholder.Symbol(for: episode) == .playback
        )
        .mediaArtworkZoomSource(cornerRadius: metrics.landscapeArtworkCornerRadius)
    }

    @ViewBuilder
    private var episodeMenuActions: some View {
        // Download actions now come from the shared catalog like every other
        // action, so this no longer appends its own — which is what kept them
        // exclusive to this one surface.
        ForEach(mediaActions) { action in
            Button(role: action.isDestructive ? .destructive : nil) {
                // Navigation is a view-layer concern: the action handler
                // deliberately ignores it, so routing everything through the
                // handler would leave "Episode Info" visible but inert.
                if action.isNavigation {
                    pendingNavigationTarget = episode.navigationTarget(for: action)
                } else {
                    appModel.mediaItemActionHandler.perform(
                        action,
                        on: episode,
                        context: MediaItemActionContext(orderedSiblings: episodes)
                    )
                }
            } label: {
                Label(action.title, systemImage: action.systemImage)
            }
        }
    }

    @ViewBuilder
    private var downloadMenuAction: some View {
        switch currentDownloadRecord?.status {
        case .queued, .preparing, .downloading:
            Button("Pause Download", systemImage: "pause.circle") {
                Task { await pauseDownload() }
            }
        case .paused, .failed:
            Button("Resume Download", systemImage: "arrow.clockwise.circle") {
                Task { await resumeDownload() }
            }
        case .completed:
            Button(
                "Remove Download",
                systemImage: "trash",
                role: .destructive
            ) {
                Task { await removeDownload() }
            }
        case nil:
            Button("Download Episode", systemImage: "arrow.down.circle") {
                Task { await startDownload() }
            }
        }
    }

    private var mediaActions: [MediaItemAction] {
        appModel.mediaItemActionHandler.actions(
            for: episode,
            context: MediaItemActionContext(orderedSiblings: episodes)
        )
        // Drop navigation actions only when nothing can route them, matching
        // `MediaItemContextMenu`. Filtering them unconditionally is what kept
        // "Episode Info" out of this menu even after the button learned to route.
        .filter { !$0.isNavigation || navigator != nil }
    }
    private var currentDownloadRecord: DownloadedMediaRecord? {
        guard let downloadRecord else { return nil }
        return appModel.downloads.records.first {
            $0.identityKey == downloadRecord.identityKey
        } ?? downloadRecord
    }

    private func startDownload() async {
        do {
            guard let provider = appModel.provider(for: episode) else {
                downloadError = "The selected server is no longer available."
                return
            }
            downloadRecord = try await appModel.downloads.enqueue(
                item: episode,
                provider: provider
            )
        } catch {
            downloadError = error.localizedDescription
        }
    }

    private func pauseDownload() async {
        guard let record = currentDownloadRecord else { return }
        await appModel.downloads.pause(record)
        downloadRecord = appModel.downloads.records.first {
            $0.identityKey == record.identityKey
        }
    }

    private func resumeDownload() async {
        guard let record = currentDownloadRecord else { return }
        await appModel.downloads.resume(record)
        downloadRecord = appModel.downloads.records.first {
            $0.identityKey == record.identityKey
        }
    }

    private func removeDownload() async {
        guard let record = currentDownloadRecord else { return }
        await appModel.downloads.remove(record)
        downloadRecord = nil
    }
}

/// Compact per-episode download status overlaid on the thumbnail. Per the
/// desired read: a neutral **white progress ring with no center glyph** while
/// downloading (unmistakably progress, not a button), and a **filled gray
/// down-arrow** when complete (a settled status, not an action). Hidden when the
/// episode isn't downloaded — download itself is started from the ⋯ menu.
struct PlozziOSCastSection: View {
    @Environment(\.locale) private var locale
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.themePalette) private var palette
    // Scales the trailing whitespace with the OS text size so the space under the
    // (variably wrapped) cast names stays proportional at every Dynamic Type level,
    // mirroring the space above the About header rather than a fixed gap.
    @ScaledMetric(relativeTo: .subheadline) private var regularBottomPadding: CGFloat = 32
    @ScaledMetric(relativeTo: .subheadline) private var compactBottomPadding: CGFloat = 24
    /// Opens a person's own page, told which server listed them — their credits
    /// are answered with that server's own person id.
    @Environment(\.mediaPersonSourceNavigator) private var openPerson
    let people: [MediaPerson]
    /// The server this title came from, and therefore whose person ids its cast
    /// list holds.
    let sourceAccountID: String?

    private var credits: [MediaPersonCredit] { MediaPersonCredit.ordered(people) }

    var body: some View {
        PlozziOSHomeRailLayout { metrics in
            section(metrics: metrics)
        }
    }

    private func section(metrics: PlozzMetrics) -> some View {
        let pageInset = PlozziOSPageLayout.horizontalInset(
            for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing
        )
        let spacing = metrics.usesDesktopSizing
            ? PlozziOSMediaRailLayout.visibleGap(metrics: metrics)
            : metrics.cardSlotWidth(for: .poster, cardStyle: cardStyle) - metrics.posterWidth
                + PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
        let tileDiameter = metrics.usesDesktopSizing ? metrics.castTileDiameter : metrics.posterWidth
        return PlozziOSMediaSection(
            title: credits.contains { !$0.crewRoles.isEmpty } ? Text("Cast & Crew") : Text("Cast"),
            horizontalInset: pageInset
        ) {
            ScrollView(.horizontal) {
                LazyHStack(
                    alignment: .top,
                    spacing: spacing
                ) {
                    ForEach(credits) { credit in
                        let person = credit.person
                        Button {
                            openPerson?(person, sourceAccountID)
                        } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            AsyncImage(url: person.imageURL) { image in
                                image
                                    .resizable()
                                    .scaledToFill()
                            } placeholder: {
                                Circle()
                                    .fill(palette.fill)
                                    .overlay {
                                        Image(systemName: "person.fill")
                                            .plozzForeground(.secondary)
                                    }
                            }
                            .frame(width: tileDiameter, height: tileDiameter)
                            .clipShape(Circle())
                            .frame(width: tileDiameter, alignment: .top)

                            Text(person.name)
                                .font(.system(size: metrics.posterTitleFontSize, weight: .semibold))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(
                                    maxWidth: .infinity,
                                    alignment: .top
                                )
                            if let role = credit.caption(locale: locale) {
                                Text(role)
                                    .font(.system(size: metrics.posterSubtitleFontSize))
                                    .plozzForeground(.secondary)
                                    .fixedSize(
                                        horizontal: false,
                                        vertical: true
                                    )
                                    .frame(
                                        maxWidth: .infinity,
                                        alignment: .top
                                    )
                            }
                        }
                        .frame(width: tileDiameter, alignment: .top)
                        .multilineTextAlignment(.center)
                        }
                        // Plain, so the tile keeps its own colours: a bordered
                        // style would tint the name and role blue.
                        .buttonStyle(.plain)
                        // The whole tile takes the tap, not just the artwork.
                        .contentShape(Rectangle())
                        .disabled(openPerson == nil)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .contentMargins(
                .horizontal,
                pageInset,
                for: .scrollContent
            )
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("detail-cast-rail")
        }
        // Symmetric scaled whitespace above and below the cast rail so it sits with
        // balanced breathing room between the hero and the info band — and the gap
        // under the (variably wrapped) names mirrors the gap over the About header.
        .padding(.vertical, verticalPadding)
    }

    private var verticalPadding: CGFloat {
        horizontalSizeClass == .compact ? compactBottomPadding : regularBottomPadding
    }

}


/// Detail pages paint their own hero scrim. The native scroll-edge backdrop
/// appeared a beat after the page and read as a dim popping in over the status
/// bar; hide it so the page keeps its own, already-stable shading.
private struct PlozziOSDetailScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}
#endif
