#if canImport(UIKit)
import UIKit
import SwiftUI
import QuartzCore
import CoreModels
import CoreNetworking
import CoreUI

/// Callbacks the input controller invokes on the owning view model. Kept as a
/// plain value of closures so the UIKit layer never imports the view model.
@MainActor
struct PlayerActions {
    /// Request a *committed* seek to `target`. The view model coalesces rapid
    /// calls into a single in-flight seek that always targets the latest
    /// requested time, so rapid left/right skips can NEVER race or snap back.
    var seek: (TimeInterval) -> Void = { _ in }
    var togglePlayPause: () -> Void = {}
    var selectAudio: (Int) -> Void = { _ in }
    var selectSubtitle: (Int) -> Void = { _ in }
    /// Pick the second (dual) subtitle track by option id, or `offID` for off.
    var selectSecondarySubtitle: (Int) -> Void = { _ in }
    var setPlaybackSpeed: (Double) -> Void = { _ in }
    var setDolbyVisionFELConversion: (Bool) -> Void = { _ in }
    var setVideoUpscaling: (VideoUpscaling) -> Void = { _ in }
    var setAudioDelay: (TimeInterval) -> Void = { _ in }
    var setVolumeBoost: (PlayerVolumeBoost, Bool) -> Void = { _, _ in }
    var setAudioDelayLive: (TimeInterval) -> Bool = { _ in false }
    var setSubtitleDelay: (TimeInterval) -> Void = { _ in }
    var setDialogEnhance: (Bool) -> Void = { _ in }
    /// Apply an edited subtitle appearance (in-player Style screen), for live
    /// preview + persistence.
    var setSubtitleStyle: (SubtitleStyle) -> Void = { _ in }
    /// Search the server's subtitle source for the given language (nil = preferred).
    var searchRemoteSubtitles: (String?) -> Void = { _ in }
    /// Re-run the last subtitle search (e.g. after a per-search preference change).
    var refreshRemoteSubtitleSearch: () -> Void = {}
    /// Download the chosen remote subtitle and hot-load it into the player.
    var downloadRemoteSubtitle: (RemoteSubtitle) -> Void = { _ in }
    /// Advance to the next episode (Info card → Next Episode).
    var playNextEpisode: () -> Void = {}
    /// Return to the previous episode (Info card → Previous).
    var playPreviousEpisode: () -> Void = {}
    /// Restart the current item from the beginning (Info card → Restart).
    var restart: () -> Void = {}
    /// Seek past the active intro/credits segment (Skip button Select).
    var skipSegment: () -> Void = {}
    /// Auto-seek past the active segment (no button) when Auto-skip is enabled.
    var autoSkipSegment: () -> Void = {}
    /// Dismiss the skip button without seeking (Menu / swipe away).
    var dismissSkip: () -> Void = {}
    /// Advance to the next episode when the viewer selects Up Next. Routed
    /// through an in-place VM swap so the full-screen cover never flashes.
    var playUpNext: () -> Void = {}
    /// Dismiss the Up Next card without advancing (Menu / swipe away).
    var dismissUpNext: () -> Void = {}
    var dismiss: () -> Void = {}
}

/// The shared, **engine-agnostic** custom player UI: it hosts whatever bare video
/// surface the active `VideoEngine` vends (`makeVideoOutputView()`), layers a
/// SwiftUI controls overlay on top, and handles all Siri Remote input in UIKit
/// (the only reliable way to get analog touch-surface scrubbing on tvOS). It
/// drives playback purely through the `VideoEngine` protocol and the
/// `PlayerActions` closures, so any engine (AVPlayer or Plozzigen)
/// reuses it without change.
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

/// Minimal, controls-free host for an engine's bare video surface. Used during
/// loading so engines that require an attached/windowed render target
/// can initialize before playback reaches `.ready`.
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

/// Place behind a subtitle overlay to map authored cues into that overlay's
/// actual coordinate space, including when only the video ignores safe areas.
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

