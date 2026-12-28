#if canImport(SwiftUI)
import SwiftUI
import TrackerSettingsUI
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import MetadataKit

/// Series metadata stays in the header; the selected season's episode rail
/// carries episode previews. Playback selection is independent of the header.
struct SeriesDetailView: View {
    let series: MediaItem
    let preparationIsActive: Bool
    @State private var playbackPreparation = DetailPlaybackPreparationCoordinator()
    let seasons: [MediaItem]
    /// Episodes attached directly to the series (used when a backend returns a
    /// flat episode list with no season containers).
    let looseEpisodes: [MediaItem]
    /// `looseEpisodes` stamped once with `SeriesTmdb` so focus-driven hero updates
    /// don't repeatedly remap huge episode arrays in `body`.
    private let stampedLooseEpisodes: [MediaItem]
    let viewModel: ItemDetailViewModel
    let spoilerSettings: SpoilerSettings
    let onPlay: (MediaItem) -> Void
    let requestAvailability: MediaRequestAvailability?
    let requestAvailabilityFailed: Bool
    let onRefreshRequests: (() -> Void)?
    let isRequestingSeasons: Bool
    let onRequestSeasons: (([Int]) -> Void)?
    /// Switches this page to another server's copy of the show when the user picks
    /// a different server in the hero's "…" menu. The switch happens IN PLACE
    /// (the view model re-points to the other server and reloads its seasons/
    /// episodes) so it does not grow the navigation back stack — pressing Back
    /// still returns to wherever the user opened the show from. `nil` (e.g.
    /// previews, or a single-server show) hides the server picker.
    let onSelectServer: ((MediaSourceRef) -> Void)?
    /// Opens another title from the Related row.
    let onSelectRelated: (MediaItem) -> Void
    let onSelectTag: ((String, MediaItem) -> Void)?
    /// When the page was opened targeting a specific season, that season's id.
    let initialSeasonID: String?
    /// When the page was opened by tapping a specific episode, that episode. The
    /// page selects its season and prepares the matching active-server card, but
    /// opens on Hero Play just like a whole-show entry.
    let initialEpisode: MediaItem?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    #if os(tvOS)
    @Environment(\.detailEntranceSession) private var detailEntrance
    #endif

    /// Which season's episodes the rail is currently showing. Driven by season
    /// tab focus; seeded to the "next up" season on first appearance.
    @State private var selectedSeasonID: String?
    /// Set only when the viewer (or the opening route) deliberately chose a
    /// season. Focus entering the browser is not a season choice, so a return
    /// refresh may still re-resolve the server's current resume season.
    @State private var hasExplicitSeasonSelection: Bool
    /// The browser's resting selection resolves Play, not the header's subject.
    @State private var heroItem: MediaItem
    @State private var hasEditedSeasonWatchState = false
    @FocusState private var focusedSeasonID: String?
    @FocusState private var requestSeasonsFocused: Bool
    /// True once focus is *inside* the season bar. While false, only the active
    /// season chip is focusable, so entering the bar (from Play above or the
    /// episodes below) lands directly on the active season with no visible
    /// snap from a geometrically-nearer chip. Once true, every chip is focusable
    /// so left/right moves freely between seasons; it resets when focus leaves.
    @State private var seasonBarEngaged = false
    @State private var browserEntry = SeriesBrowserEntry.hero
    @State private var browserPresentationSettled = false
    @State private var browserRevealInFlight = false
    @State private var browserPresentationGeneration = 0
    @State private var hasPresentedEpisodeBrowser = false
    /// Whether focus is currently somewhere inside the episode browser.
    ///
    /// Gates the hero-blur backstop below. Focus leaving the hero does NOT imply
    /// it went down into the browser: opening the source/"…" menu blurs the
    /// action row too, and treating that as a browser entry receded the hero and
    /// scrolled the page out from under the menu.
    @State private var browserHoldsFocus = false
    /// Bumped whenever focus enters the season tab bar. Handed to the episode rail
    /// as its `focusResetToken` so the rail re-arms its entry gate deterministically
    /// when focus has truly left it (gone up to the bar) — rather than inferring it
    /// from a transient `nil` during a fast horizontal hold, which could strand the
    /// focus indicator.
    @State private var episodeRailResetToken = 0
    /// Latched once the page has opened, so `defaultFocus` claims Play exactly
    /// once. It is declarative and re-evaluates on every appearance — including a
    /// pop — where it would override the returning user's focus.
    @State private var hasOpenedOnce = false
    /// Preserves explicit episode/season browsing while late data resolves.
    @State private var hasUserDirectedFocus = false
    /// True from the moment a pushed page pops until the rail has reclaimed
    /// focus. `hasChildOnTop` alone is too short a window: it clears the instant
    /// the pop completes, and tvOS then parks focus on the hero — restoring it
    /// and hiding the cast — before the rail takes focus back.
    @State private var isReclaimingFocus = false
    /// Fallback that ends the reclaim window when the rail cannot.
    @State private var reclaimTimeout: Task<Void, Never>?
    /// Suppresses the duplicate Play/row focus callback emitted when focus first
    /// returns from the browser to the real hero controls.
    @State private var suppressesDuplicateHeroFocus = false

    /// Every fresh show, season, or episode-context open starts on Hero Play.
    @FocusState private var playFocused: Bool
    /// The user's in-session quality choice for the current play-target episode,
    /// chosen from the hero "…" menu's Version section. Cleared implicitly when it
    /// no longer matches the target episode's versions (a different episode's files
    /// have different ids), so `effectivePlayVersionID` re-defaults to recommended.
    @State private var versionOverride: String?

    /// The measured width of the season tab bar's scroll viewport (its own width,
    /// before the external leading inset), i.e. the right edge of the visible region
    /// in `seasonBarSpace`. Used together with the per-chip frames below to decide
    /// whether the active chip is already fully on-screen (skip the auto-scroll) and,
    /// when it isn't, which edge it is clipped past. `0` until first layout.
    @State private var seasonBarViewportWidth: CGFloat = 0

    /// Live frame of the pending reveal target in the bar's own coordinate space
    /// (`seasonBarSpace`). Lets us tell whether the active chip is already fully
    /// visible — so we DON'T shift an already-on-screen bar — and, when it isn't,
    /// which edge it is clipped past so we reveal it minimally to that edge instead
    /// of yanking it to the leading keyline. Measurement exists only while the
    /// one-shot reveal is pending; normal horizontal scrolling publishes no frames.
    @State private var seasonChipFrames: [String: CGRect] = [:]

