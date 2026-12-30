import Foundation

public struct PlaybackDiagnostics: Equatable, Sendable {
    public enum PlaybackMode: String, Sendable {
        case directPlay
        case remux
        case plozzigen
        case transcode
        case unknown

        public var displayName: LocalizedStringResource {
            switch self {
            case .directPlay, .plozzigen: return "Direct Play"
            case .remux: return "Remux (server, lossless)"
            case .transcode: return "Transcode (server)"
            case .unknown: return "Unknown"
            }
        }
    }

    public enum HDRFormat: String, Sendable {
        case sdr
        case hlg
        case hdr10
        case hdr10Plus
        case dolbyVision
        case unknown

        public var displayName: String {  // l10n:content — brand/format names (HDR/HLG/PQ/Dolby Vision), never translated
            switch self {
            case .sdr: return "SDR"
            case .hlg: return "HDR (HLG)"
            case .hdr10: return "HDR10 (PQ)"
            case .hdr10Plus: return "HDR10+"
            case .dolbyVision: return "Dolby Vision"
            case .unknown: return "Unknown"
            }
        }

        public var shortName: String? {  // l10n:content — brand/format names, never translated
            switch self {
            case .sdr: return "SDR"
            case .hlg: return "HLG"
            case .hdr10: return "HDR10"
            case .hdr10Plus: return "HDR10+"
            case .dolbyVision: return "Dolby Vision"
            case .unknown: return nil
            }
        }
    }

    public struct VideoResolution: Equatable, Sendable {
        public var width: Int
        public var height: Int

        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }

        public var displayString: String { "\(width)×\(height)" }

