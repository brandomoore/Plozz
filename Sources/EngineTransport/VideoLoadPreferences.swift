import AetherEngine
import CoreModels
import Foundation

package extension LoadOptions {
    mutating func applyReadAhead(_ preference: PlaybackReadAhead) {
        // Explicit presets use four-second segments. The engine enforces its free-space budget.
        switch preference {
        case .automatic: forwardBufferSegments = nil
        case .oneMinute: forwardBufferSegments = 15
        case .fiveMinutes: forwardBufferSegments = 75
        case .tenMinutes: forwardBufferSegments = 150
        case .maximumAvailable: forwardBufferSegments = 2_700
        }
        sessionCacheByteBudget = preference == .automatic ? nil : Int.max
    }

    mutating func applyRemoteMatroskaStartup(for request: PlaybackRequest, url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              request.deliveryMode == .directPlay || request.deliveryMode == .plozzigen,
              !request.isManifestStream, !request.isTranscoding, !request.suppressOrdinaryWatchReporting,
              request.discPlayback == .playVideo, request.externalAudioURL == nil,
              let metadata = request.localRemuxSource?.sourceMetadata ?? request.sourceMetadata,
              ["matroska", "mkv"].contains(metadata.container?.lowercased() ?? ""),
              let video = metadata.video, let codec = DecoderTracks.videoCodec(video.codec),
              codec == .h264 || codec == .hevc else { return }

        // Long HEVC keyframe intervals can outlast the startup watchdog even with shorter cuts.
        if codec == .hevc { progressiveSegmentDelivery = true }
        guard !isLive, !sequentialOrigin, request.sourceProvider != .iptv, !request.usesUnidentifiedDiscTimeline,
              !request.item.isTrailer, !request.item.isYouTubeTrailer else { return }

        // Aether bounds only a resumed open, not subsequent range requests.
        boundsResumedHeadFetch = true
        // Only Automatic scales its segment count to preserve the buffer duration.
        if forwardBufferSegments == nil, let bitrate = video.bitrate, bitrate >= 16_000_000 {
            vodSegmentDuration = 1
        }
    }

    mutating func applyUpscaling(_ selection: PlaybackVideoUpscaling) {
        upscalesLowResolutionVideo = selection != .off
        upscalesFullHDVideo = selection == .standard || selection == .animation
        switch selection {
        case .automatic(let isAnimation):
            limitsUpscalingTo720p = true
            upscaleScaler = isAnimation ? .lineArt : .automatic
        case .off, .standard, .animation:
            limitsUpscalingTo720p = false
            upscaleScaler = selection == .animation ? .lineArt : .automatic
        }
    }
}
