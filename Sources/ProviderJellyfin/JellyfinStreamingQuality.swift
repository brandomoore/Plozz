import CoreModels
import CoreNetworking
import Foundation

extension JellyfinProvider: StreamingSessionReleasing, VideoPlaybackSessionReleasing {
    public func releaseVideoPlaybackSession(itemID: String, sessionID: String) async throws {
        await releaseStreamingEncoding(sessionID)
    }

    public func playbackInfo(
        for itemID: String, mediaSourceID: String?, forceTranscode: Bool,
        streaming: StreamingPlaybackOptions
    ) async throws -> PlaybackRequest {
        try await resolvePlayback(
            for: itemID, mediaSourceID: mediaSourceID,
            forceTranscode: forceTranscode, streaming: streaming
        )
    }

    public func releaseStreamingSession(_ request: PlaybackRequest) async {
        guard let id = request.streamingSessionID else { return }
        await releaseStreamingSession(id: id)
    }

    public func releaseStreamingSession(id: String) async {
        await releaseStreamingEncoding(id)
    }

    func releaseStreamingEncoding(_ id: String, origin: String = #function) async {
        // Cleanup must reach the server even when the negotiation's caller was
        // cancelled. Await the independently cancellable task; do not fire-and-forget.
        await Task { [client, kind] in
            do {
                try await client.stopActiveEncoding(playSessionID: id, origin: origin)
                HandoffDiagnostics.emit("streaming RELEASE_ACK provider=\(kind.rawValue)")
            } catch {
                HandoffDiagnostics.emit("streaming RELEASE_FAILED provider=\(kind.rawValue)")
                PlozzLog.playback.error("Unable to release the previous streaming rendition.")
            }
        }.value
    }
}

extension JellyfinCapabilityProfile {
    static let streamingHEVCBitDepth = 10
    static let streamingH264BitDepth = 8

    var canRequestHEVC: Bool {
        transcodingProfiles.contains { $0.videoCodec.split(separator: ",").contains("hevc") }
    }

    func applyingTranscodingRange(for provider: ProviderKind) -> Self {
        var result = self
        result.codecProfiles.append(.init(type: "Video", codec: "h264", conditions: [
            .init(
                condition: "Equals",
                property: provider == .emby ? "VideoRange" : "VideoRangeType",
                value: "SDR", isRequired: false
            )
        ]))
        return result
    }

    func applying(_ options: StreamingPlaybackOptions) -> Self {
        var result = self
        result.maxStreamingBitrate = options.quality.maximumBitrate
        result.maxStaticBitrate = options.quality.maximumBitrate
        for index in result.transcodingProfiles.indices {
            result.transcodingProfiles[index].videoCodec = options.codec.codecs(supportsHEVC: canRequestHEVC)
                .joined(separator: ",")
            result.transcodingProfiles[index].audioCodec = "aac"
            result.transcodingProfiles[index].maxAudioChannels = "2"
        }
        for index in result.codecProfiles.indices {
            let depth: Int
            switch result.codecProfiles[index].codec {
            case "hevc": depth = Self.streamingHEVCBitDepth
            case "h264": depth = Self.streamingH264BitDepth
            default: continue
            }
            result.codecProfiles[index].conditions.append(.init(
                condition: "LessThanEqual", property: "VideoBitDepth",
                value: String(depth), isRequired: false
            ))
        }
        if let height = options.quality.maximumHeight, let width = options.quality.maximumWidth {
            result.codecProfiles.append(.init(type: "Video", codec: "", conditions: [
                .init(condition: "LessThanEqual", property: "Width", value: String(width), isRequired: true),
                .init(condition: "LessThanEqual", property: "Height", value: String(height), isRequired: true)
            ]))
        }
        return result
    }
}

extension PlaybackInfoResponse {
    var streamingError: StreamingQualityError? {
        switch ErrorCode {
        case nil: nil
        case "NotAllowed": .permissionDenied
        case "NoCompatibleStream": .noCompatibleStream
        default: .negotiationFailed
        }
    }
}

enum CopyOfferRejection: String, Error {
    case missingURL, invalidURL, notHLS, unknownSourceVideo, unknownSelectedAudio
    case noVideoOffer, noAudioOffer, incompatibleVideo, incompatibleAudio
    case videoCopyDisabled, audioCopyDisabled, staticFile
}

