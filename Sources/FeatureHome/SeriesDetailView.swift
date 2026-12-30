#if canImport(SwiftUI)
import SwiftUI
import TrackerSettingsUI
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import MetadataKit

struct SeriesDetailView: View {
    let series: MediaItem
    let preparationIsActive: Bool
    @State private var playbackPreparation = DetailPlaybackPreparationCoordinator()
    let seasons: [MediaItem]
    /// Some providers attach episodes directly to the series without season containers.
    let looseEpisodes: [MediaItem]
    /// Stamp once rather than remapping a large list on every focus change.
    private let stampedLooseEpisodes: [MediaItem]
    let viewModel: ItemDetailViewModel
    let spoilerSettings: SpoilerSettings
    let onPlay: (MediaItem) -> Void
    let requestAvailability: MediaRequestAvailability?
    let requestAvailabilityFailed: Bool
    let onRefreshRequests: (() -> Void)?
    let isRequestingSeasons: Bool
    let onRequestSeasons: (([Int]) -> Void)?
    let onSelectServer: ((MediaSourceRef) -> Void)?
    let onSelectRelated: (MediaItem) -> Void
    let onSelectTag: ((String, MediaItem) -> Void)?
    let initialSeasonID: String?
    let initialEpisode: MediaItem?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    #if os(tvOS)
    @Environment(\.detailEntranceSession) private var detailEntrance
    #endif

    @State private var selectedSeasonID: String?
    /// Entering the browser is not an explicit season choice. A refresh can still follow
    /// resume.
    @State private var hasExplicitSeasonSelection: Bool
    @State private var heroItem: MediaItem
    @State private var hasEditedSeasonWatchState = false
    @FocusState private var focusedSeasonID: String?
    @FocusState private var requestSeasonsFocused: Bool
    /// Only the active chip accepts entry. Enable its neighbors once focus is inside the bar.
    @State private var seasonBarEngaged = false
    @State private var browserEntry = SeriesBrowserEntry.hero
    @State private var browserPresentationSettled = false
    @State private var browserRevealInFlight = false
    @State private var browserPresentationGeneration = 0
    @State private var hasPresentedEpisodeBrowser = false
    @State private var browserHoldsFocus = false
    /// A transient nil during horizontal movement isn't proof that focus left the rail.
    @State private var episodeRailResetToken = 0
    @State private var hasOpenedOnce = false
    @State private var hasUserDirectedFocus = false
    /// During a pop, tvOS can focus the hero before the rail reclaims its episode.
    @State private var isReclaimingFocus = false
    @State private var reclaimTimeout: Task<Void, Never>?
    @State private var suppressesDuplicateHeroFocus = false

    @FocusState private var playFocused: Bool
    @State private var versionOverride: String?

    @State private var seasonBarViewportWidth: CGFloat = 0

    /// Only measure the pending chip. Observing every frame during a scroll feeds back into
    /// layout.
    @State private var seasonChipFrames: [String: CGRect] = [:]

    @State private var pendingSeasonReveal = false

    /// Match season and episode numbers after switching servers; IDs are local to each server.
    @State private var pendingSwitchTargetSE: SeasonEpisodeRef?

    @State private var railTargetID: String?
    // A focus handoff can arrive before observation rearms. Move the whole column in one
    // transaction.
    @State private var isReceded = false {
        didSet {
            if oldValue != isReceded { SeriesFocusTrace.record(isReceded ? "recede" : "restore") }
        }
    }
    private let capabilities: MediaCapabilities
    private let versionPreferences: VersionPreferenceStoring
    @State private var placeholderCache = SeriesPlaceholderCache()
    private let hasChildOnTop: Bool

    init(
        series: MediaItem,
        hasChildOnTop: Bool = false,
        preparationIsActive: Bool = true,
        seasons: [MediaItem],
        looseEpisodes: [MediaItem],
        viewModel: ItemDetailViewModel,
        spoilerSettings: SpoilerSettings,
        onPlay: @escaping (MediaItem) -> Void,
        requestAvailability: MediaRequestAvailability? = nil,
        requestAvailabilityFailed: Bool = false,
        onRefreshRequests: (() -> Void)? = nil,
        isRequestingSeasons: Bool = false,
        onRequestSeasons: (([Int]) -> Void)? = nil,
        onSelectServer: ((MediaSourceRef) -> Void)? = nil,
        onSelectRelated: @escaping (MediaItem) -> Void = { _ in },
        onSelectTag: ((String, MediaItem) -> Void)? = nil,
        initialSeasonID: String? = nil,
        initialEpisode: MediaItem? = nil,
        capabilities: MediaCapabilities = .detected(),
        versionPreferences: VersionPreferenceStoring = VersionPreferenceStore()
    ) {
        self.series = series
        self.preparationIsActive = preparationIsActive
        self.hasChildOnTop = hasChildOnTop
        self.seasons = seasons
        self.looseEpisodes = looseEpisodes
        self.stampedLooseEpisodes = SeriesEpisodeContext(series: series).stamping(looseEpisodes)
        self.viewModel = viewModel
        self.spoilerSettings = spoilerSettings
        self.onPlay = onPlay
        self.requestAvailability = requestAvailability
        self.requestAvailabilityFailed = requestAvailabilityFailed
        self.onRefreshRequests = onRefreshRequests
        self.isRequestingSeasons = isRequestingSeasons
        self.onRequestSeasons = onRequestSeasons
        self.onSelectServer = onSelectServer
        self.onSelectRelated = onSelectRelated
        self.onSelectTag = onSelectTag
        self.initialSeasonID = initialSeasonID
        var initialEpisode = initialEpisode
        let isLocalEpisode = initialEpisode?.sourceAccountID == series.sourceAccountID
            && initialEpisode?.seriesID == series.id
        if !isLocalEpisode { initialEpisode?.seasonID = nil }
        self.initialEpisode = initialEpisode
        self.capabilities = capabilities
        self.versionPreferences = versionPreferences
        let seasonID = initialEpisode?.seasonID ?? initialSeasonID
        let initialSeason = seasonID.flatMap { id in seasons.first { $0.id == id } }
        _selectedSeasonID = State(initialValue: initialSeason?.id)
        _hasExplicitSeasonSelection = State(
            initialValue: initialSeasonID != nil || initialEpisode != nil
        )
        _heroItem = State(initialValue:
            SeriesEpisodeEntry.openingSeed(
                for: series, initialEpisode: initialEpisode,
                initialSeasonID: initialSeasonID, resumeEpisode: viewModel.serverResumeEpisode
            )
                ?? initialSeason ?? series
        )
        _railTargetID = State(initialValue: isLocalEpisode ? initialEpisode?.id : nil)
    }

    private static let topAnchorID = "series-hero-top"
    private static let browserFocusAnchorID = "series-episode-browser-focus"
    private static let extrasAnchorID = "series-extras-top"
    private static let loadingSeasonID = "series-seasons-loading"

    private static let seasonBarSpace = "seasonBarViewport"


