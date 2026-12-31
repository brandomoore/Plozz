#if canImport(AVFoundation)
import Foundation
import AVFoundation
import Observation
import CoreModels
import CoreNetworking

// MARK: - Failure fallback policy (pure)

enum EngineFailureAction: Equatable {
    case ignoreStale
    case failNoRequest
    case retryFreshNetworkFile(resume: TimeInterval)
    case retryMediaServices(kind: PlaybackEngineKind, resume: TimeInterval)
    case swapAlternate(kind: PlaybackEngineKind, resume: TimeInterval)
    case forceServerTranscode(resume: TimeInterval?)
    case exhausted
}

struct EngineFallbackState: Equatable {
    var hasTriedAlternateEngine = false
    var hasRetriedNetworkFileEngine = false
    var hasAttemptedTranscodeFallback = false
    var hasRetriedMediaServices = false

    mutating func takeServerTranscodeFallback() -> Bool {
        guard !hasAttemptedTranscodeFallback else { return false }
        hasAttemptedTranscodeFallback = true
        return true
    }
}

enum EngineFailurePolicy {
    /// Aether accepts only one source, so switching to it would lose the separate audio in a
    /// native trailer composition.
    static func decide(
        tokenMatches: Bool,
        hasRequest: Bool,
        isNetworkFile: Bool,
        isTranscoding: Bool,
        hasExternalAudio: Bool,
        currentEngineKind: PlaybackEngineKind,
        alternateEngineKind: PlaybackEngineKind?,
        resume: TimeInterval,
        allowsCompatibilityFallback: Bool = true,
        mediaServicesReset: Bool = false,
        state: inout EngineFallbackState
    ) -> EngineFailureAction {
        guard tokenMatches else { return .ignoreStale }
        guard hasRequest else { return .failNoRequest }
        if mediaServicesReset {
            guard !state.hasRetriedMediaServices else { return .exhausted }
            state.hasRetriedMediaServices = true
            return .retryMediaServices(kind: currentEngineKind, resume: resume)
        }
        guard allowsCompatibilityFallback else { return .exhausted }

        if isNetworkFile, currentEngineKind == .plozzigen, !state.hasRetriedNetworkFileEngine {
            state.hasRetriedNetworkFileEngine = true
            return .retryFreshNetworkFile(resume: resume)
        }

        if !isTranscoding, !state.hasTriedAlternateEngine, !hasExternalAudio,
           let alternate = alternateEngineKind,
           !(alternate == .native && isNetworkFile) {
            state.hasTriedAlternateEngine = true
            return .swapAlternate(kind: alternate, resume: resume)
        }

        if !isNetworkFile, !isTranscoding, state.takeServerTranscodeFallback() {
            return .forceServerTranscode(resume: resume > 1 ? resume : nil)
        }

        return .exhausted
    }
}

// MARK: - Host seam

@MainActor
protocol EngineHandoffCoordinatorHost: AnyObject {
    var handoffStyle: SubtitleStyle { get }
    var handoffRequest: PlaybackRequest? { get }
    var handoffItemID: String { get }
    var handoffStartPositionOverride: TimeInterval? { get }
    var handoffPreservedRetryRange: SourceDynamicRange? { get }
    var handoffDidStop: Bool { get }
    var handoffDynamicRangeLoadGeneration: UInt { get }
    var handoffMediaServicesResumePosition: TimeInterval { get }
    func handoffPrepareMediaServicesRecovery()

    func handoffSetPendingPreservedDynamicRange(_ range: SourceDynamicRange?)

    func handoffConfigureEngineCallbacks()
    func handoffPlayResolved(
        _ request: PlaybackRequest,
        engineKind: PlaybackEngineKind,
        startPosition: TimeInterval,
        recoveryEvent: PlaybackDiagnosticJournal.Event
    ) async
    func handoffStartPlayback(forceTranscode: Bool, resumeOverride: TimeInterval?) async
    func handoffSetPhase(_ phase: PlayerViewModel.Phase)
    func handoffClearFirstFrameWait()
    func handoffHandleStartupTimeout() -> Bool
}