extension MediaSourceInfo {
    mutating func boundEmbyOriginalTranscodingBitrate() throws {
        guard let TranscodingUrl else { return }
        guard var url = URLComponents(string: TranscodingUrl) else {
            throw StreamingQualityError.unavailable
        }
        var query = url.queryItems ?? []
        guard let value = query.first(where: { $0.name.caseInsensitiveCompare("VideoBitrate") == .orderedSame })?.value,
              let requested = Int(value), requested >= Int(Int32.max) else { return }

        // Emby carries the unlimited negotiation ceiling into its encoder target,
        // saturating at Int32.max. Bound only that sentinel, not real server limits.
        let videoBitrate = MediaStreams?.first { $0.Type == "Video" }?.BitRate
            .flatMap { $0 > 0 ? $0 : nil }
        let sourceBitrate = videoBitrate ?? Bitrate.flatMap { $0 > 0 ? $0 : nil }
        guard let sourceBitrate else {
            PlozzLog.playback.error("Emby returned an unbounded conversion without a source bitrate.")
            throw StreamingQualityError.unavailable
        }
        query.removeAll { $0.name.caseInsensitiveCompare("VideoBitrate") == .orderedSame }
        query.append(.init(name: "VideoBitrate", value: String(min(requested, sourceBitrate))))
        url.queryItems = query
        guard let value = url.string else { throw StreamingQualityError.unavailable }
        self.TranscodingUrl = value
    }

    func playbackServerDecision(clientMaxBitrate: Int?) -> PlaybackServerDecision {
        let urlReasons = TranscodingUrl.flatMap { URLComponents(string: $0)?.queryItems }?
            .filter { $0.name.caseInsensitiveCompare("TranscodeReasons") == .orderedSame }
            .compactMap(\.value)
            .flatMap { $0.split(separator: ",").map(String.init) }
        let reasons = TranscodeReasons == nil && urlReasons?.isEmpty != false
            ? nil : Array(((TranscodeReasons ?? []) + (urlReasons ?? [])).prefix(32))
        return PlaybackServerDecision(
            sourceBitrate: Bitrate, clientMaxBitrate: clientMaxBitrate,
            supportsDirectPlay: SupportsDirectPlay, supportsDirectStream: SupportsDirectStream,
            supportsTranscoding: SupportsTranscoding, subtitleBurnIn: burnedInSubtitleTrackID != nil,
            transcodeReasons: reasons
        )
    }

    mutating func requestSDRForH264Transcode(provider: ProviderKind, forceVideoTranscode: Bool) throws {
        guard let TranscodingUrl else { return }
        guard var url = URLComponents(string: TranscodingUrl) else {
            throw StreamingQualityError.unavailable
        }
        var query = url.queryItems ?? []
        let codecs = query.first { $0.name.caseInsensitiveCompare("VideoCodec") == .orderedSame }?
            .value?.lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
        guard codecs.contains("h264") else { return }

        let allowsCopy = query.first { $0.name.caseInsensitiveCompare("AllowVideoStreamCopy") == .orderedSame }?
            .value?.lowercased() != "false"
        let sourceCodec = MediaStreams?.first { $0.Type == "Video" }?.Codec?.lowercased()
        let requiresCodecChange = sourceCodec.map { !codecs.contains($0) && !codecs.contains("copy") } ?? false
        // A TranscodingUrl can also copy the video while converting audio or its
        // container. Do not turn that lossless path into an SDR video encode.
        guard forceVideoTranscode || !allowsCopy || requiresCodecChange else { return }

        let name = provider == .emby ? "h264-videorange" : "h264-rangetype"
        query.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        query.append(.init(name: name, value: "SDR"))
        url.queryItems = query
        guard let value = url.string else { throw StreamingQualityError.unavailable }
        self.TranscodingUrl = value
    }

    var burnedInSubtitleTrackID: Int? {
        guard let TranscodingUrl,
              let query = URLComponents(string: TranscodingUrl)?.queryItems,
              query.first(where: { $0.name.caseInsensitiveCompare("SubtitleMethod") == .orderedSame })?
                .value?.caseInsensitiveCompare("Encode") == .orderedSame else { return nil }
        let index = query.first { $0.name.caseInsensitiveCompare("SubtitleStreamIndex") == .orderedSame }?.value
            ?? query.first { $0.name.caseInsensitiveCompare("SubtitleStreamIndexes") == .orderedSame }?.value
        guard let index, let id = Int(index), id >= 0 else { return nil }
        return id
    }

