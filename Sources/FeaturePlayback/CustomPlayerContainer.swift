#if canImport(UIKit)
import UIKit
import SwiftUI
import QuartzCore
import CoreModels
import CoreNetworking
import CoreUI

@MainActor
struct PlayerActions {
    /// Commits a seek. The view model serializes requests and keeps the latest target.
    var seek: (TimeInterval) -> Void = { _ in }
    var togglePlayPause: () -> Void = {}
    var selectAudio: (Int) -> Void = { _ in }
    var selectSubtitle: (Int) -> Void = { _ in }
    var selectSecondarySubtitle: (Int) -> Void = { _ in }
    var setPlaybackSpeed: (Double) -> Void = { _ in }
    var setDolbyVisionProfile7: (DolbyVisionProfile7Mode) -> Void = { _ in }
    var setVideoUpscaling: (VideoUpscaling) -> Void = { _ in }
    var setAudioDelay: (TimeInterval) -> Void = { _ in }
    var setVolumeBoost: (PlayerVolumeBoost, Bool) -> Void = { _, _ in }
    var setAudioDelayLive: (TimeInterval) -> Bool = { _ in false }
    var setSubtitleDelay: (TimeInterval) -> Void = { _ in }
    var setDialogEnhance: (Bool) -> Void = { _ in }
    var setSubtitleStyle: (SubtitleStyle) -> Void = { _ in }
    /// Pass nil to search in the preferred subtitle language.
    var searchRemoteSubtitles: (String?) -> Void = { _ in }
    var refreshRemoteSubtitleSearch: () -> Void = {}
    var downloadRemoteSubtitle: (RemoteSubtitle) -> Void = { _ in }
    var playNextEpisode: () -> Void = {}
    var playPreviousEpisode: () -> Void = {}
    var restart: () -> Void = {}
    var skipSegment: () -> Void = {}
    var autoSkipSegment: () -> Void = {}
    var dismissSkip: () -> Void = {}
    /// Swap episodes in place so the full-screen player stays presented.
    var playUpNext: () -> Void = {}
    var dismissUpNext: () -> Void = {}
    var dismiss: () -> Void = {}
}

/// Both engines use UIKit for analog Siri Remote scrubbing over the engine's video surface.
struct CustomPlayerContainer: UIViewControllerRepresentable {
    @Environment(PlaybackSettingsModel.self) private var playbackSettings: PlaybackSettingsModel?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    private var autoHideMode: PlaybackControlsAutoHide {
        voiceOver || switchControl ? .never : playbackSettings?.settings.controlsAutoHide ?? PlaybackSettings.default.controlsAutoHide
    }
    let engine: any VideoEngine
    let model: PlayerControlsModel
    let subtitleModel: LiveSubtitleModel
    let actions: PlayerActions
    let scrubPreview: ScrubPreviewSource?
    let authenticatedHTTPResolver:
        (any AuthenticatedHTTPResourceResolving)?
    let makeGeneratedScrubStills: (@MainActor () -> (any ScrubStillExtracting)?)?
    let showsSharedControls: Bool
    let fitsInsideSafeArea: Bool
    let themePalette: ThemePaletteBox

    init(
        engine: any VideoEngine,
        model: PlayerControlsModel,
        subtitleModel: LiveSubtitleModel,
        actions: PlayerActions,
        scrubPreview: ScrubPreviewSource?,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)?,
        makeGeneratedScrubStills: (@MainActor () -> (any ScrubStillExtracting)?)? = nil,
        showsSharedControls: Bool = true,
        fitsInsideSafeArea: Bool = false,
        themePalette: ThemePaletteBox
    ) {
        self.engine = engine
        self.model = model
        self.subtitleModel = subtitleModel
        self.actions = actions
        self.scrubPreview = scrubPreview
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.makeGeneratedScrubStills = makeGeneratedScrubStills
        self.showsSharedControls = showsSharedControls
        self.fitsInsideSafeArea = fitsInsideSafeArea
        self.themePalette = themePalette
    }

    func makeUIViewController(context: Context) -> PlayerInputViewController {
        let controller = PlayerInputViewController(
            engine: engine, model: model, actions: actions, fitsInsideSafeArea: fitsInsideSafeArea
        )
        if showsSharedControls {
            controller.autoHideMode = autoHideMode
            controller.configureScrubPreview(
                scrubPreview,
                authenticatedHTTPResolver: authenticatedHTTPResolver,
                generatedStills: makeGeneratedScrubStills?()
            )
        }
        controller.attachVideoSurface()
        controller.attachSubtitleOverlay(subtitleModel)
        if showsSharedControls {
            controller.attachControls(
                themePalette: themePalette,
                hardwareTier: context.environment.plozzHardwareTier,
                reduceTransparency: context.environment.plozzReduceTransparency
            )
        }
        return controller
    }

    func updateUIViewController(_ controller: PlayerInputViewController, context: Context) {
        controller.actions = actions
        controller.setSuspendedByModal(!context.environment.isEnabled)
        if showsSharedControls { controller.autoHideMode = autoHideMode }
        controller.fitsInsideSafeArea = fitsInsideSafeArea
        #if os(iOS)
        let layout = context.environment.playerTabletopLayout
        controller.videoPresentation.updateReflection(height: layout.reflectionHeight, tabletop: layout.isActive,
                                                     horizontalFoldY: layout.horizontalFoldY)
        #endif
    }

    static func dismantleUIViewController(_ controller: PlayerInputViewController, coordinator: ()) {
        controller.stopSubtitleClock()
    }
}

struct VideoSurfaceContainer: UIViewRepresentable {
    #if os(iOS)
    @Environment(\.playerTabletopLayout) private var tabletop
    #endif
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.playbackReflectionColorScheme) private var reflectionColorScheme
    let engine: any VideoEngine
    var zoom = PlayerVideoZoom()
    var aspectRatio: Double? = nil
    var fitsInsideSafeArea = false
    var subtitleViewport: VideoSubtitleViewport?
    var needsPictureSubtitles = false
    var reflectionHeight: CGFloat = 0
    var topReflectionHeight: CGFloat = 0
    var leadingReflectionWidth: CGFloat = 0
    var trailingReflectionWidth: CGFloat = 0
    var previewCornerRadius: CGFloat = 0
    var reflectionIsActive = true
    var ambientMode = false

    private func updateReflection(_ view: VideoPresentationView) {
        view.ambientMode = ambientMode
        #if os(iOS)
        if tabletop.isActive || tabletop.horizontalFoldY != nil {
            view.updateReflection(height: tabletop.reflectionHeight, isActive: reflectionIsActive,
                                  tabletop: tabletop.isActive, horizontalFoldY: tabletop.horizontalFoldY)
            return
        }
        #endif
        view.updateReflection(
            height: reflectionHeight, topHeight: topReflectionHeight,
            leftWidth: layoutDirection == .rightToLeft ? trailingReflectionWidth : leadingReflectionWidth,
            rightWidth: layoutDirection == .rightToLeft ? leadingReflectionWidth : trailingReflectionWidth,
            previewCornerRadius: previewCornerRadius,
            lightAppearance: reflectionColorScheme == .light,
            isActive: reflectionIsActive
        )
    }

    func makeUIView(context: Context) -> VideoPresentationView {
        let root = VideoPresentationView(frame: .zero)
        root.subtitleViewport = subtitleViewport
        root.attach(engine, deferringOffscreenAttachment: true)
        updateReflection(root)
        root.update(zoom: zoom, aspectRatio: aspectRatio, fitsInsideSafeArea: fitsInsideSafeArea,
                    needsPictureSubtitles: needsPictureSubtitles)
        return root
    }

    func updateUIView(_ uiView: VideoPresentationView, context: Context) {
        uiView.subtitleViewport = subtitleViewport
        uiView.attach(engine, deferringOffscreenAttachment: true)
        updateReflection(uiView)
        uiView.update(zoom: zoom, aspectRatio: aspectRatio, fitsInsideSafeArea: fitsInsideSafeArea,
                      needsPictureSubtitles: needsPictureSubtitles)
    }
}

