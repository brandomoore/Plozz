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

/// Item detail screen: backdrop hero, metadata, Play/Resume, and children.
public struct ItemDetailView: View {
    @State private var viewModel: ItemDetailViewModel
    private let spoilerSettings: SpoilerSettings
    private let onPlay: (MediaItem) -> Void
    private let onSelectChild: (MediaItem) -> Void
    /// Routes a context-menu navigation action ("Episode Info", "Go to Season")
    /// to this page's own navigation stack.
    ///
    /// Passed in rather than read from `Environment`: a `navigationDestination`
    /// destination does not inherit environment installed on the stack that owns
    /// it, so an environment-based router is silently nil on every pushed page —
    /// which dropped these actions from every menu inside a detail page while
    /// they kept working on the stack's root content.
    private let onNavigate: ((MediaItem) -> Void)?
    /// Opens a cast member, told which account the *loaded* detail came from.
    ///
    /// The account has to be bound here rather than by the host, because only the
    /// loaded detail knows its real source: the item a host pushes with is a seed
    /// (and for a cross-server merged title may name no account at all), whereas
    /// the cast on screen belongs to whichever server actually answered.
    private let onSelectPerson: ((MediaPerson, String?) -> Void)?
    private let onSelectTag: ((String, MediaItem) -> Void)?
    /// Detail-page depth for this navigation stack. Passed in for the same reason
    /// as `onNavigate`: a `navigationDestination` destination does not inherit
    /// environment installed on the stack that owns it.
    private let stackDepth: DetailStackDepth?
    @State private var pageIdentity = UUID()
    @State private var isPageVisible = false
    @State private var playbackPreparation = DetailPlaybackPreparationCoordinator()
    @State private var movieCheckAttempt = 0
    @Environment(\.detailPlaybackPreparationAllowed) private var preparationAllowed
    @State private var preparationSourceSwitch = UUID()
    @State private var isPreparationSourceSwitching = false
    /// Fast/local trailer resolver. A nil result leaves the static detail hero;
    /// online YouTube autoplay remains deliberately out of the first version.
    private let heroTrailerResolver: HeroTrailerResolving
    /// Evaluated on exit, when the router knows which surface is receiving the
    /// player. Merely belonging to Home's navigation stack is not a handoff.
    private let preservesHeroTrailerOnDisappear: @MainActor (String) -> Bool
    /// Whether the opened item is a not-in-library **discovery** (Seerr) title.
    /// When `true` the page renders a request-focused hero (no children rail,
    /// server/version pickers, watchlist/watched actions) instead of the library
    /// detail layout, and a season/series discovery title is NOT routed into
    /// `SeriesDetailView` (which expects real library seasons/episodes).
    private var isDiscoveryItem: Bool { viewModel.isDiscoveryItem }
    /// Whether Seerr is currently connected — gates the discovery Request pill.
    private let seerConnected: Bool
    /// One-tap Seerr request for a not-in-library discovery title. Returns a
    /// provider-agnostic ``MediaRequestActionResult`` — a status on success (the
    /// pill flips to Requested/Downloading), or a user-facing failure the page
    /// surfaces as an alert. Only used on the discovery page.
    private let onRequest: ((MediaItem) async -> MediaRequestActionResult)?
    /// Season-level Seerr coverage for a normal playable library series.
    private let requestAvailabilityRefresh: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
    /// Requests explicit season numbers for a playable library series.
    private let onRequestSeasons: ((MediaItem, [Int]) async -> MediaRequestActionResult)?
    /// Display name of the Seerr user the active profile requests as, when mapped.
    /// Drives the "Request as <name>" pill so a shared-TV request's identity is
    /// visible **before** the press. `nil` = requests run as admin.
    private let requestActingName: String?
    /// Whether requesting as **admin** (unmapped) should show a confirm step
    /// first — used in a multi-profile household so a member on an unmapped
    /// profile doesn't silently one-tap-request (and possibly auto-approve) as the
    /// unrestricted admin.
    private let confirmAdminRequest: Bool
    /// When this detail is a series opened via "Go to Season", the season to
    /// pre-select on the series page. Ignored for non-series items.
    private let initialSeasonID: String?
    /// When a series is opened by tapping one of its episodes (rather than the
    /// series itself), the tapped episode. The series page then opens with this
    /// episode fronted in the hero (Play targets it), its season selected, the
    /// episode row pre-scrolled to it, and focus on the hero Play button.
    private let initialEpisode: MediaItem?
    /// Lands initial focus on the hero Play button (top) rather than letting tvOS
    /// pick a bottom-anchored control in the full-screen hero — which would make
    /// it auto-scroll the page down on arrival. Mirrors `SeriesDetailView`.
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

