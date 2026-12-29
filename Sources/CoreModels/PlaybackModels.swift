import Foundation

/// Credential-free instructions for loading a text subtitle sidecar.
public enum SubtitleDeliverySource: Hashable, Sendable {
    case localFile(URL)
    case authenticatedHTTP(AuthenticatedHTTPPlaybackLocator)

    public var immediateURL: URL? {
        guard case .localFile(let url) = self else { return nil }
        return url
    }
}

/// A selectable audio or subtitle track exposed by a stream.
public struct MediaTrack: Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case audio
        case subtitle
    }

    /// Provider-native stream index (stable for a given playback session).
    public var id: Int
    public var kind: Kind
    public var displayTitle: String
    /// Original container track name, separate from a server-generated display label.
    public var sourceTitle: String?
    /// BCP-47 / ISO language code if known (e.g. `en`, `fra`).
    public var language: String?
    /// Raw codec token from the source/demuxer, lowercased where known
    /// (e.g. `subrip`, `ass`, `pgssub`, `ac3`, `eac3`, `dts`). Drives format
    /// hints in the track menu ("PGS", "SRT") and image-vs-text reasoning.
    /// `nil` when the provider/engine didn't report one.
    public var codec: String?
    /// Per-track source profile, independent of the decoder or output route.
    public var profile: String?
    public var isDefault: Bool
    public var isForced: Bool
    /// Audio channel count where known (`2` stereo, `6` 5.1, `8` 7.1). `nil` for
    /// subtitles and when the source/engine didn't report one. Drives the audio
    /// format hint ("5.1"/"7.1") in the track menu.
    public var channels: Int?
    /// `true` for Dolby Atmos audio (object-based; the channel count is just the
    /// bed). The menu retains the underlying codec and omits the bed layout.
    public var isAtmos: Bool
    public var isDTSX: Bool
    /// `true` for hearing-impaired / SDH tracks (container disposition). A
    /// reliable signal that supersedes the title-text "SDH" heuristic.
    public var isHearingImpaired: Bool
    /// `true` for commentary tracks (director/cast). Surfaces a "Commentary"
    /// qualifier on audio and subtitle labels.
    public var isCommentary: Bool
    /// Explicit audio-description disposition; not inferred from a track name.
    public var isVisualImpaired: Bool
    /// For subtitle tracks: credential-free instructions for loading subtitle
    /// text. Managed-provider credentials are resolved only when the engine or
    /// overlay begins I/O; local share sidecars reference their temporary file.
    public var deliverySource: SubtitleDeliverySource?
    /// A server extraction of this exact stream in the playing original file.
    /// Not the provider's inventory index; never valid for a server remux.
    public var originalSubtitleStreamIndex: Int?
    /// Provider inventory identity for the same file across playback renditions.
    public var providerSubtitleID: String?
    /// `true` for image-based subtitles (PGS/VOBSUB/DVDSUB) that no on-device
    /// engine can render — only a server burn-in transcode shows them. A *text*
    /// subtitle embedded in the container (so it has no delivery source) is **not**
    /// image-based: Plozzigen remuxes it into the playback stream. Routing must
    /// key off this flag, not a missing delivery source, or embedded SRT gets pushed
    /// to the hybrid engine (and crashes on multichannel) needlessly.
    public var isImageBasedSubtitle: Bool
    /// `true` for a subtitle that isn't embedded in the media file — a subtitle the
    /// user downloaded this session (server-fetched) or a local sidecar file
    /// (SMB `.srt`/`.ass`). Drives a small "external" marker in the track menu so a
    /// freshly-downloaded sub is distinguishable in a list full of same-language
    /// embedded tracks. Defaults to `false` (embedded).
    public var isExternal: Bool

    public init(
        id: Int,
        kind: Kind,
        displayTitle: String,
        sourceTitle: String? = nil,
        language: String? = nil,
        codec: String? = nil,
        profile: String? = nil,
        isDefault: Bool = false,
        isForced: Bool = false,
        channels: Int? = nil,
        isAtmos: Bool = false,
        isDTSX: Bool = false,
        isHearingImpaired: Bool = false,
        isCommentary: Bool = false,
        isVisualImpaired: Bool = false,
        deliverySource: SubtitleDeliverySource? = nil,
        isImageBasedSubtitle: Bool = false,
        isExternal: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.displayTitle = displayTitle
        self.sourceTitle = sourceTitle
        self.language = language
        self.codec = codec
        self.profile = profile
        self.isDefault = isDefault
        self.isForced = isForced
        self.channels = channels
        self.isAtmos = isAtmos
        self.isDTSX = isDTSX
        self.isHearingImpaired = isHearingImpaired
        self.isCommentary = isCommentary
        self.isVisualImpaired = isVisualImpaired
        self.deliverySource = deliverySource
        self.isImageBasedSubtitle = isImageBasedSubtitle
        self.isExternal = isExternal
    }

    /// Codec tokens that identify a **bitmap** (image-based) subtitle format —
    /// PGS (Blu-ray), DVD (VOBSUB), DVB, XSUB. Matched case-insensitively, with a
    /// `contains("pgs")` catch for the several PGS spellings
    /// (`pgssub`/`hdmv_pgs_subtitle`/`pgs`).
    public static func isImageSubtitleCodec(_ codec: String?) -> Bool {
        guard let codec = codec?.lowercased(), !codec.isEmpty else { return false }
        if codec.contains("pgs") { return true }
        return ["dvdsub", "dvd_subtitle", "dvbsub", "dvb_subtitle", "vobsub", "xsub"].contains(codec)
    }

    /// Authoritative "is this a bitmap subtitle" across engines. `true` when the
    /// provider flagged `isImageBasedSubtitle` **or** the codec token is a known
    /// bitmap format. The Plozzigen engine leaves `isImageBasedSubtitle` at its
    /// default (`false`) and reports only `codec`, so cross-engine callers — e.g.
    /// the dual-subtitle picker, which must positionally stack two *text* lines —
    /// should key off this, not the raw flag. The raw flag stays reserved for
    /// default-subtitle **routing** (a `true` there suppresses auto-selection),
    /// which must remain `false` on Plozzigen so PGS still auto-selects and draws.
    public var isBitmapSubtitle: Bool {
        isImageBasedSubtitle || MediaTrack.isImageSubtitleCodec(codec)
    }
}

