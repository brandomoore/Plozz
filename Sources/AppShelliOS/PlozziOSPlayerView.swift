#if os(iOS)
import CoreModels
import CoreUI
import CoreNetworking
import AppRuntime
import FeatureHomeCore
import FeaturePlayback
import FeatureSettings
import SwiftUI

extension PlozziOSAppModel {
    func makeVideoPlayer(
        item: MediaItem, provider: any MediaProvider, session: PlaybackSession, startPosition: TimeInterval,
        streamingOptions: StreamingPlaybackOptions?, continuation: PlaybackContinuation? = nil,
        neighborResolver: (@Sendable () async -> (previous: MediaItem?, next: MediaItem?))? = nil,
        playlist: VideoPlaylistPlaybackContext? = nil, seriesIDResolver: (@Sendable () async -> [String: String]?)? = nil,
        adoptedResolved: PlayerViewModel.PrefetchedPlayback? = nil, dismissOnEnd: Bool = false,
        systemVideoAdmission: (@MainActor (MediaItem) -> Bool)? = nil
    ) -> PlayerViewModel {
        let playbackSettings = settings.playback.settings
        let resolver = authenticatedHTTPResolver
        var factory = PlozziOSPlaybackEngineComposition.engineFactory(
            networkFileResolver: mediaShareRuntime.networkFileResolver, authenticatedHTTPResolver: resolver,
            playbackPreferences: PlaybackPreferencesStore(namespace: profiles.activeNamespace),
            usesSystemVideoPresentation: systemVideoAdmission != nil
        )
        // A system-only presentation cannot display the decoder's software output.
        // Keep the normal provider negotiation, but never start a local fallback.
        if systemVideoAdmission != nil { factory.makePlozzigen = nil }
        return PlayerViewModel(
            provider: provider, itemID: item.id, mediaSourceID: item.selectedVersionID,
            offlineItem: item, continuation: continuation, offlinePlaybackResolver: downloads.offlineResolver,
            behavior: settings.subtitleBehavior.settings, style: settings.subtitleStyle.style,
            subtitlePolicy: settings.subtitlePolicy.resolvedPolicy(behavior: settings.subtitleBehavior.settings),
            audioPolicy: settings.audioPolicy.resolvedPolicy(settings: playbackSettings),
            playbackSettings: playbackSettings, streamingOptions: streamingOptions,
            spoilerSettings: settings.spoilers.settings, seriesTrackStore: seriesTrackStore,
            seriesAccountFallbackID: item.sourceAccountID, subtitleProfileID: profiles.activeProfileID,
            startPosition: startPosition, scrobbler: session.scrobbler,
            engineFactory: factory,
            authenticatedHTTPResolver: resolver, autoDismissOnEnd: dismissOnEnd, neighborResolver: neighborResolver,
            playlistContext: playlist, seriesIDResolver: seriesIDResolver,
            onPlaybackStopped: { [weak self] position, watchedPercent in
                Task { @MainActor in
                    self?.finishPlayback(for: item, session: session, position: position, watchedPercent: watchedPercent)
                }
            },
            onPlaybackStoppedWithoutProgress: {
                Task {
                    await session.reconciler.finishLiveSession(
                        accountID: item.sourceAccountID ?? session.primaryAccountID,
                        itemID: item.id, mutation: nil, serverScope: session.serverScope)
                }
            },
            onPlaybackStarted: { [weak self] resolved in
                Task { @MainActor in
                    let origin = item.sourceAccountID.map { resolved.taggingSource($0) } ?? resolved
                    self?.beginPlayback(for: origin, session: session)
                }
            },
            onPlaybackCheckpoint: { [weak self] position, watchedPercent in
                Task { @MainActor in
                    self?.checkpointPlayback(for: item, session: session, position: position, watchedPercent: watchedPercent)
                }
            },
            onTrackerPlayback: { [weak self] sample in
                Task { @MainActor in self?.reportTrackerPlayback(sample, session: session) }
            },
            adoptedResolved: adoptedResolved, systemVideoAdmission: systemVideoAdmission
        )
    }
}

struct PlozziOSPlaybackRequest: Identifiable {
    let id = UUID()
    let item: MediaItem
    var startPosition: TimeInterval
    let playlist: VideoPlaylistPlaybackContext?
    let hasResolvedLinkSource: Bool

    // The link resolver already validated this physical item and, when
    // specified, its provider-native file ID. Do not rediscover alternatives.
    init(resolvedLinkItem item: MediaItem) {
        self.item = item
        self.startPosition = item.resumePosition ?? 0
        self.playlist = nil
        self.hasResolvedLinkSource = true
    }

