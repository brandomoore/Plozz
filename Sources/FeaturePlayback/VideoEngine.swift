#if canImport(AVFoundation)
import Foundation
import AVFoundation
import CoreModels
#if canImport(UIKit)
import UIKit
#endif

public enum VideoEngineStatus: Equatable, Sendable {
    case idle
    case loading
    case ready
    case failed(AppError)
}

public enum VideoSeekKind: Sendable {
    case fast
    case exact
}

public struct PlayerEngineCapabilities: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let playbackSpeed = PlayerEngineCapabilities(rawValue: 1 << 0)
    public static let audioDelay = PlayerEngineCapabilities(rawValue: 1 << 1)
    public static let subtitleDelay = PlayerEngineCapabilities(rawValue: 1 << 2)
    public static let dialogEnhance = PlayerEngineCapabilities(rawValue: 1 << 3)
    public static let dualSubtitleDecode = PlayerEngineCapabilities(rawValue: 1 << 4)
    public static let videoZoom = PlayerEngineCapabilities(rawValue: 1 << 5)
    public static let volumeBoost = PlayerEngineCapabilities(rawValue: 1 << 6)
    public static let surroundVolumeBoost = PlayerEngineCapabilities(rawValue: 1 << 7)
}

public typealias PlayerVolumeBoost = CoreModels.PlayerVolumeBoost

public struct SpatialBoostPrompt: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let trackID: Int
    public let level: PlayerVolumeBoost

    public init(trackID: Int, level: PlayerVolumeBoost) {
        self.trackID = trackID
        self.level = level
    }
}

extension PlayerVolumeBoost {
    func stepped(_ direction: Int) -> Self {
        let levels = Self.allCases
        guard let index = levels.firstIndex(of: self) else { return self }
        return levels[min(levels.count - 1, max(0, index + direction.signum()))]
    }
}

@MainActor
public protocol ScheduledASSArtworkSink: AnyObject {
    func display(_ cues: [CoreModels.SubtitleCue], at time: Double, clock: SubtitlePresentationClock)
    func reset()
}

public enum SubtitlePresentationClock: Equatable {
    case player(AVPlayerItem)
    case software(CMTimebase)

    public var timebase: CMTimebase? {
        switch self {
        case .player(let item): item.timebase
        case .software(let clock): clock
        }
    }

    public var seconds: Double {
        switch self {
        case .player(let item): item.currentTime().seconds
        case .software(let clock): CMTimebaseGetTime(clock).seconds
        }
    }
}

public struct SubtitlePicture: Sendable, Equatable {
    public let source: Double
    public let presentation: Double

    public init(source: Double, presentation: Double) {
        self.source = source
        self.presentation = presentation
    }
}

@MainActor
public protocol VideoEngine: AnyObject {
    var subtitleClipRanges: [String: [Range<Double>]] { get }
    var canChangeDolbyVisionProfile7: Bool { get }
    var canChangeVideoUpscaling: Bool { get }
    func setVideoUpscaling(_ selection: PlaybackVideoUpscaling) async throws
    #if canImport(UIKit)
    var discMenu: DiscMenuPlaybackState? { get }
    func discVideos() async throws -> [DiscVideo]
    #endif
    func installSongTap() -> AsyncStream<SongTapChunk>?
    func removeSongTap()
    var supportsActivePictureAnalysis: Bool { get }
    /// Keep the ID stable across seeks and analysis resets, but change it on stop or source
    /// replacement so retained picture bounds never cross sources.
    var activePictureSourceID: UUID? { get }
    func sampleActivePicture() async -> VideoActivePictureState
    func stopActivePictureAnalysis()
    var nowPlayingPlayer: AVPlayer? { get }
    var isDrivingPostSeekPlayback: Bool { get }

    #if os(iOS) || os(tvOS)
    func previewVideoFrame() -> CVPixelBuffer?
    var previewFrameGeneration: UInt64? { get }
    #endif

