import AetherEngine
import AVFoundation
import FeaturePlayback

extension NativeItemVolumeGain: @retroactive NativePlaybackGainOutput {}

public enum PlozzigenNativeGain {
    @MainActor public static func read(player: AVPlayer, item: AVPlayerItem, isHLS: Bool) async throws -> (any NativePlaybackGainOutput)? {
        try await NativeItemVolumeGain.read(player: player, item: item, isHLS: isHLS)
    }
}
