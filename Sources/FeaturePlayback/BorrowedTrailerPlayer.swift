#if os(tvOS)
import AVFoundation
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI
import UIKit

public final class BorrowedTrailerPlayer: UIViewController {
    let engine: BorrowedTrailerEngine
    private let input: PlayerInputViewController

    public init(
        player: any HeroTrailerPlayback, title: String, // l10n:content - provider-supplied media title
        showsControls: Bool,
        playbackSettings: PlaybackSettingsModel? = nil, circadian: NightShiftSettingsModel? = nil,
        palette: ThemePalette = .dark,
        onDismiss: @escaping () -> Void
    ) {
        let engine = BorrowedTrailerEngine(player: player)
        self.engine = engine
        let model = engine.controls
        model.circadian = circadian
        let settings = playbackSettings?.settings ?? .default
        if let playbackSettings {
            model.videoZoom.bindAutoCropFraming(to: playbackSettings, platform: .television)
        }
        model.title = title
        model.infoCard.headline = title
        model.duration = engine.duration
        model.currentSeconds = engine.currentTime
        model.controlsVisible = showsControls
        model.engineCapabilities = engine.capabilities
        model.videoZoom.restoreForPlayback(
            nil, defaultPreference: settings.videoZoom[.television],
            supportsActivePicture: engine.supportsActivePictureAnalysis
        )
        model.skipGesture.backwardInterval = settings.skipBackwardInterval
        model.skipGesture.forwardInterval = settings.skipForwardInterval
        model.skipGesture.seekWithoutPausing = settings.seekWithoutPausing
        model.skipGesture.showsControlsOnTap = settings.showsControlsOnTap
        model.skipGesture.jumpWithoutShowingControls = settings.jumpWithoutShowingControls
        let actions = PlayerActions(
            seek: { engine.seeks.requestSeek(to: $0) },
            togglePlayPause: { engine.togglePlayPause() },
            setPlaybackSpeed: { engine.setPlaybackSpeed($0) },
            restart: { engine.seeks.requestSeek(to: 0) },
            dismiss: onDismiss
        )
        input = PlayerInputViewController(engine: engine, model: model, actions: actions)
        super.init(nibName: nil, bundle: nil)
        input.autoHideMode = settings.controlsAutoHide
        input.initialControlsTrigger = .interaction
        input.attachVideoSurface()
        input.attachControls(themePalette: ThemePaletteBox(
            makeControls: { model, actions, exit in
                AnyView(PlayerControls(model: model, palette: palette, actions: actions, onExitToSurface: exit))
            },
            makeSkipButton: { _, _, _, _ in AnyView(EmptyView()) },
            makeUpNextCard: { _, _, _, _ in AnyView(EmptyView()) }
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        view.accessibilityIdentifier = "trailer-fullscreen-player"
        addChild(input)
        input.view.frame = view.bounds
        input.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(input.view)
        input.didMove(toParent: self)
    }

    public override var preferredFocusEnvironments: [UIFocusEnvironment] { [input] }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        engine.stop()
    }
}

@MainActor
final class BorrowedTrailerEngine: VideoEngine, SeekScrubCoordinatorHost {
    let player: any HeroTrailerPlayback
    let controls = PlayerControlsModel()
    lazy var seeks = SeekScrubCoordinator(host: self, controls: controls)
    private(set) var seekDidStop = false
    var seekEngine: any VideoEngine { self }
    private var isActive: Bool { !seekDidStop && player.isFullScreen }
    var seekIntendsPlayback: Bool { !controls.intendsPause && isActive }
    var status: VideoEngineStatus { isActive ? .ready : .idle }
    var isPaused: Bool { player.isPaused }
    var isDrivingPostSeekPlayback: Bool { isActive && player.isDrivingPostSeekPlayback }
    var preventsDisplaySleep: Bool { isActive && !isPaused }
    var hasPresentedVideoFrame: Bool { isActive && player.hasFrame }
    var nowPlayingPlayer: AVPlayer? { isActive ? player.nativePlayer : nil }
    var currentTime: TimeInterval { isActive ? finite(player.currentTime) : 0 }
    var duration: TimeInterval { isActive ? finite(player.duration) : 0 }
    var furthestObservedPosition: TimeInterval { currentTime }
    var bufferedPosition: TimeInterval { isActive ? finite(player.bufferedPosition) : 0 }
    var videoAspectRatio: Double? { player.videoAspectRatio }
    var maximumPlaybackSpeed: Double { player.maximumSpeed }
    var capabilities: PlayerEngineCapabilities { [.playbackSpeed, .videoZoom] }
    var audioTracks: [MediaTrack] { [] }
    var subtitleTracks: [MediaTrack] { [] }
    var onProgress: (@MainActor () -> Void)?
    var onFailure: (@MainActor (AppError) -> Void)?
    var onEnded: (@MainActor () -> Void)?
    var onTracksChanged: (@MainActor () -> Void)?
    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?
    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)?

    init(player: any HeroTrailerPlayback) {
        self.player = player
    }

    func load(request: PlaybackRequest, startPosition: TimeInterval) async {
        preconditionFailure("Borrowed trailer playback must never replace its owner's item.")
    }
    func makeVideoOutputView() -> UIView { player.surface }
    func play() {
        guard isActive else { return }
        player.setSpeed(controls.playbackSpeed)
        player.play()
    }
    func pause() {
        guard isActive else { return }
        player.pause()
    }
    func seekApplyPaused(_ paused: Bool) {
        guard isActive else { return }
        controls.intendsPause = paused
        controls.isPaused = paused
        if paused { pause() } else { play() }
    }
    func togglePlayPause() {
        guard isActive else { return }
        if player.ended || (duration > 0 && currentTime >= duration - 0.1) {
            controls.intendsPause = false
            seeks.requestSeek(to: 0)
        } else {
            seekApplyPaused(!controls.intendsPause)
        }
    }
    func seek(to seconds: TimeInterval) async {
        guard isActive, seconds.isFinite else { return }
        await player.seek(to: max(0, min(seconds, duration)))
    }
    func stop() {
        guard !seekDidStop else { return }
        seekDidStop = true
        seeks.cancelAll()
    }
    func setPlaybackSpeed(_ rate: Double) {
        guard isActive, rate.isFinite else { return }
        controls.playbackSpeed = min(max(rate, 0.25), maximumPlaybackSpeed)
        if seekIntendsPlayback { play() }
    }
    func setAudioDelay(_ seconds: TimeInterval) {}
    func setSubtitleDelay(_ seconds: TimeInterval) {}
    func setDialogEnhanceEnabled(_ enabled: Bool) {}
    func selectAudioTrack(_ track: MediaTrack?) {}
    func selectSubtitleTrack(_ track: MediaTrack?) {}
    private func finite(_ value: Double) -> Double { value.isFinite ? max(0, value) : 0 }
}
#endif
