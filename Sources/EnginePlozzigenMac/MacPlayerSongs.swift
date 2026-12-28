#if os(macOS)
import AetherEngine
import CoreModels
import EngineTransport
import Foundation
import SongRecognitionKit

typealias SongMatch = SongRecognitionKit.SongMatch
typealias SongServiceLink = SongRecognitionKit.SongServiceLink

@MainActor
final class MacPlayerSongs {
    private let lifecycle = SongRecognitionLifecycle(model: SongRecognitionModel())
    var model: SongRecognitionModel { lifecycle.model }

    var match: SongMatch? {
        guard case .found(let song) = model.state else { return nil }
        return song
    }

    func update(_ state: PlaybackState, engine: AetherEngine, request: MacPlaybackRequest?, settings: PlaybackSettings) {
        guard settings.identifySongs, !OfflineMode.shared.isEnabled,
              case .video(let video) = request, !video.suppressOrdinaryWatchReporting,
              video.streamURL?.isFileURL != true, engine.videoRoute != .remoteBypass else {
            stop()
            return
        }
        switch state {
        case .playing:
            // Hosted tests seed the same observable model without contacting Apple's catalog.
            guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
                  NSClassFromString("XCTestCase") == nil else { return }
            lifecycle.start(
                install: { DecodedSongTap.install(on: engine) },
                remove: { engine.removeAudioTap() },
                playbackTime: { engine.sourceTime }
            )
        case .paused:
            lifecycle.stop(clear: false)
        case .idle, .loading, .seeking, .ended, .error:
            stop()
        }
    }

    func stop() {
        lifecycle.stop()
    }
}
#endif
