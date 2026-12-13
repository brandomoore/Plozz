#if os(iOS)
import AppRuntime
import AVFoundation
import CarPlay
import Combine
import CoreModels
import CoreNetworking
import CoreSecureStore
import CoreUI
import EnginePlozzigen
import FeatureLiveTVCore
import FeaturePlayback
import MediaPlayer
import Observation

extension PlozziOSCarPlayVideoBrowser {
    func liveTV() -> CPListTemplate {
        var catalog: CarPlayLiveCatalog?
        var displayed: [(CPListItem, LiveTVPrototypeChannel)] = []
        weak var list: CPListTemplate?
        let template = pagedList(String(localized: "Live TV"), empty: String(localized: "No channels available."), afterDisplay: { [self] start in
            guard let source = catalog, source.validateScope() else { throw AppError.accessRestricted }
            let rows = displayed
            HandoffDiagnostics.emit("homeview LIVE_TV pageDisplayed rows=\(rows.count)")
            do {
                try await source.loadPrograms(start: start, count: pageSize)
            } catch {
                try check()
                guard source.validateScope() else { throw AppError.accessRestricted }
                PlozzLog.app.error("HomeView Live TV listings could not be updated.")
                return
            }
            try check()
            guard source.validateScope() else { throw AppError.accessRestricted }
            for (row, channel) in rows where source.allows(channel) {
                if let title = source.model.currentProgram(for: channel.id)?.title { row.setDetailText(title) }
            }
        }) { [self] start in
            displayed = []
            if catalog?.valid != true {
                HandoffDiagnostics.emit("homeview LIVE_TV catalogBegin")
                try await enrollLiveServers()
                try check()
                let source = try CarPlayLiveCatalog(browser: self)
                catalog = source
                source.onInvalidate = { [weak list] in
                    if let list { Self.refresh(list) }
                }
                try await source.load()
                try check()
                HandoffDiagnostics.emit("homeview LIVE_TV catalogReady channels=\(source.channels.count)")
            }
            guard let catalog, catalog.validateScope() else { throw AppError.accessRestricted }
            return localPage(catalog.channels, start: start) { channel in
                guard catalog.allows(channel) else { return nil }
                let program = catalog.model.currentProgram(for: channel.id)
                let row = selectionRow(channel.name, detail: program?.title ?? channel.category) { [weak self] done in
                    guard let self, let scene = self.scene, self.current else { done(); return }
                    guard catalog.validateScope(), catalog.allows(channel), catalog.network.allowsPlayback,
                          !catalog.guideOnly(channel) else { done(); scene.showFailure(); return }
                    let live = PlozziOSCarPlayVideoLivePlayer(catalog: catalog, channel: channel)
                    scene.videoPlayback.playLive(live, processed: done) { [weak scene] message in scene?.showFailure(message) }
                }
                if catalog.guideOnly(channel) { row.isEnabled = false } else { configurePlayback(row) }
                displayed.append((row, channel))
                return row
            }
        }
        list = template
        return template
    }

    private func enrollLiveServers() async throws {
        try check()
        guard app.isLiveTVProfileAuthorized,
              PlozziOSTabShell.configuredDestinations(appModel: app).contains(.liveTV) else { throw AppError.accessRestricted }
        let profile = app.profiles.activeProfileID
        let namespace = app.profiles.activeNamespace
        let store = LiveTVSourceStorage.approvalAwareStore(profileID: profile, namespace: namespace)
        let configured = Set(try store.load().servers.map(\.accountID))
        let choices = app.accountsProviders.liveTVServerChoices.filter { !configured.contains($0.id) }
        guard !choices.isEmpty else { return }
        let suppression = LiveTVServerEnrollmentSuppressionStore(profileID: profile, namespace: namespace)
        await LiveTVServerEnrollmentCoordinator().refresh(
            choices: choices, resolver: app.accountsProviders.liveTVProviderResolver(), store: store,
            suppressedAccountIDs: { try suppression.suppressedAccountIDs() },
            isAuthorized: { [weak self] in
                guard let self else { return false }
                return self.current && self.app.isLiveTVProfileAuthorized
                    && PlozziOSTabShell.configuredDestinations(appModel: self.app).contains(.liveTV)
            }, diagnosticProfileID: profile
        )
    }
}

