import Foundation

public enum SubtitleDeliverySource: Hashable, Sendable {
    case localFile(URL)
    case authenticatedHTTP(AuthenticatedHTTPPlaybackLocator)

    public var immediateURL: URL? {
        guard case .localFile(let url) = self else { return nil }
        return url
    }
}

public struct MediaTrack: Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case audio
        case subtitle
    }

    public var id: Int
    public var kind: Kind
    public var displayTitle: String
    public var sourceTitle: String?
    public var language: String?
    public var codec: String?
    public var profile: String?
    public var isDefault: Bool
    public var isForced: Bool
    public var channels: Int?
    public var isAtmos: Bool
    public var isDTSX: Bool
    public var isHearingImpaired: Bool
    public var isCommentary: Bool
    public var isVisualImpaired: Bool
    public var deliverySource: SubtitleDeliverySource?
    /// This index addresses a stream in the original file, not a provider inventory row, and is
    /// invalid for a server remux.
    public var originalSubtitleStreamIndex: Int?
    public var providerSubtitleID: String?
    /// Embedded text subtitles can lack a delivery source, so absence of a source is not
    /// evidence of a bitmap track.
    public var isImageBasedSubtitle: Bool
    public var isExternal: Bool
    public var discClipID: String?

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

    public static func isImageSubtitleCodec(_ codec: String?) -> Bool {
        guard let codec = codec?.lowercased(), !codec.isEmpty else { return false }
        if codec.contains("pgs") { return true }
        return ["dvdsub", "dvd_subtitle", "dvbsub", "dvb_subtitle", "vobsub", "xsub"].contains(codec)
    }

    /// Plozzigen identifies bitmaps by codec and leaves the routing flag false so PGS can
    /// auto-select. Use this property to decide whether two text tracks can stack.
    public var isBitmapSubtitle: Bool {
        isImageBasedSubtitle || MediaTrack.isImageSubtitleCodec(codec)
    }
}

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

public struct MediaSourceMetadata: Hashable, Sendable, Codable {
    public struct VideoStream: Hashable, Sendable, Codable {
        public var codec: String?
        /// AVPlayer can play audio with a black screen for HEVC tagged hev1 instead of
        /// hvc1.
        public var codecTag: String?
        public var profile: String?
        public var isInterlaced: Bool?
        public var width: Int?
        public var height: Int?
        public var displayAspectRatio: Double?
        /// AVPlayer cannot decode 10-bit H.264, even when it supports the codec at lower
        /// bit depths.
        public var bitDepth: Int?
        public var bitrate: Int?
        public var frameRate: Double?
        public var videoRange: String?
        public var videoRangeType: String?
        public var colorTransfer: String?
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
        public var codec: String?
        public var profile: String?
        public var channels: Int?
        public var channelLayout: String?
        public var sampleRate: Int?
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

    public var container: String?
    public var fileSizeBytes: Int64?
    public var fileName: String?
    public var sourceRevision: String?
    public var bitrate: Int?
    public var video: VideoStream?
    public var audio: AudioStream?
    public var subtitle: SubtitleStream?
    public var audioLanguages: [String]?
    public var declaredResolution: String?

    public init(
        container: String? = nil,
        fileSizeBytes: Int64? = nil,
        fileName: String? = nil,
        sourceRevision: String? = nil,
        bitrate: Int? = nil,
        video: VideoStream? = nil,
        audio: AudioStream? = nil,
        subtitle: SubtitleStream? = nil,
        audioLanguages: [String]? = nil,
        declaredResolution: String? = nil
    ) {
        self.container = container
        self.fileSizeBytes = fileSizeBytes
        self.fileName = fileName
        self.sourceRevision = sourceRevision
        self.bitrate = bitrate
        self.video = video
        self.audio = audio
        self.subtitle = subtitle
        self.audioLanguages = audioLanguages?.isEmpty == false ? audioLanguages : nil
        self.declaredResolution = declaredResolution
    }

    public var isEmpty: Bool {
        container == nil
            && fileSizeBytes == nil
            && fileName == nil
            && sourceRevision == nil
            && bitrate == nil
            && video == nil
            && audio == nil
            && subtitle == nil
            && audioLanguages?.isEmpty != false
            && declaredResolution == nil
    }
}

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

public struct PlaybackRequest: Hashable, Sendable {
    #if os(tvOS)
    package var hdmiAudioPassthrough: HDMIAudioPassthrough = .off
    #endif
    public var dolbyVisionProfile7: DolbyVisionProfile7Mode?
    public var supportsDolbyVisionConversion: Bool {
        !suppressOrdinaryWatchReporting && externalAudioURL == nil && discPlayback != .openMenu
    }
    public var videoUpscaling: PlaybackVideoUpscaling?
    public var discPlayback: DiscPlaybackBehavior = .playVideo
    public var discRegionOverride: UInt32? = nil
    public var discPlaylistOverride: Int? = nil
    public var usesUnidentifiedDiscTimeline: Bool { discPlayback == .openMenu || discPlaylistOverride != nil }
    public var serverDecision: PlaybackServerDecision?
    public var suppressOrdinaryWatchReporting: Bool = false
    /// Falling back to the original file or a local remux bypasses the selected mobile
    /// streaming constraints.
    public var streamingOptions: StreamingPlaybackOptions?
    public var streamingSessionID: String?
    public var negotiatedStreamingVideoCodec: DirectPlayVideoCodec?
    public var item: MediaItem
    public var playbackSource: PlaybackSource?
    public var originalFileSource: PlaybackSource?
    public var streamURL: URL?
    /// Only Plozzigen can combine separate video and audio URLs; routing this request elsewhere
    /// leaves the video silent.
    public var externalAudioURL: URL?
    public var playSessionID: String?
    public var audioTracks: [MediaTrack]
    public var subtitleTracks: [MediaTrack]
    /// External subtitle URLs can carry temporary server grants. Never log or persist them.
    public var externalSubtitleURLs: [URL] = []
    public var externalSubtitleLocators: [NetworkFileLocator] = []
    public var chapters: [MediaChapter] = []
    public var burnedInSubtitleTrackID: Int?
    public var startPosition: TimeInterval
    public var isTranscoding: Bool
    public var deliveryMode: PlaybackDiagnostics.PlaybackMode
    public var sourceMetadata: MediaSourceMetadata?
    public var localRemuxSource: LocalRemuxSourceDescriptor?
    public var scrubPreview: ScrubPreviewSource?
    /// A server transcode can still use original keyframes for previews without allowing
    /// playback to fall back to the original file.
    public var scrubStillSource: PlaybackSource?
    public var isManifestStream: Bool
    public var sourceProvider: ProviderKind?
    public var serverName: String?
    public var sourceFileName: String?
    public var preferredAudioLanguages: [String] = []
    public var audioSourceID: String?
    public var rememberedMovieAudio: RememberedMovieAudio?
    public var rememberedSeriesAudio: RememberedSeriesAudio?
    public var preferredAudioTrackID: Int?
    public var compatibleAudioTrackID: Int?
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

    /// Darwin's lastPathComponent recognizes only forward slashes, so using it alone can expose
    /// a full Windows path in diagnostics.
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
    public var durationSeconds: TimeInterval?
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