    /// One-shot arm for the active-season reveal. Set when the bar appears or the
    /// selection changes externally; consumed once the chip frames are measured, so
    /// the reveal only ever runs with real geometry (never a premature leading-align)
    /// and never loops on its own animated scroll.
    @State private var pendingSeasonReveal = false

    /// The season+episode NUMBER to re-front after an IN-PLACE cross-server switch,
    /// captured from the currently-fronted episode the instant the user picks a new
    /// server. Once that server's episodes load, the page re-selects the matching
    /// season and fronts the same S·E episode (per-server ids differ, so we match
    /// by number) — keeping the user on the same episode across the switch. `nil`
    /// when no episode was fronted or after it has been consumed.
    @State private var pendingSwitchTargetSE: SeasonEpisodeRef?

    /// The episode the rail should land on when focus enters it (its
    /// `defaultFocusID`): the came-in/tapped episode on open, the preserved episode
    /// after a cross-server switch, or the selected season's next-up. It is updated
    /// ONLY at those discrete moments — never from the live `heroItem` as the user
    /// browses cards. Deriving the rail's default focus from `heroItem`/`playTarget`
    /// (which change on every card focus) re-armed `MediaRowView`'s entry gate on
    /// each card and made scrolling the rail snap back; a stable target keeps it
    /// silky smooth while still re-pointing on open/season-change/switch.
    @State private var railTargetID: String?
    /// Cosmetic-only series hero recede state. The parent writes it but never reads
    /// it, so episode focus changes do not invalidate this page or its rail.
    @State private var recedeModel = SeriesHeroRecedeModel()
    /// This device's capabilities, used to order version candidates.
    private let capabilities: MediaCapabilities
    /// Remembered version choices. Episodes share their SERIES' key (see
    /// `DetailPlaybackSelection.versionPreferenceKey`), so choosing a version on
    /// one episode sets it for the whole show.
    private let versionPreferences: VersionPreferenceStoring
    @State private var placeholderCache = SeriesPlaceholderCache()
    /// Whether another detail page is pushed on top of this one — see
    /// `DetailStackDepth`. Supplied by the hosting page, which owns the counter
    /// and so is the only view that can record its own level correctly.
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
        // A different copy of the show can share numbering, not provider-local IDs.
        if !isLocalEpisode { initialEpisode?.seasonID = nil }
        self.initialEpisode = initialEpisode
        self.capabilities = capabilities
        self.versionPreferences = versionPreferences
        // When opened via "Go to Season", pre-select that season (and front it in
        // the hero) so the page lands on the requested season rather than the
        // default one. When opened by tapping an episode, front that episode and
        // select its season instead.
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

    /// Scroll anchor for the hero, used to keep the page pinned to the top while
    /// initial focus lands on the bottom-anchored Play button.
    private static let topAnchorID = "series-hero-top"
    /// The episode column's visual-center marker, used identically when focus first
    /// enters either Seasons or Episodes.
    private static let browserFocusAnchorID = "series-episode-browser-focus"
    /// Scroll target for the cast/Related block — the browser's deliberate
    /// downward exit, which we animate ourselves because the page is frozen while
    /// focus is inside the browser.
    private static let extrasAnchorID = "series-extras-top"
    private static let loadingSeasonID = "series-seasons-loading"

    /// Named coordinate space anchored to the season bar's scroll viewport. In it the
    /// visible region is exactly `0...seasonBarViewportWidth`, so each chip's frame
    /// (published into `seasonChipFrames`) reflects the live scroll offset — letting
    /// us decide true visibility and the clipped edge for a minimal reveal.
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
            // Never clip a focused card's lift, shadow or border.
            .scrollClipDisabled()
            // Let the hero bleed into the top overscan inset instead of the
            // ScrollView reserving it as a blank bar above the backdrop.
            .modifier(DetailTopSafeAreaBreakout())
            // Re-run when the season set changes — not just once on first appear.
            // A seeded page first renders with empty `seasons` (children haven't
            // loaded yet); keying on the season ids re-runs this the moment they
            // arrive so a series/episode entry (selectedSeasonID still nil) picks
            // its first season and loads episodes instead of staying empty.
            .task(id: initialSeasonPreparationKey) { await prepareInitialSeason() }
            // Keep the series-level hero in sync with the active server: when an
            // in-place cross-server switch re-points `series` to the other server's
            // copy while the hero is showing the show itself (no episode fronted),
            // adopt the new series so the hero's title/overview match the active
            // server. Skipped while an episode is fronted (the episode drives the
            // hero, and `frontSwitchTarget` re-fronts the matching one).
            .onChange(of: series.id) { _, _ in
                browserEntry = .hero
                seasonBarEngaged = false
                if heroItem.kind == .series { heroItem = series }
            }
            .onChange(of: activeSeasonID) { _, id in
                // Replace a focused loading control with the real active tab,
                // not a geometrically-nearer tab or the About section.
                guard browserEntry == .loadingSeasons, let id else { return }
                focusedSeasonID = id
            }
            // Warm the current season's episode thumbnails as soon as they load, so
            // cards already have their thumbnail when scrolled to rather than
            // visibly fetching it on appear.
            .task(id: stillPrefetchKey) { await prefetchSeasonStills() }
            // Background-warm nearby seasons so switching later is instant. A
            // single-season series has no neighbors, so this is a no-op there.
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
            // The hero holds a local copy of its item, so when a watched/watchlist
            // mutation broadcasts (e.g. from the hero's own Watched button), flip
            // the same flags on `heroItem` in place so the visible hero button
            // reflects the new state immediately.
            //
            // Re-resolve against current episode state. Explicit episode entries
            // keep their target so the same button can mark it unwatched again.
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
                // The rail must stay exactly where the user left it: marking an episode
                // watched from its own card should update that card in place, not
                // scroll the row to a different episode and take focus with it.
                // Marking from the hero has no rail focus to protect, so there the
                // rail still follows.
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
        // Only a genuine open claims Play. Reappearing after a child page must
        // preserve the episode browser's own focus restoration.
        scroll
            .defaultFocus(
                $playFocused,
                SeriesDetailEntryPolicy.claimsHeroPlay(
                    hasOpenedOnce: hasOpenedOnce
                )
            )
            .onAppear { hasOpenedOnce = true }
            .onChange(of: hasChildOnTop) { _, covered in
                // Returning from a pushed page. tvOS hands focus to the hero
                // rather than back to the rail (verified on device: the rail
                // receives no focus event at all), so the rail has to reclaim it
                // for the episode the user actually left from — which it still
                // remembers correctly.
                guard !covered else { return }
                isReclaimingFocus = true
                // Self-clearing. The rail's `onRefocusComplete` is the normal way
                // out, but it only arrives if there is a rail with something to
                // refocus — a show whose episodes haven't loaded, or that was left
                // resting on the hero, never sends it. The latch then stayed true
                // for the life of the page, and because it also gates
                // `.disabled()` on the cast and Related rows, every tile in them
                // stayed visible, focusable and completely inert: pressing a cast
                // member did nothing at all, forever.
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

    /// Whether focus changes arriving now are the system's rather than the
    /// user's — while a child page is on top, or while the rail is reclaiming
    /// focus just after one pops.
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
                        // Watched-state actions follow what Play would run. When
                        // the hero rests on the show, marking watched must not
                        // sweep the entire series.
                        actionItem: playTarget,
                        seriesRecedeModel: recedeModel,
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
                        // Keep the whole hero action row pinned to the top for every
                        // button, not just Play — moving right to Trailer / the "…"
                        // menu / Refresh otherwise lets tvOS's focus-reveal auto-
                        // scroll drift the page down. Same animation as the
                        // Play-regains-focus case below.
                        onHeroActionFocused: {
                            // The second path by which the system's focus moves
                            // reach the hero. Guarded identically: while a child
                            // page is on top this is tvOS re-establishing focus
                            // by geometry, not the user pressing up.
                            guard !ignoresSystemFocusMoves else { return }
                            handleHeroFocus(using: proxy)
                        },
                        // Belt and braces for the recede state. `revealBrowser`
                        // is otherwise driven purely by the season bar's and
                        // rail's "focus entered" edges, and if one of those is
                        // ever skipped, focus sits in the browser while the page
                        // still believes it is resting — leaving the chips, cast
                        // and Related rendered invisible.
                        //
                        // Strictly a CORRECTION, never an initiator: it only
                        // runs while the browser genuinely holds focus. Blur
                        // alone means nothing, because presenting a menu blurs
                        // the action row as well.
                        onHeroActionBlurred: {
                            guard !ignoresSystemFocusMoves,
                                  browserHoldsFocus else { return }
                            revealBrowser(using: proxy)
                        }
                    )
                    // Skips the hero's body when none of its inputs changed. The
                    // page's focus flags (season bar engaged, rail reset token,
                    // focused chip) flip this whole body, and the hero's stored
                    // closures otherwise made it compare unequal every time — so
                    // it rebuilt while masked out behind the episode browser.
                    .equatable()
                    .environment(\.plozzArtworkSourceReady, viewModel.artworkSourceIsReady)
                    .id(Self.topAnchorID)
                    .task(id: viewModel.episodeBadgeEnrichmentKey(for: playTarget)) {
                        guard let target = playTarget else { return }
                        _ = await viewModel.enrichEpisodeBadgesIfNeeded(target)
                    }