/// Providers send ratios as numbers, decimal strings or pairs such as 16:9.
package struct VideoRatio: Decodable, Sendable {
    package let value: Double?

    package init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Double.self) {
            value = number.isFinite && number > 0 ? number : nil
            return
        }
        let text = (try? container.decode(String.self)) ?? ""
        let parts = text.components(separatedBy: CharacterSet(charactersIn: ":/"))
        let numbers = parts.compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count <= 2, numbers.count == parts.count,
              numbers.allSatisfy({ $0.isFinite && $0 > 0 }) else { value = nil; return }
        let ratio = numbers.count == 2 ? numbers[0] / numbers[1] : numbers[0]
        value = ratio.isFinite && ratio > 0 ? ratio : nil
    }
}

/// Source-of-truth media facts a provider knows about the *original* file,
/// independent of how it ends up being streamed (direct vs transcode).
///
/// This is what powers the rich playback-diagnostics overlay: when the server
/// transcodes, the `AVPlayer` stream exposes almost no track metadata, so we
/// rely on these provider-reported facts (codec, HDR, resolution, bitrate,
/// channels, …) instead — the same source a client like Infuse reads.
public struct MediaSourceMetadata: Hashable, Sendable, Codable {
    public struct VideoStream: Hashable, Sendable, Codable {
        /// Raw codec token from the provider, e.g. `hevc`, `h264`, `av1`.
        public var codec: String?
        /// Container codec FourCC tag, e.g. `hvc1`/`hev1` for HEVC. AVPlayer only
        /// decodes HEVC tagged `hvc1`; `hev1` plays audio with a black screen, so
        /// this drives a re-tag remux (Jellyfin) or an on-device engine fallback.
        public var codecTag: String?
        /// Codec profile, e.g. `Main 10`, `High`.
        public var profile: String?
        /// Whether the source stream is interlaced (`true`) rather than
        /// progressive (`false`/`nil`). Interlaced direct-play is routed to the
        /// on-device engine when available.
        public var isInterlaced: Bool?
        public var width: Int?
        public var height: Int?
        /// Display geometry, independent of encoded pixels and resolution badges.
        public var displayAspectRatio: Double?
        /// Bits per luma sample, e.g. `8`, `10`, `12`. AVPlayer cannot decode
        /// 10-bit **H.264** (High 10), so this drives an on-device engine fallback.
        public var bitDepth: Int?
        /// Declared video bitrate in bits/sec.
        public var bitrate: Int?
        public var frameRate: Double?
        /// Coarse range token, e.g. `HDR`, `SDR` (Jellyfin `VideoRange`).
        public var videoRange: String?
        /// Specific range token, e.g. `DOVI`, `HDR10`, `HLG` (Jellyfin
        /// `VideoRangeType`).
        public var videoRangeType: String?
        /// Color transfer characteristics, e.g. `smpte2084`, `arib-std-b67`.
        public var colorTransfer: String?
        /// Explicit Dolby Vision profile number when the provider reports it. Plex
        /// exposes this directly; Jellyfin-backed callers may derive it from
        /// `videoRangeType` when only the single-layer token is known.
        public var dolbyVisionProfile: Int?

