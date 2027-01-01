#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import HeroUI
import MetadataKit

struct HomeHeroView: View {
    @Environment(\.plozzHeroBaseTextScale) private var appTextScale
    private var textScale: CGFloat { PlozzTypography.scale(local: settings.textSize.scale, app: appTextScale) }
    private var metadataScale: CGFloat { PlozzTypography.heroMetadataScale(local: settings.textSize.scale, app: appTextScale) }
    let items: [MediaItem]
    let settings: HeroSettings
    let backgroundSettings: HeroBackgroundSettings
    let trailerController: HeroTrailerController
    let trailerResolver: HeroTrailerResolving
    let isFrontmost: Bool
    let spoilerSettings: SpoilerSettings
    let navigationStyle: NavigationStyle
    var watchlistedKeys: Set<String> = []
    var heroHeightFraction: CGFloat = 1.0
    var focusScope: Namespace.ID
    let onSelect: (HomeDetailSelection) -> Void
    let onPlay: (MediaItem) -> Void
    var seerConnected: Bool = false
    var canRequestDiscoveryItem: @MainActor (MediaItem) -> Bool = { _ in true }
    var onRequest: ((MediaItem) async -> MediaAvailabilityStatus?)? = nil
    var requestAvailability: ((MediaItem) async -> MediaRequestAvailability?)? = nil
    var onRequestSeasons: ((MediaItem, [Int]) async -> MediaAvailabilityStatus?)? = nil
    var onFocusGained: () -> Void = {}
    var onPinnedItemsChanged: (Set<String>) -> Void = { _ in }
    var onTrailerReturnItemChanged: (String?) -> Void = { _ in }
    var onItemExposed: (MediaItem) -> Void = { _ in }
    var exposureScopeID: ObjectIdentifier?
    let recedeModel: HomeHeroRecedeModel
    var showcaseSuspended = false
    private var pausedForRows: Bool { receded || showcaseSuspended }
    private var receded: Bool { recedeModel.isReceded }

    private static let recedeContentLift: CGFloat = 170
    private static let recedeBackdropRise: CGFloat = 240

