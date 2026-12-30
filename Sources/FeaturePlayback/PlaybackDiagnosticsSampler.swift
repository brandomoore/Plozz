#if canImport(AVFoundation)
import Foundation
import AVFoundation
import CoreMedia
import Observation
import CoreModels
import os

@MainActor
@Observable
public final class PlaybackDiagnosticsSampler {
    public private(set) var latest: PlaybackDiagnostics?

    private weak var player: AVPlayer?
    private var playerProvider: (@MainActor () -> AVPlayer?)?
    private weak var stallItem: AVPlayerItem?
    private var staticDiagnostics = PlaybackDiagnostics()
    private var engineTelemetry: (@MainActor () -> EngineLiveTelemetry?)?
    @ObservationIgnored private var liveStream: (@MainActor () -> PlaybackDiagnostics.LiveStreamFacts?)?
    @ObservationIgnored private var liveRoute: (@MainActor () -> LiveChannelEngineRoute)?
    @ObservationIgnored private var liveTracks = MediaSourceMetadata()
    @ObservationIgnored private var liveTracksTask: Task<Void, Never>?
    @ObservationIgnored private var liveTracksReadAt: Date?
    @ObservationIgnored private var liveTracksReader: @MainActor (AVPlayerItem) async -> MediaSourceMetadata = readLiveTracks
    @ObservationIgnored private var logReader: @Sendable (AVPlayerItem) -> PlaybackLogSnapshot = PlaybackLogSnapshot.read
    @ObservationIgnored private var logReadTask: Task<Void, Never>?
    @ObservationIgnored private var logSnapshot: PlaybackLogSnapshot?
    private var probedFacts: (@MainActor () -> EngineProbedSourceFacts?)?
    private var timerTask: Task<Void, Never>?
    private var staticInfoTask: Task<Void, Never>?
    private var streamInfoTask: Task<Void, Never>?
    private var generation: UInt = 0
    private weak var sampledItem: AVPlayerItem?
    private var streamMetadata = MediaSourceMetadata()
    private var onStreamDetails: (@MainActor (PlaybackStreamDetails) -> Void)?
    private var streamDetailsReader: @MainActor (AVPlayerItem) async -> MediaSourceMetadata
    private var includesSystemMetrics = true
    @ObservationIgnored private var audioOutputReader: @MainActor () -> PlaybackDiagnostics.AudioOutput? =
        PlaybackAudioOutputReader.read

    private var lastLoggedStallCount = 0
    private static let playbackLog = Logger(subsystem: "com.thatcube.Plozz", category: "Playback")

    private static let mirrorsStandardOut: Bool =
        ProcessInfo.processInfo.environment["REMUX_STDOUT"] == "1"

    public init() {
        streamDetailsReader = NativeStreamDetailsReader.read
    }

    init(audioOutputReader: @escaping @MainActor () -> PlaybackDiagnostics.AudioOutput?) {
        streamDetailsReader = NativeStreamDetailsReader.read
        self.audioOutputReader = audioOutputReader
    }

    init(streamDetailsReader: @escaping @MainActor (AVPlayerItem) async -> MediaSourceMetadata) {
        self.streamDetailsReader = streamDetailsReader
    }

    init(
        liveTracksReader: @escaping @MainActor (AVPlayerItem) async -> MediaSourceMetadata = readLiveTracks,
        logReader: @escaping @Sendable (AVPlayerItem) -> PlaybackLogSnapshot
    ) {
        streamDetailsReader = NativeStreamDetailsReader.read
        self.liveTracksReader = liveTracksReader
        self.logReader = logReader
    }