        public var qualityLabel: String? {
            guard let lines = PlaybackDiagnostics.effectiveResolutionLines(width: width, height: height) else {
                return nil
            }
            switch lines {
            case 4320...: return "8K"
            case 2160..<4320: return "4K"
            case 1440..<2160: return "1440p"
            case 1080..<1440: return "1080p"
            case 720..<1080: return "720p"
            case 480..<720: return "480p"
            case 1..<480: return "SD"
            default: return nil
            }
        }
    }

    public enum ThermalLevel: Int, Equatable, Sendable, CaseIterable {
        case nominal
        case fair
        case serious
        case critical

        public var displayName: LocalizedStringResource {
            switch self {
            case .nominal: return "Nominal"
            case .fair: return "Fair"
            case .serious: return "Serious (throttling)"
            case .critical: return "Critical (throttling)"
            }
        }
    }

    public struct AudioOutput: Equatable, Sendable {
        public enum Label: Equatable, Sendable {
            case localized(LocalizedStringResource)
            case format(String)
        }

        public var renderingMode: Label?
        public var connections: [Label]

        public init(renderingMode: Label? = nil, connections: [Label] = []) {
            self.renderingMode = renderingMode
            self.connections = connections
        }
    }

    public var resolution: VideoResolution?
    public var originalSource: MediaSourceMetadata?
    public var indicatedBitrate: Double?
    public var observedBitrate: Double?
    public var transferredBytes: Int64?
    public var engineStatistics: EnginePlaybackStatistics?
    public var audioDelivery: EngineAudioDelivery?
    public var hdmiPassthroughActive: Bool?
    public var audioSourceQuality: LocalizedStringResource?
    public var videoCodec: String?
    public var videoProfile: String?
    public var videoBitrate: Double?
    public var audioCodec: String?
    public var audioProfile: String?
    public var audioChannels: Int?
    public var audioChannelLayout: String?
    public var audioSampleRate: Int?
    public var audioBitrate: Double?
    public var audioOutputDescription: LocalizedStringResource?
    public var audioPipelineDescription: String?
    public var audioOutput: AudioOutput?
    public var subtitleDescription: String?
    public var container: String?
    public var mode: PlaybackMode
    public var hdr: HDRFormat
    public var engineName: String?
    public var bufferedSecondsAhead: Double?
    public var engineBufferedSecondsAhead: Double?
    public var sessionCache: EngineSessionCache?
    public var stallCount: Int?
    public var droppedVideoFrames: Int?
    public var frameRate: Double?
    public var observedFps: Double?
    public var deviceModel: String?
    public var deviceMemoryBytes: Int64?
    public var freeDiskBytes: Int64?
    public var totalDiskBytes: Int64?
    public var memoryFootprintBytes: Int64?
    public var thermalState: ThermalLevel?
    public var liveViewModels: Int?
    public var liveNativeEngines: Int?
    public var sourceProvider: ProviderKind?
    public var serverName: String?
    public var sourceFileName: String?
    public var sourceFileSizeBytes: Int64?
    public var videoCodecTag: String?
    public var videoBitDepth: Int?
    public var dolbyVisionProfile: Int?
    public var colorTransfer: String?
    public var videoRangeType: String?
    public var streamTransport: StreamTransportFacts?
    public var durationSeconds: Double?
    public var positionSeconds: Double?
    public var seekableStartSeconds: Double?
    public var seekableEndSeconds: Double?
    public var playbackState: String?
    public var liveStream: LiveStreamFacts?

    public init(
        resolution: VideoResolution? = nil,
        indicatedBitrate: Double? = nil,
        observedBitrate: Double? = nil,
        videoCodec: String? = nil,
        videoProfile: String? = nil,
        videoBitrate: Double? = nil,
        audioCodec: String? = nil,
        audioProfile: String? = nil,
        audioChannels: Int? = nil,
        audioChannelLayout: String? = nil,
        audioSampleRate: Int? = nil,
        audioBitrate: Double? = nil,
        audioOutputDescription: LocalizedStringResource? = nil,
        audioPipelineDescription: String? = nil,
        audioOutput: AudioOutput? = nil,
        subtitleDescription: String? = nil,
        container: String? = nil,
        mode: PlaybackMode = .unknown,
        hdr: HDRFormat = .unknown,
        engineName: String? = nil,
        bufferedSecondsAhead: Double? = nil,
        engineBufferedSecondsAhead: Double? = nil,
        sessionCache: EngineSessionCache? = nil,
        stallCount: Int? = nil,
        droppedVideoFrames: Int? = nil,
        frameRate: Double? = nil,
        observedFps: Double? = nil,
        deviceModel: String? = nil,
        deviceMemoryBytes: Int64? = nil,
        freeDiskBytes: Int64? = nil,
        totalDiskBytes: Int64? = nil,
        memoryFootprintBytes: Int64? = nil,
        thermalState: ThermalLevel? = nil,
        liveViewModels: Int? = nil,
        liveNativeEngines: Int? = nil,
        sourceProvider: ProviderKind? = nil,
        sourceFileName: String? = nil,
        sourceFileSizeBytes: Int64? = nil,
        videoCodecTag: String? = nil,
        videoBitDepth: Int? = nil,
        dolbyVisionProfile: Int? = nil,
        colorTransfer: String? = nil,
        videoRangeType: String? = nil,
        streamTransport: StreamTransportFacts? = nil,
        durationSeconds: Double? = nil,
        positionSeconds: Double? = nil,
        seekableStartSeconds: Double? = nil,
        seekableEndSeconds: Double? = nil,
        playbackState: String? = nil
    ) {
        self.resolution = resolution
        self.indicatedBitrate = indicatedBitrate
        self.observedBitrate = observedBitrate
        self.videoCodec = videoCodec
        self.videoProfile = videoProfile
        self.videoBitrate = videoBitrate
        self.audioCodec = audioCodec
        self.audioProfile = audioProfile
        self.audioChannels = audioChannels
        self.audioChannelLayout = audioChannelLayout
        self.audioSampleRate = audioSampleRate
        self.audioBitrate = audioBitrate
        self.audioOutputDescription = audioOutputDescription
        self.audioPipelineDescription = audioPipelineDescription
        self.audioOutput = audioOutput
        self.subtitleDescription = subtitleDescription
        self.container = container
        self.mode = mode
        self.hdr = hdr
        self.engineName = engineName
        self.bufferedSecondsAhead = bufferedSecondsAhead
        self.engineBufferedSecondsAhead = engineBufferedSecondsAhead
        self.sessionCache = sessionCache
        self.stallCount = stallCount
        self.droppedVideoFrames = droppedVideoFrames
        self.frameRate = frameRate
        self.observedFps = observedFps
        self.deviceModel = deviceModel
        self.deviceMemoryBytes = deviceMemoryBytes
        self.freeDiskBytes = freeDiskBytes
        self.totalDiskBytes = totalDiskBytes
        self.memoryFootprintBytes = memoryFootprintBytes
        self.thermalState = thermalState
        self.liveViewModels = liveViewModels
        self.liveNativeEngines = liveNativeEngines
        self.sourceProvider = sourceProvider
        self.sourceFileName = sourceFileName
        self.sourceFileSizeBytes = sourceFileSizeBytes
        self.videoCodecTag = videoCodecTag
        self.videoBitDepth = videoBitDepth
        self.dolbyVisionProfile = dolbyVisionProfile
        self.colorTransfer = colorTransfer
        self.videoRangeType = videoRangeType
        self.streamTransport = streamTransport
        self.durationSeconds = durationSeconds
        self.positionSeconds = positionSeconds
        self.seekableStartSeconds = seekableStartSeconds
        self.seekableEndSeconds = seekableEndSeconds
        self.playbackState = playbackState
    }
}

// MARK: - Classification (pure, unit-tested)