        public init(
            codec: String? = nil,
            codecTag: String? = nil,
            profile: String? = nil,
            isInterlaced: Bool? = nil,
            width: Int? = nil,
            height: Int? = nil,
            displayAspectRatio: Double? = nil,
            bitDepth: Int? = nil,
            bitrate: Int? = nil,
            frameRate: Double? = nil,
            videoRange: String? = nil,
            videoRangeType: String? = nil,
            colorTransfer: String? = nil,
            dolbyVisionProfile: Int? = nil
        ) {
            self.codec = codec
            self.codecTag = codecTag
            self.profile = profile
            self.isInterlaced = isInterlaced
            self.width = width
            self.height = height
            self.displayAspectRatio = displayAspectRatio
            self.bitDepth = bitDepth
            self.bitrate = bitrate
            self.frameRate = frameRate
            self.videoRange = videoRange
            self.videoRangeType = videoRangeType
            self.colorTransfer = colorTransfer
            self.dolbyVisionProfile = dolbyVisionProfile
        }
    }

    public struct AudioStream: Hashable, Sendable, Codable {
        /// Raw codec token, e.g. `eac3`, `aac`, `dts`.
        public var codec: String?
        /// Codec profile, e.g. `Dolby Atmos`, `DTS-HD MA`.
        public var profile: String?
        public var channels: Int?
        /// Channel layout label, e.g. `5.1`, `7.1`, `stereo`.
        public var channelLayout: String?
        /// Sample rate in Hz.
        public var sampleRate: Int?
        /// Declared audio bitrate in bits/sec.
        public var bitrate: Int?
        public var language: String?

        public init(
            codec: String? = nil,
            profile: String? = nil,
            channels: Int? = nil,
            channelLayout: String? = nil,
            sampleRate: Int? = nil,
            bitrate: Int? = nil,
            language: String? = nil
        ) {
            self.codec = codec
            self.profile = profile
            self.channels = channels
            self.channelLayout = channelLayout
            self.sampleRate = sampleRate
            self.bitrate = bitrate
            self.language = language
        }
    }

    public struct SubtitleStream: Hashable, Sendable, Codable {
        public var codec: String?
        public var language: String?
        public var title: String?  // l10n:content — subtitle track title from the file/provider

        public init(codec: String? = nil, language: String? = nil, title: String? = nil) {  // l10n:content — subtitle track title from the file/provider
            self.codec = codec
            self.language = language
            self.title = title
        }
    }

    /// Original container, e.g. `mkv`, `mp4`.
    public var container: String?
    /// Total byte count of the original source file, when the provider reports it.
    public var fileSizeBytes: Int64?
    /// Basename of the original media file (e.g. `Movie.2026.2160p.mkv`), when the
    /// provider exposes a path. Lets a single-file item's detail show the filename
    /// even without a multi-version `MediaVersion` list.
    public var fileName: String?
    /// Provider source revision used to retain asynchronously-probed facts only
    /// while the underlying file is unchanged.
    public var sourceRevision: String?
    public var video: VideoStream?
    public var audio: AudioStream?
    public var subtitle: SubtitleStream?
    /// All provider-reported audio languages for this file, not subtitle languages.
    /// Optional so older cached metadata remains readable.
    public var audioLanguages: [String]?

    public init(
        container: String? = nil,
        fileSizeBytes: Int64? = nil,
        fileName: String? = nil,
        sourceRevision: String? = nil,
        video: VideoStream? = nil,
        audio: AudioStream? = nil,
        subtitle: SubtitleStream? = nil,
        audioLanguages: [String]? = nil
    ) {
        self.container = container
        self.fileSizeBytes = fileSizeBytes
        self.fileName = fileName
        self.sourceRevision = sourceRevision
        self.video = video
        self.audio = audio
        self.subtitle = subtitle
        self.audioLanguages = audioLanguages?.isEmpty == false ? audioLanguages : nil
    }