    public func start(
        player: AVPlayer?,
        playerProvider: (@MainActor () -> AVPlayer?)? = nil,
        mode: PlaybackDiagnostics.PlaybackMode,
        metadata: MediaSourceMetadata? = nil,
        engineName: String? = nil,
        capabilities: MediaCapabilities = .detected(),
        sourceProvider: ProviderKind? = nil,
        serverName: String? = nil,
        sourceFileName: String? = nil,
        streamURL: URL? = nil,
        engineTelemetry: (@MainActor () -> EngineLiveTelemetry?)? = nil,
        probedFacts: (@MainActor () -> EngineProbedSourceFacts?)? = nil,
        liveRoute: (@MainActor () -> LiveChannelEngineRoute)? = nil,
        liveStream: (@MainActor () -> PlaybackDiagnostics.LiveStreamFacts?)? = nil,
        includesSystemMetrics: Bool = true,
        onStreamDetails: (@MainActor (PlaybackStreamDetails) -> Void)? = nil
    ) {
        stop()
        self.player = player
        self.playerProvider = playerProvider
        self.engineTelemetry = engineTelemetry
        self.liveRoute = liveRoute
        self.liveStream = liveStream
        self.probedFacts = probedFacts
        self.onStreamDetails = onStreamDetails
        self.includesSystemMetrics = includesSystemMetrics
        self.lastLoggedStallCount = 0
        var base = PlaybackDiagnostics.base(
            from: mode == .transcode ? nil : metadata,
            mode: mode,
            capabilities: capabilities,
            sourceProvider: sourceProvider,
            serverName: serverName
        )
        base.engineName = engineName
        if mode == .transcode {
            base.originalSource = metadata
            base.sourceFileSizeBytes = metadata?.fileSizeBytes
            base.subtitleDescription = PlaybackDiagnostics.base(from: metadata, mode: mode).subtitleDescription
        }
        base.sourceFileName = sourceFileName
        base.streamTransport = PlaybackDiagnostics.streamTransportFacts(url: streamURL)
        if includesSystemMetrics { Self.fillDeviceInfo(into: &base) }
        staticDiagnostics = base
        latest = staticDiagnostics

        if let item = player?.currentItem, mode != .transcode, liveStream == nil {
            let generation = generation
            staticInfoTask = Task { await loadStaticInfo(item: item, generation: generation) }
        }
        onStreamDetails?(.init())

        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.sampleTick()
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    public func stop() {
        generation &+= 1
        timerTask?.cancel()
        timerTask = nil
        staticInfoTask?.cancel()
        staticInfoTask = nil
        streamInfoTask?.cancel()
        streamInfoTask = nil
        sampledItem = nil
        streamMetadata = .init()
        liveTracksTask?.cancel()
        liveTracksTask = nil
        liveTracksReadAt = nil
        liveTracks = .init()
        liveRoute = nil
        liveStream = nil
        logReadTask?.cancel()
        logSnapshot = nil
        onStreamDetails = nil
        player = nil
        playerProvider = nil
        stallItem = nil
        engineTelemetry = nil
        probedFacts = nil
        latest?.audioPipelineDescription = nil
        latest?.audioOutput = nil
        latest?.sessionCache = nil
        latest?.engineStatistics = nil
        latest?.audioDelivery = nil
        latest?.hdmiPassthroughActive = nil
        latest?.audioSourceQuality = nil
        latest?.transferredBytes = nil
    }

    var isSampling: Bool { timerTask != nil }

    func setSystemMetricsEnabled(_ enabled: Bool) {
        includesSystemMetrics = enabled
        if enabled { Self.fillDeviceInfo(into: &staticDiagnostics) }
    }

    // MARK: Dynamic (per-tick) sampling

    private func logNewStalls(event: PlaybackLogSnapshot, item: AVPlayerItem) {
        guard let stalls = event.stalls else { return }
        guard stalls > lastLoggedStallCount else { return }
        lastLoggedStallCount = stalls
        let observedMbps = event.observedBitrate.flatMap { $0 > 0 ? $0 / 1_000_000 : nil } ?? -1
        let indicatedMbps = event.indicatedBitrate.flatMap { $0 > 0 ? $0 / 1_000_000 : nil } ?? -1
        let buffered = bufferedSecondsAhead(in: item) ?? -1
        let engineBuffered = engineTelemetry?()?.bufferedSecondsAhead ?? -1
        let pos = item.currentTime().seconds
        let posValue = pos.isFinite ? pos : -1
        HandoffDiagnostics.emit(String(
            format: "playback STALL engine=%@ count=%d playerBuffer=%.3fs engineBuffer=%.3fs deliveryMbps=%.3f scope=%@ position=%.3f",
            staticDiagnostics.engineName ?? "unknown", stalls, buffered, engineBuffered, observedMbps,
            staticDiagnostics.mode == .plozzigen ? "engine-delivery" : "network-delivery", posValue
        ))
        Self.playbackLog.error("""
            remux-stall: stalls=\(stalls, privacy: .public) \
            observed=\(observedMbps, format: .fixed(precision: 1), privacy: .public)Mbps \
            indicated=\(indicatedMbps, format: .fixed(precision: 1), privacy: .public)Mbps \
            buffered=\(buffered, format: .fixed(precision: 2), privacy: .public)s \
            pos=\(posValue, format: .fixed(precision: 1), privacy: .public)s
            """)
        if Self.mirrorsStandardOut {
            let line = String(format:
                "remux-stall: stalls=%d observed=%.1fMbps indicated=%.1fMbps buffered=%.2fs pos=%.1fs",
                stalls, observedMbps, indicatedMbps, buffered, posValue)
            try? FileHandle.standardOutput.write(contentsOf: Data(("PLZREMUX " + line + "\n").utf8))
        }
    }

    func sampleTick() {
        refreshPlayer()
        let route = liveRoute?()
        if let route { staticDiagnostics.mode = route.diagnosticsMode }
        var diagnostics = staticDiagnostics
        if diagnostics.mode == .transcode, player?.currentItem == nil {
            streamInfoTask?.cancel()
            streamInfoTask = nil
            sampledItem = nil
            streamMetadata = .init()
        }

        if let item = player?.currentItem {
            if stallItem !== item {
                stallItem = item
                lastLoggedStallCount = 0
            }
            if diagnostics.mode == .transcode {
                updateStreamInfo(item: item)
                let stream = PlaybackDiagnostics.base(from: streamMetadata, mode: .transcode)
                diagnostics.resolution = stream.resolution
                diagnostics.videoCodec = stream.videoCodec
                diagnostics.videoCodecTag = stream.videoCodecTag
                diagnostics.videoBitrate = stream.videoBitrate
                diagnostics.frameRate = stream.frameRate
                diagnostics.hdr = stream.hdr
                diagnostics.videoRangeType = stream.videoRangeType
                diagnostics.colorTransfer = stream.colorTransfer
                diagnostics.audioCodec = stream.audioCodec
                diagnostics.audioChannels = stream.audioChannels
                diagnostics.audioSampleRate = stream.audioSampleRate
                diagnostics.audioBitrate = stream.audioBitrate
            }
            if diagnostics.mode != .transcode, diagnostics.resolution == nil {
                let size = item.presentationSize
                if size.width > 0, size.height > 0 {
                    diagnostics.resolution = .init(width: Int(size.width.rounded()), height: Int(size.height.rounded()))
                }
            }

            updateLogs(item: item)
            if let event = logSnapshot {
                if diagnostics.mode != .plozzigen, route == nil || route == .nativeHLS {
                    if let bitrate = event.indicatedBitrate, bitrate > 0 { diagnostics.indicatedBitrate = bitrate }
                    if let bitrate = event.observedBitrate, bitrate > 0 { diagnostics.observedBitrate = bitrate }
                    diagnostics.transferredBytes = event.transferredBytes
                }
                if let frames = event.droppedFrames, frames >= 0 {
                    diagnostics.droppedVideoFrames = frames
                }
                if let stalls = event.stalls, stalls >= 0 { diagnostics.stallCount = stalls }
                logNewStalls(event: event, item: item)
            }

            diagnostics.bufferedSecondsAhead = bufferedSecondsAhead(in: item)

            let duration = item.duration.seconds
            if duration.isFinite, duration > 0 { diagnostics.durationSeconds = duration }
            let position = item.currentTime().seconds
            if position.isFinite, position >= 0 { diagnostics.positionSeconds = position }
            if let seekable = item.seekableTimeRanges.last?.timeRangeValue {
                let start = seekable.start.seconds
                let end = (seekable.start + seekable.duration).seconds
                if start.isFinite { diagnostics.seekableStartSeconds = start }
                if end.isFinite { diagnostics.seekableEndSeconds = end }
            }

            diagnostics.playbackState = Self.playbackStateText(item: item, player: player)

            if var live = liveStream?() {
                logSnapshot?.apply(to: &live)
                updateLiveTracks(item: item)
                Self.applyLiveTracks(from: liveTracks, into: &diagnostics)
                let size = item.presentationSize
                if size.width > 0, size.height > 0 {
                    live.variantWidth = Int(size.width.rounded())
                    live.variantHeight = Int(size.height.rounded())
                    diagnostics.resolution = .init(width: live.variantWidth!, height: live.variantHeight!)
                }
                diagnostics.liveStream = live
            }

            if diagnostics.streamTransport == nil, let urlAsset = item.asset as? AVURLAsset {
                diagnostics.streamTransport = PlaybackDiagnostics.streamTransportFacts(url: urlAsset.url)
            }
        }

        if player?.currentItem == nil, let live = liveStream?() {
            diagnostics.liveStream = live
        }

        if let t = engineTelemetry?() {
            if diagnostics.mode == .plozzigen {
                diagnostics.audioPipelineDescription = t.audioPipelineDescription
                diagnostics.hdmiPassthroughActive = t.hdmiPassthroughActive
                diagnostics.sessionCache = t.sessionCache
                diagnostics.engineStatistics = t.statistics
            }
            diagnostics.audioDelivery = t.audioDelivery
            if let drops = t.droppedFrameCount, drops >= 0 {
                diagnostics.droppedVideoFrames = drops
            }
            if let fps = t.observedFps, diagnostics.observedFps == nil {
                diagnostics.observedFps = fps
            }
            if let buffered = t.bufferedSecondsAhead, buffered.isFinite, buffered >= 0 {
                if player == nil {
                    diagnostics.bufferedSecondsAhead = buffered
                } else {
                    diagnostics.engineBufferedSecondsAhead = buffered
                }
            }
        }

        if diagnostics.mode != .transcode, liveStream == nil || player?.currentItem == nil, let f = probedFacts?() {
            if let range = f.range {
                Self.applySourceRange(range, to: &diagnostics)
            }
            if diagnostics.resolution == nil, let w = f.videoWidth, let h = f.videoHeight, w > 0, h > 0 {
                diagnostics.resolution = .init(width: w, height: h)
            }
            if liveStream == nil, let audio = f.activeAudioTrack {
                let source = PlaybackDiagnostics.base(from: .init(audio: audio), mode: diagnostics.mode)
                diagnostics.audioCodec = source.audioCodec
                diagnostics.audioSourceQuality = PlaybackDiagnostics.sourceQuality(for: audio)
                diagnostics.audioProfile = source.audioProfile
                diagnostics.audioChannels = source.audioChannels
                diagnostics.audioChannelLayout = source.audioChannelLayout
                diagnostics.audioSampleRate = source.audioSampleRate
                diagnostics.audioBitrate = source.audioBitrate
            } else {
                if diagnostics.audioCodec == nil, let codec = f.audioCodec {
                    diagnostics.audioCodec = PlaybackDiagnostics.friendlyAudioName(
                        codec: codec, profile: f.audioIsAtmos ? "atmos" : nil
                    )
                }
                if diagnostics.audioChannels == nil, let ch = f.audioChannels, ch > 0 {
                    diagnostics.audioChannels = ch
                }
            }
        }

        if includesSystemMetrics {
            Self.fillSystemMetrics(into: &diagnostics)
            if isSampling { diagnostics.audioOutput = audioOutputReader() }
        }
        latest = diagnostics
        if diagnostics.mode == .transcode {
            onStreamDetails?(.init(metadata: streamMetadata, declaredBitrate: diagnostics.indicatedBitrate))
        }
    }

    private func updateLiveTracks(item: AVPlayerItem) {
        guard liveTracksTask == nil,
              liveTracksReadAt.map({ Date().timeIntervalSince($0) >= 3 }) ?? true else { return }
        let generation = generation
        let reader = liveTracksReader
        liveTracksTask = Task { [weak self] in
            let metadata = await reader(item)
            guard let self, !Task.isCancelled, self.generation == generation, self.player?.currentItem === item else { return }
            self.liveTracksTask = nil
            self.liveTracksReadAt = Date()
            self.liveTracks = metadata
        }
    }

    static func readLiveTracks(_ item: AVPlayerItem) async -> MediaSourceMetadata {
        guard item.status == .readyToPlay else { return .init() }
        var metadata = MediaSourceMetadata()
        let tracks = item.tracks.filter(\.isEnabled).compactMap(\.assetTrack)
        if let video = tracks.last(where: { $0.mediaType == .video }),
           let description = try? await video.load(.formatDescriptions).first {
            metadata.video = NativeStreamDetailsReader.videoStream(description)
            if let fps = try? await video.load(.nominalFrameRate), fps.isFinite, fps > 0 {
                metadata.video?.frameRate = Double(fps)
            }
        }
        if let audio = tracks.last(where: { $0.mediaType == .audio }),
           let description = try? await audio.load(.formatDescriptions).first {
            metadata.audio = NativeStreamDetailsReader.audioStream(description)
        }
        return metadata
    }

    static func applyLiveTracks(from metadata: MediaSourceMetadata, into diagnostics: inout PlaybackDiagnostics) {
        let stream = PlaybackDiagnostics.base(from: metadata, mode: diagnostics.mode)
        diagnostics.resolution = stream.resolution
        diagnostics.videoCodec = stream.videoCodec
        diagnostics.videoCodecTag = stream.videoCodecTag
        diagnostics.videoBitrate = stream.videoBitrate
        diagnostics.frameRate = stream.frameRate
        diagnostics.hdr = stream.hdr
        diagnostics.dolbyVisionProfile = metadata.video?.dolbyVisionProfile
        diagnostics.videoRangeType = stream.videoRangeType
        diagnostics.colorTransfer = stream.colorTransfer
        diagnostics.audioCodec = stream.audioCodec
        diagnostics.audioChannels = stream.audioChannels
        diagnostics.audioSampleRate = stream.audioSampleRate
        diagnostics.audioBitrate = stream.audioBitrate
    }

    private func updateLogs(item: AVPlayerItem) {
        guard logReadTask == nil else { return }
        let generation = generation
        let reader = logReader
        logReadTask = Task { [weak self] in
            let snapshot = await Task.detached(priority: .utility) { reader(item) }.value
            guard let self else { return }
            self.logReadTask = nil
            guard !Task.isCancelled, self.generation == generation, self.player?.currentItem === item else { return }
            self.logSnapshot = snapshot
        }
    }

    private func refreshPlayer() {
        let current: AVPlayer?
        if let playerProvider { current = playerProvider() }
        else { current = player }
        guard player !== current || stallItem !== current?.currentItem else { return }
        generation &+= 1
        player = current
        staticInfoTask?.cancel()
        staticInfoTask = nil
        streamInfoTask?.cancel()
        streamInfoTask = nil
        sampledItem = nil
        streamMetadata = .init()
        liveTracksTask?.cancel()
        liveTracksTask = nil
        liveTracksReadAt = nil
        liveTracks = .init()
        logSnapshot = nil
        stallItem = current?.currentItem
        lastLoggedStallCount = 0
        if let item = current?.currentItem, staticDiagnostics.mode != .transcode, liveStream == nil {
            let generation = generation
            staticInfoTask = Task { await loadStaticInfo(item: item, generation: generation) }
        }
    }

    private func updateStreamInfo(item: AVPlayerItem) {
        if sampledItem !== item {
            streamInfoTask?.cancel()
            streamInfoTask = nil
            sampledItem = item
            streamMetadata = .init()
        }
        guard streamInfoTask == nil else { return }
        let generation = generation
        let reader = streamDetailsReader
        streamInfoTask = Task { [weak self] in
            let metadata = await reader(item)
            guard let self, !Task.isCancelled, self.generation == generation,
                  self.player?.currentItem === item, self.sampledItem === item else { return }
            self.streamMetadata = metadata
            self.streamInfoTask = nil
        }
    }

    private static func fillSystemMetrics(into diagnostics: inout PlaybackDiagnostics) {
        diagnostics.memoryFootprintBytes = PlaybackInstrumentation.memoryFootprintBytes()
        diagnostics.thermalState = currentThermalLevel()
        diagnostics.liveViewModels = PlaybackInstrumentation.count(.viewModel)
        diagnostics.liveNativeEngines = PlaybackInstrumentation.count(.nativeEngine)
    }

    private static func hdrFormat(for range: SourceDynamicRange) -> PlaybackDiagnostics.HDRFormat {
        switch range {
        case .sdr: return .sdr
        case .hlg: return .hlg
        case .hdr10: return .hdr10
        case .hdr10Plus: return .hdr10Plus
        case .dolbyVision: return .dolbyVision
        }
    }

    private static func applySourceRange(_ range: SourceDynamicRange, to diagnostics: inout PlaybackDiagnostics) {
        diagnostics.hdr = hdrFormat(for: range)
        if SourceDynamicRange.classify(videoRangeType: diagnostics.videoRangeType) != range {
            diagnostics.videoRangeType = rangeToken(for: range)
        }
        if range != .dolbyVision {
            diagnostics.dolbyVisionProfile = nil
            if let transferRange = SourceDynamicRange.classify(
                videoRangeType: nil, colorTransfer: diagnostics.colorTransfer
            ), transferRange != range,
               !(range == .hdr10Plus && transferRange == .hdr10) {
                diagnostics.colorTransfer = nil
            }
        }
    }

    private static func rangeToken(for range: SourceDynamicRange) -> String {
        switch range {
        case .sdr: return "SDR"
        case .hlg: return "HLG"
        case .hdr10: return "HDR10"
        case .hdr10Plus: return "HDR10+"
        case .dolbyVision: return "DOVI"
        }
    }

    private static func currentThermalLevel() -> PlaybackDiagnostics.ThermalLevel {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .nominal
        }
    }

