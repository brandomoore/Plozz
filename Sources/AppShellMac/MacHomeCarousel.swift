#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import HeroKit
import HomeBrowseKit
import SharedRendering
import SwiftUI

extension MacLibrary {
    var accountLibraries: [AggregatedLibrary] {
        libraries.map {
            AggregatedLibrary(library: $0, account: account, sourceName: sourceName)
        }
    }

    var sourceChoices: [AggregatedLibrary] {
        AggregatedLibrary.sourceChoices(for: account, in: accountLibraries)
    }

    var homeLibraries: [AggregatedLibrary] {
        ([self] + additional).flatMap { owner in
            owner.accountLibraries.filter { entry in
                !entry.library.isMusic && !entry.isRetiredCollectionShortcut && home.isVisibleOnHome(entry)
            }
        }
    }

    var heroLibraries: [AggregatedLibrary] {
        homeLibraries.filter { $0.library.kind == .movie || $0.library.kind == .series }
    }

    var pendingHomeFeeds: Set<HomeRowKind> {
        var loading = feeds.loadingRows
        if !loaded && !feeds.refreshing { loading.formUnion([.continueWatching, .recentlyAdded, .libraries]) }
        if hasWatchlist, feeds.watchlist == nil, !feeds.watchlistFailed { loading.insert(.watchlist) }
        return loading
    }

    var awaitingHeroFeeds: Bool {
        HomeHeroLaunchPolicy.isAwaitingSources(settings: hero.effectiveSettings, loadingRows: pendingHomeFeeds)
    }

    var macFeaturedSources: [HeroSourceKind] {
        HeroSourceKind.allCases.filter {
            $0 == .continueWatching || $0 == .recentlyAdded
                || ($0 == .randomFromLibrary && !heroLibraries.isEmpty)
                || ($0 == .watchlist && hasWatchlist)
                || ($0 == .featured && hero.allowsDiscovery)
                || ($0 == .collection && (!hero.settings.collections.isEmpty || ([self] + additional).contains {
                    let flags = ($0.provider as? any CapabilityReporting)?.capabilities ?? .videoOnly
                    return flags.contains(.libraryCollections) || flags.contains(.personalCollections)
                }))
        }
    }

    var heroRandomKey: HeroRandomRollStore.Key? {
        let settings = hero.effectiveSettings
        guard active, settings.isActive, settings.isEnabled(.randomFromLibrary),
              !feeds.loadingRows.contains(.libraries) else { return nil }
        let libraries = HeroRandomLibrarySelection.resolve(heroLibraries, settings: settings, isVisible: home.isVisibleOnHome)
        guard !libraries.isEmpty else { return nil }
        return .init(libraries: libraries, limit: settings.maxItems, hideWatched: settings.hideWatched,
                     scope: "\(profileID):\(playback.trackerWatchHistory.revision)")
    }

    func randomTitles(for key: HeroRandomRollStore.Key) async -> [MediaItem] {
        guard key == heroRandomKey else { return [] }
        let owners = Set(key.libraries.map(\.accountID)).compactMap { source($0) }
        let providers = Dictionary(uniqueKeysWithValues: owners.filter(\.authorized).map { ($0.account.id, $0.provider) })
        let items = await randomRolls.items(for: key) {
            let limit = HeroCandidatePool.requestLimit(finalLimit: key.limit, hideWatched: key.hideWatched)
            return await HeroRandomLibraryLoader.load(libraries: key.libraries, limit: limit) { library, limit in
                guard let provider = providers[library.accountID] else { return [] }
                do {
                    let page = try await provider.items(
                        in: library.libraryID, kind: library.kind,
                        page: PageRequest(startIndex: 0, limit: limit, sort: .init(field: .random, direction: .descending))
                    )
                    return page.items.filter { !key.hideWatched || !$0.hasBeenPlayed }
                        .map { $0.taggingSource(library.accountID).taggingLibrary(library.libraryID) }
                } catch {
                    if !Task.isCancelled { PlozzLog.app.error("Could not load random Home titles from a library.") }
                    return []
                }
            }
        }
        guard !Task.isCancelled, key == heroRandomKey else { return [] }
        let authorized = Set(owners.filter(\.authorized).map(\.account.id))
        return items.filter { $0.sourceAccountID.map(authorized.contains) == true }
    }