    var body: some View {
        let _ = plozzTraceBodyChanges { Self._printChanges() }
        let _ = plozzPrintChanges { Self._printChanges() }
        let _ = PlozzBodyRate.tick("SeriesDetail")
        scrollContent
            .detailPlaybackPreparation(
                for: preparationItem,
                isActive: preparationIsActive && !hasChildOnTop,
                coordinator: playbackPreparation
            )
            .scrollClipDisabled()
            .modifier(DetailTopSafeAreaBreakout())
            // A seeded page can appear before the seasons arrive.
            .task(id: initialSeasonPreparationKey) { await prepareInitialSeason() }
            .onChange(of: series.id) { _, _ in
                browserEntry = .hero
                seasonBarEngaged = false
                if heroItem.kind == .series { heroItem = series }
            }
            .onChange(of: activeSeasonID) { _, id in
                guard browserEntry == .loadingSeasons, let id else { return }
                focusedSeasonID = id
            }
            .task(id: stillPrefetchKey) { await prefetchSeasonStills() }
            .task(id: seasonSetKey) { await prewarmAllSeasons() }
            #if os(tvOS)
            .background {
                if let detailEntrance {
                    SeriesEntranceEarlyRelease(
                        session: detailEntrance,
                        contentReady: !currentEpisodes.isEmpty
                    )
                }
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
                guard let mutation = MediaItemMutation.from(note) else { return }
                let seasonWasEdited = mutation.cascadesToSeasonEpisodes
                    && seasons.contains { mutation.targets($0) }
                if seasonWasEdited { hasEditedSeasonWatchState = true }
                if mutation.targets(heroItem) {
                    heroItem = mutation.applied(to: heroItem)
                } else if heroItem.kind == .episode,
                          mutation.targets(series),
                          let played = mutation.played {
                    heroItem.isPlayed = played
                }
                guard seasonWasEdited || (heroItem.kind == .episode && heroItem.isPlayed) else {
                    return
                }
                // A watch edit on the rail must not move the card under the viewer.
                Task {
                    if seasonWasEdited, let seasonID = selectedSeasonID {
                        let source = viewModel.state.value?.item
                        await viewModel.loadEpisodes(for: seasonID)
                        guard !Task.isCancelled, selectedSeasonID == seasonID,
                              viewModel.state.value?.item.id == source?.id,
                              viewModel.state.value?.item.sourceAccountID == source?.sourceAccountID else {
                            return
                        }
                    }
                    await resolveRestingHero(
                        in: selectedSeasonID,
                        repointsRail: !seasonWasEdited && browserEntry == .hero
                    )
                }
            }
    }

