#if canImport(AVFoundation)
import Foundation
import Observation
import CoreModels
import CoreNetworking

// MARK: - Host seam

@MainActor
protocol ForegroundReloadCoordinatorHost: AnyObject {
    var reloadPhase: PlayerViewModel.Phase { get }
    var reloadDidStop: Bool { get }
    var reloadEngine: any VideoEngine { get }
    var reloadEngineToken: UUID { get }
    var reloadIsPlozzigenEngine: Bool { get }
    var reloadIntendsPlayback: Bool { get }
    var reloadPlaybackSpeed: Double { get }
    var reloadPlaybackIdentity: UInt { get }
    var reloadPosition: TimeInterval { get }
    func reloadRestorePosition(_ position: TimeInterval) async throws

    func reloadReapplyTrackSelections(to engine: any VideoEngine)
    func reloadLoadTrackOptions()
    func reloadReconcilePaused(_ paused: Bool)
    func reloadFail(_ error: AppError)
}

// MARK: - Coordinator

/// tvOS can suspend without calling `onDisappear`. Aether tears down its pipeline on suspension, so
/// calling `play()` alone cannot resume it.
@MainActor
@Observable
final class ForegroundReloadCoordinator {
    private weak var host: ForegroundReloadCoordinatorHost?

    /// tvOS can deliver several active callbacks for one background entry. Only the first may
    /// rebuild the session.
    private var backgroundGeneration = 0
    private var pendingForegroundReloadGeneration: Int?
    private struct Suspension {
        let engine: UUID
        let playback: UInt
        var position: TimeInterval
        var recoveryArmed = false
    }
    private var suspension: Suspension?
    private var inactiveSnapshot: Suspension?

    var preservedPosition: TimeInterval? {
        guard let host, let suspension,
              host.reloadEngineToken == suspension.engine,
              host.reloadPlaybackIdentity == suspension.playback else { return nil }
        return suspension.position
    }

    private(set) var isRecovering = false

    init(host: ForegroundReloadCoordinatorHost) {
        self.host = host
    }

    func captureBeforeInactivity() {
        guard let host, !host.reloadDidStop, host.reloadPhase == .ready else { return }
        let position = host.reloadPosition
        guard position.isFinite, position >= 0 else {
            PlozzLog.playback.error("Cannot checkpoint an invalid playback position before inactivity.")
            return
        }
        inactiveSnapshot = .init(
            engine: host.reloadEngineToken, playback: host.reloadPlaybackIdentity, position: position
        )
    }

    func captureCoalescedBackground() -> Bool {
        defer { inactiveSnapshot = nil }
        guard let host, let inactiveSnapshot,
              !isRecovering, pendingForegroundReloadGeneration == nil, preservedPosition == nil,
              !host.reloadDidStop, host.reloadPhase == .ready,
              host.reloadEngineToken == inactiveSnapshot.engine,
              host.reloadPlaybackIdentity == inactiveSnapshot.playback,
              inactiveSnapshot.position > 2,
              host.reloadEngine.currentTime.isFinite,
              (0...1).contains(host.reloadEngine.currentTime) else { return false }
        suspension = inactiveSnapshot
        markEnteredBackground()
        HandoffDiagnostics.emit(
            "foreground CLOCK_RESET_AFTER_INACTIVITY saved=\(String(format: "%.3f", inactiveSnapshot.position))"
        )
        return true
    }

    func markEnteredBackground() {
        if preservedPosition != nil { suspension?.recoveryArmed = true }
        if pendingForegroundReloadGeneration == nil {
            backgroundGeneration += 1
            pendingForegroundReloadGeneration = backgroundGeneration
        }
    }

    func captureBeforeSuspension() {
        guard let host, !host.reloadDidStop, host.reloadPhase == .ready else { return }
        if preservedPosition != nil { return }
        let position = host.reloadPosition
        guard position.isFinite, position >= 0 else {
            PlozzLog.playback.error("Cannot preserve an invalid playback position before suspension.")
            return
        }
        suspension = .init(engine: host.reloadEngineToken, playback: host.reloadPlaybackIdentity, position: position)
        HandoffDiagnostics.emit("foreground CHECKPOINT position=\(String(format: "%.3f", position)) playback=\(host.reloadPlaybackIdentity)")
    }