    func featuredTitles(saved: [MediaItem], random: [MediaItem] = [], external: HeroFreshnessCandidatePool = .empty,
                        retaining selectedID: String? = nil) -> [MediaItem] {
        guard active else { return [] }
        let live = HomeHeroLaunchPolicy.content(.init(continueWatching: continuing, latest: recent, watchlist: saved),
                                               awaitingLiveContinueWatching: false, loadingRows: feeds.loadingRows)
        let pool = HeroFreshnessCandidatePool(buckets: external.buckets + [
            .init(source: .continueWatching, items: live.continueWatching),
            .init(source: .recentlyAdded, items: live.latest),
            .init(source: .watchlist, items: live.watchlist),
            .init(source: .randomFromLibrary, items: random)
        ])
        return pool.select(settings: hero.effectiveSettings, freshness: feeds.heroFreshness ?? .disabled,
                           watchMutations: feeds.heroMutations, retaining: selectedID)
    }
}

struct MacHomeSettings: View {
    let library: MacLibrary
    @Environment(MacSession.self) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            MacSettingsSection(title: "Continue Watching", systemImage: "play.circle") {
                MacContinueWatchingSettings(library: library)
            }
            MacSettingsSection(title: "Home rows", systemImage: "rectangle.grid.1x2") {
                Button("Customize Home", systemImage: "slider.horizontal.3") {
                    guard session.canEditHome(in: library) else { return }
                    library.editHomeRequested = true
                    openWindow(id: "main")
                }
                .disabled(!session.canEditHome(in: library) || MacNavigationPlan(library: library).shortcut(for: .home) == nil)
                .macSetting("home-row-arrangement")
                Toggle("Hide watched in Recently Added", isOn: Binding(
                    get: { library.home.visibility.hideWatchedRecentlyAdded },
                    set: library.home.setHideWatchedRecentlyAdded
                )).macSetting("home-hide-watched-recently-added")
                DisclosureGroup("Card labels") {
                    MacCaptionPicker(cards: library.cards, view: .home)
                    MacCaptionPicker(cards: library.cards, view: .homeLibraries)
                }.macSetting("home-labels")
            }
            MacHomeHeroSettings(library: library)
        }
    }
}

struct MacHomeHeroSettings: View {
    let library: MacLibrary