    /// Resolves the show's remembered version HERE, so no play path can skip it.
    /// See `PlayRequest` on tvOS — same reasoning, and the same four paths had
    /// each forgotten to ask.
    init(
        item: MediaItem,
        startPosition: TimeInterval,
        versionPreferences: any VersionPreferenceStoring,
        capabilities: MediaCapabilities = .detected(),
        playlist: VideoPlaylistPlaybackContext? = nil
    ) {
        self.item = DetailPlaybackSelection.playbackReady(
            item,
            preferences: versionPreferences,
            capabilities: capabilities
        )
        self.startPosition = startPosition
        self.playlist = playlist
        self.hasResolvedLinkSource = false
    }
}

struct PlozziOSPlayerView: View {
    @Environment(\.plozziOSMediaLinkIsCurrent) private var isMediaLinkCurrent
    @Environment(HeroTrailerController.self) private var trailerController
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.scenePhase) private var scenePhase
    let orientation: PlozziOSPlayerOrientation
    /// Installed by the enclosing navigation stack. Used by the Cast card's
    /// credit posters, which leave the film for a title's own page — the same
    /// contract they have on tvOS.
    @Environment(\.mediaItemNavigator) private var navigateToItem
    /// Likewise for "See more" on a cast member, which opens their own page.
    @Environment(\.mediaPersonSourceNavigator) private var navigateToPerson
    @State private var viewModel: PlayerViewModel?
    @State private var cinema = CinemaPreviewSession()
    private var displayedPlayer: PlayerViewModel? { cinema.player ?? viewModel }
    @State private var keyboardActions = PlozziOSPlayerKeyboardActions()
    @State private var controlsHideClose = false
    @State private var tabletop = PlayerTabletop()

    private var playerLayout: PlayerTabletop {
        guard let player = displayedPlayer, !player.controls.externalDisplayActive,
              player.externalPlaybackRouteName == nil, !player.controls.systemPresentationActive,
              player.videoEngine.discMenu?.presentsMenu != true else { return PlayerTabletop() }
        return tabletop
    }
    @State private var playbackSession: PlozziOSAppModel.PlaybackSession?
    @State private var playerIdentity = UUID()
    @State private var handoffTask: Task<Void, Never>?
    @State private var preparationSuperseded = false
    @State private var showedPrePlayChooser = false
    @State private var isPresented = false
    @State private var heroPlaybackOwner: UUID?
    @State private var streamingNetwork: StreamingNetwork = .unknown
    @State private var streamingConnection: StreamingConnection?
    @State private var presentsStreamingQuality = false
    @State private var activeItem: MediaItem?
    @State private var activePlaylist: VideoPlaylistPlaybackContext?
    @State private var presentsVersions = false
    @State private var announcedSDRPlayer: UUID?
    @State private var playbackStatus = TransientStatusPresenter()
    @State private var versionChoice = PlaybackVersionChoiceModel()
    @State private var versionChoiceFailed = false
    @State private var versionChoiceFailureMessage: LocalizedStringResource = "Please try playing this video again."
    /// See the bisect note in `body`.

    let request: PlozziOSPlaybackRequest
    let initialProvider: any MediaProvider
    /// A title from the Continue Watching tab can live on
    /// another server, so the player follows it there.
    @State private var switchedProvider: (any MediaProvider)?
    @Environment(HomeViewModel.self) private var homeViewModel: HomeViewModel?
    private var provider: any MediaProvider { switchedProvider ?? initialProvider }

    init(
        request: PlozziOSPlaybackRequest, provider: any MediaProvider,
        orientation: PlozziOSPlayerOrientation
    ) {
        self.request = request
        self.initialProvider = provider
        self.orientation = orientation
        _activePlaylist = State(initialValue: request.playlist)
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            PlozziOSPlayerKeyboardControls(
                isEnabled: keyboardCommandsEnabled,
                canSeek: keyboardActions.canSeek,
                onSkip: { keyboardActions.skip?($0) },
                onPlayPause: { keyboardActions.playPause?() }
            )

            if let viewModel = displayedPlayer {
                PlayerView(
                    viewModel: viewModel,
                    showDiagnostics: appModel.settings.diagnostics.settings.isEnabled,
                    showsSharedControls: false,
                    showsLoadingOverlay: false,
                    onDismiss: dismiss
                )
                .id(ObjectIdentifier(viewModel))
                .tabletopPicture(playerLayout)
                .disabled(versionChoice.prompt != nil)
                .accessibilityHidden(versionChoice.prompt != nil)
                if versionChoice.prompt == nil, viewModel.phase == .ready, !viewModel.showBringUpSpinner,
                   (!viewModel.isDiscMenuPlayback ||
                    viewModel.videoEngine.discMenu.map({ !$0.presentsMenu }) ?? true) {
                    PlozziOSPlayerControlsOverlay(
                        viewModel: viewModel,
                        keyboardActions: keyboardActions,
                        hasVersions: cinema.player == nil && PlayerVersionSelection.versions(for: versionItem).count > 1,
                        versionsPresented: presentsVersions,
                        onShowVersions: { presentsVersions = true },
                        tabletop: playerLayout
                    )
                    .id(ObjectIdentifier(viewModel))
                }
            }
            if versionChoice.prompt != nil {
                PlayerVersionChoiceOverlay(model: versionChoice)
                    .transition(.opacity)
            }
        }
        // The portrait pre-play list fades to black before the player rotates.
        .animation(orientation.isPlaybackActive ? nil : .easeInOut(duration: 0.2), value: versionChoice.prompt?.id)
        .overlay { loadingOverlay }
        .onPreferenceChange(PlayerCloseHiddenKey.self) { controlsHideClose = $0 }
        .overlay {
            if versionChoice.prompt == nil {
                closeButton
                    .tabletopControls(playerLayout)
                    .opacity(controlsHideClose ? 0 : 1)
                    .allowsHitTesting(!controlsHideClose)
                    .accessibilityHidden(controlsHideClose)
            }
        }
        .observePlayerTabletop($tabletop)
        // The fullscreen cover and the window can finish rotating on different
        // frames. Keep preparation running behind the incoming black surface.
        .accessibilityHidden(orientation.isRotatingIntoPlayback)
        .allowsHitTesting(!orientation.isRotatingIntoPlayback)
        .overlay {
            if orientation.isRotatingIntoPlayback {
                Color.black.ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .animation(orientation.isRotatingIntoPlayback ? nil : .easeOut(duration: 0.15),
                   value: orientation.isRotatingIntoPlayback)
        .seerRequestDestination(appModel.seerService)
        .adaptiveStatusOverlay(isPresented: cinema.player != nil && appModel.transientStatusPresenter.message != nil) {
            TransientStatusView(presenter: appModel.transientStatusPresenter)
        }
        .statusBarHidden()
        .playerTouchLevelSession(isActive: displayedPlayer?.externalPlaybackRouteName == nil)
        .overlay(alignment: .top) {
            TransientStatusView(presenter: playbackStatus)
                .padding(.top, 60)
        }
        .onAppear {
            suspendHeroPlayback()
            isPresented = true
        }
        .onDisappear {
            isPresented = false
            cinema.cancel()
            keyboardActions.clear()
            versionChoice.cancel()
            playbackStatus.dismiss()
            handoffTask?.cancel()
            handoffTask = nil
            // Explicitly drop the player once the cover is gone. A
            // `PlayerViewModel` owns an engine, decoders and buffers, so leaving
            // it to whenever SwiftUI decides to release the view's `@State` is
            // not good enough: device logs showed eight presentations produce
            // eight inits and zero deinits, so every player ever opened was
            // still resident. Releasing our reference here makes the lifetime
            // match the presentation.
            let outgoing = viewModel
            viewModel = nil
            let heroOwner = heroPlaybackOwner
            let heroController = trailerController
            heroPlaybackOwner = nil
            Task { @MainActor in
                if let outgoing { await outgoing.stop() }
                if let heroOwner { heroController.resumeAfterPlayback(owner: heroOwner) }
            }

        }
        .task {
            ExternalPlaybackRuntime.shared.beginPlaybackIntent(context: appModel.externalPlaybackContext())
            suspendHeroPlayback()
            let session = playbackSession ?? appModel.makePlaybackSession()
            playbackSession = session
            let item: MediaItem
            do {
                if let activeItem {
                    item = activeItem
                } else if request.hasResolvedLinkSource {
                    item = request.item
                } else {
                    item = try await prepareVersion(request.item, session: session)
                }
                activeItem = item
            } catch is CancellationError {
                if isPresented { dismiss() }
                return
            } catch {
                showVersionChoiceFailure(error)
                return
            }
            guard !preparationSuperseded else { return }
            if showedPrePlayChooser {
                showedPrePlayChooser = false
                // Let the portrait chooser finish fading before the player rotates.
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, isPresented, isCurrentPlaybackSession else { return }
            }
            guard usesStreamingQuality else {
                if viewModel == nil {
                    if await openExternalPlayer(item: item) { return }
                    guard !Task.isCancelled, isPresented, isCurrentPlaybackSession else { return }
                    await beginPlayback(item)
                }
                return
            }
            for await network in PlozziOSStreamingNetwork.updates() {
                guard !Task.isCancelled, appModel.isCurrentPlaybackSession(session) else { return }
                streamingNetwork = network
                let connection = resolvedStreamingConnection()
                if viewModel == nil {
                    streamingConnection = connection
                    if await openExternalPlayer(
                        item: item,
                        streamingOptions: appModel.settings.playback.settings.streaming.options(for: connection)
                    ) { return }
                    guard !Task.isCancelled, isPresented, isCurrentPlaybackSession else { return }
                    await beginPlayback(item)
                    guard viewModel != nil else { return }
                } else if streamingConnection != connection {
                    streamingConnection = connection
                    viewModel?.changeStreamingOptions(appModel.settings.playback.settings.streaming.options(for: connection))
                }
            }
        }
        .onChange(of: cinemaScope) { old, _ in
            if old != nil, viewModel == nil { dismiss() }
        }
        .onReceive(NotificationCenter.default.publisher(for: HomeViewPlaybackHandoff.requested)) { _ in
            handoffTask?.cancel()
            if let viewModel {
                viewModel.yieldToHomeView()
            } else {
                preparationSuperseded = true
                versionChoice.cancel()
                dismiss()
            }
        }
        .onChange(of: versionChoice.prompt?.id) { _, id in
            if id != nil { viewModel?.setPaused(true) }
            if id != nil, !orientation.isPlaybackActive { showedPrePlayChooser = true }
        }
        .alert("Couldn't load versions", isPresented: $versionChoiceFailed) {
            Button("Close player") { dismiss() }
        } message: {
            Text(versionChoiceFailureMessage)
        }
        .plozzSheet(isPresented: $presentsStreamingQuality) {
            if let viewModel { PlozziOSStreamingQualitySheet(viewModel: viewModel) }
        }
        .plozzSheet(isPresented: $presentsVersions) {
            PlozziOSPlayerVersionSheet(
                item: versionItem, mediaSourceID: viewModel?.currentMediaSourceID,
                onlySDR: false,
                onSelect: switchVersion
            )
        }
        .onChange(of: viewModel?.showBringUpSpinner) { _, _ in presentSDRNoticeIfReady() }
        .onChange(of: viewModel?.streamingUsesSDRConversion) { _, _ in presentSDRNoticeIfReady() }
        .onChange(of: viewModel?.phase) { _, phase in
            guard phase == .ready, usesStreamingQuality else { return }
            let actual = resolvedStreamingConnection()
            if actual != streamingConnection {
                streamingConnection = actual
                viewModel?.changeStreamingOptions(appModel.settings.playback.settings.streaming.options(for: actual))
            }
        }
        .onChange(of: viewModel?.pendingNextEpisode?.id) { _, nextID in
            guard nextID != nil,
                  let outgoing = viewModel,
                  let candidate = outgoing.pendingNextEpisode,
                  handoffTask == nil else {
                return
            }
            let previousCancellation = versionChoice.lastPromptCancelledByViewer
            handoffTask = Task { @MainActor in
                let next: MediaItem
                do {
                    guard let session = playbackSession else { throw CancellationError() }
                    next = try await prepareVersion(candidate, session: session)
                } catch is CancellationError {
                    handoffTask = nil
                    if versionChoice.lastPromptCancelledByViewer != previousCancellation, !Task.isCancelled,
                       isPresented, isCurrentPlaybackSession, viewModel === outgoing,
                       outgoing.restoreUpNextAfterCancelledChoice() { return }
                    if isPresented { dismiss() }
                    return
                } catch {
                    handoffTask = nil
                    showVersionChoiceFailure(error)
                    return
                }
                let prefetched = await outgoing.prepareEpisodeHandoff(to: next)
                guard !Task.isCancelled, isPresented, isCurrentPlaybackSession else {
                    await outgoing.discardEpisodeHandoff(prefetched)
                    handoffTask = nil
                    return
                }
                await outgoing.stop(advancingTo: candidate)
                guard !Task.isCancelled, isPresented, viewModel === outgoing,
                      isCurrentPlaybackSession else {
                    handoffTask = nil
                    await outgoing.discardEpisodeHandoff(prefetched)
                    return
                }
                activePlaylist = nil
                let incoming = makeViewModel(
                    item: next,
                    startPosition: 0,
                    adoptedResolved: prefetched
                )
                guard !Task.isCancelled, isPresented else {
                    await incoming.stop()
                    return
                }
                viewModel = incoming
                activeItem = next
                playerIdentity = UUID()
                handoffTask = nil
            }
        }
        // A title picked in the player's Continue Watching tab.
        // Stopping the current title saves its position; the picked one starts
        // at its own resume point, on its own server.
        .onChange(of: viewModel?.pendingContinueWatching?.stablePresentationID) { _, nextID in
            guard nextID != nil,
                  let outgoing = viewModel,
                  let candidate = outgoing.pendingContinueWatching,
                  handoffTask == nil else { return }
            handoffTask = Task { @MainActor in
                let next: MediaItem
                let nextProvider: any MediaProvider
                do {
                    guard let session = playbackSession else { throw CancellationError() }
                    guard let candidateProvider = appModel.provider(for: candidate) else {
                        throw AppError.invalidResponse
                    }
                    next = try await prepareVersion(candidate, session: session, using: candidateProvider)
                    guard let resolvedProvider = appModel.provider(for: next) else {
                        throw AppError.invalidResponse
                    }
                    nextProvider = resolvedProvider
                } catch is CancellationError {
                    handoffTask = nil
                    if isPresented { dismiss() }
                    return
                } catch {
                    outgoing.cancelContinueWatchingSelection()
                    handoffTask = nil
                    showVersionChoiceFailure(error)
                    return
                }
                await outgoing.stop()
                guard !Task.isCancelled, isPresented, viewModel === outgoing,
                      isCurrentPlaybackSession else {
                    handoffTask = nil
                    return
                }
                activePlaylist = nil
                switchedProvider = nextProvider
                let incoming = makeViewModel(item: next, startPosition: next.resumePosition ?? 0)
                guard !Task.isCancelled, isPresented else {
                    await incoming.stop()
                    return
                }
                viewModel = incoming
                activeItem = next
                playerIdentity = UUID()
                handoffTask = nil
            }
        }
        .onChange(of: viewModel?.pendingPlaylistSelection?.index) { _, index in
            guard let index, let playlist = activePlaylist,
                  let outgoing = viewModel,
                  let next = outgoing.pendingPlaylistSelection?.item,
                  handoffTask == nil else { return }
            let previousCancellation = versionChoice.lastPromptCancelledByViewer
            handoffTask = Task { @MainActor in
                let selected: MediaItem
                do {
                    guard let session = playbackSession else { throw CancellationError() }
                    selected = try await prepareVersion(next, session: session)
                } catch is CancellationError {
                    handoffTask = nil
                    if versionChoice.lastPromptCancelledByViewer != previousCancellation, !Task.isCancelled,
                       isPresented, isCurrentPlaybackSession, viewModel === outgoing,
                       outgoing.restoreUpNextAfterCancelledChoice() { return }
                    if isPresented { dismiss() }
                    return
                } catch {
                    handoffTask = nil
                    showVersionChoiceFailure(error)
                    return
                }
                guard !Task.isCancelled, isPresented, isCurrentPlaybackSession, viewModel === outgoing else {
                    handoffTask = nil
                    return
                }
                await outgoing.stop()
                guard !Task.isCancelled, isPresented, viewModel === outgoing,
                      isCurrentPlaybackSession else {
                    handoffTask = nil
                    return
                }
                playlist.advance(to: index)
                let incoming = makeViewModel(item: selected, startPosition: 0)
                viewModel = incoming
                activeItem = selected
                playerIdentity = UUID()
                handoffTask = nil
            }
        }
    }

    private var keyboardCommandsEnabled: Bool {
        keyboardActions.isEnabled && scenePhase == .active
            && !presentsStreamingQuality && !presentsVersions
            && versionChoice.prompt == nil && !versionChoiceFailed
            && displayedPlayer?.controls.diagnosticsEnabled != true
    }

    @ViewBuilder private var loadingOverlay: some View {
        if versionChoice.prompt == nil {
            let item = activeItem ?? request.item
            let behavior = item.effectiveDiscPlayback(default: appModel.settings.playback.settings.discPlayback)
            PlayerLoadingOverlay(
                viewModel: displayedPlayer,
                discMenuRequested: behavior == .openMenu
            )
        }
    }

    private var closeButton: some View {
        VStack {
            HStack {
                PlozziOSPlayerCloseButton(action: dismiss)
                Spacer()
            }
            .playerCameraSafeRow()
            Spacer()
        }
        .foregroundStyle(.white)
        .modifier(PlayerTouchChromePadding(clearsCameraByRow: true))
    }

    private func dismiss() {
        cinema.cancel()
        orientation.close()
    }

    private var cinemaScope: [String]? {
        guard viewModel == nil, appModel.settings.playback.settings.cinemaPreviews.isEnabled else { return nil }
        return [appModel.externalPlaybackContext().identity, String(appModel.profiles.activeProfile.isKids),
                String(appModel.isOfflineMode)] + appModel.settings.homeVisibility.visibility.disabledKeys.sorted()
    }

    private func beginPlayback(_ item: MediaItem) async {
        orientation.beginPlayback()
        let app = appModel
        let settings = app.settings
        let playback = settings.playback.settings
        if let scope = cinemaScope, !app.isOfflineMode {
            let preferences = PlaybackPreferencesStore(namespace: app.profiles.activeNamespace)
            let resolver = app.authenticatedHTTPResolver
            do {
                try await cinema.playIfNeeded(
                    before: item, startPosition: request.startPosition,
                    accounts: app.accountsProviders.resolvedActiveAccounts, profileID: app.profiles.activeProfileID,
                    isKids: app.profiles.activeProfile.isKids, disabledLibraryKeys: settings.homeVisibility.visibility.disabledKeys,
                    settings: playback, offlineResolver: app.downloads.offlineResolver,
                    behavior: settings.subtitleBehavior.settings, style: settings.subtitleStyle.style,
                    subtitlePolicy: settings.subtitlePolicy.resolvedPolicy(behavior: settings.subtitleBehavior.settings),
                    audioPolicy: settings.audioPolicy.resolvedPolicy(settings: playback), preferences: preferences,
                    factory: PlozziOSPlaybackEngineComposition.engineFactory(
                        networkFileResolver: app.mediaShareRuntime.networkFileResolver,
                        authenticatedHTTPResolver: resolver, playbackPreferences: preferences
                    ),
                    resolver: resolver,
                    streamingOptions: { source in
                        playback.streaming.options(for: .resolve(
                            network: streamingNetwork, locality: source.connectionLocality, previousConnection: nil
                        ))
                    },
                    isCurrent: { isPresented && isCurrentPlaybackSession && app.isActiveProfileAuthorized && scope == cinemaScope },
                    actions: app.cinemaActions
                )
            } catch is CancellationError {
                if isPresented, !Task.isCancelled { dismiss() }
                return
            } catch {
                PlozzLog.playback.error("Cinema previews unavailable; playing the feature.")
            }
            guard scope == cinemaScope, app.isActiveProfileAuthorized else { dismiss(); return }
        }
        guard !Task.isCancelled, isPresented, isCurrentPlaybackSession else { return }
        viewModel = makeViewModel(item: item, startPosition: request.startPosition)
        PlozziOSScreenshotSeed.freezeIfRequested(viewModel)
    }

    private func openExternalPlayer(
        item: MediaItem, streamingOptions: StreamingPlaybackOptions? = nil
    ) async -> Bool {
        guard item.effectiveDiscPlayback(default: appModel.settings.playback.settings.discPlayback) != .openMenu else {
            return false
        }
        guard !appModel.isOfflineMode else { return false }
        let deviceSettings = ExternalPlayerSettingsModel.shared
        deviceSettings.migrateIfNeeded(from: appModel.settings.playback.settings.externalPlayer)
        guard item.effectiveExternalPlayer(default: deviceSettings.settings).player != .builtIn else { return false }
        do {
            let model = appModel
            let opened = try await ExternalPlaybackRuntime.shared.launch(
                item: item, startPosition: request.startPosition,
                settings: model.settings.playback.settings, selection: deviceSettings.settings,
                streamingOptions: streamingOptions,
                context: { model.externalPlaybackContext() }, isPresented: { isPresented && isCurrentPlaybackSession }
            )
            if opened { dismiss() }
            return opened
        } catch is CancellationError {
            if isPresented { dismiss() }
            return true
        } catch {
            PlozzLog.playback.error("External player handoff failed; using Plozz.")
            return false
        }
    }

    private func prepareVersion(
        _ item: MediaItem, session: PlozziOSAppModel.PlaybackSession,
        using selectedProvider: (any MediaProvider)? = nil
    ) async throws -> MediaItem {
        let model = appModel
        let snapshot = model.identityIndex.identitySnapshotStore.current
        let opened = item.effectiveDiscPlayback(default: model.settings.playback.settings.discPlayback) == .openMenu
            ? item.requestingDiscPlayback(.openMenu) : item
        let selected = try await versionChoice.prepare(
            opened, provider: selectedProvider ?? provider, settings: model.settings.playback,
            preferences: model.versionPreferences,
            offlineResolver: model.downloads.offlineResolver,
            sourceResolver: crossServerSourceResolver(
                in: model.accountsProviders.resolvedActiveAccounts,
                identitySources: { snapshot.sourceRefs(for: $0) }
            ),
            isCurrent: { isPresented && model.isCurrentPlaybackSession(session) }
        )
        try Task.checkCancellation()
        guard isPresented, model.isCurrentPlaybackSession(session) else { throw CancellationError() }
        return selected
    }

    private func showVersionChoiceFailure(_ error: Error) {
        guard isPresented else { return }
        viewModel?.setPaused(true)
        versionChoiceFailureMessage = PlaybackVersionChoiceModel.reportFailure(error)
        versionChoiceFailed = true
    }

    private var usesStreamingQuality: Bool {
        provider is any StreamingQualityProviding
            && [.movie, .episode].contains((activeItem ?? request.item).kind)
    }

    private func resolvedStreamingConnection() -> StreamingConnection {
        let locality = provider.connectionLocality
        let connection = StreamingConnection.resolve(
            network: streamingNetwork, locality: locality, previousConnection: streamingConnection
        )
        let settings = appModel.settings.playback.settings.streaming
        HandoffDiagnostics.emit(
            "streaming DEFAULTS network=\(streamingNetwork) locality=\(locality) connection=\(connection.rawValue) "
                + "profileScope=\(appModel.profiles.activeNamespace == nil ? "default" : "named") "
                + "quality=\(settings.options(for: connection).quality.diagnosticName) "
                + "local=\(settings.local.diagnosticName) remote=\(settings.remote.diagnosticName) cellular=\(settings.cellular.diagnosticName)"
        )
        return connection
    }

    private func suspendHeroPlayback() {
        guard heroPlaybackOwner == nil else { return }
        let owner = UUID()
        heroPlaybackOwner = owner
        trailerController.suspendForPlayback(owner: owner)
    }

    private var versionItem: MediaItem {
        PlayerVersionSelection.item(
            opened: activeItem ?? request.item, resolved: viewModel?.currentPlaybackItem
        )
    }

    private func presentSDRNoticeIfReady() {
        guard let viewModel, viewModel.phase == .ready, !viewModel.showBringUpSpinner,
              announcedSDRPlayer != playerIdentity,
              viewModel.streamingUsesSDRConversion else { return }
        announcedSDRPlayer = playerIdentity
        playbackStatus.present(icon: "display", text: "Playing in SDR")
    }

    private func switchVersion(_ id: String) {
        guard let outgoing = viewModel, handoffTask == nil,
              let incomingItem = PlayerVersionSelection.selecting(id, in: versionItem) else { return }
        let continuation = outgoing.continuationForVersionChange()
        if appModel.versionPreferences.shouldRememberVersion(for: versionItem),
           let version = PlayerVersionSelection.versions(for: versionItem).first(where: { $0.id == id }) {
            appModel.versionPreferences.rememberVersion(
                version, forTitle: DetailPlaybackSelection.versionPreferenceKey(for: versionItem)
            )
        }
        handoffTask = Task { @MainActor in
            await outgoing.stop()
            guard !Task.isCancelled, isPresented, isCurrentPlaybackSession else {
                handoffTask = nil
                return
            }
            let incoming = makeViewModel(
                item: incomingItem, startPosition: continuation.position, continuation: continuation
            )
            activeItem = incomingItem
            viewModel = incoming
            playerIdentity = UUID()
            handoffTask = nil
        }
    }

    private var isCurrentPlaybackSession: Bool {
        !preparationSuperseded && isMediaLinkCurrent() && (playbackSession.map { appModel.isCurrentPlaybackSession($0) } ?? false)
    }

    private func makeViewModel(
        item: MediaItem,
        startPosition: TimeInterval,
        adoptedResolved: PlayerViewModel.PrefetchedPlayback? = nil,
        continuation: PlaybackContinuation? = nil
    ) -> PlayerViewModel {
        let session = playbackSession ?? appModel.makePlaybackSession()
        playbackSession = session
        let viewModel = appModel.makeVideoPlayer(
            item: item, provider: provider, session: session, startPosition: startPosition,
            streamingOptions: usesStreamingQuality
                ? appModel.settings.playback.settings.streaming.options(for: resolvedStreamingConnection()) : nil,
            continuation: continuation, neighborResolver: makeNeighborResolver(for: item),
            playlist: activePlaylist, seriesIDResolver: makeSeriesIDResolver(for: item), adoptedResolved: adoptedResolved
        )
        // Capture the settings store itself, NOT `appModel`. Reading `appModel`
        // inside the closure would capture `self` — the view struct — and this
        // view holds the player in `@State`, so the model would own a closure
        // that owns the view that owns the model. That cycle is unbreakable, and
        // it leaked every player ever opened (confirmed in the memory graph:
        // PlayerViewModel → _onSubtitleStyleChanged.context →
        // SwiftUI.StoredLocation<PlayerViewModel> → PlayerViewModel).
        // The other callbacks above already hoist `model` for this reason.
        let settings = appModel.settings
        viewModel.controls.videoZoom.bindAutoCropFraming(to: settings.playback, platform: .current)
        viewModel.controls.circadian = settings.nightShift
        viewModel.onSubtitleStyleChanged = { style in
            settings.subtitleStyle.style = style
        }
        // The Cast card's detail page, on the same ladder the tvOS player and
        // the full person page use — the loader is shared rather than restated,
        // so the three cannot drift. Without it the card showed faces and
        // nothing behind them: tapping one opened a pane with no biography and
        // no known-for row, because the loader lived in the tvOS-only shell.
        viewModel.controls.infoCard.castDetailLoader = makeCastDetailLoader(
            for: item,
            accounts: appModel.accountsProviders.resolvedActiveAccounts,
            metadataLanguage: { (appModel.appLanguage.language.locale ?? .current).identifier },
            // See the tvOS shell: without this an owned show reached the row
            // stamped "not in your library" by whichever provider supplied it.
            librarySources: { [identityIndex = appModel.identityIndex] item in
                identityIndex.identitySnapshot.sourceRefs(for: item)
            }
        )
        // Leaving the film is a NAVIGATION concern, so it is wired by the view
        // that presented the player rather than by the factory that builds one —
        // the same split the tvOS shell makes.
        //
        // Dismiss first, then navigate: the player is a full-screen cover, and
        // pushing behind it would land the viewer on a page they cannot see.
        if let navigateToItem {
            viewModel.controls.infoCard.openTitlePage = { title in
                dismiss()
                navigateToItem(title)
            }
        }
        if let navigateToPerson {
            viewModel.controls.infoCard.openPersonPage = { person in
                dismiss()
                // The account travels with them: the cast list came from this
                // item's server, so that is whose person ids it holds.
                navigateToPerson(person, item.sourceAccountID)
            }
        }
        viewModel.continueWatchingSnapshot = { [homeViewModel] in
            homeViewModel?.state.value?.continueWatching ?? []
        }
        return viewModel
    }

    private func makeNeighborResolver(
        for item: MediaItem
    ) -> (@Sendable () async -> (previous: MediaItem?, next: MediaItem?))? {
        // Downloaded episode: neighbors come from the pinned set (no network),
        // so a full show plays through offline. Computed now on the main actor
        // and captured as Sendable values for the resolver closure.
        if let offline = appModel.downloads.offlineNeighborItems(for: item) {
            let previous = offline.previous
            let next = offline.next
            return { (previous: previous, next: next) }
        }
        guard item.kind == .episode, let seasonID = item.seasonID else { return nil }
        let provider = self.provider
        let accountID = item.sourceAccountID
        // Carry the show's remembered version onto the neighbours — see the tvOS
        // shell's resolver for the reasoning. Both platforms need this: the
        // neighbours arrive from the provider with no version selected, so
        // auto-advance played the server default however deliberately the viewer
        // had chosen otherwise.
        let versionPreferences = appModel.versionPreferences
        let deviceCapabilities = MediaCapabilities.detected()
        return {
            let siblings = (try? await provider.children(of: seasonID)) ?? []
            let tagged = accountID.map { id in
                siblings.map { $0.taggingSource(id) }
            } ?? siblings
            let (previous, next) = EpisodeSequence.neighbors(of: item, in: tagged)
            func applyingPreferredVersion(_ episode: MediaItem?) -> MediaItem? {
                guard let episode, episode.versions.count > 1 else { return episode }
                guard let id = DetailPlaybackSelection.preferredVersionID(
                    for: episode,
                    versions: episode.versions,
                    versionOverride: nil,
                    preferences: versionPreferences,
                    capabilities: deviceCapabilities
                ) else { return episode }
                return episode.selectingVersion(id)
            }
            return (applyingPreferredVersion(previous), applyingPreferredVersion(next))
        }
    }

    private func makeSeriesIDResolver(
        for item: MediaItem
    ) -> (@Sendable () async -> [String: String]?)? {
        guard item.kind == .episode, let seriesID = item.seriesID else { return nil }
        let provider = self.provider
        return {
            (try? await provider.item(id: seriesID))?.providerIDs
        }
    }
}
#endif