    /// This device's capabilities, used only as a conservative ordering hint for
    /// the smart default version/server. Actual delivery is resolved at play time.
    private let capabilities: MediaCapabilities
    /// Persists the user's per-title preferred version (creative addition), so a
    /// title reopens on the version they last chose rather than the default.
    private let versionPreferences: VersionPreferenceStoring
    /// The user's explicit version override for this visit. `nil` means "use the
    /// remembered preference, else the smart recommended default".
    @State private var versionOverride: String?
    @State private var linkedPlaybackItem: MediaItem?
    /// The user's explicit server override for this visit (an `Account.id`). `nil`
    /// means "use the cross-server best-source default". Cleared sources reset it.
    @State private var sourceOverride: String?
    /// Optimistic availability override applied the instant the user taps Request
    /// on a discovery title, so the pill flips to Requested/Downloading without
    /// waiting for the next fetch; reconciled with the server's returned status
    /// (or cleared on failure so Request returns for a retry). Mirrors the Home
    /// hero's `requestOverrides` pattern.
    @State private var requestOverride: MediaAvailabilityStatus?
    /// A pending request failure to surface as an alert (title + optional message),
    /// set from the ``MediaRequestActionResult`` when a request is rejected.
    @State private var requestFailure: RequestFailureAlert?
    /// Drives the "Request as Admin?" confirmation dialog for the unmapped case.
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
    /// One-time acknowledgement of the "requests as unrestricted admin" explainer.
    /// Device-wide (shared with any other request surface via this key): once the
    /// user has confirmed an admin request once, we don't nag on every subsequent
    /// request — intentionally requesting as admin is a legitimate choice. Mapping
    /// a profile to a Seerr user avoids the admin path (and this prompt) entirely.
    @AppStorage("seerr.adminRequestAcknowledged") private var adminRequestAcknowledged = false
    @Environment(HeroTrailerController.self) private var heroTrailerController
    @Environment(HeroBackgroundSettingsModel.self) private var heroBackground