    /// True when no useful field was populated (lets callers skip wiring it up).
    public var isEmpty: Bool {
        container == nil
            && fileSizeBytes == nil
            && fileName == nil
            && sourceRevision == nil
            && video == nil
            && audio == nil
            && subtitle == nil
            && audioLanguages?.isEmpty != false
    }
}

/// Server decisions are evidence, not permission to bypass a required conversion.
public struct PlaybackServerDecision: Codable, Hashable, Sendable {
    public let sourceBitrate: Int?
    public let clientMaxBitrate: Int?
    public let supportsDirectPlay: Bool?
    public let supportsDirectStream: Bool?
    public let supportsTranscoding: Bool?
    public let subtitleBurnIn: Bool
    public let transcodeReasons: [String]?

    public init(
        sourceBitrate: Int?, clientMaxBitrate: Int?,
        supportsDirectPlay: Bool?, supportsDirectStream: Bool?, supportsTranscoding: Bool?,
        subtitleBurnIn: Bool, transcodeReasons: [String]?
    ) {
        self.sourceBitrate = sourceBitrate.flatMap { Self.validBitrate($0) ? $0 : nil }
        self.clientMaxBitrate = clientMaxBitrate.flatMap { Self.validBitrate($0) ? $0 : nil }
        self.supportsDirectPlay = supportsDirectPlay
        self.supportsDirectStream = supportsDirectStream
        self.supportsTranscoding = supportsTranscoding
        self.subtitleBurnIn = subtitleBurnIn
        self.transcodeReasons = transcodeReasons.map { reasons in
            var seen = Set<String>()
            return reasons.prefix(32).map { Self.allowedReasons.contains($0) ? $0 : "Other" }
                .filter { seen.insert($0).inserted }
        }
    }

    var isValid: Bool {
        sourceBitrate.map(Self.validBitrate) != false
            && clientMaxBitrate.map(Self.validBitrate) != false
            && transcodeReasons.map {
                $0.count <= 32 && $0.allSatisfy(Self.allowedReasons.contains)
            } != false
    }

    private static func validBitrate(_ value: Int) -> Bool { (1...Int(Int32.max)).contains(value) }

    private static let allowedReasons: Set<String> = [
        "ContainerNotSupported", "VideoCodecNotSupported", "AudioCodecNotSupported",
        "SubtitleCodecNotSupported", "AudioIsExternal", "SecondaryAudioNotSupported",
        "StreamCountExceedsLimit", "VideoProfileNotSupported", "VideoRangeTypeNotSupported",
        "VideoCodecTagNotSupported", "VideoLevelNotSupported", "VideoResolutionNotSupported",
        "VideoBitDepthNotSupported", "VideoFramerateNotSupported", "VideoRotationNotSupported",
        "RefFramesNotSupported", "AnamorphicVideoNotSupported", "InterlacedVideoNotSupported",
        "AudioChannelsNotSupported", "AudioProfileNotSupported", "AudioSampleRateNotSupported",
        "AudioBitDepthNotSupported", "ContainerBitrateExceedsLimit", "VideoBitrateNotSupported",
        "AudioBitrateNotSupported", "UnknownVideoStreamInfo", "UnknownAudioStreamInfo",
        "DirectPlayError", "Other"
    ]
}