    func fits(_ quality: StreamingQuality) -> Bool {
        let video = MediaStreams?.first { $0.Type == "Video" }
        return quality.permitsOriginal(bitrate: Bitrate, width: video?.Width, height: video?.Height)
    }

    /// Accept a server-issued HLS offer only when both selected streams can be copied.
    func copyOnlyHLSURL(original: MediaSourceInfo, audio: MediaTrack?) throws(CopyOfferRejection) -> String {
        guard let TranscodingUrl else { throw .missingURL }
        guard var url = URLComponents(string: TranscodingUrl) else { throw .invalidURL }
        guard url.path.lowercased().hasSuffix(".m3u8") else { throw .notHLS }
        guard let videoCodec = original.MediaStreams?.first(where: { $0.Type == "Video" })?.Codec?.lowercased()
            else { throw .unknownSourceVideo }
        guard let audioCodec = audio?.codec?.lowercased() else { throw .unknownSelectedAudio }
        var query = url.queryItems ?? []
        func values(_ key: String) -> [String] {
            query.filter { $0.name.caseInsensitiveCompare(key) == .orderedSame }
                .compactMap { $0.value?.lowercased() }
        }
        for (key, codec) in [("VideoCodec", videoCodec), ("AudioCodec", audioCodec)] {
            let offered = values(key).flatMap { $0.split(separator: ",").map(String.init) }
            guard !offered.isEmpty else { throw key == "VideoCodec" ? .noVideoOffer : .noAudioOffer }
            guard offered.contains(codec) || offered.contains("copy") else {
                throw key == "VideoCodec" ? .incompatibleVideo : .incompatibleAudio
            }
        }
        guard !values("AllowVideoStreamCopy").contains("false") else { throw .videoCopyDisabled }
        guard !values("AllowAudioStreamCopy").contains("false") else { throw .audioCopyDisabled }
        guard !values("Static").contains("true") else { throw .staticFile }
        // The repair path excludes selected bitmap subtitles. Jellyfin can still
        // return its default Encode method even after we requested external text.
        Self.useExternalSubtitles(in: &query)
        query.removeAll { $0.name.caseInsensitiveCompare("alwaysBurnInSubtitleWhenTranscoding") == .orderedSame }
        query.removeAll { ["videocodec", "audiocodec"].contains($0.name.lowercased()) }
        query += [.init(name: "VideoCodec", value: "copy"), .init(name: "AudioCodec", value: "copy")]
        url.queryItems = query
        guard let result = url.string else { throw .invalidURL }
        return result
    }

    private static func useExternalSubtitles(in query: inout [URLQueryItem]) {
        let hadIndexes = query.contains { $0.name.caseInsensitiveCompare("SubtitleStreamIndexes") == .orderedSame }
        query.removeAll { ["subtitlestreamindex", "subtitlestreamindexes", "subtitlemethod", "manifestsubtitles"].contains($0.name.lowercased()) }
        query += [.init(name: "SubtitleStreamIndex", value: "-1"), .init(name: "SubtitleMethod", value: "External")]
        if hadIndexes { query.append(.init(name: "SubtitleStreamIndexes", value: "-1")) }
    }

