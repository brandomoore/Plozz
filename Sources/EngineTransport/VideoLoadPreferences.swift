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
        let hasLargeSegments = if let bitrate = video.bitrate {
            bitrate >= 16_000_000
        } else {
            Self.averagesHighBitrate(bytes: metadata.fileSizeBytes, runtime: request.item.runtime)
        }
        if forwardBufferSegments == nil, hasLargeSegments {
            vodSegmentDuration = 1
        }
    }

    /// Stands in for a missing video bitrate. The average includes audio, and
    /// shorter cuts slowed a 28 Mbps file slightly, so it needs a higher bar.
    private static func averagesHighBitrate(bytes: Int64?, runtime: TimeInterval?) -> Bool {
        guard let bytes, let runtime, runtime.isFinite, runtime > 0 else { return false }
        return Double(bytes) * 8 / runtime >= 40_000_000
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