/// Everything `FeaturePlayback` needs to start playing an item.
///
/// Built by a provider's `playbackInfo(for:)`. The provider decides whether to
/// direct-play or transcode and hands back either a legacy resolved URL or a
/// credential-free typed source.
public struct PlaybackRequest: Hashable, Sendable {
    #if os(tvOS)
    package var hdmiAudioPassthrough: HDMIAudioPassthrough = .off
    #endif
    /// Host-selected policy for this playback, not provider metadata. Preview/live callers stay conservative.
    public var dolbyVisionFELConversion: Bool = false
    /// Host-resolved policy; nil leaves classification to the engine's playback context.
    public var videoUpscaling: PlaybackVideoUpscaling?
    public var discPlayback: DiscPlaybackBehavior = .playVideo
    public var discRegionOverride: UInt32? = nil
    public var discPlaylistOverride: Int? = nil
    public var usesUnidentifiedDiscTimeline: Bool { discPlayback == .openMenu || discPlaylistOverride != nil }
    /// Bounded server negotiation facts, retained for optional diagnostic exports.
    public var serverDecision: PlaybackServerDecision?
    /// Library channels own a separate interval-based reporting path; accidental
    /// use in the ordinary reporter must still fail closed.
    public var suppressOrdinaryWatchReporting: Bool = false
    /// Set only for opt-in mobile streaming. Never reinterpret a constrained
    /// server rendition through an original-file or local-remux fallback.
    public var streamingOptions: StreamingPlaybackOptions?
    public var streamingSessionID: String?
    /// Negotiated rendition codec, not original-file metadata or proof of decoded output.
    public var negotiatedStreamingVideoCodec: DirectPlayVideoCodec?
    public var item: MediaItem
    /// Credential-free source resolved at the engine boundary. Network files
    /// use this path and never carry a diagnostic or placeholder URL.
    public var playbackSource: PlaybackSource?
    /// Provider-supplied original media bytes for offline download. This is
    /// independent of `playbackSource`, which may intentionally be a transcode.
    public var originalFileSource: PlaybackSource?
    /// Legacy resolved media stream URL (HLS or direct file) while managed
    /// providers migrate to typed authenticated-HTTP locators.
    public var streamURL: URL?
    /// An optional *separate* audio track to be muxed with `streamURL` at playback
    /// time. Used for adaptive sources whose video and audio are delivered as two
    /// distinct streams (e.g. a high-resolution YouTube DASH trailer: `streamURL`
    /// is video-only, this is the companion audio). Only the **Plozzigen**
    /// engine can combine two bare URLs, so a request that sets this must be
    /// routed there; `nil` for ordinary single-file/HLS playback.
    public var externalAudioURL: URL?
    /// Opaque session identifier used when reporting progress back to the server.
    public var playSessionID: String?
    public var audioTracks: [MediaTrack]
    public var subtitleTracks: [MediaTrack]
    /// Ephemeral, independently readable SRT URLs for an external-player handoff.
    /// May contain server-issued grants; never persist or log them.
    public var externalSubtitleURLs: [URL] = []
    /// Exact SRT resources for an explicitly admitted app-owned streaming session.
    public var externalSubtitleLocators: [NetworkFileLocator] = []
    /// Optional server-authored chapters. Empty sources expose no chapter controls.
    public var chapters: [MediaChapter] = []
    /// Provider stream index already encoded into this rendition's video pixels.
    /// The client must not draw it again; changing it requires a new rendition.
    public var burnedInSubtitleTrackID: Int?
    /// Where to resume from, in seconds.
    public var startPosition: TimeInterval
    /// Whether the server is transcoding this stream (a `TranscodingUrl` was
    /// used) rather than direct-playing the original file. Surfaced by the
    /// playback diagnostics overlay.
    public var isTranscoding: Bool
    /// How the server is delivering the stream — direct play, **remux** (lossless
    /// container change, no re-encode), or **transcode** (re-encode). Surfaced by
    /// the diagnostics overlay so the user can tell a lossless DoVi remux apart
    /// from a quality-reducing re-encode. Defaults from `isTranscoding` when a
    /// provider doesn't classify it explicitly.
    public var deliveryMode: PlaybackDiagnostics.PlaybackMode
    /// Source-of-truth media facts (codec, HDR, resolution, channels, …) read
    /// from the provider, used to populate the playback-diagnostics overlay even
    /// when the streamed (transcoded) asset exposes no track metadata.
    public var sourceMetadata: MediaSourceMetadata?
    /// The original authenticated/range-readable bytes plus enough source facts for
    /// a local-remux strategy to synthesize its own AVPlayer-safe stream.
    public var localRemuxSource: LocalRemuxSourceDescriptor?
    /// Scrubbing-preview thumbnails for this item, when the server has generated
    /// them (Jellyfin trickplay tiles or a Plex BIF index). `nil` (or an unusable
    /// source) means the custom player simply shows no scrub preview — it never
    /// blocks playback.
    public var scrubPreview: ScrubPreviewSource?
    /// Original file the player may decode scrub stills from when the server
    /// has no previews. Kept separately from `originalFileSource`, which a
    /// server transcode clears so playback never falls back to the original:
    /// reading a few keyframes for previews is fine where replaying it is not.
    /// Not part of the memberwise init so provider call sites stay untouched.
    public var scrubStillSource: PlaybackSource?
    /// Whether the resolved `streamURL` is already a manifest/playlist-style stream
    /// (server HLS or a local-remux HLS facade) and therefore should be fed
    /// straight to AVPlayer rather than wrapped for subtitle injection.
    public var isManifestStream: Bool
    /// Which backend (Plex / Jellyfin) resolved this playback. Surfaced in the
    /// diagnostics overlay's "Source Provider" row so a tester can tell at a glance
    /// whether a given title is being served from Plex or Jellyfin. `nil` for
    /// sources without a first-class provider (e.g. YouTube trailers).
    public var sourceProvider: ProviderKind?
    /// Friendly name of the media server (e.g. "Allie's Jellyfin", "Living Room").
    public var serverName: String?
    /// Basename of the selected source file, when the provider exposes it. Kept
    /// separate from `streamURL`: Plex/Jellyfin often play an API/transcode URL
    /// whose last path component is not the original media filename.
    public var sourceFileName: String?
    /// Ordered ISO-639 audio languages to steer the engine's INITIAL active audio
    /// track at load (AetherEngine `LoadOptions.preferredAudioLanguages` — first
    /// match wins, no reload). Computed by `PlayerViewModel` from per-series
    /// memory / prefer-original-language policy just before `engine.load`. Empty =
    /// express no preference (engine uses the container default). Not part of the
    /// memberwise init so the many provider construction sites stay untouched.
    public var preferredAudioLanguages: [String] = []
    /// Opaque identity of the provider's selected physical source (not its playback session).
    public var audioSourceID: String?
    public var rememberedMovieAudio: RememberedMovieAudio?
    public var rememberedSeriesAudio: RememberedSeriesAudio?
    /// Explicit stream for a verified manual choice, a regional match, or an untagged default.
    public var preferredAudioTrackID: Int?
    /// Decoder index to use when the original file's default mix cannot be decoded.
    public var compatibleAudioTrackID: Int?
    /// A server and the local MPEG-TS probe can enumerate data streams in different
    /// orders. Even a valid audio index can refer to a different soundtrack.
    public var hasTransportAudioInventory: Bool {
        guard !audioTracks.isEmpty, !isTranscoding, !isManifestStream,
              deliveryMode == .directPlay || deliveryMode == .plozzigen,
              let container = (localRemuxSource?.sourceMetadata ?? sourceMetadata)?.container else { return false }
        return ["ts", "mpegts", "m2ts", "mts", "m2t", "bdav"].contains(container.lowercased())
    }