public extension PlaybackDiagnostics {
    /// Plex and Jellyfin label a cropped 1920×804 film as 1080p; using height alone
    /// misclassifies it as 720p.
    static func effectiveResolutionLines(width: Int?, height: Int?) -> Int? {
        let heightLines = (height ?? 0) > 0 ? (height ?? 0) : 0
        let widthLines = (width ?? 0) > 0 ? ((width ?? 0) * 9) / 16 : 0
        let lines = max(heightLines, widthLines)
        return lines > 0 ? lines : nil
    }

    static func classifyHDR(videoCodec: String?, transferFunction: String?) -> HDRFormat {
        let codec = (videoCodec ?? "").lowercased()
        if codec.contains("dvh1") || codec.contains("dvhe") || codec.contains("dav1") || codec.contains("dvav") {
            return .dolbyVision
        }

        guard let raw = transferFunction?.uppercased(), !raw.isEmpty else {
            return .sdr
        }
        if raw.contains("2084") || raw.contains("PQ") {
            return .hdr10
        }
        if raw.contains("HLG") || raw.contains("2100_HLG") {
            return .hlg
        }
        return .sdr
    }

    static func classifyHDR(
        videoRange: String?,
        videoRangeType: String?,
        colorTransfer: String? = nil,
        isDolbyVision: Bool = false
    ) -> HDRFormat {
        let type = (videoRangeType ?? "").uppercased()
        let range = (videoRange ?? "").uppercased()
        let transfer = (colorTransfer ?? "").uppercased()

        if isDolbyVision || type.contains("DOVI") || type.contains("DOLBY") || range.contains("DOVI") {
            return .dolbyVision
        }
        if type.contains("HDR10PLUS") || type.contains("HDR10+")
            || range.contains("HDR10PLUS") || range.contains("HDR10+") {
            return .hdr10Plus
        }
        if type.contains("HLG") || transfer.contains("ARIB") || transfer.contains("B67") || transfer.contains("HLG") {
            return .hlg
        }
        if type.contains("HDR") || transfer.contains("2084") || transfer.contains("PQ") {
            return .hdr10
        }
        if range.contains("HDR") {
            return .hdr10
        }
        if range.isEmpty && type.isEmpty && transfer.isEmpty {
            return .unknown
        }
        return .sdr
    }

