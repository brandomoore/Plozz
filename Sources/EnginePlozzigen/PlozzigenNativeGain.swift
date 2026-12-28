import AetherEngine
import AVFoundation
import FeaturePlayback

extension NativeItemVolumeGain: @retroactive NativePlaybackGainOutput {
    public func adoptSelection(from next: any NativePlaybackGainOutput) -> Bool {
        guard let next = next as? NativeItemVolumeGain else { return false }
        return adoptSelection(next)
    }
}

public enum PlozzigenNativeGain {
    @MainActor public static func makeHLSAsset(_ source: NativeGainAssetSource) -> AVURLAsset? {
        switch source {
        case .playlist(let url):
            return NativeItemVolumeGain.makeHLSAsset(url: url)
        case .subtitleWrapper(let asset, let url):
            NativeItemVolumeGain.prepareGain(on: asset, progressive: url)
            return asset
        case .repairedPlaylist(let asset, let origin, let playlist, let url, let initialization):
            NativeItemVolumeGain.prepareGain(on: asset, origin: origin, playlist: playlist,
                                             initializationURL: url, initialization: initialization)
            return asset
        }
    }
    @MainActor public static func read(player: AVPlayer, item: AVPlayerItem, isHLS: Bool,
                                      progressiveTrack: AVAssetTrack?) async throws -> (any NativePlaybackGainOutput)? {
        try await NativeItemVolumeGain.read(player: player, item: item, isHLS: isHLS, progressiveTrack: progressiveTrack)
    }
}