                    // The browser and everything beneath it form ONE column that
                    // is pulled up into the hero. Nesting matters: with the
                    // negative padding on the browser alone its height collapsed
                    // to zero, so Cast/Related resumed the flow at the hero's
                    // bottom edge (1080) rather than at the rail's (880) — the
                    // ~200pt void the viewer read as "Related is miles away".
                    VStack(alignment: .leading, spacing: 0) {
                    SeriesEpisodeBrowser(
                        series: series,
                        recedeModel: recedeModel,
                        showsSeasons: showsSeasonEntry || requestAvailability?.hasSeasonRequestContent == true,
                        focusAnchorID: Self.browserFocusAnchorID,
                        seasonContent: {
                            // Keep the season chips + "request seasons" button hidden
                            // while focus is up in the hero; reveal them once the page
                            // scrolls down into the browser. The bar stays in the
                            // hierarchy (masked, not alpha-zero) so pressing down still
                            // lands on the active season chip.
                            //
                            // A native season handoff must make the chips visible
                            // even before the browser reveal has finished.
                            SeriesRecedeReveal(
                                recedeModel: recedeModel,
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
                        // Describe the file PLAY WILL ACTUALLY RUN.
                        //
                        // The old fallback was `playVersions.first`, and the
                        // picker's order is largest-file-first — so with nothing
                        // explicitly selected the panel described an arbitrary
                        // version while Play passed `nil`, meaning "let the server
                        // choose". The two disagreed until the user changed the
                        // version by hand, which is exactly when the override made
                        // them agree again. `nil` now shows the server's own
                        // default, which is what `nil` actually starts.
                        selectedVersion: playVersions.first { $0.id == effectivePlayVersionID }
                            ?? playVersions.first(where: \.isDefault)
                            ?? playTarget.map { MediaVersion.synthesized(from: $0) },
                        leadingInset: PlozzTheme.Metrics.heroLeadingPadding,
                        seriesRecedeModel: recedeModel,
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
                        // A real layout gap, not a transform: it has to be
                        // truthful for the focus engine at both ends. Resting it
                        // parks the extras below the fold (a show with no cast
                        // would otherwise expose its About block over the hero);
                        // browsing it closes up so the first lower row peeks under
                        // the episode rail. Neither the season bar nor the rail
                        // moves, so no reveal scroll is provoked either way.
                        .padding(.top, SeriesEpisodeBrowserLayout.extrasBrowsingGap)
                        // Parallax on top of the column's shared drop.
                        .modifier(SeriesRecedeOffset(
                            recedeModel: recedeModel,
                            restingOffset: SeriesEpisodeBrowserLayout.extrasParallaxDrop
                        ))
                        .id(Self.extrasAnchorID)
                    }
                    }
                    // Keep the browser's settled layout at its fixed stage.
                    .padding(.top, -SeriesEpisodeBrowserLayout.heroOverlap)
                    // The ONE thing that moves for the resting page, and it moves
                    // the browser, Cast and Related as a single body — they are
                    // one column and must travel as one. Native focus can still
                    // request a reveal of these moving controls, so the outer
                    // scroll guard owns the page during this animation.
                    // Read in a leaf modifier: a hero↔browser recede then
                    // re-evaluates only this offset, never the page or its rail.
                    .modifier(SeriesRecedeOffset(
                        recedeModel: recedeModel,
                        restingOffset: SeriesEpisodeBrowserLayout.browserRestDrop
                    ))
                }
                .frame(minHeight: SeriesEpisodeBrowserLayout.screenHeightReference, alignment: .topLeading)
                .padding(.bottom, showsLowerDetailContent ? PlozzTheme.Metrics.screenVerticalPadding : 0)
                // Cap the whole scroll column to the proposed (safe viewport)
                // width. The hero backdrop still bleeds edge-to-edge via its own
                // `.ignoresSafeArea`, but its layout footprint — and any over-wide
                // row below (e.g. a long tags strip) — can no longer inflate the
                // column past the viewport, which is what let tvOS pan the page
                // sideways and shove focus off the left edge.
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .mdbListDetailRatings(for: series, spoilers: spoilerSettings)
            // The scroll view can focus a synthetic filler even while its real
            // controls are gated. Do not let early Down scroll through that gap.
            .scrollDisabled(holdsHeroFocusDuringEntrance)
            // Keep the page pinned to the top on first load. The Play button is
            // bottom-anchored in the full-screen hero, so when initial focus
            // lands on it tvOS auto-scrolls to frame it "comfortably", nudging
            // the backdrop top off screen. Snap back to the hero top so focus
            // stays on Play without the page appearing scrolled down; moving
            // down to the seasons scrolls normally from there.
            // Snap back to the hero top whenever Play regains focus (e.g. moving
            // "up" from the seasons), animated so the page glides up smoothly
            // rather than jumping instantly.
            .onChange(of: playFocused) { _, focused in
                // tvOS re-establishes focus by geometry whenever the stack
                // changes, landing on the topmost control — Play. While a child
                // page is on top that is the system moving focus, not the user
                // pressing up out of the browser, and acting on it collapsed the
                // browser (hiding the cast) as the child was pushed.
                guard !ignoresSystemFocusMoves else { return }
                if focused {
                    handleHeroFocus(using: proxy)
                }
            }
            // THE recede driver — byte-for-byte Home's mechanism, and the reason
            // the "hybrid" state is now structurally impossible.
            //
            // Every earlier attempt drove the recede off FOCUS events ("focus
            // entered the browser → recede"). Focus and scroll offset are two
            // independent quantities on tvOS, so they could disagree: pressing UP
            // quickly out of the episode rail lands focus on the season bar, but
            // the focus engine's own reveal scrolls the page much further than
            // that (it anticipates the move toward the top), dragging the hero
            // back into view while `isReceded` was still true. Result: full hero
            // artwork sharing the screen with a receded layout.
            //
            // Reading the recede FROM the scroll offset makes the two quantities
            // one quantity. However far tvOS decides to scroll — slow, fast, or
            // overshooting — the hero's state is a pure function of where the page
            // actually is, so the visuals can never contradict the geometry. We
            // never fight the focus engine; we follow it.
            //
            // Note this only flips on the threshold CROSSING, not per scroll
            // frame, so it costs one state write per transition rather than
            // invalidating the page dozens of times a second.
            // The page must NOT drive the recede any more.
            //
            // Reading it from `contentOffset` was correct while the browser
            // depended on the page scrolling to bring the episode rail on screen.
            // Now the receded stage is fully visible at offset 0, so the page
            // legitimately never moves during the hero↔browser transition and a
            // scroll-derived flag would be stuck at `false` forever. The recede is
            // driven by focus entering the browser instead — which is safe here
            // precisely *because* no scroll happens: the two quantities that used
            // to disagree can no longer both change.
            // Freeze the PAGE while focus lives inside the browser.
            //
            // This is the rule that makes the transition deterministic: moving
            // between Seasons and Episodes must never move the page. tvOS's focus
            // engine otherwise runs its own reveal scroll on every such move, and
            // that reveal deliberately overshoots to "anticipate" where focus is
            // heading — pressing UP from a card to the season bar would sail the
            // page all the way back toward the hero even though focus stopped at
            // Season 1. No amount of animation tuning could fix that, because the
            // page was being moved by something we didn't control.
            //
            // `scrollDisabled` turns off the underlying scroll view's
            // focus-driven scrolling, so within the browser the page simply
            // cannot move. Programmatic `scrollTo` still works, which is how the
            // two deliberate exits (up to the hero, down to the cast) own their
            // own animated transitions.
            .task {
                try? await Task.sleep(nanoseconds: 50_000_000)
                proxy.scrollTo(Self.topAnchorID, anchor: .top)
            }
        }
    }

    /// Focus returning to a hero button scrolls the page back to the top, exactly
    /// like Home's `onFocusGained`.
    ///
    /// The recede is cleared HERE, inside the same `withAnimation` as the scroll,
    /// so the hero content travels back down **in parallel with** the return
    /// scroll. Leaving it to the scroll observer alone means the un-recede can't
    /// even start until the page has already scrolled back under the threshold —
    /// which stacks scroll-time + un-recede-time and reads as the page catching
    /// and then animating the hero down as a second, separate motion. The
    /// observer still runs as a backstop for every other way the page can move
    /// (notably the focus engine's own reveal scrolls), which is what keeps the
    /// state and the geometry from ever disagreeing.
    ///
    /// The explicit scroll is needed because the focus engine won't do it for us:
    /// the hero buttons stay focusable (never hidden) while transformed
    /// off-screen, so from the engine's point of view they are already "revealed"
    /// and it sees no reason to move the page.
    /// Focus has entered the season bar or the episode rail. Every moving part —
    /// browser drop, hero content lift, backdrop parallax, logo fade — is a
    /// render-only transform, so the state change is the whole visual transition.
    ///
    /// The `scrollTo` covers the one case where the page legitimately *is*
    /// scrolled: arriving from Cast/Related below. Those rows live past the fold,
    /// so focus down there leaves the page some hundreds of points down, and
    /// tvOS's reveal on the way back up only scrolls the minimum needed — parking
    /// the episode rail against the top edge with the hero nowhere in sight.
    /// Returning the page to 0 whenever focus lands in the browser gives the
    /// browser exactly one resting position no matter which direction it was
    /// entered from.
    ///
    /// Coming down from the hero the page is already at 0, so this is a no-op,
    /// and Season → Episode moves cost nothing either.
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
            recedeModel.isReceded = true
            proxy.scrollTo(Self.topAnchorID, anchor: .top)
        } completion: {
            guard generation == browserPresentationGeneration, recedeModel.isReceded else { return }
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
            recedeModel.isReceded = false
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
                    .modifier(SeriesRecedeFocusable(recedeModel: recedeModel, browserHoldsFocus: browserHoldsFocus))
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
                // Preserve the original season rail geometry from 2593bfa4:
                // selected seasons are measured in this viewport and minimally
                // revealed to its trailing edge. Wrapping this in the accessory
                // HStack changed that geometry and regressed long-show entry.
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
        let shouldReveal = !browserHoldsFocus || !recedeModel.isReceded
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
                    // (No trailing spacer: we no longer leading-align chips, so the
                    // last chip should sit at the natural right edge — the phantom
                    // full-viewport spacer used to be what let an already-visible bar
                    // be shifted at all.)
                }
                .padding(
                    .trailing,
                    hasRequestAccessory
                        ? PlozzTheme.Metrics.screenPadding + SeriesEpisodeBrowserLayout.seasonRequestFadeWidth
                        : PlozzTheme.Metrics.screenPadding
                )
                .padding(.leading, PlozzTheme.Metrics.heroLeadingPadding)
                // Headroom for the focused chip's lift so it is never clipped.
                .padding(.vertical, 12)
            }
            // Anchor a coordinate space to the scroll VIEWPORT so each season chip's
            // frame reflects the live scroll offset — the visible region is exactly
            // `0...seasonBarViewportWidth`. Attached to the raw ScrollView (before the
            // leading inset below) so `minX == 0` at the keyline and the measured width
            // is the true scroll viewport width.
            .coordinateSpace(name: Self.seasonBarSpace)
            // Measure the scroll viewport's own width (before the external leading
            // inset) — the right edge of the visible region in `seasonBarSpace`.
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
            // Collect the pending target's frame (published by `seasonChip`) so the
            // reveal can tell whether it is already fully visible and, if not, which
            // edge it is clipped past.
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
                // Deliberately *don't* move the hero to the season: focusing the tab bar
                // keeps the page on the episode you were last viewing, so going up and
                // back down stays anchored to that episode rather than the season.
            }
            // Reveal the active season chip ONLY when it is actually off-screen, and
            // then MINIMALLY — flush to whichever edge it was clipped past — rather
            // than leading-aligning it under the Play button (see
            // `fulfilSeasonRevealIfPending`). Armed on arrival and on an external
            // re-selection (e.g. a cross-server switch); consumed once geometry is
            // measured. We deliberately do NOT re-anchor when focus merely leaves the
            // bar, and never while `seasonBarEngaged` (so it can't fight tvOS while the
            // user is navigating the bar) — once the user has scrolled the bar it
            // stays where they left it.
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
            // Frames and viewport width settle a layout pass after the bar appears, so
            // run the (idempotent, one-shot) reveal as soon as real measurements exist.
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
        // Before the active season receives focus, remove this geometrically-near
        // trailing control so DOWN from the hero cannot skip the active season.
        .modifier(SeriesRecedeEnabled(
            recedeModel: recedeModel,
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

    /// Reveals the active season chip **only when it is actually off-screen**, and
    /// then **minimally** — flush to whichever edge it was clipped past — rather than
    /// leading-aligning it under the Play button. A no-op when the chip is already
    /// fully visible (e.g. a 2–3 season bar that all fits). One-shot per arm via
    /// `pendingSeasonReveal`, and only ever runs once real geometry is measured, so it
    /// can neither prematurely leading-align nor loop on its own animated scroll.
    ///
    /// A genuinely off-screen active season (e.g. Season 12 on a long show) is still
    /// brought into view; it stays reachable by a down-press from Play via the season
    /// bar's disabled-others gate + `.focusSection()`, not by leading-alignment.
    private func fulfilSeasonRevealIfPending(using proxy: ScrollViewProxy) {
        guard pendingSeasonReveal, !seasonBarEngaged else { return }
        guard let id = activeSeasonID else { return }
        // Wait until both the viewport and the target chip have been measured.
        guard seasonBarViewportWidth > 0, let frame = seasonChipFrames[id] else { return }

        // We have geometry — consume the arm (whether or not we end up scrolling).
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

    /// A single season tab. It reads as text-only until focused or active, then
    /// lifts into a Liquid-glass pill (matching the Strozz player controls). The
    /// style is applied unconditionally so selection never changes the tab's
    /// identity — that is what keeps left/right focus moving between tabs.
    private func seasonChip(_ season: MediaItem, activeID: String?) -> some View {
        let isSelected = activeID == season.id
        // The chip focus can land on while *entering* the bar: the active season,
        // falling back to the first one before a selection settles, so the bar is
        // never momentarily unfocusable during initial load. The recede half of
        // the gate is read by `SeriesRecedeEnabled`, not here.
        let isEligible = seasonBarEngaged || season.id == activeID
        return SeasonWatchStateMenu(for: season) {
            select(season)
        } label: {
            Text(season.title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(PlozzSeasonTabStyle(isSelected: isSelected))
        // No system focus ring — the pill + scale is the focus treatment.
        .focusEffectDisabled()
        .focused($focusedSeasonID, equals: season.id)
        // Stable scroll target so the season bar can programmatically scroll the
        // active chip into view (see `fulfilSeasonRevealIfPending`).
        .id(season.id)
        // Measure only the pending reveal target. Once the one-shot decision is
        // consumed, no chip publishes live scroll frames, so horizontal movement
        // cannot invalidate the full series page on every animation frame.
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
        // Remove non-active seasons from the focus system until the bar is engaged,
        // so directional entry can only ever land on the active season (no snap).
        .modifier(SeriesRecedeEnabled(
            recedeModel: recedeModel, browserHoldsFocus: browserHoldsFocus, isEligible: isEligible
        ))
    }

    /// Selects `season`: marks it active and kicks off (cached) episode loading
    /// so the rail and Play target are ready as focus settles on the tab.
    private func select(_ season: MediaItem, explicit: Bool = true) {
        if explicit { hasExplicitSeasonSelection = true }
        selectedSeasonID = season.id
        viewModel.setActiveSeason(season.id)
        Task {
            await viewModel.loadEpisodes(for: season.id)
            updateRailTarget()
        }
    }

    /// Re-points the rail's stable entry target (`railTargetID`) at a discrete
    /// moment — open, season change, or a cross-server switch. Prefers the fronted
    /// episode when it lives in the current season pool (a tapped/switched-to
    /// episode), else the season's next-up. Deliberately NOT called as focus moves
    /// through the rail, so browsing never changes `defaultFocusID` (which would
    /// re-arm the rail gate and make scrolling janky).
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
        // Owned episodes first, then the season's not-yet-aired ones so a viewer can
        // see (and read about) the rest of the run without leaving the page.
        let library = currentEpisodes
        let episodes = library + upcomingPlaceholders
        // The episode focus should land on when entering the rail / where it
        // pre-scrolls. We use the STABLE `railTargetID` (updated only on open,
        // season change, or a cross-server switch) rather than the live
        // `heroItem`/`playTarget`, which change as the user browses cards — keying
        // the rail's default focus on that re-armed its entry gate every card and
        // made scrolling snap back. On a normal open this still resolves to the
        // originally-targeted episode / next-up; after an in-place switch it is
        // re-pointed to the preserved episode on the new server (new per-server id).
        // MediaRowView re-scrolls via .onChange(of: defaultFocusID) when it changes.
        // The episode array is published before `resolveRestingHero` resumes and
        // stores `railTargetID`. On a huge single season that one actor turn used
        // to render episodes 1–50, then replace the window with the target-centered
        // 50 when the id arrived — the apparent post-arrival "renegotiation".
        // Resolve the same fallback synchronously from the final episode pool so
        // the rail's very first frame already uses its permanent target.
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
                // Returning through a different lower-row column must not replace
                // the browsed episode with the geometrically nearest card.
                isActive: browserEntry == .hero || seasonBarEngaged || !browserHoldsFocus,
                isEnabled: !holdsHeroFocusDuringEntrance,
                onPlaceholderFocus: {
                    // Entering a loading slot is not an explicit choice of a
                    // season. Let the arriving resume answer select the right one.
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
                // An unaired episode has nothing to play and no page worth opening,
                // so selecting it is deliberately inert — it stays focusable purely
                // so the rest of the run can be browsed and read.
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
        seasonBarEngaged = false
        browserHoldsFocus = false
    }

    private func enterEpisodeBrowser(isPlaceholder: Bool, onFocusEntered: () -> Void) {
        guard !ignoresSystemFocusMoves else { return }
        let shouldReveal = !browserHoldsFocus || !recedeModel.isReceded
        seasonBarEngaged = false
        browserEntry = .browser
        browserHoldsFocus = true
        if !isPlaceholder { hasUserDirectedFocus = true }
        if browserPresentationSettled && recedeModel.isReceded {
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

    /// The ids of seasons that come before the one whose rail is showing, so
    /// "mark watched up to here" can also clear every earlier season in full.
    private var precedingSeasonIDs: [String] {
        guard let id = selectedSeasonID,
              let current = seasons.first(where: { $0.id == id }),
              let currentNumber = current.seasonNumber else { return [] }
        return seasons
            .filter { ($0.seasonNumber ?? .max) < currentNumber }
            .map(\.id)
    }

    /// Identifies the currently-loaded episode set for the still prefetch task, so
    /// it fires once the selected season's episodes arrive and again when the
    /// season changes — but not on every unrelated re-render.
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

    /// Warms the **currently selected** season so its episode thumbnails are
    /// synchronously seedable on first render (no gray placeholder flash). Runs
    /// whenever the selected season's episodes arrive or change.
    private func prefetchSeasonStills() async {
        if let id = selectedSeasonID {
            await warmSeason(id)
        } else {
            await warmEpisodeThumbnails(currentEpisodes, speculative: false)
        }
    }

    /// Keeps nearby lists warming independently of slow artwork, so selecting
    /// the next season never waits for the previous neighbor's thumbnails.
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

    /// Episodes the rail should show: the selected season's loaded episodes, or
    /// the series' loose episodes when there are no season containers.
    private var currentEpisodes: [MediaItem] {
        // Reads ONLY the selected season's state: a neighbouring prewarm writes
        // its own `SeasonEpisodesState` and never invalidates this page.
        if let id = selectedSeasonID, let episodes = viewModel.episodes(for: id) {
            return episodes
        }
        return seasons.isEmpty ? stampedLooseEpisodes : []
    }

    /// The selected season's episodes from a live fetch; `nil` while only the
    /// bounded snapshot (or nothing) is known.
    private var liveCurrentEpisodes: [MediaItem]? {
        if let id = selectedSeasonID { return viewModel.liveEpisodes(for: id) }
        return seasons.isEmpty ? stampedLooseEpisodes : nil
    }

    /// The selected season's unaired episodes, as non-playable rail entries.
    ///
    /// MEMOIZED, because this *builds `MediaItem` values* — and it was a plain
    /// computed property, so it did so on every body evaluation, then fed an
    /// array concatenation that copied the whole rail's items again. This view
    /// re-evaluates on every episode focus change, which is where Instruments
    /// found the app-update phase blowing the entire 16.7 ms frame budget on its
    /// own (`initializeWithCopy for MediaItem` and array-buffer growth were among
    /// the few symbolicated hot frames).
    ///
    /// Safe to key on counts rather than contents: placeholders describe UNAIRED
    /// episodes, which are derived from the schedule and the owned episodes'
    /// numbering. They carry no watched state or badges, so the in-place
    /// mutations that do change owned episodes cannot change these.
    private var upcomingPlaceholders: [MediaItem] {
        guard let schedule = viewModel.state.value?.upcomingSchedule,
              !schedule.upcomingEpisodes.isEmpty else { return [] }
        let seasonNumber = selectedSeasonID
            .flatMap { id in seasons.first { $0.id == id } }?
            .seasonNumber
        let owned = currentEpisodes
        return placeholderCache.placeholders(
            seasonNumber: seasonNumber,
            seriesID: series.id,
            ownedCount: owned.count,
            scheduleCount: schedule.upcomingEpisodes.count
        ) {
            SeriesUpcoming.placeholders(
                for: seasonNumber,
                seriesID: series.id,
                seriesTitle: series.title,
                ownedEpisodes: owned,
                schedule: schedule.upcomingEpisodes,
                seriesArtwork: series
            )
        }
    }

    /// The hero's air-schedule line, e.g. "New episodes Fridays".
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


    /// Header for the episode rail. A selected season's name is already shown on
    /// its tab/chip above the rail, so the rail itself stays unlabelled to avoid
    /// repeating it. The flat "loose episodes" case (no season tabs) keeps an
    /// "Episodes" header since nothing else names it.
    /// `nil` hides the rail heading — clearer than the empty string this used to
    /// return, now that MediaRowView takes an Optional.
    private var railTitle: Text? {
        if selectedSeasonID != nil { return nil }
        return seasons.isEmpty ? Text("Episodes") : nil
    }

    /// The episode the hero's Play button acts on: the focused episode itself, or
    /// the "next up" episode of the current season. `nil` hides the button.
    /// The hero "…" menu's server-select handler for a series, or `nil` when the
    /// show lives on a single server (no picker) or no switch handler is wired.
    /// Picking a *different* server switches the page to that server's copy IN
    /// PLACE (reloading its seasons/episodes) without navigating, so the back stack
    /// never grows; re-picking the current server is a no-op. Before switching it
    /// captures the fronted episode's season+episode NUMBER so the new server lands
    /// on the SAME episode rather than its own next-up.
    private var serverPickerAction: ((String) -> Void)? {
        guard let onSelectServer,
              Set(viewModel.sources.map(\.accountID)).count > 1 else { return nil }
        return { accountID in
            guard accountID != series.sourceAccountID,
                  let source = viewModel.sources.first(where: { $0.accountID == accountID })
            else { return }
            playbackPreparation.invalidate()
            // Preserve the selected episode by number across provider-specific IDs.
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

    /// The play-target episode's selectable versions (qualities/editions on the
    /// current server). Empty or single-entry hides the "…" Version section, so it
    /// only appears when an episode genuinely has more than one file — matching the
    /// movie behaviour.
    private var playVersions: [MediaVersion] {
        guard let target = playTarget else { return [] }
        return DetailPlaybackSelection.versions(
            for: target, sources: target.sources, activeAccountID: target.sourceAccountID
        )
    }

    /// Applies to the WHOLE SHOW, not just this episode.
    ///
    /// `versionPreferenceKey` is `seriesID ?? id`, so an episode writes its
    /// series' key: picking the 4K cut on episode 3 is how a viewer says "play
    /// this show in 4K", and every later episode matches the same shape.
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

    /// The server-picker list with same-account duplicates collapsed (one entry
    /// per distinct account). Matches the movie/`ItemDetailView` behaviour so a
    /// rare same-server duplicate series doesn't render two identical "Server"
    /// rows in the picker.
    private var distinctServerChoices: [MediaSourceRef] {
        var seen = Set<String>()
        var result: [MediaSourceRef] = []
        for source in viewModel.sources where seen.insert(source.accountID).inserted {
            result.append(source)
        }
        return result
    }

    /// The effective version id the Version section checkmarks and `Play` targets:
    /// the in-session override when it's still valid for this episode, else the
    /// device-recommended pick.
    private var effectivePlayVersionID: String? {
        guard let target = playTarget else { return nil }
        // The same resolver the movie page uses, so both honour an explicit
        // choice the same way — and so an episode can inherit the shape chosen
        // on a sibling episode.
        return DetailPlaybackSelection.preferredVersionID(
            for: target,
            versions: playVersions,
            versionOverride: versionOverride,
            preferences: versionPreferences,
            capabilities: capabilities
        )
    }

    /// The technical facts of the file Play would actually run.
    ///
    /// Replaces a peak-across-loaded-episodes summary, which claimed things we
    /// cannot know and changed under the user: only the opening season is loaded
    /// when the page appears, so a show with a 1080p S1 and a 4K S2 read "1080p"
    /// and then flipped to "4K" ~2.5s later as neighbouring seasons warmed. Worse,
    /// it could promise 4K above a Play button that starts a 1080p file.
    ///
    /// Empty until the play target's media info is known — showing nothing beats
    /// showing the wrong thing, the same reasoning the version branch in
    /// `DetailHeroView.featureBadges` already applies.
    private var playTargetTechnicalBadges: [MediaBadge] {
        playTarget?.technicalBadges ?? []
    }

    private var playTarget: MediaItem? {
        if heroItem.kind == .episode { return viewModel.episodeWithEnrichedBadges(heroItem) }
        // Require live episodes for automatic Play selection: the restored
        // snapshot is bounded, so an unwatched episode past its cap would be
        // missing and the wrong episode would play.
        guard let liveEpisodes = liveCurrentEpisodes else { return nil }
        // The selection is the show — either nothing is watched or all of it is. Both
        // mean "start from the beginning", so offer the first episode rather than
        // `nextUp`, which returns the *finale* once everything is played.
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

    /// Picks the season to open on first appearance and preloads it. Every entry
    /// point funnels through here: the single, shared resolver `resolvedInitialSeasonID()`
    /// decides which season to land on (explicit hint → else the season you're
    /// actually watching → else the first), so a plain series open no longer
    /// defaults to Season 1 when you're mid-series. When targeting a tapped episode,
    /// swaps the hero to the richer loaded copy of that episode once its season's
    /// episodes are available.
    private func prepareInitialSeason() async {
        // After an in-place cross-server switch, re-front the same S·E episode on
        // the new server (its seasons just loaded under us). Matched by NUMBER
        // because per-server ids differ. Takes priority over the open-time target.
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
        // No seasons at all (a flat "loose episode" show): just front any target
        // episode and let the loose-episode rail show.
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

    /// Re-selects the season with `target`'s number on the freshly-switched server
    /// and fronts the matching episode, so an in-place server switch keeps the
    /// user on the same episode. Matching is scoped to the resolved season and
    /// done by `episodeNumber` (with a positional fallback) so it still works when
    /// the new server's episodes don't all carry a `seasonNumber`. When the new
    /// server lacks that episode entirely it falls back to the season's next-up,
    /// and ultimately to the series hero — never leaving the *old* server's
    /// episode fronted (which would mismatch the now-active server). Does not
    /// touch `playFocused`, so focus stays on the "…" menu.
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

    /// **The single source of truth for which season the page opens on**, shared by
    /// *every* entry point (they all reach this via `prepareInitialSeason`). The
    /// entry points only differ in which hint they hand `SeriesDetailView`:
    ///
    ///   • More Info for a carousel **episode** → `initialEpisode`;
    ///   • a tapped **season** card / "Go to Season" → `SeasonContextRoute` /
    ///     `viewModel.preselectedSeasonID` → `initialSeasonID`;
    ///   • ordinary series or episode browsing → current provider resume, no explicit hint.
    ///
    /// Resolution order, most-specific first:
    ///   1. an already-settled selection (e.g. after a season-tab focus);
    ///   2. an explicit `initialSeasonID` (tapped season / "Go to Season");
    ///   3. a tapped episode's own season — by id, or across servers by NUMBER
    ///      (per-server season ids differ);
    ///   4. **no hint:** the season the user is actually *watching* — first
    ///      in-progress, else first unwatched, else last — from the seasons' own
    ///      played state (carried by BOTH Jellyfin and Plex). This is what stops a
    ///      mid-series show from wrongly opening on Season 1.
    ///   5. ultimately the first season (a brand-new, fully-unwatched show).
    ///
    /// Returns `nil` only when there are no season containers at all (a flat
    /// loose-episode show).
    /// Dumps the watch state the season decision is actually made from.
    ///
    /// The page picks its opening season by asking the season containers which one
    /// the viewer is on, and that answer is only as good as what each backend puts
    /// on a season — where the three disagree sharply. A season whose only
    /// progress is a part-watched episode reports no completed children on either
    /// Jellyfin or Plex, so it can look untouched while an earlier season with
    /// finished episodes looks "in progress". When the page opens somewhere
    /// surprising this is the difference between reading the evidence and guessing
    /// at it.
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

    /// Settles what the hero describes, once the episodes it needs are loaded.
    ///
    /// The hero is the subject of the Play button, so it follows **watch state**,
    /// not focus: the episode to resume when there is one, the show itself when
    /// there is not — either because nothing has been watched, or because all of
    /// it has and the pointer is stale.
    ///
    /// Explicit episode entry from a carousel slide outranks that resume point.
    ///
    /// Only ever resolves from an **authoritative** pool. A failed fetch caches an
    /// empty list, and acting on that would pin the show fallback with no playable
    /// target until the page was closed.
    @MainActor
    /// - Parameter repointsRail: Whether the rail's stable entry target should
    ///   follow the newly-resolved hero. True at the discrete moments the rail is
    ///   allowed to move (open, season change, server switch); FALSE for a live
    ///   correction such as a watched mutation, because `railTargetID` feeds
    ///   `MediaRowView`'s `defaultFocusID` — changing it re-scrolls and refocuses
    ///   the rail, which yanks it out from under someone who is browsing it.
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

/// The series detail episode rail.
///
/// Renders the season's episodes in full, deliberately. An earlier version
/// windowed a long season to ~50 cards around the focus target and grew that
/// range as focus neared an edge — and every one of those growth steps was a
/// focus bug, because expanding the LEADING side prepends cards to the
/// `LazyHStack`. That shifts the content sideways and recycles the focused card,
/// so tvOS re-establishes focus by geometry: measured on device jumping ~36
/// episodes at a time while holding LEFT, and landing on episode 25 when opening
/// on 118. Collapsing the growth into a single step didn't help — one shift
/// steals focus just as thoroughly as five.
///
/// Windowing bought nothing to pay for that. `MediaRowView` scrolls a
/// `LazyHStack`, which only ever builds the cards actually on screen; passing it
/// 323 items rather than 50 costs three dictionary inserts per extra item at
/// init and nothing per frame. The array is now constant for the whole browse,
/// which is the property that makes focus stable.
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
        // Equatable episode cards retain their action when only the surrounding rail changes.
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

/// Per-view memo for the rail's unaired-episode placeholders.
///
/// A plain reference type, not `@Observable`: filling the cache must never
/// invalidate anything. It only exists so repeated body evaluations of the same
/// season stop rebuilding `MediaItem` values from scratch.
private final class SeriesPlaceholderCache {
    private struct Key: Hashable {
        let seasonNumber: Int?
        let seriesID: String
        let ownedCount: Int
        let scheduleCount: Int
    }

    private var key: Key?
    private var value: [MediaItem] = []

    func placeholders(
        seasonNumber: Int?,
        seriesID: String,
        ownedCount: Int,
        scheduleCount: Int,
        build: () -> [MediaItem]
    ) -> [MediaItem] {
        let candidate = Key(
            seasonNumber: seasonNumber,
            seriesID: seriesID,
            ownedCount: ownedCount,
            scheduleCount: scheduleCount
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
            // A fixed request control owns the trailing edge: contain the tabs and
            // soften that boundary so labels never render beneath the accessory.
            content
                // Let a focused chip's scale and halo render outside the scroll
                // viewport. Clipping to the viewport shaved the left edge off
                // Season 1 whenever the reveal parked it flush against the
                // leading bound — and there is a wide empty gutter there, so
                // nothing was gained by cutting it.
                .scrollClipDisabled()
                .mask {
                    HStack(spacing: 0) {
                        // The leading fade lives entirely in the overflow
                        // region, OUTSIDE the viewport. Inside it, it dissolved
                        // the first chip at the hero keyline even when the bar
                        // had not been scrolled at all.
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
                    // The mask is what still bounds the bar, so it has to be
                    // grown by the same overflow the scroll view now permits —
                    // otherwise it simply becomes the new clipper. The trailing
                    // edge stays put: the accessory owns it.
                    .padding(.leading, -SeriesEpisodeBrowserLayout.seasonBarFocusOverflow)
                    .padding(.vertical, -SeriesEpisodeBrowserLayout.seasonBarFocusOverflow)
                }
        } else {
            content
                .scrollClipDisabled()
        }
    }
}

/// The one season-request menu used by both a playable series' fixed "+ Seasons"
/// accessory and a wholly absent discovery series' hero action.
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

    /// Unit-point anchor that leaves `clearance` between the revealed chip and
    /// the viewport edge. tvOS applies the same comfort margin when focus lands;
    /// pre-positioning with it prevents a second focus-driven scroll.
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

/// Collects the pending season chip's frame (in the season bar's viewport
/// coordinate space) so `SeriesDetailView` can decide whether it is already
/// fully visible — and, if not, which edge it is clipped past for a minimal reveal.
private struct SeasonChipFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Reads the recede state in its own body, so a hero↔browser recede
/// re-evaluates this offset alone rather than `SeriesDetailView` and its rail.
struct SeriesRecedeOffset: ViewModifier {
    let recedeModel: SeriesHeroRecedeModel
    let restingOffset: CGFloat

    func body(content: Content) -> some View {
        content.offset(y: recedeModel.isReceded ? 0 : restingOffset)
    }
}

/// `.focusable` gate for browser controls that may take focus once the
/// browser holds it or the hero has receded. Leaf-isolated like
/// ``SeriesRecedeOffset``.
struct SeriesRecedeFocusable: ViewModifier {
    let recedeModel: SeriesHeroRecedeModel
    let browserHoldsFocus: Bool

    func body(content: Content) -> some View {
        content.focusable(browserHoldsFocus || recedeModel.isReceded)
    }
}

/// `.disabled` gate for browser controls: enabled only when `isEligible` and
/// the browser holds focus or the hero has receded.
struct SeriesRecedeEnabled: ViewModifier {
    let recedeModel: SeriesHeroRecedeModel
    let browserHoldsFocus: Bool
    var isEligible: Bool = true

    func body(content: Content) -> some View {
        content.disabled(!(isEligible && (browserHoldsFocus || recedeModel.isReceded)))
    }
}

#if os(tvOS)
/// Unlocks navigation as soon as the entrance reaches `.controls` when the
/// selected season's episodes are ready (a cached revisit or a fast load).
/// The browser starts revealing with that unlock; the other stages keep playing. See
/// ``TVDetailEntranceSession/releaseNavigation()``. Observes the session in its
/// own body so stage changes never re-run the page.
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