    static func friendlyContainerName(_ container: String?) -> String? {  // l10n:content — container/format brand names (Matroska, Windows Media, ...), never translated
        guard let raw = container?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "mkv": return "Matroska"
        case "webm": return "WebM"
        case "mp4", "m4v": return "MP4"
        case "mov", "qt": return "QuickTime"
        case "ts", "mpegts", "m2ts", "mts": return "MPEG-TS"
        case "m3u8", "hls": return "HLS"
        case "avi": return "AVI"
        case "wmv", "asf": return "Windows Media"
        case "flv": return "Flash Video"
        case "ogv", "ogg": return "Ogg"
        case "3gp": return "3GP"
        default: return raw.uppercased()
        }
    }

    static func containerLabel(_ container: String?) -> String? {
        guard let raw = container?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let friendly = friendlyContainerName(raw) ?? raw.uppercased()
        let token = raw.uppercased()
        if friendly.uppercased() == token { return friendly }
        return "\(friendly) (\(token))"
    }

    static public func friendlyAudioName(codec: String?, profile: String?) -> String? {  // l10n:content — audio codec/spatial-format brand names (Dolby Atmos, DTS:X, ...), never translated
        if let profile = profile?.trimmingCharacters(in: .whitespaces), !profile.isEmpty {
            let lower = profile.lowercased()
            if lower.contains("atmos")
                || (friendlyCodecName(codec) == "Dolby Digital+"
                    && lower.split(whereSeparator: { !$0.isLetter }).contains("joc")) {
                return "Dolby Atmos"
            }
            if lower.contains("dts:x") || lower.contains("dts-x") || lower.contains("dts x")
                || lower.contains("dtsx") { return "DTS:X" }
            if lower.contains("truehd") { return "Dolby TrueHD" }
        }
        let name = friendlyCodecName(codec)
        return dtsCarrier(name: name, profile: profile) ?? name
    }

    internal static func dtsCarrier(name: String?, profile: String?) -> String? { // l10n:content — encoded DTS format names
        let profile = (profile ?? "").lowercased()
        let words = profile.split { !$0.isLetter && !$0.isNumber }
        guard name == "DTS" || name == "DTS-HD" || name == "DTS-HD MA"
            || (name == nil && profile.contains("dts-hd")) else { return nil }
        if name == "DTS-HD MA" || words.contains("ma") || profile.contains("master audio") {
            return "DTS-HD MA"
        }
        if words.contains("hd") || words.contains("hra") || profile.contains("high resolution") {
            return "DTS-HD"
        }
        return name
    }

    static func audioOutputDescription(
        codec: String?,
        profile: String?,
        channels: Int?,
        capabilities: MediaCapabilities,
        mode: PlaybackMode = .unknown
    ) -> LocalizedStringResource? {
        // Source codec and channel count cannot reveal which audio bridge or encoder
        // fallback Plozzigen is actually running.
        guard mode != .plozzigen else { return nil }
        let token = (codec ?? "").lowercased().replacingOccurrences(of: "_", with: "-")
        let profileText = (profile ?? "").lowercased()
        let isAtmos = profileText.contains("atmos")
        switch token {
        case "eac3", "ec3", "ec-3", "e-ac-3":
            if isAtmos {
                return capabilities.supportsAtmos
                    ? "E-AC-3 JOC Atmos passthrough expected"
                    : "Atmos present; route may fall back to \(channelDescription(layout: nil, channels: channels) ?? "channel-bed audio")"
            }
            return "E-AC-3 passthrough"
        case "ac3", "ac-3":
            return "AC-3 passthrough"
        case "truehd", "mlp":
            return isAtmos ? "TrueHD Atmos is not AVPlayer-compatible" : "TrueHD is not AVPlayer-compatible"
        case "dts", "dca":
            return capabilities.supportsDTSPassthrough ? "DTS passthrough" : "DTS requires AetherEngine decode or a passthrough route"
        case "dts-hd", "dtshd", "dca-ma":
            return capabilities.supportsDTSPassthrough ? "DTS-HD passthrough" : "DTS-HD requires AetherEngine decode or a passthrough route"
        case "aac", "mp4a", "alac", "mp3", "flac", "pcm", "lpcm":
            return "Decoded by Apple TV"
        default:
            return token.isEmpty ? nil : nil
        }
    }

    static func channelDescription(layout: String?, channels: Int?) -> String? {
        if let layout = layout?.trimmingCharacters(in: .whitespaces), !layout.isEmpty {
            let core = layout.split(separator: "(").first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? layout
            switch core.lowercased() {
            case "mono": return "Mono"
            case "stereo": return "Stereo"
            default: return core
            }
        }
        guard let channels, channels > 0 else { return nil }
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        default: return "\(channels)ch"
        }
    }

    static func friendlyCodecName(_ fourCC: String?) -> String? {  // l10n:content — codec brand/format names (H.264, HEVC, Dolby Vision, AV1, ...), never translated
        guard let raw = fourCC?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "avc1", "h264", "x264": return "H.264"
        case "hvc1", "hev1", "h265", "hevc", "x265": return "HEVC"
        case "dvh1", "dvhe", "dvav", "dvav1": return "Dolby Vision"
        case "av01", "dav1", "av1": return "AV1"
        case "vp09", "vp9": return "VP9"
        case "vp08", "vp8": return "VP8"
        case "vc1", "vc-1", "wvc1": return "VC-1"
        case "mpeg2video", "mp2v", "mpeg2": return "MPEG-2"
        case "mp4v", "mpeg4", "msmpeg4", "msmpeg4v3", "divx", "xvid": return "MPEG-4"
        case "mp4a", "aac", "aac ", "aac_latm": return "AAC"
        case "ac-3", "ac3": return "Dolby Digital"
        case "ec-3", "eac3", "ec3": return "Dolby Digital+"
        case "truehd", "mlp": return "Dolby TrueHD"
        case "dtsc", "dts", "dtsh", "dca": return "DTS"
        case "dts-hd", "dtshd", "dts-hd hra", "dts-hd high resolution audio": return "DTS-HD"
        case "dca-ma", "dts-hd ma", "dts-hd master audio": return "DTS-HD MA"
        case "alac": return "ALAC"
        case "opus": return "Opus"
        case "flac": return "FLAC"
        case "vorbis": return "Vorbis"
        case "mp3", ".mp3", "mp3float": return "MP3"
        case "mp2", "mp2float": return "MP2"
        case "pcm", "lpcm", "pcm_s16le", "pcm_s24le", "pcm_bluray": return "PCM"
        case "subrip", "srt": return "SubRip"
        case "ass", "ssa": return "ASS/SSA"
        case "pgssub", "pgs", "hdmv_pgs_subtitle": return "PGS"
        case "dvdsub", "dvd_subtitle": return "DVD Subtitle"
        case "dvbsub", "dvb_subtitle": return "DVB Subtitle"
        case "vtt", "webvtt": return "WebVTT"
        case "mov_text", "tx3g": return "Timed Text"
        default: return raw.uppercased()
        }
    }
}

// MARK: - Formatting (pure, unit-tested)

public extension PlaybackDiagnostics {
    static let placeholder = "—"

