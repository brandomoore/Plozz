#if canImport(AVFoundation)
import Foundation
import AVFoundation
import Combine
import os
import CoreModels
import CoreNetworking
import FeaturePlayback
import MetadataKit
#if canImport(UIKit)
import UIKit
#endif
@preconcurrency import AetherEngine
import MediaTransportCore

// The module and main class are both named "AetherEngine", so we typealias
// the class to avoid ambiguity. All other public types (LoadOptions,
// AetherPlayerView, etc.) are resolved from the module import directly.
private typealias AEEngine = AetherEngine

struct PlozzigenLiveAttemptGate {
    private(set) var generation: UInt64 = 0
    private(set) var activeGeneration: UInt64?
    private var failureReportedGeneration: UInt64?

    mutating func begin() -> UInt64 {
        generation &+= 1
        activeGeneration = generation
        failureReportedGeneration = nil
        return generation
    }

    mutating func invalidate() {
        generation &+= 1
        activeGeneration = nil
        failureReportedGeneration = nil
    }

    func accepts(_ generation: UInt64) -> Bool {
        activeGeneration == generation
    }

    mutating func consumeFailure(for generation: UInt64) -> Bool {
        guard accepts(generation), failureReportedGeneration != generation else {
            return false
        }
        failureReportedGeneration = generation
        return true
    }
}

/// `VideoEngine` implementation backed by AetherEngine.
///
/// Aether owns native remote HLS, local remuxing, and software decoding.
/// The adapter preserves the provider-selected source and playback intent.
///
/// This adapter maps AetherEngine's published state to Plozz's `VideoEngine`
/// protocol so it plugs into the existing `PlayerViewModel` / routing
/// infrastructure without changes to the rest of the app.
@MainActor
public final class PlozzigenVideoEngine: VideoEngine, LiveChannelEngine {

    // MARK: - VideoEngine State

    public private(set) var status: VideoEngineStatus = .idle {
        didSet {
            if status != oldValue { onLiveOutputReadinessChanged?() }
        }
    }
    public var onLiveOutputReadinessChanged: (@MainActor () -> Void)?
    public private(set) var isPaused: Bool = true
    /// Our *intended* transport state — the single source of truth for whether
    /// the user wants to be playing. AetherEngine's "producer-restart" seek tears
    /// down and rebuilds the pipeline, which re-emits a `.playing` state the
    /// instant it restarts — even when we committed a seek *while paused* (a
    /// pause-to-seek scrub). Mirroring that phantom `.playing` would flip us to
    /// "playing" with a frozen picture. We gate the observer on this so a held
    /// pause stays held until the user explicitly resumes.
    private var intendsPause: Bool = true
    private var hasReachedSessionReadiness = false
    public private(set) var furthestObservedPosition: TimeInterval = 0
    public private(set) var audioTracks: [MediaTrack] = []
    public private(set) var subtitleTracks: [MediaTrack] = []
    public private(set) var chapters: [MediaChapter] = []
    private var sourceFormatCancellable: AnyCancellable?
    private var probePublicationGate = PlozzigenProbePublicationGate()
    private var liveAttemptGate = PlozzigenLiveAttemptGate()
    private let activeLiveAttempt = OSAllocatedUnfairLock<UInt64?>(initialState: nil)
    private var liveSourceResetCancellable: AnyCancellable?

    public var currentTime: TimeInterval { engine.currentTime }
    public var audioTapPresentationTime: TimeInterval { engine.sourceTime }
    public var subtitlePresentationTime: TimeInterval {
        if usesNativeSubtitleCues, let time = engine.currentAVPlayer?.currentTime().seconds, time.isFinite {
            return time
        }
        if assDocument != nil, engine.hasFirstFrameReadyForDisplay, !engine.isSeeking {
            if let timebase = engine.softwarePresentationTimebase {
                let time = CMTimebaseGetTime(timebase).seconds
                if time.isFinite { return time }
            } else if let player = engine.currentAVPlayer,
                      player.timeControlStatus != .waitingToPlayAtSpecifiedRate,
                      let time = engine.presentationAxisMap.sourceSeconds(forItemSeconds: player.currentTime().seconds),
                      time.isFinite {
                return time
            }
        }
        return engine.sourceTime
    }
    private var nativeSubtitleOutput: NativeSubtitleCueOutput?
    private weak var nativeSubtitleItem: AVPlayerItem?
    private var nativeSubtitleSelectionID: Int?
    private var pipelineDiagnosticCadence = PipelineDiagnosticCadence()
    private var usesNativeSubtitleCues: Bool {
        engine.subtitleTracks.first { $0.id == engine.activeSubtitleTrackIndex }?.isNativelyRenderedSubtitle == true
    }
    public var hasPresentedVideoFrame: Bool {
        status == .ready && engine.isSessionReady && engine.hasFirstFrameReadyForDisplay
    }
    public func hasRenderedVideoFrame() async -> Bool {
        await engine.hasRenderedVideoFrame()
    }
    public var isPlaybackPositionReady: Bool {
        status == .ready && engine.isSessionReady && engine.hasFirstFrameReadyForDisplay
            && !engine.isSeeking && !outputLoadInProgress && outputPolicyReload == nil
    }
    public var duration: TimeInterval { engine.duration }
    public var diagnosticRoute: PlaybackFailureEvidence.Route? {
        PlaybackFailureEvidence.Route(rawValue: Self.liveRoute(engine.videoRoute).rawValue)
    }
    public var streamingOutputVideoCodec: DirectPlayVideoCodec? {
        guard engine.isSessionReady else { return nil }
        return Self.videoCodec(engine.sourceVideoCodecName)
    }

    private nonisolated static func videoCodec(_ name: String?) -> DirectPlayVideoCodec? {
        switch name?.lowercased() {
        case "h264", "avc", "avc1": return .h264
        case "hevc", "h265", "hvc1", "hev1": return .hevc
        case "av1", "av01": return .av1
        default: return nil
        }
    }
    public var streamingOutputDynamicRange: SourceDynamicRange? {
        guard streamingOutputVideoCodec != nil else { return nil }
        return sourceRange(for: engine.sourceVideoFormat)
    }