    @ViewBuilder
    private var scrollContent: some View {
        // A returning rail owns focus restoration. Only claim Play on a fresh open.
        scroll
            .defaultFocus(
                $playFocused,
                SeriesDetailEntryPolicy.claimsHeroPlay(
                    hasOpenedOnce: hasOpenedOnce
                )
            )
            .onAppear { hasOpenedOnce = true }
            .onChange(of: hasChildOnTop) { _, covered in
                guard !covered else { return }
                isReclaimingFocus = true
                // A missing rail can't signal completion. Leaving the gate set
                // would disable Cast and Related.
                reclaimTimeout?.cancel()
                reclaimTimeout = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(900))
                    guard !Task.isCancelled else { return }
                    isReclaimingFocus = false
                }
            }
            .onDisappear {
                reclaimTimeout?.cancel()
                reclaimTimeout = nil
            }
    }

    private var ignoresSystemFocusMoves: Bool {
        #if os(tvOS)
        if DetailTransitionNavigation.isRestoringSourcePage { return true }
        #endif
        return hasChildOnTop || isReclaimingFocus
    }

    private var scroll: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    DetailHeroView(
                        item: HeroContentPolicy.detailSubject(focused: heroItem, root: series),
                        backdropItem: series,
                        titleFallbackOverride: series.title,
                        // Use the Play target for watch actions, not the
                        // entire series.
                        actionItem: playTarget,
                        browserReceded: $isReceded,
                        scheduleLine: upcomingHeroLine,
                        spoilerSettings: spoilerSettings,
                        playTitle: playTarget.map { viewModel.playButtonTitle(for: $0) },
                        onPlay: playTarget.map { target in {
                            let item = DetailPlaybackSelection.playItem(
                                for: target, sources: target.sources, activeAccountID: target.sourceAccountID,
                                versionID: effectivePlayVersionID,
                                explicit: versionOverride != nil || target.explicitSourceSelection,
                                explicitVersion: versionOverride != nil || target.explicitVersionSelection
                            )
                            playbackPreparation.handoff(item)
                            onPlay(item)
                        } },
                        onPlayDisc: playTarget == nil ? nil : { behavior in
                            guard let target = playTarget else {
                                PlozzLog.playback.error("The disc playback target is no longer available.")
                                return
                            }
                            let selected = DetailPlaybackSelection.playItem(
                                for: target, sources: target.sources, activeAccountID: target.sourceAccountID,
                                versionID: effectivePlayVersionID, explicit: true,
                                explicitVersion: versionOverride != nil || target.explicitVersionSelection
                            )
                            onPlay(selected.requestingDiscPlayback(behavior))
                        },
                        onPlayExternal: playTarget == nil ? nil : { player in
                            guard let target = playTarget else {
                                PlozzLog.playback.error("The playback target is no longer available.")
                                return
                            }
                            let selected = DetailPlaybackSelection.playItem(
                                for: target, sources: target.sources, activeAccountID: target.sourceAccountID,
                                versionID: effectivePlayVersionID, explicit: true,
                                explicitVersion: versionOverride != nil || target.explicitVersionSelection
                            )
                            onPlay(selected.requestingExternalPlayer(player))
                        },
                        showsPlayPlaceholder: DetailPlaybackSelection.showsPlayPlaceholder(
                            for: series,
                            hasPlayTarget: playTarget != nil,
                            childrenLoaded: viewModel.state.value?.childrenLoaded ?? false,
                            seasonLoadState: (selectedSeasonID ?? seasons.first?.id)
                                .map { viewModel.seasonLoadState(for: $0) }
                        ),
                        onRetryPlaybackInventory: playTarget.flatMap { target in
                            viewModel.hasNoPlaybackStreams(for: target) ? {
                                Task { await viewModel.retryPlaybackInventory(for: target) }
                            } : nil
                        },
                        isRetryingPlaybackInventory: playTarget.map {
                            viewModel.isRetryingPlaybackInventory(for: $0)
                        } ?? false,
                        allowsDeferredActivation: !hasChildOnTop && !browserHoldsFocus && !seasonBarEngaged,
                        deferredActionOwner: ObjectIdentifier(viewModel),
                        playProgress: playTarget?.resumeProgressFraction,
                        playRemainingText: playTarget?.resumeRemainingText,
                        playSeasonEpisodeText: playTarget.flatMap { HeroForegroundModelBuilder.seasonEpisodeButtonText(for: $0) },
                        onPlayTrailer: trailerButtonAction,
                        trailerItem: viewModel.trailers.first,
                        versions: playVersions,
                        selectedVersionID: effectivePlayVersionID,
                        onSelectVersion: { selectVersion($0) },
                        loadVersions: playTarget.flatMap { viewModel.playbackVersionsLoader(for: $0) },
                        sources: distinctServerChoices,
                        offlineSourceAccountIDs: viewModel.unreachableSourceAccountIDs,
                        selectedSourceAccountID: series.sourceAccountID,
                        onSelectSource: serverPickerAction,
                        fallbackTechnicalBadges: playTargetTechnicalBadges,
                        playButtonFocus: $playFocused,
                        onHeroActionFocused: {
                            guard !ignoresSystemFocusMoves else { return }
                            handleHeroFocus(using: proxy)
                        },
                        // A menu also blurs the hero, so blur alone cannot
                        // establish browser entry.
                        onHeroActionBlurred: {
                            guard !ignoresSystemFocusMoves,
                                  browserHoldsFocus else { return }
                            revealBrowser(using: proxy)
                        }
                    )
                    .equatable()
                    .environment(\.plozzArtworkSourceReady, viewModel.artworkSourceIsReady)
                    .id(Self.topAnchorID)
                    .task(id: viewModel.episodeBadgeEnrichmentKey(for: playTarget)) {
                        guard let target = playTarget else { return }
                        _ = await viewModel.enrichEpisodeBadgesIfNeeded(target)
                    }

                    VStack(alignment: .leading, spacing: 0) {
                    SeriesEpisodeBrowser(
                        series: series,
                        isReceded: $isReceded,
                        showsSeasons: showsSeasonEntry || requestAvailability?.hasSeasonRequestContent == true,
                        focusAnchorID: Self.browserFocusAnchorID,
                        seasonContent: {
                            // Mask rather than remove the chips so Down
                            // can find the active season.
                            SeriesRecedeReveal(
                                isReceded: $isReceded,
                                forceVisible: seasonBarEngaged
                            ) {
                                seasonTabBar { revealBrowser(using: proxy) }
                            }
                        },
                        episodeContent: {
                            let overviewRequest = viewModel.seasonOverviewRequest(for: selectedSeasonID)
                            episodeRail { revealBrowser(using: proxy) }
                                .task(id: overviewRequest) {
                                    await viewModel.fillSeasonOverviews(overviewRequest)
                                }
                        }
                    )
                    .detailEntranceStage(.episodes)
                    #if os(tvOS)
                    .background(SeriesBrowserRevealScrollGuard(isActive: browserRevealInFlight))
                    #endif

                    if showsLowerDetailContent {
                    DetailExtrasView(
                        item: series,
                        selectedSource: distinctServerChoices.first { $0.accountID == series.sourceAccountID }
                            ?? viewModel.currentSourceForDisplay,
                        // No explicit choice means the server default, not
                        // the largest file.
                        selectedVersion: playVersions.first { $0.id == effectivePlayVersionID }
                            ?? playVersions.first(where: \.isDefault)
                            ?? playTarget.map { MediaVersion.synthesized(from: $0) },
                        leadingInset: PlozzTheme.Metrics.heroLeadingPadding,
                        seriesReceded: $isReceded,
                        revealsSeriesCastWithoutBrowser: revealsCastWithoutBrowser,
                        suppressesFocus: hasChildOnTop || holdsHeroFocusDuringEntrance,
                        onCastFocusEntered: {
                            enterLowerDetails()
                        },
                        relatedEntries: viewModel.relatedTitlesLoader?.entries ?? [],
                        relatedHasResolved: viewModel.relatedTitlesLoader?.hasResolved ?? true,
                        onSelectRelated: onSelectRelated,
                        onSelectTag: onSelectTag,
                        extrasState: viewModel.extrasState,
                        onSelectExtra: { onPlay($0.playbackItem) },
                        onRetryExtras: {
                            Task { await viewModel.retryExtras() }
                        },
                        spoilerSettings: spoilerSettings
                    )
                        #if os(tvOS)
                        .background {
                            NativeFocusRegionObserver(isEnabled: !hasChildOnTop && !isReclaimingFocus) {
                                enterLowerDetails()
                            }
                        }
                        #endif
                        .padding(.top, SeriesEpisodeBrowserLayout.extrasBrowsingGap)
                        .modifier(SeriesRecedeOffset(
                            isReceded: $isReceded,
                            restingOffset: SeriesEpisodeBrowserLayout.extrasParallaxDrop
                        ))
                        .id(Self.extrasAnchorID)
                    }
                    }
                    .padding(.top, -SeriesEpisodeBrowserLayout.heroOverlap)
                    .modifier(SeriesRecedeOffset(
                        isReceded: $isReceded,
                        restingOffset: SeriesEpisodeBrowserLayout.browserRestDrop
                    ))
                }
                .frame(minHeight: SeriesEpisodeBrowserLayout.screenHeightReference, alignment: .topLeading)
                .padding(.bottom, showsLowerDetailContent ? PlozzTheme.Metrics.screenVerticalPadding : 0)
                // An oversized row must not expand the scroll column and allow
                // horizontal page panning.
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .mdbListDetailRatings(for: series, spoilers: spoilerSettings)
            // tvOS can focus a synthetic filler while the real controls are gated.
            .scrollDisabled(holdsHeroFocusDuringEntrance)
            .defaultScrollAnchor(.top, for: .initialOffset)
            // tvOS can scroll a bottom-aligned Play button away from the hero's resting
            // position.
            .onChange(of: playFocused) { _, focused in
                // A child push can refocus Play by geometry. It isn't a user
                // request to collapse the browser.
                guard !ignoresSystemFocusMoves else { return }
                if focused {
                    handleHeroFocus(using: proxy)
                }
            }
        }
    }

    /// Returning from below can leave the rail against the top edge. Both directions share a
    /// resting position.
    private func revealBrowser(using proxy: ScrollViewProxy) {
        SeriesFocusTrace.record("revealBrowser")
        guard !browserRevealInFlight else { return }
        browserRevealInFlight = true
        browserPresentationSettled = false
        browserPresentationGeneration &+= 1
        let generation = browserPresentationGeneration
        withAnimation(
            reduceMotion ? nil : SeriesHeroRevealTransition.ambient,
            completionCriteria: .logicallyComplete
        ) {
            isReceded = true
            proxy.scrollTo(Self.topAnchorID, anchor: .top)
        } completion: {
            guard generation == browserPresentationGeneration, isReceded else { return }
            browserRevealInFlight = false
            browserPresentationSettled = true
            if browserEntry == .browser, !seasonBarEngaged {
                hasPresentedEpisodeBrowser = true
            }
        }
    }

    private func handleHeroFocus(using proxy: ScrollViewProxy) {
        SeriesFocusTrace.record("heroFocus")
        guard !suppressesDuplicateHeroFocus else { return }
        SeriesFocusTrace.record("heroFocusAccepted")
        rearmEpisodeRailOnHeroFocusIfNeeded()
        browserPresentationGeneration &+= 1
        browserRevealInFlight = false
        browserPresentationSettled = false
        browserEntry = .hero
        seasonBarEngaged = false
        browserHoldsFocus = false
        suppressesDuplicateHeroFocus = true
        withAnimation(reduceMotion ? nil : SeriesHeroRevealTransition.ambient) {
            isReceded = false
            proxy.scrollTo(Self.topAnchorID, anchor: .top)
        }
        DispatchQueue.main.async {
            suppressesDuplicateHeroFocus = false
        }
    }

    // MARK: Season tabs

    private var showsSeasonEntry: Bool {
        SeriesDetailBrowserPolicy.showsSeasonEntry(
            childrenLoaded: viewModel.state.value?.childrenLoaded == true,
            hasSeasons: !seasons.isEmpty
        )
    }

    private var activeSeasonID: String? {
        SeriesResume.openingSeasonID(
            seasons: seasons,
            episodes: stampedLooseEpisodes,
            selectedSeasonID: selectedSeasonID,
            preserveSelection: hasExplicitSeasonSelection,
            initialSeasonID: initialSeasonID,
            initialEpisode: initialEpisode,
            resumeEpisode: viewModel.serverResumeEpisode
        )
    }

    private func seasonTabBar(onFocusEntered: @escaping () -> Void) -> some View {
        let hasRequestAccessory = requestAvailability?.hasSeasonRequestContent == true || requestAvailabilityFailed
        return ScrollViewReader { proxy in
            if seasons.isEmpty, showsSeasonEntry {
                LoadingSeasonTab(isFocused: focusedSeasonID == Self.loadingSeasonID)
                    .modifier(SeriesRecedeFocusable(isReceded: $isReceded, browserHoldsFocus: browserHoldsFocus))
                    .focusEffectDisabled()
                    .focused($focusedSeasonID, equals: Self.loadingSeasonID)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, PlozzTheme.Metrics.heroLeadingPadding)
                    .frame(height: SeriesEpisodeBrowserLayout.seasonBarHeight)
                    .focusSection()
                    .onChange(of: focusedSeasonID) { _, id in
                        guard id == Self.loadingSeasonID else { return }
                        enterSeasonBrowser(onFocusEntered: onFocusEntered)
                    }
            } else if hasRequestAccessory {
                HStack(spacing: 18) {
                    if !seasons.isEmpty {
                        seasonScroller(
                            using: proxy,
                            hasRequestAccessory: true,
                            onFocusEntered: onFocusEntered
                        )
                        .frame(maxWidth: .infinity)
                    } else {
                        Spacer(minLength: PlozzTheme.Metrics.heroLeadingPadding)
                    }

                    seasonRequestMenu(onFocusEntered: onFocusEntered)
                        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
                }
                .frame(height: SeriesEpisodeBrowserLayout.seasonBarHeight)
                .focusSection()
            } else {
                seasonScroller(
                    using: proxy,
                    hasRequestAccessory: false,
                    onFocusEntered: onFocusEntered
                )
                    .frame(height: SeriesEpisodeBrowserLayout.seasonBarHeight)
                    .focusSection()
            }
        }
        .background {
            #if os(tvOS)
            NativeFocusRegionObserver(isEnabled: !hasChildOnTop && !isReclaimingFocus) {
                guard !ignoresSystemFocusMoves else { return }
                SeriesFocusTrace.record("nativeSeasonEntry")
                enterSeasonBrowser(onFocusEntered: onFocusEntered)
            }
            #endif
        }
    }

    private func enterSeasonBrowser(onFocusEntered: () -> Void) {
        let entering = !seasonBarEngaged && browserEntry != .loadingSeasons
        let shouldReveal = !browserHoldsFocus || !isReceded
        let loading = seasons.isEmpty && showsSeasonEntry
        seasonBarEngaged = !loading
        browserEntry = loading ? .loadingSeasons : .browser
        browserHoldsFocus = true
        if !loading { hasUserDirectedFocus = true }
        if entering { episodeRailResetToken += 1 }
        if shouldReveal { onFocusEntered() }
    }

    private func seasonScroller(
        using proxy: ScrollViewProxy,
        hasRequestAccessory: Bool,
        onFocusEntered: @escaping () -> Void
    ) -> some View {
        let activeID = activeSeasonID
        return ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(seasons) { season in
                        seasonChip(season, activeID: activeID)
                    }
                }
                .padding(
                    .trailing,
                    hasRequestAccessory
                        ? PlozzTheme.Metrics.screenPadding + SeriesEpisodeBrowserLayout.seasonRequestFadeWidth
                        : PlozzTheme.Metrics.screenPadding
                )
                .padding(.leading, PlozzTheme.Metrics.heroLeadingPadding)
                .padding(.vertical, 12)
            }
            .coordinateSpace(name: Self.seasonBarSpace)
            .background(
                GeometryReader { geo in
                    Color.clear
                        .onAppear {
                            if seasonBarViewportWidth != geo.size.width {
                                seasonBarViewportWidth = geo.size.width
                            }
                        }
                        .onChange(of: geo.size.width) { _, width in
                            if seasonBarViewportWidth != width {
                                seasonBarViewportWidth = width
                            }
                        }
                }
            )
            .onPreferenceChange(SeasonChipFramesKey.self) { frames in
                guard pendingSeasonReveal, frames != seasonChipFrames else { return }
                seasonChipFrames = frames
            }
            .modifier(SeasonRequestBoundaryModifier(
                enabled: hasRequestAccessory
            ))
            .onChange(of: focusedSeasonID) { _, newValue in
                guard let id = newValue,
                      let season = seasons.first(where: { $0.id == id }) else { return }
                enterSeasonBrowser(onFocusEntered: onFocusEntered)
                select(season, explicit: id != activeSeasonID)
                // Entering the season bar must not replace the browsed episode in
                // the hero.
            }
            .onAppear {
                seasonChipFrames = [:]
                pendingSeasonReveal = true
                fulfilSeasonRevealIfPending(using: proxy)
            }
            .onChange(of: selectedSeasonID) { _, _ in
                guard !seasonBarEngaged else { return }
                seasonChipFrames = [:]
                pendingSeasonReveal = true
                fulfilSeasonRevealIfPending(using: proxy)
            }
            .onChange(of: seasonChipFrames) { _, _ in fulfilSeasonRevealIfPending(using: proxy) }
            .onChange(of: seasonBarViewportWidth) { _, _ in fulfilSeasonRevealIfPending(using: proxy) }
    }

    private func seasonRequestMenu(onFocusEntered: @escaping () -> Void) -> some View {
        let presentation = SeasonRequestPresentation(
            availability: requestAvailability ?? MediaRequestAvailability(status: .unknown),
            isSubmitting: isRequestingSeasons
        )
        return SeasonRequestMenu(
            availability: requestAvailability ?? MediaRequestAvailability(status: .unknown),
            requestAllTitle: "Request All Missing Seasons",
            isSubmitting: isRequestingSeasons,
            refreshFailed: requestAvailabilityFailed,
            onRefresh: onRefreshRequests,
            onRequest: { onRequestSeasons?($0) }
        ) {
            Label(
                requestAvailability == nil && requestAvailabilityFailed ? "Retry Seasons" : presentation.title,
                systemImage: presentation.systemImage
            )
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .menuStyle(.button)
        .buttonStyle(PlozzSeasonTabStyle(isSelected: false))
        .focusEffectDisabled()
        .focused($requestSeasonsFocused)
        .accessibilityValue(presentation.detail.map { Text($0) } ?? Text(verbatim: ""))
        .accessibilityHint("View season statuses or request missing seasons")
        // The request button can intercept Down before the active season receives focus.
        .modifier(SeriesRecedeEnabled(
            isReceded: $isReceded,
            browserHoldsFocus: browserHoldsFocus,
            isEligible: SeriesRequestFocusPolicy.accessoryEnabled(
                hasOwnedSeasons: !seasons.isEmpty,
                seasonBarEngaged: seasonBarEngaged,
                hasRequestHandler: onRequestSeasons != nil
            )
        ))
        .onChange(of: requestSeasonsFocused) { _, focused in
            if focused {
                enterSeasonBrowser(onFocusEntered: onFocusEntered)
            }
        }
    }

    private func fulfilSeasonRevealIfPending(using proxy: ScrollViewProxy) {
        guard pendingSeasonReveal, !seasonBarEngaged else { return }
        guard let id = activeSeasonID else { return }
        guard seasonBarViewportWidth > 0, let frame = seasonChipFrames[id] else { return }

        pendingSeasonReveal = false

        guard let edge = SeriesSeasonRevealEdge.clippedEdge(
            frame: frame,
            viewportWidth: seasonBarViewportWidth,
            clearance: PlozzTheme.Metrics.screenVerticalPadding
        ) else { return }
        let anchor = edge.revealAnchor(
            targetWidth: frame.width,
            viewportWidth: seasonBarViewportWidth,
            clearance: PlozzTheme.Metrics.screenVerticalPadding
        )
        DispatchQueue.main.async {
            if reduceMotion {
                proxy.scrollTo(id, anchor: anchor)
            } else {
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(id, anchor: anchor)
                }
            }
        }
    }

    private func seasonChip(_ season: MediaItem, activeID: String?) -> some View {
        let isSelected = activeID == season.id
        let isEligible = seasonBarEngaged || season.id == activeID
        return SeasonWatchStateMenu(for: season, liveEpisodes: isSelected ? liveCurrentEpisodes ?? [] : []) {
            select(season)
        } label: {
            Text(season.title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(PlozzSeasonTabStyle(isSelected: isSelected))
        .focusEffectDisabled()
        .focused($focusedSeasonID, equals: season.id)
        .id(season.id)
        // Stop measuring once the reveal starts or its own animation retriggers it.
        .background {
            if pendingSeasonReveal, season.id == activeID {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: SeasonChipFramesKey.self,
                        value: [season.id: geo.frame(in: .named(Self.seasonBarSpace))]
                    )
                }
            }
        }
        .modifier(SeriesRecedeEnabled(
            isReceded: $isReceded, browserHoldsFocus: browserHoldsFocus, isEligible: isEligible
        ))
    }

    private func select(_ season: MediaItem, explicit: Bool = true) {
        if explicit { hasExplicitSeasonSelection = true }
        selectedSeasonID = season.id
        viewModel.setActiveSeason(season.id)
        Task {
            await viewModel.loadEpisodes(for: season.id)
            updateRailTarget()
        }
    }

    /// Update the entry target on discrete changes, not every horizontal focus move.
    @MainActor
    private func updateRailTarget() {
        let pool = currentEpisodes
        if heroItem.kind == .episode, pool.contains(where: { $0.id == heroItem.id }) {
            railTargetID = heroItem.id
        } else {
            railTargetID = SeriesResume.nextUp(in: pool)?.id
        }
    }

    // MARK: Episode rail

    private func episodeRail(onFocusEntered: @escaping () -> Void) -> some View {
        let library = currentEpisodes
        let episodes = library + upcomingPlaceholders
        let target = episodeEntryTarget(in: library)
        return SeriesEpisodeRailContent(
            title: railTitle,
            episodes: episodes,
            diagnosticList: viewModel.episodeRailEvidence(for: series, seasonID: selectedSeasonID),
            spoilerSettings: spoilerSettings,
            targetID: target,
            focusResetToken: episodeRailResetToken,
            isCovered: hasChildOnTop,
            precedingContainerIDs: precedingSeasonIDs,
            episodeEntry: MediaRowEpisodeEntry(
                phase: episodeEntryPhase,
                // A return from a different column must not replace the browsed
                // episode with the nearest one.
                isActive: browserEntry == .hero || seasonBarEngaged || !browserHoldsFocus,
                isEnabled: !holdsHeroFocusDuringEntrance,
                onPlaceholderFocus: {
                    enterEpisodeBrowser(isPlaceholder: true, onFocusEntered: onFocusEntered)
                },
                onRetry: {
                    Task {
                        if let selectedSeasonID {
                            await viewModel.loadEpisodes(for: selectedSeasonID)
                        } else {
                            await viewModel.reload()
                        }
                    }
                }
            ),
            onRefocusComplete: {
                reclaimTimeout?.cancel()
                reclaimTimeout = nil
                isReclaimingFocus = false
            },
            onFocusEntered: {
                enterEpisodeBrowser(isPlaceholder: false, onFocusEntered: onFocusEntered)
            },
            onSelect: { item in
                guard !item.isUpcomingUnaired else { return }
                playbackPreparation.handoff(item)
                onPlay(item)
            }
        )
    }

    private var episodeEntryPhase: MediaRowEpisodeEntry.Phase {
        guard viewModel.state.value?.childrenLoaded == true else { return .loading }
        if SeriesEpisodeEntry.waitsForResume(
            isResolving: viewModel.isResolvingServerResume,
            hasResumeSeed: viewModel.serverResumeEpisode != nil,
            hasExplicitSelection: hasUserDirectedFocus || initialEpisode != nil || initialSeasonID != nil
        ) { return .loading }
        if !seasons.isEmpty, selectedSeasonID == nil || selectedSeasonID != activeSeasonID {
            return .loading
        }
        if let id = selectedSeasonID ?? activeSeasonID {
            switch viewModel.seasonLoadState(for: id) {
            case .notLoaded: return .loading
            case .failed: return .failed
            case .loaded: break
            }
        } else if !seasons.isEmpty {
            return .loading
        }
        return currentEpisodes.isEmpty && upcomingPlaceholders.isEmpty ? .empty : .ready
    }

    private var holdsHeroFocusDuringEntrance: Bool {
        #if os(tvOS)
        detailEntrance?.blocksNavigation == true
            && detailEntrance?.isClosing != true
        #else
        false
        #endif
    }

    private var showsLowerDetailContent: Bool {
        hasPresentedEpisodeBrowser
    }

    private func enterLowerDetails() {
        guard !ignoresSystemFocusMoves else { return }
        if browserHoldsFocus { episodeRailResetToken &+= 1 }
        seasonBarEngaged = false
        browserHoldsFocus = false
    }

    private func enterEpisodeBrowser(isPlaceholder: Bool, onFocusEntered: () -> Void) {
        guard !ignoresSystemFocusMoves else { return }
        let shouldReveal = !browserHoldsFocus || !isReceded
        seasonBarEngaged = false
        browserEntry = .browser
        browserHoldsFocus = true
        if !isPlaceholder { hasUserDirectedFocus = true }
        if browserPresentationSettled && isReceded {
            hasPresentedEpisodeBrowser = true
        }
        if shouldReveal { onFocusEntered() }
    }

    private func episodeEntryTarget(in episodes: [MediaItem]) -> String? {
        SeriesEpisodeEntry.episode(matching: initialEpisode, in: episodes)?.id
            ?? railTargetID.flatMap { id in episodes.contains { $0.id == id } ? id : nil }
            ?? playTarget.flatMap { target in episodes.first { $0.id == target.id }?.id }
            ?? SeriesResume.nextUp(in: episodes)?.id
    }

    private var precedingSeasonIDs: [String] {
        guard let id = selectedSeasonID,
              let current = seasons.first(where: { $0.id == id }),
              let currentNumber = current.seasonNumber else { return [] }
        return seasons
            .filter { ($0.seasonNumber ?? .max) < currentNumber }
            .map(\.id)
    }

    private var stillPrefetchKey: String {
        "\(series.sourceAccountID ?? "_")#\(series.id)#\(selectedSeasonID ?? "loose")#\(currentEpisodes.count)#\(episodeEntryTarget(in: currentEpisodes) ?? "_")"
    }

    private var seasonSetKey: String {
        let seasonIDs = seasons.map(\.id).joined(separator: ",")
        return "\(series.sourceAccountID ?? "_")#\(series.id)#\(seasonIDs)"
    }

    private var initialSeasonPreparationKey: String {
        let resume = viewModel.serverResumeEpisode
        return "\(seasonSetKey)#\(activeSeasonID ?? "_")#\(viewModel.isResolvingServerResume)#\(resume?.id ?? "")#\(resume?.resumePosition ?? 0)"
    }

    private func prefetchSeasonStills() async {
        if let id = selectedSeasonID {
            await warmSeason(id)
        } else {
            await warmEpisodeThumbnails(currentEpisodes, speculative: false)
        }
    }

    private func prewarmAllSeasons() async {
        try? await Task.sleep(for: .seconds(2.5))
        if Task.isCancelled { return }
        let selectedIndex = seasons.firstIndex { $0.id == selectedSeasonID } ?? 0
        let neighbors = seasons.enumerated()
            .filter { $0.element.id != selectedSeasonID }
            .sorted { abs($0.offset - selectedIndex) < abs($1.offset - selectedIndex) }
            .prefix(Self.prewarmSeasonWindow)
            .map(\.element)
        await SeasonPrewarmScheduler.run(
            seasonIDs: neighbors.map(\.id),
            loadEpisodes: { await viewModel.loadEpisodes(for: $0) },
            warmArtwork: { await warmSeason($0, speculative: true) }
        )
    }

    private static let prewarmSeasonWindow = 4

    private func warmSeason(_ seasonID: String, speculative: Bool = false) async {
        guard let episodes = viewModel.episodes(for: seasonID) else { return }
        await warmEpisodeThumbnails(episodes, speculative: speculative)
    }

    private func warmEpisodeThumbnails(_ episodes: [MediaItem], speculative: Bool) async {
        #if canImport(UIKit)
        let opening = SeasonArtworkPrewarmWindow.episodes(
            episodes, targetID: episodeEntryTarget(in: episodes), limit: speculative ? 4 : 8
        )
        await withTaskGroup(of: Void.self) { group in
            for episode in opening {
                guard !Task.isCancelled else { return }
                group.addTask { @MainActor in
                    if speculative,
                       !(await viewModel.prepareForSpeculativeSeasonArtwork(
                           selectedSeasonID: { selectedSeasonID }
                       )) { return }
                    let source = EpisodeArtworkSource(
                        item: episode, spoilerSettings: spoilerSettings,
                        policy: artworkPolicy.forArea(.episodes)
                    )
                    await ArtworkSession.warmLimiter.run {
                        guard !Task.isCancelled else { return }
                        await source.prepare()
                    }
                }
            }
        }
        #endif
    }

    private var currentEpisodes: [MediaItem] {
        // Observing neighboring seasons here would invalidate the active rail on every
        // prewarm.
        if let id = selectedSeasonID, let episodes = viewModel.episodes(for: id) {
            return episodes
        }
        return seasons.isEmpty ? stampedLooseEpisodes : []
    }

    /// A bounded snapshot can't prove an episode is missing.
    private var liveCurrentEpisodes: [MediaItem]? {
        if let id = selectedSeasonID { return viewModel.liveEpisodes(for: id) }
        return seasons.isEmpty ? stampedLooseEpisodes : nil
    }

    private var upcomingPlaceholders: [MediaItem] {
        let schedule = viewModel.upcomingEpisodes(for: [selectedSeasonID ?? series.id])
        guard !schedule.isEmpty else { return [] }
        let seasonNumber = selectedSeasonID
            .flatMap { id in seasons.first { $0.id == id } }?
            .seasonNumber
        let owned = currentEpisodes
        return placeholderCache.placeholders(
            seasonNumber: seasonNumber,
            seriesID: series.id,
            ownedNumbers: owned.compactMap(\.episodeNumber),
            schedule: schedule
        ) {
            SeriesUpcoming.placeholders(
                for: seasonNumber,
                seriesID: series.id,
                seriesTitle: series.title,
                ownedEpisodes: owned,
                schedule: schedule,
                seriesArtwork: series
            )
        }
    }

    private var upcomingHeroLine: LocalizedStringResource? {
        guard let schedule = viewModel.state.value?.upcomingSchedule else { return nil }
        return SeriesUpcoming.heroLine(
            nextEpisode: schedule.upcomingEpisode,
            cadence: schedule.cadence,
            schedule: schedule.upcomingEpisodes
        )
    }

    private var revealsCastWithoutBrowser: Bool {
        SeriesDetailBrowserPolicy.revealsCastWithoutBrowser(
            childrenLoaded: viewModel.state.value?.childrenLoaded == true,
            hasSeasons: !seasons.isEmpty,
            hasEpisodes: !currentEpisodes.isEmpty
        )
    }

    private func rearmEpisodeRailOnHeroFocusIfNeeded() {
        episodeRailResetToken &+= 1
    }


    private var railTitle: Text? {
        if selectedSeasonID != nil { return nil }
        return seasons.isEmpty ? Text("Episodes") : nil
    }

    private var serverPickerAction: ((String) -> Void)? {
        guard let onSelectServer,
              Set(viewModel.sources.map(\.accountID)).count > 1 else { return nil }
        return { accountID in
            guard accountID != series.sourceAccountID,
                  let source = viewModel.sources.first(where: { $0.accountID == accountID })
            else { return }
            playbackPreparation.invalidate()
            let fronted = SeriesHeroNumbering.numberedHero(
                heroItem,
                seasons: seasons,
                loadedEpisodesBySeason: viewModel.seasonEpisodes,
                selectedSeasonID: selectedSeasonID,
                selectedSeasonPool: currentEpisodes
            )
            if fronted.kind == .episode,
               let season = fronted.seasonNumber, let episode = fronted.episodeNumber {
                pendingSwitchTargetSE = SeasonEpisodeRef(season: season, episode: episode)
            } else {
                pendingSwitchTargetSE = nil
            }
            onSelectServer(source)
        }
    }

    private var playVersions: [MediaVersion] {
        guard let target = playTarget else { return [] }
        return DetailPlaybackSelection.versions(
            for: target, sources: target.sources, activeAccountID: target.sourceAccountID
        )
    }

    private func selectVersion(_ id: String) {
        playbackPreparation.invalidate()
        versionOverride = id
        guard versionPreferences.remembersSeriesVersions else { return }
        guard let target = playTarget,
              let version = playVersions.first(where: { $0.id == id }) else {
            if let target = playTarget {
                let key = DetailPlaybackSelection.versionPreferenceKey(for: target)
                versionPreferences.setPreferredVersionID(id, forTitle: key)
                versionPreferences.setPreferredVersionDescriptor(nil, forTitle: key)
            }
            return
        }
        versionPreferences.rememberVersion(
            version,
            forTitle: DetailPlaybackSelection.versionPreferenceKey(for: target)
        )
    }

    private var distinctServerChoices: [MediaSourceRef] {
        var seen = Set<String>()
        var result: [MediaSourceRef] = []
        for source in viewModel.sources where seen.insert(source.accountID).inserted {
            result.append(source)
        }
        return result
    }

    private var effectivePlayVersionID: String? {
        guard let target = playTarget else { return nil }
        return DetailPlaybackSelection.preferredVersionID(
            for: target,
            versions: playVersions,
            versionOverride: versionOverride,
            preferences: versionPreferences,
            capabilities: capabilities
        )
    }

    private var playTargetTechnicalBadges: [MediaBadge] {
        playTarget?.technicalBadges ?? []
    }

    private var playTarget: MediaItem? {
        if heroItem.kind == .episode { return viewModel.episodeWithEnrichedBadges(heroItem) }
        guard let liveEpisodes = liveCurrentEpisodes else { return nil }
        // Both untouched and completed series start at the beginning.
        let target = SeriesResume.isFinished(seasons: seasons, episodes: liveEpisodes)
            ? liveEpisodes.first
            : SeriesResume.nextUp(in: liveEpisodes)
        return target.map { viewModel.episodeWithEnrichedBadges($0) }
    }

    private var preparationItem: MediaItem? {
        guard let target = playTarget, !target.isUpcomingUnaired,
              target.sourceAccountID == series.sourceAccountID,
              target.seriesID == series.id,
              !viewModel.hasNoPlaybackStreams(for: target) else { return nil }
        return DetailPlaybackSelection.playItem(
            for: target, sources: target.sources, activeAccountID: target.sourceAccountID,
            versionID: effectivePlayVersionID,
            explicit: versionOverride != nil || target.explicitSourceSelection,
            explicitVersion: versionOverride != nil || target.explicitVersionSelection
        )
    }

    private var trailerButtonAction: (() -> Void)? {
        guard let trailer = viewModel.trailers.first else { return nil }
        return { onPlay(trailer) }
    }

    private func prepareInitialSeason() async {
        if let target = pendingSwitchTargetSE {
            pendingSwitchTargetSE = nil
            await frontSwitchTarget(target)
            return
        }
        if !hasExplicitSeasonSelection, initialEpisode == nil,
           let seed = SeriesEpisodeEntry.openingSeed(
               for: series, initialEpisode: initialEpisode,
               initialSeasonID: initialSeasonID, resumeEpisode: viewModel.serverResumeEpisode
           ) {
            heroItem = seed
        }
        guard let id = resolvedInitialSeasonID() else {
            await resolveRestingHero(in: nil)
            return
        }
        selectedSeasonID = id
        viewModel.setActiveSeason(id)
        await viewModel.loadEpisodes(for: id)
        guard !Task.isCancelled, selectedSeasonID == id else { return }
        await resolveRestingHero(in: id)
    }

    @MainActor
    private func frontSwitchTarget(_ target: SeasonEpisodeRef) async {
        guard let seasonID = seasons.first(where: { $0.seasonNumber == target.season })?.id
            ?? seasons.first?.id else {
            heroItem = series
            return
        }
        selectedSeasonID = seasonID
        viewModel.setActiveSeason(seasonID)
        await viewModel.loadEpisodes(for: seasonID)
        let pool = viewModel.episodes(for: seasonID) ?? []
        let positional = (target.episode >= 1 && target.episode <= pool.count) ? pool[target.episode - 1] : nil
        if let match = pool.first(where: { $0.episodeNumber == target.episode }) ?? positional {
            heroItem = match
        } else if let next = SeriesResume.nextUp(in: pool) {
            heroItem = next
        } else {
            heroItem = series
        }
        updateRailTarget()
    }

    private static func logSeasonResolution(_ seasons: [MediaItem], resume: MediaItem?) {
        guard !seasons.isEmpty else { return }
        let summary = seasons.map { season in
            let recency = season.lastPlayedAt.map { String(Int($0.timeIntervalSince1970)) } ?? "nil"
            let percent = season.playedPercentage.map { String(format: "%.2f", $0) } ?? "nil"
            return "S\(season.seasonNumber.map(String.init) ?? "?")"
                + "[played=\(season.isPlayed)"
                + " started=\(season.hasBeenPlayed)"
                + " pct=\(percent)"
                + " inProgress=\(SeriesResume.isInProgress(season))"
                + " last=\(recency)]"
        }.joined(separator: " ")
        let chosen = SeriesResume.nextUp(in: seasons)?.seasonNumber.map(String.init) ?? "nil"
        let server = resume.map { "S\($0.seasonNumber.map(String.init) ?? "?")E\($0.episodeNumber.map(String.init) ?? "?")" } ?? "nil"
        PlozzLog.app.debug("seasonResolution serverResume=\(server) inferred=S\(chosen) \(summary)")
    }

    private func resolvedInitialSeasonID() -> String? {
        Self.logSeasonResolution(seasons, resume: viewModel.serverResumeEpisode)
        return activeSeasonID
    }

    @MainActor
    private func resolveRestingHero(
        in seasonID: String?,
        repointsRail: Bool = true
    ) async {
        let loadState = seasonID.map { viewModel.seasonLoadState(for: $0) }
        let pool: [MediaItem]
        if let loadState {
            guard let authoritative = loadState.authoritativeEpisodes else { return }
            pool = authoritative
        } else {
            pool = seasons.isEmpty ? stampedLooseEpisodes : []
        }

        if !hasEditedSeasonWatchState,
           let loaded = SeriesEpisodeEntry.resolvedOpeningEpisode(
               initialEpisode: initialEpisode,
               initialSeasonID: initialSeasonID,
               resumeEpisode: viewModel.serverResumeEpisode,
               in: pool
           ) {
            heroItem = loaded
        } else {
            guard !pool.isEmpty else { return }
            heroItem = SeriesResume.restingHero(
                series: series,
                seasons: seasons,
                episodes: pool
            )
        }
        if repointsRail { updateRailTarget() }
    }

}