    func setBackgroundAudioEnabled(_ enabled: Bool)
    #if os(iOS)
    func setExternalDisplayActive(_ active: Bool)
    #endif
    var needsBackgroundReload: Bool { get }
    var isSessionReloading: Bool { get }
    var maximumPlaybackSpeed: Double { get }
    var streamingFailure: StreamingPlaybackFailure? { get }
    var networkFilePlaybackEvidence: NetworkFilePlaybackEvidence? { get }
    var streamingOutputDynamicRange: SourceDynamicRange? { get }
    var streamingOutputVideoCodec: DirectPlayVideoCodec? { get }
    var diagnosticRoute: PlaybackFailureEvidence.Route? { get }
    var onDiagnosticPhaseChanged: (@MainActor (PlaybackDiagnosticJournal.Phase) -> Void)? { get set }

    // MARK: Lifecycle

    func load(request: PlaybackRequest, startPosition: TimeInterval) async

    func play()

    func pause()

    func reloadAfterForeground() async throws

    func seek(to seconds: TimeInterval) async

    func seek(to seconds: TimeInterval, kind: VideoSeekKind) async

    func stop()

    func stop(preserveDisplayMode: Bool)

    /// Stopping decode does not wait for the SMB cursor to close. Await transport shutdown
    /// before reopening the source.
    func drainTransport() async

    // MARK: Live tunables

    var capabilities: PlayerEngineCapabilities { get }

    func setPlaybackSpeed(_ rate: Double)

    func setAudioDelay(_ seconds: TimeInterval)
    func setAudioDelayLive(_ seconds: TimeInterval) -> Bool
    var audioDelaySeconds: TimeInterval { get }
    var volumeBoost: PlayerVolumeBoost { get }
    var spatialBoostPrompt: SpatialBoostPrompt? { get }
    func resolveSpatialBoost(_ prompt: SpatialBoostPrompt, keepOn: Bool)
    func setVolumeBoost(_ boost: PlayerVolumeBoost, replacingSpatialAudio: Bool)

    func setSubtitleDelay(_ seconds: TimeInterval)

    func updateSubtitleStyle(_ style: SubtitleStyle)

    func setDialogEnhanceEnabled(_ enabled: Bool)

    func setScrubRefreshBoost(_ enabled: Bool)

    // MARK: Observable state

    var displayName: String { get }

    var status: VideoEngineStatus { get }

    var isPaused: Bool { get }

    var preventsDisplaySleep: Bool { get }

    var hasPresentedVideoFrame: Bool { get }

    var currentTime: TimeInterval { get }
    var audioTapPresentationTime: TimeInterval { get }
    var subtitlePresentationTime: TimeInterval { get }
    var dialogueFrameDuration: TimeInterval { get }
    var decodedSubtitleClock: SubtitlePresentationClock? { get }
    func decodedSubtitlePictures(from start: Double, through end: Double) -> [SubtitlePicture]
    func renderSubtitles(at time: TimeInterval, style: SubtitleStyle)
    func renderSubtitles(at presentationTime: TimeInterval, offset: TimeInterval, style: SubtitleStyle)
    func setScheduledASSArtworkSink(_ sink: (any ScheduledASSArtworkSink)?)
    func setFrameSubtitleSelection(_ select: @escaping @MainActor ([MediaTrack]) -> Int?)
    func updateFrameSubtitlePresentation(eligible: Bool, offset: Double) -> Bool

    /// A decoder can report ready before the initial seek or foreground reload settles, making
    /// a corrective seek premature.
    var isPlaybackPositionReady: Bool { get }

    var duration: TimeInterval { get }

    var furthestObservedPosition: TimeInterval { get }

    var bufferedPosition: TimeInterval { get }

    var liveTelemetry: EngineLiveTelemetry? { get }

    var probedSourceFacts: EngineProbedSourceFacts? { get }