    public var decoderIndexedAudioTracks: [MediaTrack] {
        sourceProvider == .silo || hasTransportAudioInventory ? [] : audioTracks
    }
    public var serverRenditionAudioOptions: StreamingPlaybackOptions? {
        isTranscoding && !audioTracks.isEmpty ? streamingOptions : nil
    }
    public func independentAudioIDs(engine: PlaybackEngineKind) -> Bool {
        (sourceProvider == .silo || hasTransportAudioInventory) && serverRenditionAudioOptions == nil && engine == .plozzigen
    }

    public func transportAudioPreference(in discovered: [MediaTrack]) -> MediaTrack? {
        guard hasTransportAudioInventory, !discovered.isEmpty else { return nil }
        for language in preferredAudioLanguages {
            // The engine already resolves tagged mixes, including commentary and accessibility roles.
            if AudioLanguagePolicy.matchingTrack(language, in: discovered) != nil { return nil }
            if let match = AudioLanguagePolicy.matchingTrack(language, in: audioTracks) {
                return decoderAudioTrack(for: match, in: discovered)
            }
        }
        guard !discovered.contains(where: \.isDefault),
              let fallback = audioTracks.first(where: \.isDefault) else { return nil }
        return decoderAudioTrack(for: fallback, in: discovered)
    }

    public func providerAudioTrack(for track: MediaTrack, in playedTracks: [MediaTrack], engine: PlaybackEngineKind) -> MediaTrack? {
        guard independentAudioIDs(engine: engine) else { return audioTracks.first { $0.id == track.id } }
        guard let i = playedTracks.firstIndex(of: track),
              let j = AudioLanguagePolicy.counterpart(i, in: playedTracks, other: audioTracks) else { return nil }
        return audioTracks[j]
    }

    /// Keep selectable engine IDs while filling metadata from verified provider counterparts.
    public func enrichedAudioTracks(_ played: [MediaTrack], engine: PlaybackEngineKind) -> [MediaTrack] {
        played.map { row in
            var source = providerAudioTrack(for: row, in: played, engine: engine)
            source?.id = row.id
            return row.enriched(withProvider: source)
        }
    }