private struct SeriesEpisodeRailContent: View {
    let title: Text?
    let episodes: [MediaItem]
    let diagnosticList: EpisodeRailDiagnostic.List?
    let spoilerSettings: SpoilerSettings
    let targetID: String?
    let focusResetToken: Int
    let isCovered: Bool
    let precedingContainerIDs: [String]
    let episodeEntry: MediaRowEpisodeEntry
    let onRefocusComplete: () -> Void
    let onFocusEntered: () -> Void
    let onSelect: (MediaItem) -> Void

    private struct Evidence: Equatable {
        let list: EpisodeRailDiagnostic.List
        let library: Int
        let upcoming: Int
    }
    @Environment(\.episodeRailDiagnostics) private var diagnostics
    @State private var renderedEvidence: Evidence?

    var body: some View {
        let row = MediaRowView(
            title: title,
            items: episodes,
            presentation: .episodeColumn,
            spoilerSettings: spoilerSettings,
            initialScrollID: targetID,
            defaultFocusID: targetID,
            focusResetToken: focusResetToken,
            isCovered: isCovered,
            onRefocusComplete: onRefocusComplete,
            leadingInset: PlozzTheme.Metrics.heroLeadingPadding,
            onFocusEntered: onFocusEntered,
            episodeEntry: episodeEntry,
            onSelect: { item in
                diagnostics?.record(renderedEvidence.map {
                    EpisodeRailDiagnostic(list: $0.list, libraryCards: $0.library, upcomingCards: $0.upcoming, selected: item)
                })
                onSelect(item)
            }
        )
        let evidence = diagnosticList.map { list in
            let upcoming = row.items.lazy.filter(\.isUpcomingUnaired).count
            return Evidence(list: list, library: row.items.count - upcoming, upcoming: upcoming)
        }
        // Equatable cards can keep their action after the surrounding rail changes.
        return row
        .onChange(of: evidence, initial: true) { _, value in renderedEvidence = value }
        .environment(\.plozzCardCaptionView, .episodes)
        .environment(\.plozzArtworkArea, .episodes)
        .mediaItemActionContext(
            MediaItemActionContext(
                orderedSiblings: episodes,
                precedingContainerIDs: precedingContainerIDs
            )
        )
    }
}