    var videoAspectRatio: Double? { get }
    var croppedSurfaceAspectRatio: Double? { get }

    // MARK: Tracks

    var audioTracks: [MediaTrack] { get }

    var subtitleTracks: [MediaTrack] { get }

    var chapters: [MediaChapter] { get }

    var currentAudioTrackID: Int? { get }

    func selectAudioTrack(_ track: MediaTrack?)

    func selectSubtitleTrack(_ track: MediaTrack?)
    /// Presentation callbacks cannot recover earlier cues needed for an offset after a seek.
    /// Only complete or seekable cue sources support timing changes.
    func supportsSubtitleTimingAdjustments(for track: MediaTrack) -> Bool

    func selectSecondarySubtitleTrack(_ track: MediaTrack?)

    // MARK: Orchestration callbacks

    var onProgress: (@MainActor () -> Void)? { get set }

    var onFailure: (@MainActor (AppError) -> Void)? { get set }

    var onEnded: (@MainActor () -> Void)? { get set }

    var onTracksChanged: (@MainActor () -> Void)? { get set }

    var onChaptersChanged: (@MainActor () -> Void)? { get set }

    var onProbedSourceFactsChanged: (@MainActor (EngineProbedSourceFacts) -> Void)? { get set }

    /// Both subtitle callbacks can include decoded cues ahead of playback. Filter by playhead
    /// time before drawing.
    var onSubtitleCues: (@MainActor ([SubtitleCue]) -> Void)? { get set }

    var onSecondarySubtitleCues: (@MainActor ([SubtitleCue]) -> Void)? { get set }

    // MARK: View

    #if canImport(UIKit)
    func makeVideoOutputView() -> UIView
    #endif
}

public extension VideoEngine {
    var canChangeDolbyVisionProfile7: Bool { false }
    var canChangeVideoUpscaling: Bool { false }
    func setVideoUpscaling(_ selection: PlaybackVideoUpscaling) async throws {
        throw AppError.unknown("This playback route cannot change upscaling.")
    }
    #if canImport(UIKit)
    var discMenu: DiscMenuPlaybackState? { nil }
    func discVideos() async throws -> [DiscVideo] { throw CocoaError(.featureUnsupported) }
    #endif
    func installSongTap() -> AsyncStream<SongTapChunk>? { nil }
    func removeSongTap() {}
    var supportsActivePictureAnalysis: Bool { false }
    var activePictureSourceID: UUID? { nil }
    func sampleActivePicture() async -> VideoActivePictureState { .unsupported }
    func stopActivePictureAnalysis() {}
    var subtitleClipRanges: [String: [Range<Double>]] { [:] }
    var subtitlePresentationTime: TimeInterval { currentTime }
    var dialogueFrameDuration: TimeInterval { 0 }
    var decodedSubtitleClock: SubtitlePresentationClock? { nil }
    func decodedSubtitlePictures(from start: Double, through end: Double) -> [SubtitlePicture] { [] }
    var audioTapPresentationTime: TimeInterval { currentTime }
    func renderSubtitles(at time: TimeInterval, style: SubtitleStyle) {}
    func renderSubtitles(at presentationTime: TimeInterval, offset: TimeInterval, style: SubtitleStyle) {
        renderSubtitles(at: presentationTime - offset, style: style)
    }
    func setScheduledASSArtworkSink(_ sink: (any ScheduledASSArtworkSink)?) {}
    func setFrameSubtitleSelection(_ select: @escaping @MainActor ([MediaTrack]) -> Int?) {}
    func updateFrameSubtitlePresentation(eligible: Bool, offset: Double) -> Bool { false }
    func supportsSubtitleTimingAdjustments(for track: MediaTrack) -> Bool { true }
    var streamingFailure: StreamingPlaybackFailure? { nil }
    var networkFilePlaybackEvidence: NetworkFilePlaybackEvidence? { nil }
    var streamingOutputDynamicRange: SourceDynamicRange? { nil }
    var streamingOutputVideoCodec: DirectPlayVideoCodec? { nil }
    var diagnosticRoute: PlaybackFailureEvidence.Route? { nil }
    var onDiagnosticPhaseChanged: (@MainActor (PlaybackDiagnosticJournal.Phase) -> Void)? {
        get { nil }
        set {}
    }
    var needsBackgroundReload: Bool { true }
    var isSessionReloading: Bool { false }
    var maximumPlaybackSpeed: Double { 4 }
    var nowPlayingPlayer: AVPlayer? { nil }
    var isDrivingPostSeekPlayback: Bool { false }
    #if os(iOS) || os(tvOS)
    func previewVideoFrame() -> CVPixelBuffer? { nil }
    var previewFrameGeneration: UInt64? { nil }
    #endif
    func setBackgroundAudioEnabled(_ enabled: Bool) {}
    #if os(iOS)
    func setExternalDisplayActive(_ active: Bool) {
        nowPlayingPlayer?.preventsDisplaySleepDuringVideoPlayback = !active
    }
    #endif