    func noteUserSeek(to position: TimeInterval) {
        guard position.isFinite, position >= 0 else { return }
        if preservedPosition != nil { suspension?.position = position }
        if let host, inactiveSnapshot?.engine == host.reloadEngineToken,
           inactiveSnapshot?.playback == host.reloadPlaybackIdentity {
            inactiveSnapshot?.position = position
        }
    }

    func resume() async {
        guard let host else { return }
        if pendingForegroundReloadGeneration == nil {
            guard !isRecovering else { return }
            // SwiftUI can skip the background notification, but an inactive phase alone
            // does not mean the engine lost its clock.
            if suspension?.recoveryArmed != true,
               host.reloadPhase == .ready, !host.reloadDidStop,
               let position = preservedPosition, position > 2,
               host.reloadEngine.currentTime.isFinite,
               (0...1).contains(host.reloadEngine.currentTime) {
                markEnteredBackground()
                HandoffDiagnostics.emit("foreground CLOCK_RESET_WITHOUT_BACKGROUND saved=\(String(format: "%.3f", position))")
            } else {
                if suspension?.recoveryArmed != true { suspension = nil }
                return
            }
        }
        guard let generation = pendingForegroundReloadGeneration else { return }

        while host.reloadPhase == .loading,
              pendingForegroundReloadGeneration == generation,
              !host.reloadDidStop {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        guard pendingForegroundReloadGeneration == generation,
              host.reloadPhase == .ready,
              !host.reloadDidStop else { return }

        pendingForegroundReloadGeneration = nil
        let recoveringEngine = host.reloadEngine
        let needsReload = recoveringEngine.needsBackgroundReload
        guard needsReload || preservedPosition != nil else { return }
        let recoveringEngineToken = host.reloadEngineToken
        let playbackIdentity = host.reloadPlaybackIdentity
        isRecovering = true
        defer {
            if backgroundGeneration == generation {
                isRecovering = false
            }
        }

        do {
            if needsReload { try await recoveringEngine.reloadAfterForeground() }
            guard backgroundGeneration == generation,
                  host.reloadEngineToken == recoveringEngineToken,
                  host.reloadPlaybackIdentity == playbackIdentity else { return }
            guard !host.reloadDidStop else {
                recoveringEngine.stop()
                return
            }
            recoveringEngine.setPlaybackSpeed(host.reloadPlaybackSpeed)
            if host.reloadIsPlozzigenEngine {
                host.reloadReapplyTrackSelections(to: recoveringEngine)
            }
            if let position = preservedPosition {
                try await host.reloadRestorePosition(position)
            }
        } catch {
            guard backgroundGeneration == generation,
                  host.reloadEngineToken == recoveringEngineToken,
                  host.reloadPlaybackIdentity == playbackIdentity,
                  !host.reloadDidStop else { return }
            recoveringEngine.pause()
            let appError = (error as? AppError) ?? .unknown(String(describing: error))
            HandoffDiagnostics.emit(
                "foreground RESTORE_FAILED position=\(preservedPosition.map { String(format: "%.3f", $0) } ?? "unknown")"
                    + " error=\(HandoffDiagnostics.errorCode(appError))"
            )
            host.reloadFail(appError)
            return
        }

        guard backgroundGeneration == generation,
              host.reloadEngineToken == recoveringEngineToken,
              host.reloadPlaybackIdentity == playbackIdentity else { return }
        guard !host.reloadDidStop else {
            recoveringEngine.stop()
            return
        }

        // Restoring tracks or speed can restart AVPlayer, and user intent can change during
        // the rebuild. Apply the latest intent last without reporting the action twice.
        if host.reloadIntendsPlayback {
            recoveringEngine.play()
        } else {
            recoveringEngine.pause()
        }
        host.reloadReconcilePaused(!host.reloadIntendsPlayback)
        host.reloadLoadTrackOptions()
        HandoffDiagnostics.emit("foreground RESTORED position=\(String(format: "%.3f", recoveringEngine.currentTime)) paused=\(!host.reloadIntendsPlayback)")
        suspension = nil
    }
}

#endif