private final class SeriesPlaceholderCache {
    private struct Key: Hashable {
        let seasonNumber: Int?
        let seriesID: String
        let ownedNumbers: [Int]
        let schedule: [UpcomingEpisode]
    }

    private var key: Key?
    private var value: [MediaItem] = []

    func placeholders(
        seasonNumber: Int?,
        seriesID: String,
        ownedNumbers: [Int],
        schedule: [UpcomingEpisode],
        build: () -> [MediaItem]
    ) -> [MediaItem] {
        let candidate = Key(
            seasonNumber: seasonNumber,
            seriesID: seriesID,
            ownedNumbers: ownedNumbers,
            schedule: schedule
        )
        if key == candidate { return value }
        let built = build()
        key = candidate
        value = built
        return built
    }
}

private enum SeriesBrowserEntry {
    case hero
    case loadingSeasons
    case browser
}

private struct LoadingSeasonTab: View {
    let isFocused: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        Label("Loading Seasons…", systemImage: "hourglass")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isFocused ? Color.black : palette.primaryText)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(isFocused ? Color.white : palette.cardSurface, in: Capsule())
    }
}

enum SeriesDetailBrowserPolicy {
    static func showsSeasonEntry(childrenLoaded: Bool, hasSeasons: Bool) -> Bool {
        hasSeasons || !childrenLoaded
    }