    var body: some View {
        @Bindable var hero = library.hero
        let libraries = library.heroLibraries
        Group {
            MacSettingsSection(title: "Hero", systemImage: "rectangle.stack") {
                Toggle("Show hero", isOn: $hero.settings.isEnabled)
                    .macSetting("hero-enabled")
                if hero.settings.isEnabled {
                    Toggle("Hide watched titles", isOn: $hero.settings.hideWatched)
                        .macSetting("hero-hide-watched")
                    LabeledContent("Items to show") {
                        Text(hero.settings.maxItems, format: .number).monospacedDigit().accessibilityHidden(true)
                        Stepper("Items to show", value: $hero.settings.maxItems, in: HeroSettings.maxItemsRange)
                            .labelsHidden()
                    }
                    .macSetting("hero-items")
                    Toggle("Advance automatically", isOn: $hero.settings.autoAdvance)
                        .macSetting("hero-auto-advance")
                    if hero.settings.autoAdvance {
                        let interval = Text(Duration.seconds(hero.settings.autoAdvanceSeconds), format: .units(allowed: [.seconds]))
                        LabeledContent("Seconds per item") {
                            interval.monospacedDigit().accessibilityHidden(true)
                            Stepper("Seconds per item", value: $hero.settings.autoAdvanceSeconds, in: HeroSettings.autoAdvanceRange)
                                .labelsHidden().accessibilityValue(interval)
                        }
                        .macSetting("hero-advance-seconds")
                    }
                }
            }
            if hero.settings.isEnabled {
                MacSettingsSection(title: "Appearance", systemImage: "textformat.size") {
                    Toggle("Show ratings", isOn: $hero.settings.showsRatings)
                        .macSetting("hero-ratings")
                    MacHeaderControls(logo: $hero.settings.logoSize, text: $hero.settings.textSize,
                                      ratings: $hero.settings.ratingPreferences, homeRatings: hero.settings.showsRatings)
                }
                MacSettingsSection(title: "Hero content sources", systemImage: "square.stack") {
                    ForEach(library.macFeaturedSources) { source in
                        Toggle(isOn: Binding(get: { hero.effectiveSettings.isEnabled(source) }, set: { enabled in
                            guard source != .featured || hero.allowsDiscovery else { return }
                            hero.settings.setEnabled(source, enabled: enabled)
                        })) {
                            Text(source.displayName)
                        }
                        .macSetting("hero-source-\(source.rawValue)")
                    }
                    MacHeroSourceOptions(library: library)
                }
                if hero.settings.isEnabled(.randomFromLibrary), !libraries.isEmpty {
                    MacSettingsSection(title: HeroSourceKind.randomFromLibrary.displayName, systemImage: "shuffle") {
                        let keys = Set(libraries.map(\.key))
                        Toggle("All libraries on Home", isOn: Binding(
                            get: { hero.settings.randomLibraryKeys.isEmpty },
                            set: { hero.settings.randomLibraryKeys = $0 ? [] : keys }
                        ))
                        .macSetting("hero-all-libraries")
                        if !hero.settings.randomLibraryKeys.isEmpty {
                            ForEach(libraries) { entry in
                                Toggle(isOn: Binding(get: { hero.settings.randomLibraryKeys.contains(entry.key) },
                                                     set: { enabled in
                                    if enabled { hero.settings.randomLibraryKeys.insert(entry.key) }
                                    else { hero.settings.randomLibraryKeys.remove(entry.key) }
                                })) {
                                    Text(verbatim: "\(entry.serverName) · ") + entry.library.displayName
                                }
                                .disabled(hero.settings.randomLibraryKeys.intersection(keys) == [entry.key])
                            }
                        }
                    }
                }
            }
        }
    }
}

struct MacHeroSlide {
    let id: UUID
    let picture: MacHeroPicture
    let forward: Bool
}

struct MacSlidingBackdrop: View {
    let slide: MacHeroSlide
    let outgoing: Image?
    let completion: () -> Void
    @State private var progress: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let x = HomeHeroMotion.offsets(width: proxy.size.width, progress: progress, forward: slide.forward)
            ZStack {
                panel(slide.picture.image, size: proxy.size, offset: x.incoming)
                if let outgoing {
                    panel(outgoing, size: proxy.size, offset: x.outgoing)
                        .opacity(1 - progress)
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width > 0 && $0.size.height > 0 } action: { ready in
            guard ready, progress == 0 else { return }
            withAnimation(HomeHeroMotion.slide, completionCriteria: .removed) {
                progress = 1
            } completion: { completion() }
        }
    }

    private func panel(_ image: Image, size: CGSize, offset: CGFloat) -> some View {
        let picture = DesktopHomeHero.artwork(image)
        return HomeHeroMotion.panel(size: size, offset: offset) { picture } edge: { picture }
    }
}