/// Place behind the subtitles to measure their coordinate space when only the video ignores safe
/// areas.
struct VideoSubtitleViewportReader: UIViewRepresentable {
    let viewport: VideoSubtitleViewport

    func makeUIView(context: Context) -> VideoSubtitleViewportView {
        let view = VideoSubtitleViewportView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.viewport = viewport
        return view
    }

    func updateUIView(_ uiView: VideoSubtitleViewportView, context: Context) {
        uiView.viewport = viewport
    }
}

final class VideoSubtitleViewportView: UIView {
    weak var viewport: VideoSubtitleViewport? {
        didSet { viewport?.attachSubtitleView(self) }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        viewport?.scheduleUpdate()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        viewport?.scheduleUpdate()
    }
}

struct ThemePaletteBox {
    let makeControls: (PlayerControlsModel, PlayerOptionsActions, @escaping () -> Void) -> AnyView
    let makeSkipButton: (PlayerControlsModel, @escaping () -> Void, @escaping (PlaybackOverlayDestination) -> Void, @escaping () -> Void) -> AnyView
    let makeUpNextCard: (PlayerControlsModel, @escaping () -> Void, @escaping (PlaybackOverlayDestination) -> Void, @escaping () -> Void) -> AnyView
}

/// Keep controls beside this surface, not inside it. TVUIKit projects even disabled artwork when an
/// ancestor gains focus.
final class PlayerInputView: UIView {
    var allowsFocus = true
    override var canBecomeFocused: Bool {
#if os(tvOS)
        allowsFocus
#else
        false
#endif
    }
}

/// Scrubbing previews the timeline without seeking the engine, even while a previous seek settles.
final class PlayerInputViewController: UIViewController, UIGestureRecognizerDelegate {
    var actions: PlayerActions
    var fitsInsideSafeArea: Bool {
        didSet {
            if fitsInsideSafeArea != oldValue, isViewLoaded { updateSubtitleVideoRect() }
        }
    }
    private let engine: any VideoEngine
    private let model: PlayerControlsModel
    private var scrubPreviewCoordinator: ScrubPreviewCoordinator?

    private var autoHideTask: Task<Void, Never>?
    private var autoHideBackGuard = ControlsAutoHidePolicy.BackGuard()
    var initialControlsTrigger: PlaybackControlsDelay.Trigger = .initialPresentation
    var autoHideMode = PlaybackSettings.default.controlsAutoHide {
        didSet {
            if oldValue != autoHideMode, model.controlsVisible { scheduleAutoHide() }
        }
    }
    private var refreshTask: Task<Void, Never>?
    private var skipHintTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var remoteScanActive = false
    private var swipePreviewCadence = ScrubPreviewCadence()
    private var swipePreviewTask: Task<Void, Never>?
    private var swipePreviewDeadline: TimeInterval?
    private var selectHoldRecognizer: UILongPressGestureRecognizer?
    private var scrubGesture = ScrubGestureInterpreter()
    private var lastPanSampleTimestamp: TimeInterval?
    private var resumeAfterScrub = false

    /// Delay a flick's commit so another swipe can extend the same scrub without seeking,
    /// buffering and resuming between swipes.
    private var scrubCommitTask: Task<Void, Never>?

    private let scrubDiag = ScrubDiagnostics()
#if os(tvOS)
    private let remoteTouchInput = RemoteTouchInput()
#endif
    private var surfacePan: PlayerSurfacePanGestureRecognizer?
    private var selectRecognizer: UIGestureRecognizer?

    #if !os(iOS)
    /// tvOS follows the engine's sleep policy. On iOS the presentation owns the lease through
    /// startup and buffering.
    private let idleSleepGuard = DisplayWakeLease()
    #endif

    /// Disable surface gestures while the control bar owns focus so SwiftUI receives
    /// navigation.
    private enum FocusContext {
        case surface, controlBar, skipButton, upNext

        var policyFocus: ControlsAutoHidePolicy.Focus {
            switch self {
            case .surface: return .surface
            case .controlBar: return .controlBar
            case .skipButton: return .skipButton
            case .upNext: return .upNext
            }
        }
    }
    private var focusContext: FocusContext = .surface

    private var lastControlBarActivity: Int = 0

    private var controlBarHost: UIHostingController<AnyView>?

    private var skipButtonHost: UIHostingController<AnyView>?
    private var presentingSkipButton = false
    private var upNextHost: UIHostingController<AnyView>?
    private var presentingUpNext = false
    /// Playback seconds, not wall time, so pausing also freezes the countdown.
    private var autoSkipAtSeconds: TimeInterval?
    private var presentedSkipSegmentID: String?

    private var surfaceRecognizers: [UIGestureRecognizer] = []

    private var subtitleOverlayHost: UIHostingController<LiveSubtitleOverlay>?
    private var subtitleModel: LiveSubtitleModel?
    private let scheduledArtwork = ScheduledASSArtworkView()
    #if os(tvOS)
    private var timedPicture: TimedSubtitlePicture? {
        willSet { timedPicture?.detach() }
    }
    var isPresentingTimedPicture: Bool { timedPicture?.isPresenting == true }
    #endif
    private var hasArtworkSink = false
    /// Sample the engine clock every frame but publish only when the active cues change.
    private var subtitleClock: CADisplayLink?

    private let playerInputView = PlayerInputView()
    fileprivate let videoPresentation = VideoPresentationView(frame: .zero)

    init(
        engine: any VideoEngine, model: PlayerControlsModel, actions: PlayerActions,
        fitsInsideSafeArea: Bool = false
    ) {
        self.engine = engine
        self.model = model
        self.actions = actions
        self.fitsInsideSafeArea = fitsInsideSafeArea
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .black
        playerInputView.frame = root.bounds
        playerInputView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addSubview(playerInputView)
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
#if os(tvOS)
        installGestures()
        NotificationCenter.default.addObserver(
            self, selector: #selector(interruptRemoteScan),
            name: UIApplication.willResignActiveNotification, object: nil
        )
#endif
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateSubtitleVideoRect()
    }