    static func revealsCastWithoutBrowser(
        childrenLoaded: Bool,
        hasSeasons: Bool,
        hasEpisodes: Bool
    ) -> Bool {
        childrenLoaded && !hasSeasons && !hasEpisodes
    }
}

enum SeriesDetailEntryPolicy {
    static func claimsHeroPlay(hasOpenedOnce: Bool) -> Bool {
        !hasOpenedOnce
    }
}

enum SeriesRequestFocusPolicy {
    static func accessoryEnabled(
        hasOwnedSeasons: Bool,
        seasonBarEngaged: Bool,
        hasRequestHandler: Bool
    ) -> Bool {
        hasRequestHandler && (!hasOwnedSeasons || seasonBarEngaged)
    }

}

enum SeasonRequestHeroPresentation {
    static func inactiveTitle(availabilityLoaded: Bool, resolved: Bool) -> LocalizedStringResource {
        if availabilityLoaded { return "No Seasons to Request" }
        return resolved ? "Seasons Unavailable" : "Loading Seasons…"
    }
}

private struct SeasonRequestBoundaryModifier: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .scrollClipDisabled()
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(
                            colors: [.clear, .white],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: SeriesEpisodeBrowserLayout.seasonBarFocusOverflow / 2)
                        Rectangle()
                            .fill(.white)
                        LinearGradient(
                            colors: [.white, .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: SeriesEpisodeBrowserLayout.seasonRequestFadeWidth)
                    }
                    // The mask can still clip a focused chip even with scroll
                    // clipping disabled.
                    .padding(.leading, -SeriesEpisodeBrowserLayout.seasonBarFocusOverflow)
                    .padding(.vertical, -SeriesEpisodeBrowserLayout.seasonBarFocusOverflow)
                }
        } else {
            content
                .scrollClipDisabled()
        }
    }
}