/// A lightweight box so the SwiftUI `ThemePalette` (a CoreUI type) can cross the
/// representable boundary without FeaturePlayback's UIKit layer depending on it
/// structurally; the overlay uses it directly.
struct ThemePaletteBox {
    let makeControls: (PlayerControlsModel, PlayerOptionsActions, @escaping () -> Void) -> AnyView
    /// Builds the focusable Skip Intro/Credits button. `onSkip` seeks past the
    /// active segment; `onDismiss` hides it without seeking; `onPlayPause` toggles
    /// playback while the button holds focus (so Play/Pause still works there, and
    /// the countdown ring freezes in place because it tracks playback position).
    /// Down dismisses into Info; Menu and Up dismiss to the scrub surface.
    let makeSkipButton: (PlayerControlsModel, @escaping () -> Void, @escaping (PlaybackOverlayDestination) -> Void, @escaping () -> Void) -> AnyView
    /// Builds the focusable Up Next card shown during the closing credits when a
    /// next episode is queued. `onPlayNext` advances to it (in-place VM swap);
    /// `onDismiss` hides the card without advancing; `onPlayPause` toggles playback
    /// while the card holds focus. The controller handles focus transfers.
    let makeUpNextCard: (PlayerControlsModel, @escaping () -> Void, @escaping (PlaybackOverlayDestination) -> Void, @escaping () -> Void) -> AnyView
}

/// The playback focus surface. Controls must be siblings, not descendants:
/// TVUIKit artwork projects whenever an ancestor receives focus, even when its
/// cell is disabled. Returning to playback must not focus every parked card.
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

/// Owns the focusable input surface, hosts the engine's bare video output view,
/// the SwiftUI controls overlay, and every Siri Remote gesture. Scrubbing is
/// preview-only: movement updates the timeline independently of a committed
/// engine seek, including when an earlier seek is still settling. All
/// playback is driven through the `VideoEngine` protocol + `PlayerActions`, never
/// a concrete player, so this UI is reused verbatim by every engine.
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
    /// Interprets Siri-Remote pan samples into scrub decisions (axis lock,
    /// pause-to-seek gate, velocity smoothing, flick-vs-land commit). Owns the
    /// per-gesture state that used to live inline in `handlePan`; the point→
    /// seconds math stays in ``ScrubGeometry`` and the side effects stay here.
    private var scrubGesture = ScrubGestureInterpreter()
    private var lastPanSampleTimestamp: TimeInterval?
    private var resumeAfterScrub = false

    /// Pending debounced commit for a *flick*-ended scrub. A fast flick lift
    /// keeps the scrub session alive instead of seeking immediately, so a quick
    /// follow-up swipe can cancel this and continue the same session — turning a
    /// multi-swipe traversal into one fluid scrub that seeks (and resumes) only
    /// once, instead of fighting a seek + rebuffer + play/pause on every swipe.
    private var scrubCommitTask: Task<Void, Never>?

    /// Env-gated (`SCRUB_DIAG=1`) per-scrub smoothness probe — measures display
    /// hitches, pan-sample cadence, per-sample handler cost, and thumbnail cache
    /// hit/miss, emitting one `PLZSCRUB` line per scrub for off-device capture.
    private let scrubDiag = ScrubDiagnostics()
#if os(tvOS)
    private let remoteTouchInput = RemoteTouchInput()