struct MacHomeCarousel: View {
    @Environment(\.macEditingHome) private var editingHome
    let titles: [MediaItem]
    let settings: HeroSettings
    let obscured: Bool
    let reduceMotion: Bool
    @Environment(MacSession.self) private var session
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.appearsActive) private var active
    @Binding var selectedID: String?
    @State private var snapshot = ContinuousClock.now
    @State private var visible = false
    @State private var dwellStart = Date()
    @State private var pointer = HeroPointerActivity()
    @State private var selections: [Selection] = []
    @State private var slide: MacHeroSlide?
    @State private var landed: (selection: Selection, picture: MacHeroPicture)?
    @State private var verified: (request: MacHeroLibraryRequest, copy: MediaItem)?
    @State private var foregroundVisible = true
    @State private var untouchedSlide = HeroUntouchedSlide()
    @FocusState private var focused: Bool

    private struct Selection: Equatable {
        let id = UUID()
        let target: String
        let forward: Bool
        let artwork: MacEpisodeArtwork
        let lookup: MacArtworkLookup?
        let owner: UUID?
        let automatic: Bool
    }

    @State private var unavailableMovie: DetailInventoryTarget.ID?

    private struct Dwell: Equatable {
        let start: Date
        let seconds: TimeInterval
        let current: String
        let next: String
    }

    var body: some View {
        if let original = titles.first(where: { $0.stablePresentationID == selectedID }) ?? titles.first {
            let item = session.library?.refreshedItem(original, since: snapshot) ?? original
            let index = titles.firstIndex { $0.stablePresentationID == item.stablePresentationID } ?? 0
            let canPage = titles.count > 1 && !obscured && !session.busy && session.player?.isMusic != false
                && !session.choosingServer && !session.importing && session.unlockRequest == nil && session.failure == nil
            let running = canPage && settings.autoAdvance && !reduceMotion && !voiceOver
                && visible && active && !focused && session.player == nil
            let dwell = running && !pointer.isPaused && selections.isEmpty
                ? Dwell(start: dwellStart, seconds: dwellDuration, current: item.stablePresentationID,
                        next: titles[(index + 1) % titles.count].stablePresentationID) : nil
            let valid = selections.first.map(isValid) ?? true
            let request = canPage && valid ? selections.first : nil
            let lookup = session.unlockRequest == nil ? MacHeroLibraryRequest(item, in: session.library) : nil
            let backdrop = landed.flatMap { $0.selection.target == item.stablePresentationID && isValid($0.selection) ? $0.picture : nil }
            let hero = MacHero(item: item, detail: false, libraryTarget: verified?.request == lookup ? verified?.copy : nil,
                    movieUnavailable: unavailableMovie != nil
                        && preparedPlay(verified?.request == lookup ? verified?.copy ?? item : item)?.id == unavailableMovie,
                    preparedBackdrop: backdrop,
                    pager: titles.count > 1 ? MacHeroPager(
                index: index, titles: titles, spoilers: session.spoilers,
                gauge: pointer.frozenGauge ?? gauge(running: running, at: .now)
            ) { target in
                guard canPage, let destination = titles.firstIndex(where: { $0.stablePresentationID == target.stablePresentationID })
                else { return }
                select(target, forward: destination > navigationIndex)
            } : nil, slide: valid ? slide : nil, ambientEnabled: !obscured && visible && selections.isEmpty,
                    foregroundVisible: foregroundVisible || !valid,
                    finishSlide: finishSlide)
            .task(id: lookup) {
                verified = nil
                guard let lookup, let root = session.library, session.viewer === root.viewer,
                      let copy = await lookup.resolve(in: root), !Task.isCancelled,
                      session.library === root, session.viewer === root.viewer, session.unlockRequest == nil else { return }
                verified = (lookup, copy)
            }
            .overlay {
                if titles.count > 1 && !editingHome {
                    HStack(spacing: 0) {
                        MacHeroArrow(forward: false) { page(forward: false) }
                        Spacer(minLength: 0)
                        MacHeroArrow(forward: true) { page(forward: true) }
                    }
                    .padding(.horizontal, DesktopHomeHero.arrowInset)
                    .disabled(!canPage)
                }
            }
            .focused($focused)
            .onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
            let presentation = hero
            .observeHeroExposure(item: item, isVisible: visible && active && !obscured && foregroundVisible && slide == nil,
                                 scopeID: session.library.map(ObjectIdentifier.init)) { exposed in
                guard let library = session.library, session.unlockRequest == nil else { return }
                await library.feeds.prepareExposureHistory(in: library)
                guard !Task.isCancelled, session.library === library, library.active else { return }
                await library.feeds.recordExposure(exposed)
            }
            .detailInventoryPreparation(
                after: HeroInventoryPreparation.delay, prepareFile: session.preparePlaybackFile,
                unavailableMovie: $unavailableMovie
            ) {
                preparedPlay(verified?.request == lookup ? verified?.copy ?? item : item)
            }
            .onChange(of: item.stablePresentationID, initial: true) { _, id in
                if selectedID != id { cancelSlide(); commit(id) }
            }
            .onChange(of: valid) { if !valid { cancelSlide() } }
            .onChange(of: backdrop == nil) { if backdrop == nil { landed = nil } }
            .onChange(of: session.library.map(ObjectIdentifier.init)) { cancelSlide() }
            .onChange(of: session.library?.feeds.snapshotRevision) { snapshot = .now }
            .onChange(of: canPage) { if !canPage { cancelSlide() } }
            .onChange(of: reduceMotion) {
                guard reduceMotion, let destination = selections.last else { return }
                cancelSlide()
                if canPage, isValid(destination), destination.target != selectedID { commit(destination.target) }
            }
            .onDisappear { cancelSlide() }
            presentation
            .background {
                if let request, slide == nil, request.target != selectedID,
                   let destination = titles.first(where: { $0.stablePresentationID == request.target }) {
                    MacPreferredArtwork(item: destination, area: .home, placements: [.homeHero],
                                        local: request.artwork.candidates, loading: .waitForSelection) { candidates in
                        MacArtwork(candidates: candidates, maxPixels: 2560, blurred: request.artwork.blurred,
                                   prefersLandscape: true) { bitmap, reference, unavailable in
                            Color.clear.onChange(of: bitmap != nil || unavailable, initial: true) { _, ready in
                                if ready { prepare(request, picture: MacHeroPicture(bitmap, reference)) }
                            }
                        }
                    }
                    .id(request.id)
                    .allowsHitTesting(false)
                }
            }
            .onChange(of: running) {
                if !running, preparingAutomatic { cancelSlide() }
                resetDwell()
            }
            .onChange(of: dwellDuration) { _, seconds in
                if seconds > 0, session.ambient.trailer.isReady { resetDwell() }
            }
            .onChange(of: settings.autoAdvanceSeconds) { _, _ in resetDwell() }
            .background {
                if canPage && active && visible && session.player == nil {
                    MacHeroTrackingArea(page: { forward, isRepeat in
                        if !isRepeat || selections.isEmpty { page(forward: forward) }
                    }) { inside in
                        guard running else { return }
                        let now = Date()
                        if inside {
                            if !pointer.isPaused { untouchedSlide.viewerActed() }
                            pointer.recordMovement(at: now, gauge: gauge(running: true, at: now))
                        } else { resume(pointer.resume(at: now)) }
                    }
                }
            }
            .task(id: pointer.pauseID) {
                let pause = pointer.pauseID
                while let deadline = pointer.resumeDeadline, pause == pointer.pauseID {
                    do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                    catch { return }
                    guard !Task.isCancelled, pause == pointer.pauseID else { return }
                    resume(pointer.resumeIfIdle(at: .now))
                }
            }
            .task(id: dwell) { await advance(after: dwell) }
        }
    }

    private func preparedPlay(_ item: MediaItem) -> DetailInventoryTarget? {
        guard visible, active, !obscured, !editingHome, selections.isEmpty,
              focused || untouchedSlide.allowsPreparation(of: selectedID ?? ""),
              !session.switchingProfile, !session.offlineMode, !session.busy, session.player == nil,
              let play = MacHeroPlayback.knownTarget(for: item, session: session),
              let provider = session.library?.source(play.sourceAccountID)?.provider else { return nil }
        return DetailInventoryTarget(play, provider: provider, profileID: session.profileID)
    }

    private var dwellDuration: TimeInterval {
        let trailer = session.ambient.trailer
        return HeroTrailerTimeline.duration(autoAdvanceSeconds: settings.autoAdvanceSeconds,
                                            mode: trailer.activeSurfaceRole == .home && trailer.isReady ? .trailer : .off,
                                            trailerDuration: trailer.duration)
    }

    private func advance(after dwell: Dwell?) async {
        guard let dwell else { return }
        let deadline = dwell.start.addingTimeInterval(dwell.seconds)
        do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
        catch { return }
        guard !Task.isCancelled, !pointer.isPaused, dwellStart == dwell.start, selections.isEmpty,
              selectedID == dwell.current, let next = titles.first(where: { $0.stablePresentationID == dwell.next }) else { return }
        select(next, forward: true, automatic: true)
    }

    private func gauge(running: Bool, at now: Date) -> HeroGaugeState {
        if running, !selections.isEmpty { return HeroGaugeState(fraction: 0, remaining: nil) }
        return .resolve(autoAdvance: running, dwellStart: dwellStart,
                        dwellDuration: dwellDuration, now: now)
    }

    private var preparingAutomatic: Bool {
        guard let first = selections.first else { return false }
        return first.automatic && slide == nil && selectedID != first.target
    }

    private var navigationIndex: Int {
        let origin = preparingAutomatic ? selectedID : selections.last?.target ?? selectedID
        return titles.firstIndex { $0.stablePresentationID == origin } ?? 0
    }

    private func page(forward: Bool) {
        let target = (navigationIndex + (forward ? 1 : titles.count - 1)) % titles.count
        select(titles[target], forward: forward)
    }

    private func select(_ item: MediaItem, forward: Bool, automatic: Bool = false) {
        let item = session.library?.refreshedItem(item, since: snapshot) ?? item
        if preparingAutomatic { selections.removeAll() }
        let id = item.stablePresentationID
        guard id != (selections.last?.target ?? selectedID) else {
            if selections.isEmpty { restartSlideDwell() }
            return
        }
        if reduceMotion {
            cancelSlide()
            commit(id, automatically: automatic)
        } else {
            let artwork = MacEpisodeArtwork(hero: item, session: session)
            selections.append(Selection(target: id, forward: forward, artwork: artwork,
                                        lookup: lookup(item, artwork), owner: session.library?.artwork.id, automatic: automatic))
        }
    }

    private func lookup(_ item: MediaItem, _ artwork: MacEpisodeArtwork) -> MacArtworkLookup? {
        MacArtworkLookup.lookup(item, area: .home, placements: [.homeHero], local: artwork.candidates,
                                session: session, locale: locale)
    }

    private func isValid(_ request: Selection) -> Bool {
        guard let original = titles.first(where: { $0.stablePresentationID == request.target }),
              let item = session.library?.refreshedItem(original, since: snapshot),
              session.library?.artwork.id == request.owner, session.library?.active == true,
              lookup(item, request.artwork) == request.lookup else { return false }
        for case let .networkFile(file) in request.artwork.candidates {
            guard let library = session.library, library.shares?.artwork.owner(for: file, in: library) != nil else { return false }
        }
        return MacEpisodeArtwork(hero: item, session: session) == request.artwork
    }

    private func prepare(_ request: Selection, picture: MacHeroPicture?) {
        guard selections.first == request, slide == nil, isValid(request) else { return }
        guard let picture else {
            selections.removeFirst()
            commit(request.target, automatically: request.automatic)
            return
        }
        slide = MacHeroSlide(id: request.id, picture: picture, forward: request.forward)
        withAnimation(.easeInOut(duration: HomeHeroMotion.duration / 2)) { foregroundVisible = false }
    }

    private func finishSlide(_ completed: MacHeroSlide) {
        guard slide?.id == completed.id, let request = selections.first, request.id == completed.id, isValid(request) else { return }
        landed = (request, completed.picture)
        slide = nil
        selectedID = request.target
        untouchedSlide.arrive(at: request.target, automatically: request.automatic)
        withAnimation(HomeHeroMotion.reveal, completionCriteria: .removed) {
            foregroundVisible = true
        } completion: {
            guard selections.first?.id == completed.id else { return }
            selections.removeFirst()
            restartSlideDwell()
        }
    }

    private func cancelSlide() {
        selections.removeAll()
        slide = nil
        foregroundVisible = true
    }

    private func commit(_ id: String, automatically: Bool = false) {
        landed = nil
        selectedID = id
        untouchedSlide.arrive(at: id, automatically: automatically)
        restartSlideDwell()
    }

    private func restartSlideDwell() {
        dwellStart = .now
        pointer.resetSlide(at: dwellStart)
    }

    private struct MacHeroArrow: View {
        let forward: Bool
        let action: () -> Void
        @State private var hovered = false
        @FocusState private var focused: Bool

        var body: some View {
            let label = forward ? Text("Next") : Text("Previous")
            Button(action: action) {
                Image(systemName: forward ? "chevron.compact.right" : "chevron.compact.left")
                    .font(.largeTitle)
                    .frame(width: DesktopHomeHero.arrowSize.width, height: DesktopHomeHero.arrowSize.height)
                    .contentShape(.rect)
            }
            .buttonStyle(ArrowStyle(emphasized: hovered || focused))
            .focused($focused)
            .onHover { hovered = $0 }
            .accessibilityIdentifier(forward ? "home-hero-next" : "home-hero-previous")
            .accessibilityLabel(label)
            .help(label)
        }

        private struct ArrowStyle: ButtonStyle {
            let emphasized: Bool
            @Environment(\.themePalette) private var palette
            @Environment(\.colorSchemeContrast) private var contrast
            @Environment(\.macReduceTransparency) private var opaque
            @Environment(\.legibilityWeight) private var weight
            @Environment(\.isEnabled) private var enabled

            func makeBody(configuration: Configuration) -> some View {
                let active = enabled && (emphasized || configuration.isPressed)
                let solid = opaque || contrast == .increased
                configuration.label
                    .fontWeight(weight == .bold ? .semibold : .regular)
                    .foregroundStyle(active || solid ? Color.white : palette.primaryText.opacity(0.8))
                    .shadow(color: palette.isLight && !active && !solid ? .white : .black.opacity(0.85), radius: 2)
                    .background {
                        if active || solid {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color(white: 0.15).opacity(solid || configuration.isPressed ? 1 : 0.55))
                                .padding(.horizontal, 12).padding(.vertical, 10)
                        }
                    }
            }
        }
    }

    private func resume(_ result: HeroPointerActivity.Resumption?) {
        if let result { dwellStart += result.pausedDuration }
    }

    private func resetDwell() {
        pointer.reset()
        dwellStart = .now
    }
}