struct SeasonRequestMenu<MenuLabel: View>: View {
    let availability: MediaRequestAvailability
    let requestAllTitle: String
    var isSubmitting: Bool = false
    var refreshFailed: Bool = false
    var onRefresh: (() -> Void)? = nil
    let onRequest: ([Int]) -> Void
    @ViewBuilder let label: () -> MenuLabel

    var body: some View {
        Menu {
            SeasonRequestMenuContent(
                availability: availability,
                requestAllTitle: requestAllTitle,
                isSubmitting: isSubmitting,
                refreshFailed: refreshFailed,
                onRefresh: onRefresh,
                onRequest: onRequest
            )
        } label: {
            label()
        }
    }
}

enum SeriesSeasonRevealEdge: Equatable {
    case leading
    case trailing

    static func clippedEdge(
        frame: CGRect,
        viewportWidth: CGFloat,
        clearance: CGFloat = 0,
        tolerance: CGFloat = 0.5
    ) -> Self? {
        guard viewportWidth > 0 else { return nil }
        if frame.minX >= clearance - tolerance,
           frame.maxX <= viewportWidth - clearance + tolerance {
            return nil
        }
        return frame.maxX > viewportWidth - clearance ? .trailing : .leading
    }

    func revealAnchor(
        targetWidth: CGFloat,
        viewportWidth: CGFloat,
        clearance: CGFloat
    ) -> UnitPoint {
        let travel = max(viewportWidth - targetWidth, 1)
        let normalizedClearance = min(max(clearance / travel, 0), 1)
        switch self {
        case .leading:
            return UnitPoint(x: normalizedClearance, y: 0.5)
        case .trailing:
            return UnitPoint(x: 1 - normalizedClearance, y: 0.5)
        }
    }
}

