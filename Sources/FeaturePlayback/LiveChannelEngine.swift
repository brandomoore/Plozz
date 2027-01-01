#if canImport(AVFoundation)
import CoreGraphics
import CoreModels
import Foundation

public enum LiveChannelEnginePhase: Equatable, Sendable {
    case idle, loading, playing, paused, seeking, rebuffering
    case stalled(reconnecting: Bool)
    case ended, failed

    public var diagnosticCode: String {
        switch self {
        case .idle: "idle"
        case .loading: "loading"
        case .playing: "playing"
        case .paused: "paused"
        case .seeking: "seeking"
        case .rebuffering: "rebuffering"
        case .stalled(let reconnecting): reconnecting ? "reconnecting" : "stalled"
        case .ended: "ended"
        case .failed: "failed"
        }
    }
}

public enum LiveChannelEngineRoute: String, Equatable, Sendable {
    case none, nativeHLS, localHLS, software, audio

    var diagnosticsMode: PlaybackDiagnostics.PlaybackMode {
        switch self {
        case .nativeHLS: .directPlay
        case .localHLS, .software: .plozzigen
        case .none, .audio: .unknown
        }
    }

    public var diagnosticName: String? { // l10n:content — engine route names
        switch self {
        case .none: nil
        case .nativeHLS: "Native HLS (AVPlayer)"
        case .localHLS: "Ingest → loopback HLS"
        case .software: "Software decode"
        case .audio: "Audio only"
        }
    }
}

public struct LiveChannelEngineSnapshot: Equatable, Sendable {
    public var phase: LiveChannelEnginePhase
    public var firstFrameReady: Bool
    public var position: TimeInterval
    public var bufferedPosition: TimeInterval
    public var seekableRange: ClosedRange<TimeInterval>?
    public var canSeekArchive: Bool
    public var behindLiveSeconds: TimeInterval?
    public var route: LiveChannelEngineRoute
    public var isAtLiveEdge: Bool?

    public init(
        phase: LiveChannelEnginePhase = .idle,
        firstFrameReady: Bool = false,
        position: TimeInterval = 0,
        bufferedPosition: TimeInterval = 0,
        seekableRange: ClosedRange<TimeInterval>? = nil,
        canSeekArchive: Bool = false,
        behindLiveSeconds: TimeInterval? = nil,
        route: LiveChannelEngineRoute = .none,
        isAtLiveEdge: Bool? = nil
    ) {
        self.phase = phase
        self.firstFrameReady = firstFrameReady
        self.position = position
        self.bufferedPosition = bufferedPosition
        self.seekableRange = seekableRange
        self.canSeekArchive = canSeekArchive
        self.behindLiveSeconds = behindLiveSeconds
        self.route = route
        self.isAtLiveEdge = isAtLiveEdge
    }
}

public enum LiveChannelDecodeHint: Equatable, Sendable {
    case automatic
    case software
}

public typealias LiveChannelRewindPolicy = CoreModels.LiveChannelRewindPolicy

public struct LiveChannelOutputPolicy: Equatable, Sendable {
    public var isAudible: Bool
    public var sharesAudioSession: Bool
    public var suppressesDisplayMatching: Bool
    public var allowsFastJoin: Bool

    public init(
        isAudible: Bool = true,
        sharesAudioSession: Bool = false,
        suppressesDisplayMatching: Bool = false,
        allowsFastJoin: Bool = true
    ) {
        self.isAudible = isAudible
        self.sharesAudioSession = sharesAudioSession
        self.suppressesDisplayMatching = suppressesDisplayMatching
        self.allowsFastJoin = allowsFastJoin
    }
}