    @Environment(\.mediaItemActionHandler) private var actionHandler
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.mediaItemActionContext) private var actionContext
    @Environment(\.plozzPinnedSidebarInteraction) private var pinnedSidebarInteraction
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.seasonRequestContextID) private var seasonRequestContextID
    @Environment(\.plozzArtworkPolicy) var artworkPolicy

    @State private var hasBeenActive = false
    private var mayStartTrailer: Bool { hasBeenActive || scenePhase == .active }

    @State var index: Int = 0
    @State private var lastPageForward: Bool = true
    /// tvOS can update per-button focus before onMoveCommand runs. Edge detection needs the
    /// selection from before the move.
    @State private var selectedButton: Int = 0
    @State private var unavailableMovie: DetailInventoryTarget.ID?
    @Environment(\.detailPlaybackPreparation) private var preparation
    @State private var lastActivateAt: TimeInterval = 0
    @State private var requestOverrides: [String: MediaAvailabilityStatus] = [:]
    @State private var seasonPickerItem: MediaItem?
    @State private var seasonPickerAvailability: MediaRequestAvailability?
    @State private var seasonRequestStates: [String: SeasonRequestState] = [:]
    @State private var seasonRequestContext: String?
    @State private var seasonRequestingItems: Set<String> = []
    @State private var seasonLookupFailures: Set<String> = []
    @State private var seasonLookupIDs: [String: UUID] = [:]
    @State private var seasonRefreshToken = 0
    @State private var showingSeasonLookupFailure = false
    /// Without an internal Left target, tvOS can move directly to the sidebar without calling
    /// onMoveCommand.
    @FocusState private var focus: HeroFocus?
    @State private var directionalPressGate = HeroDirectionalPressGate()

    private enum HeroFocus: Hashable { case row, leftGuard, rightGuard }
    @State private var advanceToken = 0
    @State private var dwellStart = Date()
    @State private var pausedAt: Date?
    @State private var runEpoch = 0
    @State private var hasActiveTrailerSource = false
    private var activeTrailerDuration: TimeInterval {
        guard hasActiveTrailerSource, trailerController.isReady,
              let item = current, trailerController.isShowing(item.id) else { return 0 }
        return trailerController.duration
    }
    @State private var pendingTrailerAdvance = false
    @State private var untouchedSlide = HeroUntouchedSlide()
    @State private var trailerPausedAt: Date?
    @State private var trailerSourceCache: [String: HeroTrailerSource] = [:]
    @State private var noFastTrailerIDs: Set<String> = []
    @State private var schedules = HeroScheduleLines()
    @State private var heroVisible = false
    @State private var watchlistOverrides: [String: Bool] = [:]
    @State private var metadataVisible = true
    private var heroLogoBox: CGSize { HeroLogoLayout.box(size: settings.logoSize) }
    @State private var slideToken = 0
    @State private var artworkSetToken = 0

    @State private var resumeWork: DispatchWorkItem?
    private static let resumeAfterIdle: Double = 2.5

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.heroArtworkDisplayState) private var displayedArtwork
    /// l10n guard forbids elsewhere.
    @Environment(\.locale) private var locale

    #if DEBUG
    @AppStorage("PLZDebugHeroForegroundMode") private var heroForegroundModeRaw = 0
    #endif

    private var usesUIKitForeground: Bool {
        #if DEBUG
        switch heroForegroundModeRaw {
        case 1: return true
        case 2: return false
        default: return HeroForegroundConfig.useUIKitForeground
        }
        #else
        return HeroForegroundConfig.useUIKitForeground
        #endif
    }

    #if DEBUG
    @ViewBuilder
    private var heroModeBadge: some View {
        if heroForegroundModeRaw != 0 {
            Text("Hero: \(usesUIKitForeground ? "UIKit" : "SwiftUI")")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(.black.opacity(0.55), in: Capsule())
                .padding(24)
                .allowsHitTesting(false)
        }
    }
    #endif

    private var current: MediaItem? {
        guard items.indices.contains(index) else { return items.first }
        return items[index]
    }

    private var preparedPlayItem: MediaItem? {
        guard isFrontmost, !pausedForRows, heroVisible, metadataVisible, let current,
              untouchedSlide.allowsPreparation(of: current.id),
              heroCTA(for: current) == .play else { return nil }
        return current
    }

    private var scrimTone: Color { colorScheme == .dark ? .black : .white }

    private func buttons(for item: MediaItem) -> [HeroButton] {
        var result: [HeroButton] = []
        let primary = primaryButton(for: item)
        if primary == .play {
            result.append(.play)
            if watchlistAction(for: item) != nil {
                result.append(.watchlist)
            }
            result.append(.moreInfo)
        } else if let primary {
            result.append(primary)
            if watchlistAction(for: item) != nil {
                result.append(.watchlist)
            }
            result.append(.moreInfo)
        } else {
            result.append(.moreInfo)
            if watchlistAction(for: item) != nil {
                result.append(.watchlist)
            }
        }
        if items.count > 1 { result.append(.next) }

        if HeroFocusDiagnostics.forceAlternatingButtonCounts {
            let dropWatchlist = item.id.utf8.reduce(0) { $0 &+ Int($1) } % 2 == 0
            if dropWatchlist, let wl = result.firstIndex(of: .watchlist) {
                result.remove(at: wl)
            }
        }
        return result
    }

    private func heroCTA(for item: MediaItem) -> HeroCTA {
        MediaItem.heroCTA(
            availability: item.availability,
            requestOverride: requestOverrides[item.id],
            downloadProgress: item.downloadProgress,
            hasValidatedPlayableSource: item.hasPlayableLibraryTarget(),
            seerConnected: seerConnected && canRequestDiscoveryItem(item),
            releaseDate: item.releaseDate,
            hasDownloadActivity: item.hasRequestDownloadActivity == true
        )
    }

    private func primaryButton(for item: MediaItem) -> HeroButton? {
        if item.kind == .movie, let unavailableMovie,
           preparation.heroInventoryTarget(for: item)?.id == unavailableMovie { return nil }
        if item.kind == .series, seerConnected, canRequestDiscoveryItem(item), onRequestSeasons != nil,
           !item.hasPlayableLibraryTarget() {
            return .request
        }
        switch heroCTA(for: item) {
        case .play: return .play
        case .request: return .request
        case .downloading, .requested, .awaitingApproval, .awaitingRelease: return .downloadStatus
        case .unavailable: return nil
        }
    }

    private func isProminentPrimary(_ button: HeroButton, for item: MediaItem) -> Bool {
        switch button {
        case .request, .downloadStatus:
            return true
        case .moreInfo:
            return primaryButton(for: item) == nil
        case .play, .watchlist, .next:
            return false
        }
    }

    private func watchlistTarget(for item: MediaItem) -> MediaItem {
        item.watchlistSubject
    }

    private func isWatchlistedForHero(_ item: MediaItem) -> Bool {
        let target = watchlistTarget(for: item)
        let key = Self.watchlistKey(accountID: target.sourceAccountID, itemID: target.id)
        return watchlistOverrides[key]
            ?? actionHandler?.isWatchlisted(target)
            ?? false
    }

    static func watchlistKey(accountID: String?, itemID: String) -> String {
        "\(accountID ?? "-"):\(itemID)"
    }

    private func watchlistAction(for item: MediaItem) -> MediaItemAction? {
        actionHandler?.watchlistAction(for: watchlistTarget(for: item), context: actionContext)
    }

    private static var screenHeight: CGFloat { HomeHeroLayout.screenHeight }

    private static var screenWidth: CGFloat { HomeHeroLayout.screenWidth }

    private static let contentBottomInset: CGFloat = HomeHeroLayout.contentBottomInset
    private static let pagingDotsDrop: CGFloat = 40

    var body: some View {
        let height = Self.screenHeight * heroHeightFraction
        let frameHeight = height
        // A full-bleed sibling in a ZStack widens the shared scroll column and shifts the
        // rows off their safe-area gutter.
        Group {
            if let item = current {
                content(for: item)
            } else {
                Color.clear
            }
        }
        .modifier(HeroShowcaseForeground(surface: .featured))
        .frame(maxWidth: .infinity, minHeight: frameHeight, alignment: .bottomLeading)
        .background(alignment: .top) {
            // Apply the backdrop offset before ignoresSafeArea; otherwise safe-area
            // layout reanchors the artwork to the screen edge and cancels the motion.
            heroBackdrop(height: height)
        }
        .overlay(alignment: .bottomTrailing) {
            if let item = current {
                let attributionSources = settings.discoveryAttributionSources(for: item)
                if !attributionSources.isEmpty {
                    HeroDiscoveryAttribution(sources: attributionSources)
                        .frame(maxWidth: Self.screenWidth * 0.3, alignment: .trailing)
                        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
                        .padding(.bottom, Self.contentBottomInset - Self.pagingDotsDrop)
                        .allowsHitTesting(false)
                        .opacity(isFrontmost && !receded && metadataVisible ? 1 : 0)
                        .accessibilityHidden(!isFrontmost || receded || !metadataVisible || !heroVisible)
                        .transaction {
                            if !isFrontmost || receded || !metadataVisible {
                                $0.animation = nil
                            }
                        }
                }
            }
        }
        .environment(\.plozzArtworkArea, artworkPolicy.heroPolicy.area)
        .trackHeroExposure(
            item: current,
            isVisible: isFrontmost && !pausedForRows && heroVisible && metadataVisible
                && seasonPickerItem == nil && !showingSeasonLookupFailure,
            scopeID: exposureScopeID,
            onExposure: onItemExposed
        )
        .heroPlaybackPreparation(for: preparedPlayItem, unavailableMovie: $unavailableMovie)
        .onChange(of: unavailableMovie) { _, _ in
            guard let current else { return }
            selectedButton = min(selectedButton, max(0, buttons(for: current).count - 1))
        }
        .confirmationDialog(
            seasonPickerItem?.title ?? "Request Seasons",
            isPresented: Binding(
                get: { seasonPickerItem != nil },
                set: { if !$0 { seasonPickerItem = nil } }
            ),
            titleVisibility: .visible,
            presenting: seasonPickerAvailability
        ) { availability in
            seasonRequestButtons(for: availability)
        }
        .alert("Season Status Unavailable", isPresented: $showingSeasonLookupFailure) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Couldn’t load the season list. Try again before choosing which seasons to request.")
        }
        #if DEBUG
        .overlay(alignment: .topTrailing) { heroModeBadge }
        #endif
        .onAppear {
            restartDwell()
            heroVisible = true
        }
        .onDisappear {
            guard !trailerController.isFullScreen else { return }
            if let item = current, trailerController.isClaimed(by: .detail, itemID: item.id) {
                onTrailerReturnItemChanged(item.id)
            } else {
                onTrailerReturnItemChanged(nil)
            }
            resetTrailer(stopPlayer: true)
        }
        .onChange(of: trailerReturnItemID, initial: true) { _, itemID in
            onTrailerReturnItemChanged(itemID)
        }
        .onChange(of: items.map(\.id)) { oldIDs, newIDs in
            guard oldIDs != newIDs else { return }
            artworkSetToken &+= 1
            let oldIdx = index
            let frontedID = oldIDs.indices.contains(index) ? oldIDs[index] : nil
            let frontedSurvived: Bool
            if let frontedID, let newIdx = newIDs.firstIndex(of: frontedID) {
                index = newIdx
                frontedSurvived = true
            } else {
                index = min(index, max(0, newIDs.count - 1))
                frontedSurvived = false
            }
            HeroFocusDiagnostics.emit("items SET-SWAP count \(oldIDs.count)->\(newIDs.count) index \(oldIdx)->\(index) frontedSurvived=\(frontedSurvived) | \(hfState())")
            let present = Set(newIDs)
            trailerSourceCache = trailerSourceCache.filter { present.contains($0.key) }
            noFastTrailerIDs.formIntersection(present)
            if items.indices.contains(index) {
                selectedButton = min(selectedButton, max(0, buttons(for: items[index]).count - 1))
            }
            // Refreshes can arrive faster than the dwell interval, so restarting the
            // timer for an unchanged slide can prevent paging indefinitely.
            guard !frontedSurvived else { return }
            slideToken &+= 1
            metadataVisible = true
            restartDwell()
            if pausedForRows { pauseWhileReceded() }
        }
        .onChange(of: current?.id, initial: true) { _, id in
            onPinnedItemsChanged(Set([id].compactMap { $0 }))
        }
        .onChange(of: watchlistedKeys) { _, _ in
            reconcileWatchlistOverrides()
        }
        .onChange(of: items.map(\.id)) { _, _ in
            reconcileWatchlistOverrides()
        }
        .onChange(of: items.map { RequestStatusSignature(id: $0.id, availability: $0.availability) }) { _, _ in
            guard !requestOverrides.isEmpty else { return }
            for item in items {
                if let real = item.availability, real != .unknown, real != .deleted {
                    requestOverrides[item.id] = nil
                }
            }
        }
        .task(id: showcaseSuspended ? nil : ArtworkResolutionKey(
            slideToken: slideToken, index: index, policyIdentity: artworkPolicy.heroPolicy.identity
        )) {
            guard !showcaseSuspended else { return }
            await resolveArtwork(around: index)
        }
        .task(id: showcaseSuspended ? nil : ArtworkPrewarmKey(setToken: artworkSetToken, policyIdentity: artworkPolicy.heroPolicy.identity)) {
            guard !showcaseSuspended else { return }
            await warmHeroPreviews()
        }
        .task(id: artworkSetToken) {
            await schedules.loadCached(items)
        }
        .task(id: schedules.fetchKey(for: current)) {
            guard let item = current else { return }
            await schedules.refreshFronted(item)
        }
        .task(id: seasonRefreshKey) {
            await refreshVisibleSeasonRequests()
        }
        .task(id: showcaseSuspended || artworkPolicy.settings.usesPlainTextTitles ? nil :
            ArtworkPrewarmKey(setToken: artworkSetToken, policyIdentity: artworkPolicy.heroPolicy.identity)) {
            guard !showcaseSuspended, !artworkPolicy.settings.usesPlainTextTitles else { return }
            await warmHeroLogos()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { hasBeenActive = true }
        }
        .task(id: trailerTaskKey) {
            HandoffDiagnostics.emit("trailer HOME item=\(HandoffDiagnostics.correlationID(current?.id))"
                + " enabled=\(backgroundSettings.homeTrailerPlaybackEnabled) front=\(isFrontmost)"
                + " suspended=\(showcaseSuspended) featured=\(trailerController.isFeaturedReserved)"
                + " fullscreen=\(trailerController.isFullScreen)")
            guard !trailerController.isFullScreen, mayStartTrailer else { return }
            guard isFrontmost, !showcaseSuspended, !trailerController.isFeaturedReserved, backgroundSettings.homeTrailerPlaybackEnabled,
                  let item = current else {
                // Detail takes over the same player when pushed over Home, so
                // losing the foreground must not stop playback.
                trailerController.clearEndHandler(ownerID: "home-hero")
                if isFrontmost { resetTrailer(stopPlayer: true) }
                return
            }
            if trailerController.isShowing(item.id), trailerController.isPlaying {
                trailerController.claimSurface(.home, itemID: item.id)
                trailerController.setPaused(pausedForRows, surfaceRole: .home)
                hasActiveTrailerSource = true
                restartDwell()
                let position = trailerController.currentTime
                if position.isFinite, trailerController.isPlaying {
                    dwellStart = Date().addingTimeInterval(-(HeroTrailerTimeline.leadIn + position))
                }
                runEpoch &+= 1
                trailerController.setEndHandler(ownerID: "home-hero") { [itemID = item.id] in
                    guard current?.id == itemID, items.count > 1 else { return }
                    page(
                        to: (index + 1) % items.count,
                        keepButton: selectedButton,
                        forward: true,
                        automatically: true
                    )
                }
                return
            }
            resetTrailer(stopPlayer: !trailerController.isShowing(item.id))
            let source: HeroTrailerSource?
            if let cached = trailerSourceCache[item.id] {
                source = cached
            } else if noFastTrailerIDs.contains(item.id) {
                HandoffDiagnostics.emit("trailer CACHED_MISS item=\(HandoffDiagnostics.correlationID(item.id))")
                source = nil
            } else {
                source = await trailerResolver(item)
                guard !Task.isCancelled, current?.id == item.id else { return }
                if let source {
                    if source.isCacheable { trailerSourceCache[item.id] = source }
                } else {
                    noFastTrailerIDs.insert(item.id)
                }
            }
            guard let source,
                  !Task.isCancelled,
                  current?.id == item.id else { return }
            guard trailerController.prepare(
                itemID: item.id,
                source: source,
                muted: backgroundSettings.homeTrailerMuted
            ) else { return }
            hasActiveTrailerSource = true
            trailerController.claimSurface(.home, itemID: item.id)
            do {
                guard try await trailerController.waitUntilReady(itemID: item.id) else {
                    guard !Task.isCancelled, current?.id == item.id else { return }
                    trailerSourceCache[item.id] = nil
                    if source.isCacheable { noFastTrailerIDs.insert(item.id) }
                    resetTrailer(stopPlayer: false)
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                PlozzLog.app.error("Hero trailer: readiness wait failed: \(error.localizedDescription)")
                return
            }
            guard !Task.isCancelled, current?.id == item.id else { return }
            restartDwell()
            runEpoch &+= 1
            try? await Task.sleep(for: .seconds(HeroTrailerTimeline.leadIn))
            guard !Task.isCancelled, current?.id == item.id else { return }
            trailerController.setEndHandler(ownerID: "home-hero") { [itemID = item.id] in
                guard current?.id == itemID, items.count > 1 else { return }
                if pausedAt != nil {
                    pendingTrailerAdvance = true
                } else {
                    page(
                        to: (index + 1) % items.count,
                        keepButton: selectedButton,
                        forward: true,
                        automatically: true
                    )
                }
            }
            trailerController.startPrepared()
        }
        .onChange(of: trailerController.currentItemID) { _, itemID in
            guard itemID == nil, isFrontmost, hasActiveTrailerSource, !pendingTrailerAdvance else { return }
            resetTrailer(stopPlayer: false)
        }
        .onChange(of: trailerController.isPaused) { _, paused in
            if paused {
                trailerPausedAt = trailerController.pauseStartedAt ?? .now
                runEpoch &+= 1
            } else if let trailerPausedAt {
                dwellStart = dwellStart.addingTimeInterval(
                    Date().timeIntervalSince(trailerPausedAt)
                )
                self.trailerPausedAt = nil
                runEpoch &+= 1
            }
        }
        // The hero receives focus by default even without input. Pausing on focus alone
        // prevents idle auto-advance.
        .task(id: autoAdvanceKey) {
            guard isFrontmost, !trailerController.isFullScreen, settings.autoAdvance, items.count > 1 else { return }
            if pausedForRows {
                pauseWhileReceded()
                return
            }
            guard pausedAt == nil, !trailerController.isPaused else { return }
            let duration = currentDwellDuration
            let position = trailerController.currentTime
            let elapsed = showsTrailer && position.isFinite
                ? HeroTrailerTimeline.leadIn + position
                : Date().timeIntervalSince(dwellStart)
            let remaining = max(0, duration - elapsed)
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard !Task.isCancelled, !showsTrailer else { return }
            HeroFocusDiagnostics.emit("auto-advance FIRE (from idx=\(index)) | \(hfState())")
            page(to: (index + 1) % items.count, keepButton: selectedButton, forward: true, automatically: true)
        }
    }

    @ViewBuilder
    private func heroBackdrop(height: CGFloat) -> some View {
        let w = Self.screenWidth
        if let item = current {
            HomeHeroBackdrop(
                references: primaryBackdropReferences(for: item),
                asyncFallbackURL: backdropFallback(for: item),
                slideID: item.id,
                forward: lastPageForward,
                width: w,
                height: height,
                scrimTone: scrimTone,
                recedeLift: receded ? Self.recedeBackdropRise : 0,
                receded: receded,
                trailerController: trailerController,
                showsTrailer: showsTrailer,
                alignsArtworkToLeadingEdge: navigationStyle == .rail,
                scrimOpacity: isFrontmost ? 1 : 0
            )
            .environment(\.heroScrimHeightScale, PlozzTypography.heroScrimScale(
                textScale: textScale, logoSize: settings.logoSize,
                lines: settings.textSize.descriptionLineLimit(base: 3)
            ))
            .heroArtworkSource(
                id: item.id,
                isActive: isFrontmost && !showcaseSuspended
            )
        } else {
            Color.clear.frame(width: w, height: height)
        }
    }

    /// Adding a second slide can leave the current slide and all other key fields unchanged.
    /// Include the count to restart the task that exits for a single slide.
    private var autoAdvanceKey: String {
        "\(index)-\(advanceToken)-\(runEpoch)-\(slideToken)-\(activeTrailerDuration)-\(items.count)-\(isFrontmost)-\(trailerController.isFullScreen)"
    }

    private var currentDwellDuration: TimeInterval {
        HeroTrailerTimeline.duration(
            autoAdvanceSeconds: settings.autoAdvanceSeconds,
            mode: backgroundSettings.homeTrailerPlaybackEnabled ? .trailer : .off,
            trailerDuration: activeTrailerDuration
        )
    }

    private var trailerReturnItemID: String? {
        backgroundSettings.homeTrailerPlaybackEnabled && !pausedForRows && heroVisible ? current?.id : nil
    }

    private var showsTrailer: Bool {
        backgroundSettings.homeTrailerPlaybackEnabled && trailerController.isPlaying
            && current.map { trailerController.isShowing($0.id) } == true
    }

    private var trailerTaskKey: String {
        "\(current?.id ?? "-")|\(backgroundSettings.homeTrailerPlaybackEnabled)|\(isFrontmost)|\(trailerController.isFeaturedReserved)|\(showcaseSuspended)|\(trailerController.isFullScreen)|\(mayStartTrailer)"
    }

    // MARK: - Content column

    static let recedeAnchorID = "home-hero-recede"

    static let actionRowFocusID = "home-hero-action-row"

    private static let uikitFocusRegionWidth: CGFloat = 620
    private static let uikitFocusRegionHeight: CGFloat = 76
    private static let uikitDotsReserve: CGFloat = 24
    private static let uikitContentDrop: CGFloat = 40

    @ViewBuilder
    private func pillsBase(for item: MediaItem, itemButtons: [HeroButton], drawPills: Bool) -> some View {
        if drawPills {
            HStack(spacing: 24) {
                ForEach(Array(itemButtons.enumerated()), id: \.element) { offset, button in
                    heroButtonVisual(button, for: item, selected: focus != nil && selectedButton == offset)
                }
            }
            .opacity(metadataVisible ? 1 : 0)
            .transaction { if !metadataVisible { $0.animation = nil } }
            .allowsHitTesting(false)
        } else {
            Color.clear.frame(width: Self.uikitFocusRegionWidth, height: Self.uikitFocusRegionHeight)
        }
    }

    @ViewBuilder
    private func content(for item: MediaItem) -> some View {
        if usesUIKitForeground {
            uikitContent(for: item)
        } else {
            swiftUIContent(for: item)
        }
    }

    @ViewBuilder
    private func swiftUIContent(for item: MediaItem) -> some View {
        let hideText = spoilerSettings.shouldHideText(for: item)
        let textWidth = HeroLogoSizing.homeTextWidth(for: .television, logoSize: settings.logoSize)
        VStack(alignment: .leading, spacing: 12) {
            // Let the top spacer absorb fractional metadata heights so rounding the
            // column origin cannot shift buttons and dots between slides.
            Spacer(minLength: 0)

            VStack(alignment: .leading, spacing: 12) {
                if let scheduleLine = schedules.line(for: item) {
                    scheduleBadge(scheduleLine)
                }
                HeroLogoArtwork(
                    references: item.artworkReferences(for: .logo),
                    asyncFallbackURL: logoFallback(for: item),
                    displayedArtworkID: item.id,
                    maxWidth: heroLogoBox.width,
                    maxHeight: heroLogoBox.height,
                    presentationPolicy: .onArrival(maximumWait: 0.2)
                ) {
                    heroTitleText(for: item, hideText: hideText)
                        .font(.system(size: PlozzTypography.heroFallbackTitle.scaled(by: textScale).pointSize, weight: .bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: textWidth, alignment: .leading)
                        .contentTransition(.opacity)
                }
                .id("logo-\(item.id)")
                .padding(.bottom, 14)

                metadataLine(for: item)
                    .frame(maxWidth: textWidth * max(1, metadataScale), alignment: .leading)
                    .modifier(HeroTextLegibilityShadow(colorScheme: colorScheme))

                if let heroText = HeroContentPolicy.homeDescription(
                    for: HeroPresentation(item: item, artworkStyle: .landscape, surface: .home)
                ) {
                    Text(heroText.overviewWithoutLinks)
                        .font(.system(size: PlozzTypography.heroDescription.scaled(by: textScale).pointSize))
                        .foregroundStyle(.primary)
                        .lineSpacing(PlozzTypography.heroDescription.scaled(by: textScale).lineSpacing)
                        .lineLimit(settings.textSize.descriptionLineLimit(base: 3), reservesSpace: true)
                        .frame(maxWidth: textWidth, alignment: .topLeading)
                        .modifier(HeroTextLegibilityShadow(colorScheme: colorScheme))
                        .contentTransition(.opacity)
                }

                if settings.shouldShowRatings(for: item, spoilerSettings: spoilerSettings) {
                    let presentation = HeroPresentation(item: item, artworkStyle: .landscape, surface: .home)
                    RatingsBadgeRow(
                        ratings: settings.ratingPreferences.headerRatings(
                            from: item.ratings, kind: presentation.kind, isAnime: presentation.isAnime, hidesRatings: false
                        ),
                        familyGuidanceAge: settings.ratingPreferences.headerFamilyGuidanceAge(
                            from: presentation.familyGuidanceAge, hidesRatings: false
                        )
                    )
                        .frame(maxWidth: textWidth, alignment: .leading)
                        .contentTransition(.opacity)
                }
            }
            .environment(\.metadataTextScale, metadataScale)
            .opacity(metadataVisible ? 1 : 0)
            .transaction { if !metadataVisible { $0.animation = nil } }

            Color.clear
                .frame(height: 0)
                .id(Self.recedeAnchorID)

            actionRow(for: item)

            pagingDots
                .frame(maxWidth: .infinity, alignment: .center)
                .offset(y: Self.pagingDotsDrop)
        }
        .frame(height: HomeHeroLayout.screenHeight - Self.contentBottomInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
        .padding(.leading, PlozzTheme.Metrics.heroLeadingPadding + navigationContentInset)
        .padding(.bottom, Self.contentBottomInset)
        .modifier(HomeVerticalMotion(y: receded ? -Self.recedeContentLift : 0))
    }

    @ViewBuilder
    private func uikitContent(for item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Spacer(minLength: 0)
            Color.clear
                .frame(height: 0)
                .id(Self.recedeAnchorID)
            actionRow(for: item, drawPills: false)
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: Self.uikitDotsReserve)
        }
        .frame(height: HomeHeroLayout.screenHeight - Self.contentBottomInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(alignment: .bottomLeading) {
            HeroForegroundRepresentable(
                model: foregroundModel(for: item),
                neighbours: foregroundNeighbours(for: item),
                logoFallbacks: foregroundLogoFallbacks(for: item),
                logoReferences: foregroundLogoReferences(for: item),
                backgroundSample: showcaseSuspended ? nil : displayedArtwork?.sample(for: item.id),
                metadataVisible: metadataVisible,
                logoSize: settings.logoSize,
                textSize: settings.textSize,
                width: HomeHeroLayout.screenWidth,
                height: HomeHeroLayout.screenHeight - Self.contentBottomInset
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(.trailing, PlozzTheme.Metrics.screenPadding)
        .padding(.leading, PlozzTheme.Metrics.heroLeadingPadding + navigationContentInset)
        .padding(.bottom, Self.contentBottomInset - Self.uikitContentDrop)
        .modifier(HomeVerticalMotion(y: receded ? -Self.recedeContentLift : 0))
    }

    private func heroTitleText(for item: MediaItem, hideText: Bool) -> Text {
        if item.kind == .episode,
           let parentTitle = item.parentTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !parentTitle.isEmpty {
            return Text(verbatim: parentTitle)
        }
        if hideText {
            return Text(spoilerSettings.maskedTitle(for: item))
        }
        return Text(verbatim: item.title)
    }

    private func foregroundModel(for item: MediaItem) -> HeroForegroundModel {
        foregroundModel(
            for: item,
            selectedIndex: selectedButton,
            heroFocused: focus != nil,
            dotsAutoAdvance: settings.autoAdvance && items.count > 1,
            dotsDwellStart: dwellStart,
            dotsDwellDuration: currentDwellDuration,
            dotsPausedAt: activeTrailerDuration > 0
                ? trailerPausedAt
                : (pausedAt ?? trailerPausedAt)
        )
    }

    private func foregroundModel(
        for item: MediaItem,
        selectedIndex: Int,
        heroFocused: Bool,
        dotsAutoAdvance: Bool = false,
        dotsDwellStart: Date? = nil,
        dotsDwellDuration: Double = 0,
        dotsPausedAt: Date? = nil
    ) -> HeroForegroundModel {
        let hideText = spoilerSettings.shouldHideText(for: item)
        let masked: String?
        if hideText {
            var resource = spoilerSettings.maskedTitle(for: item)
            resource.locale = locale
            masked = String(localized: resource)   // l10n:content — resolves into the UILabel-only `HeroForegroundModel.title` String sink using the live SwiftUI locale env, re-run every render (see comment above), not a frozen eager resolution
        } else {
            masked = nil
        }
        let resolvedScheduleLine: String?
        if var resource = schedules.line(for: item) {
            resource.locale = locale
            resolvedScheduleLine = String(localized: resource)   // l10n:content — UILabel boundary; resolved with the live app locale on every render
        } else {
            resolvedScheduleLine = nil
        }
        let slideIndex = items.firstIndex(where: { $0.id == item.id }) ?? index
        return HeroForegroundModelBuilder.model(
            item: item,
            overviewVisible: true,
            ratingsVisible: settings.shouldShowRatings(for: item, spoilerSettings: spoilerSettings),
            showsContentRatings: showsContentRatings,
            ratingPreferences: settings.ratingPreferences,
            maskedTitle: masked,
            pillInputs: foregroundPillInputs(for: item),
            selectedIndex: selectedIndex,
            heroFocused: heroFocused,
            slideCount: items.count,
            slideIndex: slideIndex,
            scheduleLine: resolvedScheduleLine,
            dotsAutoAdvance: dotsAutoAdvance,
            dotsDwellStart: dotsDwellStart,
            dotsDwellDuration: dotsDwellDuration,
            dotsPausedAt: dotsPausedAt
        )
    }

    private func foregroundPillInputs(for item: MediaItem) -> [HeroForegroundModelBuilder.PillInput] {
        buttons(for: item).map { button in
            switch button {
            case .play:
                let resume = item.resumeProgressFraction
                return .init(
                    kind: .play,
                    resumeProgress: resume,
                    isResume: resume != nil,
                    isStarting: item.startsWatching,
                    resumeRemainingText: item.resumeRemainingText,
                    seasonEpisodeText: HeroForegroundModelBuilder.seasonEpisodeButtonText(for: item)
                )
            case .request:
                return .init(
                    kind: .request,
                    prominent: isProminentPrimary(.request, for: item),
                    requestTitle: requestTitle(for: item),
                    requestSystemImage: requestSystemImage(for: item)
                )
            case .downloadStatus:
                if case let .downloading(progress) = heroCTA(for: item) {
                    return .init(
                        kind: .downloadStatus,
                        downloadProgress: progress,
                        prominent: isProminentPrimary(.downloadStatus, for: item)
                    )
                }
                return .init(
                    kind: .downloadStatus,
                    prominent: isProminentPrimary(.downloadStatus, for: item),
                    requestTitle: heroCTA(for: item).requestStatusTitle,
                    requestSystemImage: heroCTA(for: item).requestStatusSystemImage
                )
            case .moreInfo:
                return .init(
                    kind: .moreInfo,
                    prominent: isProminentPrimary(.moreInfo, for: item)
                )
            case .watchlist:
                return .init(
                    kind: .watchlist,
                    isFavorite: isWatchlistedForHero(item)
                )
            case .next:
                return .init(kind: .next)
            }
        }
    }

    private func foregroundNeighbours(for item: MediaItem) -> [HeroForegroundModel] {
        guard !showcaseSuspended, items.count > 1 else { return [] }
        let current = items.firstIndex(where: { $0.id == item.id }) ?? index
        let previous = (current - 1 + items.count) % items.count
        let next = (current + 1) % items.count
        var seen: Set<Int> = [current]
        var result: [HeroForegroundModel] = []
        for neighbour in [previous, next] where !seen.contains(neighbour) && items.indices.contains(neighbour) {
            seen.insert(neighbour)
            result.append(foregroundModel(for: items[neighbour], selectedIndex: 0, heroFocused: false))
        }
        return result
    }

    private func foregroundLogoFallbacks(for item: MediaItem) -> [String: @Sendable () async -> URL?] {
        var targets: [MediaItem] = [item]
        if items.count > 1 {
            let current = items.firstIndex(where: { $0.id == item.id }) ?? index
            let previous = (current - 1 + items.count) % items.count
            let next = (current + 1) % items.count
            for i in [previous, next] where items.indices.contains(i) { targets.append(items[i]) }
        }
        var result: [String: @Sendable () async -> URL?] = [:]
        let language = artworkPolicy.logoLanguage
        for target in targets where result[target.id] == nil {
            let source = target
            result[source.id] = { await ArtworkRouter.shared.artworkURL(.logo, for: source, language: language) }
        }
        return result
    }

    private func foregroundLogoReferences(for item: MediaItem) -> [String: [ArtworkReference]] {
        var targets: [MediaItem] = [item]
        if items.count > 1 {
            let current = items.firstIndex(where: { $0.id == item.id }) ?? index
            let previous = (current - 1 + items.count) % items.count
            let next = (current + 1) % items.count
            for i in [previous, next] where items.indices.contains(i) { targets.append(items[i]) }
        }
        var result: [String: [ArtworkReference]] = [:]
        for target in targets where result[target.id] == nil {
            result[target.id] = RefreshedArtwork.shared.resolve(target.artworkReferences(for: .logo))
        }
        return result
    }

    private func scheduleBadge(_ text: LocalizedStringResource) -> some View {
        HeroScheduleBadge(text: text)
    }

    private func metadataLine(for item: MediaItem) -> some View {
        HeroMetadataLine(item: item)
    }

    // MARK: - Action row + focus/paging

    @ViewBuilder
    private func actionRow(for item: MediaItem, drawPills: Bool = true) -> some View {
        let itemButtons = buttons(for: item)
        // VoiceOver sees the row as one element, so without named actions it can reach only
        // the highlighted pill.
        let a11yActions: [(LocalizedStringResource, () -> Void)] = itemButtons.map { button in
            switch button {
            case .play: return (item.resumeProgressFraction != nil ? "Resume" : "Play", { onPlay(item) })
            case .request: return (requestTitle(for: item), { performRequest(for: item) })
            case .downloadStatus: return (downloadStatusText(for: item), {})
            case .moreInfo: return ("More Info", { onSelect(HomeDetailSelection(carouselItem: item)) })
            case .watchlist:
                let fav = isWatchlistedForHero(item)
                return (fav ? "Remove from Watchlist" : "Add to Watchlist", { performWatchlist(for: item) })
            case .next: return ("Next", { advanceForward() })
            }
        }
        HStack(spacing: 0) {
            // A Left move can reach the sidebar escape position while the guard still
            // holds focus. Disabling it before focus returns to the row can strand
            // focus.
            Color.clear
                .frame(width: 1, height: 1)
                .focusable(leftGuardActive)
                .focused($focus, equals: .leftGuard)
                .accessibilityHidden(true)

            pillsBase(for: item, itemButtons: itemButtons, drawPills: drawPills)
            // tvOS drops focus at zero opacity. Apply the focus overlay after the
            // pills' opacity modifier so the target stays focusable throughout the
            // fade.
            .overlay {
                Color.clear
                    .background {
                        HeroDirectionalPressMonitor(
                            capturesLeft: !allowsNativeSidebarEscape,
                            gate: directionalPressGate,
                            onSelect: { if focus != nil { activateSelected() } }
                        )
                    }
                    .contentShape(Rectangle())
                    .focusable(true)
                    .focused($focus, equals: .row)
                    .prefersDefaultFocus(true, in: focusScope)
                    .focusEffectDisabled()
                    .onTapGesture { activateSelected() }
                    .onPlayPauseCommand {
                        noteInteraction()
                        if let item = current, primaryButton(for: item) == .play {
                            onPlay(item)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier(Self.actionRowFocusID)
                    .accessibilityLabel(accessibilityLabel(for: item))
                    .accessibilityAction { activateSelected() }
                    .modifier(HeroActionAccessibility(actions: a11yActions))
                    .navigationEntryFocus(.content)
            }
            .id(Self.actionRowFocusID)

            Color.clear
                .frame(width: 1, height: 1)
                .focusable(true)
                .focused($focus, equals: .rightGuard)
                .accessibilityHidden(true)
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        // On tvOS, putting onMoveCommand on the tap target can intercept Select presses
        // before onTapGesture fires.
        .trailerFullScreenOnMove(
            controller: trailerController, itemID: item.id, role: .home,
            title: item.title,
            navigationStyle: navigationStyle,
            enabled: isFrontmost && !pausedForRows && showsTrailer,
            onMove: handleMove
        )
        .preloadDetailBackdropOnFocus(for: current, isFocused: focus != nil && isFrontmost)
        .onChange(of: focus) { old, new in
            pinnedSidebarInteraction?.setHeroFocused(new != nil)
            let oldName = old.map { "\($0)" } ?? "nil"
            let newName = new.map { "\($0)" } ?? "nil"
            HeroFocusDiagnostics.emit("focus \(oldName)->\(newName) | \(hfState())")
            switch new {
            case .leftGuard:
                if directionalPressGate.shouldHandle(.left) {
                    handleLeft()
                } else {
                    HeroFocusDiagnostics.emit("suppressed repeated physical Left")
                    noteInteraction()
                    focus = .row
                }
            case .rightGuard:
                if directionalPressGate.shouldHandle(.right) {
                    handleRight()
                } else {
                    HeroFocusDiagnostics.emit("suppressed repeated physical Right")
                    noteInteraction()
                    focus = .row
                }
            case .row:
                if old == nil {
                    HeroFocusDiagnostics.entry("hero-focusstate")
                    HeroFocusDiagnostics.emit("focus ENTER hero (row, from outside) | \(hfState())")
                    if let item = current {
                        selectedButton = min(selectedButton, max(0, buttons(for: item).count - 1))
                    }
                    onFocusGained()
                }
            case .none:
                HeroFocusDiagnostics.emit("focus LEFT hero (->nil) from \(oldName) | \(hfState())")
            }
        }
        .onChange(of: pausedForRows) { _, isReceded in
            if isReceded { pauseWhileReceded() } else { resumeFromRecede() }
        }
        .onDisappear {
            pinnedSidebarInteraction?.setHeroFocused(false)
        }
    }

    private var allowsNativeSidebarEscape: Bool {
        HeroCarouselFocus.resolve(
            direction: .left,
            itemIndex: index,
            itemCount: items.count,
            focusedButton: selectedButton,
            buttonCount: max(1, current.map { buttons(for: $0).count } ?? 1),
            navigationStyle: navigationStyle
        ) == .escape
    }

    private var leftGuardActive: Bool {
        !(allowsNativeSidebarEscape && focus == .row)
    }

    private func handleMove() {
        noteInteraction()
    }

    private func hfState() -> String {   // l10n:content — hero-runtime diagnostic string
        let btnCount = current.map { buttons(for: $0).count } ?? 0
        let focusName = focus.map { "\($0)" } ?? "nil"
        return "idx=\(index)/\(items.count) selBtn=\(selectedButton)/\(btnCount) "
            + "focus=\(focusName) leftGuardActive=\(leftGuardActive) "
            + "sidebarEscape=\(allowsNativeSidebarEscape) metaVisible=\(metadataVisible)"
    }

    private func handleLeft() {
        noteInteraction()
        defer { focus = .row }
        guard let item = current else { return }
        let buttonCount = buttons(for: item).count
        selectedButton = min(selectedButton, max(0, buttonCount - 1))
        let outcome = HeroCarouselFocus.resolve(
            direction: .left,
            itemIndex: index,
            itemCount: items.count,
            focusedButton: selectedButton,
            buttonCount: buttonCount,
            navigationStyle: navigationStyle
        )
        HeroFocusDiagnostics.emit("handleLeft outcome=\(outcome) | \(hfState())")
        switch outcome {
        case let .moveButton(newIndex):
            selectedButton = newIndex
        case let .advance(toItem, keepButton):
            page(to: toItem, keepButton: keepButton, forward: false)
        case .openPinnedSidebar:
            pinnedSidebarInteraction?.requestOpen()
        case .escape, .blocked:
            break
        }
    }

    /// tvOS can discard a focus assignment in the transaction that changes the pill count.
    /// Retry on the next main loop turn after SwiftUI commits layout.
    private func restoreFocusAfterPage() {
        let token = advanceToken
        DispatchQueue.main.async {
            guard focus == nil, token == advanceToken else { return }
            HeroFocusDiagnostics.emit("restoreFocusAfterPage: focus was dropped, reasserting .row | \(hfState())")
            focus = .row
        }
    }

    private func handleRight() {
        noteInteraction()
        defer { focus = .row }
        guard let item = current else { return }
        let buttonCount = buttons(for: item).count
        selectedButton = min(selectedButton, max(0, buttonCount - 1))
        let outcome = HeroCarouselFocus.resolve(
            direction: .right,
            itemIndex: index,
            itemCount: items.count,
            focusedButton: selectedButton,
            buttonCount: buttonCount,
            navigationStyle: navigationStyle
        )
        HeroFocusDiagnostics.emit("handleRight outcome=\(outcome) | \(hfState())")
        switch outcome {
        case let .moveButton(newIndex):
            selectedButton = newIndex
        case let .advance(toItem, keepButton):
            page(to: toItem, keepButton: keepButton, forward: true)
        case .escape, .openPinnedSidebar, .blocked:
            break
        }
    }

    private func activateSelected() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastActivateAt > 0.2 else { return }
        lastActivateAt = now
        noteInteraction()
        guard let item = current else { return }
        let itemButtons = buttons(for: item)
        let idx = min(selectedButton, max(0, itemButtons.count - 1))
        guard itemButtons.indices.contains(idx) else { return }
        switch itemButtons[idx] {
        case .play:
            trailerController.stopHero()
            onPlay(item)
        case .request: performRequest(for: item)
        case .downloadStatus: break // informational status pill — no action
        case .moreInfo: onSelect(HomeDetailSelection(carouselItem: item))
        case .watchlist: performWatchlist(for: item)
        case .next: advanceForward()
        }
    }

    private func performWatchlist(for item: MediaItem) {
        guard let action = watchlistAction(for: item) else { return }
        let target = watchlistTarget(for: item)
        actionHandler?.perform(action, on: target, context: actionContext)
        let key = Self.watchlistKey(accountID: target.sourceAccountID, itemID: target.id)
        let adding = action == .addToWatchlist
        watchlistOverrides[key] = adding
        // A failed watchlist write may send no notification and leave the row unchanged, so
        // waiting for agreement alone can preserve a false status indefinitely.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(Self.watchlistOverrideGrace))
            if watchlistOverrides[key] == adding {
                watchlistOverrides[key] = nil
            }
        }
    }

    private static let watchlistOverrideGrace: TimeInterval = 10

    private func reconcileWatchlistOverrides() {
        guard !watchlistOverrides.isEmpty, let actionHandler else { return }
        for item in items {
            let target = watchlistTarget(for: item)
            let key = Self.watchlistKey(
                accountID: target.sourceAccountID,
                itemID: target.id
            )
            guard let override = watchlistOverrides[key] else { continue }
            if actionHandler.isWatchlisted(target) == override {
                watchlistOverrides[key] = nil
            }
        }
    }

    private func performRequest(for item: MediaItem) {
        if item.kind == .series {
            guard onRequestSeasons != nil else { return }
            let key = SeasonRequestState.itemKey(for: item)
            noteInteraction()
            if let availability = seasonRequestStates[key]?.availability, !availability.seasons.isEmpty {
                seasonPickerAvailability = availability
                seasonPickerItem = item
                return
            }
            let context = seasonRequestContext
            Task {
                await refreshSeasonAvailability(for: item)
                guard seasonRequestContext == context,
                      current.map({ SeasonRequestState.itemKey(for: $0) }) == key,
                      isFrontmost else { return }
                if let availability = seasonRequestStates[key]?.availability, !availability.seasons.isEmpty {
                    seasonPickerAvailability = availability
                    seasonPickerItem = item
                } else {
                    showingSeasonLookupFailure = true
                }
            }
            return
        }
        requestWholeTitle(item)
    }

    private func requestWholeTitle(_ item: MediaItem) {
        guard let onRequest else { return }
        noteInteraction()
        requestOverrides[item.id] = .pending
        let context = seasonRequestContext
        Task {
            let status = await onRequest(item)
            guard seasonRequestContext == context else { return }
            if let status {
                requestOverrides[item.id] = status
            } else {
                requestOverrides[item.id] = nil
            }
        }
    }

    @ViewBuilder
    private func seasonRequestButtons(for availability: MediaRequestAvailability) -> some View {
        SeasonRequestMenuContent(
            availability: availability,
            isSubmitting: seasonPickerItem.map {
                seasonRequestingItems.contains(SeasonRequestState.itemKey(for: $0))
            } ?? false,
            refreshFailed: seasonPickerItem.map {
                seasonLookupFailures.contains(SeasonRequestState.itemKey(for: $0))
            } ?? false,
            onRefresh: { seasonRefreshToken += 1 },
            onRequest: requestSeasons
        )
        Button("Cancel", role: .cancel) { seasonPickerItem = nil }
    }

    private func requestSeasons(_ seasonNumbers: [Int]) {
        guard let item = seasonPickerItem, let onRequestSeasons else { return }
        let key = SeasonRequestState.itemKey(for: item)
        guard !seasonRequestingItems.contains(key) else { return }
        let eligible = Set(seasonRequestStates[key]?.availability?.requestableSeasonNumbers ?? [])
        let selected = Set(seasonNumbers).intersection(eligible).sorted()
        seasonPickerItem = nil
        guard !selected.isEmpty else {
            seasonRefreshToken += 1
            return
        }
        let context = seasonRequestContext
        seasonRequestingItems.insert(key)
        Task {
            let status = await onRequestSeasons(item, selected)
            guard seasonRequestContext == context else { return }
            if status != nil {
                seasonRequestStates[key, default: SeasonRequestState()].accept(selected)
            }
            seasonRequestingItems.remove(key)
            seasonRefreshToken += 1
        }
    }

    private var seasonRefreshKey: String {
        "\(seasonRequestContextID)|\(current.map { SeasonRequestState.itemKey(for: $0) } ?? "")|\(seerConnected)|\(isFrontmost)|\(scenePhase == .active)|\(seasonRefreshToken)"
    }

    private func refreshVisibleSeasonRequests() async {
        let context = "\(seasonRequestContextID)|\(seerConnected)"
        if seasonRequestContext != context {
            seasonRequestContext = context
            requestOverrides = [:]
            seasonRequestStates = [:]
            seasonRequestingItems = []
            seasonLookupFailures = []
            seasonLookupIDs = [:]
            seasonPickerItem = nil
        }
        guard isFrontmost, scenePhase == .active, seerConnected,
              let item = current, item.kind == .series,
              !item.hasPlayableLibraryTarget(), requestAvailability != nil else { return }
        let key = SeasonRequestState.itemKey(for: item)
        repeat {
            await refreshSeasonAvailability(for: item)
            guard !seasonLookupFailures.contains(key),
                  seasonRequestStates[key]?.availability?.seasons.contains(where: \.isInFlight) == true,
                  !Task.isCancelled else { return }
            do { try await Task.sleep(for: .seconds(15)) }
            catch { return }
        } while !Task.isCancelled
    }

    private func refreshSeasonAvailability(for item: MediaItem) async {
        guard let requestAvailability else { return }
        let key = SeasonRequestState.itemKey(for: item)
        let context = seasonRequestContext
        let lookupID = UUID()
        seasonLookupIDs[key] = lookupID
        let availability = await requestAvailability(item)
        guard !Task.isCancelled, seasonRequestContext == context,
              seasonLookupIDs[key] == lookupID else { return }
        if let availability {
            seasonRequestStates[key, default: SeasonRequestState()].apply(availability)
            seasonLookupFailures.remove(key)
            if seasonPickerItem.map({ SeasonRequestState.itemKey(for: $0) }) == key {
                seasonPickerAvailability = seasonRequestStates[key]?.availability
            }
        } else {
            seasonLookupFailures.insert(key)
        }
    }

    private func requestTitle(for item: MediaItem) -> LocalizedStringResource {
        guard item.kind == .series else { return "Request" }
        let key = SeasonRequestState.itemKey(for: item)
        if let availability = seasonRequestStates[key]?.availability {
            return SeasonRequestPresentation(
                availability: availability,
                isSubmitting: seasonRequestingItems.contains(key)
            ).title
        }
        return seasonLookupFailures.contains(key) ? "Retry Seasons" : "Loading Seasons…"
    }

    private func requestSystemImage(for item: MediaItem) -> String {
        guard item.kind == .series else { return "plus.circle" }
        let key = SeasonRequestState.itemKey(for: item)
        if let availability = seasonRequestStates[key]?.availability {
            return SeasonRequestPresentation(
                availability: availability,
                isSubmitting: seasonRequestingItems.contains(key)
            ).systemImage
        }
        return seasonLookupFailures.contains(key) ? "arrow.clockwise" : "clock"
    }

    private func downloadStatusText(for item: MediaItem) -> LocalizedStringResource {
        switch heroCTA(for: item) {
        case let .downloading(progress): return "Downloading \(Int((progress * 100).rounded()))%"
        default: return heroCTA(for: item).requestStatusTitle
        }
    }

    @ViewBuilder
    private func downloadStatusLabel(for item: MediaItem, selected: Bool) -> some View {
        switch heroCTA(for: item) {
        case let .downloading(progress):
            HStack(spacing: 16) {
                Image(systemName: "arrow.down.circle")
                ResumeProgressCapsule(progress: progress, onLight: selected || colorScheme == .light, floorsMinimumFill: false)
                Text("\(Int((progress * 100).rounded()))%")
                    .lineLimit(1)
            }
            .font(.body)
        default:
            Label(
                heroCTA(for: item).requestStatusTitle,
                systemImage: heroCTA(for: item).requestStatusSystemImage
            )
                .font(.body)
        }
    }

    private func accessibilityLabel(for item: MediaItem) -> Text {
        let itemButtons = buttons(for: item)
        guard itemButtons.indices.contains(selectedButton) else { return Text(verbatim: item.title) }
        let name: LocalizedStringResource
        switch itemButtons[selectedButton] {
        case .play: name = item.resumeProgressFraction != nil ? "Resume" : "Play"
        case .request: name = requestTitle(for: item)
        case .downloadStatus: name = downloadStatusText(for: item)
        case .moreInfo: name = "More Info"
        case .watchlist:
            name = isWatchlistedForHero(item)
                ? "Remove from Watchlist"
                : "Add to Watchlist"
        case .next: name = "Next"
        }
        return Text(verbatim: "\(item.title), ") + Text(name)
    }

    private struct HeroActionAccessibility: ViewModifier {
        let actions: [(LocalizedStringResource, () -> Void)]
        func body(content: Content) -> some View {
            actions.reduce(AnyView(content)) { view, entry in
                AnyView(view.accessibilityAction(named: Text(entry.0), entry.1))
            }
        }
    }

    @ViewBuilder
    private func heroButtonVisual(_ button: HeroButton, for item: MediaItem, selected: Bool) -> some View {
        switch button {
        case .play:
            heroPill(selected: selected) {
                PlayResumeButtonLabel(
                    title: item.resumeProgressFraction != nil ? "Resume" : item.playActionTitle,
                    progress: item.resumeProgressFraction,
                    remainingText: item.resumeRemainingText,
                    seasonEpisodeText: item.opensExternalSource ? nil : HeroForegroundModelBuilder.seasonEpisodeButtonText(for: item),
                    onLight: selected || colorScheme == .light,
                    separatesEpisodeText: item.startsWatching,
                    systemImage: item.opensExternalSource ? "arrow.up.forward.app" : "play.fill"
                )
                .font(.body)
            }
        case .request:
            heroPill(selected: selected) {
                Label(requestTitle(for: item), systemImage: requestSystemImage(for: item))
                    .font(.body)
            }
        case .downloadStatus:
            heroPill(selected: selected) {
                downloadStatusLabel(for: item, selected: selected)
            }
        case .moreInfo:
            let prominent = isProminentPrimary(.moreInfo, for: item)
            heroPill(selected: selected) {
                if prominent {
                    Label("More Info", systemImage: "info.circle")
                        .font(.body)
                } else {
                    Image(systemName: "info.circle")
                        .font(.system(size: 28, weight: .semibold))
                        .frame(width: 34, height: 34)
                }
            }
        case .watchlist:
            let isWatchlisted = isWatchlistedForHero(item)
            heroPill(selected: selected) {
                Image(systemName: isWatchlisted ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 28, weight: .semibold))
                    .symbolEffect(.bounce, value: isWatchlisted)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel(
                isWatchlisted ? "Remove from Watchlist" : "Add to Watchlist"
            )
            .accessibilityValue(
                isWatchlisted ? "In Watchlist" : "Not in Watchlist"
            )
        case .next:
            heroPill(selected: selected) {
                Image(systemName: "chevron.forward")
                    .font(.system(size: 28, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
        }
    }

    @ViewBuilder
    private func heroPill<Content: View>(
        selected: Bool,
        @ViewBuilder _ label: () -> Content
    ) -> some View {
        let shape = Capsule(style: .continuous)
        let bright = selected
        let idleTint: Color = colorScheme == .light ? .black : .white
        label()
            .foregroundStyle(bright ? Color.black : idleTint)
            .transaction { $0.animation = nil }
            .padding(.horizontal, 30)
            .padding(.vertical, HeroForegroundPillView.labelVerticalInset)
            .frame(minHeight: HeroForegroundPillView.minimumHeight)
            .background {
                ZStack {
                    heroPillIdleBackground(shape: shape)
                        .opacity(bright ? 0 : 1)
                    shape.fill(.white).opacity(bright ? 1 : 0)
                }
                .transaction { $0.animation = nil }
            }
            .clipShape(shape)
            .scaleEffect(selected ? 1.06 : 1.0)
            .shadow(color: .black.opacity(selected ? 0.30 : 0), radius: selected ? 14 : 0, y: selected ? 8 : 0)
            .animation(.easeOut(duration: 0.16), value: selected)
    }

    @ViewBuilder
    private func heroPillIdleBackground(shape: Capsule) -> some View {
        if HeroForegroundConfig.useSwiftUIFlatChrome {
            shape
                .fill(Color(uiColor: HeroForegroundGlass.flatFill()))
                .overlay {
                    shape.stroke(
                        Color(uiColor: HeroForegroundGlass.flatBorder()),
                        lineWidth: HeroForegroundGlass.borderWidth
                    )
                }
        } else if #available(tvOS 26.0, *) {
            shape.fill(.clear)
                .glassEffect(.regular, in: shape)
        } else {
            shape.fill(.ultraThinMaterial)
        }
    }

    private func page(
        to toItem: Int, keepButton: Int, forward isForward: Bool, automatically: Bool = false
    ) {
        guard items.indices.contains(toItem), toItem != index else {
            HeroFocusDiagnostics.emit("page IGNORED to=\(toItem) keepButton=\(keepButton) forward=\(isForward) | \(hfState())")
            return
        }
        HeroFocusDiagnostics.emit("page BEGIN from=\(index) to=\(toItem) keepButton=\(keepButton) forward=\(isForward) | \(hfState())")
        let heroWasFocused = focus != nil
        HomePerfDiagnostics.emitLine("TRANSITION from=\(index) to=\(toItem) forward=\(isForward)")
        lastPageForward = isForward

        beginTransition()

        resetTrailer(stopPlayer: true)
        pendingTrailerAdvance = false
        index = toItem
        untouchedSlide.arrive(at: items[toItem].id, automatically: automatically)
        advanceToken &+= 1
        restartDwell()
        metadataVisible = false
        selectedButton = min(keepButton, max(0, buttons(for: items[toItem]).count - 1))

        if heroWasFocused {
            restoreFocusAfterPage()
        }
    }

    private func restartDwell() {
        dwellStart = .now
        pausedAt = nil
        trailerPausedAt = nil
        pendingTrailerAdvance = false
        resumeWork?.cancel()
        resumeWork = nil
    }

    private func resetTrailer(stopPlayer: Bool) {
        hasActiveTrailerSource = false
        pendingTrailerAdvance = false
        trailerPausedAt = nil
        trailerController.clearEndHandler(ownerID: "home-hero")
        if stopPlayer {
            trailerController.stopHero()
        }
    }

    private func noteInteraction() {
        untouchedSlide.viewerActed()
        guard settings.autoAdvance, items.count > 1 else { return }
        if pausedAt == nil {
            pausedAt = Date()
            runEpoch &+= 1
        }
        scheduleResume()
    }

    private func pauseWhileReceded() {
        guard settings.autoAdvance, items.count > 1 else { return }
        resumeWork?.cancel()
        resumeWork = nil
        if pausedAt == nil {
            pausedAt = Date()
            runEpoch &+= 1
        }
        trailerController.setPaused(true, surfaceRole: .home)
    }

    private func resumeFromRecede() {
        guard !trailerController.isFullScreen else { return }
        guard settings.autoAdvance, items.count > 1, pausedAt != nil else { return }
        if pendingTrailerAdvance {
            pendingTrailerAdvance = false
            pausedAt = nil
            advanceForward(automatically: true)
            return
        }
        if activeTrailerDuration > 0 {
            pausedAt = nil
            trailerController.setPaused(false, surfaceRole: .home)
        } else {
            restartDwell()
            trailerController.setPaused(false, surfaceRole: .home)
        }
        runEpoch &+= 1
    }

    private func scheduleResume() {
        resumeWork?.cancel()
        let work = DispatchWorkItem { resumeAutoAdvance() }
        resumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.resumeAfterIdle, execute: work)
    }

    private func resumeAutoAdvance() {
        guard !trailerController.isFullScreen else { return }
        guard let pausedAt else { return }
        guard !pausedForRows else { return }
        if pendingTrailerAdvance {
            pendingTrailerAdvance = false
            self.pausedAt = nil
            resumeWork = nil
            advanceForward(automatically: true)
            return
        }
        if activeTrailerDuration <= 0 {
            dwellStart = dwellStart.addingTimeInterval(Date().timeIntervalSince(pausedAt))
        }
        self.pausedAt = nil
        resumeWork = nil
        runEpoch &+= 1
    }

    private func advanceForward(automatically: Bool = false) {
        guard items.count > 1 else { return }
        let next = (index + 1) % items.count
        let destinationButtons = buttons(for: items[next]).count
        page(to: next, keepButton: destinationButtons - 1, forward: true, automatically: automatically)
    }

    private func beginTransition() {
        slideToken &+= 1
        let token = slideToken
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 280_000_000)
            guard slideToken == token else { return }
            withAnimation(.easeInOut(duration: 0.3)) { metadataVisible = true }
            HeroFocusDiagnostics.emit("metadata fade-in (token=\(token)) | \(hfState())")
        }
    }

    // MARK: - Paging dots

    @ViewBuilder
    private var pagingDots: some View {
        if items.count > 1 {
            HStack(spacing: Self.dotSpacing) {
                ForEach(HeroPagingDots.layout(count: items.count, index: index, maxVisible: Self.maxVisibleDots, edgeShrink: Self.edgeShrinkCount)) { dot in
                    pagingIndicator(active: dot.index == index, scale: Self.dotScale(for: dot.size))
                }
            }
            // A scrolling window briefly contains an extra dot, and the morph changes
            // the row's vertical center. Fix both dimensions to keep the capsule
            // steady.
            .frame(width: windowedRowWidth, height: Self.dotSize)
            .padding(.top, 10)
            .animation(.easeInOut(duration: Self.dotMorph), value: index)
            .accessibilityHidden(true)
        }
    }

    private static let dotSize = HeroPagingIndicatorMetrics.dotSize
    private static let dotSpacing = HeroPagingIndicatorMetrics.dotSpacing
    private static let activeDotWidth = HeroPagingIndicatorMetrics.activeWidth
    private static let dotMorph = HeroPagingIndicatorMetrics.morphDuration

    private static let maxVisibleDots = HeroPagingIndicatorMetrics.maxVisible
    private static let edgeShrinkCount = HeroPagingIndicatorMetrics.edgeShrink

    private var windowedRowWidth: CGFloat? {
        HeroPagingIndicatorMetrics.rowWidth(count: items.count)
    }

    private var dotTint: Color { colorScheme == .light ? .black : .white }

    private static func dotScale(for size: HeroPagingDots.Size) -> CGFloat {
        HeroPagingIndicatorMetrics.scale(for: size)
    }

    private func pagingIndicator(active: Bool, scale: CGFloat) -> some View {
        Capsule()
            .fill(dotTint.opacity(0.28))
            .overlay(alignment: .leading) {
                if active {
                    let state = activeDotGaugeState
                    HomeHeroPagingFill(
                        fraction: state.fraction,
                        remaining: state.remaining,
                        trackWidth: Self.activeDotWidth,
                        height: Self.dotSize,
                        tint: colorScheme == .light ? .black : .white,
                        rampKey: "\(index)-\(slideToken)-\(runEpoch)-\(settings.autoAdvance)-\(settings.autoAdvanceSeconds)-\(state.remaining != nil)"
                    )
                }
            }
            .frame(width: active ? Self.activeDotWidth : Self.dotSize * scale, height: Self.dotSize * scale)
            .clipShape(Capsule())
            .frame(width: active ? Self.activeDotWidth : Self.dotSize, height: Self.dotSize)
    }

    private var activeDotGaugeState: (fraction: CGFloat, remaining: TimeInterval?) {
        guard settings.autoAdvance else { return (1, nil) }
        let duration = max(1, Double(settings.autoAdvanceSeconds))
        let effectivePausedAt = pausedAt ?? trailerPausedAt
            ?? (isFrontmost && scenePhase == .active && !pausedForRows && !trailerController.isFullScreen ? nil : Date())
        let reference = effectivePausedAt ?? Date()
        let elapsed = max(0, reference.timeIntervalSince(dwellStart))
        let fraction = CGFloat(min(1, elapsed / duration))
        let remaining: TimeInterval? = effectivePausedAt == nil ? max(0, duration - elapsed) : nil
        return (fraction, remaining)
    }

    private enum HeroButton: Hashable {
        case play, request, downloadStatus, moreInfo, watchlist, next
    }

    private struct RequestStatusSignature: Equatable {
        let id: String
        let availability: MediaAvailabilityStatus?
    }

    private struct ArtworkResolutionKey: Equatable {
        let slideToken: Int
        let index: Int
        let policyIdentity: String
    }

    private struct ArtworkPrewarmKey: Equatable {
        let setToken: Int
        let policyIdentity: String
    }
}

struct HeroMetadataLine: View {
    let item: MediaItem
    @Environment(\.metadataTextScale) private var textScale
    @Environment(\.plozzShowsContentRatings) private var showsContentRatings

    var body: some View {
        let metadata = GenreDisplayFormatter.displayNames(for: item.genres)
        let badge = showsContentRatings ? item.ratingBadge : nil
        if badge != nil || !metadata.isEmpty {
            HStack(alignment: .center, spacing: 16 * textScale) {
                if let badge {
                    MediaBadgeChip(badge: badge)
                }
                if !metadata.isEmpty {
                    Text(metadata.joined(separator: "  ·  "))
                        .font(.system(size: PlozzTypography.heroMetadata.scaled(by: textScale).pointSize, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(textScale > 1 ? 2 : 1)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentTransition(.opacity)
                }
            }
        }
    }
}

struct HeroScheduleBadge: View {
    let text: LocalizedStringResource
    @Environment(\.metadataTextScale) private var textScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14 * textScale, style: .continuous)
        Text(text)
            .font(.system(size: PlozzTypography.heroSchedule.scaled(by: textScale).pointSize, weight: .semibold))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 18 * textScale)
            .padding(.vertical, 10 * textScale)
            .background {
                if #available(tvOS 26.0, *) {
                    shape.fill(.regularMaterial)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .overlay { shape.stroke(Color.primary.opacity(0.16), lineWidth: textScale) }
            .contentTransition(.opacity)
            .accessibilityLabel(text)
    }
}

private struct HomeHeroPagingFill: UIViewRepresentable {
    let fraction: CGFloat
    let remaining: TimeInterval?
    let trackWidth: CGFloat
    let height: CGFloat
    let tint: UIColor
    let rampKey: String

    final class Coordinator {
        let fill = CALayer()
        var lastKey: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.addSublayer(context.coordinator.fill)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let fill = context.coordinator.fill
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.backgroundColor = tint.cgColor
        HeroPagingGauge.prepare(fill, height: height, midY: height / 2)
        CATransaction.commit()
        guard context.coordinator.lastKey != rampKey else { return }
        context.coordinator.lastKey = rampKey
        if let remaining {
            HeroPagingGauge.animate(fill, from: fraction, remaining: remaining, trackWidth: trackWidth, height: height)
        } else {
            HeroPagingGauge.setStatic(fill, fraction: fraction, trackWidth: trackWidth, height: height)
        }
    }
}
#endif