    public var videoAspectRatio: Double? {
        if let size = engine.softwareDisplaySize ?? engine.currentAVPlayer?.currentItem?.presentationSize,
           size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
            return Double(size.width / size.height)
        }
        let width = Double(engine.sourceVideoWidth)
        let height = Double(engine.sourceVideoHeight)
        guard width > 0, height > 0 else { return nil }
        return width / height
    }

    public var supportsActivePictureAnalysis: Bool { true }
    public var activePictureSourceID: UUID? { outputLoadGeneration }
    #if DEBUG
    private var lastPictureTimeForTesting: Double?
    private(set) var pictureSampleCountForTesting = 0
    var picturePeakWorkersForTesting: Int { engine.activePicturePeakWorkersForTesting }
    var pictureWorkersForTesting: Int { engine.activePictureWorkersForTesting }
    #endif

    public func sampleActivePicture() async -> VideoActivePictureState {
        let state = await engine.sampleActivePicture()
        #if DEBUG
        if case .measured(let observation) = state {
            if lastPictureTimeForTesting != observation.presentationTime {
                lastPictureTimeForTesting = observation.presentationTime
                pictureSampleCountForTesting += 1
            }
        }
        #endif
        return VideoActivePictureState(engineState: state)
    }

    public func stopActivePictureAnalysis() { engine.stopActivePictureAnalysis() }

    /// Ground truth for the menu's "selected audio" indicator: the AVStream index
    /// AetherEngine is actually decoding (its resolved `activeAudioTrackIndex`),
    /// which can differ from the container `isDefault` flag because the engine
    /// honors the viewer's audio-language preference at load. `TrackInfo.id`,
    /// `selectAudioTrack(index:)`, and `activeAudioTrackIndex` all share the
    /// FFmpeg AVStream-index space, so this maps directly onto `MediaTrack.id`.
    public var currentAudioTrackID: Int? {
        if let serverRenditionAudio { return serverRenditionAudio.selectedID }
        return bypassAudio.tracks.isEmpty ? engine.activeAudioTrackIndex : bypassAudio.selectedID
    }
    public var bufferedPosition: TimeInterval { engine.clock.bufferedPosition }
    public private(set) var liveStartupBuffer: LivePlaybackBuffer = .default

    public var liveSnapshot: LiveChannelEngineSnapshot {
        let phase: LiveChannelEnginePhase
        if case .failed = status { phase = .failed }
        else if liveSourceProbe != nil { phase = .loading }
        else { phase = Self.livePhase(engine.playbackPhase) }
        let range: ClosedRange<TimeInterval>?
        if engine.videoRoute == .remoteBypass {
            // Aether 6.66 reports 0...edge on the bypass, not the sliding
            // origin's actual lower bound. Do not advertise evicted media.
            let ranges: [(start: TimeInterval, duration: TimeInterval)] =
                (engine.currentAVPlayer?.currentItem?.seekableTimeRanges ?? []).map {
                let range = $0.timeRangeValue
                return (start: range.start.seconds, duration: range.duration.seconds)
            }
            range = LiveSeekableWindow(ranges: ranges).map { $0.lowerBound...$0.upperBound }
        } else if guideRewindRole == .preview, engine.videoRoute == .software {
            // The clock publishes on its next tick. A preview's feeder cushion isn't seekable history.
            range = nil
        } else {
            range = engine.clock.seekableLiveRange
        }
        return LiveChannelEngineSnapshot(
            phase: phase,
            firstFrameReady: engine.hasFirstFrameReadyForDisplay,
            position: engine.clock.currentTime,
            bufferedPosition: engine.clock.bufferedPosition,
            seekableRange: range,
            canSeekArchive: !engine.isLive && engine.canSeek,
            behindLiveSeconds: liveAttemptGate.activeGeneration != nil || engine.isLive
                ? engine.clock.behindLiveSeconds
                : nil,
            route: Self.liveRoute(engine.videoRoute),
            isAtLiveEdge: engine.isLive && engine.isSessionReady ? engine.clock.isAtLiveEdge : nil
        )
    }

    /// Render telemetry and the engine's contiguous cache frontier complement
    /// the internal AVPlayer's own buffer/access-log measurements.
    public var liveTelemetry: EngineLiveTelemetry? {
        let t = engine.liveTelemetry
        let buffered = engine.clock.bufferedPosition
        let position = engine.currentTime
        let bufferAhead: TimeInterval? = engine.isSessionReady && buffered.isFinite && position.isFinite
            ? max(0, buffered - position) : nil
        let audioPipeline = engine.activeAudioDecoder
        let cache = engine.isSessionReady
            ? engine.softwareReadAheadStatus.map(Self.packetCacheTelemetry)
                ?? Self.sessionCacheTelemetry(engine.diagnostics.sessionCacheStatus) : nil
        guard t != nil || bufferAhead != nil || audioPipeline != nil || cache != nil else { return nil }
        return EngineLiveTelemetry(
            droppedFrameCount: t?.droppedFrameCount,
            observedFps: t?.observedFps,
            observedBitrate: t?.instantBitrateMbps.map { $0 * 1_000_000 },
            bufferedSecondsAhead: bufferAhead,
            audioPipelineDescription: audioPipeline,
            sessionCache: cache,
            statistics: engine.isSessionReady
                ? Self.playbackStatistics(t, route: engine.videoRoute, decoder: engine.activeVideoDecoder) : nil,
            audioDelivery: engine.isSessionReady ? Self.playbackAudioDelivery(engine.audioDelivery) : nil,
            hdmiPassthroughActive: engine.isSessionReady ? engine.isHDMIPassthroughActive : nil
        )
    }

    nonisolated static func playbackStatistics(
        _ telemetry: LiveTelemetry?, route: VideoRoute, decoder: String?
    ) -> EnginePlaybackStatistics? {
        guard route != .none, route != .audio else { return nil }
        let demuxed = route == .loopback || route == .software
        let local = route == .loopback
        return EnginePlaybackStatistics(
            decoder: decoder,
            recentBitrate: demuxed ? telemetry?.instantBitrateMbps.map { $0 * 1_000_000 } : nil,
            averageBitrate: demuxed ? telemetry?.averageBitrateMbps.map { $0 * 1_000_000 } : nil,
            audioBridgeBitrate: telemetry?.audioBridgeBitrateMbps.map { $0 * 1_000_000 },
            delivery: local ? .local : .source,
            deliveryBitrate: telemetry?.networkThroughputMbps.map { $0 * 1_000_000 },
            deliveredBytes: telemetry?.networkTransferredBytes,
            muxAVGapMilliseconds: local ? telemetry?.avSyncGapMs : nil,
            cachedBytes: demuxed ? telemetry?.cachedBytes : nil,
            sourceBytes: demuxed ? telemetry?.demuxerBytesFetched : nil,
            producerRestarts: local ? telemetry?.producerRestartCount : nil,
            muxedBytes: local ? telemetry?.muxedBytesLifetime : nil,
            servedBytes: local ? telemetry?.serverBytesSentLifetime : nil,
            serverRequests: local ? telemetry?.serverRequestCount : nil,
            audioBridgeBytes: local ? telemetry.map { Int64($0.audioBridgeLiveBytes) } : nil,
            residentMemoryBytes: telemetry.flatMap {
                let bytes = Int64($0.rssMb).multipliedReportingOverflow(by: 1_048_576)
                return $0.rssMb > 0 && !bytes.overflow ? bytes.partialValue : nil
            }
        )
    }

    nonisolated static func playbackAudioDelivery(
        _ delivery: AudioDelivery
    ) -> EngineAudioDelivery? {
        switch delivery {
        case .none: nil
        case .noAudioInSource: .noAudioInSource
        case .streamCopy: .streamCopy
        case .bridged: .bridged
        case .decoded: .decoded
        case .droppedNoPipeline: .droppedNoPipeline
        case .playerManaged: .playerManaged
        }
    }

    nonisolated static func sessionCacheTelemetry(_ status: SessionCacheStatus) -> EngineSessionCache? {
        guard status.capability == .active, status.cleanupReason == nil else { return nil }
        return EngineSessionCache(
            residentBytes: Int64(status.currentResidentBytes),
            effectiveBudgetBytes: Int64(status.effectiveBudgetBytes),
            targetSeconds: Double(status.forwardWindowSegments) * 4
        )
    }

    nonisolated static func packetCacheTelemetry(_ status: SoftwareReadAheadStatus) -> EngineSessionCache {
        let storage: EngineSessionCache.Storage
        switch status.storage {
        case .memory: storage = .memory
        case .disk: storage = .disk
        }
        return EngineSessionCache(
            residentBytes: Int64(status.budgetedBytes), effectiveBudgetBytes: Int64(status.byteBudget),
            storage: storage, targetSeconds: status.targetSeconds, byteLimitReached: status.byteLimitReached
        )
    }

    /// Surface AetherEngine's own probe (real dynamic range, audio, dimensions)
    /// so SMB shares — which carry no provider metadata — still show accurate
    /// diagnostics. Gated on the probe actually having run (`sourceVideoWidth > 0`)
    /// so we publish nothing until it's known, rather than the `.sdr` default of
    /// AetherEngine's `sourceVideoFormat` before a source is opened.
    public var probedSourceFacts: EngineProbedSourceFacts? {
        guard let range = probePublicationGate.currentRange else { return nil }
        return makeProbedSourceFacts(range: range)
    }

    private func makeProbedSourceFacts(
        range: SourceDynamicRange
    ) -> EngineProbedSourceFacts {
        let active = Self.activeSourceAudio(
            from: engine.audioTracks, selectedID: engine.activeAudioTrackIndex
        )
        let width = Int(engine.sourceVideoWidth)
        let height = Int(engine.sourceVideoHeight)
        return EngineProbedSourceFacts(
            range: range,
            videoWidth: width > 0 ? width : nil,
            videoHeight: height > 0 ? height : nil,
            videoDecoder: engine.activeVideoDecoder,
            audioCodec: active?.codec,
            audioChannels: active?.channels,
            audioIsAtmos: active?.profile?.localizedCaseInsensitiveContains("atmos") == true,
            audioDecoder: engine.activeAudioDecoder,
            activeAudioTrack: engine.videoRoute == .remoteBypass ? nil : active
        )
    }

    private func sourceRange(for format: VideoFormat) -> SourceDynamicRange {
        switch format {
        case .sdr: .sdr
        case .hdr10: .hdr10
        case .hdr10Plus: .hdr10Plus
        case .hlg: .hlg
        case .dolbyVision: .dolbyVision
        }
    }

    private func publishProbedSourceFacts(
        format: VideoFormat,
        generation: UInt
    ) {
        // Native live HLS returns before inspecting its video track. Its reset
        // SDR value is not source evidence until a video description arrives.
        if liveAttemptGate.activeGeneration != nil {
            guard engine.sourceVideoWidth > 0, engine.sourceVideoHeight > 0 else { return }
        }
        let range = sourceRange(for: format)
        guard probePublicationGate.record(range, generation: generation) else { return }
        let facts = makeProbedSourceFacts(range: range)
        HandoffDiagnostics.emit(
            "engine probe range=\(range.rawValue) generation=\(generation)"
        )
        onProbedSourceFactsChanged?(facts)
    }

    private func beginObservingLateSourceFormatChanges(generation: UInt) {
        sourceFormatCancellable?.cancel()
        sourceFormatCancellable = engine.$sourceVideoFormat
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.publishProbedSourceFacts(
                    format: self.engine.sourceVideoFormat,
                    generation: generation
                )
            }
    }

    public var preventsDisplaySleep: Bool {
        engine.state == .playing
    }

    public var displayName: String { "AetherEngine v\(AEEngine.version)" } // l10n:content — engine brand and runtime version

    public var capabilities: PlayerEngineCapabilities {
        var result: PlayerEngineCapabilities = engine.videoRoute == .remoteBypass
            ? [.playbackSpeed, .videoZoom]
            : [.playbackSpeed, .dualSubtitleDecode, .videoZoom]
        if Self.supportsAudioDelay(
            route: engine.videoRoute, hasAudio: !engine.audioTracks.isEmpty,
            canReanchor: engine.canSeek,
            canReload: engine.sessionReloadRefusal == nil
        ) { result.insert(.audioDelay) }
        result.formUnion(boostRoute.capabilities)
        return result
    }

    nonisolated static func supportsAudioDelay(
        route: VideoRoute, hasAudio: Bool, canReanchor: Bool, canReload: Bool
    ) -> Bool {
        hasAudio && canReanchor && (route == .software || (route == .loopback && canReload))
    }

    private var allowsFELConversionOverride = false
    private var allowsVideoUpscalingOverride = false

    public var canChangeVideoUpscaling: Bool {
        allowsVideoUpscalingOverride && status == .ready && engine.isSessionReady && engine.canSeek
            && !engine.isLive && !engine.isSeeking && !outputLoadInProgress
            && outputPolicyReload == nil && engine.sessionReloadRefusal == nil
    }

    nonisolated static func supportsVideoUpscalingChanges(for request: PlaybackRequest) -> Bool {
        !request.suppressOrdinaryWatchReporting && request.externalAudioURL == nil
            && request.discPlayback != .openMenu
            && request.playbackSource?.requiresNetworkFileResolver != true
    }

    public func setVideoUpscaling(_ selection: PlaybackVideoUpscaling) async throws {
        guard canChangeVideoUpscaling else {
            throw AppError.unknown("This playback route cannot change upscaling.")
        }
        let generation = outputLoadGeneration
        outputLoadInProgress = true
        defer {
            if outputLoadGeneration == generation {
                outputLoadInProgress = false
                reconcileLiveDisplayPolicy()
                restoreVolumeBoostIfReady()
            }
        }
        do {
            try await reloadSession(outputPolicy: liveOutputPolicy, videoUpscaling: selection)
            try Task.checkCancellation()
            guard outputLoadGeneration == generation else { throw CancellationError() }
        } catch {
            if outputLoadGeneration == generation, !Task.isCancelled,
               case .failed(let failure) = status {
                onFailure?(failure)
            }
            throw error
        }
    }

    public var canChangeDolbyVisionFELConversion: Bool {
        allowsFELConversionOverride && AppReleaseChannel.current.isBeta
            && AEEngine.OptionalComponent.dolbyVisionFelCurves.isBuiltIn
            && engine.sourceDolbyVisionEnhancementLayerType == "FEL" && engine.videoRoute != .remoteBypass
    }

    deinit {
        progressTimer?.cancel()
        rewindCapacityTask?.cancel()
        liveSourceResetCancellable?.cancel()
        outputPolicyReload?.cancel()
    }

    // MARK: - Callbacks

    public var onProgress: (@MainActor () -> Void)?
    public var onFailure: (@MainActor (AppError) -> Void)?
    public var onDiagnosticPhaseChanged: (@MainActor (PlaybackDiagnosticJournal.Phase) -> Void)?
    public var onEnded: (@MainActor () -> Void)?
    public var onLiveSourceReset: (@MainActor () -> Void)?
    /// Fired after `syncTracks()` re-reads AetherEngine's async-published track
    /// lists, so the VM can repopulate its (otherwise-empty-at-load) options menu.
    public var onTracksChanged: (@MainActor () -> Void)?
    public var onChaptersChanged: (@MainActor () -> Void)?
    public var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)?
    /// Fired with AetherEngine's decoded subtitle cues (text + bitmap), mapped to
    /// Plozz's cue model, so the owned overlay draws them. This is the decoded
    /// read-ahead buffer — the host time-filters it against the playhead.
    public var onSubtitleCues: (@MainActor ([CoreModels.SubtitleCue]) -> Void)?
    private let assRenderer = ASSSubtitleRenderer()
    private var assDocument: ASSSubtitleDocument?
    private var assEvents: [ASSSubtitleEvent] = []
    private var rendersAuthoredASS = true
    /// Fired with AetherEngine's decoded *secondary* (dual-line) subtitle cues,
    /// mapped to Plozz's cue model, so the owned overlay draws a second line from
    /// the container itself — no fetchable sidecar URL needed. This is what makes
    /// dual subtitles work for embedded tracks (e.g. Plex direct-play MKV).
    public var onSecondarySubtitleCues: (@MainActor ([CoreModels.SubtitleCue]) -> Void)?

    // MARK: - Private

    private let engine: AEEngine
    private let networkFileResolver: (any MediaTransportNetworkFileResolving)?
    private let authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)?
    private let readAheadPreference: @MainActor () -> PlaybackReadAhead
    private let liveBufferPreference: @MainActor () -> LivePlaybackBuffer
    private let usesSystemLiveVideoPresentation: Bool
    private let losslessAudioPreference: @MainActor () -> Bool
    private let videoUpscalingPreference: @MainActor () -> VideoUpscaling
    private let boostState: PlaybackVolumeBoost
    private let radioGain = NativePlaybackGainSession()
    private var liveOutputPolicy = LiveChannelOutputPolicy()
    private var outputPolicyReload: Task<Void, Never>?
    private var outputLoadGeneration = UUID()
    private var outputLoadInProgress = false
    private var loadedDisplaySuppression: Bool?
    private var failedDisplaySuppression: Bool?
    private var cancellables = Set<AnyCancellable>()
    private var progressTimer: Task<Void, Never>?
    /// A foreground reload reports its error directly to `PlayerViewModel`.
    /// Suppress the normal engine-failure callback so this recovery attempt
    /// cannot consume the cross-engine/transcode fallback budget too.
    private var suppressFailureCallbackForForegroundReload = false
    /// The leased network source backing the current load (SMB/network-file path
    /// only). Retained so ``drainTransport()`` can await its full shutdown before a
    /// later playback or a stall-recovery retry re-opens, instead of letting deinit
    /// release it asynchronously and racing the fresh open. `nil` for URL-backed
    /// loads.
    private var activeResolvedSource: MediaTransportResolvedSource?
    private var activeTransportReader: TransportIOReader?
    private var activeDiscReader: TransportDiscDirectoryReader?
    #if canImport(DiscNavigation) && canImport(UIKit)
    private let discMenuPresentation = DiscMenuPlaybackState()
    private var discSession: DiscMenuSession?
    public var discMenu: DiscMenuPlaybackState? {
        discMenuPresentation.isActive ? discMenuPresentation : nil
    }
    public func discVideos() async throws -> [DiscVideo] {
        guard let reader = activeDiscReader else { throw CocoaError(.fileReadNoSuchFile) }
        return try await DiscMenuSession.videos(reader: reader)
    }
    #endif
    private var isHoldingDiscStill: Bool {
        #if canImport(DiscNavigation) && canImport(UIKit)
        discSession?.state.isStill == true
        #else
        false
        #endif
    }
    private let scrubStillExtractors = NSHashTable<PlozzigenScrubStillExtractor>.weakObjects()
    #if canImport(UIKit)
    private let videoView: UIView
    #endif

    // MARK: - Init

    public init(
        networkFileResolver: (any MediaTransportNetworkFileResolving)? = nil,
        authenticatedHTTPResolver: (any AuthenticatedHTTPResourceResolving)? = nil,
        usesSystemLiveVideoPresentation: Bool = false,
        readAheadPreference: @escaping @MainActor () -> PlaybackReadAhead = { .default },
        liveBufferPreference: @escaping @MainActor () -> LivePlaybackBuffer = { .default },
        losslessAudioPreference: @escaping @MainActor () -> Bool = { LosslessAudioSettingsStore().load() },
        videoUpscalingPreference: @escaping @MainActor () -> VideoUpscaling = { .off },
        playbackPreferences: PlaybackPreferencesStore? = nil
    ) throws {
        self.engine = try AEEngine()
        // Plozz owns its audio session, and on an E-AC-3/Atmos bitstream-passthrough route the HDMI sink
        // otherwise keeps looping the last MAT frame after we leave playback. The engine defaults this off
        // because it never activates the session itself (AVKit does, per playback), so deactivating is only
        // safe for a host that owns it — which we do.
        engine.deactivatesAudioSessionOnStop = true
        self.networkFileResolver = networkFileResolver
        self.authenticatedHTTPResolver = authenticatedHTTPResolver
        self.readAheadPreference = readAheadPreference
        self.liveBufferPreference = liveBufferPreference
        self.usesSystemLiveVideoPresentation = usesSystemLiveVideoPresentation
        self.losslessAudioPreference = losslessAudioPreference
        self.videoUpscalingPreference = videoUpscalingPreference
        self.boostState = PlaybackVolumeBoost(preferences: playbackPreferences)
        #if os(iOS)
        if usesSystemLiveVideoPresentation { engine.setAirPlayReceiverShowsVideo(true) }
        #endif
        #if canImport(UIKit)
        let surface = AetherPlayerView()
        engine.bind(view: surface)
        self.videoView = surface
        #endif
        installEngineLogMirror()
        observeEngine()
    }

    /// Mirror AetherEngine's own diagnostics (`EngineLog`) to our `PLZSEEK` stdout
    /// channel when seek tracing is on. This surfaces the engine's internal
    /// decisions after the shared URL/credential redaction pass — most
    /// importantly the `seek(to:) ignored: no active session (state=.ended)`
    /// line that proves a backward seek after end-of-media is a no-op. Gated,
    /// so it's free (and unhooked) in normal runs.
    private func installEngineLogMirror() {
        let trace = PlaybackTrace.enabled
        let handoff = HandoffDiagnostics.isEnabled
        guard trace || handoff else { return }
        EngineLog.handler = { line in
            if handoff, let event = Self.passthroughDiagnosticEvent(line) {
                HandoffDiagnostics.emit("aether HDMI event=\(event)")
            }
            let redacted = HandoffDiagnostics.redactedDetail(line)
            if trace { PlaybackTrace.note("AE " + redacted) }
            // Forward AetherEngine's load() phase timings AND display-criteria
            // apply/reset lines to the hand-off telemetry stdout channel, so
            // time-to-first-frame and the panel HDR/DV enter/exit are visible on
            // device (e.g. confirm the panel resets to SDR when a title ends).
            let lowered = line.lowercased()
            let isFailureDetail = [
                "failed", "failure", "error", "starved", "stalled", "watchdog"
            ].contains { lowered.contains($0) }
            // Verbose LagDiag lines are not delivered to the host by the pinned
            // engine. Cached telemetry is journaled separately below.
            let isStallDiag = line.contains("[LagDiag]")
                || (line.contains("[HLSLocalServer]") && line.contains("GET "))
            if handoff,
               line.contains("[TTFF]")
                || line.contains("[VideoGain]")
                || line.contains("[disc]")
                || line.contains("[DisplayCriteria]")
                || isStallDiag
                || isFailureDetail {
                HandoffDiagnostics.emit(
                    "aether " + redacted
                )
            }
        }
    }

    // The raw session log can contain device names. Keep only the routing decision.
    nonisolated static func passthroughDiagnosticEvent(_ line: String) -> String? {
        if line.hasPrefix("[Passthrough]") {
            if line.contains("Continuous Audio Connection is on") { return "continuous-audio-detected" }
            if line.contains("output NOT ready") { return "transport-refused" }
            if line.contains("output ready") { return "transport-ready" }
            if line.contains("frame not packed") { return "packet-dropped" }
        } else if line.hasPrefix("[AetherEngine] bitstream passthrough:") {
            if line.contains("picture needs the native route") { return "native-video-required" }
            if line.contains("takes the software host") { return "bitstream-selected" }
        }
        return nil
    }

    // MARK: - Scrub stills

    func registerScrubStillExtractor(_ extractor: PlozzigenScrubStillExtractor) {
        scrubStillExtractors.add(extractor)
    }

    private func invalidateScrubStills() {
        for extractor in scrubStillExtractors.allObjects { extractor.invalidate() }
        scrubStillExtractors.removeAllObjects()
    }

    /// Still extractor over a host-chosen URL, coupled to this engine's session so
    /// thumbnail decodes yield while the playback pipeline is starved.
    func makeScrubFrameExtractor(url: URL) -> FrameExtractor {
        engine.makeFrameExtractor(url: url)
    }

    /// Still extractor over an independent clone of the loaded source's reader
    /// (network shares), or `nil` before load or when the reader can't clone.
    func makeLoadedSourceFrameExtractor() -> FrameExtractor? {
        engine.makeFrameExtractor()
    }

    // MARK: - VideoEngine Lifecycle

    public private(set) var streamingFailure: StreamingPlaybackFailure?
    private var networkFileOpening: (size: Int64, capture: NetworkFileRequestCapture)?
    private var networkFileFailure: NetworkFilePlaybackEvidence?
    public var networkFilePlaybackEvidence: NetworkFilePlaybackEvidence? {
        networkFileFailure ?? networkFileSnapshot()
    }

    private func networkFileSnapshot(info: PlaybackErrorInfo? = nil, error: Error? = nil) -> NetworkFilePlaybackEvidence? {
        guard let opening = networkFileOpening else { return nil }
        var evidence: NetworkFilePlaybackEvidence
        if let reader = activeTransportReader {
            evidence = reader.playbackEvidence
            if evidence.stage == .engine { evidence.request = opening.capture.snapshot }
            PlozzigenPlaybackFailure.addDecoderEvidence(to: &evidence, info: info, error: error)
        } else {
            evidence = error.map { PlozzigenPlaybackFailure.networkFileError($0, stage: .resolve) } ?? .init(stage: .resolve)
            evidence.fileSize = opening.size
            evidence.transport = opening.capture.transport
            evidence.request = opening.capture.snapshot
        }
        if evidence.request != nil { evidence.transport = .webDAV }
        return evidence
    }

    public func loadArchive(url: URL, httpHeaders: [String: String], requestedDuration: TimeInterval?) async throws {
        // Decoder metadata only: a guide replay is not a library item.
        var request = PlaybackRequest(
            item: .init(id: "guide-archive", title: "", kind: .video, runtime: requestedDuration),
            streamURL: url, sourceProvider: .iptv
        )
        request.suppressOrdinaryWatchReporting = true
        await load(request: request, startPosition: 0, archiveHeaders: httpHeaders)
    }

    public func load(request: PlaybackRequest, startPosition: TimeInterval) async {
        await load(request: request, startPosition: startPosition, archiveHeaders: nil)
    }

    private func load(request: PlaybackRequest, startPosition: TimeInterval, archiveHeaders: [String: String]?) async {
        guard let outputGeneration = await beginOutputLoad() else { return }
        networkFileOpening = nil
        networkFileFailure = nil
        #if PLOZZ_FRAME_ASS
        resetFrameArtwork()
        if !request.isManifestStream, !request.isTranscoding, request.burnedInSubtitleTrackID == nil,
           !request.suppressOrdinaryWatchReporting, request.externalAudioURL == nil,
           request.discPlayback == .playVideo, !request.usesUnidentifiedDiscTimeline,
           SourceDynamicRange.providerHint(from: request.sourceMetadata)?.isHDR != true,
           let select = nextFrameSelection {
            if case .networkDisc = request.playbackSource {} else {
                engine.frameASSSelection = { select(Self.selectableSubtitleTracks(from: $0, route: .software)) }
            }
        }
        nextFrameSelection = nil
        #endif
        allowsFELConversionOverride = Self.supportsFELConversion(for: request)
        allowsVideoUpscalingOverride = Self.supportsVideoUpscalingChanges(for: request)
        #if canImport(DiscNavigation) && canImport(UIKit)
        let outgoingDisc = discSession
        outgoingDisc?.stop()
        await outgoingDisc?.drain()
        discSession = nil
        guard outputLoadGeneration == outputGeneration, !Task.isCancelled else { return }
        discMenuPresentation.reset()
        discMenuPresentation.isActive = request.discPlayback == .openMenu
        #endif
        streamingFailure = nil
        hasReachedSessionReadiness = false
        if let streaming = request.serverRenditionAudioOptions {
            serverRenditionAudio = (
                request.audioTracks,
                streaming.selectedAudio(in: request.audioTracks)?.id
            )
            bypassAudioTask?.cancel()
            bypassAudio = BypassAudio()
        } else {
            serverRenditionAudio = nil
        }
        invalidateScrubStills()
        activeTransportReader?.closeAllReaders()
        activeTransportReader = nil
        if let disc = activeDiscReader {
            activeDiscReader = nil
            disc.closeAllReaders()
            await disc.waitForFinalShutdown()
            guard outputLoadGeneration == outputGeneration, !Task.isCancelled else { return }
        }
        clearASS()
        let outputPolicy = liveOutputPolicy
        defer { finishOutputLoad(outputGeneration, policy: outputPolicy) }
        endLiveAttempt()
        let probeGeneration = probePublicationGate.beginLoad()
        chapters = []
        sourceFormatCancellable?.cancel()
        sourceFormatCancellable = nil
        suppressFailureCallbackForForegroundReload = false
        status = .loading
        isPaused = false
        intendsPause = false
        furthestObservedPosition = startPosition

        var options = onDemandLoadOptions(for: request, outputPolicy: outputPolicy)
        #if os(tvOS)
        if HandoffDiagnostics.isEnabled {
            HandoffDiagnostics.emit("playback HDMI mode=\(request.hdmiAudioPassthrough.rawValue) requested=\(options.audioBitstreamPassthrough)")
        }
        #endif
        if let archiveHeaders {
            options.httpHeaders = archiveHeaders
            options.maxConcurrentSourceRequests = 1
        }
        // Build the native WebVTT renditions so subtitles can travel into a
        // Picture in Picture window, where our own overlay cannot follow: it is a
        // view in this app's hierarchy and the window only carries what is in the
        // video pipeline. The engine renders them DEFAULT=NO / AUTOSELECT=NO, so
        // nothing is selected and nothing double-draws until asked. Styled
        // ASS/SSA keeps the overlay for normal playback; the native copy is plain
        // text, which is the trade for being visible in the window at all.
        options.prepareNativeSubtitles = true
        options.preserveASSMarkup = true
        // Populate the readers at load, so a window opened mid-playback has cues
        // immediately instead of starting with a gap.
        options.eagerNativeSubtitleReaders = true
        // Steer the INITIAL active audio/subtitle track via language preference
        // (no reload). Computed upstream from per-series memory / prefer-original
        // policy. Empty arrays express no preference (container default wins).
        options.preferredAudioLanguages = request.preferredAudioLanguages
        options.preferredSubtitleLanguages = request.preferredSubtitleLanguages
        // The server has already selected/remapped the rendition's streams.
        let audioSourceStreamIndex = request.isTranscoding ? nil : request.preferredAudioTrackID.map(Int32.init)

        var stage = "audioSession"
        do {
            if request.discPlayback == .openMenu {
                guard case .networkDisc = request.playbackSource else {
                    throw MediaTransportError.unsupportedCapability("This source does not expose disc menus")
                }
            }
            try await Self.configureOnDemandAudioSession(outputPolicy: outputPolicy)
            guard probePublicationGate.accepts(probeGeneration), !Task.isCancelled else { return }
            stage = "resolve"
            if case .some(.networkFile(let locator)) = request.playbackSource {
                let capture = NetworkFileRequestCapture()
                networkFileOpening = (locator.representation.size, capture)
                guard let networkFileResolver else {
                    throw MediaTransportError.unsupportedCapability(
                        "network-file playback resolver"
                    )
                }
                let resolvedSource = try await NetworkFileRequestCapture.$current.withValue(capture) {
                    try await networkFileResolver.resolve(locator)
                }
                guard probePublicationGate.accepts(probeGeneration), !Task.isCancelled,
                      outputLoadGeneration == outputGeneration else {
                    await resolvedSource.waitForFinalShutdown()
                    return
                }
                activeResolvedSource = resolvedSource
                stage = "engine.load"
                let formatHint = Self.networkFileFormatHint(for: locator)
                let reader = TransportIOReader(
                    resolvedSource: resolvedSource,
                    discImageProbeEnabled: formatHint == nil
                )
                activeTransportReader = reader
                let source = MediaSource.custom(reader, formatHint: formatHint)
                try await engine.load(
                    source: source,
                    startPosition: startPosition > 0 ? startPosition : nil,
                    options: options,
                    audioSourceStreamIndex: audioSourceStreamIndex
                )
            } else if case .some(.networkDisc(let locator)) = request.playbackSource {
                guard let networkFileResolver else {
                    throw MediaTransportError.unsupportedCapability("network-disc playback resolver")
                }
                let admission = try await networkFileResolver.resolve(locator.anchor)
                guard probePublicationGate.accepts(probeGeneration), !Task.isCancelled else {
                    await admission.waitForFinalShutdown()
                    return
                }
                activeResolvedSource = admission
                let baseReader = TransportDiscDirectoryReader(locator: locator, resolver: networkFileResolver)
                let reader: TransportDiscDirectoryReader
                if let playlist = request.discPlaylistOverride {
                    let playlistPath = String(format: "BDMV/PLAYLIST/%05d.mpls", playlist)
                    guard request.discPlayback == .playVideo, (0...99999).contains(playlist),
                          baseReader.discFiles.contains(where: {
                              $0.path.caseInsensitiveCompare(playlistPath) == .orderedSame
                          }) else {
                        baseReader.closeAllReaders()
                        throw MediaTransportError.unsupportedCapability("Invalid disc playlist selection")
                    }
                    reader = baseReader.selectingPlaylist(playlist)
                    baseReader.close()
                } else {
                    reader = baseReader
                }
                activeDiscReader = reader
                stage = "engine.load"
                if request.discPlayback == .openMenu {
                    #if canImport(DiscNavigation) && canImport(UIKit)
                    let discOptions = options
                    let session = try DiscMenuSession(
                        reader: reader, region: request.discRegionOverride,
                        state: discMenuPresentation,
                        load: { [weak self] selected, position, clip in
                            guard let self, self.outputLoadGeneration == outputGeneration, !Task.isCancelled else {
                                throw CancellationError()
                            }
                            self.resetVolumeBoost()
                            var selectionOptions = discOptions
                            if let clip {
                                let opened = await Task.detached { selected.openDiscFile(clip.path) }.value
                                guard let opened else { throw CocoaError(.fileReadNoSuchFile) }
                                guard !Task.isCancelled, self.outputLoadGeneration == outputGeneration else {
                                    opened.close()
                                    throw CancellationError()
                                }
                                let offset = max(0, position - clip.playlistStart)
                                selectionOptions.nativeSourcePlaybackRange =
                                    min(clip.sourceRange.lowerBound + offset,
                                        clip.sourceRange.upperBound - 1 / 90_000.0)..<clip.sourceRange.upperBound
                                try await self.engine.load(source: .custom(opened, formatHint: "mpegts"),
                                                           options: selectionOptions)
                            } else {
                                try await self.engine.load(
                                    source: .custom(selected), startPosition: position > 0 ? position : nil,
                                    options: selectionOptions
                                )
                            }
                            guard self.outputLoadGeneration == outputGeneration, !Task.isCancelled else {
                                throw CancellationError()
                            }
                            let reachedEnd: Bool
                            if case .ended = self.engine.playbackPhase { reachedEnd = true } else { reachedEnd = false }
                            if reachedEnd || self.intendsPause || self.discMenuPresentation.isStill {
                                self.engine.pause()
                            } else {
                                self.engine.play()
                            }
                            self.publishProbedSourceFacts(
                                format: self.engine.sourceVideoFormat, generation: probeGeneration
                            )
                            self.beginObservingLateSourceFormatChanges(generation: probeGeneration)
                            self.chapters = MediaChapter.normalized(self.engine.mediaChapters.map {
                                MediaChapter(start: $0.startSeconds, title: $0.name)
                            }, duration: self.engine.duration)
                            self.onChaptersChanged?()
                            self.syncTracks()
                            return reachedEnd
                        },
                        pause: { [weak self] in self?.engine.pause() },
                        resume: { [weak self] in self?.engine.play() },
                        isPaused: { [weak self] in self?.intendsPause ?? true },
                        selectAudio: { [weak self] pid in
                            guard let self else { return .pending }
                            if let trackID = Self.discAudioTrackID(
                                pid: pid, tracks: self.engine.audioTracks,
                                activeTrackID: self.engine.activeAudioTrackIndex
                            ), self.engine.activeAudioTrackIndex != trackID {
                                self.engine.selectAudioTrack(index: trackID)
                            }
                            return Self.discAudioSelectionResult(
                                pid: pid, tracks: self.engine.audioTracks,
                                activeTrackID: self.engine.activeAudioTrackIndex,
                                hasPresentedFrame: self.engine.hasFirstFrameReadyForDisplay
                            )
                        },
                        selectSubtitle: { [weak self] pid, enabled in
                            guard let self else { return false }
                            if enabled {
                                let tracks = self.engine.subtitleTracks.filter { $0.mpegTSPID == pid }
                                guard pid >= 0, tracks.count == 1, let track = tracks.first,
                                      let mediaTrack = self.subtitleTracks.first(where: { $0.id == track.id })
                                else { return false }
                                self.applySubtitleTrack(mediaTrack)
                            } else {
                                self.applySubtitleTrack(nil)
                            }
                            return true
                        }
                    )
                    discSession = session
                    try await session.start()
                    guard self.outputLoadGeneration == outputGeneration, !Task.isCancelled else { return }
                    status = .ready
                    return
                    #else
                    throw MediaTransportError.unsupportedCapability("disc menu runtime")
                    #endif
                } else {
                    try await engine.load(
                        source: .custom(reader),
                        startPosition: startPosition > 0 ? startPosition : nil,
                        options: options,
                        audioSourceStreamIndex: audioSourceStreamIndex
                    )
                }
            } else {
                let source = request.playbackSource
                let resolvedURL: URL?
                if case .some(.authenticatedHTTP(let locator)) = source {
                    guard let authenticatedHTTPResolver else {
                        throw MediaTransportError.unsupportedCapability(
                            "authenticated HTTP resolver"
                        )
                    }
                    resolvedURL = try await authenticatedHTTPResolver.resolve(locator)
                } else {
                    resolvedURL = request.streamURL
                        ?? source?.publicURL
                }
                guard let url = resolvedURL else {
                    throw MediaTransportError.invalidInput(reason: "missing playback source")
                }
                // Ordinary VOD load preserves Aether's finite HEVC-in-TS HLS
                // classification; forcing nativeRemoteHLS skips that path.
                options.declaredDurationSeconds = Self.declaredDuration(
                    for: request,
                    sourceURL: url
                )
                if let archiveHeaders, let duration = request.item.runtime, duration.isFinite, duration > 0 {
                    let inspection = PlozzigenLiveSourceProbe()
                    defer { inspection.cancel() }
                    do {
                        if try await inspection.requiresSequentialArchive(url: url, headers: archiveHeaders) {
                            options.sequentialOrigin = true
                            options.declaredDurationSeconds = duration
                        }
                    } catch let error as URLError where error.code != .cancelled {
                        PlozzLog.playback.info("Archive range inspection unavailable; using the decoder's normal open.")
                    }
                    guard outputLoadGeneration == outputGeneration, !Task.isCancelled else { return }
                }
                Self.configureRemoteMatroska(&options, for: request, url: url)
                let boundedProbe = PlozzigenRemoteProbePolicy.apply(to: &options, request: request, url: url)
                if boundedProbe {
                    HandoffDiagnostics.emit("aether PROBE_POLICY kind=bounded-remote-av1")
                }
                stage = "engine.load"
                let probe = try await engine.load(
                    url: url,
                    startPosition: startPosition > 0 ? startPosition : nil,
                    options: options,
                    audioSourceStreamIndex: audioSourceStreamIndex
                )
                if boundedProbe, !PlozzigenRemoteProbePolicy.isComplete(probe, for: request) {
                    guard probePublicationGate.accepts(probeGeneration), !Task.isCancelled else { return }
                    HandoffDiagnostics.emit("aether PROBE_RETRY reason=incomplete-remote-matroska")
                    PlozzLog.playback.info("Bounded remote MKV probe missed required media facts; retrying the full probe.")
                    options.probesize = nil
                    options.maxAnalyzeDuration = nil
                    stage = "engine.fullProbeRetry"
                    try await engine.load(
                        url: url,
                        startPosition: startPosition > 0 ? startPosition : nil,
                        options: options,
                        audioSourceStreamIndex: audioSourceStreamIndex
                    )
                }
            }
            // Engine state can already be `.playing` by the time load returns,
            // which advances the adapter status to `.ready`. Generation truth,
            // not the transient status, fences stop/replacement during the await.
            let engineHasError: Bool
            if case .error = engine.state {
                engineHasError = true
            } else {
                engineHasError = false
            }
            guard probePublicationGate.acceptsLoadCompletion(
                probeGeneration,
                engineHasError: engineHasError
            ) else { return }
            publishProbedSourceFacts(
                format: engine.sourceVideoFormat,
                generation: probeGeneration
            )
            beginObservingLateSourceFormatChanges(generation: probeGeneration)
            chapters = MediaChapter.normalized(engine.mediaChapters.map {
                MediaChapter(start: $0.startSeconds, title: $0.name)
            }, duration: engine.duration)
            onChaptersChanged?()
            #if PLOZZ_FRAME_ASS
            await engine.prerollResumedFrameASS(at: startPosition)
            guard !Task.isCancelled, probePublicationGate.accepts(probeGeneration),
                  outputLoadGeneration == outputGeneration else { return }
            #endif
            engine.play()
            syncTracks()
        } catch is CancellationError {
            return
        } catch {
            guard probePublicationGate.accepts(probeGeneration), outputGeneration == outputLoadGeneration,
                  !Task.isCancelled else { return }
            networkFileFailure = networkFileSnapshot(info: stage == "resolve" ? nil : engine.errorInfo, error: error)
            // Preserve typed error detail rather than collapsing it to a generic
            // localized error code, and journal WHICH stage threw so a fast
            // re-fail on retry is attributable (SMB/registry resolve vs the
            // AetherEngine/localhost load) instead of a bare "unknown".
            let detail = String(describing: error)
            HandoffDiagnostics.emit(
                "aether LOAD_FAILED stage=\(stage) "
                    + "detail=\(HandoffDiagnostics.redactedDetail(detail))"
            )
            PlozzLog.playback.error(
                "Plozzigen load failed at \(stage): "
                    + HandoffDiagnostics.redactedDetail(detail)
            )
            streamingFailure = stage == "audioSession"
                ? NativePlaybackFailure.audioSessionFailure(error)
                : PlozzigenPlaybackFailure.classify(
                    stage == "resolve" ? nil : engine.errorInfo, fallbackError: error
                )
            let err: AppError = error as? AppError ?? .unknown(detail)
            #if canImport(DiscNavigation) && canImport(UIKit)
            if request.discPlayback == .openMenu {
                discMenuPresentation.failure = "The disc menu could not be opened."
                discMenuPresentation.isOpening = false
            }
            #endif
            status = .failed(err)
            onFailure?(err)
        }
    }

    public func loadLive(url: URL, httpHeaders: [String: String]) async {
        await loadLive(url: url, httpHeaders: httpHeaders, localRewind: false)
    }

    public func loadChannel(_ input: LiveChannelInput, localRewind: Bool) async throws {
        try await loadChannel(input, localRewind: localRewind, preparesRewind: false)
    }

    public func promoteLocalRewind() -> Bool {
        guard guideRewindRole == .preview, let generation = liveAttemptGate.activeGeneration, status == .ready, !outputLoadInProgress,
              outputPolicyReload == nil else { return false }
        if engine.videoRoute == .software, softwareRewindNeedsPromotion {
            guard engine.promoteSoftwareLiveDVR() else { return false }
            softwareRewindNeedsPromotion = false
        }
        if engine.videoRoute != .remoteBypass {
            guard setRewindLimits(Self.noRewind, capacity: nil) else { return false }
            renewRewindCapacity(generation)
        }
        guideRewindRole = .watching
        return true
    }

    public func demoteLocalRewind() -> Bool {
        guard guideRewindRole == .watching,
              engine.videoRoute == .remoteBypass || setRewindLimits(Self.noRewind, capacity: nil) else { return false }
        rewindCapacityTask?.cancel()
        rewindCapacityTask = nil
        guideRewindRole = .preview
        return true
    }

    private static let noRewind = LiveDVRLimits(windowSeconds: nil, maximumBytes: 0, minimumFreeBytes: 0)

    @discardableResult
    private func setRewindLimits(_ limits: LiveDVRLimits, capacity: Int64?) -> Bool {
        switch engine.videoRoute {
        case .software: engine.setSoftwareLiveDVRLimits(limits, availableCapacityBytes: capacity)
        case .loopback: engine.setNativeLiveDVRLimits(limits, availableCapacityBytes: capacity)
        default: false
        }
    }

    private func renewRewindCapacity(_ generation: UInt64) {
        rewindCapacityTask?.cancel()
        rewindCapacityTask = Task { [weak self] in
            while !Task.isCancelled {
                let sampledAt = ProcessInfo.processInfo.systemUptime
                let capacity = await Self.rewindVolumeCapacity()
                guard !Task.isCancelled, self?.liveAttemptGate.accepts(generation) == true else { return }
                let limits = LiveDVRLimits(windowSeconds: LiveChannelRewindPolicy.maximumLocalSeconds,
                                           maximumBytes: 2 << 30, minimumFreeBytes: 0, capacityValidUntil: sampledAt + 60)
                self?.setRewindLimits(limits, capacity: capacity)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    @concurrent private static func rewindVolumeCapacity() async -> Int64? {
        do {
            let values = try FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            return values.volumeAvailableCapacity.map(Int64.init)
        } catch {
            PlozzLog.playback.error("Live rewind storage capacity is unavailable")
            return nil
        }
    }

    public func loadChannel(_ input: LiveChannelInput, localRewind: Bool, preparesRewind: Bool) async throws {
        guard case .stream(let url, let headers) = input else { return try await loadChannel(input) }
        await loadLive(url: url, httpHeaders: headers, localRewind: localRewind, preparesRewind: preparesRewind)
    }

    private func loadLive(url: URL, httpHeaders: [String: String], localRewind: Bool, preparesRewind: Bool = false) async {
        guard let outputGeneration = await beginOutputLoad() else { return }
        #if PLOZZ_FRAME_ASS
        resetFrameArtwork()
        nextFrameSelection = nil
        #endif
        allowsFELConversionOverride = false
        serverRenditionAudio = nil
        chapters = []
        streamingFailure = nil
        var outputPolicy = liveOutputPolicy
        defer { finishOutputLoad(outputGeneration, policy: outputPolicy) }
        let liveGeneration = beginLiveAttempt()
        liveScrubThumbnails = nil
        liveScrubThumbnailSource = (url, httpHeaders)
        liveDeliveryFailure = PlaybackDeliveryFailure.state(for: url)
        let probeGeneration = probePublicationGate.beginLoad()
        sourceFormatCancellable?.cancel()
        sourceFormatCancellable = nil
        suppressFailureCallbackForForegroundReload = false
        progressTimer?.cancel()
        progressTimer = nil
        status = .loading
        isPaused = false
        intendsPause = false
        furthestObservedPosition = 0

        var stage: PlaybackFailureDiagnostic.Stage = .load
        do {
            var inspection: PlozzigenLiveSourceProbe.Inspection?
            let declaredHLS = url.pathExtension.lowercased() == "m3u8"
                && LiveTVPlaylistSource.isSupportedURL(url)
            #if os(tvOS)
            let inspectRewind = localRewind || preparesRewind
            #else
            let inspectRewind = localRewind
            #endif
            let needsProbe = PlozzigenLiveSourceProbe.isRequired(for: url) || (inspectRewind && declaredHLS)
            if needsProbe, engine.state != .idle { engine.stop(resetDisplayCriteria: false) }
            let cachedRoute = needsProbe && httpHeaders.isEmpty
                ? await PlozzigenLiveSourceProbe.relayPlaylistRoute(url, forLocalRewind: inspectRewind) : nil
            guard liveAttemptGate.accepts(liveGeneration), !Task.isCancelled else { return }
            if cachedRoute == .native || cachedRoute == .local {
                inspection = .init(format: .hls, localHLS: cachedRoute == .local)
            } else if needsProbe {
                stage = .response
                let probe = PlozzigenLiveSourceProbe()
                liveSourceProbe = probe
                defer {
                    probe.cancel()
                    if liveAttemptGate.accepts(liveGeneration) { liveSourceProbe = nil }
                }
                do {
                    inspection = try await probe.inspect(url: url, headers: httpHeaders, forLocalRewind: inspectRewind,
                                                         cachedRoute: cachedRoute)
                    if declaredHLS, inspection?.format == .other { inspection = .init(format: .hls) }
                } catch where declaredHLS && !Task.isCancelled && liveDeliveryFailure?.error == nil {
                    // Optional window inspection is not playback admission. AVPlayer may have
                    // native delivery/session capabilities that the manifest probe does not.
                    inspection = .init(format: .hls)
                }
                guard liveAttemptGate.accepts(liveGeneration), !Task.isCancelled else { return }
                stage = .load
            }
            outputPolicy = liveOutputPolicy
            let options = liveLoadOptions(httpHeaders: httpHeaders, url: url, sourceFormat: inspection?.format,
                                          localRewind: localRewind, preparesRewind: preparesRewind, ingestHLS: inspection?.localHLS == true,
                                          outputPolicy: outputPolicy)
            softwareRewindNeedsPromotion = options.softwareDVRRetention?.promotionWindowSeconds != nil
            #if os(tvOS)
            guideRewindRole = localRewind ? .watching : preparesRewind ? .preview : nil
            #else
            guideRewindRole = softwareRewindNeedsPromotion ? .preview : nil
            #endif
            // A native HLS video-carriage retry can land on an audio decoder. Its lack
            // of video is not proof of radio, even when the engine skips a known-bad bypass.
            liveDemuxPermitsRadio = !options.nativeRemoteHLS && inspection?.advertisesVideo != true
            try await engine.load(url: url, options: options)
            guard liveAttemptGate.accepts(liveGeneration),
                  probePublicationGate.accepts(probeGeneration), !Task.isCancelled else { return }
            if case .error(let message) = engine.state {
                reportLiveFailure(
                    message,
                    generation: liveGeneration,
                    stage: .load
                )
                return
            }
            beginObservingLateSourceFormatChanges(generation: probeGeneration)
            publishProbedSourceFacts(format: engine.sourceVideoFormat, generation: probeGeneration)
            guard liveAttemptGate.accepts(liveGeneration), !Task.isCancelled else { return }
            stage = .audioSession
            // Aether's load prologue awaits its detached category/multichannel
            // declaration. Activate only after that boundary: the bare
            // AetherPlayerView has no AVPlayerViewController to do it for us,
            // while Aether remains the sole owner of category configuration.
            try await Self.activateLiveAudioSession(
                for: liveGeneration, current: activeLiveAttempt
            )
            guard liveAttemptGate.accepts(liveGeneration), !Task.isCancelled else { return }
            if intendsPause {
                engine.pause()
                isPaused = true
            } else {
                engine.play()
                isPaused = false
            }
            syncTracks()
        } catch is CancellationError {
            // A stop or replacement load owns the session now.
        } catch {
            guard liveAttemptGate.accepts(liveGeneration), !Task.isCancelled else { return }
            let detail: String
            if stage == .load,
               case .error(let message) = engine.state {
                detail = message
            } else {
                detail = String(describing: error)
            }
            reportLiveFailure(
                detail,
                generation: liveGeneration,
                stage: stage,
                fallbackError: error
            )
        }
    }

    /// Scrub previews for the native HLS route, built lazily on first scrub so channel tunes
    /// do not allocate and tear down an unused ephemeral URLSession.
    private var liveScrubThumbnailSource: (url: URL, headers: [String: String])?
    private var liveScrubThumbnails: LiveHLSScrubThumbnails?

    public func liveScrubThumbnail(secondsIntoWindow seconds: TimeInterval, maxWidth: Int) async -> CGImage? {
        if engine.videoRoute != .remoteBypass {
            guard let range = engine.clock.seekableLiveRange else { return nil }
            return await engine.liveScrubThumbnail(atSessionSeconds: range.lowerBound + seconds, maxWidth: maxWidth)
        }
        guard let source = liveScrubThumbnailSource else { return nil }
        let thumbnails = liveScrubThumbnails ?? {
            let created = LiveHLSScrubThumbnails(playlistURL: source.url, headers: source.headers) { [weak self] in
                (self?.engine.currentAVPlayer?.currentItem?.accessLog()?.events.last?.uri).flatMap(URL.init(string:))
            }
            liveScrubThumbnails = created
            return created
        }()
        return await thumbnails.thumbnail(secondsIntoWindow: seconds, maxWidth: maxWidth)
    }

    public func seekToLiveEdge() async {
        await engine.seekToLiveEdge()
    }

    public var supportsConcurrentPlayback: Bool { true }
    public var isAudioOnlyPlaybackReady: Bool {
        guard status == .ready, engine.isSessionReady else { return false }
        if engine.playbackBackend == .audio {
            return liveAttemptGate.activeGeneration == nil || liveDemuxPermitsRadio
        }
        guard liveAttemptGate.activeGeneration != nil, engine.videoRoute == .remoteBypass,
              bypassAudio.permitsRadio, let item = bypassAudio.item, item === engine.currentAVPlayer?.currentItem,
              item.status == .readyToPlay, item.presentationSize == .zero else { return false }
        let tracks = item.tracks
        return tracks.contains { $0.isEnabled && $0.assetTrack?.mediaType == .audio }
            && tracks.allSatisfy { $0.assetTrack != nil && $0.assetTrack?.mediaType != .video }
    }

    public func configureLiveOutput(_ policy: LiveChannelOutputPolicy) {
        if liveOutputPolicy.suppressesDisplayMatching != policy.suppressesDisplayMatching {
            failedDisplaySuppression = nil
        }
        liveOutputPolicy = policy
        engine.volume = policy.isAudible ? 1 : 0
        engine.deactivatesAudioSessionOnStop = !policy.sharesAudioSession
        reconcileLiveDisplayPolicy()
        restoreVolumeBoostIfReady()
    }

    private func beginOutputLoad() async -> UUID? {
        resetVolumeBoost()
        allowsVideoUpscalingOverride = false
        outputLoadGeneration = UUID()
        let generation = outputLoadGeneration
        outputLoadInProgress = true
        loadedDisplaySuppression = nil
        failedDisplaySuppression = nil
        let pending = outputPolicyReload
        outputPolicyReload = nil
        pending?.cancel()
        await pending?.value
        guard outputLoadGeneration == generation, !Task.isCancelled else {
            if outputLoadGeneration == generation { outputLoadInProgress = false }
            return nil
        }
        return generation
    }

    private func finishOutputLoad(_ generation: UUID, policy: LiveChannelOutputPolicy) {
        guard outputLoadGeneration == generation else { return }
        outputLoadInProgress = false
        loadedDisplaySuppression = policy.suppressesDisplayMatching
        reconcileLiveDisplayPolicy()
        restoreVolumeBoostIfReady()
    }

    private func reconcileLiveDisplayPolicy() {
        #if os(tvOS)
        guard !outputLoadInProgress, outputPolicyReload == nil, status == .ready, engine.isSessionReady,
              let loadedDisplaySuppression,
              failedDisplaySuppression != liveOutputPolicy.suppressesDisplayMatching,
              loadedDisplaySuppression != liveOutputPolicy.suppressesDisplayMatching else { return }
        let generation = outputLoadGeneration
        let policy = liveOutputPolicy
        switch engine.updateDisplayMatching(enabled: !policy.suppressesDisplayMatching) {
        case .applied:
            self.loadedDisplaySuppression = policy.suppressesDisplayMatching
            return
        case .notReady:
            return
        case .requiresReload:
            break
        }
        outputPolicyReload = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if outputLoadGeneration == generation {
                    outputPolicyReload = nil
                    reconcileLiveDisplayPolicy()
                }
            }
            guard outputLoadGeneration == generation, !Task.isCancelled,
                  liveOutputPolicy.suppressesDisplayMatching == policy.suppressesDisplayMatching else { return }
            do {
                // HDR output changes still need a pipeline rebuild.
                try await reloadSession(outputPolicy: policy)
                guard outputLoadGeneration == generation, !Task.isCancelled else { return }
                self.loadedDisplaySuppression = policy.suppressesDisplayMatching
            } catch is CancellationError {
                // A newer source, stop or foreground teardown owns playback.
            } catch {
                guard outputLoadGeneration == generation, !Task.isCancelled else { return }
                let failure = (error as? AppError) ?? .unknown(String(describing: error))
                failedDisplaySuppression = policy.suppressesDisplayMatching
                PlozzLog.playback.error("Channel display policy could not be applied")
                onFailure?(failure)
            }
        }
        #endif
    }

    nonisolated static func supportsFELConversion(for request: PlaybackRequest) -> Bool {
        !request.suppressOrdinaryWatchReporting && request.externalAudioURL == nil
            && request.discPlayback != .openMenu
    }

    nonisolated static func configureRemoteMatroska(
        _ options: inout LoadOptions, for request: PlaybackRequest, url: URL
    ) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              request.deliveryMode == .directPlay || request.deliveryMode == .plozzigen,
              !request.isManifestStream, !request.isTranscoding, !request.suppressOrdinaryWatchReporting,
              request.discPlayback == .playVideo, request.externalAudioURL == nil,
              let metadata = request.localRemuxSource?.sourceMetadata ?? request.sourceMetadata,
              ["matroska", "mkv"].contains(metadata.container?.lowercased() ?? ""),
              let video = metadata.video, let codec = videoCodec(video.codec) else { return }
        // Long HEVC keyframe intervals can outlast the startup watchdog even with shorter cuts.
        options.progressiveSegmentDelivery = codec == .hevc
        guard codec == .h264 || codec == .hevc, !options.isLive, !options.sequentialOrigin,
              request.sourceProvider != .iptv, !request.usesUnidentifiedDiscTimeline,
              !request.item.isTrailer, !request.item.isYouTubeTrailer else { return }
        // Aether bounds only a resumed open, not subsequent range requests.
        options.boundsResumedHeadFetch = true
        // At 16 Mbps a four-second cut is already 8 MB. Only Automatic scales
        // its segment count to preserve the buffer duration when cuts shrink.
        if options.forwardBufferSegments == nil, let bitrate = video.bitrate, bitrate >= 16_000_000 {
            options.vodSegmentDuration = 1
        }
    }

    func onDemandLoadOptions(
        for request: PlaybackRequest, outputPolicy: LiveChannelOutputPolicy = .init()
    ) -> LoadOptions {
        let source = request.playbackSource
        let isLocalFile: Bool
        if request.playbackSource?.requiresNetworkFileResolver == true {
            isLocalFile = false
        } else if case .authenticatedHTTP = source {
            isLocalFile = false
        } else {
            isLocalFile = (request.streamURL ?? source?.publicURL)?.isFileURL == true
        }
        var options = Self.onDemandLoadOptions(
            losslessAudioEnabled: losslessAudioPreference(),
            dolbyVisionFELConversion: request.dolbyVisionFELConversion
                && Self.supportsFELConversion(for: request),
            videoUpscaling: request.discPlayback == .openMenu || request.externalAudioURL != nil
                ? .off : request.videoUpscaling ?? ContentClassifier.videoUpscaling(
                    videoUpscalingPreference(), for: request.item
                ),
            outputPolicy: outputPolicy,
            readAhead: isLocalFile || request.suppressOrdinaryWatchReporting
                ? .default : readAheadPreference()
        )
        #if os(tvOS)
        if outputPolicy.isAudible, !outputPolicy.sharesAudioSession,
           !request.suppressOrdinaryWatchReporting, !request.item.isTrailer, !request.item.isYouTubeTrailer,
           request.externalAudioURL == nil, request.sourceProvider != .iptv, !request.usesUnidentifiedDiscTimeline {
            options.audioBitstreamPassthrough = request.hdmiAudioPassthrough != .off
            options.audioBitstreamPassthroughLossless = request.hdmiAudioPassthrough == .includeLossless
        }
        #endif
        return options
    }

    nonisolated static func onDemandLoadOptions(
        losslessAudioEnabled: Bool = LosslessAudioSettingsStore.defaultEnabled,
        dolbyVisionFELConversion: Bool = false,
        videoUpscaling: PlaybackVideoUpscaling = .init(.default),
        outputPolicy: LiveChannelOutputPolicy = .init(),
        readAhead: PlaybackReadAhead = .default
    ) -> LoadOptions {
        var options = LoadOptions(
            matchContentEnabled: true,
            audioBridgeMode: losslessAudioEnabled ? .lossless : .surroundCompat
        )
        // Only the verified remote-file route opts into progressive segments.
        options.progressiveSegmentDelivery = false
        // Plozz displays server thumbnails or extracts a frame on demand; it never uses the idle preview cache.
        options.generatesBackgroundScrubPreviews = false
        options.objectAudioRendering = .off
        options.readsContainerAttachmentsAtOpen = true
        options.preferDualLayerDolbyVision = false
        let convertsFEL = dolbyVisionFELConversion && AppReleaseChannel.current.isBeta
            && AEEngine.OptionalComponent.dolbyVisionFelCurves.isBuiltIn
        options.foldsDolbyVisionFEL = convertsFEL
        options.dolbyVisionHandling = convertsFEL ? .profile7KnownLayers : .profile7MELOnly
        applyVideoUpscaling(videoUpscaling, to: &options)
        // Aether uses approximately four-second segments and clamps the maximum
        // to 2,700, retaining its free-space budget and producer backpressure.
        switch readAhead {
        case .automatic: options.forwardBufferSegments = nil
        case .oneMinute: options.forwardBufferSegments = 15
        case .fiveMinutes: options.forwardBufferSegments = 75
        case .tenMinutes: options.forwardBufferSegments = 150
        case .maximumAvailable: options.forwardBufferSegments = 2_700
        }
        // Explicit durations may exceed the automatic 2 GiB cap. The engine still
        // clamps this request to its available-space limit and shared retention ledger.
        options.sessionCacheByteBudget = readAhead == .automatic ? nil : Int.max
        applyLiveOutputPolicy(outputPolicy, to: &options)
        return options
    }

    func liveLoadOptions(
        httpHeaders: [String: String], url: URL? = nil,
        sourceFormat: PlozzigenLiveSourceProbe.Format? = nil,
        localRewind: Bool = false, preparesRewind: Bool = false, ingestHLS: Bool = false, outputPolicy: LiveChannelOutputPolicy = .init()
    ) -> LoadOptions {
        let buffer = liveBufferPreference()
        liveStartupBuffer = buffer
        return Self.liveLoadOptions(
            httpHeaders: httpHeaders, url: url, sourceFormat: sourceFormat,
            localRewind: localRewind, preparesRewind: preparesRewind, ingestHLS: ingestHLS,
            usesSystemLiveVideoPresentation: usesSystemLiveVideoPresentation,
            buffer: buffer, losslessAudioEnabled: losslessAudioPreference(),
            videoUpscaling: videoUpscalingPreference(), outputPolicy: outputPolicy
        )
    }

    nonisolated static func liveLoadOptions(
        httpHeaders: [String: String], url: URL? = nil,
        sourceFormat: PlozzigenLiveSourceProbe.Format? = nil,
        localRewind: Bool = false, preparesRewind: Bool = false, ingestHLS: Bool = false,
        usesSystemLiveVideoPresentation: Bool = false,
        buffer: LivePlaybackBuffer = .default,
        losslessAudioEnabled: Bool = LosslessAudioSettingsStore.defaultEnabled,
        videoUpscaling: VideoUpscaling = .default, outputPolicy: LiveChannelOutputPolicy = .init()
    ) -> LoadOptions {
        let suffix = url?.pathExtension.lowercased() ?? ""
        let format = sourceFormat ?? (["ts", "m2ts", "mts"].contains(suffix)
            ? .transportStream : suffix == "m3u8" ? .hls : .other)
        let usesRewindIngest = ingestHLS && (localRewind || preparesRewind)
        // A bypass does not spool. Keep the duration in its options so an engine-initiated
        // reroute onto ingest still honors the watched pane's policy.
        // A wireless receiver fetches a bypass URL itself. Ingest phone-owned IPTV
        // relays locally so only the engine's receiver-facing media playlist travels.
        let receiverNeedsRelay = usesSystemLiveVideoPresentation && url.flatMap { PlaybackDeliveryFailure.state(for: $0) } != nil
        let fastRelayJoin = receiverNeedsRelay && buffer == .automatic && outputPolicy.allowsFastJoin
        var options = LoadOptions(
            httpHeaders: httpHeaders,
            audioBridgeMode: losslessAudioEnabled ? .lossless : .surroundCompat,
            isLive: true,
            dvrWindowSeconds: localRewind ? LiveChannelRewindPolicy.maximumLocalSeconds : nil,
            // Raw live sources have no existing HLS window to fill the initial
            // holdback; long GOPs can otherwise outlast AVPlayer's playlist timeout.
            liveJoinProfile: format == .transportStream || usesRewindIngest || fastRelayJoin ? .fastZap : .standard,
            liveEdgeCushionSeconds: buffer.seconds,
            nativeRemoteHLS: format == .hls && !receiverNeedsRelay && !usesRewindIngest,
            nativeRemoteHLSIngestFallback: true
        )
        options.progressiveSegmentDelivery = false
        options.foldsDolbyVisionFEL = false
        options.readsContainerAttachmentsAtOpen = true
        options.dolbyVisionHandling = .profile7MELOnly
        options.liveFastJoin = outputPolicy.allowsFastJoin && buffer == .automatic
        #if os(tvOS)
        if options.liveFastJoin && format == .transportStream {
            options.prefersDirectLiveH264 = true
        }
        // Even an HLS or unknown container can ultimately land on the software decoder.
        let needsGuideCushion = localRewind || preparesRewind
        #else
        // Mobile keeps native video available for AirPlay and its existing retention policy.
        let needsGuideCushion = !localRewind && preparesRewind && options.liveFastJoin && format == .transportStream
        #endif
        if localRewind || needsGuideCushion {
            // A fixed-delay feeder needs its lead plus Aether's 15-second GOP margin even with history off.
            let cushion = needsGuideCushion ? (buffer.seconds.map { $0 + 15 } ?? 6) : 0
            // Bound fixed-delay playback by time and the engine's volume budget, not an assumed bitrate.
            let bytes = needsGuideCushion ? (buffer.seconds == nil ? 24 << 20 : 2 << 30) : 0
            let armOnSelect = !localRewind && options.liveFastJoin
            if !localRewind, !armOnSelect { options.dvrWindowSeconds = cushion }
            options.softwareDVRRetention = .init(startupMaximumBytes: localRewind ? 2 << 30 : bytes,
                playbackCushionBytes: bytes, playbackCushionSeconds: cushion,
                promotionWindowSeconds: armOnSelect ? LiveChannelRewindPolicy.maximumLocalSeconds : nil)
        }
        applyLiveOutputPolicy(outputPolicy, to: &options)
        // Upscaling draws on the phone's software surface, not the receiver's AVPlayer.
        applyVideoUpscaling(PlaybackVideoUpscaling(usesSystemLiveVideoPresentation ? .off : videoUpscaling), to: &options)
        return options
    }

    private nonisolated static func applyVideoUpscaling(_ selection: PlaybackVideoUpscaling, to options: inout LoadOptions) {
        options.upscalesLowResolutionVideo = selection != .off
        options.upscalesFullHDVideo = selection == .standard || selection == .animation
        switch selection {
        case .automatic(let isAnimation):
            options.limitsUpscalingTo720p = true
            options.upscaleScaler = isAnimation ? .lineArt : .automatic
        case .off, .standard, .animation:
            options.limitsUpscalingTo720p = false
            options.upscaleScaler = selection == .animation ? .lineArt : .automatic
        }
    }

    nonisolated static func applyLiveOutputPolicy(_ policy: LiveChannelOutputPolicy, to options: inout LoadOptions) {
        #if os(tvOS)
        if policy.sharesAudioSession || !policy.isAudible {
            options.audioBitstreamPassthrough = false
            options.audioBitstreamPassthroughLossless = false
        }
        #endif
        options.preparesNativeHLSVolumeGain = !policy.sharesAudioSession
        #if os(tvOS)
        options.displayCriteriaOwner = policy.suppressesDisplayMatching ? .host : .engine
        #endif
        options.suppressDisplayCriteria = policy.suppressesDisplayMatching
        options.matchContentEnabled = !policy.suppressesDisplayMatching
    }

    private nonisolated static func configureOnDemandAudioSession(
        outputPolicy: LiveChannelOutputPolicy
    ) async throws {
        guard outputPolicy.isAudible, !outputPolicy.sharesAudioSession else { return }
        try Task.checkCancellation()
        #if os(iOS) || os(tvOS)
        // Browsing previews mix with other audio, which resets routeSharingPolicy
        // to .default while leaving category at .playback. Restore .longFormAudio
        // on tvOS so HomePod / AirPlay 2 buffered A/V sync stays coordinated.
        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            #if os(tvOS)
            let policy: AVAudioSession.RouteSharingPolicy = .longFormAudio
            #else
            let policy = session.category == .playback ? session.routeSharingPolicy : .default
            #endif
            try session.setCategory(.playback, mode: .moviePlayback, policy: policy, options: [])
        }.value
        #endif
        try Task.checkCancellation()
    }

    nonisolated static func activateLiveAudioSession(
        for generation: UInt64, current: OSAllocatedUnfairLock<UInt64?>,
        activate: @escaping @Sendable () throws -> Void = {
            #if os(iOS) || os(tvOS)
            try AVAudioSession.sharedInstance().setActive(true)
            #endif
        }
    ) async throws {
        try Task.checkCancellation()
        #if os(iOS) || os(tvOS)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask(priority: .userInitiated) {
                // Stop and channel replacement use this same lock. Neither can
                // invalidate the attempt between admission and setActive(true).
                try current.withLock { active in
                    try Task.checkCancellation()
                    guard active == generation else { throw CancellationError() }
                    try activate()
                }
            }
            try await group.waitForAll()
        }
        #endif
        try Task.checkCancellation()
    }

    nonisolated static func livePhase(
        _ phase: PlaybackPhase
    ) -> LiveChannelEnginePhase {
        switch phase {
        case .idle: .idle
        case .loading: .loading
        case .playing: .playing
        case .paused: .paused
        case .seeking: .seeking
        case .rebuffering: .rebuffering
        case .stalled(let reconnecting): .stalled(reconnecting: reconnecting)
        case .ended: .ended
        case .error: .failed
        }
    }

    nonisolated static func liveRoute(
        _ route: VideoRoute
    ) -> LiveChannelEngineRoute {
        switch route {
        case .none: .none
        case .remoteBypass: .nativeHLS
        case .loopback: .localHLS
        case .software: .software
        case .audio: .audio
        }
    }

    private var liveFailureDiagnostic: PlaybackFailureAttempt?
    private var liveDeliveryFailure: PlaybackDeliveryFailure?
    private var liveFailureCaptureTask: Task<Void, Never>?
    private var liveSourceProbe: PlozzigenLiveSourceProbe?
    private enum GuideRewindRole { case preview, watching }
    private var guideRewindRole: GuideRewindRole?
    private var softwareRewindNeedsPromotion = false
    private var rewindCapacityTask: Task<Void, Never>?
    private var liveDemuxPermitsRadio = false

    public var livePlaybackFailureDiagnostic: PlaybackFailureDiagnostic? {
        liveFailureDiagnostic?.diagnostic ?? liveDeliveryFailure?.diagnostic
    }

    public var isCapturingLiveFailureDiagnostic: Bool {
        guard liveAttemptGate.activeGeneration != nil, liveFailureDiagnostic?.diagnostic == nil else { return false }
        // The phase can reach the guide before Combine delivers the error callback.
        if case .error = engine.state { return true }
        return liveFailureCaptureTask != nil
    }

    private func beginLiveAttempt() -> UInt64 {
        guideRewindRole = nil
        rewindCapacityTask?.cancel()
        rewindCapacityTask = nil
        liveDemuxPermitsRadio = false
        liveStartupBuffer = .default
        liveScrubThumbnails = nil
        liveScrubThumbnailSource = nil
        liveSourceProbe?.cancel()
        liveSourceProbe = nil
        liveFailureCaptureTask?.cancel()
        liveFailureCaptureTask = nil
        let generation = liveAttemptGate.begin()
        activeLiveAttempt.withLock { $0 = generation }
        liveFailureDiagnostic = PlaybackFailureDiagnostics.shared.begin(
            layer: .liveEngine, content: .live, captureForPresentation: true
        )
        liveSourceResetCancellable?.cancel()
        liveSourceResetCancellable = engine.liveSourceReset
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                guard let self,
                      self.liveAttemptGate.accepts(generation) else {
                    return
                }
                self.onLiveSourceReset?()
            }
        return generation
    }

    private func endLiveAttempt() {
        guideRewindRole = nil
        rewindCapacityTask?.cancel()
        rewindCapacityTask = nil
        liveStartupBuffer = .default
        liveScrubThumbnails = nil
        liveScrubThumbnailSource = nil
        liveSourceProbe?.cancel()
        liveSourceProbe = nil
        liveFailureCaptureTask?.cancel()
        liveFailureCaptureTask = nil
        liveAttemptGate.invalidate()
        activeLiveAttempt.withLock { $0 = nil }
        liveFailureDiagnostic = nil
        liveDeliveryFailure = nil
        liveSourceResetCancellable?.cancel()
        liveSourceResetCancellable = nil
    }

    private func reportLiveFailure(
        _ detail: String,
        generation: UInt64,
        stage: PlaybackFailureDiagnostic.Stage,
        fallbackError: Error? = nil
    ) {
        guard liveAttemptGate.consumeFailure(for: generation) else { return }
        // A queued state publication may outlive its errorInfo. Never classify
        // an older message using a replacement session's failure.
        let info = stage == .response ? nil : engine.errorInfo.flatMap { $0.message == detail ? $0 : nil }
        let classification = PlozzigenLiveFailure.diagnostic(info)
        let redacted = HandoffDiagnostics.redactedDetail(detail)
        HandoffDiagnostics.emit(
            "aether LIVE_FAILED stage=\(stage) \(classification) detail=\(redacted)"
        )
        PlozzLog.playback.error(
            "Plozzigen live playback failed at \(stage): \(classification) \(redacted)"
        )
        let item = stage == .response ? nil : engine.currentAVPlayerItem
        let route = stage == .response ? nil
            : PlaybackFailureEvidence.Route(rawValue: Self.liveRoute(engine.videoRoute).rawValue)
        let firstFrameReady = stage != .response && engine.hasFirstFrameReadyForDisplay
        let delivery = liveDeliveryFailure
        liveFailureCaptureTask = Task { [weak self] in
            var evidence = await NativePlaybackFailureCapture.shared.capture(
                item: item, fallbackError: fallbackError as NSError?
            )
            guard let self, !Task.isCancelled, self.liveAttemptGate.accepts(generation) else { return }
            evidence.route = route
            evidence.firstFrameReady = firstFrameReady
            evidence.delivery = delivery?.evidence
            PlozzigenLiveFailure.record(
                info, attempt: self.liveFailureDiagnostic, stage: stage, fallbackError: fallbackError,
                evidence: evidence, deliveryDiagnostic: delivery?.diagnostic
            )
            let error = PlozzigenLiveFailure.appError(
                info, deliveryFailure: delivery?.error, fallbackError: fallbackError
            )
            self.status = .failed(error)
            self.onFailure?(error)
        }
    }

    /// Optional container short-name hint for the demuxer probe, derived from the
    /// typed locator. nil lets AetherEngine probe from content.
    private static func networkFileFormatHint(for locator: NetworkFileLocator) -> String? {
        switch locator.formatHint.container
            ?? (locator.relativePath as NSString).pathExtension.lowercased() {
        case "mkv":                 return "matroska"
        case "webm":                return "webm"
        case "mp4", "m4v", "mov":   return "mp4"
        case "ts", "m2ts", "mts":   return "mpegts"
        case "avi":                 return "avi"
        default:                    return nil
        }
    }

    static func declaredDuration(
        for request: PlaybackRequest,
        sourceURL: URL
    ) -> TimeInterval? {
        guard sourceURL.isFileURL,
              let runtime = request.item.runtime,
              runtime.isFinite,
              runtime > 0 else {
            return nil
        }
        return runtime
    }

    public func play() {
        intendsPause = false
        #if canImport(DiscNavigation) && canImport(UIKit)
        discSession?.setPaused(false)
        if discSession?.state.isStill == true { return }
        #endif
        engine.play()
        isPaused = false
    }

    public func pause() {
        intendsPause = true
        #if canImport(DiscNavigation) && canImport(UIKit)
        discSession?.setPaused(true)
        #endif
        engine.pause()
        isPaused = true
    }

    public func reloadAfterForeground() async throws {
        if let pending = outputPolicyReload {
            await pending.value
            try Task.checkCancellation()
            if case .failed(let error) = status { throw error }
            return
        }
        let generation = outputLoadGeneration
        let policy = liveOutputPolicy
        outputLoadInProgress = true
        defer {
            if outputLoadGeneration == generation {
                outputLoadInProgress = false
                reconcileLiveDisplayPolicy()
                restoreVolumeBoostIfReady()
            }
        }
        try await reloadSession(outputPolicy: policy)
        if outputLoadGeneration == generation {
            loadedDisplaySuppression = policy.suppressesDisplayMatching
        }
    }

    private func reloadSession(
        outputPolicy: LiveChannelOutputPolicy, videoUpscaling: PlaybackVideoUpscaling? = nil
    ) async throws {
        try Task.checkCancellation()
        let probeGeneration = probePublicationGate.currentGeneration
        guard probePublicationGate.accepts(probeGeneration) else { return }
        // AetherEngine resets sourceVideoFormat to its provisional `.sdr` value
        // while rebuilding. Suspend publication until the reload probe completes.
        sourceFormatCancellable?.cancel()
        sourceFormatCancellable = nil
        suppressFailureCallbackForForegroundReload = true
        defer { suppressFailureCallbackForForegroundReload = false }
        status = .loading
        do {
            try Task.checkCancellation()
            let resumesPlaying = !intendsPause
            let correction = try await engine.reloadAtCurrentPosition { options in
                Self.applyLiveOutputPolicy(outputPolicy, to: &options)
                if let videoUpscaling { Self.applyVideoUpscaling(videoUpscaling, to: &options) }
                options.autoplay = resumesPlaying
            }
            // Autoplay alone can be session-owned and return without rebuilding.
            // This caller asked for actual recovery, not just an option change.
            if !correction.rebuilt { try await engine.reloadAtCurrentPosition() }
            try Task.checkCancellation()
            // Custom-source reloads report failure through `state = .error` and
            // return normally. Drain the adapter's queued Combine delivery, then
            // inspect engine truth before declaring recovery successful.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async { continuation.resume() }
            }
            guard probePublicationGate.accepts(probeGeneration) else { return }
            if case .error(let message) = engine.state {
                throw AppError.unknown(message)
            }
            if rewindCapacityTask != nil, let generation = liveAttemptGate.activeGeneration {
                renewRewindCapacity(generation)
            }
            publishProbedSourceFacts(
                format: engine.sourceVideoFormat,
                generation: probeGeneration
            )
            beginObservingLateSourceFormatChanges(generation: probeGeneration)
            syncTracks()
            if intendsPause {
                engine.pause()
                isPaused = true
            } else {
                engine.play()
                isPaused = false
            }
            status = .ready
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard probePublicationGate.accepts(probeGeneration) else { return }
            let appError = (error as? AppError) ?? .unknown(String(describing: error))
            status = .failed(appError)
            throw appError
        }
    }

    public func seek(to seconds: TimeInterval) async {
        resetASSFrameForSeek()
        #if canImport(DiscNavigation) && canImport(UIKit)
        let seekingDisc = discSession
        let seekGeneration = seekingDisc?.beginSeek()
        defer {
            if let seekGeneration { seekingDisc?.endSeek(generation: seekGeneration) }
        }
        #endif
        await engine.seek(to: seconds)
    }

    public func seek(to seconds: TimeInterval, kind: VideoSeekKind) async {
        PlaybackTrace.note("engine.seek BEGIN target=\(String(format: "%.2f", seconds)) kind=\(kind) state=\(engine.state) curr=\(String(format: "%.2f", currentTime)) dur=\(String(format: "%.2f", duration))")
        await seek(to: seconds)
        PlaybackTrace.note("engine.seek END   target=\(String(format: "%.2f", seconds)) state=\(engine.state) curr=\(String(format: "%.2f", currentTime))")
    }

    public func stop() {
        stopEngine(resetDisplayCriteria: true)
    }

    /// Same-dynamic-range hand-off: when asked to preserve the display mode, stop
    /// AetherEngine WITHOUT nil-ing `preferredDisplayCriteria`, so the panel stays
    /// in its current mode. The incoming episode's engine re-applies the same
    /// criteria, so tvOS performs no re-sync (no DV→SDR→DV or 24→60→24 Hz flap).
    public func stop(preserveDisplayMode: Bool) {
        stopEngine(resetDisplayCriteria: !preserveDisplayMode)
    }

    private func stopEngine(resetDisplayCriteria: Bool) {
        networkFileOpening = nil
        networkFileFailure = nil
        resetVolumeBoost()
        #if PLOZZ_FRAME_ASS
        resetFrameArtwork()
        nextFrameSelection = nil
        #endif
        allowsFELConversionOverride = false
        allowsVideoUpscalingOverride = false
        #if canImport(DiscNavigation) && canImport(UIKit)
        discSession?.stop()
        discMenuPresentation.isActive = false
        #endif
        chapters = []
        serverRenditionAudio = nil
        liveScrubThumbnails = nil
        liveScrubThumbnailSource = nil
        bypassAudioTask?.cancel()
        bypassAudioTask = nil
        bypassAudio = BypassAudio()
        invalidateScrubStills()
        activeTransportReader?.closeAllReaders()
        activeTransportReader = nil
        activeDiscReader?.closeAllReaders()
        clearASS()
        nativeSubtitleOutput?.detach()
        nativeSubtitleOutput = nil
        nativeSubtitleItem = nil
        nativeSubtitleSelectionID = nil
        outputLoadGeneration = UUID()
        outputPolicyReload?.cancel()
        outputPolicyReload = nil
        outputLoadInProgress = false
        loadedDisplaySuppression = nil
        failedDisplaySuppression = nil
        endLiveAttempt()
        probePublicationGate.invalidate()
        sourceFormatCancellable?.cancel()
        sourceFormatCancellable = nil
        progressTimer?.cancel()
        progressTimer = nil
        engine.stop(resetDisplayCriteria: resetDisplayCriteria && !liveOutputPolicy.sharesAudioSession)
        status = .idle
        intendsPause = true
        isPaused = true
    }

    /// Awaits the full shutdown of the leased network source (if any) before
    /// returning, so later playback and stall-recovery retries re-open against a
    /// fully drained session/cursor rather than racing the old one's asynchronous
    /// deinit release. No-op for URL-backed loads (nothing leased). Call after
    /// `stop()`.
    public func drainTransport() async {
        #if canImport(DiscNavigation) && canImport(UIKit)
        await discSession?.drain()
        discSession = nil
        #endif
        let source = activeResolvedSource
        activeResolvedSource = nil
        let disc = activeDiscReader
        activeDiscReader = nil
        await disc?.waitForFinalShutdown()
        await source?.waitForFinalShutdown()
    }

    // MARK: - Tunables

    public func setPlaybackSpeed(_ rate: Double) {
        engine.setRate(Float(rate))
    }

    public var maximumPlaybackSpeed: Double { Double(engine.maxSupportedRate) }

    public var volumeBoost: PlayerVolumeBoost { boostState.applied }
    public var spatialBoostPrompt: SpatialBoostPrompt? { boostState.prompt }
    private func resetVolumeBoost() {
        radioGain.stop()
        engine.setVideoVolumeGain(1)
        boostState.reset()
    }

    private var boostRoute: PlaybackVolumeBoost.Route {
        guard !liveOutputPolicy.sharesAudioSession else { return .unavailable }
        if engine.nativeAudioOnlyPlayer != nil { return radioGain.route }
        if engine.supportsVideoVolumeGain { return .ordinary }
        if engine.supportsSurroundVideoVolumeGain, let id = engine.selectedSpatialGainTrackID { return .spatial(id) }
        return .unavailable
    }

    public func setVolumeBoost(_ boost: PlayerVolumeBoost, replacingSpatialAudio: Bool = false) {
        guard !outputLoadInProgress, discMenu?.isOpening != true else { return }
        boostState.select(boost, replacingSpatial: replacingSpatialAudio, route: boostRoute, apply: applyVolumeBoost)
        restoreVolumeBoostIfReady()
        HandoffDiagnostics.emit(
            "audio BOOST requested=\(boost.rawValue) spatial=\(replacingSpatialAudio)"
                + " prompt=\(boostState.prompt != nil) applied=\(boostState.applied.rawValue)"
        )
    }

    public func resolveSpatialBoost(_ prompt: SpatialBoostPrompt, keepOn: Bool) {
        guard !outputLoadInProgress, discMenu?.isOpening != true else { return }
        boostState.resolve(prompt, keepOn: keepOn, route: boostRoute)
        restoreVolumeBoostIfReady()
        HandoffDiagnostics.emit("audio BOOST keepOn=\(keepOn) applied=\(boostState.applied.rawValue)")
    }

    private func restoreVolumeBoostIfReady() {
        guard !outputLoadInProgress else { return }
        if !liveOutputPolicy.sharesAudioSession, let player = engine.nativeAudioOnlyPlayer, let item = player.currentItem {
            radioGain.bind(player: player, item: item, isHLS: NativeItemVolumeGain.isHLS(item),
                           reader: PlozzigenNativeGain.read) { [weak self] in self?.restoreVolumeBoostIfReady() }
        } else {
            radioGain.stop()
        }
        let previous = boostState.applied
        if boostState.refresh(route: boostRoute, apply: applyVolumeBoost, amplitude: {
            radioGain.appliedAmplitude ?? engine.appliedSoftwareVideoGain ?? engine.appliedStreamingVideoGain
        }) {
            if previous != boostState.applied {
                HandoffDiagnostics.emit("audio BOOST applied=\(boostState.applied.rawValue) previous=\(previous.rawValue)")
            }
            onTracksChanged?()
        }
    }

    private func applyVolumeBoost(_ boost: PlayerVolumeBoost, spatial: Bool = false) -> Bool {
        if engine.nativeAudioOnlyPlayer != nil { return radioGain.set(boost, spatial: spatial) }
        return spatial && engine.supportsSurroundVideoVolumeGain
            ? engine.setSurroundVideoVolumeGain(boost.amplitude) : engine.setVideoVolumeGain(boost.amplitude)
    }

    public func setAudioDelay(_ seconds: TimeInterval) {
        guard capabilities.contains(.audioDelay) else { return }
        engine.setAudioDelay(seconds)
    }
    public var audioDelaySeconds: TimeInterval { engine.audioDelaySeconds }
    public func setAudioDelayLive(_ seconds: TimeInterval) -> Bool {
        guard capabilities.contains(.audioDelay), engine.canAdjustAudioDelayLive,
              !engine.isSeeking, !outputLoadInProgress, outputPolicyReload == nil else { return false }
        return engine.setAudioDelayLive(seconds)
    }
    public func setSubtitleDelay(_ seconds: TimeInterval) {}
    public func setDialogEnhanceEnabled(_ enabled: Bool) {}

    // MARK: - Tracks

    public func selectAudioTrack(_ track: MediaTrack?) {
        guard let track else { return }
        #if canImport(DiscNavigation) && canImport(UIKit)
        if let discSession {
            guard let pid = engine.audioTracks.first(where: { $0.id == track.id })?.mpegTSPID else {
                discMenuPresentation.notice = "The selected audio track has no disc identity."
                return
            }
            discSession.chooseTrack(pid: pid, subtitle: false) { [weak self] in
                self?.engine.selectAudioTrack(index: track.id)
            }
            return
        }
        #endif
        if let serverRenditionAudio {
            if track.id != serverRenditionAudio.selectedID {
                PlozzLog.playback.error("Server audio selection requires a new provider rendition.")
            }
            return
        }
        if bypassAudio.tracks.contains(where: { $0.id == track.id }) {
            selectBypassAudio(track.id)
            return
        }
        engine.selectAudioTrack(index: track.id)
    }

    // MARK: - Native HLS audio

    /// Audio choices on the native HLS route, where AVPlayer plays the remote
    /// playlist and Aether cannot switch its tracks (`selectableAudioTracks`).
    /// AVPlayer can: alternate renditions through the item's audible media
    /// selection group, and as a fallback, several audio tracks muxed into the
    /// segments by enabling one.
    private struct BypassAudio {
        enum Source { case selectionGroup(AVMediaSelectionGroup, [AVMediaSelectionOption]), muxed([AVPlayerItemTrack]) }
        var item: AVPlayerItem?
        var source: Source?
        var tracks: [MediaTrack] = []
        var selectedID: Int?
        var permitsRadio = false
    }
    private var bypassAudio = BypassAudio()
    // Source IDs belong to provider renegotiation, never to the rendition's demuxer.
    private var serverRenditionAudio: (tracks: [MediaTrack], selectedID: Int?)?
    private var bypassAudioTask: Task<Void, Never>?
    /// Clear of Aether's AVStream indices, so a choice is never misrouted.
    nonisolated static let bypassAudioIDBase = 900_000

    private func refreshBypassAudio() {
        guard serverRenditionAudio == nil else { return }
        guard engine.videoRoute == .remoteBypass, let item = engine.currentAVPlayer?.currentItem,
              item.status == .readyToPlay else {
            if !bypassAudio.tracks.isEmpty || bypassAudio.item != nil { bypassAudio = BypassAudio() }
            return
        }
        bypassAudioTask?.cancel()
        let generation = liveAttemptGate.activeGeneration
        bypassAudioTask = Task { @MainActor [weak self] in
            let group = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            guard let self, !Task.isCancelled, self.engine.currentAVPlayer?.currentItem === item else { return }
            var next = BypassAudio(item: item)
            let options = group?.options.filter(\.isPlayable) ?? []
            let muxed = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
            // A direct media playlist has no variants. If a master exists, an audio track
            // alone must never clear the startup watchdog for an advertised video rendition.
            if self.liveAttemptGate.activeGeneration != nil, muxed.contains(where: \.isEnabled),
               !item.tracks.contains(where: { $0.assetTrack?.mediaType == .video }),
               let asset = item.asset as? AVURLAsset, let variants = try? await asset.load(.variants) {
                next.permitsRadio = variants.allSatisfy { $0.videoAttributes == nil && $0.audioAttributes != nil }
            }
            if let group, !options.isEmpty, options.count > 1 || muxed.count <= 1 {
                next.source = .selectionGroup(group, options)
                let singleAudio = options.count == 1 && muxed.count == 1
                    ? await Self.bypassAudioFacts(muxed.first?.assetTrack) : nil
                next.tracks = options.enumerated().map { index, option in
                    Self.bypassAudioTrack(id: Self.bypassAudioIDBase + index, title: option.displayName,
                                          language: option.extendedLanguageTag ?? option.locale?.identifier,
                                          isDefault: group.defaultOption == option,
                                          codec: singleAudio?.codec ?? option.mediaSubTypes.first.map {
                                              NativeStreamDetailsReader.audioCodec($0.uint32Value)
                                          },
                                          channels: singleAudio?.channels)
                }
                guard let reading = await NativeMediaSelectionReader.shared.read(item: item, group: group),
                      !Task.isCancelled, self.engine.currentAVPlayer?.currentItem === item else { return }
                let selected = reading.option
                next.selectedID = options.firstIndex { $0 == selected }.map { Self.bypassAudioIDBase + $0 }
            } else if !muxed.isEmpty {
                next.source = .muxed(muxed)
                var tracks: [MediaTrack] = []
                for (index, track) in muxed.enumerated() {
                    let language = try? await track.assetTrack?.load(.extendedLanguageTag)
                    let facts = await Self.bypassAudioFacts(track.assetTrack)
                    tracks.append(Self.bypassAudioTrack(
                        id: Self.bypassAudioIDBase + index,
                        title: language.flatMap { $0 } ?? "Track \(index + 1)", // l10n:content — fallback track label
                        language: language ?? nil, isDefault: index == 0,
                        codec: facts?.codec, channels: facts?.channels
                    ))
                }
                next.tracks = tracks
                next.selectedID = muxed.firstIndex(where: \.isEnabled).map { Self.bypassAudioIDBase + $0 }
            }
            guard !Task.isCancelled, self.engine.currentAVPlayer?.currentItem === item,
                  self.liveAttemptGate.activeGeneration == generation,
                  self.engine.videoRoute == .remoteBypass, self.serverRenditionAudio == nil else { return }
            HandoffDiagnostics.emit(
                "audio BYPASS options=\(options.count) muxed=\(muxed.count) offered=\(next.tracks.count)"
            )
            let changed = next.tracks != self.bypassAudio.tracks || next.selectedID != self.bypassAudio.selectedID
            let readinessChanged = next.permitsRadio != self.bypassAudio.permitsRadio
            self.bypassAudio = next
            if generation != nil { self.liveDemuxPermitsRadio = next.permitsRadio }
            if readinessChanged { self.onLiveOutputReadinessChanged?() }
            if changed {
                self.audioTracks = next.tracks
                self.onTracksChanged?()
            }
        }
    }

    private func selectBypassAudio(_ id: Int) {
        guard let item = bypassAudio.item, engine.currentAVPlayer?.currentItem === item,
              let source = bypassAudio.source else { return }
        let index = id - Self.bypassAudioIDBase
        switch source {
        case .selectionGroup(let group, let options):
            guard options.indices.contains(index) else { return }
            item.select(options[index], in: group)
        case .muxed(let tracks):
            guard tracks.indices.contains(index) else { return }
            for (offset, track) in tracks.enumerated() { track.isEnabled = offset == index }
        }
        bypassAudio.selectedID = id
        HandoffDiagnostics.emit("audio BYPASS selected index=\(index)")
        onTracksChanged?()
    }

    private static func bypassAudioFacts(_ track: AVAssetTrack?) async -> MediaSourceMetadata.AudioStream? {
        guard let track else { return nil }
        do {
            guard let description = try await track.load(.formatDescriptions).first else { return nil }
            return NativeStreamDetailsReader.audioStream(description)
        } catch is CancellationError {
            return nil
        } catch {
            PlozzLog.playback.debug("Native audio format metadata unavailable; retaining only observed track facts.")
            return nil
        }
    }

    nonisolated static func bypassAudioTrack(
        id: Int, title: String, language: String?, isDefault: Bool,
        codec: String? = nil, channels: Int? = nil
    ) -> MediaTrack {
        MediaTrack(id: id, kind: .audio, displayTitle: title, language: language, codec: codec,
                   isDefault: isDefault, channels: channels)
    }

    public func selectSubtitleTrack(_ track: MediaTrack?) {
        #if canImport(DiscNavigation) && canImport(UIKit)
        if let discSession {
            if discMenuPresentation.hasSubtitleSelection, discMenuPresentation.subtitleTrackID == track?.id {
                return
            }
            let sourceTrack = engine.subtitleTracks.first { $0.id == track?.id }
            guard track == nil || sourceTrack?.mpegTSPID != nil || sourceTrack?.isExternal == true else {
                discMenuPresentation.notice = "The selected subtitle track has no disc identity."
                return
            }
            discSession.chooseTrack(pid: sourceTrack?.mpegTSPID ?? -1, subtitle: true) { [weak self] in
                self?.applySubtitleTrack(track)
            }
            return
        }
        #endif
        applySubtitleTrack(track)
    }

    private func applySubtitleTrack(_ track: MediaTrack?) {
        #if canImport(DiscNavigation) && canImport(UIKit)
        let discSelectionChanged = discSession != nil && (
            !discMenuPresentation.hasSubtitleSelection || discMenuPresentation.subtitleTrackID != track?.id
        )
        if discSession != nil {
            discMenuPresentation.hasSubtitleSelection = true
            discMenuPresentation.subtitleTrackID = track?.id
        }
        #endif
        clearASS()
        synchronizeNativeSubtitleOutput()
        if nativeSubtitleOutput != nil {
            nativeSubtitleSelectionID = track?.id
            let native = engine.subtitleTracks.first { $0.id == track?.id }?.isNativelyRenderedSubtitle == true
            nativeSubtitleOutput?.select(enabled: native)
        }
        if let track {
            engine.selectSubtitleTrack(index: track.id)
        } else {
            engine.clearSubtitle()
        }
        #if canImport(DiscNavigation) && canImport(UIKit)
        if discSelectionChanged { onTracksChanged?() }
        #endif
    }

    public func supportsSubtitleTimingAdjustments(for track: MediaTrack) -> Bool {
        engine.subtitleTracks.first { $0.id == track.id }?.isNativelyRenderedSubtitle != true
    }

    public func selectSecondarySubtitleTrack(_ track: MediaTrack?) {
        if let track {
            engine.selectSecondarySubtitleTrack(index: track.id)
        } else {
            engine.clearSecondarySubtitle()
        }
    }

    // MARK: - View

    #if canImport(UIKit)
    public func makeVideoOutputView() -> UIView {
        videoView
    }

    public var nowPlayingPlayer: AVPlayer? { engine.currentAVPlayer }
    public var isDrivingPostSeekPlayback: Bool {
        guard engine.videoRoute == .software else { return false }
        switch engine.playbackPhase {
        case .playing, .seeking, .rebuffering, .loading, .stalled: return true
        case .idle, .paused, .ended, .error: return false
        }
    }
    #if os(iOS) || os(tvOS)
    public func previewVideoFrame() -> CVPixelBuffer? { engine.latestSoftwareVideoFrame() }
    public var previewFrameGeneration: UInt64? { engine.softwareVideoFrameGeneration }
    #endif
    public var needsBackgroundReload: Bool { hasReachedSessionReadiness && !engine.isSessionReady }
    public var isSessionReloading: Bool { needsBackgroundReload }

    private var backgroundAudioEnabled = false

    public func setBackgroundAudioEnabled(_ enabled: Bool) {
        #if os(iOS)
        backgroundAudioEnabled = enabled
        engine.currentAVPlayer?.audiovisualBackgroundPlaybackPolicy = enabled ? .continuesIfPossible : .automatic
        // Leave Aether's PiP/background master enabled. The host pauses ordinary
        // video by default; the engine keeps native or software audio alive only
        // when the host intentionally leaves it playing.
        engine.backgroundPlaybackEnabled = true
        #endif
    }

    /// The layer actually presenting video on the native path, for a host-built
    /// `AVPictureInPictureController`.
    ///
    /// AetherEngine attaches its `AVPlayerLayer` to the view we bind but keeps the
    /// reference internal, so this reads it back out of the layer tree. Returning
    /// the engine's real layer matters: a second layer built from
    /// `currentAVPlayer` would be a detached surface PiP could not present from.
    /// Nil on the software-decode path, which has no AVPlayer at all, so a host
    /// must treat PiP as unavailable rather than assume it.
    public func pictureInPicturePlayerLayer() -> AVPlayerLayer? {
        Self.firstPlayerLayer(in: videoView.layer)
    }

    private static func firstPlayerLayer(in layer: CALayer) -> AVPlayerLayer? {
        if let found = layer as? AVPlayerLayer { return found }
        for sublayer in layer.sublayers ?? [] {
            if let found = firstPlayerLayer(in: sublayer) { return found }
        }
        return nil
    }

    /// Mirrors the host's PiP state into the engine.
    ///
    /// The engine reads this for its background keepalive policy and, on the
    /// software path, to composite subtitle cues into the frames themselves so
    /// they appear in the PiP window instead of double-drawing under our
    /// fullscreen overlay. Leaving it unset means a PiP window can be torn down
    /// as if the app had simply backgrounded.
    public func setPictureInPictureActive(_ active: Bool) {
        engine.pictureInPictureActive = active
    }

    /// Whether something outside this app's window is presenting the video.
    ///
    /// Both cases keep playing while backgrounded, and both are ruined by the
    /// pause-on-background that a foreground-only session wants: a PiP window
    /// freezes the moment it becomes useful, and an AirPlay receiver stops the
    /// instant the user puts the phone down.
    public var onPresentationLayerChanged: (() -> Void)?

    /// Routes subtitles through the video pipeline instead of the host overlay.
    ///
    /// Used for Picture in Picture, where the overlay cannot follow the video.
    /// Deliberately NOT used for AirPlay: starting a receiver reloads the source
    /// against the device's LAN address, and that producer restart detaches
    /// AVKit's legible renderer, so a track selected across it renders nowhere on
    /// the way out and then double-draws with the overlay on the way back.
    public func setNativeSubtitlesActive(_ active: Bool) {
        wantsNativeSubtitles = active
        if active { resetScheduledArtwork(); assRenderer.clear() }
        else if let assDocument { assRenderer.update(document: assDocument, events: assEvents) }
        nativeSubtitleOutput?.setSystemPresentation(active)
        applyNativeSubtitleSelection()
    }

    /// Held as intent rather than applied once, because a selection does not
    /// survive a producer restart: starting AirPlay reloads the source against
    /// the device's LAN address, and a track selected before that reload lands on
    /// a detached legible renderer, so it shows nowhere on the receiver and then
    /// double-draws with the overlay when playback returns. Re-applied whenever
    /// the session reports itself ready again.
    private var wantsNativeSubtitles = false

    /// Appearance for subtitles AVPlayer draws itself: the origin's renditions on
    /// the remote-HLS bypass, and native renditions routed into Picture in
    /// Picture. `nil` until the host pushes one; the overlay keeps its own copy.
    private var avPlayerSubtitleStyle: SubtitleStyle?

    public func updateSubtitleStyle(_ style: SubtitleStyle) {
        avPlayerSubtitleStyle = style
        applyASSStyle(style)
        applyAVPlayerSubtitleStyle(to: engine.currentAVPlayer)
    }

    public func renderSubtitles(at time: TimeInterval, style: SubtitleStyle) {
        renderASS(at: time, offset: 0, style: style, canSchedule: false)
    }

    public func renderSubtitles(at presentationTime: TimeInterval, offset: TimeInterval, style: SubtitleStyle) {
        renderASS(at: presentationTime, offset: offset, style: style, canSchedule: true)
    }

    private weak var artworkSink: (any ScheduledASSArtworkSink)?
    private var scheduledItem: AVPlayerItem?
    private var scheduledOffset = 0.0
    #if PLOZZ_FRAME_ASS
    private var nextFrameSelection: (@MainActor ([MediaTrack]) -> Int?)?
    private var lastFrameOwner: Bool?
    public func setFrameSubtitleSelection(_ select: @escaping @MainActor ([MediaTrack]) -> Int?) {
        nextFrameSelection = select
    }

    private func resetFrameArtwork() {
        lastFrameOwner = nil
        engine.frameASSSelection = nil
        if engine.hasSoftwareASSArtworkProvider { engine.setSoftwareASSArtworkProvider(nil) }
    }

    public func updateFrameSubtitlePresentation(eligible: Bool, offset: Double) -> Bool {
        guard engine.frameASSRouteAdmitted, engine.videoRoute == .software else { return false }
        let enabled = eligible && offset == 0 && !wantsNativeSubtitles && !continuesPlaybackInBackground
            && engine.sidecarASSHeader == nil && engine.subtitleTracks.contains {
                $0.id == engine.activeSubtitleTrackIndex && !$0.isExternal && $0.assHeader != nil
            }
        if enabled != engine.hasSoftwareASSArtworkProvider {
            if enabled {
                let artwork = FrameASSArtwork()
                engine.setSoftwareASSArtworkProvider { artwork.resolve($0) }
            } else {
                engine.setSoftwareASSArtworkProvider(nil)
            }
            HandoffDiagnostics.emit("subtitle FRAME provider=\(enabled) track=\(engine.activeSubtitleTrackIndex ?? -1)")
        }
        let owns = engine.softwareFrameOwnsPrimarySubtitle
        if enabled, lastFrameOwner != owns {
            HandoffDiagnostics.emit("subtitle FRAME sampleOwner=\(owns ? "video" : "overlay") track=\(engine.activeSubtitleTrackIndex ?? -1) offset=\(offset)")
        }
        lastFrameOwner = enabled ? owns : nil
        return owns
    }
    #endif
    private var scheduleStart = 0.0
    private var previousScheduledTime: Double?

    public func setScheduledASSArtworkSink(_ sink: (any ScheduledASSArtworkSink)?) {
        guard artworkSink !== sink else { return }
        if scheduledItem != nil { resetASSFrameForSeek() }
        artworkSink = sink
    }

    private func applyASSStyle(_ style: SubtitleStyle) {
        let authored = !style.overridesASSStyling
        guard authored != rendersAuthoredASS else { return }
        rendersAuthoredASS = authored
        guard let assDocument, !wantsNativeSubtitles else { return }
        if authored {
            onSubtitleCues?([])
            assRenderer.update(document: assDocument, events: assEvents)
        } else {
            resetScheduledArtwork()
            assRenderer.clear()
            publishPlainASS()
        }
    }

    private func renderASS(at presentationTime: Double, offset: Double, style: SubtitleStyle, canSchedule: Bool) {
        applyASSStyle(style)
        guard assDocument != nil, rendersAuthoredASS, !wantsNativeSubtitles else { return }
        #if PLOZZ_FRAME_ASS
        if engine.hasSoftwareASSArtworkProvider && engine.softwareFrameOwnsPrimarySubtitle { return }
        #endif
        let item = canSchedule && artworkSink != nil && engine.softwarePresentationTimebase == nil
            && engine.hasFirstFrameReadyForDisplay && !engine.isSeeking
            && engine.presentationAxisMap.itemSeconds(forSourceSeconds: presentationTime) != nil
            ? engine.currentAVPlayer?.currentItem : nil
        let jumped = previousScheduledTime.map { presentationTime < $0 - 0.05 || presentationTime > $0 + 1 } ?? false
        if item !== scheduledItem || (item != nil && (scheduledOffset != offset || jumped)) {
            resetASSFrameForSeek()
            scheduledItem = item
            scheduledOffset = offset
            scheduleStart = presentationTime
        }
        previousScheduledTime = item == nil ? nil : presentationTime
        // Seat the current picture first (including paused seeks), then build a
        // short queue. The compositor, not the queue depth, decides when to draw.
        let ahead = item == nil ? 0 : min(ASSSubtitleRenderer.scheduleLookahead, max(0, presentationTime - scheduleStart))
        assRenderer.tick(presentationTime - offset + ahead, frameRate: engine.sourceVideoFrameRate,
                         scheduled: item != nil)
    }

    private func resetScheduledArtwork() {
        artworkSink?.reset()
        scheduledItem = nil
        previousScheduledTime = nil
    }

    private func clearASS() {
        resetScheduledArtwork()
        assDocument = nil
        assEvents = []
        assRenderer.clear()
    }

    private func resetASSFrameForSeek() {
        resetScheduledArtwork()
        assRenderer.clear()
        if rendersAuthoredASS, let assDocument { assRenderer.update(document: assDocument, events: assEvents) }
    }

    private func publishPlainASS() {
        guard let assDocument else { return }
        var events: [ASSSubtitleEvent] = []
        for event in assEvents {
            ASSSubtitleEvent.appendPackets(event.packet, start: event.start, end: event.end, to: &events)
        }
        let cues = events.enumerated().compactMap { index, event -> CoreModels.SubtitleCue? in
            let text = SubtitleCueParser.textFromASSPacket(event.packet, header: assDocument.header)
            guard !text.string.isEmpty else { return nil }
            return CoreModels.SubtitleCue(id: index, start: event.start, end: event.end, body: .text(.init(text.string)))
        }
        onSubtitleCues?(cues)
    }

    private func updateASS(events: [ASSSubtitleEvent], header: String, trackID: Int?) {
        let width = max(1, Double(engine.sourceVideoWidth))
        let height = max(1, Double(engine.sourceVideoHeight))
        let scale = min(1, 1_920 / width, 1_080 / height)
        let document = ASSSubtitleDocument(
            identity: "\(outputLoadGeneration):\(trackID ?? -1):\(header)",
            header: header,
            fonts: engine.fontAttachments.map { ASSSubtitleFont(name: $0.filename, data: $0.data) },
            size: CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
        )
        assDocument = document
        assEvents = events
        assRenderer.onFrame = { [weak self] cues in
            guard let self, self.assDocument != nil, !self.wantsNativeSubtitles, self.rendersAuthoredASS else { return }
            if let item = self.scheduledItem, let sink = self.artworkSink {
                guard let time = self.assRenderer.sampledTime,
                      item === self.engine.currentAVPlayer?.currentItem,
                      let deadline = self.engine.presentationAxisMap.itemSeconds(forSourceSeconds: time + self.scheduledOffset)
                else { sink.reset(); return }
                sink.display(cues, at: deadline, item: item)
                return
            }
            self.onSubtitleCues?(cues)
        }
        if rendersAuthoredASS { assRenderer.update(document: document, events: events) }
        else { publishPlainASS() }
    }

    /// Re-applied whenever the engine rebuilds its player or session, since the
    /// rules live on the player item and a reload replaces it.
    private func applyAVPlayerSubtitleStyle(to player: AVPlayer?) {
        guard let avPlayerSubtitleStyle, let item = player?.currentItem else { return }
        if item === nativeSubtitleItem, let nativeSubtitleOutput {
            nativeSubtitleOutput.updateStyle(avPlayerSubtitleStyle)
            return
        }
        item.textStyleRules = avPlayerSubtitleStyle.textStyleRules()
    }

    private func applyNativeSubtitleSelection() {
        // The bypass's origin track remains selected to feed the cue output.
        // PiP changes its drawing owner, not its language or identity.
        if engine.videoRoute == .remoteBypass, nativeSubtitleOutput != nil { return }
        guard wantsNativeSubtitles else {
            engine.setNativeSubtitleSelected(track: nil)
            return
        }
        // Match what the user already has selected; fall back to the engine's
        // language-ranked default when the overlay is showing nothing.
        let ordinal = engine.activeSubtitleTrackIndex
            .flatMap { active in engine.subtitleTracks.firstIndex { $0.id == active } }
            ?? engine.nativeSubtitleDefaultOrdinal
        engine.setNativeSubtitleSelected(track: ordinal)
    }

    public var externalPlaybackRouteName: String? {
        guard engine.currentAVPlayer?.isExternalPlaybackActive == true else { return nil }
        // The audio route names the receiver; AVPlayer itself does not expose it.
        return AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName
    }

    public var continuesPlaybackInBackground: Bool {
        if engine.pictureInPictureActive { return true }
        return engine.currentAVPlayer?.isExternalPlaybackActive == true
    }
    #endif

    // MARK: - Cue bridging

    /// One Aether text run as plain values. The bridge closures build these
    /// inline because the engine class shares its module's name, which makes
    /// Aether's own cue types unnameable in this file.
    struct AetherRunFacts {
        var text: String
        var rgb: (UInt8, UInt8, UInt8)?
        var isItalic = false
        var isBold = false
    }

    /// Maps an Aether text cue into Plozz's model, keeping the colour runs and
    /// the `\an`/`\pos` placement the renderer can honour (both gated by the
    /// viewer's style). Whole-cue emphasis is kept when every visible run has it.
    nonisolated static func bridgedText(
        _ runs: [AetherRunFacts], alignment: Int?, position: CGPoint?
    ) -> CoreModels.SubtitleText {
        let visible = runs.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let layout: SubtitleCueLayout?
        if alignment != nil || position != nil {
            layout = SubtitleCueLayout(
                alignment: alignment.flatMap(SubtitleAlignment.init(rawValue:)) ?? .bottomCenter,
                anchor: position
            )
        } else {
            layout = nil
        }
        return CoreModels.SubtitleText(
            runs: runs.map { run in
                CoreModels.SubtitleTextRun(run.text, color: run.rgb.map { rgb in
                    SubtitleColor(red: Double(rgb.0) / 255, green: Double(rgb.1) / 255, blue: Double(rgb.2) / 255)
                })
            },
            isItalic: !visible.isEmpty && visible.allSatisfy(\.isItalic),
            isBold: !visible.isEmpty && visible.allSatisfy(\.isBold),
            layout: layout
        )
    }

    // MARK: - Engine Observation (Combine)

    private func synchronizeNativeSubtitleOutput() {
        guard engine.videoRoute == .remoteBypass,
              let player = engine.currentAVPlayer, let item = player.currentItem else {
            nativeSubtitleOutput?.detach()
            nativeSubtitleOutput = nil
            nativeSubtitleItem = nil
            nativeSubtitleSelectionID = nil
            return
        }
        if nativeSubtitleItem !== item {
            nativeSubtitleOutput?.detach()
            nativeSubtitleItem = item
            nativeSubtitleSelectionID = nil
            #if canImport(UIKit)
            let style = avPlayerSubtitleStyle ?? .default
            #else
            let style = SubtitleStyle.default
            #endif
            nativeSubtitleOutput = NativeSubtitleCueOutput(player: player, item: item, style: style) { [weak self, weak item] cues in
                guard let self, let item, self.nativeSubtitleItem === item,
                      self.engine.currentAVPlayer?.currentItem === item,
                      self.usesNativeSubtitleCues else { return }
                self.onSubtitleCues?(cues)
            }
            #if canImport(UIKit)
            nativeSubtitleOutput?.setSystemPresentation(wantsNativeSubtitles)
            #endif
        }
        if nativeSubtitleSelectionID != engine.activeSubtitleTrackIndex {
            nativeSubtitleSelectionID = engine.activeSubtitleTrackIndex
            nativeSubtitleOutput?.select(enabled: usesNativeSubtitleCues)
            if !usesNativeSubtitleCues { onSubtitleCues?([]) }
        }
    }

    private func recordPipelineDiagnostic(_ telemetry: LiveTelemetry) {
        guard HandoffDiagnostics.isEnabled, engine.videoRoute != .none, engine.state != .ended else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let phase = Self.livePhase(engine.playbackPhase).diagnosticCode
        let identity = "\(outputLoadGeneration):\(phase):\(engine.videoRoute.rawValue):"
            + "\(engine.activeAudioTrackIndex ?? -1):\(engine.audioDelivery.rawValue):"
            + "\(engine.activeSubtitleTrackIndex ?? -1):\(engine.isHDMIPassthroughActive)"
        guard pipelineDiagnosticCadence.shouldEmit(identity: identity, paused: phase == "paused", now: now) else { return }
        let active = engine.activeAudioTrackIndex.flatMap { id in
            audioTracks.first { $0.id == id }
        }
        HandoffDiagnostics.emit(Self.pipelineDiagnosticLine(
            telemetry: telemetry,
            instance: String(outputLoadGeneration.uuidString.prefix(8)),
            phase: phase,
            route: engine.videoRoute.rawValue,
            position: engine.currentTime,
            engineBuffer: liveTelemetry?.bufferedSecondsAhead,
            audio: active,
            audioDelivery: engine.audioDelivery.rawValue,
            passthrough: engine.isHDMIPassthroughActive,
            subtitleID: engine.activeSubtitleTrackIndex
        ))
    }

    nonisolated static func pipelineDiagnosticLine(
        telemetry: LiveTelemetry, instance: String, phase: String, route: String, position: Double,
        engineBuffer: Double?, audio: MediaTrack?, audioDelivery: String, passthrough: Bool, subtitleID: Int?
    ) -> String {
        func number(_ value: Double?) -> String {
            guard let value, value.isFinite else { return "unknown" }
            return String(format: "%.3f", value)
        }
        return "playback PIPELINE instance=\(instance) phase=\(phase) route=\(route) sourcePosition=\(number(position))"
            + " playerSpan=\(number(telemetry.forwardBufferSeconds)) engineBuffer=\(number(engineBuffer))"
            + " readerAheadBytes=\(telemetry.readerWindowAheadBytes.map(String.init) ?? "unknown")"
            + " sourceBytes=\(telemetry.demuxerBytesFetched) muxBytes=\(telemetry.muxedBytesLifetime)"
            + " servedBytes=\(telemetry.serverBytesSentLifetime) cachedBytes=\(telemetry.cachedBytes.map(String.init) ?? "unknown")"
            + " bridgeBytes=\(telemetry.audioBridgeLiveBytes) bridgeMbps=\(number(telemetry.audioBridgeBitrateMbps))"
            + " restarts=\(telemetry.producerRestartCount) dropped=\(telemetry.droppedFrameCount.map(String.init) ?? "unknown")"
            + " rssMB=\(telemetry.rssMb)"
            + " audioID=\(audio.map { String($0.id) } ?? "unknown")"
            + " audioCodec=\(HandoffDiagnostics.redactedDetail(audio?.codec ?? "unknown"))"
            + " audioChannels=\(audio?.channels.map(String.init) ?? "unknown")"
            + " audioDelivery=\(audioDelivery)"
            + " passthrough=\(passthrough)"
            + " engineSubtitleID=\(subtitleID.map(String.init) ?? "none")"
    }

    private func observeEngine() {
        engine.onStreamingVideoGainChanged = { [weak self] in self?.restoreVolumeBoostIfReady() }
        engine.onVideoVolumeGainUnavailable = { [weak self] in self?.restoreVolumeBoostIfReady() }
        engine.$audioDelivery.combineLatest(engine.$isSessionReady, engine.$state)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.restoreVolumeBoostIfReady()
            }
            .store(in: &cancellables)
        engine.$hasFirstFrameReadyForDisplay
            .combineLatest(engine.$isSessionReady, engine.$playbackBackend)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.onLiveOutputReadinessChanged?() }
            .store(in: &cancellables)
        engine.$playbackPhase
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                guard let self, self.engine.playbackPhase == phase else { return }
                let diagnosticPhase: PlaybackDiagnosticJournal.Phase
                switch phase {
                case .idle: diagnosticPhase = .idle
                case .loading: diagnosticPhase = .loading
                case .playing: diagnosticPhase = .playing
                case .paused: diagnosticPhase = .paused
                case .seeking: diagnosticPhase = .seeking
                case .rebuffering: diagnosticPhase = .rebuffering
                case .stalled: diagnosticPhase = .stalled
                case .ended: diagnosticPhase = .ended
                case .error: diagnosticPhase = .failed
                }
                self.onDiagnosticPhaseChanged?(diagnosticPhase)
            }
            .store(in: &cancellables)
        engine.diagnostics.$liveTelemetry
            .receive(on: DispatchQueue.main)
            .sink { [weak self] telemetry in
                guard let self, let telemetry, self.engine.liveTelemetry == telemetry else { return }
                self.recordPipelineDiagnostic(telemetry)
            }
            .store(in: &cancellables)
        engine.$currentAVPlayerItem.combineLatest(engine.$videoRoute, engine.$activeSubtitleTrackIndex)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.synchronizeNativeSubtitleOutput()
                self?.restoreVolumeBoostIfReady()
            }
            .store(in: &cancellables)
        // AirPlay: opt the engine's AVPlayer into external playback as it is
        // (re)created. The engine republishes `currentAVPlayer` on every audio
        // track reload, so a one-shot assignment at load would go stale and the
        // route picker would silently stop handing off. Everything harder than
        // this is already the engine's job: it watches `isExternalPlaybackActive`
        // and, for a wireless receiver, reloads with the device's LAN IP in place
        // of 127.0.0.1 and forces the MEDIA playlist, since the Apple TV cannot
        // reach the phone's loopback and rejects a DV/HDR master on an SDR panel.
        engine.$currentAVPlayer
            .receive(on: DispatchQueue.main)
            .sink { [weak self] player in
                guard let player else { return }
                #if os(iOS)
                player.audiovisualBackgroundPlaybackPolicy =
                    self?.backgroundAudioEnabled == true ? .continuesIfPossible : .automatic
                #endif
                player.allowsExternalPlayback = true
                player.usesExternalPlaybackWhileExternalScreenIsActive = true
                self?.applyAVPlayerSubtitleStyle(to: player)
                // A new player means a new layer. Announce it on the next turn so
                // the engine has finished attaching the layer to the bound view
                // before a host reads it back.
                Task { @MainActor in self?.onPresentationLayerChanged?() }
            }
            .store(in: &cancellables)

        // A reload rebuilds the session, which drops any native subtitle
        // selection. Re-assert the intent once the new session is ready rather
        // than at the moment the route changed, which is too early to stick.
        engine.$isSessionReady
            .removeDuplicates()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.engine.isSessionReady else { return }
                self.hasReachedSessionReadiness = true
                if self.guideRewindRole == .preview {
                    self.setRewindLimits(Self.noRewind, capacity: nil)
                }
                self.syncTracks()
                self.applyNativeSubtitleSelection()
                self.applyAVPlayerSubtitleStyle(to: self.engine.currentAVPlayer)
                self.reconcileLiveDisplayPolicy()
            }
            .store(in: &cancellables)

        #if os(tvOS)
        // Native HLS can become ready before its source format and dimensions arrive.
        engine.$sourceVideoWidth
            .combineLatest(engine.$sourceVideoHeight, engine.$sourceVideoFormat)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcileLiveDisplayPolicy() }
            .store(in: &cancellables)
        #endif

        // State → status/isPaused/onEnded/onFailure
        engine.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                let stateDetail = HandoffDiagnostics.redactedDetail(
                    String(describing: state)
                )
                PlaybackTrace.note("engine.state -> \(stateDetail) intendsPause=\(self.intendsPause) curr=\(String(format: "%.2f", self.currentTime)) dur=\(String(format: "%.2f", self.duration))")
                // Combine delivery is queued onto the main run loop. A stop or
                // replacement load can advance engine truth before an older
                // event arrives; never let that retired session mutate the
                // successor's status or transport intent.
                guard self.engine.state == state else { return }
                switch state {
                case .idle:
                    break
                case .loading:
                    self.status = .loading
                case .playing:
                    // AetherEngine restarts its pipeline on a seek and re-emits
                    // `.playing` even when we committed the seek while paused. If
                    // the user intends to stay paused, treat that as a phantom:
                    // re-assert the pause on the engine and keep our paused state
                    // rather than surfacing a "playing" overlay over a held frame.
                    if self.intendsPause || self.isHoldingDiscStill {
                        self.engine.pause()
                        self.isPaused = true
                        if self.status != .ready { self.status = .ready }
                    } else {
                        self.isPaused = false
                        self.status = .ready
                        if self.liveAttemptGate.activeGeneration == nil {
                            self.startProgressTimer()
                        }
                    }
                case .paused:
                    self.isPaused = true
                    if self.status != .ready { self.status = .ready }
                case .seeking:
                    break
                case .ended:
                    #if canImport(DiscNavigation) && canImport(UIKit)
                    if let discSession = self.discSession { discSession.ended(); return }
                    #endif
                    if !self.suppressFailureCallbackForForegroundReload { self.onEnded?() }
                case .error(let msg):
                    #if canImport(DiscNavigation) && canImport(UIKit)
                    if let discSession = self.discSession {
                        HandoffDiagnostics.emit("aether DISC_STATE_ERROR detail=" + HandoffDiagnostics.redactedDetail(msg))
                        discSession.failPlayback(
                            unsupportedInterval: self.engine.errorInfo?.kind == .authoredPlaybackIntervalUnsupported
                        )
                        return
                    }
                    #endif
                    if self.suppressFailureCallbackForForegroundReload { return }
                    if let generation = self.liveAttemptGate.activeGeneration {
                        self.reportLiveFailure(
                            msg,
                            generation: generation,
                            stage: .playback
                        )
                        return
                    }
                    HandoffDiagnostics.emit(
                        "aether STATE_ERROR detail="
                            + HandoffDiagnostics.redactedDetail(msg)
                    )
                    PlozzLog.playback.error(
                        "Plozzigen playback failed: "
                            + HandoffDiagnostics.redactedDetail(msg)
                    )
                    let info = self.engine.errorInfo.flatMap { $0.message == msg ? $0 : nil }
                    if self.networkFileFailure == nil { self.networkFileFailure = self.networkFileSnapshot(info: info) }
                    self.streamingFailure = PlozzigenPlaybackFailure.classify(info)
                    let err: AppError = .unknown(msg)
                    self.status = .failed(err)
                    if !self.suppressFailureCallbackForForegroundReload {
                        self.onFailure?(err)
                    }
                }
                self.reconcileLiveDisplayPolicy()
            }
            .store(in: &cancellables)

        // Track furthest observed position from clock ticks
        engine.clock.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] time in
                guard let self else { return }
                #if canImport(DiscNavigation) && canImport(UIKit)
                self.discSession?.updateTime(time, sourceSeconds: self.engine.sourceTime,
                                            hasPresentedFrame: self.engine.hasFirstFrameReadyForDisplay)
                #endif
                guard self.liveAttemptGate.activeGeneration == nil else { return }
                if time > self.furthestObservedPosition {
                    self.furthestObservedPosition = time
                }
            }
            .store(in: &cancellables)

        // Sync track lists when AetherEngine publishes them
        engine.$audioTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncTracks() }
            .store(in: &cancellables)
        engine.$subtitleTracks
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.synchronizeNativeSubtitleOutput()
                self?.syncTracks()
            }
            .store(in: &cancellables)

        // AetherEngine resolves its active audio track asynchronously at load
        // (honoring the viewer's audio-language preference, which may override the
        // container default) and again on every track switch. Re-emit so the host
        // rebuilds its menu and highlights the track that's *actually* decoding —
        // otherwise the indicator stays on the default-flag guess and lies about
        // what's playing.
        engine.$activeAudioTrackIndex
            .receive(on: DispatchQueue.main)
            .sink { [weak self] index in
                guard let self else { return }
                if let index, self.engine.activeAudioTrackIndex == index {
                    let track = self.engine.audioTracks.first { $0.id == index }
                    HandoffDiagnostics.emit(
                        "audio SELECTED engine=plozzigen instance=\(self.outputLoadGeneration.uuidString.prefix(8)) id=\(index)"
                            + " codec=\(HandoffDiagnostics.redactedDetail(track?.codec ?? "unknown"))"
                            + " channels=\(track?.channels ?? 0)"
                            + " language=\(HandoffDiagnostics.redactedDetail(track?.language ?? "unknown"))"
                            + " delivery=\(self.engine.audioDelivery.rawValue)"
                    )
                }
                #if canImport(DiscNavigation) && canImport(UIKit)
                self.discSession?.tracksReady()
                #endif
                self.restoreVolumeBoostIfReady()
                self.onTracksChanged?()
            }
            .store(in: &cancellables)

        // Bridge AetherEngine's decoded cues into Plozz's owned overlay.
        // AetherEngine publishes its decoded *read-ahead* cue buffer (text +
        // bitmap) — not just the on-screen line — so `LiveSubtitleModel` filters it
        // by the playhead before drawing. Without this bridge, a selected
        // Plozzigen subtitle decodes but nothing is ever rendered — the "no
        // subtitles on Plozzigen" bug.
        engine.$subtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self, !self.usesNativeSubtitleCues else { return }
                let selected = self.engine.subtitleTracks.first { $0.id == self.engine.activeSubtitleTrackIndex }
                if let header = self.engine.sidecarASSHeader ?? selected?.assHeader {
                    var events: [ASSSubtitleEvent] = []
                    events.reserveCapacity(cues.count)
                    for cue in cues {
                        guard case .text(let packet) = cue.body, !packet.isEmpty else { continue }
                        events.append(.init(packet: packet, start: cue.startTime, end: cue.endTime))
                    }
                    self.updateASS(events: events, header: header, trackID: selected?.id)
                    return
                }
                if self.assDocument != nil { self.clearASS() }
                // Map AetherEngine cues → Plozz's cue model inline so the
                // element type is inferred (the module and the engine class share
                // the name `AetherEngine`, so naming `AetherEngine.SubtitleCue`
                // explicitly is ambiguous here).
                let mapped: [CoreModels.SubtitleCue] = cues.map { cue in
                    let body: CoreModels.SubtitleCue.Body
                    switch cue.body {
                    case .text(let string):
                        body = .text(Self.bridgedText(
                            [AetherRunFacts(text: string)],
                            alignment: cue.placement?.alignment, position: cue.placement?.position
                        ))
                    case .richText(let runs):
                        body = .text(Self.bridgedText(
                            runs.map {
                                AetherRunFacts(
                                    text: $0.text, rgb: $0.color.map { ($0.r, $0.g, $0.b) },
                                    isItalic: $0.isItalic, isBold: $0.isBold
                                )
                            },
                            alignment: cue.placement?.alignment, position: cue.placement?.position
                        ))
                    case .image(let image):
                        body = .image(CoreModels.SubtitleImage(
                            cgImage: image.cgImage,
                            normalizedRect: image.position,
                            canvasSize: image.canvasSize
                        ))
                    }

                    return CoreModels.SubtitleCue(
                        id: cue.id,
                        start: cue.startTime,
                        end: cue.endTime,
                        body: body
                    )
                }
                self.onSubtitleCues?(mapped)
            }
            .store(in: &cancellables)

        // Same bridge for the SECONDARY (dual) channel: AetherEngine decodes a
        // second subtitle stream concurrently and publishes it here, so Plozz's
        // overlay can draw a dual line straight from the container — the path that
        // enables dual subtitles for embedded tracks (Plex direct-play) that have
        // no fetchable sidecar URL. Mapped inline for the same type-inference
        // reason as the primary above.
        engine.$secondarySubtitleCues
            .receive(on: DispatchQueue.main)
            .sink { [weak self] cues in
                guard let self else { return }
                let mapped: [CoreModels.SubtitleCue] = cues.map { cue in
                    let body: CoreModels.SubtitleCue.Body
                    switch cue.body {
                    case .text(let string):
                        body = .text(Self.bridgedText(
                            [AetherRunFacts(text: string)],
                            alignment: cue.placement?.alignment, position: cue.placement?.position
                        ))
                    case .richText(let runs):
                        body = .text(Self.bridgedText(
                            runs.map {
                                AetherRunFacts(
                                    text: $0.text, rgb: $0.color.map { ($0.r, $0.g, $0.b) },
                                    isItalic: $0.isItalic, isBold: $0.isBold
                                )
                            },
                            alignment: cue.placement?.alignment, position: cue.placement?.position
                        ))
                    case .image(let image):
                        body = .image(CoreModels.SubtitleImage(
                            cgImage: image.cgImage,
                            normalizedRect: image.position,
                            canvasSize: image.canvasSize
                        ))
                    }
                    return CoreModels.SubtitleCue(
                        id: cue.id,
                        start: cue.startTime,
                        end: cue.endTime,
                        body: body
                    )
                }
                self.onSecondarySubtitleCues?(mapped)
            }
            .store(in: &cancellables)
    }

    private func startProgressTimer() {
        guard progressTimer == nil else { return }
        progressTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard !Task.isCancelled else { break }
                self?.onProgress?()
            }
        }
    }

    nonisolated static func activeSourceAudio(
        from tracks: [TrackInfo], selectedID: Int?
    ) -> MediaSourceMetadata.AudioStream? {
        guard let selectedID, let track = tracks.first(where: { $0.id == selectedID }) else { return nil }
        return .init(
            codec: track.codec,
            profile: MediaSourceMetadata.audioProfile(
                track.profile, displayTitles: [track.isAtmos ? "Atmos" : nil, track.isDTSX ? "DTS:X" : nil]
            ),
            channels: track.channels > 0 ? track.channels : nil,
            channelLayout: track.channelLayout,
            sampleRate: track.sampleRate > 0 ? track.sampleRate : nil,
            bitrate: track.bitrate > 0 ? Int(exactly: track.bitrate) : nil,
            language: track.language
        )
    }

    nonisolated static func selectableAudioTracks(from tracks: [TrackInfo], route: VideoRoute) -> [MediaTrack] {
        // Aether 7.22 publishes bypass tracks for diagnostics, not selection.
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

    nonisolated static func selectableSubtitleTracks(from tracks: [TrackInfo], route: VideoRoute) -> [MediaTrack] {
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

    nonisolated private static func containerTrackTitle(_ track: TrackInfo) -> String? {
        let title = track.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // Aether's demuxer uses these exact fallbacks when the container has no title.
        guard !title.isEmpty,
              title != "Track \(track.id) (\(track.codec))",
              title != track.language.map({ "\($0.uppercased()) (\(track.codec))" }) else { return nil }
        return title
    }

    static func discAudioTrackID(pid: Int, tracks: [TrackInfo], activeTrackID: Int?) -> Int? {
        guard (0x20..<0x1fff).contains(pid) else { return nil }
        let matches = tracks.filter { $0.mpegTSPID == pid }
        // TrueHD and its AC-3 companion can share a transport PID. If the
        // engine already renders that PID, preserve its supported representation.
        if let activeTrackID, matches.contains(where: { $0.id == activeTrackID }) {
            return activeTrackID
        }
        return matches.count == 1 ? matches.first?.id : nil
    }

    #if canImport(DiscNavigation) && canImport(UIKit)
    static func discAudioSelectionResult(
        pid: Int, tracks: [TrackInfo], activeTrackID: Int?, hasPresentedFrame: Bool
    ) -> DiscAudioSelectionResult {
        guard hasPresentedFrame, (0x20..<0x1fff).contains(pid),
              let activeTrackID, tracks.contains(where: { $0.id == activeTrackID }) else { return .pending }
        if tracks.contains(where: { $0.id == activeTrackID && $0.mpegTSPID == pid }) { return .selected }
        // Missing identity and an unfinished representation switch are not proof
        // that the disc's requested audio is unavailable.
        guard tracks.allSatisfy({ $0.mpegTSPID != nil }),
              !tracks.contains(where: { $0.mpegTSPID == pid }) else { return .pending }
        return .unavailable
    }
    #endif

    private func syncTracks() {
        audioTracks = serverRenditionAudio?.tracks
            ?? Self.selectableAudioTracks(from: engine.audioTracks, route: engine.videoRoute)
        if serverRenditionAudio == nil, engine.videoRoute == .remoteBypass {
            // Aether publishes the item's tracks once it is ready: the moment
            // AVPlayer's own audio choices can be read.
            if bypassAudio.item === engine.currentAVPlayer?.currentItem, !bypassAudio.tracks.isEmpty {
                audioTracks = bypassAudio.tracks
            }
            refreshBypassAudio()
        } else if bypassAudio.item != nil {
            bypassAudioTask?.cancel()
            bypassAudio = BypassAudio()
        }
        subtitleTracks = Self.selectableSubtitleTracks(from: engine.subtitleTracks, route: engine.videoRoute)
        // Tracks arrive asynchronously (Combine) after `loadTrackOptions()` has
        // already run once at playResolved, so tell the VM to rebuild the menu now
        // that the lists are populated — otherwise the subtitle/audio menu is
        // empty for the whole session.
        #if canImport(DiscNavigation) && canImport(UIKit)
        discSession?.tracksReady()
        #endif
        restoreVolumeBoostIfReady()
        onTracksChanged?()
    }
}

// MARK: - Factory

public enum PlozzigenVideoEngineFactory {
    @MainActor
    public static func makeEngine(
        networkFileResolver: any MediaTransportNetworkFileResolving,
        authenticatedHTTPResolver: any AuthenticatedHTTPResourceResolving,
        playbackPreferences: PlaybackPreferencesStore
    ) -> (any VideoEngine)? {
        try? PlozzigenVideoEngine(
            networkFileResolver: networkFileResolver,
            authenticatedHTTPResolver: authenticatedHTTPResolver,
            readAheadPreference: { PlaybackReadAheadStore().load() },
            liveBufferPreference: { LivePlaybackBufferStore().load() },
            playbackPreferences: playbackPreferences
        )
    }
}
#endif

#if os(iOS)
extension PlozzigenVideoEngine: PictureInPicturePresentingEngine {}
#endif

// MARK: - Song identification (#351)

extension PlozzigenVideoEngine {
    /// The engine's opt-in decoded-audio tap (mono Float32 48 kHz, source PTS),
    /// which is exactly what ShazamKit's streaming matcher accepts.
    @MainActor
    public func installSongTap() -> AsyncStream<SongTapChunk>? {
        // A server-transcoded HLS stream plays on the remote-HLS route, where the
        // tap fetches the server's segments a second time. On Plex transcodes it
        // could not decode them ("no tfhd") and a long seek then stalled playback
        // with HTTP 404, so song identification stays off on that route.
        guard engine.videoRoute != .remoteBypass else { return nil }
        #if os(tvOS)
        // A tap on a compressed software route starts a second, local decoder just for recognition.
        guard engine.videoRoute != .software || engine.audioDelivery != .streamCopy else { return nil }
        #endif
        let tap = engine.installAudioTap(channels: .downmix)
        guard engine.audioTapHasDeliverySource else {
            engine.removeAudioTap()
            return nil
        }
        let iterator = SongTapIterator(tap)
        return AsyncStream(unfolding: { await iterator.next() })
    }

    /// One consumer pulls directly from Aether's bounded stream. No forwarding task,
    /// second PCM queue, or main-actor hop is needed for each audio buffer.
    private final class SongTapIterator: @unchecked Sendable {
        private var iterator: AsyncStream<AudioTapBuffer>.Iterator

        init(_ stream: AsyncStream<AudioTapBuffer>) {
            iterator = stream.makeAsyncIterator()
        }

        func next() async -> SongTapChunk? {
            guard let chunk = await iterator.next() else { return nil }
            return SongTapChunk(
                buffer: chunk.buffer, sourceTime: chunk.sourceTime, discontinuity: chunk.discontinuity
            )
        }
    }

    @MainActor
    public func removeSongTap() {
        engine.removeAudioTap()
    }
}