extension EngineHandoffCoordinatorHost {
    func handoffHandleStartupTimeout() -> Bool { false }
}
// MARK: - Coordinator

@MainActor
@Observable
final class EngineHandoffCoordinator {
    @ObservationIgnored private weak var host: EngineHandoffCoordinatorHost?
    @ObservationIgnored private let engineFactory: EngineFactory
    @ObservationIgnored private let initialStyle: SubtitleStyle
    @ObservationIgnored private let watchdogTimeout: TimeInterval

    private(set) var engine: any VideoEngine
    private(set) var currentEngineKind: PlaybackEngineKind
    @ObservationIgnored private var engineRequiresReplacement = false
    private(set) var engineToken = UUID()

    @ObservationIgnored private var fallbackState = EngineFallbackState()
    @ObservationIgnored private var mediaServicesRecoveryToken: UUID?

    var isAwaitingMediaServicesRecovery: Bool {
        notePresentedFrame()
        return mediaServicesRecoveryToken == engineToken
    }

    func notePresentedFrame() {
        if mediaServicesRecoveryToken == engineToken, engine.hasPresentedVideoFrame {
            mediaServicesRecoveryToken = nil
        }
    }
    @ObservationIgnored private var hasCommittedInitialEngine = false

    @ObservationIgnored private var watchdogTask: Task<Void, Never>?
    /// Recovery rearms the watchdog, cancelling its task. Running recovery on that task would
    /// cancel its own request.
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?

    init(
        host: EngineHandoffCoordinatorHost,
        engineFactory: EngineFactory,
        adopted: PlayerViewModel.PrefetchedPlayback?,
        initialStyle: SubtitleStyle,
        watchdogTimeout: TimeInterval = 30
    ) {
        self.host = host
        self.engineFactory = engineFactory
        self.initialStyle = initialStyle
        self.watchdogTimeout = watchdogTimeout

        if adopted?.engineKind != .native,
           let makePlozzigen = engineFactory.makePlozzigen, let plozzigen = makePlozzigen() {
            self.engine = plozzigen
            self.currentEngineKind = .plozzigen
            HandoffDiagnostics.emit("engine BOOT plozzigen")
        } else {
            self.engine = engineFactory.makeNative(initialStyle)
            self.currentEngineKind = .native
        }
    }

    // MARK: Engine construction / swapping

    private var style: SubtitleStyle { host?.handoffStyle ?? initialStyle }

    private func makeEngine(
        _ kind: PlaybackEngineKind
    ) -> (engine: any VideoEngine, kind: PlaybackEngineKind) {
        switch kind {
        case .hybrid, .plozzigen:
            if let makePlozzigen = engineFactory.makePlozzigen, let engine = makePlozzigen() {
                return (engine, .plozzigen)
            }
            return (engineFactory.makeNative(style), .native)
        case .native:
            return (engineFactory.makeNative(style), .native)
        }
    }

    private func clearEngineCallbacks() {
        engine.onProgress = nil
        engine.onFailure = nil
        engine.onDiagnosticPhaseChanged = nil
        engine.onEnded = nil
        engine.onTracksChanged = nil
        engine.onProbedSourceFactsChanged = nil
        engine.onSubtitleCues = nil
        engine.onSecondarySubtitleCues = nil
    }

    @discardableResult
    private func switchEngine(to kind: PlaybackEngineKind) -> PlaybackEngineKind {
        guard kind != currentEngineKind || engineRequiresReplacement else {
            return currentEngineKind
        }
        clearEngineCallbacks()
        if !engineRequiresReplacement {
            engine.stop()
        }
        let replacement = makeEngine(kind)
        engine = replacement.engine
        currentEngineKind = replacement.kind
        engineRequiresReplacement = false
        engineToken = UUID()
        host?.handoffConfigureEngineCallbacks()
        return currentEngineKind
    }