    #if os(tvOS)
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if controlBarHost != nil, model.controlBar.cinemaFocus != nil {
            enterControlBar(entry: .trackControls)
        }
    }
    #endif

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
#if os(tvOS)
        if model.controlBar.cinemaFocus == nil {
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
#endif
        startRefreshLoop()
        startSubtitleClock()
#if os(tvOS)
        remoteTouchInput.start { [weak self] in
            guard let self, viewIfLoaded?.window?.windowScene?.isInFront == true,
                  let focused = UIFocusSystem(for: view)?.focusedItem else { return }
            let ownsFocus = view.contains(focused)
            HandoffDiagnostics.emit("remote PLAY_PAUSE origin=controller focused=\(ownsFocus) paused=\(model.intendsPause)")
            guard ownsFocus else { return }
            handleRemoteButton()
        }
        if controlBarHost != nil, model.controlsVisible, model.controlBar.cinemaFocus == nil {
            scheduleAutoHide(after: initialControlsTrigger)
        }
#endif
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSubtitleClock()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        refreshTask?.cancel()
        refreshTask = nil
        cancelAutoHide()
        skipHintTask?.cancel()
        model.skipGesture.hintVisible = false
        stopRemoteScan()
        cancelScrubCommit()
        resetSwipePreviewCadence()
        if ScrubDiagnostics.forceScrubRefresh { engine.setScrubRefreshBoost(false) }
        #if !os(iOS)
        idleSleepGuard.allowSleep()
        #endif
#if os(tvOS)
        remoteTouchInput.stop()
#endif
    }

    override var canBecomeFirstResponder: Bool {
#if os(tvOS)
        true
#else
        false
#endif
    }

    func configureScrubPreview(
        _ source: ScrubPreviewSource?,
        authenticatedHTTPResolver:
            (any AuthenticatedHTTPResourceResolving)?,
        generatedStills: (any ScrubStillExtracting)? = nil
    ) {
        resetSwipePreviewCadence()
        scrubPreviewCoordinator?.clear()
        scrubPreviewCoordinator = nil
        model.previewImage = nil

        guard let coordinator = ScrubPreviewCoordinator(
            source: source,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            generatedStills: generatedStills
        ) else {
            PlozzLog.playback.debug(
                "Scrub preview unavailable: no usable server previews and no on-device fallback"
            )
            return
        }
        coordinator.onImageChange = { [weak self] image in
            self?.model.previewImage = image
        }
        scrubPreviewCoordinator = coordinator
        switch source {
        case .tiled(let manifest) where manifest.isUsable:
            PlozzLog.playback.debug(
                "Configured Jellyfin tiled scrub preview (\(manifest.tileResources.count) tiles, intervalMs=\(manifest.intervalMs))"
            )
        case .plexBIF:
            PlozzLog.playback.debug("Configured Plex BIF scrub preview")
        default:
            break
        }
        prefetchThumbnailsSoon()
    }

    /// Give initial video buffering priority over downloading trickplay previews.
    private func prefetchThumbnailsSoon() {
        let coordinator = scrubPreviewCoordinator
        guard coordinator != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.scrubPreviewCoordinator === coordinator else { return }
            coordinator?.prefetch()
        }
    }

    func attachVideoSurface() {
        model.videoZoom.supportsActivePicture = engine.supportsActivePictureAnalysis
        videoPresentation.frame = view.bounds
        videoPresentation.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #if os(iOS)
        videoPresentation.attach(engine, deferringOffscreenAttachment: true)
        #else
        videoPresentation.attach(engine)
        #endif
        videoPresentation.update(zoom: model.videoZoom.settings, fitsInsideSafeArea: fitsInsideSafeArea)
        view.insertSubview(videoPresentation, at: 0)
    }

    func attachSubtitleOverlay(_ model: LiveSubtitleModel) {
        subtitleModel = model
        let host = UIHostingController(rootView: LiveSubtitleOverlay(
            model: model, controls: self.model, scheduledArtwork: scheduledArtwork
        ))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(host)
        view.insertSubview(host.view, at: 1)
        host.didMove(toParent: self)
        subtitleOverlayHost = host
    }

    private func updateSubtitleVideoRect() {
        videoPresentation.ambientMode = model.videoZoom.profileSettings?.settings.ambientMode == true
        videoPresentation.update(
            zoom: model.videoZoom.settings, fitsInsideSafeArea: fitsInsideSafeArea,
            needsPictureSubtitles: subtitleModel.map { $0.hasContent && $0.style.positionReference == .picture } ?? false
        )
        videoPresentation.layoutIfNeeded()
        guard let subtitleModel else { return }
        let rect = videoPresentation.videoRect
        if subtitleModel.videoRect != rect {
            subtitleModel.videoRect = rect
        }
        if subtitleModel.activePictureRect != videoPresentation.activePictureRect {
            subtitleModel.activePictureRect = videoPresentation.activePictureRect
        }
        let sourceAspect = model.videoZoom.settings.mode == .stretch ? videoPresentation.sourceAspectRatio : nil
        if subtitleModel.sourceVideoAspectRatio != sourceAspect {
            subtitleModel.sourceVideoAspectRatio = sourceAspect
        }
    }

    private func startSubtitleClock() {
        subtitleClock?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tickSubtitleClock))
        link.add(to: .main, forMode: .common)
        subtitleClock = link
    }

    fileprivate func stopSubtitleClock() {
        #if os(tvOS)
        timedPicture = nil
        #endif
        subtitleClock?.invalidate()
        subtitleClock = nil
        setArtworkSinkEnabled(false)
        _ = engine.updateFrameSubtitlePresentation(eligible: false, offset: 0)
        subtitleModel?.primaryInVideoFrame = false
    }

    private func setArtworkSinkEnabled(_ enabled: Bool) {
        guard hasArtworkSink != enabled else { return }
        hasArtworkSink = enabled
        engine.setScheduledASSArtworkSink(enabled ? scheduledArtwork : nil)
        if !enabled { scheduledArtwork.reset() }
    }

    @objc private func tickSubtitleClock() {
        updateSubtitleVideoRect()
        setArtworkSinkEnabled(subtitleModel?.permitsScheduledASSArtwork == true)
        if let subtitleModel {
            let style = subtitleModel.style
            let eligible = subtitleModel.permitsScheduledASSArtwork && !subtitleModel.isHDR && !subtitleModel.hasSecondaryTrack
                && style.permitsFrameSubtitle && subtitleModel.offset == 0 && model.videoZoom.settings.mode == .fit
                && (!style.avoidsPlayerControls || model.subtitleLayout.frames.isEmpty)
            let owns = engine.updateFrameSubtitlePresentation(eligible: eligible, offset: subtitleModel.offset)
                || scheduledArtwork.scheduleDecoded(subtitleModel, engine: engine)
            if owns != subtitleModel.primaryInVideoFrame { subtitleModel.primaryInVideoFrame = owns }
        }
        let time = engine.subtitlePresentationTime
        if let subtitleModel, subtitleModel.hasContent {
            engine.renderSubtitles(at: time, offset: subtitleModel.offset, style: subtitleModel.style)
        }
        scheduledArtwork.pruneElapsedFrames()
        #if os(tvOS)
        updateTimedPicture()
        #endif
        subtitleModel?.tick(engine: engine)
    }

    #if os(tvOS)
    private func updateTimedPicture() {
        guard let item = scheduledArtwork.animatedPlayerItem, let player = engine.nowPlayingPlayer,
              player.currentItem === item, player.timeControlStatus == .playing, player.rate == 1,
              engine.diagnosticRoute == .localHLS, engine.streamingOutputDynamicRange == .sdr,
              engine.isPlaybackPositionReady, engine.croppedSurfaceAspectRatio == nil,
              !model.isScrubbing, !model.isSeeking, !model.systemPresentationActive,
              !model.externalDisplayActive, !player.isExternalPlaybackActive,
              model.videoZoom.settings.mode == .fit, videoPresentation.window?.windowScene?.isInFront == true,
              let rect = videoPresentation.videoRect, !rect.isEmpty, let timebase = item.timebase else {
            timedPicture = nil
            return
        }
        if timedPicture?.item !== item || timedPicture?.timebase !== timebase {
            timedPicture = TimedSubtitlePicture(item: item, timebase: timebase, host: videoPresentation)
        }
        let now = item.currentTime().seconds
        timedPicture?.present(engine.decodedSubtitlePictures(from: now, through: now + ScheduledASSArtworkView.sampleLead),
                              in: rect)
    }
    #endif

    /// Keep the controls mounted but noninteractive outside the bar so they cannot intercept
    /// indirect touches or take focus.
    func attachControls(
        themePalette: ThemePaletteBox,
        hardwareTier: HardwarePerformanceTier = .standard,
        reduceTransparency: Bool = false
    ) {
        model.controlBarVisible = false
        model.isPanelOpen = false
        model.controlBar.focusArmed = false
        model.controlBar.settled = false
        model.controlBar.infoCardOpen = false
        model.controlBar.episodeBrowserOpen = false
        model.remotePlayPause.onSystemCommand = { [weak self] in
            guard let self else { return }
            if self.remoteScanActive {
                self.resumeAfterScrub = false
                self.commitScrub()
            }
            self.revealAfterPlayPause()
        }
        let exitToSurface: () -> Void = { [weak self] in self?.exitToSurface() }
        let actions = PlayerOptionsActions(
            togglePlayPause: { [weak self] in self?.togglePlayPauseFromControlBar() },
            selectAudio: { [weak self] in self?.actions.selectAudio($0) },
            selectSubtitle: { [weak self] in self?.actions.selectSubtitle($0) },
            selectSecondarySubtitle: { [weak self] in self?.actions.selectSecondarySubtitle($0) },
            setPlaybackSpeed: { [weak self] in self?.actions.setPlaybackSpeed($0) },
            setDolbyVisionProfile7: { [weak self] in self?.actions.setDolbyVisionProfile7($0) },
            setVideoUpscaling: { [weak self] in self?.actions.setVideoUpscaling($0) },
            setAudioDelay: { [weak self] in self?.actions.setAudioDelay($0) },
            setVolumeBoost: { [weak self] in self?.actions.setVolumeBoost($0, $1) },
            setAudioDelayLive: { [weak self] in self?.actions.setAudioDelayLive($0) ?? false },
            setSubtitleDelay: { [weak self] in self?.actions.setSubtitleDelay($0) },
            setDialogEnhance: { [weak self] in self?.actions.setDialogEnhance($0) },
            setSubtitleStyle: { [weak self] in self?.actions.setSubtitleStyle($0) },
            searchRemoteSubtitles: { [weak self] in self?.actions.searchRemoteSubtitles($0) },
            refreshRemoteSubtitleSearch: { [weak self] in self?.actions.refreshRemoteSubtitleSearch() },
            downloadRemoteSubtitle: { [weak self] in self?.actions.downloadRemoteSubtitle($0) },
            playNextEpisode: { [weak self] in self?.actions.playNextEpisode() },
            playPreviousEpisode: { [weak self] in self?.actions.playPreviousEpisode() },
            restart: { [weak self] in self?.actions.restart() },
            restoreInfoFocus: { [weak self] in
                guard let self, self.focusContext == .controlBar else { return }
                self.model.controlBar.entry = .info
                self.model.controlBar.settled = false
                self.requestControlBarFocusUpdate()
            }
        )
        func overlayHost(_ content: AnyView) -> UIHostingController<AnyView> {
            #if os(tvOS)
            UIHostingController(rootView: AnyView(content
                .correctsUnannouncedForeground()
                .environment(\.plozzHardwareTier, hardwareTier)
                .environment(\.plozzReduceTransparency, reduceTransparency)
                .environment(\.plozzReducePanelGlass, hardwareTier.isLegacy || reduceTransparency)))
            #else
            UIHostingController(rootView: content)
            #endif
        }
        let host = overlayHost(themePalette.makeControls(model, actions, exitToSurface))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        // UIKit's remembered item overrides SwiftUI's preferred focus. Let the entry
        // direction choose the target each time.
        host.restoresFocusAfterTransition = false
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        controlBarHost = host

        let skipHost = overlayHost(
            themePalette.makeSkipButton(
                model,
                { [weak self] in self?.performSkip() },
                { [weak self] destination in self?.dismissSkipButton(to: destination) },
                { [weak self] in self?.togglePlayPauseFromOverlay() }
            )
        )
        skipHost.view.backgroundColor = .clear
        skipHost.view.isUserInteractionEnabled = false
        addChild(skipHost)
        skipHost.view.frame = view.bounds
        skipHost.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(skipHost.view)
        skipHost.didMove(toParent: self)
        skipButtonHost = skipHost

        // Skip and Up Next can coexist. Only the focused host accepts input.
        let upNextCardHost = overlayHost(
            themePalette.makeUpNextCard(
                model,
                { [weak self] in self?.playUpNext() },
                { [weak self] destination in
                    if destination == .otherOverlay {
                        if self?.presentingSkipButton == true { self?.enterSkipButton() }
                    } else {
                        self?.dismissUpNextCard()
                    }
                },
                { [weak self] in self?.togglePlayPauseFromOverlay() }
            )
        )
        upNextCardHost.view.backgroundColor = .clear
        upNextCardHost.view.isUserInteractionEnabled = false
        addChild(upNextCardHost)
        upNextCardHost.view.frame = view.bounds
        upNextCardHost.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(upNextCardHost.view)
        upNextCardHost.didMove(toParent: self)
        upNextHost = upNextCardHost
    }

    // MARK: Engine state refresh

    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshFromEngine()
                // Poll faster during a seek to release the optimistic timeline
                // position as soon as the engine catches up.
                let settling = (self?.model.pendingSeekTarget != nil)
                let interval: UInt64 = settling ? 60_000_000 : 250_000_000
                try? await Task.sleep(nanoseconds: interval)
            }
        }
    }

    private func refreshFromEngine() {
        #if !os(iOS)
        idleSleepGuard.keepAwake(engine.preventsDisplaySleep || model.skipGesture.scanLevel != 0)
        #endif
        let resolution = PlaybackClockReconciler.reconcile(
            snapshot: .init(
                currentTime: engine.currentTime,
                duration: engine.duration,
                bufferedPosition: engine.bufferedPosition,
                isPaused: engine.isPaused,
                isLoading: engine.status == .loading),
            isScrubbing: model.isScrubbing,
            pendingSeekTarget: model.pendingSeekTarget,
            isResumeConfirming: model.isResumeConfirming)

        if let duration = resolution.duration { model.duration = duration }
        if resolution.clearPendingSeek { model.pendingSeekTarget = nil }
        if let currentSeconds = resolution.currentSeconds { model.currentSeconds = currentSeconds }
        if let bufferedSeconds = resolution.bufferedSeconds { model.bufferedSeconds = bufferedSeconds }
        if let isPaused = resolution.isPaused { model.isPaused = isPaused }

        if resolution.shouldEvaluateSkip { evaluateSkipPresentation() }

        // Navigation counts as activity even without a playback command.
        if focusContext == .controlBar, model.controlBarActivity != lastControlBarActivity {
            lastControlBarActivity = model.controlBarActivity
            scheduleAutoHide()
        }
    }

    // MARK: Skip intro/credits presentation

    /// Automatic offers must not take focus from an active scrub or the control bar.
    func evaluateSkipPresentation() {
        // A later natural entry into the same segment must not inherit this seek's
        // restrictions.
        if let landing = model.skipSegments.seekLanding,
           model.skipSegments.segments.activeSkippable(at: model.currentSeconds)?.id != landing.segmentID {
            model.skipSegments.seekLanding = nil
        }

        guard view.isUserInteractionEnabled, model.upNextCard.disposition != .advancing else {
            if presentingSkipButton { exitSkipButton() }
            if presentingUpNext { exitUpNext() }
            return
        }
        if model.upNextActive {
            presentUpNextIfNeeded()
        } else if presentingUpNext {
            exitUpNext()
        }

        guard let segment = model.activeSkipSegment else {
            if presentingSkipButton { exitSkipButton() }
            return
        }
        if presentingSkipButton, presentedSkipSegmentID != segment.id { exitSkipButton() }

        let deadlineReached = autoSkipAtSeconds.map { model.currentSeconds >= $0 } ?? false
        switch SkipPresentationDecision.action(
            skipMode: model.skipMode,
            wasSeekEntered: model.activeSkipWasSeekEntered,
            presentingButton: presentingSkipButton,
            focusIsSurface: focusContext == .surface || focusContext == .upNext,
            isScrubbing: model.isScrubbing,
            autoDelayDeadlineReached: deadlineReached
        ) {
        case .tearDownIfPresenting:
            if presentingSkipButton { exitSkipButton() }
        case let .presentManual(stealFocus):
            enterSkipButton(stealFocus: stealFocus && !presentingUpNext)
        case .autoInstant:
            actions.autoSkipSegment()
        case .beginAutoDelay:
            autoSkipAtSeconds = model.currentSeconds + model.automaticSkipDelay
            model.autoSkipAtSeconds = autoSkipAtSeconds
            enterSkipButton(stealFocus: !presentingUpNext)
        case .fireAutoDelay:
            autoSkipFromDelay()
        case .none:
            break
        }
    }

    private func enterSkipButton(stealFocus: Bool = true) {
        presentedSkipSegmentID = model.activeSkipSegment?.id
        presentingSkipButton = true
        model.skipSegments.presentation = stealFocus && skipButtonHost != nil ? .focused : .passive
        guard stealFocus, skipButtonHost != nil else {
            return
        }
        focusContext = .skipButton
        if presentingUpNext { model.upNextCard.presentation = .passive }
        upNextHost?.view.isUserInteractionEnabled = false
        // Auto-hide needs surface focus, so hide the transport before the button takes
        // focus.
        hideControls()
        setSurfaceRecognizers(enabled: false)
        skipButtonHost?.view.isUserInteractionEnabled = true
        playerInputView.allowsFocus = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func exitSkipButton() {
        presentedSkipSegmentID = nil
        presentingSkipButton = false
        model.skipSegments.presentation = .hidden
        autoSkipAtSeconds = nil
        model.autoSkipAtSeconds = nil
        skipButtonHost?.view.isUserInteractionEnabled = false
        // The control bar may have taken focus while the button was visible.
        if focusContext == .skipButton {
            focusContext = .surface
            playerInputView.allowsFocus = true
            setSurfaceRecognizers(enabled: true)
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    private func performSkip() {
        actions.skipSegment()
        exitSkipButton()
        flashControls()
    }

    /// Play/Pause must leave the focused overlay in place without revealing the transport.
    private func togglePlayPauseFromOverlay() {
        togglePlayPauseFromPress()
    }

    private func autoSkipFromDelay() {
        actions.skipSegment()
        exitSkipButton()
    }

    private func dismissSkipButton(to destination: PlaybackOverlayDestination) {
        guard focusContext == .skipButton else { return }
        if destination == .otherOverlay {
            if presentingUpNext { enterUpNext() }
            return
        }
        actions.dismissSkip()
        exitSkipButton()
        if destination == .info { handleDown() }
    }

    // MARK: Up Next card presentation

    private func presentUpNextIfNeeded() {
        guard !presentingUpNext, !model.isScrubbing,
              focusContext == .surface || focusContext == .skipButton else { return }
        enterUpNext(stealFocus: focusContext == .surface && !model.shouldPresentUpNextPassively)
    }

    private func enterUpNext(stealFocus: Bool = true) {
        presentingUpNext = true
        model.upNextCard.presentation = stealFocus && upNextHost != nil ? .focused : .passive
        guard stealFocus, upNextHost != nil else {
            return
        }
        focusContext = .upNext
        if presentingSkipButton { model.skipSegments.presentation = .passive }
        skipButtonHost?.view.isUserInteractionEnabled = false
        hideControls()
        setSurfaceRecognizers(enabled: false)
        upNextHost?.view.isUserInteractionEnabled = true
        playerInputView.allowsFocus = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// SwiftUI disabling the player does not release UIKit remote focus. Return it to the
    /// surface before a modal needs it.
    func setSuspendedByModal(_ suspended: Bool) {
        guard view.isUserInteractionEnabled == suspended else { return }
        if suspended {
            if presentingUpNext { exitUpNext() }
            if presentingSkipButton { exitSkipButton() }
        }
        view.isUserInteractionEnabled = !suspended
    }

    private func exitUpNext() {
        presentingUpNext = false
        model.upNextCard.presentation = .hidden
        upNextHost?.view.isUserInteractionEnabled = false
        if focusContext == .upNext {
            focusContext = .surface
            playerInputView.allowsFocus = true
            setSurfaceRecognizers(enabled: true)
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    private func playUpNext() {
        actions.playUpNext()
        exitUpNext()
    }

    private func dismissUpNextCard() {
        actions.dismissUpNext()
        exitUpNext()
    }

    // MARK: Focus

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
#if os(tvOS)
        if focusContext == .skipButton, let skipButtonHost {
            return [skipButtonHost.view]
        }
        if focusContext == .upNext, let upNextHost {
            return [upNextHost.view]
        }
        if focusContext == .controlBar, let controlBarHost {
            return [controlBarHost.view]
        }
        return [playerInputView]
#else
        return super.preferredFocusEnvironments
#endif
    }

    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        guard ScrubDiagnostics.enabled else { return }
        let previous = context.previouslyFocusedView.map { String(describing: type(of: $0)) } ?? "none"
        let next = context.nextFocusedView.map { String(describing: type(of: $0)) } ?? "none"
        ScrubDiagnostics.note(
            "remote-focus from=\(previous) to=\(next) heading=\(context.focusHeading.rawValue) context=\(focusContext)")
    }

    // MARK: Gestures

    private func installGestures() {
        let pan = PlayerSurfacePanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        pan.allowedPressTypes = []
        pan.delegate = self
        pan.onStationaryTap = { [weak self] in self?.handleSurfaceTap() }
        view.addGestureRecognizer(pan)
        surfaceRecognizers.append(pan)
        surfacePan = pan

        let select = addPress(.select, #selector(handleSelect))
        selectRecognizer = select
        selectHoldRecognizer = addHold(.select, tap: select)
        surfaceRecognizers.append(select)
        surfaceRecognizers.append(addPress(.playPause, #selector(handlePlayPause)))
        surfaceRecognizers.append(addPress(.menu, #selector(handleMenu)))
        let left = addPress(.leftArrow, #selector(handleLeft))
        let right = addPress(.rightArrow, #selector(handleRight))
        addHold(.leftArrow, tap: left)
        addHold(.rightArrow, tap: right)
        surfaceRecognizers.append(contentsOf: [left, right])
        surfaceRecognizers.append(addPress(.upArrow, #selector(handleUp)))
        surfaceRecognizers.append(addPress(.downArrow, #selector(handleDown)))
    }

    @discardableResult
    private func addPress(_ type: UIPress.PressType, _ action: Selector) -> UIGestureRecognizer {
        let recognizer = UITapGestureRecognizer(target: self, action: action)
        recognizer.allowedPressTypes = [NSNumber(value: type.rawValue)]
        recognizer.allowedTouchTypes = []
        recognizer.delegate = self
        view.addGestureRecognizer(recognizer)
        return recognizer
    }

    @discardableResult
    private func addHold(_ type: UIPress.PressType, tap: UIGestureRecognizer) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(handleSeekHold(_:)))
        hold.minimumPressDuration = RemoteSeekScan.holdDuration
        hold.allowedPressTypes = [NSNumber(value: type.rawValue)]
        hold.allowedTouchTypes = []
        hold.delegate = self
        tap.require(toFail: hold)
        view.addGestureRecognizer(hold)
        surfaceRecognizers.append(hold)
        return hold
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
        surfacePan?.cancelTap()
        if (gestureRecognizer === selectRecognizer || gestureRecognizer === selectHoldRecognizer),
           press.type == .select, focusContext == .surface {
            var position: RemoteClickInterpreter.Position?
#if os(tvOS)
            if press.key == nil {
                position = remoteTouchInput.pressedPosition(at: press.timestamp)
            }
#endif
            surfacePan?.click.selectBegan(position: position)
            if model.isScrubbing { cancelScrubCommit() }
        }
        if press.type == .leftArrow || press.type == .rightArrow {
            surfacePan?.click.selectBegan(position: nil)
            if model.isScrubbing { cancelScrubCommit() }
        }
        if ScrubDiagnostics.enabled,
           gestureRecognizer.allowedPressTypes.contains(NSNumber(value: press.type.rawValue)) {
            ScrubDiagnostics.note(
                "remote-press type=\(press.type.rawValue) phase=\(press.phase.rawValue) force=\(press.force) "
                    + "time=\(press.timestamp) context=\(focusContext) paused=\(model.isPaused) scrubbing=\(model.isScrubbing)")
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer is UILongPressGestureRecognizer {
            guard focusContext == .surface, canSeekFromPosition else { return false }
            if gestureRecognizer === selectHoldRecognizer {
                return (surfacePan?.click.pendingAction ?? .select) != .select
            }
        }
        if gestureRecognizer === surfacePan {
            return surfacePan?.click.suppressesPan != true
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // A click must still complete if its contact already started a pan.
        (gestureRecognizer === surfacePan
            && (otherGestureRecognizer === selectRecognizer || otherGestureRecognizer is UILongPressGestureRecognizer))
            || (otherGestureRecognizer === surfacePan
                && (gestureRecognizer === selectRecognizer || gestureRecognizer is UILongPressGestureRecognizer))
    }

    // MARK: Scrubbing

    private var scrubTuning: ScrubGeometry.Tuning {
        // Scale seconds per point against a two-hour runtime to keep swipe distance
        // proportional. The floor keeps very short clips scrubbable.
        let durationScale = min(max(model.timelineDuration / 7200, 0.05), 1.6)
        return ScrubGeometry.Tuning(
            baseSecondsPerPoint: 0.18 * durationScale,
            accelOnsetSpeed: 500,
            accelSaturationSpeed: 3500,
            maxAccelMultiplier: 5)
    }

    /// A duration retained during engine rebuild is not a usable playhead. Block new seeks
    /// without stranding an existing scrub.
    private var canSeekFromPosition: Bool {
        let duration = model.timelineDuration
        return duration.isFinite && duration > 0 && (model.isScrubbing || engine.status != .loading)
    }

    @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard canSeekFromPosition else { return }
        guard focusContext == .surface else { return }
        guard surfacePan?.click.suppressesPan != true else { return }
        switch gesture.state {
        case .began:
            if model.isScrubbing { cancelScrubCommit() }
            scrubGesture.begin()
            lastPanSampleTimestamp = (gesture as? PlayerSurfacePanGestureRecognizer)?.contactStartTimestamp
            ScrubDiagnostics.note("remote-pan began context=\(focusContext)")
            advanceScrub(using: gesture)
        case .changed:
            advanceScrub(using: gesture)
        case .ended, .cancelled, .failed:
            if gesture.state == .ended { advanceScrub(using: gesture) }
            ScrubDiagnostics.note("remote-pan end state=\(gesture.state.rawValue) axis=\(scrubGesture.axis)")
            let outcome = scrubGesture.ended(
                gestureEnded: gesture.state == .ended,
                velocityX: Double(gesture.velocity(in: view).x),
                isScrubbing: model.isScrubbing)
            if HandoffDiagnostics.remoteTouchTrace, outcome != .none {
                HandoffDiagnostics.emit("input PAN_END phase=\(gesture.state.rawValue) decision=\(outcome)")
            }
            switch outcome {
            case .none:
                if model.isScrubbing, !remoteScanActive, scrubCommitTask == nil { scheduleScrubCommit() }
            case .cancel:
                cancelScrub()
            case .commit:
                commitScrub()
            case .bridgeCommit:
                scheduleScrubCommit()
            }
        default:
            break
        }
    }

    private func traceVerticalSwipe(
        _ direction: String, phase: UIGestureRecognizer.State, translation: CGPoint
    ) {
        HandoffDiagnostics.emit(
            "input SWIPE_VERTICAL dir=\(direction) phase=\(phase.rawValue)"
                + " x=\(Int(translation.x)) y=\(Int(translation.y))"
        )
    }

    private func advanceScrub(using gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view)
        let sampleStart = ScrubDiagnostics.enabled ? CACurrentMediaTime() : 0
        let timestamp = (gesture as? PlayerSurfacePanGestureRecognizer)?.sampleTimestamp ?? CACurrentMediaTime()
        let elapsed = lastPanSampleTimestamp.map { max(0, timestamp - $0) } ?? (1.0 / 60.0)
        lastPanSampleTimestamp = timestamp
        let wasUndecided = scrubGesture.axis == .undecided
        let outcome = scrubGesture.changed(
            translationX: Double(translation.x),
            translationY: Double(translation.y),
            velocityX: Double(gesture.velocity(in: view).x),
            isScrubbing: model.isScrubbing,
            seekWithoutPausing: model.skipGesture.seekWithoutPausing,
            isPaused: model.isPaused,
            elapsed: elapsed)
        if HandoffDiagnostics.remoteTouchTrace, wasUndecided,
           scrubGesture.axis != .undecided || gesture.state == .ended,
           let start = surfacePan?.contactStartTimestamp {
            let speed = gesture.velocity(in: view)
            HandoffDiagnostics.emit(
                "input PAN id=\(start) ms=\((timestamp - start) * 1000) x=\(translation.x) y=\(translation.y)"
                    + " vx=\(speed.x) vy=\(speed.y) decision=\(outcome) paused=\(model.isPaused)"
            )
        }
        if ScrubDiagnostics.enabled, wasUndecided, scrubGesture.axis != .undecided {
            ScrubDiagnostics.note(
                "remote-pan lock phase=\(gesture.state.rawValue) dt=\(elapsed) x=\(translation.x) y=\(translation.y) outcome=\(outcome) "
                    + "paused=\(model.isPaused) scrubbing=\(model.isScrubbing)")
        }
        switch outcome {
        case .ignore, .pendingHorizontal:
            break
        case .enterControlBar:
            traceVerticalSwipe("down", phase: gesture.state, translation: translation)
            if model.isScrubbing, !remoteScanActive { scheduleScrubCommit() }
            handleDown()
        case .moveUp:
            traceVerticalSwipe("up", phase: gesture.state, translation: translation)
            if model.isScrubbing, !remoteScanActive { scheduleScrubCommit() }
            handleUp()
        case .flashAndSuppress:
            flashControls()
        case let .advance(deltaPoints, smoothedSpeed, beginScrub, continueTraversal):
            stopRemoteScan()
            if continueTraversal { cancelScrubCommit() }
            if beginScrub { self.beginScrub() }
            model.scrubSeconds = ScrubGeometry.advance(
                scrubSeconds: model.scrubSeconds,
                translationDeltaPoints: deltaPoints,
                speedPointsPerSecond: smoothedSpeed,
                tuning: scrubTuning,
                duration: model.timelineDuration)
            swipePreviewCadence.update(speed: smoothedSpeed, delta: deltaPoints)
            let cacheHit = updateSwipePreviewThumbnail()
            if ScrubDiagnostics.enabled {
                scrubDiag.recordSample(
                    handlerMs: (CACurrentMediaTime() - sampleStart) * 1000,
                    cacheHit: cacheHit)
            }
        }
    }

    private func beginScrub() {
        cancelAutoHide()
        resetSwipePreviewCadence()
        resumeAfterScrub = !model.isPaused
        model.isScrubbing = true
        model.scrubSeconds = model.timelineSeekOrigin
        model.controlsVisible = true
        if !model.isPaused { actions.togglePlayPause() }
        ScrubDiagnostics.note("boost-call engine=\(type(of: engine)) force=\(ScrubDiagnostics.forceScrubRefresh)")
        if ScrubDiagnostics.forceScrubRefresh { engine.setScrubRefreshBoost(true) }
        scrubDiag.begin()
        updatePreviewThumbnail()
    }

    private func commitScrub() {
        guard model.isScrubbing else { return }
        stopRemoteScan()
        resetSwipePreviewCadence()
        cancelScrubCommit()
        let target = model.scrubSeconds
        // Restore playback intent before a cross-clip seek so the incoming player does not
        // inherit the preview pause.
        if resumeAfterScrub, model.isPaused, model.currentClipTime(at: target) == nil {
            actions.togglePlayPause()
            resumeAfterScrub = false
        }
        model.seekOnTimeline(to: target, localSeek: actions.seek)
        // Clearing isScrubbing reveals the status glyph. Resume first to avoid flashing the
        // preview pause.
        if resumeAfterScrub, model.isPaused { actions.togglePlayPause() }
        model.isScrubbing = false
        scrubPreviewCoordinator?.clear()
        model.skipGesture.indicatorOnLeft = false
        if ScrubDiagnostics.forceScrubRefresh { engine.setScrubRefreshBoost(false) }
        scrubDiag.end("commit")
        scheduleAutoHide()
    }

    private func scheduleScrubCommit() {
        scrubCommitTask?.cancel()
        scrubCommitTask = Task { [weak self] in
            try? await Task.sleep(for: ScrubGestureInterpreter.flickBridgeWindow)
            guard let self, !Task.isCancelled else { return }
            self.scrubCommitTask = nil
            self.commitScrub()
        }
    }

    private func cancelScrubCommit() {
        scrubCommitTask?.cancel()
        scrubCommitTask = nil
    }

    private func cancelScrub() {
        guard model.isScrubbing else { return }
        stopRemoteScan()
        resetSwipePreviewCadence()
        cancelScrubCommit()
        // Restore playback intent before revealing the status glyph, as on commit.
        if resumeAfterScrub, model.isPaused { actions.togglePlayPause() }
        model.isScrubbing = false
        scrubPreviewCoordinator?.clear()
        if ScrubDiagnostics.forceScrubRefresh { engine.setScrubRefreshBoost(false) }
        scrubDiag.end("cancel")
        scheduleAutoHide()
    }

    @discardableResult
    private func updatePreviewThumbnail() -> Bool {
        guard let scrubPreviewCoordinator, let local = model.currentClipTime(at: model.scrubSeconds) else {
            scrubPreviewCoordinator?.clear()
            model.previewImage = nil
            return true
        }
        return scrubPreviewCoordinator.update(for: local)
    }

    private func resetSwipePreviewCadence() {
        swipePreviewTask?.cancel()
        swipePreviewTask = nil
        swipePreviewDeadline = nil
        swipePreviewCadence = ScrubPreviewCadence()
    }

    @discardableResult
    private func updateSwipePreviewThumbnail() -> Bool? {
        guard scrubPreviewCoordinator != nil else { return updatePreviewThumbnail() }
        let now = CACurrentMediaTime()
        let delay = swipePreviewCadence.remainingDelay(at: now)
        if delay == 0 {
            swipePreviewTask?.cancel()
            swipePreviewTask = nil
            swipePreviewDeadline = nil
            swipePreviewCadence.didRequest(at: now)
            return updatePreviewThumbnail()
        }

        let deadline = now + delay
        if deadline < (swipePreviewDeadline ?? .infinity) - 0.001 {
            swipePreviewTask?.cancel()
            swipePreviewDeadline = deadline
            swipePreviewTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                swipePreviewTask = nil
                swipePreviewDeadline = nil
                guard model.isScrubbing, !remoteScanActive else { return }
                updateSwipePreviewThumbnail()
            }
        }
        return nil
    }

    // MARK: Button handlers

    @objc func handleSeekHold(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            if gesture.allowedPressTypes.contains(NSNumber(value: UIPress.PressType.leftArrow.rawValue)) {
                advanceRemoteScan(forward: false)
            } else if gesture.allowedPressTypes.contains(NSNumber(value: UIPress.PressType.rightArrow.rawValue)) {
                advanceRemoteScan(forward: true)
            } else {
                switch surfacePan?.click.takeAction() ?? .select {
                case .skipBackward: advanceRemoteScan(forward: false)
                case .skipForward: advanceRemoteScan(forward: true)
                case .select: break
                }
            }
        case .cancelled, .failed:
            interruptRemoteScan()
        default:
            break
        }
    }

    func advanceRemoteScan(forward: Bool) {
        guard focusContext == .surface, canSeekFromPosition else { return }
        resetSwipePreviewCadence()
        cancelScrubCommit()
        if !model.isScrubbing { beginScrub() }
        remoteScanActive = true
        skipHintTask?.cancel()
        model.skipGesture.hintVisible = false
        model.skipGesture.scanLevel = RemoteSeekScan.nextLevel(model.skipGesture.scanLevel, forward: forward)
        guard scanTask == nil else { return }
        scanTask = Task { [weak self] in
            var previous = CACurrentMediaTime()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled else { return }
                let now = CACurrentMediaTime()
                // Bound elapsed time so a main-thread stall cannot jump the
                // timeline.
                let elapsed = min(0.25, max(0, now - previous))
                previous = now
                guard let self, self.remoteScanActive else { return }
                guard self.model.isScrubbing else {
                    self.stopRemoteScan()
                    return
                }
                self.advanceRemoteScan(elapsed: elapsed)
            }
        }
    }

    func advanceRemoteScan(elapsed: TimeInterval) {
        guard remoteScanActive, model.isScrubbing, elapsed.isFinite, elapsed >= 0 else { return }
        model.scrubSeconds = RemoteSeekScan.position(
            from: model.scrubSeconds, level: model.skipGesture.scanLevel,
            elapsed: elapsed, duration: model.timelineDuration
        )
        updatePreviewThumbnail()
        if model.scrubSeconds <= 0 || model.scrubSeconds >= model.timelineDuration {
            scanTask?.cancel()
            scanTask = nil
            model.skipGesture.scanLevel = 0
        }
    }

    private func stopRemoteScan() {
        scanTask?.cancel()
        scanTask = nil
        model.skipGesture.scanLevel = 0
        remoteScanActive = false
    }

    @objc func interruptRemoteScan() {
        if remoteScanActive { cancelScrub() }
    }

    func handleSurfaceTap() {
        guard focusContext == .surface, !model.isScrubbing, model.skipGesture.showsControlsOnTap else { return }
        if !model.controlsVisible {
            model.timelineClock.isEnabled = false
            flashControls()
        } else if !model.timelineClock.isEnabled {
            model.timelineClock.isEnabled = true
            flashControls()
        } else {
            hideControls()
        }
    }

    @objc func handleSelect() {
        guard focusContext == .surface else { return }
        let action = surfacePan?.click.takeAction() ?? .select
        ScrubDiagnostics.note("remote-select action=\(action) scrubbing=\(model.isScrubbing) paused=\(model.isPaused)")
        switch action {
        case .skipBackward:
            handleDirectionalSkip(forward: false, edgeClick: true)
            return
        case .skipForward:
            handleDirectionalSkip(forward: true, edgeClick: true)
            return
        case .select:
            break
        }
        if model.isScrubbing {
            commitScrub()
        } else if !model.controlsVisible && !model.skipGesture.showsControlsOnTap {
            flashControls()
        } else {
            actions.togglePlayPause()
            revealAfterPlayPause()
        }
    }

    #if os(tvOS)
    func handleRemoteButton() {
        guard model.intendsPause, !model.isScrubbing, !model.isPanelOpen,
              model.remotePlayPause.admit(.remoteButton) else { return }
        actions.togglePlayPause()
        revealAfterPlayPause()
    }
    #endif

    @objc func handlePlayPause() {
        if remoteScanActive {
            guard model.remotePlayPause.admit(.press) else { return }
            resumeAfterScrub = true
            commitScrub()
            revealAfterPlayPause()
            return
        }
        if model.isScrubbing { commitScrub() }
        togglePlayPauseFromPress()
        revealAfterPlayPause()
    }

    private func togglePlayPauseFromControlBar() {
        togglePlayPauseFromPress()
        revealAfterPlayPause()
    }

    /// The same physical press may already have arrived as a Now Playing command.
    private func togglePlayPauseFromPress() {
        guard model.remotePlayPause.admit(.press) else { return }
        actions.togglePlayPause()
    }

    private func revealAfterPlayPause() {
        guard ControlsAutoHidePolicy.playPauseRevealsTransport(focus: focusContext.policyFocus) else { return }
        flashControls(after: .playPause)
    }

    @objc func handleMenu() {
        if model.isScrubbing {
            cancelScrub()
        } else if model.controlsVisible {
            hideControls()
        } else if !autoHideBackGuard.consumeBack(at: ContinuousClock.now) {
            actions.dismiss()
        }
    }

    @objc func handleLeft() { handleDirectionalSkip(forward: false, edgeClick: false) }
    @objc func handleRight() { handleDirectionalSkip(forward: true, edgeClick: false) }

    private func handleDirectionalSkip(forward: Bool, edgeClick: Bool) {
        guard focusContext == .surface else { return }
        if HandoffDiagnostics.remoteTouchTrace {
            HandoffDiagnostics.emit("input PRESS source=\(edgeClick ? "edge" : "arrow") forward=\(forward) scan=\(remoteScanActive)")
        }
        if remoteScanActive {
            advanceRemoteScan(forward: forward)
            return
        }
        skip(by: forward ? model.skipGesture.forwardInterval.seconds : -model.skipGesture.backwardInterval.seconds)
    }

    @objc private func handleDown() {
        guard focusContext == .surface, !model.isScrubbing else { return }
        enterControlBar(entry: .info)
    }

    /// Up can focus a passive Skip or Up Next offer without forcing focus on the viewer when a
    /// seek lands.
    @objc private func handleUp() {
        guard focusContext == .surface, !model.isScrubbing else { return }
        if presentingSkipButton, model.activeSkipSegment != nil {
            enterSkipButton(stealFocus: true)
            return
        }
        if presentingUpNext, model.upNextActive {
            enterUpNext(stealFocus: true)
            return
        }
        enterControlBar(entry: .trackControls)
    }

    private func skip(by seconds: TimeInterval) {
        guard canSeekFromPosition else { return }
        if model.isScrubbing {
            resetSwipePreviewCadence()
            model.scrubSeconds = min(max(0, model.scrubSeconds + seconds), model.timelineDuration)
            updatePreviewThumbnail()
        } else {
            // Stack skips on the last requested target. Engine time may still precede
            // the entire burst.
            let base = model.timelineSeekOrigin
            let target = min(max(0, base + seconds), model.timelineDuration)
            let timelineOnly = model.skipGesture.jumpWithoutShowingControls && !model.controlsVisible
            guard target != base || !timelineOnly else { return }
            model.seekOnTimeline(to: target, localSeek: actions.seek)
            if !timelineOnly { flashControls() }
            flashSkipHint(forward: seconds > 0)
        }
    }

    // MARK: Skip hint

    private func flashSkipHint(forward: Bool) {
        model.skipGesture.hintForward = forward
        model.skipGesture.indicatorOnLeft = !forward
        model.skipGesture.hintToken &+= 1
        model.skipGesture.hintVisible = true
        skipHintTask?.cancel()
        skipHintTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard let self, !Task.isCancelled else { return }
            self.model.skipGesture.hintVisible = false
        }
    }

    // MARK: Controls visibility

    private func flashControls(after trigger: PlaybackControlsDelay.Trigger = .interaction) {
        model.controlsVisible = true
        scheduleAutoHide(after: trigger)
    }

    private func hideControls(automatically: Bool = false) {
        cancelAutoHide()
        guard model.controlsVisible else { return }
        if automatically {
            autoHideBackGuard.arm(at: ContinuousClock.now)
        }
        model.controlsVisible = false
    }

    private func scheduleAutoHide(after trigger: PlaybackControlsDelay.Trigger = .interaction) {
        cancelAutoHide()
        guard autoHideMode.allowsHiding(paused: model.intendsPause) else { return }
        let delay = PlaybackControlsDelay.seconds(after: trigger)
        let inputAt = Date()
        let waitForLoad = delay > 0 && !model.intendsPause && (trigger == .initialPresentation || engine.status == .loading)
        autoHideTask = Task { [weak self] in
            // AVPlayer can report playing during preroll. Wait for sustained forward
            // motion, ignoring resume jumps, but bound the wait on stalls.
            @MainActor func awaitPlaybackPresenting() async -> Bool {
                let deadline = Date().addingTimeInterval(45)
                let requiredTicks = 4            // ~0.8s of confirmed forward motion
                let tick: UInt64 = 200_000_000
                var lastTime: TimeInterval = -1
                var advancingTicks = 0
                while !Task.isCancelled {
                    if self?.model.intendsPause == true { return true }
                    guard let sample = self.map({ ($0.engine.preventsDisplaySleep, $0.engine.currentTime) })
                    else { return false } // container torn down
                    let (playing, now) = sample
                    if playing, lastTime >= 0, now > lastTime, now - lastTime < 2.0 {
                        advancingTicks += 1
                        if advancingTicks >= requiredTicks { return true }
                    } else if !playing {
                        advancingTicks = 0        // paused / stalled / buffering — reset
                    }
                    lastTime = now
                    if Date() >= deadline { return true } // safety cap
                    try? await Task.sleep(nanoseconds: tick)
                }
                return false
            }

            var loadDoneAt: Date?
            if waitForLoad {
                guard await awaitPlaybackPresenting() else { return }
                loadDoneAt = Date()
            }
            while !Task.isCancelled {
                let hideAt = ControlsAutoHidePolicy.hideDate(
                    loadDoneAt: loadDoneAt,
                    inputAt: inputAt,
                    delay: delay,
                    infoCardOpen: self?.model.controlBar.infoCardOpen ?? false,
                    episodeBrowserOpen: self?.model.controlBar.episodeBrowserOpen ?? false
                )
                let wait = hideAt.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                if Task.isCancelled { return }
                if delay > 0, self?.model.intendsPause == false, self?.engine.preventsDisplaySleep == false, self?.engine.status == .loading {
                    guard await awaitPlaybackPresenting() else { return }
                    loadDoneAt = Date()
                    continue
                }
                guard let self, !Task.isCancelled else { return }
                guard !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return }
                switch ControlsAutoHidePolicy.outcome(
                    focus: self.focusContext.policyFocus,
                    isScrubbing: self.model.isScrubbing,
                    isPaused: self.model.isPaused || self.model.intendsPause,
                    isPanelOpen: self.model.isPanelOpen || self.model.cinemaSession?.isInteracting == true,
                    mode: self.autoHideMode
                ) {
                case .stayVisible:
                    return
                case .hide:
                    self.hideControls(automatically: true)
                case .returnFocusThenHide:
                    self.returnFocusToSurface()
                    self.hideControls(automatically: true)
                case .keepForAffordance:
                    break
                }
                return
            }
        }
    }

    private func cancelAutoHide() {
        autoHideBackGuard.reset()
        autoHideTask?.cancel()
        autoHideTask = nil
    }

    // MARK: Control bar focus

    private func enterControlBar(entry: ControlBarEntryModel.Entry) {
        guard focusContext == .surface else { return }
        ScrubDiagnostics.note("remote-control-entry requested=\(entry)")
        guard hasControlBarContent(for: entry) else {
            flashControls()
            return
        }
        cancelAutoHide()
        // Remove passive offers while a menu is open. An unfocusable card can send Back to
        // the player instead of dismissing the card.
        if presentingUpNext { exitUpNext() }
        if presentingSkipButton { exitSkipButton() }
        focusContext = .controlBar
        model.controlsVisible = true
        model.controlBar.entry = entry
        model.controlBarVisible = true
        setSurfaceRecognizers(enabled: false)
        controlBarHost?.view.isUserInteractionEnabled = true
        playerInputView.allowsFocus = false
        // UIKit chooses from the last SwiftUI render, so arm the directional target before
        // requesting focus.
        model.controlBar.focusArmed = false
        model.controlBar.settled = false
        requestControlBarFocusUpdate()
        lastControlBarActivity = model.controlBarActivity
        scheduleAutoHide()
    }

    /// Bound retries so the remote remains usable even if the controls never arm their target.
    private func requestControlBarFocusUpdate(attempt: Int = 0) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusContext == .controlBar else { return }
            if !self.model.controlBar.focusArmed, attempt < 5 {
                self.requestControlBarFocusUpdate(attempt: attempt + 1)
                return
            }
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            DispatchQueue.main.async { [weak self] in
                self?.model.controlBar.settled = true
            }
        }
    }

    private func exitToSurface() {
        guard focusContext == .controlBar else { return }
        returnFocusToSurface()
        scheduleAutoHide()
    }

    /// The idle timer must return focus without scheduling another countdown.
    private func returnFocusToSurface() {
        guard focusContext == .controlBar else { return }
        ScrubDiagnostics.note("remote-control-exit")
        focusContext = .surface
        model.controlBarVisible = false
        #if os(tvOS)
        model.controlBar.cinemaFocus = nil
        #endif
        model.controlBar.focusArmed = false
        model.controlBar.settled = false
        controlBarHost?.view.isUserInteractionEnabled = false
        playerInputView.allowsFocus = true
        setSurfaceRecognizers(enabled: true)
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    private func setSurfaceRecognizers(enabled: Bool) {
        if !enabled { interruptRemoteScan() }
        for recognizer in surfaceRecognizers { recognizer.isEnabled = enabled }
    }

    /// Trailers and intros can offer Skip even without track controls.
    private func hasControlBarContent(for entry: ControlBarEntryModel.Entry) -> Bool {
        switch entry {
        case .info: return true
        case .trackControls: return model.cinemaSession != nil || !model.trackControlCategories.isEmpty
        }
    }

    deinit {
        autoHideTask?.cancel()
        refreshTask?.cancel()
        skipHintTask?.cancel()
        scanTask?.cancel()
        swipePreviewTask?.cancel()
    }
}
#endif
