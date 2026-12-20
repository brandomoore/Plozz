import AetherEngine
import CoreModels
import Foundation

package enum DecoderTracks {
    package static func videoCodec(_ name: String?) -> DirectPlayVideoCodec? {
        switch name?.lowercased() {
        case "h264", "avc", "avc1": return .h264
        case "hevc", "h265", "hvc1", "hev1": return .hevc
        case "av1", "av01": return .av1
        default: return nil
        }
    }

    package static func audio(_ tracks: [TrackInfo], route: VideoRoute) -> [MediaTrack] {
        // Bypass tracks are diagnostic only; the decoder cannot switch them.
        guard route != .remoteBypass else { return [] }
        return tracks.map { track in
            MediaTrack(
                id: track.id,
                kind: .audio,
                displayTitle: track.name,
                sourceTitle: containerTrackTitle(track),
                language: track.language,
                codec: track.codec,
                profile: track.profile,
                isDefault: track.isDefault,
                isForced: track.isForced,
                channels: track.channels > 0 ? track.channels : nil,
                isAtmos: track.isAtmos,
                isDTSX: track.isDTSX,
                isHearingImpaired: track.isHearingImpaired,
                isCommentary: track.isCommentary,
                isVisualImpaired: track.isVisualImpaired
            )
        }
    }

    package static func subtitles(_ tracks: [TrackInfo], route: VideoRoute) -> [MediaTrack] {
        tracks.map { track in
            MediaTrack(
                id: track.id,
                kind: .subtitle,
                displayTitle: track.name,
                sourceTitle: route == .remoteBypass ? nil : containerTrackTitle(track),
                language: track.language,
                codec: track.codec,
                isDefault: track.isDefault,
                isForced: track.isForced,
                isHearingImpaired: track.isHearingImpaired,
                isCommentary: track.isCommentary
                // Keep isImageBasedSubtitle false: the engine can render bitmap
                // tracks. isBitmapSubtitle still derives their format from codec.
            )
        }
    }

    private static func containerTrackTitle(_ track: TrackInfo) -> String? {
        let title = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Aether's demuxer uses these exact fallbacks when the container has no title.
        guard !title.isEmpty,
              title != "Track \(track.id) (\(track.codec))",
              title != track.language.map({ "\($0.uppercased()) (\(track.codec))" }) else { return nil }
        return title
    }
}