@MainActor
final class CarPlayLiveCatalog {
    let browser: PlozziOSCarPlayVideoBrowser
    let model: LiveTVPrototypeModel
    let imports: LiveTVPrototypeImportModel
    let library: LiveTVLibraryRuntime
    let network: LiveTVMobileNetworkController
    let profile: String
    let resolver: LiveTVServerProviderResolver
    private let store: any LiveTVSourcesStoring
    private let approvals: LiveTVSourceApprovalStore
    private let configuration: LiveTVSourcesConfiguration
    private let grant: LiveTVSourceAuthorization
    private let preferences: LiveTVPreferencesStore
    private let visibility: LiveTVPreferences
    private var libraryStamp: UUID?
    private var libraryScope: String?
    private var libraryChannels: [LiveTVPrototypeChannel] = []
    private var notifications: [AnyCancellable] = []
    private(set) var valid = true
    private(set) var channels: [LiveTVPrototypeChannel] = []
    var onInvalidate: (() -> Void)?
    var onPlayerInvalidated: (() -> Void)?

    init(browser: PlozziOSCarPlayVideoBrowser) throws {
        let app = browser.app
        guard browser.current, app.isLiveTVProfileAuthorized,
              PlozziOSTabShell.configuredDestinations(appModel: app).contains(.liveTV) else { throw AppError.accessRestricted }
        self.browser = browser
        profile = app.profiles.activeProfileID
        let namespace = app.profiles.activeNamespace
        store = LiveTVSourceStorage.approvalAwareStore(profileID: profile, namespace: namespace)
        approvals = LiveTVSourceApprovalStore(profileID: profile, namespace: namespace)
        let raw = try store.load()
        grant = try approvals.authorization(context: .init(profiles: app.profiles), configuration: raw)
        configuration = grant.filtering(raw)
        preferences = LiveTVPreferencesStore(namespace: namespace)
        visibility = try preferences.load()
        model = LiveTVPrototypeModel(now: Date(), scenario: .noGuide, channels: [], preferencesStore: preferences)
        library = LiveTVLibraryStorage.runtime(profileID: profile, profiles: app.profiles)
        network = LiveTVMobileNetworkController(store: LiveTVViewSettingsStore(namespace: namespace))
        resolver = app.accountsProviders.liveTVProviderResolver()
        let cache = try LiveTVCatalogStorage.cache(profileID: profile)
        imports = LiveTVPrototypeImportModel(
            configuration: configuration, loader: LiveTVCatalogStorage.loader(profileID: profile, namespace: namespace),
            serverProviderResolver: resolver, cache: cache, catalogIsAuthorized: { [weak browser, store, approvals, grant, configuration] in
                guard let browser, browser.current, browser.app.isLiveTVProfileAuthorized,
                      let raw = try? store.load(),
                      let now = try? approvals.authorization(context: .init(profiles: browser.app.profiles), configuration: raw)
                else { return false }
                return now == grant && now.filtering(raw) == configuration
            }
        )
        network.start()
        for name in [Notification.Name.plozzLiveTVSourceApprovalsDidChange, .plozzLiveTVPortableStateDidChange,
                     .plozzLiveTVPortableStateDidApply, .plozzLiveTVPreferencesDidChange] {
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] event in
                guard let self, name == .plozzLiveTVPreferencesDidChange || event.object as? String == nil
                        || event.object as? String == self.profile else { return }
                let identityChanged = name == .plozzLiveTVPortableStateDidApply
                if identityChanged || !self.validateScope() || (self.libraryStamp != nil && !self.libraryIsCurrent) {
                    self.invalidate()
                }
            }.store(in: &notifications)
        }
    }

    func validateScope() -> Bool {
        guard valid, browser.current, browser.app.isLiveTVProfileAuthorized,
              PlozziOSTabShell.configuredDestinations(appModel: browser.app).contains(.liveTV),
              let raw = try? store.load(),
              let latest = try? approvals.authorization(context: .init(profiles: browser.app.profiles), configuration: raw),
              latest == grant, latest.filtering(raw) == configuration, let prefs = try? preferences.load() else { return false }
        return prefs.favoriteIDs == visibility.favoriteIDs && prefs.favoriteOrder == visibility.favoriteOrder
            && prefs.hiddenChannels == visibility.hiddenChannels && prefs.organization == visibility.organization
            && prefs.channelOverrides == visibility.channelOverrides
    }

    private var libraryIsCurrent: Bool {
        browser.current && libraryStamp == library.service.generation && libraryScope == library.authorizationID
            && libraryChannels == library.service.channels
    }

    private func watchLibrary() {
        guard valid else { return }
        withObservationTracking {
            if !libraryIsCurrent { invalidate() }
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchLibrary() }
        }
    }

    private func invalidate() {
        guard valid else { return }
        valid = false
        channels = []
        onPlayerInvalidated?()
        onInvalidate?()
    }

    func load() async throws {
        do {
            await imports.restoreCachedCatalog(into: model)
            try requireScope()
            await imports.restoreCachedServerCatalogs(into: model)
            try requireScope()
            let missing = imports.playlistSources.contains { $0.source.isEnabled && $0.phase != .loaded }
                || imports.serverSources.contains { $0.source.isEnabled && $0.phase != .loaded }
            if missing {
                await imports.reload(into: model, forceServerRefresh: false, warmServerGuides: false)
                try requireScope()
            }
            await library.refresh(accounts: browser.app.accountsProviders)
            try requireScope()
            libraryStamp = library.service.generation
            libraryScope = library.authorizationID
            libraryChannels = library.service.channels
            if libraryScope != nil {
                try imports.setGeneratedCatalog(channels: libraryChannels, programs: [], into: model)
            }
            guard model.preferencesIssue == nil else { throw AppError.accessRestricted }
            let visible = model.unhiddenCatalogChannels
            let favorites = model.favoriteIDs
            let ordered = Dictionary(uniqueKeysWithValues: model.favoriteOrder.enumerated().map { ($0.element, $0.offset) })
            channels = visible.filter { favorites.contains($0.id) }.sorted {
                ordered[$0.id, default: Int.max] < ordered[$1.id, default: Int.max]
            } + visible.filter { !favorites.contains($0.id) }
            if channels.isEmpty, imports.playlistFailure != nil || imports.serverSources.contains(where: { $0.failure != nil })
                || library.issue != nil { throw AppError.serverUnreachable }
            watchLibrary()
        } catch {
            valid = false
            throw error
        }
    }

    func loadPrograms(start: Int, count: Int) async throws {
        guard start < channels.count else { return }
        let visible = Array(channels[start..<min(start + count, channels.count)].filter(allows))
        let ids = visible.map(\.id)
        let now = Date()
        let range = DateInterval(start: now, duration: 60)
        model.synchronizeClock(to: now)
        await imports.loadGuideWindow(channelIDs: ids, range: range, into: model)
        try requireScope()
        if ids.contains(where: { imports.serverChannelReferences[$0] != nil }) {
            await imports.reloadServerGuides(channelIDs: ids, from: range.start, to: range.end, into: model)
            try requireScope()
        }
        let generated = Set(visible.filter { $0.source == .plozz }.map(\.id))
        if !generated.isEmpty, libraryScope != nil, libraryIsCurrent {
            let programs = try library.service.programmes(channelIDs: generated, from: range.start, to: range.end)
            try imports.setGeneratedCatalog(channels: libraryChannels, programs: programs, into: model)
        }
    }

    private func requireScope() throws {
        try browser.check()
        guard validateScope() else { throw AppError.accessRestricted }
    }

    func guideOnly(_ channel: LiveTVPrototypeChannel) -> Bool {
        guard let reference = imports.serverChannelReferences[channel.id] else { return false }
        return imports.serverSources.first { $0.id == reference.sourceID }?.availability?.status == .unsupportedPlaybackMode
    }

    func allows(_ channel: LiveTVPrototypeChannel) -> Bool {
        guard valid, browser.current else { return false }
        if channel.source == .plozz, library.authorizationID == nil { return false }
        let reference = imports.serverChannelReferences[channel.id]
        if let reference, resolver(reference.accountID)?.authorizationID != reference.authorizationID { return false }
        return LiveTVPlaybackCatalogAuthorization.allows(channel, reference: reference, model: model,
                                                          imports: imports, configuration: configuration, libraryService: library.service)
    }

    func libraryReference(_ channel: LiveTVPrototypeChannel) throws -> LiveTVLibraryChannelReference? {
        guard channel.source == .plozz, library.authorizationID != nil else { return nil }
        let candidate = try library.service.playbackCandidate(catalogID: channel.id)
        guard let schedule = candidate.eligibleSchedule(), library.service.isAuthorized(try schedule.slot(at: Date()).item),
              let id = candidate.eligibilityID, library.service.playbackAuthorizationID(channelID: candidate.channelID) == id
        else { throw LibraryChannelError.authorizationChanged }
        return .init(channelID: candidate.channelID, authorizationID: id)
    }
}