    func reloadAfterForeground() async throws {}

    var bufferedPosition: TimeInterval { 0 }

    var croppedSurfaceAspectRatio: Double? { nil }
    var videoAspectRatio: Double? {
        guard let width = probedSourceFacts?.videoWidth,
              let height = probedSourceFacts?.videoHeight,
              width > 0,
              height > 0 else {
            return nil
        }
        return Double(width) / Double(height)
    }

    func stop(preserveDisplayMode: Bool) { stop() }

    func drainTransport() async {}

    func selectSecondarySubtitleTrack(_ track: MediaTrack?) {}

    var currentAudioTrackID: Int? { nil }

    var chapters: [MediaChapter] { [] }
    var onChaptersChanged: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }

    var liveTelemetry: EngineLiveTelemetry? { nil }

    var probedSourceFacts: EngineProbedSourceFacts? { nil }

    var displayName: String { "Player" }

    var preventsDisplaySleep: Bool { !isPaused }
    var hasPresentedVideoFrame: Bool { false }
    var isPlaybackPositionReady: Bool { status == .ready }

    func seek(to seconds: TimeInterval, kind: VideoSeekKind) async {
        await seek(to: seconds)
    }

    var capabilities: PlayerEngineCapabilities { [] }
    func setPlaybackSpeed(_ rate: Double) {}
    func setAudioDelay(_ seconds: TimeInterval) {}
    func setAudioDelayLive(_ seconds: TimeInterval) -> Bool { false }
    var audioDelaySeconds: TimeInterval { 0 }
    var volumeBoost: PlayerVolumeBoost { .off }
    var spatialBoostPrompt: SpatialBoostPrompt? { nil }
    func resolveSpatialBoost(_ prompt: SpatialBoostPrompt, keepOn: Bool) {}
    func setVolumeBoost(_ boost: PlayerVolumeBoost, replacingSpatialAudio: Bool) {}
    func setSubtitleDelay(_ seconds: TimeInterval) {}
    func updateSubtitleStyle(_ style: SubtitleStyle) {}
    func setDialogEnhanceEnabled(_ enabled: Bool) {}
    func setScrubRefreshBoost(_ enabled: Bool) {}
}
#endif

#if os(iOS)
import AVKit

public protocol PictureInPicturePresentingEngine: AnyObject {
    func pictureInPicturePlayerLayer() -> AVPlayerLayer?
    func setPictureInPictureActive(_ active: Bool)

    var continuesPlaybackInBackground: Bool { get }

    var externalPlaybackRouteName: String? { get }

    /// Audio changes and handoffs can replace the player layer. A Picture in Picture controller
    /// bound to the old layer cannot present.
    var onPresentationLayerChanged: (() -> Void)? { get set }

    func setNativeSubtitlesActive(_ active: Bool)
}
#endif