    static func formatBitrate(_ bitsPerSecond: Double?) -> String {
        guard let bps = bitsPerSecond, bps > 0 else { return placeholder }
        if bps >= 1_000_000 {
            return String(format: "%.1f Mbps", bps / 1_000_000)
        }
        if bps >= 1_000 {
            return String(format: "%.0f Kbps", bps / 1_000)
        }
        return String(format: "%.0f bps", bps)
    }

    static func formatBuffer(_ seconds: Double?) -> String {
        guard let seconds, seconds >= 0, seconds.isFinite else { return placeholder }
        return String(format: "%.1fs", seconds)
    }

    static func formatFrameRate(_ fps: Double?) -> String {
        guard let fps, fps > 0, fps.isFinite else { return placeholder }
        return String(format: "%.2f fps", fps)
    }

    static func formatTimecode(_ seconds: Double?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return placeholder }
        let total = Int(seconds.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%d:%02d", minutes, secs)
    }

    public struct SeekWindowFacts: Equatable, Sendable {
        public let window: String
        public let totalDuration: String?
        public let coversWholeTimeline: Bool
        public let trailingWindowSeconds: Double?
    }

    static func seekWindowFacts(start: Double?, end: Double?, duration: Double?) -> SeekWindowFacts? {
        guard let start, let end, start.isFinite, end.isFinite, end >= start else {
            return nil
        }
        let window = "\(formatTimecode(start))–\(formatTimecode(end))"
        guard let duration, duration.isFinite, duration > 0 else {
            return SeekWindowFacts(window: window, totalDuration: nil, coversWholeTimeline: true, trailingWindowSeconds: nil)
        }
        let coversWholeTimeline = end >= duration - 5 && start <= 5
        return SeekWindowFacts(
            window: window,
            totalDuration: formatTimecode(duration),
            coversWholeTimeline: coversWholeTimeline,
            trailingWindowSeconds: coversWholeTimeline ? nil : max(0, end - start)
        )
    }

    public struct BufferStatusFacts: Equatable, Sendable {
        public let status: LocalizedStringResource?
        public let secondsAhead: String?
    }

    public struct DiskSpaceFacts: Equatable, Sendable {
        public let freeText: String
        public let totalText: String?
    }

    static func transferFunctionLabel(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let value = raw.lowercased()
        if value.contains("2084") || value == "pq" || value.contains("st2084") {
            return "PQ (ST 2084)"
        }
        if value.contains("b67") || value.contains("hlg") || value.contains("arib") {
            return "HLG"
        }
        if value.contains("2020") { return "BT.2020" }
        if value.contains("709") { return "BT.709" }
        if value.contains("601") { return "BT.601" }
        return raw
    }

    static func colorDescription(bitDepth: Int?, transfer: String?, rangeType: String?) -> String? {
        let depth = bitDepth.flatMap { $0 > 0 ? "\($0)-bit" : nil }
        let trc = transferFunctionLabel(transfer)
        let range: String? = {
            guard let raw = rangeType?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
            return raw.uppercased()
        }()
        let parts = [depth, trc, range].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Stream query strings can contain authentication tokens and must stay out of the overlay.
    public struct StreamTransportFacts: Equatable, Sendable {
        public let isLocal: Bool
        public let hostAndPort: String?
        public let container: String?
        public let scheme: String?
    }

    static func streamTransportFacts(url: URL?) -> StreamTransportFacts? {
        guard let url else { return nil }
        let host = (url.host ?? "").lowercased()
        let scheme = (url.scheme ?? "").uppercased()
        let container = streamContainerLabel(for: url)
        let isLocal = host == "127.0.0.1" || host == "localhost" || host == "::1"
        if isLocal {
            let port = url.port.map { ":\($0)" } ?? ""
            return StreamTransportFacts(
                isLocal: true,
                hostAndPort: "\(host)\(port)",
                container: container,
                scheme: scheme.isEmpty ? nil : scheme
            )
        }
        if host.isEmpty {
            guard container != nil || !scheme.isEmpty else { return nil }
            return StreamTransportFacts(isLocal: false, hostAndPort: nil, container: container, scheme: scheme.isEmpty ? nil : scheme)
        }
        return StreamTransportFacts(isLocal: false, hostAndPort: host, container: container, scheme: scheme.isEmpty ? nil : scheme)
    }

    static func streamContainerLabel(for url: URL) -> String? {
        switch url.pathExtension.lowercased() {
        case "m3u8": return "HLS"
        case "mpd": return "DASH"
        case "mp4", "m4v", "mov": return "fMP4/MP4"
        case "mkv": return "MKV"
        case "ts": return "MPEG-TS"
        default: return nil
        }
    }

    static func formatResolution(_ resolution: VideoResolution?) -> String {
        guard let resolution, resolution.width > 0, resolution.height > 0 else { return placeholder }
        if let label = resolution.qualityLabel {
            return "\(resolution.displayString) (\(label))"
        }
        return resolution.displayString
    }

    static func formatSampleRate(_ hz: Int?) -> String? {
        guard let hz, hz > 0 else { return nil }
        let khz = Double(hz) / 1000
        if khz == khz.rounded() {
            return String(format: "%.0f kHz", khz)
        }
        return String(format: "%.1f kHz", khz)
    }

    static func formatBytes(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        let gib = Double(bytes) / 1_073_741_824
        if gib >= 1 {
            return String(format: "%.2f GB", gib)
        }
        let mib = Double(bytes) / 1_048_576
        return String(format: "%.0f MB", mib)
    }

    static func bufferStatus(seconds: Double?) -> LocalizedStringResource? {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return nil }
        switch seconds {
        case ..<2: return "Buffering"
        case 2..<8: return "Low"
        default: return "Healthy"
        }
    }

