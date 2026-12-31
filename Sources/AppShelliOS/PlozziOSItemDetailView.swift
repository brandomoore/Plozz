#if os(iOS)
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import FeatureSettings
import FeaturePlayback
import MediaDownloads
import MetadataKit
import SeerService
import SwiftUI

private struct PlozziOSDetailViewModelKey: Hashable {
    let itemID: String
    let libraryOrigin: String?
}

struct PlozziOSItemDetailView: View {
    @State private var detailViewModels =
        KeyedViewStateCache<PlozziOSDetailViewModelKey, ItemDetailViewModel>()

    @Environment(HomeViewModel.self) private var homeViewModel: HomeViewModel?
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.locale) private var locale
    let appModel: PlozziOSAppModel
    let provider: (any MediaProvider)?
    let item: MediaItem
    let seerService: SeerService?
    let originSourceAccountID: String?
    let playlistOrigin: VideoPlaylistPlaybackOrigin?
    let openingArtwork: PlozziOSHeroArtworkSeed?
    let linkedItem: MediaItem?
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
            .plozziOSTracksHeroContainerHeight(enabled: usesVerticalToolbar)
            .environment(\.plozziOSDetailArtworkReplay, appModel.detailArtworkReplay)
            .modifier(PlozziOSDetailScrollEdge())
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
        } else if !(presentsEpisodeAsSubject && item.kind == .episode),
                  let series = SeriesEpisodeEntry.parent(for: item, originAccountID: originSourceAccountID) {
            canonicalDetail(for: series)
        } else {
            canonicalDetail(for: item)
        }
    }

    @ViewBuilder
    private func canonicalDetail(for resolvedItem: MediaItem) -> some View {
        let contextItem = item
        let initialSeasonID = contextItem.kind == .season
            ? contextItem.id
            : contextItem.kind == .episode ? nil : contextItem.seasonID
        let initialEpisode = presentsEpisodeAsSubject && contextItem.kind == .episode
            ? contextItem
            : nil
        let key = PlozziOSDetailViewModelKey(
            itemID: resolvedItem.stablePresentationID,
            libraryOrigin: originSourceAccountID
        )
        let model = try? detailViewModels.value(forKey: key) {
            let created = try detailEnvironment.makeViewModel(
                for: resolvedItem, libraryOrigin: originSourceAccountID
            )
            created.configureSeriesSelection(
                initialSeasonID: initialSeasonID,
                initialEpisode: initialEpisode
            )
            return created
        }
        if let model {
            PlozziOSCanonicalItemDetailView(
                provider: provider,
                viewModel: model,
                openingKind: resolvedItem.kind,
                seerService: seerService,
                playlistOrigin: playlistOrigin,
                initialSeasonID: initialSeasonID,
                initialEpisode: initialEpisode,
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
            seasonOverviewLoader: {
                await DetailMetadataResolver.household.seasonOverviews(for: $0, season: $1, missing: $2, language: $3)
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozziOSHeroContainerHeight) private var heroContainerHeight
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
    @Environment(\.mediaItemArtworkNavigator) private var artworkItemNavigator
    @State private var tagBrowser: HomeRowBrowseModel?
    @State private var viewModel: ItemDetailViewModel
    @State private var isPageVisible = false
    @State private var playbackPreparation = DetailPlaybackPreparationCoordinator()
    @State private var preparationSourceSwitch = UUID()
    @State private var isPreparationSourceSwitching = false
    @State private var playbackRequest: PlozziOSPlaybackRequest?
    @State private var pendingResumeRequest: PlozziOSPlaybackRequest?
    @State private var linkedPlaybackError: AppError?
    @State private var downloadRecord: DownloadedMediaRecord?
    @State private var downloadError: String?
    @State private var requestError: LocalizedStringResource?
    @State private var checkingLibrary = false
    @State private var isRequesting = false
    @State private var requestConfirmationItem: MediaItem?
    @State private var requestConfirmationSeasons: [Int]?
    @State private var requestConfirmationContext: String?
    @State private var seasonRequestState = SeasonRequestState()
    @State private var seasonToolbarReady = false
    @Environment(\.plozziOSInitialSeasonRequest) private var initialSeasonRequest
    @State private var didOpenInitialSeasonRequest = false
    @State private var seasonRequestScope: String?
    @State private var seasonRequestRefreshID = UUID()
    @State private var seasonRequestRefreshFailed = false
    @State private var caughtUpSeasonNumbers = Set<Int>()
    @State private var isRefreshingSeasonRequests = false
    @State private var seasonRequestRetryToken = 0
    @State private var movieReceipt: (context: String, status: MediaAvailabilityStatus)?
    private var requestStatusOverride: MediaAvailabilityStatus? {
        get {
            guard let movieReceipt, movieReceipt.context == appModel.plozziOSSeasonRequestContextID else { return nil }
            return movieReceipt.status
        }
        nonmutating set {
            movieReceipt = newValue.map { (appModel.plozziOSSeasonRequestContextID, $0) }
        }
    }
    @State private var sourceOverride: String?
    @State private var versionOverride: String?
    @State private var seasonSheet: PlozziOSSeasonPickerMode?
    @State private var heroPullDistance: CGFloat = 0
    @State private var isInteractivePopActive = false
    @State private var isHeroScrollActive = false
    private let seerService: SeerService?
    private let openingKind: MediaItemKind
    private var isDiscoveryItem: Bool { viewModel.isDiscoveryItem }
    private let initialSeasonID: String?
    private let initialEpisode: MediaItem?
    private let playlistOrigin: VideoPlaylistPlaybackOrigin?
    private let originProvider: (any MediaProvider)?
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
    }

    private var seriesPlayTarget: MediaItem? {
        viewModel.seriesSelection.playTarget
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
        .navigationDestination(item: $tagBrowser) { [appModel] browser in
            PlozziOSRowBrowser(browser: browser, appModel: appModel)
        }
        .onChange(of: tagBrowser?.routeIsCurrent) { _, current in
            if current == false {
                tagBrowser?.invalidate()
                tagBrowser = nil
            }
        }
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
        .plozzOnPageAppearanceChange { appeared in
            guard appeared, !seasonToolbarReady, openingKind == .series else { return }
            // UIKit folds toolbar changes into an active navigation push. Defer the
            // toolbar item until the push finishes, not the fetch.
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) {
                seasonToolbarReady = true
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                let mute = PlozziOSDetailAudioMuteControl(
                    trailer: trailerController, themeMusic: themeMusicController,
                    itemID: viewModel.state.value?.item.id,
                    themePlaybackID: viewModel.themeMusicPlaybackID,
                    isActive: isPageVisible && playbackRequest == nil
                )
                if !usesVerticalToolbar { mute }

                if let detail = viewModel.state.value {
                    if detail.item.kind == .series {
                        let presentation = seriesDownloadPresentation(for: detail)
                        let showsRequests = (seasonToolbarReady || reduceMotion || openingKind != .series)
                            && presentation.canRequestSeasons
                            && !presentation.showsHeroRequest(hasPlayAction: seriesPlayTarget != nil)
                        if !usesVerticalToolbar, showsRequests {
                            seasonRequestToolbarButton(for: detail)
                        }
                        Button {
                            seasonSheet = .downloads
                        } label: {
                            DownloadsToolbarIcon()
                        }
                        .accessibilityLabel("Downloads")
                        if usesVerticalToolbar, showsRequests {
                            seasonRequestToolbarButton(for: detail)
                        }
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
                        .id("\(downloadItem.sourceAccountID ?? "")|\(downloadItem.id)|\(downloadItem.selectedVersionID ?? "")")
                    } else if detail.item.kind == .movie {
                        Button { seasonSheet = .downloads } label: { DownloadsToolbarIcon() }
                            .accessibilityLabel("Downloads")
                    }
                } else if openingKind == .movie || openingKind == .series {
                    Button("Downloads", systemImage: "arrow.down.circle") {}.disabled(true)
                }
                if usesVerticalToolbar { mute }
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
                        if seerService?.hasRequestDestination != true || detail.item.requestTMDbID == nil {
                            actionInfoSheet(title: "Requests") {
                                ContentUnavailableView("Requests Unavailable", systemImage: "plus.circle",
                                    description: seerService?.hasRequestDestination == true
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
        .onChange(of: viewModel.state.value?.item.id, initial: true) { _, _ in
            guard !didOpenInitialSeasonRequest, let initialSeasonRequest, let linkedItem,
                  initialSeasonRequest.matches(linkedItem), let detail = viewModel.state.value,
                  detail.item.id == linkedItem.id, isMediaLinkCurrent(), !appModel.profiles.activeProfile.isKids,
                  seriesDownloadPresentation(for: detail).canRequestSeasons else { return }
            didOpenInitialSeasonRequest = true
            seasonSheet = .requests
        }
        .onChange(of: appModel.plozziOSSeasonRequestContextID) {
            if seasonSheet == .requests { seasonSheet = nil }
            requestConfirmationItem = nil
            requestConfirmationSeasons = nil
            requestConfirmationContext = nil
            requestError = nil
        }
        .task(id: locale.identifier) {
            viewModel.configureSeriesSelection(
                initialSeasonID: initialSeasonID,
                initialEpisode: initialEpisode
            )
            viewModel.updateMetadataLanguage(locale.identifier)
            await viewModel.loadIfNeeded()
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
        .modifier(requestPresentation(inRequestSheet: false))
        .youTubeTrailerOpeningFailures(trailerOpening)
        .externalMediaOpeningFailures(externalOpening)
        .alert("Unable to Open Title", isPresented: Binding(
            get: { linkedPlaybackError != nil }, set: { if !$0 { linkedPlaybackError = nil } }
        ), presenting: linkedPlaybackError) { _ in Button("OK", role: .cancel) {} } message: { Text($0.userMessage) }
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
            item: $playbackRequest, orientation: appModel.settings.playback.settings.orientation,
            versionSelectionMode: appModel.settings.playback.settings.versionSelectionMode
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
        let seriesTarget = seriesPlayTarget
        let versionTarget = viewModel.episodeWithEnrichedBadges(seriesTarget ?? detail.item)
        let heroTarget = HeroContentPolicy.detailSubject(focused: versionTarget, root: detail.item)
        let trailer = viewModel.trailers.first
        let playableHeroTarget = seriesTarget.map(playbackItem(for:))
            ?? detailPlayableItem(for: detail.item)
        let showsPlayPlaceholder = !isDiscoveryItem
            && DetailPlaybackSelection.showsPlayPlaceholder(
                for: detail.item, hasPlayTarget: playableHeroTarget != nil,
                childrenLoaded: detail.childrenLoaded,
                seriesResolution: viewModel.seriesSelection.playResolution
            )
        let request = heroRequest(for: detail, hasPlayAction: playableHeroTarget != nil || showsPlayPlaceholder)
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
            dynamicTypeSize: dynamicTypeSize,
            containerHeight: heroContainerHeight,
            usesVerticalToolbar: usesVerticalToolbar
        ) / 2
        return ScrollView {
            // Without type erasure, the LazyVStack builder holds the full section tuple
            // in one frame and can overflow the main thread's stack.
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
                    actionHandler: appModel.mediaItemActionHandler,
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
                    trailerItem: trailer,
                    onPlayTrailer: trailer != nil || viewModel.isTrailerLookupPending ? { play($0) } : nil,
                    heroRequest: request,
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
                        seasonPickerStyle: appModel.settings.detailPage.settings.seasonPickerStyle,
                        seasons: detail.children.filter { $0.kind == .season },
                        looseEpisodes: detail.children.filter { $0.kind == .episode },
                        initialSeasonID: initialSeasonID,
                        initialEpisode: initialEpisode,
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
                        : nil,
                    onSelectTag: appModel.allowsHomeContentAccess && !appModel.isOfflineMode ? openTag : nil
                ))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .plozzDesktopMediaRailLayout()
        }

        .mdbListDetailRatings(for: detail.item, spoilers: appModel.settings.spoilers.settings,
                              settings: appModel.settings.detailPage.settings)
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
        .task(id: checkingLibrary) {
            if checkingLibrary {
                defer { checkingLibrary = false }
                await viewModel.refreshDiscoveryStatusNow()
                guard !Task.isCancelled else { return }
                if viewModel.isDiscoveryItem, viewModel.state.value?.item.availability?.reportsLibraryCopy == true {
                    appModel.transientStatusPresenter.present(icon: "magnifyingglass", text: "No matching title in your libraries.")
                }
                return
            }
            await pollDiscoveryStatus()
        }
        .onChange(of: detail.item.availability) { _, status in
            if let status, !status.isRequestable { requestStatusOverride = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            guard let mutation = MediaItemMutation.from(note) else { return }
            viewModel.applyWatchedState(mutation)
        }
    }

    private func pollDiscoveryStatus() async {
        while isDiscoveryItem && !Task.isCancelled {
            let item = viewModel.state.value?.item
            let transitional: Bool
            switch item?.availability {
            case .pending: transitional = true
            case .processing: transitional = item?.downloadProgress == nil
            default: transitional = requestStatusOverride != nil
            }
            try? await Task.sleep(for: transitional ? .seconds(4) : .seconds(20))
            guard isDiscoveryItem, !Task.isCancelled else { return }
            await viewModel.refreshDiscoveryStatusNow(recheckLibrary: false)
        }
    }

    private func openTag(_ tag: String, subject: MediaItem) {
        guard appModel.allowsHomeContentAccess, !appModel.isOfflineMode else { return }
        let owner = appModel.navigationLibrariesScopeKey
        let disabled = appModel.settings.homeVisibility.visibility.disabledKeys
        tagBrowser = .tagged(
            tag, excluding: subject, accounts: appModel.accountsProviders.homeAccounts,
            disabledKeys: disabled, identitySources: appModel.identityIndex.identitySourcesProvider
        ) { [appModel] in
            appModel.allowsHomeContentAccess && !appModel.isOfflineMode && appModel.navigationLibrariesScopeKey == owner
                && appModel.settings.homeVisibility.visibility.disabledKeys == disabled
        }
    }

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

    /// Both standalone episode pages and series pages with a resume target can have an
    /// initialEpisode, so its presence cannot identify the page.
    private func showsEpisodeSubjectHero(_ item: MediaItem) -> Bool {
        presentsEpisodeAsSubject && item.kind == .episode
    }

    private func heroRequest(
        for detail: ItemDetailViewModel.Detail,
        hasPlayAction: Bool
    ) -> PlozziOSHeroRequest? {
        let item = detail.item
        if seriesDownloadPresentation(for: detail).showsHeroRequest(hasPlayAction: hasPlayAction) {
            let availability = currentSeasonRequestAvailability(for: detail)
            if !currentSeasonRequestRefreshFailed(for: detail),
               availability?.hasNothingLeftToRequest(verifiedSeasons: caughtUpSeasonNumbers) == true {
                return nil
            }
            return PlozziOSHeroRequest(
                cta: .request,
                isRequesting: isRequesting,
                actingName: appModel.activeSeerrRequestActingName,
                onRequest: { beginRequest($0) },
                readiness: currentSeasonRequestRefreshFailed(for: detail) ? .retrySeasons : .ready,
                seasonAvailability: availability,
                onOpenSeasonRequests: { seasonSheet = .requests }
            )
        }
        guard !hasPlayAction, isDiscoveryItem, item.kind == .movie,
              let seerService, seerService.hasRequestDestination, seerService.hasRequestIdentity(for: item) else { return nil }
        return PlozziOSHeroRequest(
            cta: MediaItem.heroCTA(
                availability: item.availability,
                requestOverride: requestStatusOverride,
                downloadProgress: item.downloadProgress,
                hasValidatedPlayableSource:
                    item.hasPlayableLibraryTarget(
                        additionalSources: availableSources
                    ),
                seerConnected: true,
                releaseDate: item.releaseDate,
                hasDownloadActivity: item.hasRequestDownloadActivity == true
            ),
            isRequesting: isRequesting || checkingLibrary,
            actingName: appModel.activeSeerrRequestActingName,
            onRequest: { beginRequest($0) },
            requestTitle: "Request Movie",
            onCheckLibrary: { checkingLibrary = true }
        )
    }

    private func seriesDownloadPresentation(
        for detail: ItemDetailViewModel.Detail
    ) -> SeriesDownloadPresentation {
        SeriesDownloadPresentation(
            item: detail.item,
            children: viewModel.seriesLibraryChildren(for: detail, requiringPlayableEpisodes: true),
            isDiscoveryItem: isDiscoveryItem,
            seerConnected: seerService?.hasRequestDestination == true
        )
    }

    @ViewBuilder
    private func seasonRequestToolbarButton(for detail: ItemDetailViewModel.Detail) -> some View {
        if currentSeasonRequestRefreshFailed(for: detail) {
            Button("Retry Seasons", systemImage: "arrow.clockwise") { seasonSheet = .requests }
                .accessibilityIdentifier("detail-season-requests")
        } else if let availability = currentSeasonRequestAvailability(for: detail),
                  !availability.hasNothingLeftToRequest(verifiedSeasons: caughtUpSeasonNumbers) {
            let presentation = SeasonRequestPresentation(availability: availability)
            let canRequest = availability.canonicalNumberedSeasons.contains {
                $0.isRequestable && !caughtUpSeasonNumbers.contains($0.number)
            }
            let status: (symbol: String, value: Text) = if canRequest {
                ("plus.circle", Text("Request Seasons"))
            } else if presentation.hasFailures || presentation.allActiveRequestsAwaitRelease
                        || presentation.allActiveRequestsAwaitApproval {
                (presentation.systemImage, Text(presentation.title))
            } else if availability.hasDownloadActivity || presentation.hasActiveRequests {
                ("clock", Text("Requested"))
            } else {
                (presentation.systemImage, Text(presentation.title))
            }
            Button {
                seasonSheet = .requests
            } label: {
                SeasonRequestToolbarIcon(
                    symbol: status.symbol, progress: availability.downloadProgress,
                    animateEntrance: isPageVisible && !usesVerticalToolbar
                )
            }
            .accessibilityLabel("Season Requests")
            .accessibilityValue(
                availability.downloadProgress.map { Text("Server download: \($0, format: .percent.precision(.fractionLength(0)))") }
                    ?? status.value
            )
            .accessibilityIdentifier("detail-season-requests")
        }
    }

    private func movieRequestStatus(for item: MediaItem) -> MediaAvailabilityStatus {
        item.hasPlayableLibraryTarget(additionalSources: availableSources)
            ? .available : requestStatusOverride ?? item.availability ?? .unknown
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
        if !item.kind.needsPlaybackTargetResolution {
            if let linkedItem, usesLinkedSelection(for: item) || item.explicitSourceSelection {
                let selection = item.retainingLinkedLibrary(from: linkedItem)
                let libraryOwner = usesLinkedSelection(for: item) ? linkedItem : selection
                guard selection.locallyValidatedPlayableSource,
                      linkedLibraryScope.allowsPlaybackTarget(selection, for: libraryOwner)
                else { linkedPlaybackError = .notFound; return }
                var request = PlozziOSPlaybackRequest(resolvedLinkItem: selection)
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
            if usesLinkedSelection(for: item) {
                do {
                    let episode = try await HeroPlayTargetResolver.linkedPlaybackTarget(
                        for: item, provider: provider, scope: linkedLibraryScope
                    )
                    guard !Task.isCancelled, appModel.navigationLibrariesScopeKey == scope,
                          appModel.isActiveProfileAuthorized, isMediaLinkCurrent() else { return }
                    var request = PlozziOSPlaybackRequest(resolvedLinkItem: episode)
                    if fromBeginning { request.startPosition = 0 }
                    presentPlay(request)
                } catch {
                    if !Task.isCancelled, isMediaLinkCurrent() { linkedPlaybackError = error as? AppError ?? .notFound }
                }
                return
            }
            guard let episode = await HeroPlayTargetResolver.playbackTarget(
                for: item,
                provider: provider
            ), !Task.isCancelled, appModel.navigationLibrariesScopeKey == scope,
               appModel.isActiveProfileAuthorized, isMediaLinkCurrent() else { return }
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
            return DetailPlaybackSelection.applyingResumeItem(item, to: linkedItem)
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

    private var linkedLibraryScope: LibraryMatchScope {
        LibraryMatchScope(accountIDs: Set(appModel.accountsProviders.resolvedActiveAccounts.map(\.account.id)),
                          disabledKeys: appModel.settings.homeVisibility.visibility.disabledKeys)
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
              let target = (detail.item.kind == .series || detail.item.kind == .season)
                ? seriesPlayTarget
                : detail.item,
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
        // Remembering the first destination refreshes coverage, but does not
        // invalidate this same viewer's accepted movie request.
        if context != appModel.plozziOSSeasonRequestContextID {
            if seasons == nil, case let .success(status) = outcome { requestStatusOverride = status }
            return
        }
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
              seerService.hasRequestDestination else {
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
            withAnimation(seasonToolbarAnimation(for: detail)) { seasonRequestRefreshFailed = true }
            return false
        }
        guard let caughtUp = await verifiedCaughtUpSeasons(for: refreshed, detail: detail, scope: scope, refreshID: refreshID),
              !Task.isCancelled, seasonRequestRefreshID == refreshID,
              viewModel.state.value.map({ seasonRequestScopeKey(for: $0) }) == scope else { return false }
        withAnimation(seasonToolbarAnimation(for: detail)) {
            seasonRequestState.apply(
                refreshed,
                presentInLibrary: viewModel.seriesLibraryChildren(for: detail).compactMap(\.seasonNumber)
            )
            caughtUpSeasonNumbers = caughtUp
            seasonRequestRefreshFailed = false
        }
        return true
    }

    private func seasonToolbarAnimation(for detail: ItemDetailViewModel.Detail) -> Animation? {
        guard #available(iOS 26, *), isPageVisible, !reduceMotion, seasonSheet == nil,
              seasonRequestState.availability == nil, !seasonRequestRefreshFailed,
              !seriesDownloadPresentation(for: detail).showsHeroRequest(hasPlayAction: seriesPlayTarget != nil)
        else { return nil }
        return .smooth(duration: 0.32)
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

struct PlozziOSVersionPickerPopover: View {
    let versions: [MediaVersion]
    let selectedVersionID: String
    let onSelectVersion: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(versions) { version in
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
    @Environment(\.themePalette) private var palette
    let item: MediaItem
    let availability: MediaAvailabilityStatus
    let isRequesting: Bool
    let errorMessage: LocalizedStringResource?
    let actingName: String?
    let onRequest: (MediaItem) -> Void

    private var requestCTA: HeroCTA {
        MediaItem.heroCTA(
            availability: item.availability, requestOverride: availability, downloadProgress: item.downloadProgress,
            hasValidatedPlayableSource: item.hasPlayableLibraryTarget(), seerConnected: true,
            releaseDate: item.releaseDate,
            hasDownloadActivity: item.hasRequestDownloadActivity == true
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch availability {
            case .unknown, .deleted:
                MediaRequestButton(isSubmitting: isRequesting) {
                    onRequest(item)
                } label: { loading in
                    Label {
                        Text(item.kind == .series ? "Request Series" : "Request Movie")
                    } icon: {
                        ActionProgressIcon(systemName: "plus.rectangle.on.folder", isLoading: loading)
                            .tint(palette.secondaryText)
                    }
                }
                .plozzActionButton(role: .primary)
                if let actingName {
                    Text("Request as \(actingName)")
                        .font(.footnote)
                        .plozzForeground(.secondary)
                }
            case .pending, .processing:
                Label(requestCTA.requestStatusTitle, systemImage: requestCTA.requestStatusSystemImage)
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

private enum PlozziOSSeasonDownloadError: LocalizedError {
    case serverUnavailable

    var errorDescription: LocalizedStringResource? {
        switch self {
        case .serverUnavailable:
            return "The selected server is no longer available."
        }
    }
}

struct PlozziOSCastSection: View {
    @Environment(\.locale) private var locale
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.themePalette) private var palette
    @ScaledMetric(relativeTo: .subheadline) private var regularBottomPadding: CGFloat = 32
    @ScaledMetric(relativeTo: .subheadline) private var compactBottomPadding: CGFloat = 24
    @Environment(\.mediaPersonSourceNavigator) private var openPerson
    let people: [MediaPerson]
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
                        .buttonStyle(.plain)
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
        .padding(.vertical, verticalPadding)
    }

    private var verticalPadding: CGFloat {
        horizontalSizeClass == .compact ? compactBottomPadding : regularBottomPadding
    }

}


private struct PlozziOSDetailScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

/// The opaque toolbar surface hugs its label, so the label must supply the 44 pt target.
private struct DownloadsToolbarIcon: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

    var body: some View {
        Image(systemName: "arrow.down.circle")
            .frame(minWidth: reduceTransparency ? 44 : nil, minHeight: reduceTransparency ? 44 : nil)
            .contentShape(Rectangle())
    }
}
#endif