private struct SeasonChipFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct SeriesRecedeOffset: ViewModifier {
    @Binding var isReceded: Bool
    let restingOffset: CGFloat

    func body(content: Content) -> some View {
        content.offset(y: isReceded ? 0 : restingOffset)
    }
}

struct SeriesRecedeFocusable: ViewModifier {
    @Binding var isReceded: Bool
    let browserHoldsFocus: Bool

    func body(content: Content) -> some View {
        content.focusable(browserHoldsFocus || isReceded)
    }
}

struct SeriesRecedeEnabled: ViewModifier {
    @Binding var isReceded: Bool
    let browserHoldsFocus: Bool
    var isEligible: Bool = true

    func body(content: Content) -> some View {
        content.disabled(!(isEligible && (browserHoldsFocus || isReceded)))
    }
}

#if os(tvOS)
struct SeriesEntranceEarlyRelease: View {
    let session: TVDetailEntranceSession
    let contentReady: Bool

    static func releasesNavigation(stage: DetailEntranceStage, contentReady: Bool) -> Bool {
        contentReady && stage >= .controls
    }

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(
                of: Self.releasesNavigation(stage: session.stage, contentReady: contentReady),
                initial: true
            ) { _, releases in
                if releases { session.releaseNavigation() }
            }
    }
}
#endif

#endif
