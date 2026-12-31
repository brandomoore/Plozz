#if canImport(SwiftUI)
import SwiftUI
import AVFoundation
#if canImport(AVKit)
import AVKit
#endif
import CoreModels
import CoreUI

struct SpatialBoostAlert: ViewModifier {
    let prompt: SpatialBoostPrompt?
    let resolve: (SpatialBoostPrompt, Bool) -> Void
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .onChange(of: prompt, initial: true) { _, prompt in isPresented = prompt != nil }
            .alert("Volume Boost and spatial audio", isPresented: $isPresented, presenting: prompt) { request in
                Button("Use Volume Boost") { resolve(request, true) }
                    #if os(iOS)
                    .keyboardShortcut(.defaultAction)
                    #endif
                Button("Use spatial audio") { resolve(request, false) }
            } message: { _ in
                Text("To boost spatial audio tracks, Plozz converts them to surround sound. Do you want to keep spatial audio for these tracks instead?")
            }
    }
}

public struct PlayerLoadingOverlay: View {
    private let viewModel: PlayerViewModel?
    private let discMenuRequested: Bool

    public init(viewModel: PlayerViewModel?, discMenuRequested: Bool = false) {
        self.viewModel = viewModel
        self.discMenuRequested = discMenuRequested
    }

    public var body: some View {
        if viewModel?.showBringUpSpinner ?? true {
            if let viewModel, let options = viewModel.streamingOptions, options.quality != .original {
                StreamingPlaybackLoadingView(
                    options: options, provider: viewModel.streamingProviderName,
                    phase: viewModel.streamingPreparation, transcoding: viewModel.streamingIsTranscoding,
                    h264Fallback: viewModel.streamingUsedH264Fallback,
                    hevcFallback: viewModel.streamingUsedHEVCFallback
                )
                .transition(.opacity)
            } else {
                LoadingMessagesView(
                    spinnerTint: .white, messageColor: .white.opacity(0.85),
                    showsMessages: !discMenuRequested && viewModel?.isDiscMenuPlayback != true
                )
                .accessibilityIdentifier("player-loading")
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }
}

public struct PlayerView: View {
    @State private var viewModel: PlayerViewModel
    @State private var diagnosticsSampler = PlaybackDiagnosticsSampler()
    @State private var discStatus = TransientStatusPresenter(displayDuration: .seconds(5))
    @Environment(GlassPerformanceModel.self) private var glassPerformance: GlassPerformanceModel?
    /// A transcode retry can change the request before teardown. Release the suspension
    /// actually acquired rather than inferring it from the final request.
    @State private var suspendedGlass = false
    @State private var suspendedGlassWasHDR = false
    @State private var localTransition = HDRTransitionModel()
    private var hdrTransition: HDRTransitionModel { viewModel.onDemandVeil ?? localTransition }
    #if os(tvOS)
    @State private var ownedSonos = SonosPlaybackHolder()
    private let externalSonos: SonosPlaybackHolder?
    private let sonosNamespace: String?
    private let isKidsProfile: Bool
    private var sonos: SonosPlaybackHolder { externalSonos ?? ownedSonos }
    #endif
    @Environment(\.locale) private var locale
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    private var deviceSceneIsActive: Bool { viewModel.controls.deviceSceneIsActive }
    #else
    @Environment(\.scenePhase) private var scenePhase
    #endif
    @Environment(DisplayVeilModel.self) private var displayVeil: DisplayVeilModel?
    private let showDiagnostics: Bool
    private let themePalette: ThemePalette
    private let showsSharedControls: Bool
    private let showsLoadingOverlay: Bool
    private let onDismiss: (() -> Void)?

    public init(
        viewModel: PlayerViewModel,
        showDiagnostics: Bool = false,
        themePalette: ThemePalette = .dark,
        showsSharedControls: Bool = true,
        showsLoadingOverlay: Bool = true,
        sonos: SonosPlaybackHolder? = nil,
        sonosNamespace: String? = nil,
        isKidsProfile: Bool = false,
        onDismiss: (() -> Void)? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        self.showDiagnostics = showDiagnostics
        self.themePalette = themePalette
        self.showsSharedControls = showsSharedControls
        self.showsLoadingOverlay = showsLoadingOverlay
        #if os(tvOS)
        self.externalSonos = sonos
        self.sonosNamespace = sonosNamespace
        self.isKidsProfile = isKidsProfile
        #endif
        self.onDismiss = onDismiss
    }

    #if os(tvOS)
    private var sonosKind: SonosProfileKind? {
        guard externalSonos == nil else { return nil }
        return viewModel.currentItemKind.map(SonosPlaybackStart.profileKind(for:))
    }
    #endif

    private var controlsSonos: SonosPlaybackHolder? {
        #if os(tvOS)
        sonos
        #else
        nil
        #endif
    }

    public var body: some View {
        configuredPlayerStack
        .modifier(SpatialBoostAlert(prompt: viewModel.controls.audioEffects.spatialBoostPrompt, resolve: viewModel.resolveSpatialBoost))
        #if os(tvOS)
        .sonosPlayback(
            ownedSonos,
            kind: sonosKind,
            namespace: sonosNamespace,
            isKids: isKidsProfile,
            transportVisible: false,
            hostsToast: false
        )
        .onChange(of: viewModel.controls.selectedAudioBadges, initial: true) { _, badges in
            sonos.contentBadges = badges
        }
        #endif
        #if canImport(UIKit)
        .transientStatusOverlay(presenter: discStatus, palette: themePalette)
        .onChange(of: discNotice, initial: true) { _, notice in
            if let notice {
                discStatus.present(icon: "exclamationmark.triangle", text: notice)
            } else {
                discStatus.dismiss()
            }
        }
        .discPlaybackSheet(isPresented: $viewModel.showsDiscVideos) {
            DiscVideoPicker(model: viewModel, close: { viewModel.showsDiscVideos = false })
        }
        #endif
        #if os(iOS)
        .modifier(MobilePlaybackDisplaySleepModifier(
            playbackActive: viewModel.wantsForegroundDisplayAwake, sceneIsActive: deviceSceneIsActive
        ))
        #endif
        .onChange(of: viewModel.shouldDismiss) { _, shouldDismiss in
            if shouldDismiss { dismissSmoothly() }
        }
        .onChange(of: viewModel.effectiveDynamicRange) { oldRange, newRange in
            guard viewModel.onDemandVeil == nil else { return }
            hdrTransition.reconcile(
                from: oldRange,
                to: newRange,
                inheritedPreservedRange: viewModel.inheritedPreservedDynamicRange
            )
        }
        .onChange(of: viewModel.dynamicRangeTransitionToken) { _, _ in
            guard viewModel.onDemandVeil == nil else { return }
            if viewModel.effectiveDynamicRange.isAwaitingEngineProbe {
                hdrTransition.restartProbeTransition(hint: viewModel.effectiveDynamicRange.bestAvailable)
            } else {
                hdrTransition.beginFrameRateTransition()
            }
        }
        .modifier(DisplaySettleObserver { hdrTransition.displayDidSettle() })
        #if os(iOS)
        .background {
            let model = viewModel
            PlayerSceneLifecycleReader { phase in
                model.controls.presentation.deviceSceneIsActive = phase == .active
                Self.handleScenePhase(phase, viewModel: model)
            }
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        #else
        .onChange(of: scenePhase) { _, phase in
            Self.handleScenePhase(phase, viewModel: viewModel)
        }
        #endif
        .onDisappear {
            #if os(iOS)
            HandoffDiagnostics.emit("session PLAYER_DISAPPEAR wired=\(viewModel.controls.externalDisplayActive)")
            #endif
            hdrTransition.cancelTransition()
            discStatus.dismiss()
            diagnosticsSampler.stop()
            releaseGlassSuspension()
            Task { await viewModel.stop() }
        }
    }

    private static func handleScenePhase(_ phase: ScenePhase, viewModel: PlayerViewModel) {
        HandoffDiagnostics.emit("session SCENE phase=\(phase)")
        switch phase {
        case .active:
            Task { await viewModel.resumeAfterBackground() }
        case .inactive:
            viewModel.didBecomeInactive()
        case .background:
            viewModel.didEnterBackground()
        @unknown default:
            viewModel.suspendForBackground()
        }
    }

    private var configuredPlayerStack: some View {
        playerStack
        .onAppear {
            DisplayTransitionDiagnostics.emit("player appear \(DisplayTransitionDiagnostics.displayState)")
            guard viewModel.onDemandVeil == nil else { return }
            viewModel.displayMatchesContent = DisplayContentMatching.isEnabled
            hdrTransition.isDynamicRangeFadeEnabled = viewModel.fadesOnDynamicRangeChange
            hdrTransition.isFrameRateFadeEnabled = viewModel.fadesOnFrameRateChange
            hdrTransition.synchronize(
                with: viewModel.effectiveDynamicRange,
                inheritedPreservedRange: viewModel.inheritedPreservedDynamicRange
            )
        }
        .task {
            viewModel.updateArtworkPolicy(artworkPolicy)
            viewModel.controls.diagnosticsEnabled = showDiagnostics
            await viewModel.load()
            if needsStreamSampling { startSampling() }
        }
        .onAppear { viewModel.appLocale = locale }
        .onChange(of: artworkPolicy) { _, policy in
            viewModel.updateArtworkPolicy(policy)
        }
        .onChange(of: locale) { _, newLocale in
            viewModel.appLocale = newLocale
            viewModel.refreshTrackMenusForLanguageChange()
        }
        .onChange(of: viewModel.controls.diagnosticsEnabled) { _, _ in
            if needsStreamSampling {
                if diagnosticsSampler.isSampling {
                    diagnosticsSampler.setSystemMetricsEnabled(viewModel.controls.diagnosticsEnabled)
                } else {
                    startSampling()
                }
            } else {
                diagnosticsSampler.stop()
            }
        }
        .onChange(of: viewModel.diagnosticsToken) { _, _ in
            updateGlassSuspension()
        }
        .onChange(of: viewModel.effectiveDynamicRange) { _, _ in
            updateGlassSuspension()
        }
        .onChange(of: viewModel.diagnosticsToken) { _, _ in
            if needsStreamSampling { startSampling() } else { diagnosticsSampler.stop() }
        }
        .onChange(of: viewModel.playerInstanceID) { _, _ in
            if needsStreamSampling { startSampling() } else { diagnosticsSampler.stop() }
        }
        .onChange(of: viewModel.phase) { _, phase in
            if case .failed = phase, !viewModel.controls.diagnosticsEnabled { diagnosticsSampler.stop() }
        }
        #if os(iOS)
        .plozzSheet(isPresented: Binding(
            get: { viewModel.controls.diagnosticsEnabled },
            set: { viewModel.controls.diagnosticsEnabled = $0 }
        )) {
            NavigationStack {
                PlaybackDiagnosticsOverlay(
                    diagnostics: diagnosticsSampler.latest, presentation: .mobile,
                    streamingError: viewModel.streamingQualityError
                )
                    .navigationTitle("Playback Diagnostics")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { viewModel.controls.diagnosticsEnabled = false }
                        }
                    }
            }
            .presentationDetents([.large])
        }
        #endif
    }

    private var playerStack: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            phaseContent
        }
        .overlay { hdrVeilOverlay }
        .overlay {
            if showsLoadingOverlay { PlayerLoadingOverlay(viewModel: viewModel) }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.showBringUpSpinner)
        .overlay(alignment: .topLeading) { diagnosticsOverlay }
    }

    private var hdrVeilOverlay: some View {
        Color.black
            .opacity(hdrTransition.veilOpacity)
            .ignoresSafeArea()
            .allowsHitTesting(hdrTransition.veilOpacity > 0.01)
            .animation(
                .easeInOut(duration: hdrTransition.fadeDuration),
                value: hdrTransition.veilOpacity
            )
    }

    @ViewBuilder
    private var diagnosticsOverlay: some View {
        #if !os(iOS)
        if viewModel.controls.diagnosticsEnabled, viewModel.phase == .ready {
            PlaybackDiagnosticsOverlay(
                diagnostics: diagnosticsSampler.latest,
                televisionControlsLayout: viewModel.controls.subtitleLayout
            )
                .environment(\.themePalette, themePalette)
                .allowsHitTesting(false)
                .ignoresSafeArea()
                .transition(.opacity)
        }
        #endif
    }

    @ViewBuilder
    private var phaseContent: some View {
        #if canImport(UIKit)
        if viewModel.isDiscMenuPlayback, let state = viewModel.videoEngine.discMenu,
           state.presentsMenu {
            DiscMenuPlayerContent(
                model: viewModel, state: state, dismiss: dismissPlayer,
                showVideos: { viewModel.showsDiscVideos = true }
            )
        } else {
            ordinaryPhaseContent
                #if os(iOS)
                .externalVideoDisplay(
                    eligible: !showsSharedControls && !viewModel.isDiscMenuPlayback
                        && !viewModel.controls.presentation.systemPresentationActive
                        && (viewModel.phase == .ready ||
                            (viewModel.phase == .loading && viewModel.controls.externalDisplayActive)),
                    deviceSceneIsActive: deviceSceneIsActive,
                    changed: viewModel.setExternalDisplayActive
                )
                #endif
        }
        #else
        ordinaryPhaseContent
        #endif
    }

    #if canImport(UIKit)
    private var discNotice: LocalizedStringResource? {
        guard viewModel.isDiscMenuPlayback, let state = viewModel.videoEngine.discMenu,
              state.failure == nil else { return nil }
        return state.notice
    }
    #endif

    @ViewBuilder
    private var ordinaryPhaseContent: some View {
        switch viewModel.phase {
        case .loading:
            VideoSurfaceContainer(
                engine: viewModel.videoEngine, zoom: viewModel.controls.videoZoom.settings,
                fitsInsideSafeArea: fitsVideoInsideSafeArea
            )
                .id(viewModel.engineToken)
                .ignoresSafeArea()

        case .ready:
            readyPlayerContainer

        case .failed where viewModel.isCinemaPreview:
            Color.black.ignoresSafeArea()
        case .failed:
            VStack(spacing: 24) {
                StreamingPlaybackFailureView(
                    message: viewModel.playbackFailureReport?.message
                        ?? viewModel.streamingQualityError?.userMessage
                        ?? StreamingPlaybackFailure(kind: .unknown).userMessage,
                    report: viewModel.playbackFailureReport,
                    showsForcedTranscodingHint: viewModel.showsForcedTranscodingFailureHint,
                    onRetryOriginal: viewModel.canRetryOriginalQuality ? { viewModel.retryOriginalQuality() } : nil,
                    versions: viewModel.controls.versions,
                    onRetry: { viewModel.retryPlayback() },
                    onDismiss: { dismissPlayer() }
                )
                if viewModel.hasDiscVideos {
                    Button("Disc videos") { viewModel.showsDiscVideos = true }
                        .contextMenu {
                            if viewModel.isSelectedDiscVideo {
                                Button("Play video") { viewModel.playVideoWithoutMenus() }
                            }
                        }
                }
            }
        }
    }

    private var readyPlayerContainer: some View {
        CustomPlayerContainer(
            engine: viewModel.videoEngine,
            model: viewModel.controls,
            subtitleModel: viewModel.liveSubtitles,
            actions: PlayerActions(
                seek: { target in viewModel.requestSeek(to: target) },
                togglePlayPause: { viewModel.togglePlayPause() },
                selectAudio: { viewModel.selectAudioOption(id: $0) },
                selectSubtitle: { viewModel.selectSubtitleOption(id: $0) },
                selectSecondarySubtitle: { viewModel.selectSecondarySubtitleOption(id: $0) },
                setPlaybackSpeed: { viewModel.setPlaybackSpeed($0) },
                setDolbyVisionProfile7: { viewModel.setDolbyVisionProfile7($0) },
                setVideoUpscaling: { viewModel.setVideoUpscaling($0) },
                setAudioDelay: { viewModel.setAudioDelay($0) },
                setVolumeBoost: { viewModel.setVolumeBoost($0, replacingSpatialAudio: $1) },
                setAudioDelayLive: { viewModel.setAudioDelayLive($0) },
                setSubtitleDelay: { viewModel.setSubtitleDelay($0) },
                setDialogEnhance: { viewModel.setDialogEnhanceEnabled($0) },
                setSubtitleStyle: { viewModel.applySubtitleStyle($0) },
                searchRemoteSubtitles: { viewModel.searchRemoteSubtitles(language: $0) },
                refreshRemoteSubtitleSearch: { viewModel.refreshRemoteSubtitleSearch() },
                downloadRemoteSubtitle: { viewModel.downloadAndLoadRemoteSubtitle($0) },
                playNextEpisode: { if let next = viewModel.nextEpisode { viewModel.playEpisode(next) } },
                playPreviousEpisode: { if let prev = viewModel.previousEpisode { viewModel.playEpisode(prev) } },
                restart: { viewModel.requestSeek(to: 0, origin: "restart") },
                skipSegment: { viewModel.skipActiveSegment() },
                autoSkipSegment: { viewModel.autoSkipActiveSegment() },
                dismissSkip: { viewModel.dismissActiveSkipSegment() },
                playUpNext: { viewModel.selectUpNextCard() },
                dismissUpNext: { viewModel.dismissUpNextCard() },
                dismiss: { dismissSmoothly() }
            ),
            scrubPreview: viewModel.scrubPreview,
            authenticatedHTTPResolver:
                viewModel.authenticatedHTTPResolver,
            makeGeneratedScrubStills: { viewModel.makeGeneratedScrubStills() },
            showsSharedControls: showsSharedControls,
            fitsInsideSafeArea: fitsVideoInsideSafeArea,
            themePalette: ThemePaletteBox(
                makeControls: { model, actions, onExitToSurface in
                    AnyView(PlayerControls(
                        model: model,
                        player: viewModel,
                        palette: themePalette,
                        actions: actions,
                        onExitToSurface: onExitToSurface,
                        sonos: controlsSonos
                    ))
                },
                makeSkipButton: { model, onSkip, onDismiss, onPlayPause in
                    AnyView(SkipSegmentButton(
                        model: model,
                        palette: themePalette,
                        onSkip: onSkip,
                        onDismiss: onDismiss,
                        onPlayPause: onPlayPause
                    ))
                },
                makeUpNextCard: { model, onPlayNext, onDismiss, onPlayPause in
                    AnyView(UpNextCardView(
                        model: model,
                        palette: themePalette,
                        onPlayNext: onPlayNext,
                        onDismiss: onDismiss,
                        onPlayPause: onPlayPause
                    ))
                }
            )
        )
        .id(viewModel.engineToken)
        .ignoresSafeArea()
    }

    private var fitsVideoInsideSafeArea: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    private func dismissPlayer() {
        viewModel.cinemaSession?.cancel()
        if let onDismiss { onDismiss() } else { dismiss() }
    }

    /// Stopping playback starts the HDMI switch, and the panel can settle after tvOS reports
    /// completion. Raise black before stopping and keep the window veil across dismissal.
    private func dismissSmoothly() {
        viewModel.displayMatchesContent = DisplayContentMatching.isEnabled
        DisplayTransitionDiagnostics.emit(
            "player exit veil=\(viewModel.exitVeilKind.map { "\($0)" } ?? "none") \(DisplayTransitionDiagnostics.displayState)"
        )
        #if os(tvOS)
        let exitKind = viewModel.exitVeilKind
        guard hdrTransition.exitDestination != .dismissal else { return }
        hdrTransition.beginOnDemandExit(kind: exitKind)
        let windowVeil = displayVeil
        Task { @MainActor in
            await hdrTransition.awaitVeilOpaque()
            guard hdrTransition.isExiting else { return }
            if let exitKind { windowVeil?.engage(kind: exitKind) }
            Task { await viewModel.stop() }
            if windowVeil != nil || exitKind == nil {
                dismissPlayer()
            } else {
                await hdrTransition.waitForExit()
                dismissPlayer()
            }
        }
        #else
        dismissPlayer()
        #endif
    }

    private func updateGlassSuspension() {
        let demand = GlassPerformanceBudget.demand(
            for: viewModel.sourceMetadata,
            resolvedRange: viewModel.effectiveDynamicRange.bestAvailable,
            probedWidth: viewModel.engineProbedFacts?.videoWidth
        )
        guard demand.isDemanding != suspendedGlass else { return }
        if demand.isDemanding {
            glassPerformance?.beginDemandingPlayback(isHDR: demand.isHDR)
            suspendedGlassWasHDR = demand.isHDR
        } else {
            glassPerformance?.endDemandingPlayback(isHDR: suspendedGlassWasHDR)
            suspendedGlassWasHDR = false
        }
        suspendedGlass = demand.isDemanding
    }

    private func releaseGlassSuspension() {
        guard suspendedGlass else { return }
        suspendedGlass = false
        glassPerformance?.endDemandingPlayback(isHDR: suspendedGlassWasHDR)
        suspendedGlassWasHDR = false
    }

    private var needsStreamSampling: Bool {
        if viewModel.controls.diagnosticsEnabled { return true }
        if case .failed = viewModel.phase { return false }
        return viewModel.deliveryMode == .transcode
    }

    private func startSampling() {
        let model = viewModel
        let token = model.diagnosticsToken
        let playerID = model.playerInstanceID
        diagnosticsSampler.start(
            player: model.diagnosticsPlayer,
            playerProvider: { [weak model] in model?.diagnosticsPlayer },
            mode: viewModel.deliveryMode,
            metadata: viewModel.sourceMetadata,
            engineName: viewModel.engineDisplayName,
            capabilities: viewModel.mediaCapabilities,
            sourceProvider: viewModel.sourceProvider,
            serverName: viewModel.serverName,
            sourceFileName: viewModel.diagnosticsSourceFileName,
            streamURL: viewModel.diagnosticsStreamURL,
            engineTelemetry: { [weak model] in model?.engineLiveTelemetry },
            probedFacts: { [weak model] in model?.engineProbedFacts },
            includesSystemMetrics: viewModel.controls.diagnosticsEnabled,
            onStreamDetails: { [weak model] details in
                model?.updateCurrentStreamDetails(details, token: token, playerID: playerID)
            }
        )
    }
}

struct DisplaySettleObserver: ViewModifier {
    var onSwitchStart: (() -> Void)? = nil
    let onSettle: () -> Void

    func body(content: Content) -> some View {
        #if os(tvOS)
        content.onReceive(
            NotificationCenter.default.publisher(for: .AVDisplayManagerModeSwitchEnd)
        ) { _ in
            onSettle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVDisplayManagerModeSwitchStart)) { _ in
            onSwitchStart?()
        }
        #else
        content
        #endif
    }
}

#endif
