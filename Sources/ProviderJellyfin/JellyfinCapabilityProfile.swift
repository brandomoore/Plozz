import Foundation
import CoreModels

public struct JellyfinCapabilityProfile: Encodable, Sendable, Equatable {
    public var maxStreamingBitrate: Int?
    public var maxStaticBitrate: Int?
    public var musicStreamingTranscodingBitrate: Int
    public var directPlayProfiles: [DirectPlayProfile]
    public var transcodingProfiles: [TranscodingProfile]
    public var codecProfiles: [CodecProfile]
    public var subtitleProfiles: [SubtitleProfile]

    enum CodingKeys: String, CodingKey {
        case maxStreamingBitrate = "MaxStreamingBitrate"
        case maxStaticBitrate = "MaxStaticBitrate"
        case musicStreamingTranscodingBitrate = "MusicStreamingTranscodingBitrate"
        case directPlayProfiles = "DirectPlayProfiles"
        case transcodingProfiles = "TranscodingProfiles"
        case codecProfiles = "CodecProfiles"
        case subtitleProfiles = "SubtitleProfiles"
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        // Jellyfin treats missing bitrate keys as 8 Mbps and explicit nulls as unlimited.
        // Emby needs a numeric ceiling instead.
        try values.encode(maxStreamingBitrate, forKey: .maxStreamingBitrate)
        try values.encode(maxStaticBitrate, forKey: .maxStaticBitrate)
        try values.encode(musicStreamingTranscodingBitrate, forKey: .musicStreamingTranscodingBitrate)
        try values.encode(directPlayProfiles, forKey: .directPlayProfiles)
        try values.encode(transcodingProfiles, forKey: .transcodingProfiles)
        try values.encode(codecProfiles, forKey: .codecProfiles)
        try values.encode(subtitleProfiles, forKey: .subtitleProfiles)
    }
}

// MARK: - Builders

extension JellyfinCapabilityProfile {
    public static let defaultMaxBitrate = 120_000_000

    public static func appleTV(
        capabilities: MediaCapabilities = .default,
        hybridEngineEnabled: Bool = false,
        maxBitrate: Int = defaultMaxBitrate
    ) -> JellyfinCapabilityProfile {
        JellyfinCapabilityProfile(
            maxStreamingBitrate: maxBitrate,
            maxStaticBitrate: maxBitrate,
            musicStreamingTranscodingBitrate: 384_000,
            directPlayProfiles: directPlay(capabilities, hybrid: hybridEngineEnabled),
            transcodingProfiles: [transcoding(capabilities)],
            codecProfiles: codec(capabilities, hybrid: hybridEngineEnabled),
            subtitleProfiles: subtitles(hybrid: hybridEngineEnabled)
        )
    }

    public static func detected(
        hybridEngineEnabled: Bool = false,
        maxBitrate: Int = defaultMaxBitrate
    ) -> JellyfinCapabilityProfile {
        appleTV(capabilities: .detected(), hybridEngineEnabled: hybridEngineEnabled, maxBitrate: maxBitrate)
    }

    // MARK: Profile sections

