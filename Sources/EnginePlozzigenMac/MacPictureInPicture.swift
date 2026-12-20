#if os(macOS)
import AetherEngine
import AVKit
import Combine
import CoreNetworking
import Observation

@MainActor @Observable
final class MacPictureInPicture: NSObject, @preconcurrency AVPictureInPictureControllerDelegate {
    private weak var player: MacPlayer?
    @ObservationIgnored private var controller: AVPictureInPictureController?
    @ObservationIgnored private var source: SoftwarePiPSource?
    @ObservationIgnored private var routes: AnyCancellable?
    @ObservationIgnored private var availability: AnyCancellable?
    private(set) var possible = false
    private(set) var active = false
    private(set) var transitioning = false
    var failed = false

    func attach(to player: MacPlayer) {
        guard routes == nil, !player.isMusic, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        self.player = player
        let engine = player.engine
        // Published route changes arrive before the engine replaces its layer.
        routes = engine.$currentAVPlayer.combineLatest(engine.$softwarePiPSource)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
    }

    func refresh() {
        guard let player else { return }
        let engine = player.engine
        let software = engine.softwarePiPSource
        let layer = engine.nativePlayerLayer
        if let controller, source === software, software != nil || (layer != nil && controller.playerLayer === layer) { return }
        reset()
        if let software {
            source = software
            controller = software.makePictureInPictureController()
        } else if let layer {
            controller = AVPictureInPictureController(playerLayer: layer)
        }
        guard let controller else { return }
        controller.delegate = self
        controller.requiresLinearPlayback = player.isLive
        let initial = engine.clock.currentTime
        let advancing = engine.clock.$currentTime.first { $0.isFinite && $0 > initial }
        availability = controller.publisher(for: \.isPictureInPicturePossible)
            .combineLatest(engine.$hasFirstFrameReadyForDisplay, advancing)
            .map { $0.0 && $0.1 }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak controller] value in
                guard let self, let controller, self.controller === controller else { return }
                self.possible = value
            }
    }

    func toggle() {
        guard let controller, !transitioning else { return }
        if active {
            transitioning = true
            controller.stopPictureInPicture()
        } else if controller.isPictureInPicturePossible {
            transitioning = true
            controller.startPictureInPicture()
        }
    }

    func detach() {
        routes = nil
        reset()
        player = nil
    }

    private func reset() {
        availability = nil
        controller?.delegate = nil
        if active || transitioning { controller?.stopPictureInPicture() }
        finish()
        controller = nil
        source = nil
        possible = false
    }

    private func finish() {
        if let engine = player?.engine, engine.pictureInPictureActive {
            engine.pictureInPictureActive = false
            if source == nil { engine.setNativeSubtitleRendering(false) }
        }
        active = false
        transitioning = false
    }

    func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === self.controller, let engine = player?.engine else { return }
        engine.pictureInPictureActive = true
        if source == nil { engine.setNativeSubtitleRendering(true) }
    }

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === self.controller else { return }
        active = true
        transitioning = false
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        guard controller === self.controller else { return }
        finish()
        failed = true
        PlozzLog.playback.error("Couldn’t start Picture in Picture on Mac.")
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        guard controller === self.controller else { return }
        finish()
        player?.reveal()
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completion: @escaping (Bool) -> Void) {
        guard controller === self.controller, let window = player?.window else { completion(false); return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        completion(window.isVisible)
    }
}
#endif
