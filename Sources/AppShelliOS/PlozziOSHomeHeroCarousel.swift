#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import HeroUI
import MetadataKit
import SwiftUI
import UIKit

struct PlozziOSHomeHeroCarousel: View {
    @Namespace private var artworkZoom
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozziOSHeroContainerHeight) private var heroContainerHeight
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    @Environment(\.scenePhase) private var scenePhase
    @Environment(HeroTrailerController.self) private var trailerController
    @State var selectedItemID: String? = nil
    @State private var untouchedSlide = HeroUntouchedSlide()
    /// Enrichment or another server can give the same title a different copy ID.
    @State private var seatedHeroIdentity: String?
    @State private var dwellStart = Date()
    /// The gauge and countdown share dwellStart. Exclude trailer time even across task restarts.
    @State private var dwellTrailerSeconds = 0.0
    @State private var trailerDwellPauseStart: Date?
    @State private var pointerActivity = HeroPointerActivity()
    /// Selection and the dwell clock can update on different passes.
    @State private var dwellItemID: String?
    @State private var dragOffset: CGFloat = 0
    /// Lock the target so a slight reversal cannot swap the incoming artwork mid-swipe.
    private struct SwipeTarget {
        let id: String
        let forward: Bool
    }
    @State private var swipeTarget: SwipeTarget?
    private enum Settlement { case advance, returnToCurrent }
    @State private var settlement: Settlement?
    private var transitionInProgress: Bool { settlement != nil }
    private var transitionTargetID: String? { settlement == .advance ? swipeTarget?.id : nil }
    @State private var rootItems: [String: HeroResolutionCacheEntry] = [:]
    @State private var playTargets: [String: HeroResolutionCacheEntry] = [:]
    @State private var foregroundVisible = true
    @State private var stageWidth: CGFloat = 1

    let items: [MediaItem]
    let autoAdvance: Bool
    let autoAdvanceSeconds: Int
    let onPlay: (MediaItem) -> Void
    var isRequesting: Bool = false
    var requestReadiness: (MediaItem) -> PlozziOSHeroRequest.Readiness = { _ in .ready }
    var requestStatus: (MediaItem) -> MediaAvailabilityStatus? = { _ in nil }
    var onRequest: ((MediaItem) -> Void)?
    var onOpenSeasonRequests: ((MediaItem) -> Void)?
    var seasonRequestState: (MediaItem) -> SeasonRequestState? = { _ in nil }
    var seasonRefreshFailed: (MediaItem) -> Bool = { _ in false }
    var onRefreshSeasonRequests: ((MediaItem) async -> Bool)?
    var onPinnedItemsChanged: (Set<String>) -> Void = { _ in }
    var onItemExposed: (MediaItem) -> Void = { _ in }
    var exposureScopeID: ObjectIdentifier?
    var identityIndexRevision = 0
    var isFrontmost = true
    let pullModel: PlozziOSHomeHeroPullModel

    @State private var schedules = HeroScheduleLines()
    @State private var detailOpenTrigger = 0
    @State private var unresolvedPlayTargetIDs: Set<String> = []

    private var isTrailerShowingSelected: Bool {
        selectedItemID.map { trailerController.isShowing($0) } ?? false
    }

    private var isTrackingTrailerDwellPause: Bool {
        autoAdvance && isActive && !pointerActivity.isPaused && isTrailerShowingSelected
    }

    private var isAutoAdvancePaused: Bool {
        pointerActivity.isPaused || isTrailerShowingSelected
    }

    private func resetDwell(for itemID: String?, at now: Date = .now) {
        dwellStart = now
        dwellItemID = itemID
        dwellTrailerSeconds = 0
        trailerDwellPauseStart = nil
        pointerActivity.resetSlide(at: now)
    }

    var body: some View {
        let style: HeroArtworkStyle = horizontalSizeClass == .compact
            ? .compactPortrait
            : .landscape
        let heroHeight = PlozziOSHeroMetrics.height(
            style: style,
            surfaceRole: .home,
            dynamicTypeSize: dynamicTypeSize,
            containerHeight: heroContainerHeight,
            isRunningOnMac: isRunningOnMac,
            usesVerticalToolbar: usesVerticalToolbar
        )
        let extendsArtwork = PlozziOSHeroMetrics.extendsArtwork(
            style: style,
            surfaceRole: .home
        )
        GeometryReader { proxy in
            let swipeDistance = max(proxy.size.width, 1)
            let progress = min(abs(dragOffset) / swipeDistance, 1)
            let slide = HomeHeroMotion.offsets(width: proxy.size.width, progress: progress, forward: swipeTarget?.forward == true)
            ZStack {
                if let currentItem {
                    let zoomSource = MediaArtworkZoomSource(id: currentItem.stablePresentationID, namespace: artworkZoom)
                    PlozziOSPullResponsiveHomeBackdrop(
                        model: pullModel,
                        style: style,
                        heroHeight: heroHeight,
                        zoomSource: zoomSource,
                        extendsArtwork: extendsArtwork,
                        scrimHeightScale: appModel.settings.hero.settings.textSize.scrimHeightScale(
                            logoSize: appModel.settings.hero.settings.logoSize,
                            descriptionLines: 2
                        )
                    ) { pullScale in
                        ZStack {
                            if let dragTargetItem {
                                let _ = HeroArtDiagnostics.emitOnce(
                                    stage: "slide-layers",
                                    key: "\(currentItem.id)|\(dragTargetItem.id)"
                                ) {
                                    // A missing outgoing image exposes the fully opaque incoming layer underneath.
                                    "slide LAYERS under=\(dragTargetItem.title) "
                                    + "over=\(currentItem.title) "
                                    + "underResident=\(backdropIsResident(dragTargetItem)) "
                                    + "overResident=\(backdropIsResident(currentItem))"
                                }
                                PlozziOSHomeStaticBackdrop(
                                    item: dragTargetItem,
                                    style: style,
                                    height: heroHeight,
                                    contentOffsetX: slide.incoming,
                                    showsTrailer: false,
                                    usesSlidingArtwork: true,
                                    ancestorScale: pullScale,
                                    extendsArtwork: extendsArtwork
                                )

                                PlozziOSHomeStaticBackdrop(
                                    item: currentItem,
                                    style: style,
                                    height: heroHeight,
                                    contentOffsetX: slide.outgoing,
                                    showsTrailer: false,
                                    usesSlidingArtwork: true,
                                    ancestorScale: pullScale,
                                    extendsArtwork: extendsArtwork
                                )
                                .opacity(1 - progress)
                            } else {
                                PlozziOSHomeStaticBackdrop(
                                    item: currentItem,
                                    style: style,
                                    height: heroHeight,
                                    ancestorScale: pullScale,
                                    extendsArtwork: extendsArtwork
                                )
                                .id(currentItem.id)
                            }
                        }
                    }

                    PlozziOSHomeHeroSlide(
                        item: currentItem,
                        isSelected: isActive
                    )

                    let detailProvider = provider(for: currentItem)
                    if let detailProvider {
                        PlozziOSHomeHeroArtworkLink(
                            item: currentItem,
                            provider: detailProvider,
                            zoomSource: zoomSource,
                            openTrigger: detailOpenTrigger
                        )
                        .disabled(!isFrontmost || swipeTarget != nil)
                    }

                    let rootItem = rootItem(for: currentItem)
                    let playItem = playTarget(for: currentItem) ?? currentItem
                    // Hoist this lookup to keep the initializer tractable for the type checker.
                    // Schedules use the refreshed episode ID, not its series ID.
                    let scheduleLine: LocalizedStringResource? =
                        schedules.line(for: currentItem)
                    let watchlistItem: MediaItem = currentItem.watchlistSubject
                    PlozziOSHomeHeroForeground(
                        item: playItem,
                        detailItem: currentItem,
                        // Continue Watching fronts an episode; an episode is not
                        // watchlistable, so save its show — see `watchlistSubject`.
                        watchlistItem: watchlistItem,
                        presentation: HeroPresentation(
                            item: rootItem,
                            artworkStyle: style,
                            surface: .home
                        ),
                        style: style,
                        onPlay: onPlay,
                        onOpenDetails: shouldOfferMoreInfoFallback(for: currentItem, playItem: playItem, detailProvider: detailProvider)
                            ? { detailOpenTrigger &+= 1 }
                            : nil,
                        movieUnavailable: unavailableMovie != nil && preparation.heroInventoryTarget(for: playItem)?.id == unavailableMovie,
                        heroRequest: heroRequest(for: currentItem),
                        scheduleLine: scheduleLine,
                        scheduleLines: schedules
                    )
                    .id(currentItem.id)
                    .transition(.identity)
                    // The title swaps at zero opacity. Fade the column, not its
                    // layout: each title's centered badges start in their final positions.
                    .opacity(foregroundVisible ? max(1 - progress * 2, 0) : 0)
                    .allowsHitTesting(foregroundVisible && swipeTarget == nil)
                    .plozziOSHeroForegroundPlacement(style: style, logoSize: appModel.settings.hero.settings.logoSize)

                }
            }

            .contentShape(Rectangle())
            .gesture(
                PlozziOSHorizontalHeroDragGesture(
                    isEnabled: isActive && !transitionInProgress,
                    onChanged: { translation in
                        let forward = translation.width < 0
                        if swipeTarget == nil, abs(translation.width) >= 8,
                           let neighbor = adjacentItem(forward: forward) {
                            swipeTarget = SwipeTarget(id: neighbor.id, forward: forward)
                        }
                        if let swipeTarget {
                            dragOffset = swipeTarget.forward ? min(translation.width, 0) : max(translation.width, 0)
                        }
                    },
                    onEnded: { translation, velocity in
                        finishDrag(
                            translation: translation,
                            velocity: velocity
                        )
                    }
                )
            )
            .onChange(of: proxy.size.width, initial: true) { _, width in
                stageWidth = max(width, 1)
            }
        }
        .frame(height: heroHeight)
        .background {
            if isRunningOnMac {
                PlozziOSHeroKeyboardControls(
                    isEnabled: isActive && pullModel.isVisible && items.count > 1,
                    onPage: { page(forward: $0) }
                )
                .allowsHitTesting(false)
            }
        }
        .overlay {
            PlozziOSHeroPagingControls(
                itemCount: items.count,
                isEnabled: isActive && swipeTarget == nil,
                onPage: { page(forward: $0) }
            )
        }
        .heroArtworkSource(
            id: currentItem?.id,
            isActive: isFrontmost
        )
        .overlay(alignment: .topLeading) {
            if let currentItem, foregroundVisible, swipeTarget == nil {
                let attributionSources = appModel.settings.hero.effectiveSettings
                    .discoveryAttributionSources(for: currentItem)
                if !attributionSources.isEmpty {
                    HeroDiscoveryAttribution(
                        sources: attributionSources,
                        links: currentItem.discoveryURLs
                    )
                    .padding(.horizontal, 20)
                    .padding(.top, 64)
                    .padding(.trailing, 72)
                }
            }
        }
        .trackHeroExposure(
            item: currentItem,
            isVisible: isFrontmost && pullModel.isVisible && foregroundVisible && swipeTarget == nil,
            scopeID: exposureScopeID,
            onExposure: onItemExposed
        )
        .overlay(alignment: .bottom) {
            if items.count > 1 {
                pagingIndicator
                    .padding(.horizontal, 20)
                    .offset(y: 10)
            }
        }
        .onContinuousHover { phase in
            guard isRunningOnMac, isActive, autoAdvance, items.count > 1 else { return }
            let now = Date()
            switch phase {
            case .active:
                if !pointerActivity.isPaused { untouchedSlide.viewerActed() }
                pointerActivity.recordMovement(at: now, gauge: pagingIndicator.gauge(at: now))
            case .ended:
                resumePointerActivity(pointerActivity.resume(at: now))
            }
        }
        .task(id: pointerActivity.pauseID) {
            while let deadline = pointerActivity.resumeDeadline {
                do {
                    try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                if let resumption = pointerActivity.resumeIfIdle(at: .now) {
                    resumePointerActivity(resumption)
                    return
                }
            }
        }
        .onChange(of: selectedItemID, initial: true) { _, id in
            guard let id, let item = items.first(where: { $0.id == id }) else {
                seatedHeroIdentity = nil
                return
            }
            seatedHeroIdentity = Self.heroSeatIdentity(item)
        }
        .onChange(of: items.map(\.id), initial: true) { oldIDs, itemIDs in
            // Compare the visible lineup with HEROFRAME to distinguish filtering from recuration.
            if FanoutDiagnostics.isEnabled {
                let joined: String = itemIDs.joined(separator: "|")
                let signature: Int = joined.hashValue
                let stamp: Int = Int(ProcessInfo.processInfo.systemUptime * 1000)
                FanoutDiagnostics.emit(
                    "HOMECAROUSEL t=\(stamp) count=\(itemIDs.count) sig=\(signature) "
                    + "selected=\(selectedItemID ?? "none")"
                )
            }
            guard selectedItemID == nil || !itemIDs.contains(selectedItemID ?? "") else {
                if oldIDs.count <= 1 && itemIDs.count > 1 {
                    resetDwell(for: selectedItemID)
                }
                return
            }
            if let identity = seatedHeroIdentity,
               let current = items.first(where: { Self.heroSeatIdentity($0) == identity }) {
                selectedItemID = current.id
                resetDwell(for: current.id)
                return
            }
            // Live merges preserve slots. If the title is gone, keep its position instead.
            let slot = oldIDs.firstIndex(of: selectedItemID ?? "") ?? 0
            let seated = itemIDs.indices.contains(slot) ? itemIDs[slot] : itemIDs.first
            selectedItemID = seated
            resetDwell(for: seated)
        }
        .onChange(of: isTrackingTrailerDwellPause) { _, pausing in
            if pausing {
                if trailerDwellPauseStart == nil { trailerDwellPauseStart = .now }
            } else if let started = trailerDwellPauseStart {
                dwellTrailerSeconds += max(0, Date().timeIntervalSince(started))
                trailerDwellPauseStart = nil
            }
        }
        .task(
            id: PlozziOSHeroTimerID(
                itemIDs: items.map(\.id),
                selectedItemID: selectedItemID,
                autoAdvance: autoAdvance && isActive,
                seconds: autoAdvanceSeconds,
                paused: isAutoAdvancePaused
            )
        ) {
            let expectedItemID = selectedItemID
            guard autoAdvance, isActive, items.count > 1, !isAutoAdvancePaused, !transitionInProgress else { return }
            let elapsed = dwellItemID == expectedItemID
                ? max(0, Date().timeIntervalSince(dwellStart) - dwellTrailerSeconds)
                : 0
            let remaining = max(0, Double(autoAdvanceSeconds) - elapsed)
            if remaining > 0 {
                do {
                    try await Task.sleep(for: .seconds(remaining))
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, !isAutoAdvancePaused, !transitionInProgress,
                  selectedItemID == expectedItemID else { return }
            page(forward: true, automatically: true)
        }
        .onChange(of: isActive) { _, active in
            pointerActivity.reset()
            if active {
                resetDwell(for: selectedItemID)
            }
            installTrailerEndHandler()
        }
        .onChange(of: selectedItemID, initial: true) {
            if dwellItemID != selectedItemID {
                resetDwell(for: selectedItemID)
            }
            installTrailerEndHandler()
        }
        .onChange(of: autoAdvance) { _, enabled in
            if !enabled { pointerActivity.reset() }
        }
        // Both slides a swipe involves are on screen at once, so both
        // are off-limits to a curation folding new media in.
        .onChange(of: PlozziOSHeroPinnedIDs(selectedItemID ?? items.first?.id, swipeTarget?.id), initial: true) { _, pinned in
            onPinnedItemsChanged(pinned.ids)
        }
        .task(id: currentItem.map { resolutionKey(for: $0) }) {
            guard let currentItem else { return }
            if await resolveLibraryPlayableTogether(for: currentItem) { return }
            async let root: Void = resolveRootItem(for: currentItem)
            async let play: Void = resolvePlayTarget(for: currentItem)
            _ = await (root, play)
        }
        .heroPlaybackPreparation(for: preparedPlayItem, unavailableMovie: $unavailableMovie)
        .task(id: selectedItemID) {
            await warmAdjacentArtwork()
        }
        .onChange(of: items.map(\.id)) { _, ids in
            let retained = Set(ids)
            rootItems = rootItems.filter { retained.contains($0.key) }
            playTargets = playTargets.filter { retained.contains($0.key) }
        }
        .onChange(of: exposureScopeID) { _, _ in
            if let resumption = pointerActivity.resume(at: .now) {
                dwellStart += resumption.pausedDuration
            }
            let currentKeys = Dictionary(
                items.map { ($0.id, resolutionKey(for: $0)) },
                uniquingKeysWith: { first, _ in first }
            )
            rootItems = rootItems.filter { id, entry in
                currentKeys[id].flatMap { entry.value(for: $0) } != nil
            }
            playTargets = playTargets.filter { id, entry in
                currentKeys[id].flatMap { entry.value(for: $0) } != nil
            }
        }
        .onAppear(perform: installTrailerEndHandler)
        .onAppear {
            #if DEBUG
            appModel.screenshotDirector.firstHomeItem = { items.first }
            #endif
        }
        .onDisappear {
            pointerActivity.reset()
            trailerController.clearEndHandler(ownerID: endHandlerOwnerID)
            if !trailerController.isPlaybackSuppressed, let currentItem {
                trailerController.stopHero(ifShowing: currentItem.id)
            }
        }
        .task(id: heroSeasonRefreshKey) {
            await refreshVisibleHeroSeasonRequests()
        }
        .task(id: "\(items.map(\.id).joined(separator: "|"))#\(appModel.seerService.hasRequestDestination)#\(scenePhase == .active)") {
            await warmUpcomingHeroSeasonRequests()
        }
        .task(id: items.map(\.id).joined(separator: "|")) {
            await schedules.loadCached(items)
        }
        // Warm previews once per lineup rather than restarting on every swipe.
        .task(id: items.map(\.id).joined(separator: "|")) {
            await warmHeroPreviews()
        }
        // Fetch only visible schedules to avoid a burst of requests at launch.
        .task(id: schedules.fetchKey(for: currentItem)) {
            guard let currentItem else { return }
            await schedules.refreshFronted(currentItem)
        }
    }

    @Environment(PlozziOSAppModel.self) private var appModel

    private var isActive: Bool { isFrontmost && scenePhase == .active }

    @State private var unavailableMovie: DetailInventoryTarget.ID?
    @Environment(\.detailPlaybackPreparation) private var preparation

    private var preparedPlayItem: MediaItem? {
        guard isActive, pullModel.isVisible, swipeTarget == nil, let currentItem,
              untouchedSlide.allowsPreparation(of: currentItem.id) else { return nil }
        return playTarget(for: currentItem)
    }

    private var pagingIndicator: PlozziOSHeroPagingIndicator {
        PlozziOSHeroPagingIndicator(
            itemIDs: items.map(\.id),
            // Follow the incoming slide while its artwork is moving; its dwell
            // starts only when selection commits.
            selectedItemID: transitionTargetID ?? selectedItemID,
            autoAdvance: autoAdvance && isActive,
            autoAdvanceSeconds: autoAdvanceSeconds,
            dwellStart: dwellStart,
            isTransitioning: dwellItemID != (transitionTargetID ?? selectedItemID),
            pausedGauge: pointerActivity.frozenGauge,
            trailerController: trailerController
        )
    }

    private func resumePointerActivity(_ resumption: HeroPointerActivity.Resumption?) {
        guard let resumption else { return }
        dwellStart += resumption.pausedDuration
        if resumption.advanceAfterTrailer, autoAdvance, isActive {
            page(forward: true, automatically: true)
        }
    }

    private var heroSeasonRefreshKey: String {
        let hasActiveRequests = currentItem.flatMap {
            seasonRequestState($0)?.availability
        }?.seasons.contains(where: \.isInFlight) == true
        return [
            appModel.plozziOSSeasonRequestContextID,
            currentItem.map {
                "\($0.stablePresentationID)|\($0.providerIDs["Tmdb"] ?? "")"
            } ?? "_",
            scenePhase == .active ? "active" : "inactive",
            hasActiveRequests ? "in-flight" : "settled"
        ].joined(separator: "|")
    }

    /// The task key restarts polling when the slide returns to the foreground.
    private func refreshVisibleHeroSeasonRequests() async {
        guard let item = currentItem,
              TitleClassifier.isDiscoveryRouting(
                item,
                identitySources: appModel.identityIndex.identitySourcesProvider(item)
              ),
              item.kind == .series,
              appModel.seerService.hasRequestIdentity(for: item),
              appModel.seerService.hasRequestDestination,
              scenePhase == .active,
              let onRefreshSeasonRequests else {
            return
        }
        await plozziOSPollHeroSeasonRequests {
            // A newer sheet/manual refresh may supersede this lookup without a server failure.
            _ = await onRefreshSeasonRequests(item)
        } shouldContinue: {
            !seasonRefreshFailed(item)
                && seasonRequestState(item)?.availability?.seasons.contains(where: \.isInFlight) == true
        }
    }

    private func warmUpcomingHeroSeasonRequests() async {
        guard scenePhase == .active,
              appModel.seerService.hasRequestDestination,
              let onRefreshSeasonRequests else { return }
        for item in items {
            guard !Task.isCancelled else { return }
            guard item.id != currentItem?.id,
                  item.kind == .series,
                  seasonRequestState(item)?.availability == nil,
                  !seasonRefreshFailed(item),
                  TitleClassifier.isDiscoveryRouting(
                      item,
                      identitySources: appModel.identityIndex.identitySourcesProvider(item)
                  ),
                  appModel.seerService.hasRequestIdentity(for: item) else { continue }
            _ = await onRefreshSeasonRequests(item)
        }
    }

    private var currentItem: MediaItem? {
        guard let selectedItemID else { return items.first }
        return items.first { $0.id == selectedItemID } ?? items.first
    }

    private var dragTargetItem: MediaItem? {
        guard let swipeTarget else { return nil }
        return items.first { $0.id == swipeTarget.id }
    }

    /// Sliding and idle backdrops are different SwiftUI views. A cache miss during
    /// the swap can expose the incoming image before the outgoing layer fades.
    private func backdropIsResident(_ item: MediaItem) -> Bool {
        let references = HeroPresentation(
            item: item,
            artworkStyle: horizontalSizeClass == .compact ? .compactPortrait : .landscape,
            surface: .home
        ).artworkReferences(settings: artworkPolicy.settings, in: .home)
        return references.contains {
            ArtworkImageCache.shared.cachedImage(for: $0, variant: .heroBackdrop) != nil
        }
    }

    private func provider(for item: MediaItem) -> (any MediaProvider)? {
        if let accountID = item.sourceAccountID {
            return appModel.accountsProviders.provider(forAccountID: accountID)
        }
        return appModel.accountsProviders.primaryProvider
    }

    private func rootItem(for item: MediaItem) -> MediaItem {
        rootItems[item.id]?.retainedValue(for: resolutionKey(for: item)) ?? item
    }

    private func resolutionKey(for item: MediaItem) -> HeroPlaybackResolutionKey {
        HeroPlaybackResolutionKey(
            item: item, scopeID: exposureScopeID,
            identityIndexRevision: identityIndexRevision
        )
    }

    private func heroRequest(for item: MediaItem) -> PlozziOSHeroRequest? {
        // An indexed library copy must keep Play even if discovery reports it as requestable.
        let indexed = appModel.identityIndex.identitySourcesProvider(item)
        guard let onRequest,
              TitleClassifier.isDiscoveryRouting(item, identitySources: indexed),
              item.kind == .movie || item.kind == .series else {
            return nil
        }
        let isSeries = item.kind == .series
        let supportsSeasonRequests = isSeries
            && appModel.seerService.hasRequestIdentity(for: item)
            && appModel.seerService.hasRequestDestination
        let seasonState = supportsSeasonRequests
            ? seasonRequestState(item)
            : nil
        if supportsSeasonRequests,
           seasonRefreshFailed(item) || seasonState?.availability?.hasNothingLeftToRequest(verifiedSeasons: []) == true {
            return nil
        }
        return PlozziOSHeroRequest(
            cta: MediaItem.heroCTA(
                availability: item.availability,
                requestOverride: requestStatus(item),
                downloadProgress: item.downloadProgress,
                hasValidatedPlayableSource:
                    item.hasPlayableLibraryTarget(additionalSources: indexed),
                seerConnected: appModel.seerService.hasRequestDestination
                    && appModel.seerService.hasRequestIdentity(for: item),
                releaseDate: item.releaseDate,
                hasDownloadActivity: item.hasRequestDownloadActivity == true
            ),
            isRequesting: isRequesting,
            actingName: appModel.activeSeerrRequestActingName,
            onRequest: onRequest,
            readiness: requestReadiness(item),
            seasonAvailability: seasonState?.availability,
            onOpenSeasonRequests: (supportsSeasonRequests ? onOpenSeasonRequests : nil)
                .map { handler in { handler(item) } }
        )
    }

    private func shouldOfferMoreInfoFallback(
        for item: MediaItem,
        playItem: MediaItem,
        detailProvider: (any MediaProvider)?
    ) -> Bool {
        guard detailProvider != nil else { return false }
        if item.kind == .series,
           playItem.kind == .series,
           (item.discoverySources.isEmpty || item.locallyValidatedPlayableSource),
           !unresolvedPlayTargetIDs.contains(item.id) {
            return false
        }
        return true
    }

    private func playTarget(for item: MediaItem) -> MediaItem? {
        guard item.discoverySources.isEmpty || item.locallyValidatedPlayableSource else { return nil }
        if let resolved = playTargets[item.id]?.retainedValue(for: resolutionKey(for: item)) {
            return resolved
        }
        switch item.kind {
        case .movie, .episode, .video:
            let target = bestLibraryItem(for: item)
            return target.hasPlayableLibraryTarget() ? target : nil
        default:
            return nil
        }
    }

    private func resolveLibraryPlayableTogether(for item: MediaItem) async -> Bool {
        guard (item.kind == .movie || item.kind == .episode), item.discoverySources.isEmpty else { return false }
        let key = resolutionKey(for: item)
        guard rootItems[item.id]?.value(for: key) == nil,
              playTargets[item.id]?.value(for: key) == nil else { return false }
        let target = bestLibraryItem(for: item)
        guard target.kind == item.kind, target.discoverySources.isEmpty,
              let accountID = target.sourceAccountID, !accountID.isEmpty,
              let provider = provider(for: target) else { return false }
        let response = try? await provider.item(id: target.id)
        guard !Task.isCancelled, resolutionKey(for: item) == key else { return true }
        if let response, response.id == target.id, response.kind == target.kind,
           response.discoverySources.isEmpty,
           response.selectedSourceAccountID == nil || response.selectedSourceAccountID == accountID,
           let playable = HeroDiscoveryPlaybackTarget.validatedHydration(response, original: item, selected: target),
           playable.sourceAccountID == accountID {
            let entry = HeroResolutionCacheEntry(key: key, item: playable)
            playTargets[item.id] = entry
            if playable.kind == .movie {
                rootItems[item.id] = entry
            } else {
                // An episode is the Play target; its parent still owns the hero title.
                await finishRootItem(for: item, target: target, key: key, provider: provider, response: response)
            }
        } else {
            // Count the unsuccessful or contradictory read as the root's first attempt.
            // Play still gets its own lookup; it doesn't wait for the root to recover.
            async let root: Void = finishRootItem(for: item, target: target, key: key, provider: provider, response: response)
            await resolvePlayTarget(for: item)
            await root
        }
        return true
    }

    private func resolveRootItem(for item: MediaItem) async {
        guard item.discoverySources.isEmpty || item.locallyValidatedPlayableSource else { return }
        let key = resolutionKey(for: item)
        guard rootItems[item.id]?.value(for: key) == nil else { return }
        let target = bestLibraryItem(for: item)
        guard target.discoverySources.isEmpty || target.locallyValidatedPlayableSource else { return }
        guard let provider = provider(for: target) else {
            rootItems[item.id] = HeroResolutionCacheEntry(key: key, item: item)
            return
        }
        let response = try? await provider.item(id: target.id)
        await finishRootItem(for: item, target: target, key: key, provider: provider, response: response)
    }

    private func finishRootItem(
        for item: MediaItem, target: MediaItem, key: HeroPlaybackResolutionKey,
        provider: any MediaProvider, response: MediaItem?
    ) async {
        guard !Task.isCancelled,
              let hydrated = HeroDiscoveryPlaybackTarget.validatedHydration(
                response ?? target, original: item, selected: target
              ) else { return }
        if response != nil, hydrated.kind == .movie, hydrated.id == target.id,
           hydrated.sourceAccountID == target.sourceAccountID {
            rootItems[item.id] = HeroResolutionCacheEntry(key: key, item: hydrated)
            return
        }
        let metadataID: String
        if (hydrated.kind == .episode || hydrated.kind == .season),
           let seriesID = hydrated.seriesID {
            metadataID = seriesID
        } else {
            metadataID = hydrated.id
        }

        do {
            var root = try await provider.item(id: metadataID)
            guard !Task.isCancelled, resolutionKey(for: item) == key else { return }
            if root.sourceAccountID == nil,
               let sourceAccountID = target.sourceAccountID {
                root = root.taggingSource(sourceAccountID)
            }
            rootItems[item.id] = HeroResolutionCacheEntry(key: key, item: root)
        } catch {
            guard !Task.isCancelled else { return }
            rootItems[item.id] = HeroResolutionCacheEntry(key: key, item: item)
        }
    }

    private func resolvePlayTarget(for item: MediaItem) async {
        guard item.discoverySources.isEmpty || item.locallyValidatedPlayableSource else { return }
        let key = resolutionKey(for: item)
        guard playTargets[item.id]?.value(for: key) == nil else { return }
        let selected = bestLibraryItem(for: item)
        guard selected.discoverySources.isEmpty || selected.locallyValidatedPlayableSource else { return }
        guard let provider = provider(for: selected) else {
            unresolvedPlayTargetIDs.insert(item.id)
            return
        }
        guard let projected = await HeroDiscoveryPlaybackTarget.resolve(
            original: item, selected: selected, provider: provider
        ), !Task.isCancelled else {
            if !Task.isCancelled { unresolvedPlayTargetIDs.insert(item.id) }
            return
        }
        unresolvedPlayTargetIDs.remove(item.id)
        playTargets[item.id] = HeroResolutionCacheEntry(key: key, item: projected)
    }

    private func bestLibraryItem(for item: MediaItem) -> MediaItem {
        PlaybackSourceSelection.bestPlayItem(
            item,
            accounts: appModel.accountsProviders.resolvedActiveAccounts,
            identitySources: appModel.identityIndex.identitySourcesProvider
        )
    }

    private var endHandlerOwnerID: String { "ios-home-carousel" }

    private func installTrailerEndHandler() {
        guard autoAdvance, isActive, items.count > 1 else {
            trailerController.clearEndHandler(ownerID: endHandlerOwnerID)
            return
        }
        trailerController.setEndHandler(ownerID: endHandlerOwnerID) {
            guard !pointerActivity.deferAdvanceIfPaused() else { return }
            page(forward: true, automatically: true)
        }
    }

    private func page(forward: Bool, automatically: Bool = false) {
        guard swipeTarget == nil, let target = adjacentItem(forward: forward) else { return }
        beginTransition(forward: forward, target: target, automatically: automatically)
    }

    private func adjacentItem(forward: Bool) -> MediaItem? {
        guard items.count > 1 else { return nil }
        let currentIndex = items.firstIndex {
            $0.id == selectedItemID
        } ?? 0
        let targetIndex = forward
            ? (currentIndex + 1) % items.count
            : (currentIndex - 1 + items.count) % items.count
        return items[targetIndex]
    }

    private func finishDrag(translation: CGSize, velocity: CGSize) {
        guard !transitionInProgress, let swipeTarget else { return }
        untouchedSlide.viewerActed()
        let projectedWidth = translation.width + (velocity.width * 0.15)
        let shouldCommit = abs(translation.width) >= stageWidth * 0.18
            || abs(projectedWidth) >= stageWidth * 0.28
        let forward = translation.width < 0
        guard isActive, abs(translation.width) > abs(translation.height) * 1.2,
              shouldCommit, let target = dragTargetItem, swipeTarget.forward == forward else {
            settlement = .returnToCurrent
            withAnimation(.easeOut(duration: 0.2)) {
                dragOffset = 0
            } completion: {
                self.swipeTarget = nil
                settlement = nil
            }
            return
        }
        beginTransition(
            forward: forward,
            releaseVelocity: velocity.width,
            target: target
        )
    }

    private func beginTransition(
        forward: Bool,
        releaseVelocity: CGFloat? = nil,
        target: MediaItem,
        automatically: Bool = false
    ) {
        guard isActive, !transitionInProgress else { return }
        swipeTarget = SwipeTarget(id: target.id, forward: forward)
        settlement = .advance
        HeroArtDiagnostics.emit(
            "slide BEGIN from=\(currentItem?.title ?? "?") to=\(target.title) "
            + "forward=\(forward) "
            + "fromResident=\(currentItem.map(backdropIsResident) ?? false) "
            + "toResident=\(backdropIsResident(target)) "
            + "trailerShowing=\(currentItem.map { trailerController.isShowing($0.id) } ?? false) "
            + "trailerPlaying=\(trailerController.isPlaying) "
            + "dragOffset=\(Int(dragOffset))"
        )
        let distance = max(stageWidth, 1)
        let currentProgress = min(abs(dragOffset) / distance, 1)
        let remainingProgress = max(1 - currentProgress, 0)
        let animation: Animation
        if let releaseVelocity {
            let velocityProgressPerSecond = abs(releaseVelocity) / distance
            let completionRate = max(velocityProgressPerSecond, 2.8)
            let duration = min(
                HomeHeroMotion.duration,
                max(0.01, remainingProgress / completionRate)
            )
            animation = .easeOut(duration: duration)
        } else {
            animation = HomeHeroMotion.slide
        }
        // Swap to the idle backdrop only when the incoming image has settled.
        withAnimation(animation) {
            dragOffset = forward ? -distance : distance
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                selectedItemID = target.id
                resetDwell(for: target.id)
                untouchedSlide.arrive(at: target.id, automatically: automatically)
                dragOffset = 0
                swipeTarget = nil
                foregroundVisible = false
                settlement = nil
            }
            HeroArtDiagnostics.emit(
                "slide COMMIT now=\(target.title) "
                + "nowResident=\(backdropIsResident(target))"
            )
            withAnimation(HomeHeroMotion.reveal) {
                foregroundVisible = true
            }
        }
    }

    private var currentIndex: Int {
        items.firstIndex { $0.id == selectedItemID } ?? 0
    }

    private var heroArtworkWarmKey: String {
        items.map(\.id).joined(separator: "|") + "#" + (selectedItemID ?? "")
    }

    static func heroSeatIdentity(_ item: MediaItem) -> String {
        let title = (item.parentTitle ?? item.title).lowercased()
        let year = item.productionYear.map(String.init) ?? ""
        return "\(item.kind.rawValue)|\(title)|\(year)"
    }

    private func heroReferences(for item: MediaItem) -> [ArtworkReference] {
        let style: HeroArtworkStyle = horizontalSizeClass == .compact
            ? .compactPortrait
            : .landscape
        return HeroPresentation(
            item: item,
            artworkStyle: style,
            surface: .home
        ).artworkReferences(settings: artworkPolicy.settings, in: .home)
    }

    /// Include the current slide; its own asynchronous load may still be pending.
    private func warmAdjacentArtwork() async {
        guard !items.isEmpty else { return }
        let targets = HeroArtworkWindow
            .indices(count: items.count, centeredAt: currentIndex)
            .map { items[$0] }
        guard !targets.isEmpty else { return }

        await withTaskGroup(of: Void.self) { group in
            for target in targets {
                let references = heroReferences(for: target)
                guard !references.isEmpty else { continue }
                group.addTask(priority: .utility) {
                    for reference in references {
                        guard !Task.isCancelled else { return }
                        await ArtworkSession.warmLimiter.run {
                            guard !Task.isCancelled else { return }
                            _ = await ArtworkImageCache.shared.image(
                                for: reference,
                                variant: .heroBackdrop,
                                background: true
                            )
                        }
                        // Later references are fallbacks, not additional artwork to decode.
                        if HeroBackdropArtworkPolicy
                            .hasUsableCachedArtwork(for: [reference]) {
                            return
                        }
                    }
                }
            }
        }
    }

    /// Warm previews in paging order so the first swipe need not wait for full-size artwork.
    private func warmHeroPreviews() async {
        guard items.count > 1 else { return }
        let ordered = HeroPreviewWarmOrder
            .indices(count: items.count, centeredAt: currentIndex)
            .map { items[$0] }
        let pending = ordered
            .map { (item: $0, references: heroReferences(for: $0)) }
            .filter { candidate in
                !candidate.references.isEmpty
                    && !HeroBackdropArtworkPolicy
                        .hasUsableCachedArtwork(for: candidate.references)
            }

        let batchSize = 4
        var start = 0
        while start < pending.count {
            guard !Task.isCancelled else { return }
            let end = min(start + batchSize, pending.count)
            await withTaskGroup(of: Void.self) { group in
                for candidate in pending[start..<end] {
                    group.addTask(priority: .utility) {
                        guard !Task.isCancelled else { return }
                        await ArtworkSession.warmLimiter.run {
                            guard !Task.isCancelled else { return }
                            _ = await HeroBackdropArtworkPolicy
                                .warmFirstUsablePreview(for: candidate.references)
                        }
                    }
                }
            }
            start = end
        }
    }
}

/// Observe pull distance here so scrolling only updates the backdrop and scrim.
private struct PlozziOSPullResponsiveHomeBackdrop<Backdrop: View>: View {
    let model: PlozziOSHomeHeroPullModel
    let style: HeroArtworkStyle
    let heroHeight: CGFloat
    let zoomSource: MediaArtworkZoomSource
    var extendsArtwork: Bool = false
    var scrimHeightScale: CGFloat = 1
    @ViewBuilder let backdrop: (CGFloat) -> Backdrop

    var body: some View {
        // The image and its dissolve must share the window-wide bounds; masking
        // only the safe-area column cuts off artwork underneath side chrome.
        if style == .compactPortrait {
            // Sidebars use window coordinates. On phone those coordinates
            // include the navigation slide; the image must move with its title.
            composite
                .frame(maxWidth: .infinity)
                .frame(height: heroHeight)
                .ignoresSafeArea(.container, edges: .horizontal)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        } else {
            PlozziOSFullWidthHeroStage(height: heroHeight) {
                composite
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var composite: some View {
        let pullDistance = model.distance
        let pullScale = 1 + (pullDistance / max(heroHeight, 1))
        let upwardScaleGrowth = (pullScale - 1) * heroHeight / 2
        let pullOffset = max(pullDistance - upwardScaleGrowth, 0)
            + (pullDistance > 0 ? 2 : 0)

        // Mask the image and scrim together. Separate masks darken the page behind the fading image.
        return ZStack {
            // The composite below already moves by pullDistance.
            backdrop(pullScale)
                .scaleEffect(pullScale, anchor: .center)
                .offset(y: -(pullOffset - pullDistance))

            PlozziOSStationaryHeroScrim(
                style: style,
                height: heroHeight,
                extendsArtwork: extendsArtwork
            )
            .environment(\.heroScrimHeightScale, scrimHeightScale)
        }
        // Apply the mask before the offset so the fade moves with the artwork.
        .mask {
            PlozziOSHeroFadeMask(
                extendsArtwork: extendsArtwork,
                upwardExtension: 0.20
            )
        }
        .offset(y: -pullDistance)
        // Match the full artwork under the side toolbar, not the narrower scroll column.
        .mediaArtworkZoomSource(zoomSource, cornerRadius: 0)
    }
}

struct PlozziOSHeroPagingControls: View {
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    let itemCount: Int
    let isEnabled: Bool
    let onPage: (Bool) -> Void

    var body: some View {
        if isRunningOnMac, itemCount > 1 {
            HStack {
                pagingButton(forward: false)
                Spacer(minLength: 0)
                pagingButton(forward: true)
            }
            .padding(.horizontal, DesktopHomeHero.arrowInset)
            .disabled(!isEnabled)
        }
    }

    private func pagingButton(forward: Bool) -> some View {
        PlozziOSHeroPagingButton(forward: forward, action: { onPage(forward) })
            .frame(width: DesktopHomeHero.arrowSize.width, height: DesktopHomeHero.arrowSize.height)
    }
}

private struct PlozziOSHeroPagingButton: UIViewRepresentable {
    let forward: Bool
    let action: () -> Void

    func makeUIView(context: Context) -> PlozziOSHeroPagingUIButton {
        PlozziOSHeroPagingUIButton(frame: .zero)
    }

    func updateUIView(_ button: PlozziOSHeroPagingUIButton, context: Context) {
        button.forward = forward
        button.increasedContrast = context.environment.colorSchemeContrast == .increased
        button.boldText = context.environment.legibilityWeight == .bold
        button.reduceTransparency = context.environment.accessibilityReduceTransparency
        button.isEnabled = context.environment.isEnabled
        button.isAccessibilityElement = true
        button.accessibilityTraits = button.isEnabled ? .button : [.button, .notEnabled]
        button.onActivate = action
        button.accessibilityLabel = String( // l10n:content - UIKit requires resolved text, refreshed with the environment locale.
            localized: forward ? "Next" : "Previous",
            locale: context.environment.locale
        )
        button.accessibilityIdentifier = forward ? "home-hero-next" : "home-hero-previous"
        button.setNeedsUpdateConfiguration()
    }
}

final class PlozziOSHeroPagingUIButton: UIButton, UIGestureRecognizerDelegate {
    var forward = false
    var increasedContrast = false
    var boldText = false
    var reduceTransparency = false
    var onActivate: (() -> Void)?
    private var pointerInside = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        configuration = .plain()
        // iPad-on-Mac does not draw the system pointer highlight. Track real
        // hover events and let the native button configuration paint its state.
        isPointerInteractionEnabled = false
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(hoverChanged))
        hover.cancelsTouchesInView = false
        hover.delegate = self
        addGestureRecognizer(hover)
        addAction(UIAction { [weak self] _ in
            guard let self, self.isEnabled else { return }
            self.onActivate?()
        }, for: .primaryActionTriggered)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc func hoverChanged(_ recognizer: UIHoverGestureRecognizer) {
        let inside = recognizer.state == .began || recognizer.state == .changed
        guard pointerInside != inside else { return }
        pointerInside = inside
        setNeedsUpdateConfiguration()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer is UIHoverGestureRecognizer
    }

    override func updateConfiguration() {
        let emphasized = isEnabled && (pointerInside || isHighlighted || isFocused)
        var appearance = UIButton.Configuration.plain()
        appearance.image = UIImage(systemName: forward ? "chevron.compact.right" : "chevron.compact.left")
        appearance.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
            pointSize: 24, weight: boldText ? .semibold : .regular
        )
        appearance.baseForegroundColor = .white.withAlphaComponent(increasedContrast ? 1 : 0.6)
        appearance.contentInsets = .zero
        appearance.cornerStyle = .fixed
        appearance.background.cornerRadius = 10
        appearance.background.backgroundInsets = NSDirectionalEdgeInsets(
            top: 10, leading: 12, bottom: 10, trailing: 12
        )
        appearance.background.backgroundColor = emphasized
            ? UIColor(white: 0.15, alpha: increasedContrast || reduceTransparency ? 1 : 0.55)
            : .clear
        configuration = appearance
    }
}

private struct PlozziOSHorizontalHeroDragGesture:
    UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    let onChanged: (CGSize) -> Void
    let onEnded: (CGSize, CGSize) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(
        context: Context
    ) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        recognizer.cancelsTouchesInView = false
        recognizer.allowedScrollTypesMask = .continuous
        return recognizer
    }

    func updateUIGestureRecognizer(
        _ recognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(
        _ recognizer: UIPanGestureRecognizer,
        context: Context
    ) {
        let point = recognizer.translation(in: recognizer.view)
        let translation = CGSize(width: point.x, height: point.y)
        let velocityPoint = recognizer.velocity(in: recognizer.view)
        let velocity = CGSize(width: velocityPoint.x, height: velocityPoint.y)
        switch recognizer.state {
        case .began, .changed:
            onChanged(translation)
        case .ended:
            onEnded(translation, velocity)
        case .cancelled, .failed:
            onEnded(.zero, .zero)
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private static let horizontalDominance: CGFloat = 1.35

        func gestureRecognizerShouldBegin(
            _ gestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return true
            }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x)
                > abs(velocity.y) * Self.horizontalDominance
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer:
                UIGestureRecognizer
        ) -> Bool {
            // A swipe can still carry vertical motion after passing the horizontal threshold.
            // Exclude the scroll view’s pan without blocking taps or system edge gestures.
            !(otherGestureRecognizer.view is UIScrollView)
        }
    }
}

private struct PlozziOSHeroPinnedIDs: Equatable {
    let ids: Set<String>

    init(_ selected: String?, _ transitionTarget: String?) {
        ids = Set([selected, transitionTarget].compactMap { $0 })
    }
}

private struct PlozziOSHeroTimerID: Equatable {
    /// Paging captures the lineup. Restart when it changes, but preserve elapsed dwell time.
    let itemIDs: [String]
    let selectedItemID: String?
    let autoAdvance: Bool
    let seconds: Int
    let paused: Bool
}

@MainActor
func plozziOSPollHeroSeasonRequests(
    interval: Duration = .seconds(20),
    refresh: () async -> Void,
    shouldContinue: () -> Bool
) async {
    while !Task.isCancelled {
        await refresh()
        guard !Task.isCancelled, shouldContinue() else { return }
        do {
            try await Task.sleep(for: interval)
        } catch {
            return
        }
    }
}
#endif