/// CarPlay hands system playback controls to the shared phone tuner and live player, never to a raw stream URL.
@MainActor
final class PlozziOSCarPlayVideoLivePlayer {
    private let catalog: CarPlayLiveCatalog
    private let channel: LiveTVPrototypeChannel
    private let lease: LiveTVPlaybackPreparation
    private let hold: LiveTVPlaybackIdentityHold
    private let nowPlaying = NowPlayingSession()
    private weak var boundPlayer: AVPlayer?
    private var itemReadiness: NSKeyValueObservation?
    private var selectionReady: (@MainActor () -> Void)?
    private var player: LiveChannelSystemSession?
    private var engine: (any LiveChannelEngine)?
    private var stopped = false
    private var reportTail: Task<Void, Never>?
    private var finished: ((Bool) -> Void)?
    private(set) var failureMessage = LiveChannelPlaybackFailure.initializationFailed.message

    init(catalog: CarPlayLiveCatalog, channel: LiveTVPrototypeChannel) {
        self.catalog = catalog
        self.channel = channel
        hold = LiveTVPlaybackIdentityHold(profileID: catalog.profile)
        lease = LiveTVPlaybackPreparation(serverProviderResolver: catalog.resolver,
                                         authenticatedHTTPResolver: catalog.browser.app.authenticatedHTTPResolver,
                                         libraryChannelResolver: { [weak catalog] in try catalog?.libraryReference($0) })
    }

