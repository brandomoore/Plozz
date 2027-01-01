#if os(iOS)
import CoreModels
import CoreUI
import CoreNetworking
import AppRuntime
import FeatureHomeCore
import FeaturePlayback
import FeatureSettings
import StoreKit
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
        // System-only presentation cannot display software-decoded frames. Keep provider
        // negotiation but disable local fallback.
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
            onPlaybackStoppedWithoutProgress: { [weak self] in
                Task { @MainActor in
                    let accountID = item.sourceAccountID ?? session.primaryAccountID
                    await session.reconciler.finishLiveSession(
                        accountID: accountID, itemID: item.id, mutation: nil, serverScope: session.serverScope)
                    guard self?.isCurrentPlaybackSession(session) == true else { return }
                    MediaItemMutation.postContinueWatchingRefresh(accountID: accountID, itemID: item.id, kind: item.kind)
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

    // A resolved link already identifies the validated physical item and optional native file.
    // Rediscovery could substitute another copy.
    init(resolvedLinkItem item: MediaItem) {
        self.item = item
        self.startPosition = item.resumePosition ?? 0
        self.playlist = nil
        self.hasResolvedLinkSource = true
    }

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
    @Environment(\.requestReview) private var requestReview
    let orientation: PlozziOSPlayerOrientation
    @Environment(\.mediaItemNavigator) private var navigateToItem
    @Environment(\.mediaPersonSourceNavigator) private var navigateToPerson
    @State private var viewModel: PlayerViewModel?
    @State private var cinema = CinemaPreviewSession()
    private var displayedPlayer: PlayerViewModel? { cinema.player ?? viewModel }
    @State private var keyboardActions = PlozziOSPlayerKeyboardActions()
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

    let request: PlozziOSPlaybackRequest
    let initialProvider: any MediaProvider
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

    private var showsPlayerControls: Bool {
        guard versionChoice.prompt == nil, let player = displayedPlayer,
              player.phase == .ready, !player.showBringUpSpinner,
              !player.isDiscMenuPlayback || player.videoEngine.discMenu?.presentsMenu != true else { return false }
        return true
    }

    var body: some View {
        let showsControls = showsPlayerControls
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
                if showsControls {
                    PlozziOSPlayerControlsOverlay(
                        viewModel: viewModel,
                        keyboardActions: keyboardActions,
                        hasVersions: cinema.player == nil && PlayerVersionSelection.versions(for: versionItem).count > 1,
                        versionsPresented: presentsVersions,
                        onShowVersions: {
                            orientation.beginVersionChoice()
                            presentsVersions = true
                        },
                        onClose: dismiss,
                        tabletop: playerLayout
                    )
                    .environment(orientation)
                    .id(ObjectIdentifier(viewModel))
                }
            }
            if versionChoice.prompt != nil {
                PlayerVersionChoiceOverlay(model: versionChoice)
                    .transition(.opacity)
            }
        }
        .animation(orientation.isPlaybackActive ? nil : .easeInOut(duration: 0.2), value: versionChoice.prompt?.id)
        .overlay { loadingOverlay }
        .overlay {
            if versionChoice.prompt == nil, !showsControls {
                closeButton
                    .tabletopControls(playerLayout)
            }
        }
        .observePlayerTabletop($tabletop)
        .accessibilityHidden(orientation.isRotating)
        .allowsHitTesting(!orientation.isRotating)
        .overlay {
            if orientation.isRotating {
                Color.black.ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .animation(orientation.isRotating ? nil : .easeOut(duration: 0.15), value: orientation.isRotating)
        .seerRequestDestination(appModel.seerService)
        .adaptiveStatusOverlay(isPresented: cinema.player != nil && appModel.transientStatusPresenter.message != nil) {
            TransientStatusView(presenter: appModel.transientStatusPresenter)
        }
        .statusBarHidden()
        .sensoryFeedback(.impact(weight: .light), trigger: orientation.isLocked) { _, locked in locked }
        .onChange(of: orientation.isLocked) { _, locked in
            if locked {
                playbackStatus.present(icon: "lock.rotation", text: "Orientation locked")
            } else if playbackStatus.message?.icon == "lock.rotation" {
                playbackStatus.dismiss()
            }
        }
        .onChange(of: orientation.hasGeometryRequestFailed) { _, failed in
            if failed { playbackStatus.present(icon: "exclamationmark.triangle", text: "Couldn’t rotate player") }
        }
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
            // SwiftUI can retain State after the cover disappears. Release the player
            // explicitly to free its decoders and buffers.
            let outgoing = viewModel
            viewModel = nil
            if outgoing?.presentedMainFeature == true, scenePhase == .active,
               appModel.isActiveProfileAuthorized, !appModel.profiles.activeProfile.isKids {
                Appreciation.completedSession()
                if Appreciation.consume() { requestReview() }
            }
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
            if id != nil {
                viewModel?.setPaused(true)
                showedPrePlayChooser = viewModel == nil
                orientation.beginVersionChoice()
            } else if viewModel != nil, !presentsVersions {
                orientation.beginPlayback()
            }
        }
        .alert("Couldn't load versions", isPresented: $versionChoiceFailed) {
            Button("Close player") { dismiss() }
        } message: {
            Text(versionChoiceFailureMessage)
        }
        .plozzSheet(isPresented: $presentsStreamingQuality) {
            if let viewModel { PlozziOSStreamingQualitySheet(viewModel: viewModel) }
        }
        .plozzSheet(isPresented: Binding(
            get: { presentsVersions && !orientation.isRotating },
            set: { presentsVersions = $0 }
        ), onDismiss: {
            if versionChoice.prompt == nil { orientation.beginPlayback() }
        }) {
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
        // Capture settings directly. Capturing the view through appModel creates a cycle
        // from the player through its callback and back through State.
        let settings = appModel.settings
        viewModel.controls.videoZoom.bindAutoCropFraming(to: settings.playback, platform: .current)
        viewModel.controls.circadian = settings.nightShift
        viewModel.onSubtitleStyleChanged = { style in
            settings.subtitleStyle.style = style
        }
        viewModel.controls.infoCard.castDetailLoader = makeCastDetailLoader(
            for: item,
            accounts: appModel.accountsProviders.resolvedActiveAccounts,
            metadataLanguage: { (appModel.appLanguage.language.locale ?? .current).identifier },
            librarySources: { [identityIndex = appModel.identityIndex] item in
                identityIndex.identitySnapshot.sourceRefs(for: item)
            }
        )
        if let navigateToItem {
            viewModel.controls.infoCard.openTitlePage = { title in
                dismiss()
                navigateToItem(title)
            }
        }
        if let navigateToPerson {
            viewModel.controls.infoCard.openPersonPage = { person in
                dismiss()
                // Person IDs are local to the server that supplied the cast.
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
        if let offline = appModel.downloads.offlineNeighborItems(for: item) {
            let previous = offline.previous
            let next = offline.next
            return { (previous: previous, next: next) }
        }
        guard item.kind == .episode, item.seasonID != nil else { return nil }
        let provider = self.provider
        // Provider neighbors have no version selected. Resolve the show's preference
        // against each episode's own files before advancing.
        let versionPreferences = appModel.versionPreferences
        let deviceCapabilities = MediaCapabilities.detected()
        return {
            guard let (previous, next) = try? await EpisodeSequence.playbackNeighbors(
                of: item, from: provider
            ) else { return (nil, nil) }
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