    private static func playbackStateText(item: AVPlayerItem, player: AVPlayer?) -> String {   // l10n:content — playback diagnostic
        switch item.status {
        case .failed:
            if let code = NativePlaybackFailure.classify(item.error as NSError?).diagnosticCode {
                return "Failed: \(code)"
            }
            return "Failed"
        case .unknown:
            return "Loading"
        case .readyToPlay:
            let control: String?
            switch player?.timeControlStatus {
            case .playing: control = "Playing"
            case .paused: control = "Paused"
            case .waitingToPlayAtSpecifiedRate: control = "Waiting/Buffering"
            case .none: control = nil
            @unknown default: control = nil
            }
            return ["Ready", control].compactMap { $0 }.joined(separator: " · ")
        @unknown default:
            return "Unknown"
        }
    }

    private func bufferedSecondsAhead(in item: AVPlayerItem) -> Double? {
        let current = item.currentTime().seconds
        guard current.isFinite else { return nil }
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = (range.start + range.duration).seconds
            guard start.isFinite, end.isFinite else { continue }
            if current >= start - 0.5, current <= end {
                return max(0, end - current)
            }
        }
        return item.status == .readyToPlay ? 0 : nil
    }

    // MARK: Static (one-shot) track info

    private func loadStaticInfo(item: AVPlayerItem, generation: UInt) async {
        let asset = item.asset
        var info = staticDiagnostics

        if info.container == nil, let urlAsset = asset as? AVURLAsset {
            let ext = urlAsset.url.pathExtension
            if !ext.isEmpty { info.container = ext.uppercased() }
        }

        if let videoTrack = try? await asset.loadTracks(withMediaType: .video).first {
            if let descriptions = try? await videoTrack.load(.formatDescriptions), let desc = descriptions.first {
                let codec = Self.fourCCString(CMFormatDescriptionGetMediaSubType(desc))
                let transfer = CMFormatDescriptionGetExtension(
                    desc,
                    extensionKey: kCMFormatDescriptionExtension_TransferFunction
                ) as? String
                if info.videoCodec == nil {
                    info.videoCodec = PlaybackDiagnostics.friendlyCodecName(codec)
                }
                if info.mode != .transcode, info.hdr == .unknown {
                    info.hdr = PlaybackDiagnostics.classifyHDR(videoCodec: codec, transferFunction: transfer)
                }
            }
            if info.frameRate == nil, let fps = try? await videoTrack.load(.nominalFrameRate), fps > 0 {
                info.frameRate = Double(fps)
            }
            if info.resolution == nil,
               let size = try? await videoTrack.load(.naturalSize), size.width > 0, size.height > 0 {
                info.resolution = .init(width: Int(size.width.rounded()), height: Int(size.height.rounded()))
            }
        }

        if let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first,
           let descriptions = try? await audioTrack.load(.formatDescriptions), let desc = descriptions.first {
            if info.audioCodec == nil {
                let codec = Self.fourCCString(CMFormatDescriptionGetMediaSubType(desc))
                info.audioCodec = PlaybackDiagnostics.friendlyCodecName(codec)
            }
            if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                if info.audioChannels == nil, asbd.mChannelsPerFrame > 0 {
                    info.audioChannels = Int(asbd.mChannelsPerFrame)
                }
                if info.audioSampleRate == nil, asbd.mSampleRate > 0 {
                    info.audioSampleRate = Int(asbd.mSampleRate.rounded())
                }
            }
        }

        guard !Task.isCancelled, self.generation == generation, player?.currentItem === item else { return }
        staticDiagnostics = info
    }

    // MARK: Device / disk facts (queried once)

    private static func fillDeviceInfo(into diagnostics: inout PlaybackDiagnostics) {
        diagnostics.deviceModel = deviceModelName()
        diagnostics.deviceMemoryBytes = Int64(ProcessInfo.processInfo.physicalMemory)

        if let url = try? FileManager.default.url(
            for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        ) {
            let values = try? url.resourceValues(forKeys: [
                .volumeAvailableCapacityKey,
                .volumeTotalCapacityKey
            ])
            if let free = values?.volumeAvailableCapacity {
                diagnostics.freeDiskBytes = Int64(free)
            }
            if let total = values?.volumeTotalCapacity {
                diagnostics.totalDiskBytes = Int64(total)
            }
        }
    }

    private static func deviceModelName() -> String {   // l10n:content — hardware model identifier
        var systemInfo = utsname()
        uname(&systemInfo)
        let identifier = withUnsafeBytes(of: &systemInfo.machine) { raw -> String in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
        switch identifier {
        case "AppleTV5,3": return "Apple TV HD"
        case "AppleTV6,2": return "Apple TV 4K"
        case "AppleTV11,1": return "Apple TV 4K (2nd gen)"
        case "AppleTV14,1": return "Apple TV 4K (3rd gen)"
        default:
            return identifier.isEmpty || identifier.contains("64") ? "Apple TV" : identifier
        }
    }

    private static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        let scalars = bytes.map { Character(UnicodeScalar($0)) }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }
}
#endif