    public func decoderAudioTrack(for track: MediaTrack, in discovered: [MediaTrack]) -> MediaTrack? {
        guard let i = audioTracks.firstIndex(of: track),
              let j = AudioLanguagePolicy.counterpart(i, in: audioTracks, other: discovered) else { return nil }
        return discovered[j]
    }
    public func preferredAudioTrack(in tracks: [MediaTrack]) -> MediaTrack? {
        let preferred = rememberedMovieAudio?.match(in: tracks, copyID: audioSourceID)
            ?? rememberedSeriesAudio?.match(in: tracks)
            ?? AudioLanguagePolicy.regionalTrack(preferredAudioLanguages, in: tracks)
        guard let compatibleAudioTrackID,
              let fallback = tracks.first(where: { $0.id == compatibleAudioTrackID }) else { return preferred }
        if streamingOptions?.audioTrack?.id == compatibleAudioTrackID { return fallback }
        let playable = tracks.filter { $0.codec.map(PlozzigenMediaFormats.supports(audioCodec:)) == true }
        if let preferred, playable.contains(where: { $0.id == preferred.id }) { return preferred }
        for language in preferredAudioLanguages {
            if AudioLanguagePolicy.rank(fallback, for: language) != nil { return fallback }
            if let match = AudioLanguagePolicy.matchingTrack(language, in: playable) { return match }
        }
        return fallback
    }

    package var needsDiscoveredAudio: Bool {
        guard !usesUnidentifiedDiscTimeline, !isTranscoding || independentAudioIDs(engine: .plozzigen) else { return false }
        if rememberedSeriesAudio?.hasMix == true || hasTransportAudioInventory { return true }
        return preferredAudioTrack(in: decoderIndexedAudioTracks) == nil
            && (rememberedMovieAudio != nil || preferredAudioLanguages.contains {
                $0.contains("-") || $0 == "cmn" || $0 == "yue"
            })
    }

    /// Only return a decoder row. A provisional inventory may not contain the saved dub yet.
    package func discoveredAudioTrack(in tracks: [MediaTrack]) -> MediaTrack? {
        if let choice = rememberedSeriesAudio, choice.hasMix {
            let enriched = enrichedAudioTracks(tracks, engine: .plozzigen)
            guard let match = choice.match(in: enriched) else { return nil }
            return tracks.first { $0.id == match.id }
        }
        let independent = independentAudioIDs(engine: .plozzigen)
        let mapped = independent ? preferredAudioTrack(in: audioTracks).flatMap { decoderAudioTrack(for: $0, in: tracks) } : nil
        return rememberedMovieAudio?.match(in: tracks, copyID: audioSourceID, decoderLocal: independent)
            ?? mapped ?? AudioLanguagePolicy.regionalTrack(preferredAudioLanguages, in: tracks)
            ?? (rememberedMovieAudio == nil ? transportAudioPreference(in: tracks) : nil)
    }
    /// Ordered ISO-639 subtitle languages to steer the engine's initial subtitle
    /// selection at load, the subtitle counterpart to `preferredAudioLanguages`.
    public var preferredSubtitleLanguages: [String] = []

    public init(
        item: MediaItem,
        streamURL: URL,
        externalAudioURL: URL? = nil,
        playSessionID: String? = nil,
        audioTracks: [MediaTrack] = [],
        subtitleTracks: [MediaTrack] = [],
        startPosition: TimeInterval = 0,
        isTranscoding: Bool = false,
        deliveryMode: PlaybackDiagnostics.PlaybackMode? = nil,
        sourceMetadata: MediaSourceMetadata? = nil,
        originalFileSource: PlaybackSource? = nil,
        localRemuxSource: LocalRemuxSourceDescriptor? = nil,
        scrubPreview: ScrubPreviewSource? = nil,
        sourceProvider: ProviderKind? = nil,
        serverName: String? = nil,
        sourceFileName: String? = nil
    ) {
        self.item = item
        self.playbackSource = nil
        self.streamURL = streamURL
        self.externalAudioURL = externalAudioURL
        self.playSessionID = playSessionID
        self.audioTracks = audioTracks
        self.subtitleTracks = subtitleTracks
        self.startPosition = startPosition
        self.isTranscoding = isTranscoding
        self.deliveryMode = deliveryMode ?? (isTranscoding ? .transcode : .directPlay)
        self.sourceMetadata = sourceMetadata
        self.originalFileSource = originalFileSource
        self.localRemuxSource = localRemuxSource
        self.scrubPreview = scrubPreview
        self.isManifestStream = isTranscoding || streamURL.pathExtension.lowercased() == "m3u8"
        self.sourceProvider = sourceProvider
        self.serverName = serverName
        self.sourceFileName = sourceFileName
    }