    /// Apply bounds to the server-issued rendition, never to an original-file URL.
    func boundedTranscodingURL(
        _ options: StreamingPlaybackOptions, supportsHEVC: Bool, forceVideoTranscode: Bool = false,
        provider: ProviderKind = .jellyfin
    ) throws -> String {
        try options.quality.validate()
        guard let TranscodingUrl, var url = URLComponents(string: TranscodingUrl) else {
            throw StreamingQualityError.unavailable
        }
        var query = url.queryItems ?? []
        func set(_ name: String, _ value: String) {
            query.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            query.append(.init(name: name, value: value))
        }
        let requiresConversion = forceVideoTranscode || options.forceTranscoding || !fits(options.quality)
        let burnsSubtitles = !options.subtitlesOff && options.subtitleTrack?.isBitmapSubtitle == true
        if let total = options.quality.maximumBitrate, let bitrate = options.quality.videoBitrate,
           let height = options.quality.maximumHeight, let width = options.quality.maximumWidth {
            if requiresConversion || burnsSubtitles {
                set("VideoBitrate", String(bitrate))
                set("AudioBitrate", String(options.quality.audioBitrate))
                set("MaxAudioChannels", "2")
            }
            set("MaxStreamingBitrate", String(total))
            set("MaxHeight", String(height))
            set("MaxWidth", String(width))
        }
        if requiresConversion || burnsSubtitles {
            set("AllowVideoStreamCopy", "false")
        }
        if requiresConversion {
            set("AllowAudioStreamCopy", "false")
        }
        if let audio = options.audioTrack { set("AudioStreamIndex", String(audio.id)) }
        if !options.subtitlesOff, let subtitle = options.subtitleTrack, subtitle.isBitmapSubtitle {
            set("SubtitleStreamIndex", String(subtitle.id))
            if query.contains(where: { $0.name.caseInsensitiveCompare("SubtitleStreamIndexes") == .orderedSame }) {
                set("SubtitleStreamIndexes", String(subtitle.id))
            }
            set("SubtitleMethod", "Encode")
        } else {
            // Emby can still burn its default track when the index is -1 but
            // the delivery method is omitted. Explicitly keep subtitles out of HLS.
            Self.useExternalSubtitles(in: &query)
        }
        let videoCodec = query.first { $0.name.caseInsensitiveCompare("VideoCodec") == .orderedSame }?.value
        let offeredCodecs = (videoCodec ?? "").lowercased().split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
        let sourceCodec = MediaStreams?.first { $0.Type == "Video" }?.Codec?.lowercased()
        let permitsVideoCopy = !requiresConversion && !burnsSubtitles
            && query.first { $0.name.caseInsensitiveCompare("AllowVideoStreamCopy") == .orderedSame }?
                .value?.lowercased() != "false"
        if permitsVideoCopy, let sourceCodec,
           (sourceCodec == "h264" || (sourceCodec == "hevc" && supportsHEVC)),
           offeredCodecs.contains(sourceCodec) || offeredCodecs.contains("copy") {
            // A codec preference describes an encode, not a reason to encode
            // an already compatible bitstream during container/audio conversion.
            set("VideoCodec", sourceCodec)
        } else if options.codec == .preferHEVC, supportsHEVC {
            guard offeredCodecs.contains("hevc") else {
                PlozzLog.playback.info("The server did not provide the requested HEVC rendition.")
                throw StreamingQualityError.codecUnavailable(.hevc)
            }
            set("VideoCodec", "hevc")
        } else if !supportsHEVC || options.codec == .preferH264 {
            set("VideoCodec", "h264")
        } else if let codec = offeredCodecs.first(where: { $0 == "h264" || $0 == "hevc" }) {
            set("VideoCodec", codec)
        } else {
            HTTPResponseDiagnostics.recordValidationFailure(.noOfferedVideoCodec, route: .playbackNegotiation)
            throw StreamingQualityError.noCompatibleStream
        }
        let selectedCodec = query.first { $0.name.caseInsensitiveCompare("VideoCodec") == .orderedSame }?.value?.lowercased()
        if selectedCodec == "hevc" {
            let depth = String(JellyfinCapabilityProfile.streamingHEVCBitDepth)
            set("MaxVideoBitDepth", depth)
            set("hevc-videobitdepth", depth)
            if (MediaStreams?.first { $0.Type == "Video" }?.BitDepth ?? 0) > 8 {
                set("hevc-profile", "main10")
            }
        } else {
            let depth = String(JellyfinCapabilityProfile.streamingH264BitDepth)
            set("MaxVideoBitDepth", depth)
            set("h264-videobitdepth", depth)
        }
        if requiresConversion {
            set("AudioCodec", "aac")
        }
        // Emby can reset fMP4 timestamps after a far seek. TS keeps H.264/AAC
        // continuous without changing the server's encode or stream-copy decision.
        if provider == .emby, selectedCodec == "h264", url.path.lowercased().hasSuffix(".m3u8"),
           query.contains(where: { $0.name.lowercased() == "audiocodec" && $0.value?.lowercased() == "aac" }),
           query.contains(where: { $0.name.lowercased() == "segmentcontainer" && $0.value?.lowercased() == "mp4" }) {
            set("SegmentContainer", "ts")
        }
        url.queryItems = query
        guard let value = url.string else { throw StreamingQualityError.unavailable }
        return value
    }
}
