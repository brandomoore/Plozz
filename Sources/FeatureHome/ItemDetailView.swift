#if canImport(SwiftUI)
import CoreNetworking
import SwiftUI
import TrackerSettingsUI
import CoreModels
import CoreUI
import FeatureHomeCore
#if canImport(UIKit)
import UIKit
#endif

public struct ItemDetailView: View {
    @State private var viewModel: ItemDetailViewModel
    private let spoilerSettings: SpoilerSettings
    private let onPlay: (MediaItem) -> Void
    private let onSelectChild: (MediaItem) -> Void
    /// A pushed navigationDestination can miss the router installed on the owning stack, so
    /// pass the navigation handler directly.
    private let onNavigate: ((MediaItem) -> Void)?
    /// Cast IDs belong to the server that answered the detail request. A merged navigation seed
    /// may not name that account.
    private let onSelectPerson: ((MediaPerson, String?) -> Void)?
    private let onSelectTag: ((String, MediaItem) -> Void)?
    private let stackDepth: DetailStackDepth?
    @State private var pageIdentity = UUID()
    @State private var isPageVisible = false
    @State private var playbackPreparation = DetailPlaybackPreparationCoordinator()
    @State private var movieCheckAttempt = 0
    @Environment(\.detailPlaybackPreparationAllowed) private var preparationAllowed
    @State private var preparationSourceSwitch = UUID()
    @State private var isPreparationSourceSwitching = false
    private let heroTrailerResolver: HeroTrailerResolving
    private let preservesHeroTrailerOnDisappear: @MainActor (String) -> Bool
    private var isDiscoveryItem: Bool { viewModel.isDiscoveryItem }
    private let seerConnected: Bool
    private let onRequest: ((MediaItem) async -> MediaRequestActionResult)?
    private let requestAvailabilityRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    private let onRequestSeasons: ((MediaItem, [Int]) async -> MediaRequestActionResult)?
    /// A nil acting name means Seerr requests run as the unrestricted admin.
    private let requestActingName: String?
    private let confirmAdminRequest: Bool
    private let initialSeasonID: String?
    private let initialEpisode: MediaItem?
    @FocusState private var playFocused: Bool
    @State private var movieReceded = false
    @State private var movieTransitionID: UUID?
    @State private var movieHeroReady = false
    @Environment(\.plozzPrefersFlatCompositing) private var legacyTV
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.seasonRequestContextID) private var seasonRequestContextID
    @FocusState private var emptyBackFocused: Bool

    private let capabilities: MediaCapabilities
    private let versionPreferences: VersionPreferenceStoring
    @State private var versionOverride: String?
    @State private var linkedPlaybackItem: MediaItem?
    @State private var sourceOverride: String?
    @State private var isMovieRequestInFlight = false
    @State private var checkingLibrary = false
    @State private var requestOverride: MediaAvailabilityStatus?
    @State private var requestFailure: RequestFailureAlert?
    @State private var showingAdminConfirm = false
    @State private var pendingAdminRequest: PendingRequestIntent?
    @State private var seasonRequestState = SeasonRequestState()
    @State private var seasonRequestScope: String?
    @State private var seasonRequestRefreshID = UUID()
    private var seasonRequestAvailability: MediaRequestAvailability? { seasonRequestState.availability }
    @State private var seasonRequestAvailabilityResolved = false
    @State private var seasonRequestAvailabilityFailed = false
    @State private var seasonRequestRetryToken = 0
    @State private var isSeasonRequestInFlight = false
    @AppStorage("seerr.adminRequestAcknowledged") private var adminRequestAcknowledged = false
    @Environment(HeroTrailerController.self) private var heroTrailerController
    @Environment(HeroBackgroundSettingsModel.self) private var heroBackground

    private struct RequestFailureAlert: Identifiable {
        let id = UUID()
        let title: Text
        let message: MediaRequestActionResult.FailureMessage?
    }

    private struct PendingRequestIntent {
        let item: MediaItem
        let seasons: [Int]?
    }

    public init(
        viewModel: ItemDetailViewModel,
        spoilerSettings: SpoilerSettings = .default,
        onPlay: @escaping (MediaItem) -> Void,
        onSelectChild: @escaping (MediaItem) -> Void,
        onNavigate: ((MediaItem) -> Void)? = nil,
        onSelectPerson: ((MediaPerson, String?) -> Void)? = nil,
        onSelectTag: ((String, MediaItem) -> Void)? = nil,
        stackDepth: DetailStackDepth? = nil,
        heroTrailerResolver: @escaping HeroTrailerResolving = { _ in nil },
        preservesHeroTrailerOnDisappear: @escaping @MainActor (String) -> Bool = { _ in false },
        initialSeasonID: String? = nil,
        initialEpisode: MediaItem? = nil,
        linkedPlaybackItem: MediaItem? = nil,
        seerConnected: Bool = false,
        onRequest: ((MediaItem) async -> MediaRequestActionResult)? = nil,
        requestAvailabilityRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)? = nil,
        onRequestSeasons: ((MediaItem, [Int]) async -> MediaRequestActionResult)? = nil,
        requestActingName: String? = nil,
        confirmAdminRequest: Bool = false,
        capabilities: MediaCapabilities = .detected(),
        versionPreferences: VersionPreferenceStoring = VersionPreferenceStore()
    ) {
        _viewModel = State(initialValue: viewModel)
        self.spoilerSettings = spoilerSettings
        self.onPlay = onPlay
        self.onSelectChild = onSelectChild
        self.onNavigate = onNavigate
        self.onSelectPerson = onSelectPerson
        self.onSelectTag = onSelectTag
        self.stackDepth = stackDepth
        self.heroTrailerResolver = heroTrailerResolver
        self.preservesHeroTrailerOnDisappear = preservesHeroTrailerOnDisappear
        self.initialSeasonID = initialSeasonID
        self.initialEpisode = initialEpisode
        _linkedPlaybackItem = State(initialValue: linkedPlaybackItem)
        _versionOverride = State(initialValue: linkedPlaybackItem?.selectedVersionID)
        self.seerConnected = seerConnected
        self.onRequest = onRequest
        self.requestAvailabilityRefresh = requestAvailabilityRefresh
        self.onRequestSeasons = onRequestSeasons
        self.requestActingName = requestActingName
        self.confirmAdminRequest = confirmAdminRequest
        self.capabilities = capabilities
        self.versionPreferences = versionPreferences
    }

    public var body: some View {
        let _ = plozzPrintChanges { Self._printChanges() }
        let _ = PlozzBodyRate.tick("ItemDetail")
        ContentStateView(
            state: viewModel.state,
            onRetry: { Task { await viewModel.load() } }
        ) { detail in
            if isShed {
                Color.clear
            } else if isDiscoveryItem {
                container(detail)
            } else if detail.item.kind == .series {
                SeriesDetailView(
                    series: detail.item,
                    hasChildOnTop: hasChildOnTop,
                    preparationIsActive: isTrailerOwner && !isPreparationSourceSwitching,
                    seasons: detail.children.filter { $0.kind == .season },
                    looseEpisodes: detail.children.filter { $0.kind == .episode },
                    viewModel: viewModel,
                    spoilerSettings: spoilerSettings,
                    onPlay: onPlay,
                    requestAvailability: seasonRequestAvailability?.markingPresentInLibrary(
                        detail.children.compactMap { child in
                            child.kind == .season || child.kind == .episode ? child.seasonNumber : nil
                        }
                    ),
                    requestAvailabilityFailed: seasonRequestAvailabilityFailed,
                    onRefreshRequests: { seasonRequestRetryToken += 1 },
                    isRequestingSeasons: isSeasonRequestInFlight,
                    onRequestSeasons: onRequestSeasons == nil ? nil : { seasons in
                        requestTapped(detail.item, seasons: seasons)
                    },
                    onSelectServer: { source in
                        switchPreparationSource(source.accountID)
                    },
                    onSelectRelated: onSelectChild,
                    onSelectTag: onSelectTag,
                    initialSeasonID: initialSeasonID ?? viewModel.preselectedSeasonID,
                    initialEpisode: initialEpisode,
                    capabilities: capabilities,
                    versionPreferences: versionPreferences
                )
            } else if case let .failed(error)? = detail.collectionMembersState {
                ContentStateView(
                    state: LoadState<Int>.failed(error),
                    onRetry: { Task { await viewModel.retryCollectionMembers() } }
                ) { _ in EmptyView() }
            } else if isEmptyContainer(detail) {
                emptyFolderState(detail.item)
            } else if isLoadingContainer(detail) {
                // Keep a focusable Back control while a folder is loading or empty.
                // With no focus target, tvOS Menu can exit the app instead of
                // popping the page.
                loadingFolderState(detail.item)
            } else {
                container(detail)
            }
        }
        .environment(\.plozzArtworkArea, .details)
        .artworkGradientBackground(
            scope: ObjectIdentifier(viewModel), isVisible: isPageVisible && !hasChildOnTop
        )
        .toolbar(.hidden, for: .tabBar)
        .cinematicDetailPage(isEnabled:
            initialEpisode != nil
                || viewModel.state.value?.item.kind == .movie
                || viewModel.state.value?.item.kind == .series
                || viewModel.state.value?.item.kind == .season,
            waitsForBackdrop: true,
            revealsEpisodesLast: initialEpisode != nil
                || viewModel.state.value?.item.kind == .series
                || viewModel.state.value?.item.kind == .season
        )
        .task(id: locale.identifier) {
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
            isActive: isTrailerOwner && !isPreparationSourceSwitching,
            coordinator: playbackPreparation
        )
        .task(id: movieCheckID) {
            guard movieCheckID != nil, let item = viewModel.state.value?.item else { return }
            if streamCheck(for: item) == .unavailable {
                await viewModel.loadUnavailableMovieRelease(for: item)
            } else {
                await viewModel.checkMovieStreams(for: item)
            }
        }
        .alert("Couldn't load versions", isPresented: Binding(
            get: { viewModel.playbackInventoryRetryError != nil },
            set: { if !$0 { viewModel.playbackInventoryRetryError = nil } }
        )) {
            Button("OK", role: .cancel) { viewModel.playbackInventoryRetryError = nil }
        } message: {
            if let error = viewModel.playbackInventoryRetryError { Text(error) }
        }
        .onDisappear {
            isPageVisible = false
            viewModel.suspendEnrichment()
            let itemID = viewModel.state.value?.item.id
            if let itemID {
                if !preservesHeroTrailerOnDisappear(itemID) {
                    heroTrailerController.stop(ifShowing: itemID, ownedBy: trailerHandlerOwnerID)
                }
                heroTrailerController.clearEndHandler(ownerID: trailerHandlerOwnerID)
            }
        }
        .onAppear {
            isPageVisible = true
            MainThreadStallProbe.context = "detail"
            viewModel.resumeEnrichmentIfNeeded()
        }
        .onChange(of: viewModel.relatedTitlesLoader?.libraryScope) { _, _ in
            if isPageVisible { viewModel.refreshRelatedLibraryScope() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            if let mutation = MediaItemMutation.from(note) {
                viewModel.applyWatchedState(mutation)
            } else {
                Task { await viewModel.reload() }
            }
        }
        .onChange(of: seasonRequestContextID) { _, _ in
            if !isMovieRequestInFlight { requestOverride = nil }
        }
        .task(id: seasonRequestRefreshKey) {
            await refreshVisibleSeasonRequests()
        }
        .task(id: checkingLibrary) {
            guard checkingLibrary else { return }
            defer { checkingLibrary = false }
            await viewModel.refreshDiscoveryStatusNow()
            if !Task.isCancelled, isDiscoveryItem, viewModel.state.value?.item.availability?.reportsLibraryCopy == true {
                requestFailure = RequestFailureAlert(title: Text("No matching title in your libraries."), message: nil)
            }
        }
        .task(id: heroBackground.settings.trailerSources) {
            await viewModel.refreshTrailerPolicy()
        }
        .task(id: heroTrailerTaskID) {
            guard let item = viewModel.state.value?.item else { return }
            HandoffDiagnostics.emit("trailer DETAIL item=\(HandoffDiagnostics.correlationID(item.id)) enabled=\(heroBackground.settings.detailTrailerEnabled) owner=\(isTrailerOwner)")
            guard isTrailerOwner else {
                if isPageVisible || !preservesHeroTrailerOnDisappear(item.id) {
                    heroTrailerController.stop(ifShowing: item.id, ownedBy: trailerHandlerOwnerID)
                }
                heroTrailerController.clearEndHandler(ownerID: trailerHandlerOwnerID)
                return
            }
            guard heroBackground.settings.detailTrailerEnabled else {
                heroTrailerController.stop(ifShowing: item.id)
                heroTrailerController.clearEndHandler(ownerID: trailerHandlerOwnerID)
                return
            }
            if heroTrailerController.currentItemID != nil,
               !heroTrailerController.isShowing(item.id) {
                heroTrailerController.stop()
            }
            let ownerID = trailerHandlerOwnerID
            heroTrailerController.setEndHandler(ownerID: ownerID) {
                heroTrailerController.stop(ifShowing: item.id, ownedBy: ownerID)
            }
            guard !heroTrailerController.isShowing(item.id) else {
                heroTrailerController.claimSurface(.detail, itemID: item.id)
                heroTrailerController.setPaused(false, surfaceRole: .detail)
                heroTrailerController.startPrepared()
                return
            }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            guard let source = await heroTrailerResolver(item),
                  !Task.isCancelled,
                  isTrailerOwner,
                  heroBackground.settings.detailTrailerEnabled,
                  viewModel.state.value?.item.id == item.id else { return }
            heroTrailerController.play(
                itemID: item.id,
                source: source,
                muted: heroBackground.settings.detailTrailerMuted
            )
            heroTrailerController.claimSurface(.detail, itemID: item.id)
        }
        .confirmationDialog(
            "Request as Admin?",
            isPresented: $showingAdminConfirm,
            titleVisibility: .visible
        ) {
            Button("Request as Admin") {
                adminRequestAcknowledged = true
                if let pendingAdminRequest {
                    performRequest(pendingAdminRequest)
                }
                pendingAdminRequest = nil
            }
            Button("Cancel", role: .cancel) {
                pendingAdminRequest = nil
            }
        } message: {
            Text("This profile isn’t linked to a Seerr user, so the request is made as the unrestricted admin. Link a user in Settings to track requests per person.")
        }
        .alert(item: $requestFailure) { failure in
            Alert(
                title: failure.title,
                message: failure.message.map { detail in
                    switch detail {
                    case let .copy(resource): Text(resource)
                    case let .serverText(text): Text(verbatim: text)
                    }
                },
                dismissButton: .default(Text("OK"))
            )
        }
        #if canImport(AVFoundation)
        .themeMusicPlayback(
            playbackID: viewModel.themeMusicPlaybackID,
            source: viewModel.currentSourceForDisplay,
            isActive: isTrailerOwner
        )
        #endif
        .mediaItemNavigator(onNavigate, preservingInherited: true)
        // Pushing a child can leave the covered page mounted without calling onDisappear,
        // so coverage must be reported by the child.
        .onAppear { stackDepth?.pageAppeared(pageIdentity) }
        .onDisappear { stackDepth?.pageDismissed(pageIdentity) }
        .mediaPersonNavigator(
            onSelectPerson.map { handler in
                { person in
                    handler(person, viewModel.state.value?.item.sourceAccountID)
                }
            }
        )
    }

    private var heroTrailerTaskID: String {
        let itemID = viewModel.state.value?.item.id ?? "-"
        return "\(itemID)|\(heroBackground.settings.detailTrailerEnabled)|\(isTrailerOwner)"
    }

    private var isTrailerOwner: Bool {
        isPageVisible && (stackDepth?.isTopPage(pageIdentity) ?? true)
    }

    private var trailerHandlerOwnerID: String { "detail-\(pageIdentity)" }

    private static let topAnchorID = "item-hero-top"

    private func requestTapped(_ item: MediaItem, seasons: [Int]? = nil) {
        let intent = PendingRequestIntent(item: item, seasons: seasons)
        if confirmAdminRequest && requestActingName == nil && !adminRequestAcknowledged {
            pendingAdminRequest = intent
            showingAdminConfirm = true
        } else {
            performRequest(intent)
        }
    }

    private func performRequest(_ intent: PendingRequestIntent) {
        if let seasons = intent.seasons {
            performSeasonRequest(intent.item, seasons: seasons)
            return
        }
        guard let onRequest, !isMovieRequestInFlight else { return }
        isMovieRequestInFlight = true
        Task {
            let result = await onRequest(intent.item)
            isMovieRequestInFlight = false
            if let status = result.status {
                requestOverride = status
                if status == .pending { await viewModel.refreshDiscoveryStatusNow() }
            } else {
                requestOverride = nil
                if let message = result.confirmation {
                    requestFailure = RequestFailureAlert(title: Text("Requests"), message: .copy(message))
                } else if let title = result.failureTitle {
                    requestFailure = RequestFailureAlert(title: Text(title), message: result.failureMessage)
                }
            }
        }
    }

    private func performSeasonRequest(_ item: MediaItem, seasons: [Int]) {
        guard let onRequestSeasons, !seasons.isEmpty, !isSeasonRequestInFlight else { return }
        let eligible = Set(seasonRequestAvailability?.requestableSeasonNumbers ?? [])
        let selected = Set(seasons).intersection(eligible).sorted()
        guard !selected.isEmpty else {
            seasonRequestRetryToken += 1
            return
        }
        let scope = seasonRequestScope
        isSeasonRequestInFlight = true
        Task {
            let result = await onRequestSeasons(item, selected)
            guard seasonRequestScope == scope else { return }
            if result.status != nil { seasonRequestState.accept(selected) }
            isSeasonRequestInFlight = false
            seasonRequestRetryToken += 1
            if let message = result.confirmation {
                requestFailure = RequestFailureAlert(title: Text("Requests"), message: .copy(message))
            } else if let title = result.failureTitle {
                requestFailure = RequestFailureAlert(title: Text(title), message: result.failureMessage)
            }
        }
    }

    private var seasonRequestScopeKey: String {
        guard seerConnected,
              let item = viewModel.state.value?.item,
              item.kind == .series,
              item.providerIDs["Tmdb"] != nil
        else { return "disabled" }
        return "\(seasonRequestContextID)|\(item.sourceAccountID ?? "_")|\(item.id)|\(item.providerIDs["Tmdb"] ?? "")"
    }

    private var seasonRequestRefreshKey: String {
        let sources = viewModel.sources.map(\.id).sorted().joined(separator: ",")
        return "\(seasonRequestScopeKey)|\(sources)|\(seasonRequestRetryToken)|\(scenePhase == .active)|\(!hasChildOnTop)"
    }

    private func refreshVisibleSeasonRequests() async {
        let scope = seasonRequestScopeKey
        if seasonRequestScope != scope {
            seasonRequestScope = scope
            seasonRequestState.reset()
            seasonRequestAvailabilityResolved = false
            seasonRequestAvailabilityFailed = false
            isSeasonRequestInFlight = false
            pendingAdminRequest = nil
            showingAdminConfirm = false
        }
        guard scenePhase == .active, !hasChildOnTop else { return }
        repeat {
            await refreshSeasonRequestAvailability()
            guard !seasonRequestAvailabilityFailed,
                  seasonRequestAvailability?.seasons.contains(where: \.isInFlight) == true,
                  !Task.isCancelled else { return }
            do { try await Task.sleep(for: .seconds(15)) }
            catch { return }
        } while !Task.isCancelled
    }

    private func refreshSeasonRequestAvailability() async {
        let scope = seasonRequestScopeKey
        let refreshID = UUID()
        seasonRequestRefreshID = refreshID
        guard scope != "disabled",
              let item = viewModel.state.value?.item,
              let requestAvailabilityRefresh
        else {
            seasonRequestState.reset()
            seasonRequestAvailabilityResolved = true
            seasonRequestAvailabilityFailed = false
            return
        }
        if seasonRequestAvailability == nil {
            seasonRequestAvailabilityResolved = false
            seasonRequestAvailabilityFailed = false
        }
        guard let availability = await requestAvailabilityRefresh(item) else {
            guard !Task.isCancelled, seasonRequestScope == scope,
                  seasonRequestRefreshID == refreshID else { return }
            seasonRequestAvailabilityResolved = true
            seasonRequestAvailabilityFailed = true
            return
        }
        let ownedSeasonNumbers = isDiscoveryItem
            ? Set<Int>()
            : await viewModel.ownedSeasonNumbersAcrossSources()
        guard !Task.isCancelled, seasonRequestScope == scope,
              seasonRequestRefreshID == refreshID else { return }
        seasonRequestState.apply(availability, presentInLibrary: Array(ownedSeasonNumbers))
        seasonRequestAvailabilityResolved = true
        seasonRequestAvailabilityFailed = false
    }

    /// A series route can initially display the tapped episode as its seed, so item kind alone
    /// cannot identify an episode page.
    private var presentsEpisodeAsSubject: Bool {
        initialEpisode == nil && viewModel.state.value?.item.kind == .episode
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
        guard isPageVisible, !hasChildOnTop,
              let kind = viewModel.state.value?.item.kind else { return false }
        switch kind {
        case .series, .episode, .movie, .video: return true
        default: return false
        }
    }

    private var hasChildOnTop: Bool {
        coveredBy > 0
    }

    private var coveredBy: Int {
        stackDepth?.pagesCovering(pageIdentity) ?? 0
    }

    private static let shedWhenCoveredBy = 2

    private var isShed: Bool { coveredBy >= Self.shedWhenCoveredBy }

    private func container(_ detail: ItemDetailViewModel.Detail) -> some View {
        let sources = viewModel.sources
        let selection = playbackSelection(for: detail.item)
        let serverChoices = selection.serverChoices
        let effectiveSource = selection.source
        let effectiveVersions = selection.versions
        let effectiveVersionID = selection.selectedVersionID
        let selectedPlayItem = linkedPlaybackItem.map {
            DetailPlaybackSelection.applyingResumeItem(detail.item, to: $0)
        } ?? selection.playItem
        let hasValidatedPlayableSource =
            detail.item.hasPlayableLibraryTarget(additionalSources: sources)
        let usesExternalDetail = isDiscoveryItem
            || !hasValidatedPlayableSource
        let check = streamCheck(for: detail.item)
        let retry = inventoryRetry(for: detail.item, check: check)
        let canPlay = isPlayable(detail.item) && hasValidatedPlayableSource && check == nil && retry == nil
        let requestCTA = MediaItem.heroCTA(
            availability: detail.item.availability,
            requestOverride: requestOverride,
            downloadProgress: detail.item.downloadProgress,
            hasValidatedPlayableSource: hasValidatedPlayableSource,
            seerConnected: seerConnected,
            releaseDate: detail.item.releaseDate,
            hasDownloadActivity: detail.item.hasRequestDownloadActivity == true
        )
        let discoveryStatusLine: LocalizedStringResource? = {
            guard usesExternalDetail else { return nil }
            if detail.item.kind == .series,
               let schedule = detail.upcomingSchedule,
               let line = SeriesUpcoming.heroLine(
                   nextEpisode: schedule.upcomingEpisode,
                   cadence: schedule.cadence,
                   schedule: schedule.upcomingEpisodes
               ) {
                return line
            }
            return detail.externalAvailability?.primaryLine()
        }()
        let stagesMovie = detail.item.kind == .movie && detail.children.isEmpty
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: stagesMovie ? 0 : 32) {
                    DetailHeroView(
                        item: detail.item,
                        heroHeightFraction: detail.children.isEmpty ? 1.0 : 0.8,
                        offersParentNavigation: presentsEpisodeAsSubject,
                        presentsEpisodeStill: presentsEpisodeAsSubject,
                        browserReceded: stagesMovie ? $movieReceded : nil,
                        scheduleLine: discoveryStatusLine,
                        spoilerSettings: spoilerSettings,
                        playTitle: canPlay ? selectedPlayItem.playActionTitle : nil,
                        onPlay: canPlay ? {
                            // Discovery can change the version after SwiftUI captures the action.
                            // Resolve Play at tap time.
                            let item = self.currentPlayItem(for: detail.item)
                            if !item.opensExternalSource { playbackPreparation.handoff(item) }
                            onPlay(item)
                        } : nil,
                        onPlayDisc: canPlay ? { behavior in
                            let item = self.currentPlayItem(for: detail.item)
                            onPlay(item.requestingDiscPlayback(behavior))
                        } : nil,
                        onPlayExternal: canPlay ? { player in
                            let item = self.currentPlayItem(for: detail.item)
                            onPlay(item.requestingExternalPlayer(player))
                        } : nil,
                        showsPlayPlaceholder: check == .checking || retry != nil || (!usesExternalDetail && DetailPlaybackSelection.showsPlayPlaceholder(
                            for: detail.item, hasPlayTarget: canPlay,
                            childrenLoaded: detail.childrenLoaded,
                            seasonLoadState: nil
                        )),
                        movieStreamCheck: check,
                        movieRelease: check == .unavailable ? viewModel.unavailableMovieRelease : nil,
                        onRetryPlaybackInventory: retry,
                        isRetryingPlaybackInventory: viewModel.isRetryingPlaybackInventory(for: detail.item),
                        allowsDeferredActivation: isPageVisible && !hasChildOnTop,
                        deferredActionOwner: ObjectIdentifier(viewModel),
                        playProgress: canPlay ? selectedPlayItem.resumeProgressFraction : nil,
                        playRemainingText: canPlay ? selectedPlayItem.resumeRemainingText : nil,
                        playSeasonEpisodeText: canPlay && !selectedPlayItem.opensExternalSource ? HeroForegroundModelBuilder.seasonEpisodeButtonText(for: detail.item) : nil,
                        onPlayTrailer: viewModel.trailers.first.map { trailer in {
                            if viewModel.canPlayTrailer(trailer) { onPlay(trailer) }
                        } },
                        trailerItem: viewModel.trailers.first,
                        versions: usesExternalDetail || check != nil ? [] : effectiveVersions,
                        selectedVersionID: effectiveVersionID,
                        onSelectVersion: { id in selectVersion(id, for: detail.item) },
                        loadVersions: check == nil ? viewModel.playbackVersionsLoader(for: detail.item) : nil,
                        sources: usesExternalDetail ? [] : serverChoices,
                        offlineSourceAccountIDs: viewModel.unreachableSourceAccountIDs,
                        selectedSourceAccountID: effectiveSource?.accountID,
                        onSelectSource: serverChoices.count > 1 ? { id in selectSource(id) } : nil,
                        fallbackTechnicalBadges: detail.children.representativeTechnicalBadges,
                        playButtonFocus: $playFocused,
                        onHeroActionFocused: {
                            restoreHero(using: proxy, stagesMovie: stagesMovie)
                        },
                        isDiscoveryItem: usesExternalDetail,
                        requestCTA: requestCTA,
                        isRequestingMovie: isMovieRequestInFlight,
                        requestActingName: requestActingName,
                        onRequest: (
                            usesExternalDetail
                                && detail.item.kind == .movie
                                && onRequest != nil
                                && requestCTA == .request
                        ) ? { requestTapped(detail.item) } : nil,
                        onCheckLibrary: isDiscoveryItem && detail.item.kind == .movie
                            && detail.item.availability?.reportsLibraryCopy == true ? { checkingLibrary = true } : nil,
                        seasonRequestAvailability:
                            usesExternalDetail && detail.item.kind == .series
                                ? seasonRequestAvailability
                                : nil,
                        seasonRequestAvailabilityResolved:
                            seasonRequestAvailabilityResolved,
                        seasonRequestAvailabilityFailed:
                            seasonRequestAvailabilityFailed,
                        isRequestingSeasons: isSeasonRequestInFlight,
                        onRequestSeasons:
                            usesExternalDetail && onRequestSeasons != nil
                                ? { seasons in
                                    requestTapped(
                                        detail.item,
                                        seasons: seasons
                                    )
                                }
                                : nil,
                        onRetrySeasonRequestAvailability: usesExternalDetail
                            ? { seasonRequestRetryToken &+= 1 }
                            : nil
                    )
                    .environment(\.plozzArtworkSourceReady, viewModel.artworkSourceIsReady)
                    .id(Self.topAnchorID)
                    if !detail.children.isEmpty {
                        MediaRowView(
                            title: Text(childrenTitle(for: detail.item)),
                            items: detail.children,
                            style: .landscape,
                            spoilerSettings: spoilerSettings,
                            leadingInset: PlozzTheme.Metrics.heroLeadingPadding,
                            onSelect: onSelectChild
                        )
                        .environment(\.plozzCardCaptionView, .episodes)
                        .environment(\.plozzArtworkArea, .episodes)
                    }
                    DetailExtrasView(
                        item: detail.item,
                        selectedSource: effectiveSource
                            ?? (usesExternalDetail ? nil : viewModel.currentSourceForDisplay),
                        selectedVersion: usesExternalDetail
                            ? nil
                            : effectiveVersions.first { $0.id == effectiveVersionID }
                                ?? MediaVersion.synthesized(from: detail.item),
                        leadingInset: PlozzTheme.Metrics.heroLeadingPadding,
                        movieReceded: stagesMovie ? $movieReceded : nil,
                        // The compositor can start a queued Down as soon as the
                        // destination mounts, without a round trip through Play.
                        movieHeroReady: (movieHeroReady || legacyTV)
                            && isPageVisible && !hasChildOnTop && scenePhase == .active,
                        movieTransitionInFlight: movieTransitionID != nil,
                        onMovieLoadingUp: {
                            guard !hasChildOnTop else { return }
                            restoreHero(using: proxy, stagesMovie: stagesMovie)
                            playFocused = true
                        },
                        onMovieRowEntered: {
                            guard !hasChildOnTop, !movieReceded else { return }
                            #if os(tvOS)
                            guard !DetailTransitionNavigation.isRestoringSourcePage else { return }
                            #endif
                            let reveal = UUID()
                            movieTransitionID = reveal
                            withAnimation(reduceMotion ? nil : SeriesHeroRevealTransition.ambient,
                                          completionCriteria: .logicallyComplete) {
                                movieReceded = true
                                proxy.scrollTo(Self.topAnchorID, anchor: .top)
                            } completion: {
                                if movieTransitionID == reveal { movieTransitionID = nil }
                            }
                        },
                        relatedEntries: viewModel.relatedTitlesLoader?.entries ?? [],
                        relatedHasResolved: viewModel.relatedTitlesLoader?.hasResolved ?? true,
                        onSelectRelated: onSelectChild,
                        onSelectTag: onSelectTag,
                        extrasState: viewModel.extrasState,
                        onSelectExtra: { onPlay($0.playbackItem) },
                        onRetryExtras: {
                            Task { await viewModel.retryExtras() }
                        },
                        externalAvailability: detail.externalAvailability,
                        spoilerSettings: spoilerSettings
                    )
                }
                .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
                .modifier(DetailForegroundWidth())
            }
            .mdbListDetailRatings(for: detail.item, spoilers: spoilerSettings)
            .scrollDisabled(stagesMovie && !movieReceded)
            .defaultFocus($playFocused, true, priority: .userInitiated)
            .task {
                // On episode pages tvOS can favor the topmost breadcrumb even with
                // userInitiated default focus, so target Play explicitly.
                if detail.item.kind == .episode, canPlay {
                    playFocused = true
                }
            }
            .onChange(of: playFocused) { _, focused in
                if focused { restoreHero(using: proxy, stagesMovie: stagesMovie) }
            }
            .scrollClipDisabled()
            .modifier(DetailTopSafeAreaBreakout())
        }
    }

    private func restoreHero(using proxy: ScrollViewProxy, stagesMovie: Bool) {
        #if os(tvOS)
        guard !DetailTransitionNavigation.isRestoringSourcePage, !hasChildOnTop else { return }
        #endif
        if stagesMovie {
            movieHeroReady = true
            guard movieReceded else { return }
            #if os(tvOS)
            if let item = viewModel.state.value?.item,
               DetailTransitionNavigation.isTransferringMovieFocus(for: item) { return }
            #endif
        }
        let animation = stagesMovie ? SeriesHeroRevealTransition.movieReturn : Animation.easeInOut(duration: 0.4)
        let returning = stagesMovie ? UUID() : nil
        movieTransitionID = returning
        withAnimation(reduceMotion ? nil : animation) {
            movieReceded = false
            proxy.scrollTo(Self.topAnchorID, anchor: .top)
        } completion: {
            if movieTransitionID == returning { movieTransitionID = nil }
        }
    }

    private func isPlayable(_ item: MediaItem) -> Bool {
        guard !item.isUpcomingUnaired else { return false }
        switch item.kind {
        case .movie, .episode, .video: return true
        default: return false
        }
    }

    private func isEmptyContainer(_ detail: ItemDetailViewModel.Detail) -> Bool {
        switch detail.item.kind {
        case .folder, .collection:
            return detail.childrenLoaded && detail.children.isEmpty
        default:
            return false
        }
    }

    private func isLoadingContainer(_ detail: ItemDetailViewModel.Detail) -> Bool {
        switch detail.item.kind {
        case .folder, .collection:
            return !detail.childrenLoaded && detail.children.isEmpty
        default:
            return false
        }
    }

    private func emptyFolderState(_ item: MediaItem) -> some View {
        VStack(spacing: 24) {
            Image(systemName: "folder")
                .font(.system(size: 64))
                .plozzForeground(.secondary)
            Text(item.title)
                .font(.title2.weight(.semibold))
            Text(item.kind == .collection
                 ? LocalizedStringResource("This collection is empty.")
                 : LocalizedStringResource("No playable media in this folder."))
                .font(.title3)
                .plozzForeground(.secondary)
                .multilineTextAlignment(.center)
            Button {
                dismiss()
            } label: {
                Label("Go Back", systemImage: "chevron.backward")
                    .frame(minWidth: 260)
            }
            .buttonStyle(.borderedProminent)
            .focused($emptyBackFocused)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(PlozzTheme.Metrics.screenVerticalPadding)
        .defaultFocus($emptyBackFocused, true)
    }

    private func loadingFolderState(_ item: MediaItem) -> some View {
        VStack(spacing: 24) {
            ProgressView()
                .scaleEffect(1.5)
            Text(item.title)
                .font(.title2.weight(.semibold))
            Text("Loading…")
                .font(.title3)
                .plozzForeground(.secondary)
            Button {
                dismiss()
            } label: {
                Label("Go Back", systemImage: "chevron.backward")
                    .frame(minWidth: 260)
            }
            .buttonStyle(.borderedProminent)
            .focused($emptyBackFocused)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(PlozzTheme.Metrics.screenVerticalPadding)
        .defaultFocus($emptyBackFocused, true)
    }

    private func childrenTitle(for item: MediaItem) -> LocalizedStringResource {
        "Contents"
    }

    private func playbackSelection(for item: MediaItem) -> DetailPlaybackSelection.Resolution {
        DetailPlaybackSelection.resolve(
            for: item,
            sources: viewModel.sources,
            sourceOverride: sourceOverride,
            versionOverride: versionOverride,
            libraryOrigin: viewModel.originSourceAccountID,
            isLibraryOriginPinned: viewModel.isLibraryOriginPinned,
            preferences: versionPreferences,
            capabilities: capabilities
        )
    }

    private func currentPlayItem(for item: MediaItem) -> MediaItem {
        if let linkedPlaybackItem {
            return DetailPlaybackSelection.applyingResumeItem(viewModel.state.value?.item ?? item, to: linkedPlaybackItem)
        }
        return playbackSelection(for: item).playItem
    }

    private func selectSource(_ accountID: String) {
        playbackPreparation.invalidate()
        sourceOverride = accountID
        linkedPlaybackItem = nil
        versionOverride = nil
        switchPreparationSource(accountID)
    }

    private func switchPreparationSource(_ accountID: String) {
        playbackPreparation.invalidate()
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
        linkedPlaybackItem = nil
        versionOverride = id
        guard versionPreferences.shouldRememberVersion(for: item) else { return }
        let key = versionPreferenceKey(for: item)
        guard let version = playbackSelection(for: item).versions.first(where: { $0.id == id }) else {
            versionPreferences.setPreferredVersionID(id, forTitle: key)
            versionPreferences.setPreferredVersionDescriptor(nil, forTitle: key)
            return
        }
        versionPreferences.rememberVersion(version, forTitle: key)
    }

    private func versionPreferenceKey(for item: MediaItem) -> String {
        DetailPlaybackSelection.versionPreferenceKey(for: item)
    }

    private func inventoryRetry(for item: MediaItem, check: ItemDetailViewModel.MovieStreamCheck?) -> (() -> Void)? {
        if check == .failed { return { movieCheckAttempt += 1 } }
        guard check != .unavailable, viewModel.hasNoPlaybackStreams(for: item) else { return nil }
        return { Task { await viewModel.retryPlaybackInventory(for: item) } }
    }

    private func streamCheck(for item: MediaItem) -> ItemDetailViewModel.MovieStreamCheck? {
        guard linkedPlaybackItem == nil, !OfflineMode.shared.isEnabled, !item.isUpcomingUnaired,
              item.hasPlayableLibraryTarget(additionalSources: viewModel.sources),
              let check = viewModel.movieStreamCheck(for: item) else { return nil }
        let target = currentPlayItem(for: item)
        guard target.id == item.id, target.sourceAccountID == item.sourceAccountID,
              !target.opensExternalSource else { return nil }
        return check
    }

    private var movieCheckID: String? {
        guard isTrailerOwner, !isPreparationSourceSwitching, preparationAllowed, scenePhase == .active,
              let item = viewModel.state.value?.item, let check = streamCheck(for: item),
              let loader = viewModel.playbackVersionsLoader(for: item) else { return nil }
        if check == .unavailable { return "\(loader.id):release:\(item.providerID(.tmdb) ?? "")" }
        guard case let .streamPointer(revision) = item.filePresentationEvidence else { return nil }
        return "\(loader.id):\(revision ?? ""):\(movieCheckAttempt)"
    }

    private var preparationItem: MediaItem? {
        guard !isDiscoveryItem, let item = viewModel.state.value?.item,
              streamCheck(for: item) == nil,
              [.movie, .episode].contains(item.kind),
              !item.isUpcomingUnaired, !viewModel.hasNoPlaybackStreams(for: item) else { return nil }
        return currentPlayItem(for: item)
    }
}

private struct DetailForegroundWidth: ViewModifier {
    func body(content: Content) -> some View {
        #if os(tvOS)
        // During a cold push the vertical ScrollView can retain an oversized content area
        // even inside a narrower frame. Constrain its child directly.
        content.frame(width: UIScreen.main.bounds.width - 160, alignment: .leading)
        #else
        content.frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }
}
#endif