    public init(
        item: MediaItem,
        playbackSource: PlaybackSource,
        externalAudioURL: URL? = nil,
        playSessionID: String? = nil,
        audioTracks: [MediaTrack] = [],
        subtitleTracks: [MediaTrack] = [],
        startPosition: TimeInterval = 0,
        isTranscoding: Bool? = nil,
        deliveryMode: PlaybackDiagnostics.PlaybackMode = .directPlay,
        sourceMetadata: MediaSourceMetadata? = nil,
        originalFileSource: PlaybackSource? = nil,
        localRemuxSource: LocalRemuxSourceDescriptor? = nil,
        scrubPreview: ScrubPreviewSource? = nil,
        sourceProvider: ProviderKind? = nil,
        serverName: String? = nil,
        sourceFileName: String? = nil
    ) {
        self.item = item
        self.playbackSource = playbackSource
        self.streamURL = nil
        self.externalAudioURL = externalAudioURL
        self.playSessionID = playSessionID
        self.audioTracks = audioTracks
        self.subtitleTracks = subtitleTracks
        self.startPosition = startPosition
        self.isTranscoding = isTranscoding ?? (deliveryMode == .transcode)
        self.deliveryMode = deliveryMode
        self.sourceMetadata = sourceMetadata
        self.originalFileSource = originalFileSource
        self.localRemuxSource = localRemuxSource
        self.scrubPreview = scrubPreview
        self.isManifestStream = playbackSource.isManifestStream
        self.sourceProvider = sourceProvider
        self.serverName = serverName
        self.sourceFileName = sourceFileName
    }

    /// The provider's best original-file source for offline use. Older provider
    /// requests can still fall back to their local-remux original or a direct
    /// playback source while migrating to `originalFileSource`.
    public var downloadableOriginalSource: PlaybackSource? {
        if let originalFileSource {
            return originalFileSource
        }
        if let originalSource = localRemuxSource?.originalSource {
            return originalSource
        }
        switch playbackSource {
        case .authenticatedHTTP(let locator) where locator.deliveryMode == .directFile:
            return playbackSource
        case .networkFile:
            return playbackSource
        case .publicURL, .dlnaResource, .authenticatedHTTP, .networkDisc, .none:
            return nil
        }
    }

    /// Basename from either POSIX or Windows server paths. Darwin's
    /// `NSString.lastPathComponent` only recognizes `/`, so using it directly can
    /// expose a full `D:\Media\Movie.mkv` path in diagnostics.
    public static func sourceFileName(from path: String?) -> String? {
        guard let path else { return nil }
        let value = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        return value
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init)
    }
}

/// A point-in-time playback progress report.
public struct PlaybackProgress: Hashable, Sendable {
    public static let finishedThreshold: Double = 90

    public var reachedFinishedThreshold: Bool {
        guard let durationSeconds, durationSeconds.isFinite, durationSeconds > 0,
              positionSeconds.isFinite else { return false }
        return positionSeconds / durationSeconds * 100 >= Self.finishedThreshold
    }

    public var itemID: String
    public var playSessionID: String?
    public var positionSeconds: TimeInterval
    public var isPaused: Bool
    /// Total media duration in seconds when the player knows it, else `nil`.
    /// Plex/Jellyfin ignore this (their servers own progress percentages), but a
    /// local media share has no server, so it persists this alongside the resume
    /// position to render a Continue Watching progress bar (`position / duration`)
    /// — a bare position can't be turned into a percentage without it.
    public var durationSeconds: TimeInterval?
    /// Set only when `durationSeconds` was measured by the engine for this file revision.
    public var measuredFileRevision: String?

    public init(
        itemID: String,
        playSessionID: String?,
        positionSeconds: TimeInterval,
        isPaused: Bool,
        durationSeconds: TimeInterval? = nil,
        measuredFileRevision: String? = nil
    ) {
        self.itemID = itemID
        self.playSessionID = playSessionID
        self.positionSeconds = positionSeconds
        self.isPaused = isPaused
        self.durationSeconds = durationSeconds
        self.measuredFileRevision = measuredFileRevision
    }
}