    private func replaceEngineForRetry(
        _ kind: PlaybackEngineKind,
        preserveDisplayMode: Bool
    ) async -> Bool {
        guard let host else { return false }
        let oldEngine = engine
        let replacementGeneration = host.handoffDynamicRangeLoadGeneration
        clearEngineCallbacks()
        oldEngine.stop(preserveDisplayMode: preserveDisplayMode)
        engineRequiresReplacement = true
        // Drain the old SMB session before resolving the retry because the old cursor
        // releases its lease asynchronously on deinit.
        await oldEngine.drainTransport()
        guard !Task.isCancelled, !host.handoffDidStop,
              host.handoffDynamicRangeLoadGeneration == replacementGeneration else {
            return false
        }
        let replacement = makeEngine(kind)
        engine = replacement.engine
        currentEngineKind = replacement.kind
        engineRequiresReplacement = false
        engineToken = UUID()
        host.handoffConfigureEngineCallbacks()
        return true
    }

    @discardableResult
    func commitEngineForPlayback(_ kind: PlaybackEngineKind) -> PlaybackEngineKind {
        guard hasCommittedInitialEngine else {
            hasCommittedInitialEngine = true
            guard kind != currentEngineKind else { return currentEngineKind }
            clearEngineCallbacks()
            engine.stop()
            let replacement = makeEngine(kind)
            engine = replacement.engine
            currentEngineKind = replacement.kind
            host?.handoffConfigureEngineCallbacks()
            return currentEngineKind
        }
        return switchEngine(to: kind)
    }

    private var alternateEngineKind: PlaybackEngineKind? {
        switch currentEngineKind {
        case .native:
            return engineFactory.plozzigenAvailable ? .plozzigen : nil
        case .hybrid, .plozzigen:
            return .native
        }
    }

    // MARK: Stall watchdog

    func armPlaybackWatchdog(startPosition: TimeInterval) {
        watchdogTask?.cancel()
        let timeout = watchdogTimeout
        let threshold = startPosition + 0.5
        let watchedEngineToken = engineToken
        watchdogTask = Task { [weak self] in
            let pollNanos: UInt64 = 2_000_000_000
            var waited: TimeInterval = 0
            while waited < timeout {
                try? await Task.sleep(nanoseconds: pollNanos)
                if Task.isCancelled { return }
                guard let self else { return }
                if self.engine.currentTime > threshold { return }
                if self.engine.isPaused { return }
                waited += 2
            }
            if Task.isCancelled { return }
            guard let self else { return }
            if self.engine.currentTime <= threshold, !self.engine.isPaused {
                PlozzLog.playback.info("Playback watchdog: no progress before deadline; triggering fallback")
                self.launchStallRecovery(token: watchedEngineToken)
            }
        }
    }