    static func languageDisplayName(_ code: String?) -> String? {
        guard let raw = code?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        let identifier = String(raw.prefix(while: { $0 != "-" && $0 != "_" }))
        if let name = Locale(identifier: "en_US").localizedString(forLanguageCode: identifier),
           !name.isEmpty, name.lowercased() != identifier.lowercased() {
            return name
        }
        return raw
    }

    static func joinParts(_ parts: [String?]) -> String {
        let kept = parts.compactMap { part -> String? in
            guard let part = part?.trimmingCharacters(in: .whitespaces), !part.isEmpty else { return nil }
            return part
        }
        return kept.isEmpty ? placeholder : kept.joined(separator: " · ")
    }

    // MARK: Instance convenience (used by the overlay)

    var resolutionText: String { Self.formatResolution(resolution) }
    var resolutionWithQualityText: String {
        guard let resolution, resolution.width > 0, resolution.height > 0 else { return Self.placeholder }
        if let label = resolution.qualityLabel {
            return "\(resolution.displayString) (\(label))"
        }
        return resolution.displayString
    }
    var indicatedBitrateText: String { Self.formatBitrate(indicatedBitrate) }
    var observedBitrateText: String { Self.formatBitrate(observedBitrate) }
    var bufferText: String { Self.formatBuffer(bufferedSecondsAhead) }
    var frameRateText: String { Self.formatFrameRate(frameRate) }
    var hdrText: String { hdr == .unknown ? Self.placeholder : hdr.displayName }
    var videoCodecText: String { videoCodec ?? Self.placeholder }
    var audioCodecText: String { audioCodec ?? Self.placeholder }
    var hdmiPassthroughDescription: LocalizedStringResource? {
        guard mode == .plozzigen, let hdmiPassthroughActive, let audioDelivery,
              audioDelivery != .noAudioInSource, audioDelivery != .droppedNoPipeline else { return nil }
        return hdmiPassthroughActive ? "Active" : "Inactive"
    }

    static func sourceQuality(for track: MediaSourceMetadata.AudioStream) -> LocalizedStringResource? {
        guard let codec = track.codec?.lowercased(), !codec.isEmpty else { return nil }
        switch codec {
        case "truehd", "mlp", "alac", "flac", "pcm", "lpcm", "dts-hd ma", "dca-ma":
            return "Lossless"
        case "ac3", "ac-3", "eac3", "e-ac-3", "ec-3", "aac", "mp3", "mp2", "opus", "vorbis":
            return "Lossy"
        case "dca", "dts", "dts-hd", "dtshd":
            let profile = track.profile?.lowercased() ?? ""
            if profile.contains("dts-hd ma") || profile == "ma" || profile.hasPrefix("ma +") {
                return "Lossless"
            }
            if ["dts", "dts core", "dts-es", "dts 96/24", "dts express", "dts-hd hra", "hra"].contains(profile) {
                return "Lossy"
            }
            return "Unknown"
        default:
            return codec.hasPrefix("pcm_s") || codec.hasPrefix("pcm_f") ? "Lossless" : "Unknown"
        }
    }

    var audioDeliveryDescription: LocalizedStringResource? {
        guard let delivery = audioDelivery else { return nil }
        switch delivery {
        case .noAudioInSource:
            return .init("playback.diagnostics.audioDelivery.noAudio", defaultValue: "No audio in source",
                         comment: "Playback diagnostics: the media contains no audio stream, not an engine failure.")
        case .streamCopy:
            return .init("playback.diagnostics.audioDelivery.streamCopy", defaultValue: "Stream copy",
                         comment: "Playback diagnostics: the engine delivers compressed audio unchanged to the renderer. Does not claim receiver passthrough.")
        case .bridged:
            return .init("playback.diagnostics.audioDelivery.bridged", defaultValue: "Converted",
                         comment: "Playback diagnostics: the engine decodes and re-encodes audio for playback. Does not specify whether conversion is lossless.")
        case .decoded:
            return .init("playback.diagnostics.audioDelivery.decoded", defaultValue: "Decoded to PCM",
                         comment: "Playback diagnostics: the engine decodes audio to PCM and renders it itself.")
        case .droppedNoPipeline:
            return .init("playback.diagnostics.audioDelivery.dropped", defaultValue: "Audio dropped",
                         comment: "Playback diagnostics: the source has audio but the engine could not deliver it; video plays silently. Distinct from a source with no audio.")
        case .playerManaged:
            return .init("playback.diagnostics.audioDelivery.playerManaged", defaultValue: "Player-managed",
                         comment: "Playback diagnostics: AVFoundation manages audio; the engine does not classify its conversion or output.")
        }
    }