    private static func directPlay(_ caps: MediaCapabilities, hybrid: Bool) -> [DirectPlayProfile] {
        if hybrid {
            return [
                DirectPlayProfile(
                    type: "Video",
                    container: PlozzigenMediaFormats.containers.joined(separator: ","),
                    videoCodec: PlozzigenMediaFormats.videoCodecs.joined(separator: ","),
                    audioCodec: PlozzigenMediaFormats.audioCodecs.joined(separator: ",")
                )
            ] + directPlay(caps, hybrid: false).filter { $0.type == "Audio" }
        }
        let videoCodecs = caps.allowedDirectPlayVideoCodecs
        let supportsHEVC = videoCodecs.contains(.hevc)
        let supportsAV1 = videoCodecs.contains(.av1)

        var mp4Video = ["h264", "mpeg4"]
        if supportsHEVC { mp4Video.append("hevc") }
        if supportsAV1 { mp4Video.append("av1") }

        var movVideo = ["h264", "mjpeg", "mpeg4"]
        if supportsHEVC { movVideo.append("hevc") }

        var tsVideo = ["h264"]
        if supportsHEVC { tsVideo.append("hevc") }

        let passthrough = caps.allowedPassthroughAudioCodecs
        let canBitstreamDTS = passthrough.contains(.dts) || passthrough.contains(.dtsHD)
        let dtsTokens = canBitstreamDTS ? ["dts", "dca"] : []

        func audio(_ base: [String]) -> String {
            (base + dtsTokens).joined(separator: ",")
        }

        var profiles = [
            DirectPlayProfile(
                type: "Video",
                container: "mp4,m4v",
                videoCodec: mp4Video.joined(separator: ","),
                audioCodec: audio(["aac", "ac3", "alac", "eac3", "flac", "mp3"])
            ),
            DirectPlayProfile(
                type: "Video",
                container: "mov",
                videoCodec: movVideo.joined(separator: ","),
                audioCodec: audio(["aac", "ac3", "alac", "eac3", "mp3", "pcm_s16be", "pcm_s16le", "pcm_s24be", "pcm_s24le"])
            ),
            DirectPlayProfile(
                type: "Video",
                container: "3gp,3g2",
                videoCodec: "h264,mpeg4",
                audioCodec: "aac,amr_nb"
            ),
            DirectPlayProfile(
                type: "Video",
                container: "avi",
                videoCodec: "mjpeg",
                audioCodec: "pcm_mulaw,pcm_s16le"
            ),
            DirectPlayProfile(type: "Audio", container: "m4a,m4b", audioCodec: "aac,alac"),
            DirectPlayProfile(type: "Audio", container: "mp3", audioCodec: "mp3"),
            DirectPlayProfile(type: "Audio", container: "flac", audioCodec: "flac")
        ]

        profiles.append(
            DirectPlayProfile(
                type: "Video",
                container: "mpegts,m2ts,mts",
                videoCodec: tsVideo.joined(separator: ","),
                audioCodec: audio(["aac", "ac3", "eac3", "mp3"])
            )
        )

        return profiles
    }

    private static func transcoding(_ caps: MediaCapabilities) -> TranscodingProfile {
        let allowed = caps.allowedDirectPlayVideoCodecs
        var videoCodecs = ["h264"]
        if allowed.contains(.hevc) { videoCodecs.insert("hevc", at: 0) }
        if allowed.contains(.av1) { videoCodecs.insert("av1", at: 0) }
        videoCodecs.append("mpeg4")

        return TranscodingProfile(
            type: "Video",
            container: "mp4",
            protocolName: "hls",
            context: "Streaming",
            videoCodec: videoCodecs.joined(separator: ","),
            audioCodec: "aac,ac3,alac,eac3,flac",
            breakOnNonKeyFrames: true,
            enableSubtitlesInManifest: true,
            minSegments: 2,
            maxAudioChannels: String(caps.recommendedMaxAudioChannels)
        )
    }

    private static func codec(_ caps: MediaCapabilities, hybrid: Bool) -> [CodecProfile] {
        if hybrid { return [] }
        let allowed = caps.allowedDirectPlayVideoCodecs
        var profiles: [CodecProfile] = [
            CodecProfile(type: "Video", codec: "h264", conditions: [
                ProfileCondition(condition: "NotEquals", property: "IsAnamorphic", value: "true", isRequired: false),
                ProfileCondition(condition: "EqualsAny", property: "VideoProfile", value: "high|main|baseline|constrained baseline", isRequired: false),
                ProfileCondition(condition: "LessThanEqual", property: "VideoLevel", value: "52", isRequired: false)
            ])
        ]
        profiles[0].conditions.append(
            ProfileCondition(condition: "NotEquals", property: "IsInterlaced", value: "true", isRequired: false)
        )

        if allowed.contains(.hevc) {
            let ranges = caps.allowedHDRRanges.map(\.rawValue).joined(separator: "|")
            var conditions: [ProfileCondition] = [
                ProfileCondition(condition: "NotEquals", property: "IsAnamorphic", value: "true", isRequired: false),
                ProfileCondition(condition: "EqualsAny", property: "VideoProfile", value: "main|main 10", isRequired: false),
                ProfileCondition(condition: "LessThanEqual", property: "VideoLevel", value: "183", isRequired: false),
                ProfileCondition(condition: "EqualsAny", property: "VideoRangeType", value: ranges, isRequired: false)
            ]
            conditions.append(
                ProfileCondition(condition: "NotEquals", property: "IsInterlaced", value: "true", isRequired: false)
            )
            profiles.append(CodecProfile(type: "Video", codec: "hevc", conditions: conditions))
        }

        if allowed.contains(.av1) {
            var conditions: [ProfileCondition] = [
                ProfileCondition(condition: "NotEquals", property: "IsAnamorphic", value: "true", isRequired: false)
            ]
            conditions.append(
                ProfileCondition(condition: "NotEquals", property: "IsInterlaced", value: "true", isRequired: false)
            )
            profiles.append(
                CodecProfile(type: "Video", codec: "av1", conditions: conditions)
            )
        }

        return profiles
    }