    func inheritPresentation(from previous: PlozziOSCarPlayVideoLivePlayer) {
        guard catalog === previous.catalog, authorized else { return }
        nowPlaying.takeOver(from: previous.nowPlaying, onCommand: { [weak self] in self?.perform($0) },
                            onResigned: { [weak self] in self?.finished?(false) })
    }

    func announceSelection(finished: @escaping (Bool) -> Void) {
        self.finished = finished
        guard authorized else { finished(true); return }
        nowPlaying.activate(onCommand: { [weak self] in self?.perform($0) },
                            onResigned: { [weak self] in self?.finished?(false) })
        publish()
    }

    func start(onPublished: @escaping @MainActor () -> Void) async {
        guard let finished, !stopped else { return }
        selectionReady = onPublished
        let app = catalog.browser.app
        guard authorized else { finished(true); return }
        // The hold protects catalog identity across players; only the provider can decide tuner availability.
        HandoffDiagnostics.emit("homeview LIVE_TV tuneBegin")
        hold.update(true)
        catalog.onPlayerInvalidated = { [weak self] in self?.finished?(false) }
        catalog.network.onPolicyChange = { [weak self] block in if block != nil { self?.finished?(true) } }
        do {
            let accepted = await lease.prepare(channel, serverReference: catalog.imports.serverChannelReferences[channel.id],
                                               isAuthorized: { [weak self] in self?.authorized == true },
                                               accept: { [weak self] in self?.authorized == true })
            guard !stopped, !Task.isCancelled else { return }
            guard accepted, authorized, let prepared = lease.current else {
                failureMessage = (lease.failure ?? .preparationFailed).userDescription
                HandoffDiagnostics.emit("homeview LIVE_TV preparationRejected")
                finished(true)
                return
            }
            try await Task.detached(priority: .userInitiated) {
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo)
            }.value
            guard !stopped, !Task.isCancelled else { return }
            guard authorized else { finished(true); return }
            let namespace = app.profiles.activeNamespace
            let engine = try catalog.library.makeEngine(engine: PlozzigenVideoEngine(
                networkFileResolver: app.mediaShareRuntime.networkFileResolver,
                authenticatedHTTPResolver: app.authenticatedHTTPResolver,
                usesSystemLiveVideoPresentation: true,
                liveBufferPreference: { LivePlaybackBufferStore().load() },
                playbackPreferences: PlaybackPreferencesStore(namespace: namespace)
            )) { [weak self, weak app] item, token in
                guard let self, let app, self.authorized, self.catalog.library.history.authorizationID == token else {
                    throw LibraryChannelError.authorizationChanged
                }
                try app.completeLibraryChannelPlayback(for: item, authorizationID: token)
            }
            self.engine = engine
            let player = LiveChannelSystemSession(
                engine: engine, channelID: channel.id, input: prepared.input,
                trackPreferences: catalog.library.trackPreferences, reportID: prepared.id,
                update: { [weak self] update in self?.report(update, id: prepared.id) },
                failed: { [weak self] report in
                    self?.failureMessage = report.message
                    HandoffDiagnostics.emit("homeview LIVE_TV engineFailed external=\(self?.boundPlayer?.isExternalPlaybackActive == true) http=\(report.diagnostic?.httpStatus ?? 0)")
                    self?.finished?(true)
                })
            self.player = player
            guard authorized else { finished(true); return }
            // HomeView owns the display surface. Register the AVPlayer when created,
            // rather than waiting for load or a phone-side first-frame report.
            engine.onPresentationLayerChanged = { [weak self] in
                guard let self, self.bindSystemOutput() else { return }
                self.publish()
                self.completeReadySelection()
            }
            await player.start()
            guard !stopped, !Task.isCancelled else { return }
            guard bindSystemOutput() else {
                if authorized, engine.liveSnapshot.route == .software {
                    failureMessage = LiveTVPlaybackPreparationError.unsupportedPlaybackMode.userDescription
                    HandoffDiagnostics.emit("homeview LIVE_TV unsupportedLocalVideoOutput")
                }
                finished(true)
                return
            }
            publish()
            completeReadySelection()
        } catch {
            if !stopped, !Task.isCancelled { finished(true) }
        }
    }

    private var authorized: Bool {
        !stopped && catalog.network.allowsPlayback && catalog.validateScope() && catalog.allows(channel) && !catalog.guideOnly(channel)
    }

    private func report(_ update: LiveTVPlaybackUpdate, id: UUID) {
        guard bindSystemOutput() else { finished?(true); return }
        if update.state == .started {
            HandoffDiagnostics.emit("homeview LIVE_TV systemPlayerStarted")
            catalog.model.reloadPreferences()
            catalog.model.tune(channel.id)
            _ = catalog.model.recordWatched(channel.id)
        }

        publish()
        let previous = reportTail
        reportTail = Task { [weak self] in
            await previous?.value
            guard let self, self.authorized else { return }
            await self.lease.report(update, for: id)
        }
    }

    private func bindSystemOutput() -> Bool {
        guard authorized, let avPlayer = engine?.nowPlayingPlayer else { return false }
        // Leave the decoder muted, including after a retry or programme boundary.
        // Only the AVPlayer registered for system presentation may become audible.
        nowPlaying.bind(player: avPlayer)
        if boundPlayer !== avPlayer {
            boundPlayer = avPlayer
            if selectionReady != nil {
                itemReadiness = avPlayer.observe(\.currentItem?.status, options: [.new]) { [weak self] _, _ in
                    Task { @MainActor in self?.completeReadySelection() }
                }
            }
            HandoffDiagnostics.emit("homeview LIVE_TV systemPlayerBound external=\(avPlayer.isExternalPlaybackActive)")
        }
        avPlayer.volume = 1
        player?.beginWatching()
        return true
    }

    private func completeReadySelection() {
        // A registered AVPlayer can still have no playable item. Completing the
        // row then lets the system choose its audio fallback before video is ready.
        guard selectionReady != nil, authorized, boundPlayer?.currentItem?.status == .readyToPlay else { return }
        let completion = selectionReady
        selectionReady = nil
        itemReadiness = nil
        completion?()
    }

    private func publish() {
        nowPlaying.publish([MPMediaItemPropertyTitle: channel.name, MPNowPlayingInfoPropertyIsLiveStream: true,
                            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue],
                           state: player?.paused == false ? .playing : .paused, transport: .init(canPlay: player?.canPause == true))
        if player?.isComplete == true { finished?(false) }
    }

    private func perform(_ command: NowPlayingCommand) {
        guard authorized else { finished?(false); return }
        if command == .stop { finished?(false); return }
        guard let player else { return }
        switch command {
        case .play where player.paused, .pause where !player.paused, .togglePlayPause:
            player.togglePause()
            publish()
        default: break
        }
    }

    func stop() {
        stopped = true
        itemReadiness = nil
        selectionReady = nil
        finished = nil
        catalog.onPlayerInvalidated = nil
        catalog.network.onPolicyChange = nil
        reportTail?.cancel()
        player?.stop()
        nowPlaying.invalidate()
        lease.stop()
    }

    func drain() async {
        await lease.close()
        await engine?.drainTransport()
        hold.update(false)
    }
}
#endif