    var showsStreamCopyProcessing: Bool {
        guard mode == .plozzigen, let pipeline = audioPipelineDescription else { return false }
        return pipeline.hasPrefix("Stream-copy (") && pipeline.hasSuffix(")") && pipeline.count > "Stream-copy ()".count
    }

    var audioEncodingDescription: LocalizedStringResource? {
        guard mode == .plozzigen, let pipeline = audioPipelineDescription else { return nil }
        if showsStreamCopyProcessing { return "No re-encoding" }
        let parts = pipeline.components(separatedBy: " → ")
        guard parts.count == 2, !parts[0].isEmpty else { return nil }
        switch parts[1] {
        case "FLAC bridge", "FLAC bridge (timestamp correction)":
            return "Lossless encoding"
        case "EAC3 bridge", "EAC3 bridge (timestamp correction)":
            return "Lossy encoding"
        case let output where output.hasPrefix("APAC "):
            return "Lossy encoding"
        case let output where output.hasPrefix("PCM ")
            && SpatialAudioLayout(rawValue: String(output.dropFirst(4))) != nil:
            return "Rendered to PCM"
        case "renderer (compressed)" where parts[0] == "EAC3 Atmos":
            return "No re-encoding"
        case "CoreAudio" where parts[0].hasPrefix("libavcodec "):
            return "Decoded to PCM"
        default:
            return nil
        }
    }
    var droppedFramesText: String { droppedVideoFrames.map(String.init) ?? Self.placeholder }
    var observedFpsText: String { observedFps.map { String(format: "%.0f fps", $0) } ?? Self.placeholder }

    var containerText: String { Self.containerLabel(container) ?? Self.placeholder }

    var videoLineText: String {
        let resText: String? = {
            guard let resolution, resolution.width > 0, resolution.height > 0 else { return nil }
            return resolution.displayString
        }()
        return Self.joinParts([
            videoCodec,
            hdr.shortName,
            resText,
            videoBitrate.flatMap { $0 > 0 ? Self.formatBitrate($0) : nil },
            frameRate.flatMap { $0 > 0 ? Self.formatFrameRate($0) : nil }
        ])
    }

    var audioLineText: String {
        Self.joinParts([
            audioCodec,
            Self.formatSampleRate(audioSampleRate),
            Self.channelDescription(layout: audioChannelLayout, channels: audioChannels),
            audioBitrate.flatMap { $0 > 0 ? Self.formatBitrate($0) : nil }
        ])
    }

    var audioChannelsText: String {
        Self.channelDescription(layout: audioChannelLayout, channels: audioChannels) ?? Self.placeholder
    }

    var audioSampleRateText: String {
        Self.formatSampleRate(audioSampleRate) ?? Self.placeholder
    }

    var audioBitrateText: String {
        guard let br = audioBitrate, br > 0 else { return Self.placeholder }
        return Self.formatBitrate(br)
    }

    var sourceProviderText: String { sourceProvider?.displayName ?? Self.placeholder }

    var videoCodecTagText: String {  // l10n:content — developer-facing diagnostic annotation (AVPlayer/hvc1 compatibility caveat)
        guard let tag = videoCodecTag?.trimmingCharacters(in: .whitespaces), !tag.isEmpty else {
            return Self.placeholder
        }
        if tag.lowercased() == "hev1" {
            return "\(tag) (AVPlayer needs hvc1 — black-screen risk)"
        }
        return tag
    }

    var colorText: String {
        Self.colorDescription(bitDepth: videoBitDepth, transfer: colorTransfer, rangeType: videoRangeType)
            ?? Self.placeholder
    }

    var videoFormatText: String {
        let format = [hdr.shortName, dolbyVisionProfile.map { "P\($0)" }]
            .compactMap { $0 }.joined(separator: " ")
        return Self.joinParts([
            format.isEmpty ? nil : format,
            colorText == Self.placeholder ? nil : colorText
        ])
    }

