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

/// A stable loading owner, including the mobile shell's pre-model resolution.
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

/// Full-screen playback using Plozz's **custom** player: an `AVPlayer` rendered
/// into an `AVPlayerLayer` with a hand-built transport overlay and Siri Remote
/// handling (`CustomPlayerContainer`). Going custom is what lets us show
/// Infuse-style trickplay scrubbing thumbnails — the native
/// `AVPlayerViewController` exposes no hook for server-provided scrub previews.
/// `PlayerViewModel` still owns resume, progress reporting, the transcode
/// fallback, and caption styling.
public struct PlayerView: View {
    @State private var viewModel: PlayerViewModel
    @State private var diagnosticsSampler = PlaybackDiagnosticsSampler()
    @State private var discStatus = TransientStatusPresenter(displayDuration: .seconds(5))
    /// Suspends Liquid Glass while demanding video is on screen.
    ///
    /// Optional so a player hosted outside the app root — previews, tests —
    /// simply does nothing rather than trapping on a missing dependency.
    @Environment(GlassPerformanceModel.self) private var glassPerformance: GlassPerformanceModel?
    /// Whether THIS player raised a suspension, so it releases exactly what it
    /// took. Reading the source again at teardown would be a second judgement
    /// that could disagree with the first — the request can change under a
    /// transcode retry — and leak or over-release.
    @State private var suspendedGlass = false
    /// Whether the suspension this player raised was an HDR one, so it releases
    /// the same thing it took.
    @State private var suspendedGlassWasHDR = false
    /// Smooths the HDR/Dolby-Vision HDMI display-mode switch by fading to black
    /// around it (with a timeout so it can never strand on black).
    @State private var localTransition = HDRTransitionModel()
    private var hdrTransition: HDRTransitionModel { viewModel.onDemandVeil ?? localTransition }
    @Environment(\.locale) private var locale
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    private var deviceSceneIsActive: Bool { viewModel.controls.deviceSceneIsActive }
    #else
    @Environment(\.scenePhase) private var scenePhase
    #endif
    /// The app-root window veil (injected by `RootView`). On HDR/DV exit the player
    /// engages it so black survives the dismiss into Home and covers the TV's slow
    /// physical panel switch. Optional so previews/tests without it fall back to the
    /// player-only veil behavior rather than trapping on a missing environment.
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
        onDismiss: (() -> Void)? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        self.showDiagnostics = showDiagnostics
        self.themePalette = themePalette
        self.showsSharedControls = showsSharedControls
        self.showsLoadingOverlay = showsLoadingOverlay
        self.onDismiss = onDismiss
    }


    public var body: some View {
        configuredPlayerStack
        .modifier(SpatialBoostAlert(prompt: viewModel.controls.audioEffects.spatialBoostPrompt, resolve: viewModel.resolveSpatialBoost))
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
            // Playback finished; close the player so it never freezes on the final
            // frame. Use the HDR-aware path so finishing a Dolby Vision/HDR title
            // fades cleanly back to SDR instead of flashing.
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

    /// `playerStack` plus the appearance + diagnostics lifecycle observers,
    /// split out of `body` so the ~10 chained lifecycle modifiers type-check as
    /// two shorter chains instead of one (the combined `body` measured
    /// ~148-181ms). These observers are order-independent, so relocating them
    /// across the split is a pure compile-time change with identical behavior.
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
        // The track controller isn't a View, so it can't read the environment.
        // Push the app's language in and keep it current: track menus name
        // languages in it, and an in-app language change has to reach them.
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
        // The resolved source, which is where the stream's real characteristics
        // first exist — the item that was tapped knows nothing about what a
        // transcode decided to deliver.
        .onChange(of: viewModel.diagnosticsToken) { _, _ in
            updateGlassSuspension()
        }
        // The engine's probe lands AFTER the request resolves, and for a share it
        // carries the only evidence there is. Without this the suspension is
        // decided from provider metadata that a share never fills in.
        .onChange(of: viewModel.effectiveDynamicRange) { _, _ in
            updateGlassSuspension()
        }
        .onChange(of: viewModel.diagnosticsToken) { _, _ in
            // A request resolved (initial load, cross-engine swap, or transcode
            // retry) and the engine is committed — seed the overlay with the
            // engine + source facts now, even before/if load() reaches ready.
            if needsStreamSampling { startSampling() } else { diagnosticsSampler.stop() }
        }
        .onChange(of: viewModel.playerInstanceID) { _, _ in
            // The native engine created its live AVPlayer (initial load or
            // transcode fallback); restart sampling to pick up live per-tick
            // metrics now that there's a player to read.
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

    /// The visual layer stack (base + HDR veil + spinner + diagnostics), split
    /// out of `body` so the type-checker isn't composing the overlay chain and
    /// the ~10 lifecycle modifiers as one expression. Pure extraction.
    private var playerStack: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            phaseContent
        }
        // HDR/Dolby-Vision veil: a black layer above everything that hides the
        // panel's HDMI display-mode re-sync. Opacity is driven by the transition
        // model (0 = clear, 1 = black) and always returns to 0 (settle or timeout).
        .overlay { hdrVeilOverlay }
        // Single bring-up spinner: shown while resolving/loading AND while
        // `.ready` but the engine hasn't presented its first frame yet, so the
        // viewer sees one continuous indicator from tap → first frame (no black
        // gap, no second in-player spinner on an engine swap). Above the HDR veil
        // so it stays visible during an HDMI display-mode switch.
        .overlay {
            if showsLoadingOverlay { PlayerLoadingOverlay(viewModel: viewModel) }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.showBringUpSpinner)
        .overlay(alignment: .topLeading) { diagnosticsOverlay }
    }

    /// The HDR/Dolby-Vision exit veil content, extracted from `body` so its
    /// opacity/animation chain type-checks on its own. Pure extraction.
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

    /// The diagnostics overlay content, extracted from `body`. Pure extraction —
    /// identical gating (only while `.ready` and diagnostics enabled).
    @ViewBuilder
    private var diagnosticsOverlay: some View {
        #if !os(iOS)
        // Keep diagnostics off during load/failure while Plozzigen is initializing;
        // this avoids extra SwiftUI preference/layout churn on the crash path.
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

    /// The phase-driven main content, split out of `body` so the type-checker
    /// isn't inferring the `ZStack` + `switch` + the large `.ready` container as
    /// one expression (the combined `body` measured ~148-181ms). Pure view
    /// extraction — identical structure and behavior.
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
            // Black backdrop that hosts the (not-yet-presenting) engine
            // surface. The bring-up spinner is a top-level overlay
            // (`showBringUpSpinner`) so it spans this and the `.ready`-but-
            // awaiting-first-frame window as one continuous indicator.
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

    /// The `.ready`-phase custom player, extracted so its large initializer (the
    /// `PlayerActions` closure bundle + `ThemePaletteBox` factories) type-checks
    /// on its own instead of inflating `body`. Pure extraction — no behavior change.
    private var readyPlayerContainer: some View {
        CustomPlayerContainer(
            engine: viewModel.videoEngine,
            model: viewModel.controls,
            subtitleModel: viewModel.liveSubtitles,
            actions: PlayerActions(
                seek: { viewModel.requestSeek(to: $0, undo: .largeJump) },
                skip: { viewModel.requestSeek(to: $0, undo: .skip) },
                togglePlayPause: { viewModel.togglePlayPause() },
                selectAudio: { viewModel.selectAudioOption(id: $0) },
                selectSubtitle: { viewModel.selectSubtitleOption(id: $0) },
                selectSecondarySubtitle: { viewModel.selectSecondarySubtitleOption(id: $0) },
                setPlaybackSpeed: { viewModel.setPlaybackSpeed($0) },
                setDolbyVisionFELConversion: { viewModel.setDolbyVisionFELConversion($0) },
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
                restart: { viewModel.requestSeek(to: 0, origin: "restart", undo: .largeJump) },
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
                        onExitToSurface: onExitToSurface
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
        // Rebuild the host when the engine is swapped (cross-engine
        // fallback) so it re-hosts the new engine's bare video surface.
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

    /// Dismiss with a display-aware fade that keeps the screen fully black from the
    /// moment exit begins until **after** the display has physically switched back,
    /// so there is no flash on the player-dismiss → Home handoff — even on TVs whose
    /// panel switches a beat *after* tvOS reports `displayDidSettle`.
    ///
    /// `viewModel.exitVeilKind` decides what (if anything) is being hidden: an
    /// HDR/Dolby-Vision → SDR switch, the Match Frame Rate drop back to the UI's
    /// refresh rate, or no handshake (a fast fade on tvOS). When there is a switch:
    ///   1. raise the **player** veil and let it reach solid black (pre-empt) — this
    ///      hides the switch while the player's `fullScreenCover` is still up;
    ///   2. engage the **window** veil (`DisplayVeilModel`) at the app root, which
    ///      sits *beneath* the cover and survives the dismiss into Home;
    ///   3. stop playback — this resets `preferredDisplayCriteria` and drops the
    ///      video signal, so the TV starts switching back behind the black veil;
    ///   4. dismiss promptly: the cover tears down onto the already-black window
    ///      veil, which holds through the slow physical switch and fades out after
    ///      an adaptive post-settle buffer (capped so it can never stick).
    ///
    /// If no window veil is available (previews/tests), fall back to the player-only
    /// behavior: wait for the in-player settle/timeout before dismissing.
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
            // 1. Let the player veil reach solid black before tearing the video
            //    surface down, so the switch never shows through a half-faded frame.
            await hdrTransition.awaitVeilOpaque()
            guard hdrTransition.isExiting else { return }
            if let exitKind { windowVeil?.engage(kind: exitKind) }
            // 2. Stop playback: resets `preferredDisplayCriteria` and ends the
            //    signal, so the TV starts switching back behind black. Run
            //    concurrently so the final server progress report never prolongs it.
            Task { await viewModel.stop() }
            if windowVeil != nil || exitKind == nil {
                // 3. The window veil now owns coverage through the physical switch —
                //    dismiss straight onto it (black under black, no gap).
                dismissPlayer()
            } else {
                // No window veil (previews/tests): keep the legacy behavior of
                // gating the dismiss on the in-player settle (or safety timeout).
                await hdrTransition.waitForExit()
                dismissPlayer()
            }
        }
        #else
        dismissPlayer()
        #endif
    }

    /// Starts the diagnostics sampler against the active engine. `viewModel.player`
    /// is the live `AVPlayer` for the native engine and `nil` for Plozzigen — in
    /// the latter case the sampler publishes the metadata-only baseline plus the
    /// engine name, so the overlay works on every engine.
    /// Suspends glass if what is about to play is demanding, once per player.
    ///
    /// Driven by the resolved request rather than by the item that was tapped:
    /// a transcode changes what is actually delivered, and the decision has to
    /// describe the stream being played.
    private func updateGlassSuspension() {
        let demand = GlassPerformanceBudget.demand(
            for: viewModel.sourceMetadata,
            // What the display was actually switched to, which for a share is
            // the ONLY place this is known.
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

/// Observes the tvOS display manager and reports when an HDMI display-mode switch
/// finishes, so the HDR veil can fade back in exactly when the panel has settled.
/// A no-op on platforms without `AVDisplayManager` (e.g. macOS test builds).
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