struct MacHeroTrackingArea: NSViewRepresentable {
    let page: (Bool, Bool) -> Void
    let movement: (Bool) -> Void

    final class Surface: NSView {
        var page: ((Bool, Bool) -> Void)?
        var movement: ((Bool) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, window === event.window, window.attachedSheet == nil,
                      NSApp.modalWindow == nil, let page, !isHiddenOrHasHiddenAncestor,
                      !(window.firstResponder is NSText), !(window.firstResponder is NSControl),
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      event.specialKey == .leftArrow || event.specialKey == .rightArrow else { return event }
                page(event.specialKey == .rightArrow, event.isARepeat)
                return nil
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { movement?(true) }
        override func mouseMoved(with event: NSEvent) { movement?(true) }
        override func mouseExited(with event: NSEvent) { movement?(false) }
    }

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow,
                                                                  .mouseEnteredAndExited, .mouseMoved],
                                            owner: view, userInfo: nil))
        return view
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.page = page
        view.movement = movement
    }

    static func dismantleNSView(_ view: Surface, coordinator: ()) {
        view.page = nil
        view.movement = nil
    }
}

struct MacHeroProgress: NSViewRepresentable {
    let gauge: HeroGaugeState
    let tint: Color

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.addSublayer(context.coordinator)
        return view
    }

    func makeCoordinator() -> CALayer { CALayer() }

    func updateNSView(_ view: NSView, context: Context) {
        let fill = context.coordinator
        let height = HeroPagingIndicatorMetrics.dotSize
        let width = HeroPagingIndicatorMetrics.activeWidth
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.backgroundColor = tint.resolve(in: context.environment).cgColor
        HeroPagingGauge.prepare(fill, height: height, midY: height / 2)
        CATransaction.commit()
        if let remaining = gauge.remaining {
            HeroPagingGauge.animate(fill, from: gauge.fraction, remaining: remaining, trackWidth: width, height: height)
        } else {
            HeroPagingGauge.setStatic(fill, fraction: gauge.fraction, trackWidth: width, height: height)
        }
    }
}
#endif