    var sourceFileNameText: String {
        guard let value = sourceFileName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return Self.placeholder }
        return value
    }

    var sourceFileSizeText: String {
        MediaFileSizeFormatter.string(fromByteCount: sourceFileSizeBytes) ?? Self.placeholder
    }

    var positionText: String {
        guard positionSeconds != nil || durationSeconds != nil else { return Self.placeholder }
        return "\(Self.formatTimecode(positionSeconds)) / \(Self.formatTimecode(durationSeconds))"
    }

    var seekWindowFacts: SeekWindowFacts? {
        Self.seekWindowFacts(start: seekableStartSeconds, end: seekableEndSeconds, duration: durationSeconds)
    }

    var playbackStateText: String { playbackState ?? Self.placeholder }

    var subtitleText: String { subtitleDescription ?? Self.placeholder }

    var bufferStatusFacts: BufferStatusFacts {
        let status = Self.bufferStatus(seconds: bufferedSecondsAhead)
        guard let seconds = bufferedSecondsAhead, seconds.isFinite, seconds >= 0 else {
            return BufferStatusFacts(status: status, secondsAhead: nil)
        }
        return BufferStatusFacts(status: status, secondsAhead: Self.formatBuffer(seconds))
    }

    var deviceText: String {
        Self.joinParts([deviceModel, Self.formatBytes(deviceMemoryBytes)])
    }

    var diskSpaceFacts: DiskSpaceFacts? {
        guard let free = Self.formatBytes(freeDiskBytes) else { return nil }
        return DiskSpaceFacts(freeText: free, totalText: Self.formatBytes(totalDiskBytes))
    }

    var memoryText: String {
        Self.formatBytes(memoryFootprintBytes) ?? Self.placeholder
    }

    var thermalResource: LocalizedStringResource? {
        thermalState?.displayName
    }

    var liveInstancesText: String {  // l10n:content — developer-facing diagnostic (leak-detection instrumentation, not meant for translation)
        guard liveViewModels != nil || liveNativeEngines != nil else {
            return Self.placeholder
        }
        return "Players \(liveViewModels ?? 0) · Native engines \(liveNativeEngines ?? 0)"
    }
}

// MARK: - Building from provider source facts (pure, unit-tested)

public extension PlaybackDiagnostics {
    static func base(
        from metadata: MediaSourceMetadata?,
        mode: PlaybackMode,
        capabilities: MediaCapabilities = .default,
        sourceProvider: ProviderKind? = nil,
        serverName: String? = nil
    ) -> PlaybackDiagnostics {
        var d = PlaybackDiagnostics(mode: mode)
        d.sourceProvider = sourceProvider
        d.serverName = serverName
        guard let metadata else { return d }

        d.container = metadata.container
        d.sourceFileSizeBytes = metadata.fileSizeBytes

        if let v = metadata.video {
            d.videoCodec = friendlyCodecName(v.codec)
            d.videoProfile = v.profile?.trimmingCharacters(in: .whitespaces)
            d.videoCodecTag = v.codecTag?.trimmingCharacters(in: .whitespaces)
            d.videoBitDepth = v.bitDepth
            d.colorTransfer = v.colorTransfer
            d.videoRangeType = v.videoRangeType
            if let explicit = v.dolbyVisionProfile {
                d.dolbyVisionProfile = explicit
            } else {
                switch (v.videoRangeType ?? "").uppercased() {
                case "DOVIWITHHDR10", "DOVIWITHHLG", "DOVIWITHSDR": d.dolbyVisionProfile = 8
                case "DOVI": d.dolbyVisionProfile = 5
                default: break
                }
            }
            if let w = v.width, let h = v.height, w > 0, h > 0 {
                d.resolution = VideoResolution(width: w, height: h)
            }
            if let bitrate = v.bitrate, bitrate > 0 { d.videoBitrate = Double(bitrate) }
            if let fps = v.frameRate, fps > 0 { d.frameRate = fps }
            d.hdr = classifyHDR(
                videoRange: v.videoRange,
                videoRangeType: v.videoRangeType,
                colorTransfer: v.colorTransfer
            )
        }

        if let a = metadata.audio {
            d.audioCodec = friendlyAudioName(codec: a.codec, profile: a.profile)
            d.audioProfile = a.profile?.trimmingCharacters(in: .whitespaces)
            d.audioChannels = a.channels
            d.audioChannelLayout = a.channelLayout
            if let rate = a.sampleRate, rate > 0 { d.audioSampleRate = rate }
            if let bitrate = a.bitrate, bitrate > 0 { d.audioBitrate = Double(bitrate) }
            d.audioOutputDescription = audioOutputDescription(
                codec: a.codec,
                profile: a.profile,
                channels: a.channels,
                capabilities: capabilities,
                mode: mode
            )
        }

        if let s = metadata.subtitle {
            let parts = [friendlyCodecName(s.codec), languageDisplayName(s.language)]
                .compactMap { $0?.isEmpty == false ? $0 : nil }
            d.subtitleDescription = parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        return d
    }
}