    private static func subtitles(hybrid: Bool = false) -> [SubtitleProfile] {
        // Encode forces a video transcode. Aether can render embedded bitmap and styled
        // subtitles itself, but AVPlayer needs them burned in.
        let imageAndStyledMethod = hybrid ? "Embed" : "Encode"
        return [
            SubtitleProfile(format: "vtt", method: "Hls"),
            SubtitleProfile(format: "vtt", method: "External"),
            SubtitleProfile(format: "srt", method: "External"),
            SubtitleProfile(format: "subrip", method: "External"),
            SubtitleProfile(format: "cc_dec", method: "Embed"),
            SubtitleProfile(format: "ttml", method: "Embed"),
            SubtitleProfile(format: "ass", method: imageAndStyledMethod),
            SubtitleProfile(format: "ssa", method: imageAndStyledMethod),
            SubtitleProfile(format: "dvbsub", method: imageAndStyledMethod),
            SubtitleProfile(format: "dvdsub", method: imageAndStyledMethod),
            SubtitleProfile(format: "pgssub", method: imageAndStyledMethod),
            SubtitleProfile(format: "xsub", method: imageAndStyledMethod)
        ]
    }
}

// MARK: - Profile element types

public struct DirectPlayProfile: Encodable, Sendable, Equatable {
    public var type: String
    public var container: String
    public var videoCodec: String?
    public var audioCodec: String?

    public init(type: String, container: String, videoCodec: String? = nil, audioCodec: String? = nil) {
        self.type = type
        self.container = container
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
    }

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case container = "Container"
        case videoCodec = "VideoCodec"
        case audioCodec = "AudioCodec"
    }
}

public struct TranscodingProfile: Encodable, Sendable, Equatable {
    public var type: String
    public var container: String
    public var protocolName: String
    public var context: String
    public var videoCodec: String
    public var audioCodec: String
    public var breakOnNonKeyFrames: Bool
    public var enableSubtitlesInManifest: Bool
    public var manifestSubtitles: String? = "vtt"
    public var minSegments: Int
    public var maxAudioChannels: String

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case container = "Container"
        case protocolName = "Protocol"
        case context = "Context"
        case videoCodec = "VideoCodec"
        case audioCodec = "AudioCodec"
        case breakOnNonKeyFrames = "BreakOnNonKeyFrames"
        case enableSubtitlesInManifest = "EnableSubtitlesInManifest"
        case manifestSubtitles = "ManifestSubtitles"
        case minSegments = "MinSegments"
        case maxAudioChannels = "MaxAudioChannels"
    }
}

public struct CodecProfile: Encodable, Sendable, Equatable {
    public var type: String
    public var codec: String
    public var container: String?
    public var conditions: [ProfileCondition]

    public init(type: String, codec: String, container: String? = nil, conditions: [ProfileCondition]) {
        self.type = type
        self.codec = codec
        self.container = container
        self.conditions = conditions
    }

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case codec = "Codec"
        case container = "Container"
        case conditions = "Conditions"
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(type, forKey: .type)
        try c.encode(codec, forKey: .codec)
        try c.encodeIfPresent(container, forKey: .container)
        try c.encode(conditions, forKey: .conditions)
    }
}

public struct ProfileCondition: Encodable, Sendable, Equatable {
    public var condition: String
    public var property: String
    public var value: String
    public var isRequired: Bool

    enum CodingKeys: String, CodingKey {
        case condition = "Condition"
        case property = "Property"
        case value = "Value"
        case isRequired = "IsRequired"
    }
}

public struct SubtitleProfile: Encodable, Sendable, Equatable {
    public var format: String
    public var method: String

    enum CodingKeys: String, CodingKey {
        case format = "Format"
        case method = "Method"
    }
}