    /// A user-facing request failure, wrapped for `.alert(item:)`.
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
            // A season never has its own page: ItemDetailViewModel transparently
            // redirects a season load to its parent series, so by the time we
            // render here a season has become a `.series`. `container` only ever
            // serves movies, episodes, folders and collections.
            if isShed {
                // Buried under two or more pages: build nothing. Keeps this page's
                // artwork out of memory and its subtree out of every diff pass,
                // while the surrounding modifiers (`.task`, the DetailStackDepth
                // bookkeeping in `.onAppear`/`.onDisappear`) stay attached and
                // unaffected — so the page re-inflates in place when uncovered.
                Color.clear
            } else if isDiscoveryItem {
                // Rich provider-independent detail: same hero/information/cast/
                // related composition as an owned title, with Play/library
                // mutations gated off and Request/Trailer left available.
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
                        // Switch to the chosen server's copy of this show IN PLACE
                        // (reload its seasons/episodes) rather than pushing a new
                        // page — so the cross-server picker doesn't grow the back
                        // stack. SeriesDetailView preserves the fronted episode by
                        // its season+episode NUMBER across the switch (per-server
                        // ids differ). Movies already switch in place via state
                        // override; this brings series to parity.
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
                // A folder/collection whose children haven't arrived yet has NO
                // focusable element in `container` (no Play button, no rail, no
                // picker) — on tvOS that makes Menu quit the app. Show a focusable
                // loading placeholder for the whole fetch so Back always works.
                loadingFolderState(detail.item)
            } else {
                container(detail)
            }
        }
        .environment(\.plozzArtworkArea, .details)
        .artworkGradientBackground(
            scope: ObjectIdentifier(viewModel), isVisible: isPageVisible && !hasChildOnTop
        )
        // Detail is a full-screen sub-page: hide the top tab bar.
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
        // A seeded page only paints the hero, so it is not finished: loadIfNeeded
        // still fetches its detail and children (seasons/episodes).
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
        .task(id: seasonRequestRefreshKey) {
            await refreshVisibleSeasonRequests()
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
            // Detail owns end-of-item while it is frontmost. This replaces Home's
            // page-advance callback so the hidden carousel cannot start a
            // different title behind this detail page.
            let ownerID = trailerHandlerOwnerID
            heroTrailerController.setEndHandler(ownerID: ownerID) {
                heroTrailerController.stop(ifShowing: item.id, ownedBy: ownerID)
            }
            // Home→detail continuity: if the shared controller already has this
            // item, do nothing — the picture keeps rolling (and keeps its live
            // session mute) while metadata swaps.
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
        // A push does not disappear the page beneath it, so a page can only learn
        // it has been covered from the *child's* lifecycle — see DetailStackDepth.
        .onAppear { stackDepth?.pageAppeared(pageIdentity) }
        .onDisappear { stackDepth?.pageDismissed(pageIdentity) }
        // Bound from the loaded detail, which is the only thing that knows which
        // server answered for this title — and therefore whose person ids the
        // cast list holds.
        // Installed ONLY when this page was actually given somewhere to push a
        // person. Installing unconditionally overrode any ancestor-provided
        // navigator with a closure that called a nil handler — so a construction
        // site that forgot `onSelectPerson` produced a cast row that focused and
        // pressed normally and silently did nothing, with no ancestor able to
        // rescue it. Four of this page's six construction sites had done exactly
        // that.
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

    /// Layout for non-series detail: a hero plus, for seasons/folders/collections,
    /// a single rail of children. Movies and episodes show just the hero + Play.
    private static let topAnchorID = "item-hero-top"

    /// Handles a Request tap: confirm ONCE for the unmapped admin case in a
    /// household (see `confirmAdminRequest`) so a member on an unmapped profile is
    /// told their request goes as the unrestricted admin — but only until they've
    /// acknowledged it once (intentional admin use shouldn't nag every time).
    /// Mapped requests, and everything after the one-time acknowledgement, fire
    /// directly.
    private func requestTapped(_ item: MediaItem, seasons: [Int]? = nil) {
        let intent = PendingRequestIntent(item: item, seasons: seasons)
        if confirmAdminRequest && requestActingName == nil && !adminRequestAcknowledged {
            pendingAdminRequest = intent
            showingAdminConfirm = true
        } else {
            performRequest(intent)
        }
    }

    /// Sends a one-tap Seerr request for a discovery title, optimistically flipping
    /// the pill to Requested/Downloading immediately, then reconciling with the
    /// returned result: a success keeps the new status; a failure clears the
    /// optimistic override (so Request returns for a retry) and surfaces an alert.
    private func performRequest(_ intent: PendingRequestIntent) {
        if let seasons = intent.seasons {
            performSeasonRequest(intent.item, seasons: seasons)
            return
        }
        guard let onRequest else { return }
        requestOverride = .pending
        Task {
            let result = await onRequest(intent.item)
            if let status = result.status {
                requestOverride = status
                if status == .pending { await viewModel.refreshDiscoveryStatusNow() }
            } else {
                requestOverride = nil
                if let message = result.confirmation {
                    requestFailure = RequestFailureAlert(title: Text(verbatim: "Seerr"), message: .copy(message))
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
                requestFailure = RequestFailureAlert(title: Text(verbatim: "Seerr"), message: .copy(message))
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

    /// Whether the episode is this page's *subject* rather than a season/series
    /// page's fronted child.
    ///
    /// `detail.item.kind` alone is not enough: an `EpisodeContextRoute` seeds the
    /// tapped episode as `initialItem` for an instant first paint and only then
    /// loads the series over it, so during that window the page is showing an
    /// episode while genuinely being the *series* page. `initialEpisode` is set
    /// on exactly that route and nowhere else, so it separates the two.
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

    /// Whether another detail page is pushed on top of this one.
    private var hasChildOnTop: Bool {
        coveredBy > 0
    }

    /// How many detail pages are stacked on top of this one.
    private var coveredBy: Int {
        stackDepth?.pagesCovering(pageIdentity) ?? 0
    }

    /// Pages buried at least this deep stop building their content.
    ///
    /// A `NavigationStack` never disappears the page a push covers, so without
    /// this every page ever visited stays fully built — holding its artwork and
    /// re-participating in every SwiftUI invalidation pass. Measured on device:
    /// ~22MB and a growing main-thread stall per level, reaching a 1076ms hitch
    /// by the tenth push. Both symptoms are the same cause counted twice.
    ///
    /// Two, not one: the page directly under the top one is where a Back lands,
    /// so keeping it built makes the common Back instant. Anything deeper needs
    /// at least two presses to reach and can afford to rebuild — and its view
    /// model is usually still in `detailViewModels` (an LRU of 4), so rebuilding
    /// is a re-render rather than a re-fetch.
    private static let shedWhenCoveredBy = 2

    /// Whether this page should stand down and render nothing.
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
        // A not-in-library Plex Discover title (a Watchlist movie the user doesn't
        // own on any server) resolves to a global Discover stub with nothing to
        // play — so it must NOT offer a dead Play button. The body (overview/cast/
        // ratings) still renders; the Watchlist toggle keeps the row focusable.
        // Cross-server discovery restores Play the instant it folds in a real copy.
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
            // A schedule that has nothing to SAY must not silence the streaming
            // line. Having fetched a schedule is not the same as having an
            // upcoming episode: for a series that has ended, `heroLine` returns
            // nil, and returning that directly meant the hero went from
            // "Streaming on Starz" to blank the moment the schedule landed —
            // which reads as the page losing information a second after opening.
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
                        // "Go to Episode" can open this page from outside
                        // the show, so offer a way over to its parent.
                        offersParentNavigation: presentsEpisodeAsSubject,
                        presentsEpisodeStill: presentsEpisodeAsSubject,
                        browserReceded: stagesMovie ? $movieReceded : nil,
                        scheduleLine: discoveryStatusLine,
                        spoilerSettings: spoilerSettings,
                        playTitle: canPlay ? selectedPlayItem.playActionTitle : nil,
                        onPlay: canPlay ? {
                            // CRITICAL: re-resolve sources/versions from the
                            // view model at FIRE time, not from the body-eval
                            // capture. Without this, a tap that races a
                            // discovery/snapshot update can fire the old
                            // closure where the picker had already moved on
                            // to a richer version set — picker highlights
                            // 4K, play target still points at the originally-
                            // opened 720p item. Reading viewModel.sources
                            // here guarantees the play target derives from
                            // the SAME source of truth the UI most recently
                            // showed.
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
                        // Whenever focus lands on (or moves between) any hero action
                        // button, re-pin the page to the hero top.
                        onHeroActionFocused: {
                            restoreHero(using: proxy, stagesMovie: stagesMovie)
                        },
                        isDiscoveryItem: usesExternalDetail,
                        requestCTA: requestCTA,
                        requestActingName: requestActingName,
                        onRequest: (
                            usesExternalDetail
                                && detail.item.kind == .movie
                                && onRequest != nil
                                && requestCTA == .request
                        ) ? { requestTapped(detail.item) } : nil,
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
                // Cap the whole scroll column to the proposed (safe viewport)
                // width so an over-wide row can't inflate the column past the
                // viewport and pan the page sideways. The hero backdrop still
                // paints edge-to-edge using its explicit screen-width frame.
                .modifier(DetailForegroundWidth())
            }
            .mdbListDetailRatings(for: detail.item, spoilers: spoilerSettings)
            // tvOS otherwise scrolls the bottom-aligned Resume button into
            // its preferred focus area before the first directional press.
            .scrollDisabled(stagesMovie && !movieReceded)
            // `.userInitiated` rather than the default `.automatic`: automatic is
            // only a hint, and tvOS otherwise takes the topmost focusable element
            // — which on an episode page is the show breadcrumb above the title,
            // so the page opened focused on "leave" instead of "play".
            .defaultFocus($playFocused, true, priority: .userInitiated)
            .task {
                // An episode page puts a focusable breadcrumb above the title,
                // and tvOS takes that topmost element on entry no matter what
                // `defaultFocus` declares (tried at both `.automatic` and
                // `.userInitiated`). Naming the target outright is what actually
                // holds. Scoped to episodes so no other detail page changes.
                if detail.item.kind == .episode, canPlay {
                    playFocused = true
                }
            }
            // Snap back to the hero top whenever Play regains focus (e.g. moving
            // "up" from a children rail), animated so the page glides up smoothly.
            // Without this the movie hero stays scrolled down after tvOS frames
            // the bottom-anchored Play button on first focus.
            .onChange(of: playFocused) { _, focused in
                if focused { restoreHero(using: proxy, stagesMovie: stagesMovie) }
            }
            // Never clip a focused card's lift, shadow or border.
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
        // An unaired episode has no file on any server yet.
        guard !item.isUpcomingUnaired else { return false }
        switch item.kind {
        case .movie, .episode, .video: return true
        default: return false
        }
    }

    /// A folder/collection that finished loading with no playable contents. Only
    /// these get the empty state — a series/season with no episodes keeps its
    /// normal hero (its emptiness is a metadata gap, not a browse dead-end).
    private func isEmptyContainer(_ detail: ItemDetailViewModel.Detail) -> Bool {
        switch detail.item.kind {
        case .folder, .collection:
            return detail.childrenLoaded && detail.children.isEmpty
        default:
            return false
        }
    }

    /// A folder/collection whose children are still being fetched (empty list,
    /// not yet loaded). `container` renders nothing focusable for such an item —
    /// no Play button, no children rail, no version/source picker — so on tvOS the
    /// Menu button would exit the app instead of popping the page. We surface a
    /// focusable loading placeholder (with a working Back) for the whole fetch,
    /// which for a slow SMB share can be tens of seconds.
    private func isLoadingContainer(_ detail: ItemDetailViewModel.Detail) -> Bool {
        switch detail.item.kind {
        case .folder, .collection:
            return !detail.childrenLoaded && detail.children.isEmpty
        default:
            return false
        }
    }

    /// Shown when the user drills into a folder that holds no sub-folders and no
    /// playable video (e.g. a folder of `.zip`s). Without this the page would be a
    /// blank hero with NOTHING focusable — and on tvOS a screen with no focusable
    /// element makes the Menu button exit the app instead of popping the page,
    /// trapping the user. The focusable "Go Back" button both explains the empty
    /// folder and restores a working Back.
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

    /// Shown while a folder's contents are still being listed (a slow SMB share
    /// can take tens of seconds). Mirrors `emptyFolderState` but with a spinner
    /// and no "empty" copy — its whole job is to keep a focusable element (the
    /// Back button) on screen so tvOS never treats the page as focusless and lets
    /// Menu quit the app mid-load.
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

    /// Records the user's server choice for this visit and clears the version
    /// override so the newly-selected server re-defaults to its own best version.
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

    /// Records the user's version choice for this visit and remembers it for next
    /// time, keyed per title (per series for an episode).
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
        // Remember the exact file AND its shape: the id is what a movie returns
        // to, the shape is what an episode can carry forward.
        versionPreferences.rememberVersion(version, forTitle: key)
    }

    /// Stable key for the per-title version preference. Episodes share their
    /// series' key so a whole show remembers one preferred version.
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
        // Constrain the ScrollView's actual content, not an outer wrapper. A
        // vertical ScrollView may keep a transient 2,408-point coordinate space
        // during a cold NavigationStack push even inside a 1,760-point frame; its
        // exact-width child remains centered at x=80 and cannot lay out off-screen.
        content.frame(width: UIScreen.main.bounds.width - 160, alignment: .leading)
        #else
        content.frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }
}
#endif
