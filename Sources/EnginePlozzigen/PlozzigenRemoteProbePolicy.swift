import AetherEngine
import CoreModels
import Foundation

enum PlozzigenRemoteProbePolicy {
    static func apply(to options: inout LoadOptions, request: PlaybackRequest, url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              !request.isTranscoding, !request.isManifestStream,
              let metadata = request.localRemuxSource?.sourceMetadata ?? request.sourceMetadata,
              let container = metadata.container?.lowercased(),
              let video = metadata.video, let codec = video.codec?.lowercased(),
              (video.width ?? 0) > 0, (video.height ?? 0) > 0 else { return false }
        let matroska = codec == "av1" && ["mkv", "matroska", "webm"].contains(container)
        let transportStream = codec == "hevc" && request.hasTransportAudioInventory
            && request.sourceProvider == .jellyfin && [.movie, .episode].contains(request.item.kind)
            && request.item.runtime.map { $0.isFinite && $0 > 0 } == true
            && request.audioTracks.contains { !$0.isExternal && $0.codec?.lowercased() == "truehd" }
        guard matroska || transportStream else { return false }
        // Unresolved auxiliary streams can exhaust a full 50 MiB scan before
        // playback. Retry with the full budget if required tracks are missing.
        options.probesize = 2 * 1024 * 1024
        options.maxAnalyzeDuration = 2 * 1_000_000
        return true
    }

    static func isComplete(_ probe: SourceProbe?, for request: PlaybackRequest) -> Bool {
        guard let probe, probe.videoCodecID != 0, probe.videoWidth > 0, probe.videoHeight > 0,
              let metadata = request.localRemuxSource?.sourceMetadata ?? request.sourceMetadata,
              let video = metadata.video,
              probe.videoCodecName?.lowercased() == video.codec?.lowercased(),
              Int(probe.videoWidth) == video.width, Int(probe.videoHeight) == video.height else {
            return false
        }
        if metadata.audio != nil && probe.audioTracks.isEmpty { return false }
        if let selected = request.preferredAudioTrackID,
           !probe.audioTracks.contains(where: { $0.id == selected }) { return false }
        let unresolved = probe.audioTracks.filter { $0.codec.isEmpty || $0.channels <= 0 || $0.sampleRate <= 0 }
        guard probe.audioTracks.count >= request.audioTracks.filter({ !$0.isExternal }).count else { return false }
        if let extra = unresolved.first {
            guard unresolved.count == 1, isExtraCompanion(extra, in: probe, request: request) else { return false }
        }
        let expectedAudio = request.decoderIndexedAudioTracks.filter { !$0.isExternal }
        let expectedSubtitles = request.subtitleTracks.filter { !$0.isExternal }
        return expectedAudio.allSatisfy { expected in
            probe.audioTracks.contains { $0.id == expected.id }
        } && expectedSubtitles.allSatisfy { expected in
            let index = expected.originalSubtitleStreamIndex ?? expected.id
            return probe.subtitleTracks.contains { track in
                let shifted = expected.originalSubtitleStreamIndex == nil && unresolved.first.map { $0.id < track.id } == true
                return (shifted ? track.id - 1 : track.id) == index && !track.codec.isEmpty
                    && (!["ass", "ssa"].contains(track.codec) || track.assHeader?.isEmpty == false)
            }
        }
    }

    // One transport PID can expose both TrueHD and a packetless AC-3
    // companion. Jellyfin omits the latter when numbering later tracks.
    private static func isExtraCompanion(_ extra: TrackInfo, in probe: SourceProbe, request: PlaybackRequest) -> Bool {
        guard request.hasTransportAudioInventory, extra.codec == "ac3", extra.channels == 0, extra.sampleRate == 0,
              !extra.isDefault, extra.id != request.preferredAudioTrackID, extra.id != request.compatibleAudioTrackID,
              let pid = extra.mpegTSPID, (0x20..<0x1fff).contains(pid),
              probe.audioTracks.contains(where: { $0.codec == "truehd" && $0.mpegTSPID == pid })
        else { return false }
        let embedded = request.audioTracks.filter { !$0.isExternal }
        return probe.audioTracks.count == embedded.count + 1 && embedded.allSatisfy { expected in
            probe.audioTracks.contains { track in
                track.id != extra.id && track.id == expected.id && track.codec == expected.codec?.lowercased()
            }
        }
    }
}