@MainActor
public protocol LiveChannelEngine: VideoEngine {
    var liveSnapshot: LiveChannelEngineSnapshot { get }
    var isAudioOnlyPlaybackReady: Bool { get }
    var onLiveOutputReadinessChanged: (@MainActor () -> Void)? { get set }
    var liveStartupBuffer: LivePlaybackBuffer { get }
    var liveStartupCushionSeconds: TimeInterval? { get }
    var livePlaybackFailureDiagnostic: PlaybackFailureDiagnostic? { get }
    var liveDeliveryEvidence: PlaybackDeliveryEvidence? { get }
    var isCapturingLiveFailureDiagnostic: Bool { get }
    var onLiveSourceReset: (@MainActor () -> Void)? { get set }
    var onProgrammeChanged: (@MainActor () -> Void)? { get set }
    var supportsConcurrentPlayback: Bool { get }
    var liveVideoCodecName: String? { get }
    var supportsLiveSoftwareDecode: Bool { get }
    var liveDecodeHint: LiveChannelDecodeHint { get set }
    var recoverableProgrammeIssue: LibraryChannelError? { get }
    var currentLibraryItem: LibraryChannelItem? { get }
    func configureLiveOutput(_ policy: LiveChannelOutputPolicy)
    #if os(iOS)
    func setLivePresentationContinuation(_ enabled: Bool)
    #endif
    func setWatching(_ isWatching: Bool)
    func loadChannel(_ input: LiveChannelInput) async throws
    func loadChannel(_ input: LiveChannelInput, localRewind: Bool) async throws
    func loadChannel(_ input: LiveChannelInput, localRewind: Bool, preparesRewind: Bool) async throws
    func promoteLocalRewind() -> Bool
    func demoteLocalRewind() -> Bool
    func loadLive(url: URL, httpHeaders: [String: String]) async
    func loadArchive(url: URL, httpHeaders: [String: String], requestedDuration: TimeInterval?) async throws
    func seekToLiveEdge() async
    func liveScrubThumbnail(secondsIntoWindow seconds: TimeInterval, maxWidth: Int) async -> CGImage?
}

public extension LiveChannelEngine {
    func promoteLocalRewind() -> Bool { false }
    func demoteLocalRewind() -> Bool { false }
    func loadChannel(_ input: LiveChannelInput, localRewind: Bool, preparesRewind: Bool) async throws {
        try await loadChannel(input, localRewind: localRewind)
    }
    var isAudioOnlyPlaybackReady: Bool { false }
    var onLiveOutputReadinessChanged: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    var liveStartupBuffer: LivePlaybackBuffer { .automatic }
    var liveStartupCushionSeconds: TimeInterval? { liveStartupBuffer.seconds }
    var livePlaybackFailureDiagnostic: PlaybackFailureDiagnostic? { nil }
    var liveDeliveryEvidence: PlaybackDeliveryEvidence? { nil }
    var isCapturingLiveFailureDiagnostic: Bool { false }
    var supportsConcurrentPlayback: Bool { false }
    var liveVideoCodecName: String? { nil }
    var supportsLiveSoftwareDecode: Bool { false }
    var liveDecodeHint: LiveChannelDecodeHint {
        get { .automatic }
        set {}
    }
    var recoverableProgrammeIssue: LibraryChannelError? { nil }
    var currentLibraryItem: LibraryChannelItem? { nil }
    var onProgrammeChanged: (@MainActor () -> Void)? {
        get { nil }
        set {}
    }
    func configureLiveOutput(_ policy: LiveChannelOutputPolicy) {}
    #if os(iOS)
    func setLivePresentationContinuation(_ enabled: Bool) {}
    #endif
    func setWatching(_ isWatching: Bool) {}
    func liveScrubThumbnail(secondsIntoWindow seconds: TimeInterval, maxWidth: Int) async -> CGImage? { nil }
    func loadChannel(_ input: LiveChannelInput, localRewind: Bool) async throws {
        try await loadChannel(input)
    }
    func loadArchive(url: URL, httpHeaders: [String: String], requestedDuration: TimeInterval?) async throws {
        throw LiveChannelInputError.unsupportedSource
    }
    func loadChannel(_ input: LiveChannelInput) async throws {
        switch input {
        case .stream(let url, let headers):
            await loadLive(url: url, httpHeaders: headers)
        case .archive(let url, let headers, let duration):
            try await loadArchive(url: url, httpHeaders: headers, requestedDuration: duration)
        case .libraryChannel:
            throw LiveChannelInputError.unsupportedSource
        }
    }
}
#endif