    private func launchStallRecovery(token: UUID) {
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            guard let self, self.engineToken == token else { return }
            if self.host?.handoffHandleStartupTimeout() == true { return }
            await self.handleEngineFailure(.invalidResponse, sourceEngineToken: token)
        }
    }

    func cancelWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
    }

    func cancelWatchdogAndRecovery() {
        watchdogTask?.cancel()
        watchdogTask = nil
        recoveryTask?.cancel()
        recoveryTask = nil
    }

    // MARK: Cross-engine failure fallback

    func resetFallbackState() {
        fallbackState = EngineFallbackState()
        mediaServicesRecoveryToken = nil
    }

    var hasUsedServerTranscodeFallback: Bool { fallbackState.hasAttemptedTranscodeFallback }

    func takeServerTranscodeFallback() -> Bool {
        fallbackState.takeServerTranscodeFallback()
    }

    private static func redactedFailureDetail(_ error: AppError) -> String {   // l10n:content — redacted diagnostic detail
        guard case .unknown(let message) = error, !message.isEmpty else { return "" }
        return " detail=\(HandoffDiagnostics.redactedDetail(message))"
    }

    func handleEngineFailure(_ error: AppError, sourceEngineToken: UUID) async {
        guard let host, !host.handoffDidStop, !Task.isCancelled else { return }
        let detail = Self.redactedFailureDetail(error)
        let itemID = host.handoffItemID
        let request = host.handoffRequest

        let isNetworkFile: Bool
        if request?.playbackSource?.requiresNetworkFileResolver == true {
            isNetworkFile = true
        } else {
            isNetworkFile = false
        }

        let mediaServicesReset = engine.streamingFailure?.kind == .mediaServicesReset
        let resumeFrom = max(engine.furthestObservedPosition, engine.currentTime)
        let resume = mediaServicesReset ? host.handoffMediaServicesResumePosition : resumeFrom > 1
            ? resumeFrom
            : (host.handoffStartPositionOverride ?? request?.startPosition ?? 0)

        let action = EngineFailurePolicy.decide(
            tokenMatches: sourceEngineToken == engineToken,
            hasRequest: request != nil,
            isNetworkFile: isNetworkFile,
            isTranscoding: request?.isTranscoding ?? false,
            hasExternalAudio: request?.externalAudioURL != nil,
            currentEngineKind: currentEngineKind,
            alternateEngineKind: alternateEngineKind,
            resume: resume,
            allowsCompatibilityFallback: request?.usesUnidentifiedDiscTimeline != true
                && !isAwaitingMediaServicesRecovery && PlayerViewModel.streamingFailure(
                error, evidence: engine.streamingFailure
            )?.allowsCodecFallback != false,
            mediaServicesReset: mediaServicesReset,
            state: &fallbackState
        )

        switch action {
        case .ignoreStale:
            HandoffDiagnostics.emit(
                "engine FAILURE_IGNORED stale-callback item=\(itemID) "
                    + "error=\(HandoffDiagnostics.errorCode(error))\(detail)"
            )

        case .failNoRequest:
            HandoffDiagnostics.emit(
                "engine FAILED item=\(itemID) request=nil "
                    + "error=\(HandoffDiagnostics.errorCode(error))\(detail)"
            )
            host.handoffSetPhase(.failed(error))

        case .retryFreshNetworkFile(let resume):
            guard let request else { host.handoffSetPhase(.failed(error)); return }
            HandoffDiagnostics.emit(
                "engine RETRY_FRESH item=\(itemID) engine=plozzigen "
                    + "error=\(HandoffDiagnostics.errorCode(error))\(detail)"
            )
            host.handoffSetPhase(.loading)
            let preservedRange = host.handoffPreservedRetryRange
            guard await replaceEngineForRetry(
                .plozzigen,
                preserveDisplayMode: preservedRange != nil
            ) else { return }
            host.handoffSetPendingPreservedDynamicRange(preservedRange)
            await host.handoffPlayResolved(
                request, engineKind: .plozzigen, startPosition: resume, recoveryEvent: .compatibilityRetry
            )

        case .retryMediaServices(let kind, let resume):
            guard let request else { host.handoffSetPhase(.failed(error)); return }
            HandoffDiagnostics.emit("engine MEDIA_SERVICES_RESET retry=fresh engine=\(kind.rawValue)")
            host.handoffPrepareMediaServicesRecovery()
            guard await replaceEngineForRetry(kind, preserveDisplayMode: false) else { return }
            mediaServicesRecoveryToken = engineToken
            await host.handoffPlayResolved(
                request, engineKind: kind, startPosition: resume, recoveryEvent: .mediaServicesRetry
            )

        case .swapAlternate(let kind, let resume):
            guard let request else { host.handoffSetPhase(.failed(error)); return }
            PlozzLog.playback.info("Engine failed; swapping to the alternate engine")
            await host.handoffPlayResolved(
                request, engineKind: kind, startPosition: resume, recoveryEvent: .compatibilityRetry
            )

        case .forceServerTranscode(let resume):
            PlozzLog.playback.info("Direct play failed; retrying with server transcode")
            await host.handoffStartPlayback(forceTranscode: true, resumeOverride: resume)

        case .exhausted:
            HandoffDiagnostics.emit(
                "engine FAILED item=\(itemID) engine=\(currentEngineKind.rawValue) "
                    + "error=\(HandoffDiagnostics.errorCode(error))\(detail) exhausted=true"
            )
            host.handoffClearFirstFrameWait()
            host.handoffSetPhase(.failed(error))
        }
    }
}
#endif