#endif
    private var surfacePan: PlayerSurfacePanGestureRecognizer?
    private var selectRecognizer: UIGestureRecognizer?

    #if !os(iOS)
    /// Suppresses the tvOS screensaver / Apple TV sleep while video is actively
    /// playing, and releases it the instant playback pauses, ends, or this host
    /// goes away. Driven every refresh tick off `engine.preventsDisplaySleep`, so
    /// it behaves identically for every engine/decoder (AVPlayer *and* Plozzigen).
    /// iOS owns its lease at the presentation level, including startup/buffering.
    private let idleSleepGuard = DisplayWakeLease()
    #endif

    /// Whether the Siri Remote currently drives the scrub surface or the bottom
    /// control bar. In `.controlBar` the surface gesture recognizers are disabled
    /// so the SwiftUI focus engine owns navigation.
    private enum FocusContext {
        case surface, controlBar, skipButton, upNext

        /// Bridge to the pure auto-hide policy's focus mirror.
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

    /// Last `model.controlBarActivity` value the refresh loop acted on. While
    /// focus is in the control bar, a change means the viewer moved between
    /// buttons or toggled a menu, so the idle auto-hide countdown restarts.
    private var lastControlBarActivity: Int = 0

    /// The always-attached, focusable bottom control bar. It only takes focus
    /// while `focusContext == .controlBar`.
    private var controlBarHost: UIHostingController<AnyView>?

    /// The always-attached Skip Intro/Credits button overlay. Interactive (and
    /// focused) only while `focusContext == .skipButton`; collapses to nothing
    /// when no segment is active. Tracked so presentation only flips on change.
    private var skipButtonHost: UIHostingController<AnyView>?
    private var presentingSkipButton = false
    /// The always-attached Up Next card overlay (closing-credits next-episode
    /// affordance). Interactive/focused only while `focusContext == .upNext`;
    /// collapses to nothing when no next episode is available.
    private var upNextHost: UIHostingController<AnyView>?
    private var presentingUpNext = false
    /// In `.autoDelay`, the playback position (seconds) at which the presented
    /// Skip button auto-skips. Tied to playback position (not wall-clock) so the
    /// countdown pauses with the video. `nil` outside an active delay.
    private var autoSkipAtSeconds: TimeInterval?
    private var presentedSkipSegmentID: String?

    /// Surface gesture recognizers we toggle off while the control bar owns focus.
    private var surfaceRecognizers: [UIGestureRecognizer] = []

    /// Hosts the owned subtitle overlay above the video surface and below the
    /// transport controls. Present for the player's lifetime; renders nothing
    /// until the view model loads a cue stream into `subtitleModel`.
    private var subtitleOverlayHost: UIHostingController<LiveSubtitleOverlay>?
    private var subtitleModel: LiveSubtitleModel?
    private let scheduledArtwork = ScheduledASSArtworkView()
    private var hasArtworkSink = false
    /// Drives the subtitle timeline off the engine clock every frame. The model
    /// only republishes on cue-boundary crossings, so this stays cheap.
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
        // Leaving playback: let the screensaver / Apple TV sleep resume.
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

    /// Warms the trickplay source (e.g. downloads the Plex BIF blob) a beat after
    /// it's configured, so the first scrub already has previews instead of feeling
    /// like it's fighting an empty timeline while the data loads. Delayed slightly
    /// so initial video buffering gets first claim on bandwidth.
    private func prefetchThumbnailsSoon() {
        let coordinator = scrubPreviewCoordinator
        guard coordinator != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, self.scrubPreviewCoordinator === coordinator else { return }
            coordinator?.prefetch()
        }
    }

    /// Hosts the engine's bare video surface as the backmost, non-interactive
    /// layer. The engine keeps it fed across reloads, so we add it once.
    func attachVideoSurface() {
        model.videoZoom.supportsActivePicture = engine.supportsActivePictureAnalysis
        videoPresentation.frame = view.bounds
        videoPresentation.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #if os(iOS)
        // A returning host can be reused after another window took the renderer.
        videoPresentation.attach(engine, deferringOffscreenAttachment: true)
        #else
        videoPresentation.attach(engine)
        #endif
        videoPresentation.update(zoom: model.videoZoom.settings, fitsInsideSafeArea: fitsInsideSafeArea)
        view.insertSubview(videoPresentation, at: 0)
    }

    /// Mounts the owned subtitle overlay directly above the video surface (and
    /// below the transport controls, which are attached afterwards). The overlay
    /// is non-interactive so Siri Remote pans still reach the scrub surface. A
    /// display-link then drives the cue timeline off the engine clock.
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
        // Index 1: above the video surface (index 0), below the controls/skip
        // hosts that `attachControls` adds on top afterwards.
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

    /// Starts the per-frame subtitle clock. Cheap when no cues are loaded (the
    /// model no-ops) and when a line is held (no boundary crossing → no publish).
    private func startSubtitleClock() {
        subtitleClock?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tickSubtitleClock))
        link.add(to: .main, forMode: .common)
        subtitleClock = link
    }

    fileprivate func stopSubtitleClock() {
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
            if owns != subtitleModel.primaryInVideoFrame { subtitleModel.primaryInVideoFrame = owns }
        }
        let time = engine.subtitlePresentationTime
        if let subtitleModel, subtitleModel.hasContent {
            engine.renderSubtitles(at: time, offset: subtitleModel.offset, style: subtitleModel.style)
        }
        scheduledArtwork.pruneElapsedFrames()
        subtitleModel?.tick(time)
    }

    /// Hosts the combined transport + focusable control bar. It stays attached
    /// for the player's lifetime; the scrubber/title render whenever the controls
    /// are visible, while focus only drops into the button row (and the host
    /// becomes interactive) when `focusContext == .controlBar`. Otherwise its
    /// interaction is off so indirect-touch scrub pans flow to the surface and it
    /// can't steal focus.
    func attachControls(
        themePalette: ThemePaletteBox,
        hardwareTier: HardwarePerformanceTier = .standard,
        reduceTransparency: Bool = false
    ) {
        // A disc menu can replace this host while retaining the controls model.
        // Focus and panel state belong to this new host, not the retired one.
        model.controlBarVisible = false
        model.isPanelOpen = false
        model.controlBar.focusArmed = false
        model.controlBar.settled = false
        model.controlBar.infoCardOpen = false
        model.controlBar.episodeBrowserOpen = false
        // The remote's Play/Pause reaches the view model as a Now Playing command
        // while video plays; this is where it becomes the same input as a press.
        model.remotePlayPause.onSystemCommand = { [weak self] in
            guard let self else { return }
            if self.remoteScanActive {
                // Now Playing has already applied this command's playback intent.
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
            setDolbyVisionFELConversion: { [weak self] in self?.actions.setDolbyVisionFELConversion($0) },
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
        // None of the three independent hosts inherit the shell's presentation preferences.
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
        // Off until the viewer drops focus into the bar (swipe-down / Down).
        host.view.isUserInteractionEnabled = false
        // Do NOT let UIKit restore this region's last-focused item when it becomes
        // focusable again. That restoration is what made an Up entry land on the
        // Info tab: the tab was the last thing focused during a previous *Down*
        // entry, and the remembered item beats both SwiftUI's preferred focus and
        // our own @FocusState write. With restoration off the engine asks for the
        // preferred environment instead, so each entry is decided by the direction
        // the viewer actually pressed (see `enterControlBar(entry:)`).
        host.restoresFocusAfterTransition = false
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        controlBarHost = host

        // Skip Intro/Credits overlay on top of the control bar. Off until a
        // segment becomes active and the viewer is on the scrub surface.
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

        // The card and segment button can coexist. Only the focused host accepts input.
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

    /// Polls the engine on a light cadence and mirrors its live state into the
    /// observable `controls` model the overlay reads. Engine-agnostic: it only
    /// touches the `VideoEngine` protocol, so it works for any engine.
    private func startRefreshLoop() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refreshFromEngine()
                // Poll fast while a committed seek is settling so the bar
                // releases its optimistic pin and resumes mirroring engine time
                // the instant the seek lands — that's what makes a seek feel like
                // it "sticks" immediately. Relax to a cheaper cadence during
                // steady playback, where a tighter loop buys nothing.
                let settling = (self?.model.pendingSeekTarget != nil)
                let interval: UInt64 = settling ? 60_000_000 : 250_000_000
                try? await Task.sleep(nanoseconds: interval)
            }
        }
    }

    private func refreshFromEngine() {
        #if !os(iOS)
        // An advancing preview is active transport even though its video is paused.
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

        // While focus lives in the control bar, treat any focus/menu activity as a
        // reason to restart the idle countdown so the transport never hides mid-
        // navigation. Ended (or never-scheduled) auto-hide is fine to re-arm here —
        // scheduleAutoHide() cancels any in-flight task first.
        if focusContext == .controlBar, model.controlBarActivity != lastControlBarActivity {
            lastControlBarActivity = model.controlBarActivity
            scheduleAutoHide()
        }
    }

    // MARK: Skip intro/credits presentation

    /// Presents, auto-skips, or hides the Skip affordance as the live position
    /// enters / leaves a skippable segment, per the active `skipMode`:
    ///  * `.on` — present the focusable button (manual skip).
    ///  * `.autoDelay` — present the button, then skip once playback advances
    ///    `autoSkipDelay` seconds (the button's ring counts the wait down; the
    ///    viewer can skip now or swipe-up to cancel).
    ///  * `.autoInstant` — skip immediately with only a brief notice, no button.
    ///  * `.off` (for the active segment's kind) — no button; tears one down.
    /// Only auto-presents from the scrub surface so it never yanks focus out of
    /// the control bar or a scrub; returns focus to the surface once the segment
    /// passes or is dismissed.
    func evaluateSkipPresentation() {
        // Clear a stale seek-landing once the live position leaves its segment, so
        // a later NATURAL re-entry into the same segment isn't still treated as a
        // seek (which would otherwise keep suppressing it / forcing manual-only).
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

        // A seek that landed in the segment's opening grace window offers a manual
        // button only — never auto-skip, never a countdown, never a focus-steal —
        // so a deliberate seek is never hijacked. (A *deep* seek already cleared
        // `activeSkipSegment` above.) Skip OFF suppresses it, and scrubbing / an
        // off-surface focus always defers. The branching lives in the pure
        // `SkipPresentationDecision` so those rules are unit-tested directly.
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
            // Passive present (a grace-window seek landed here): the button is
            // visible but the scrub surface keeps focus and stays fully
            // interactive, so the seek is never hijacked. An Up press grabs the
            // button (see `handleUp`) for viewers who do want to skip.
            return
        }
        focusContext = .skipButton
        if presentingUpNext { model.upNextCard.presentation = .passive }
        upNextHost?.view.isUserInteractionEnabled = false
        // Clear the transport so the skip button floats on its own — it must stay
        // visible even when the scrub bar / controls are hidden, not ride on top
        // of them. (Auto-hide otherwise can't fire here: it only hides while the
        // surface owns focus, and the skip button has taken focus.)
        hideControls()
        setSurfaceRecognizers(enabled: false)
        skipButtonHost?.view.isUserInteractionEnabled = true
        playerInputView.allowsFocus = false
        setNeedsFocusUpdate()
        updateFocusIfNeeded()
    }

    /// Returns focus to the scrub surface after the skip button is used,
    /// dismissed, or its segment window passes.
    private func exitSkipButton() {
        presentedSkipSegmentID = nil
        presentingSkipButton = false
        model.skipSegments.presentation = .hidden
        autoSkipAtSeconds = nil
        model.autoSkipAtSeconds = nil
        skipButtonHost?.view.isUserInteractionEnabled = false
        // The control bar may have taken over in the meantime; only restore the
        // surface if the skip button was the focus owner.
        if focusContext == .skipButton {
            focusContext = .surface
            playerInputView.allowsFocus = true
            setSurfaceRecognizers(enabled: true)
            setNeedsFocusUpdate()
            updateFocusIfNeeded()
        }
    }

    /// Skip button Select: seek past the active segment, then return to surface.
    private func performSkip() {
        actions.skipSegment()
        exitSkipButton()
        flashControls()
    }

    /// Play/Pause pressed while the Skip button or Up Next card holds focus.
    /// Toggle playback in place — do NOT leave the focus context or reveal the
    /// transport bar — so the affordance stays put. The countdown ring freezes on
    /// its own because it's driven by playback position, which stops while paused.
    private func togglePlayPauseFromOverlay() {
        togglePlayPauseFromPress()
    }

    /// `.autoDelay` deadline reached: seek past the segment (no notice — the
    /// button was already visible) and return to the surface.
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
            // Passive present (a grace-window seek landed in credits): the card is
            // visible but the scrub surface keeps focus, so the seek is never
            // hijacked. An Up press grabs the card (see `handleUp`).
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

    /// SwiftUI disables the player behind modal choices, but UIKit owns its remote
    /// input. A card that still holds focus (the episode ended while Up Next was up)
    /// would pin it there, so the modal's choices could never take it; release it to
    /// the surface first, as Select on the card already does.
    func setSuspendedByModal(_ suspended: Bool) {
        guard view.isUserInteractionEnabled == suspended else { return }
        if suspended {
            if presentingUpNext { exitUpNext() }
            if presentingSkipButton { exitSkipButton() }
        }
        view.isUserInteractionEnabled = !suspended
    }

    /// Returns focus to the scrub surface after the Up Next card is used,
    /// dismissed, or its credits window passes.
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

    /// Up Next card Menu / swipe-up: hide without advancing, return to surface.
    private func dismissUpNextCard() {
        actions.dismissUpNext()
        exitUpNext()
    }

    // MARK: Focus

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
#if os(tvOS)
        // While the bottom control bar is active, hand focus to it so the Siri
        // Remote drives its native buttons; the skip button likewise grabs focus
        // while it's presented; otherwise the input surface owns focus so
        // pans/presses reach our gesture recognizers.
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
        // These recognize physical/synthesized presses, not an additional tap of
        // the touch surface. Touch movement belongs exclusively to the pan.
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
        // A click must still complete if its contact had already started a pan.
        (gestureRecognizer === surfacePan
            && (otherGestureRecognizer === selectRecognizer || otherGestureRecognizer is UILongPressGestureRecognizer))
            || (otherGestureRecognizer === surfacePan
                && (gestureRecognizer === selectRecognizer || gestureRecognizer is UILongPressGestureRecognizer))
    }

    // MARK: Scrubbing

    private var scrubTuning: ScrubGeometry.Tuning {
        // Base seconds-per-point scales with runtime so the *fraction* of the
        // content a swipe covers stays consistent across lengths — a fast flick
        // crosses the same percentage of a 5-min clip as a 2h film. The reference
        // is a 2h film (scale 1.0 → ~0.18 s/pt). The floor is kept very low (0.05,
        // ≈ a 6-min runtime) purely to stop sub-minute clips from scrubbing
        // imperceptibly; above that it's pure fraction-consistency. Lowering the
        // base on short content also makes fine drags there *finer*, never
        // coarser, so the precise slow-finger feel is preserved everywhere. A fast
        // flick accelerates up to maxAccelMultiplier via a smoothstep curve (see
        // ScrubGeometry); the ceiling is modest so flicks stay controllable.
        let durationScale = min(max(model.timelineDuration / 7200, 0.05), 1.6)
        return ScrubGeometry.Tuning(
            baseSecondsPerPoint: 0.18 * durationScale,
            accelOnsetSpeed: 500,
            accelSaturationSpeed: 3500,
            maxAccelMultiplier: 5)
    }

    /// Whether scrub or skip input may act. A loading engine (bring-up, or the
    /// rebuild after tvOS suspended the app) has no playhead to seek from, and the
    /// model's kept duration must not let new input seek it mid-rebuild (issue
    /// #61). A scrub already under way may still move, commit or cancel.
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
            // A coalesced flick can arrive as began/ended with no changed event.
            if gesture.state == .ended { advanceScrub(using: gesture) }
            ScrubDiagnostics.note("remote-pan end state=\(gesture.state.rawValue) axis=\(scrubGesture.axis)")
            // Auto-commit a horizontal scrub on lift, like Apple's own
            // AVPlayerViewController — but distinguish a deliberate landing
            // (commit + resume now) from a fast flick (keep the session alive and
            // bridge to the next swipe so we don't seek + rebuffer between swipes).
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

    /// Records a swipe that left the scrub surface in the persistent playback
    /// trace, so a right swipe that opened the controls instead of scrubbing can
    /// be diagnosed from the device afterwards, without a console capture.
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
        // Pause the underlying stream while previewing; we resume on commit.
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
        // Any pending flick bridge is now resolved by this commit.
        cancelScrubCommit()
        let target = model.scrubSeconds
        // A cross-clip seek captures intent for the incoming player. Do not
        // transfer the temporary pause used to preview a playing clip.
        if resumeAfterScrub, model.isPaused, model.currentClipTime(at: target) == nil {
            actions.togglePlayPause()
            resumeAfterScrub = false
        }
        // Commit the optimistic target BEFORE leaving scrub mode. While
        // scrubbing, `displaySeconds` reads `scrubSeconds` (== target); once
        // `isScrubbing` clears it reads `currentSeconds`. Seeking first makes
        // `requestSeek` set `currentSeconds = target` up front, so the handoff is
        // scrubSeconds(target) → currentSeconds(target) with no one-frame dip
        // back to the stale pre-scrub position.
        model.seekOnTimeline(to: target, localSeek: actions.seek)
        // Resolve playback intent BEFORE clearing `isScrubbing`. Clearing
        // `isScrubbing` un-hides the status glyph; if the resume ran *after* that
        // there'd be a frame where the overlay is visible while the begin-scrub
        // preview-pause is still in effect (isPaused && intendsPause), mounting the
        // pause glyph for one beat — it would animate in (scale+opacity) then
        // vanish as the resume + seek spinner took over (the flicker). Resuming
        // first means the pause branch never mounts: a seek-without-pausing shows
        // only the loading spinner.
        if resumeAfterScrub, model.isPaused { actions.togglePlayPause() }
        model.isScrubbing = false
        scrubPreviewCoordinator?.clear()
        model.skipGesture.indicatorOnLeft = false
        if ScrubDiagnostics.forceScrubRefresh { engine.setScrubRefreshBoost(false) }
        scrubDiag.end("commit")
        scheduleAutoHide()
    }

    /// Defers a flick-ended scrub's commit. If a
    /// follow-up swipe arrives first it cancels this (continuing the session);
    /// otherwise the timer fires and the scrub commits — seeking + resuming once
    /// the traversal has actually settled.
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
        // Resolve playback intent before un-hiding the overlay (same ordering
        // rationale as commitScrub) so the pause glyph never flickers in.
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
        // Keep a trailing update anchored to the last request, not the latest
        // input. Slowing down can bring that deadline forward immediately.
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
                // Do not turn a suspended main thread into a huge timeline jump.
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

    /// Play/Pause while focus is in the control bar. The transport is already up;
    /// restarting its countdown here is what lets a resume time out again.
    private func togglePlayPauseFromControlBar() {
        togglePlayPauseFromPress()
        revealAfterPlayPause()
    }

    /// Every Play/Pause press toggles through here, unless the same press already
    /// reached the view model as a Now Playing command (`RemotePlayPauseInput`).
    private func togglePlayPauseFromPress() {
        guard model.remotePlayPause.admit(.press) else { return }
        actions.togglePlayPause()
    }

    /// A Play/Pause the view model has already applied, from whichever path
    /// delivered it: reveal the transport and count the idle timeout from now.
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

    /// A Down press from the scrub surface reveals the controls and brings the Info
    /// card into view with its tab focused — the same destination as swipe-down.
    @objc private func handleDown() {
        guard focusContext == .surface, !model.isScrubbing else { return }
        enterControlBar(entry: .info)
    }

    /// An Up press from the scrub surface reveals the transport and lands focus in
    /// the track-control row above the scrubber (Subtitles · Audio · More); nothing
    /// sits above that row, so a further Up is a no-op and Menu is the way back to
    /// the video. If a Skip button is
    /// currently showing passively (a grace-window seek landed in a segment), Up
    /// grabs it instead so the viewer can act on the affordance they chose not to
    /// have steal focus.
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
        // Falls back to a plain transport flash when this source has no track
        // controls to focus (see `hasControlBarContent(for:)`).
        enterControlBar(entry: .trackControls)
    }

    private func skip(by seconds: TimeInterval) {
        guard canSeekFromPosition else { return }
        if model.isScrubbing {
            resetSwipePreviewCadence()
            model.scrubSeconds = min(max(0, model.scrubSeconds + seconds), model.timelineDuration)
            updatePreviewThumbnail()
        } else {
            // The crucial bit: stack on the LAST requested target, not on the
            // engine's possibly-stale `currentTime`. Without this, two fast
            // right presses both compute the same pre-seek position and
            // produce a single skip — exactly the "I pressed twice but
            // nothing extra happened" bug. The view model coalesces all of
            // them into one final seek.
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

    /// Pops the transient skip indicator and schedules its quick fade. Re-arming
    /// the timer + bumping the token on each press makes rapid skips re-pop
    /// rather than sit static, matching Apple's player feel.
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
            // Anchor the idle countdown to the playhead ACTUALLY ADVANCING, not to
            // the reveal request, the engine's .ready status, or a single
            // `preventsDisplaySleep` sample. The container only mounts at .ready,
            // and on the native engine `preventsDisplaySleep` is just
            // `timeControlStatus == .playing`, which can blip true during the
            // pre-roll / resume-seek a few seconds before the picture is genuinely
            // progressing — so a one-shot gate starts the count early and the
            // transport vanishes only ~6-7s after a ~10s intent, however long the
            // load took. Requiring several consecutive ticks of real forward motion
            // (a plausible playback delta, so a resume seek's jump doesn't count)
            // is the unambiguous cross-engine "video is really playing" signal. A
            // wall-clock cap keeps a stalled/paused-through load from pinning the
            // transport forever. All reads go through a weak self so a torn-down
            // container isn't retained by the loop.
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
                // A re-resolve / transcode reload dropped frames mid-window:
                // re-anchor to the re-presented playback rather than hiding over
                // a spinner. Checked weakly so a torn-down container isn't held.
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
                    // Mid-interaction (scrub in flight, paused, or a menu open);
                    // each re-arms auto-hide when it ends, so ending here is safe.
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

    /// Reveals the transport and drops Siri-Remote focus into the control layer.
    /// `entry` picks the destination: **Down** opens the Info card with its tab
    /// focused, **Up** lands in the track-control row above the scrubber. Surface scrub/skip
    /// recognizers are disabled so the SwiftUI focus engine owns navigation.
    /// Playback keeps running so track/speed/sync tweaks apply live (Infuse-style).
    private func enterControlBar(entry: ControlBarEntryModel.Entry) {
        guard focusContext == .surface else { return }
        ScrubDiagnostics.note("remote-control-entry requested=\(entry)")
        guard hasControlBarContent(for: entry) else {
            // Nothing to configure for this engine/source — just flash the
            // transport instead of dropping focus into an empty row.
            flashControls()
            return
        }
        cancelAutoHide()
        // A passively-presented Up Next card / Skip button shares the lower-right
        // slot while nothing is focused there. Entering the control bar opens a
        // menu, and the two must never co-exist (an unfocusable card over an open
        // menu is exactly what let Back exit the whole player). Tear the passive
        // present down here; it re-presents from `evaluateSkipPresentation` once
        // the bar closes back to the surface — "show it after the menus close".
        if presentingUpNext { exitUpNext() }
        if presentingSkipButton { exitSkipButton() }
        focusContext = .controlBar
        model.controlsVisible = true
        model.controlBar.entry = entry
        model.controlBarVisible = true
        setSurfaceRecognizers(enabled: false)
        controlBarHost?.view.isUserInteractionEnabled = true
        playerInputView.allowsFocus = false
        // Hand UIKit its focus update only once the controls have applied the focus
        // this entry direction asks for. The engine picks from whatever SwiftUI last
        // RENDERED, and none of the controls' entry logic — the target itself, or
        // gating the Info tab out of the focus order — exists in the render that's on
        // screen at this point. Asking synchronously let the engine choose its own
        // control (Up landing on Info, or on Speed then jumping to Subtitles as our
        // write arrived); waiting for the arm flag means it finds the intended target
        // already in place.
        model.controlBar.focusArmed = false
        model.controlBar.settled = false
        requestControlBarFocusUpdate()
        // The control bar participates in auto-hide too: navigating its buttons
        // restarts the countdown (see refreshFromEngine) and an open menu pins it,
        // but once the viewer stops interacting the transport times out and focus
        // returns to the surface — it no longer stays up forever just because focus
        // is in the bar.
        lastControlBarActivity = model.controlBarActivity
        scheduleAutoHide()
    }

    /// Poll the main queue until the controls report they've applied the entry focus
    /// (see `ControlBarEntryModel.focusArmed`), then run the focus update.
    /// Capped so a controls layer that never arms — e.g. it was torn down mid-entry —
    /// still gets focus rather than leaving the viewer with a dead remote.
    private func requestControlBarFocusUpdate(attempt: Int = 0) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.focusContext == .controlBar else { return }
            if !self.model.controlBar.focusArmed, attempt < 5 {
                self.requestControlBarFocusUpdate(attempt: attempt + 1)
                return
            }
            self.setNeedsFocusUpdate()
            self.updateFocusIfNeeded()
            // The engine has now made its pick from a hierarchy holding exactly one
            // focusable control. Release the narrowing a turn later, so the rest of
            // the row (and the Info tab) come back for ordinary navigation.
            DispatchQueue.main.async { [weak self] in
                self?.model.controlBar.settled = true
            }
        }
    }

    /// Returns focus to the scrub surface (Up / Menu from the control-bar root),
    /// re-enabling scrub gestures and letting the transport auto-hide.
    private func exitToSurface() {
        guard focusContext == .controlBar else { return }
        returnFocusToSurface()
        scheduleAutoHide()
    }

    /// The focus-teardown half of `exitToSurface`, without re-arming auto-hide.
    /// Used directly when the idle timer itself is hiding the bar (it must not
    /// schedule a fresh countdown for a transport that's about to disappear).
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

    /// A trailer or intro always offers a skip action, even without track options.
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
