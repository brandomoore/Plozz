import AVFoundation
import CoreModels
import CoreNetworking
import Foundation

/// A retry or subtitle change can replace the engine mid-session, so read it from the host on each
/// pass through the seek loop.
@MainActor
protocol SeekScrubCoordinatorHost: AnyObject {
    var seekEngine: any VideoEngine { get }
    var seekIntendsPlayback: Bool { get }
    var seekDidStop: Bool { get }
    func seekApplyPaused(_ paused: Bool)
    func seekDidSettle()
}

extension SeekScrubCoordinatorHost {
    func seekDidSettle() {}
}

@MainActor
final class SeekScrubCoordinator {
    private weak var host: SeekScrubCoordinatorHost?
    private let controls: PlayerControlsModel

    private var latestSeekTarget: TimeInterval?
    private var seekTask: Task<Void, Never>?
    private var seekCommitTask: Task<Void, Never>?
    private var resumeConfirmTask: Task<Void, Never>?
    private let seekCommitDebounce: UInt64

    /// Seeking to EOF can fault the network-file demuxer and make retries resume at the same
    /// failing position. Leave enough media to trigger a natural end.
    private let endGuard: TimeInterval = 1.0

    init(
        host: SeekScrubCoordinatorHost,
        controls: PlayerControlsModel,
        commitDebounce: UInt64 = 200_000_000 // 200ms
    ) {
        self.host = host
        self.controls = controls
        self.seekCommitDebounce = commitDebounce
    }

    private var engine: (any VideoEngine)? { host?.seekEngine }

    func clampedSeekTarget(_ seconds: TimeInterval) -> TimeInterval {
        let floored = max(0, seconds)
        guard let engine else { return floored }
        let duration = engine.duration
        guard duration.isFinite, duration > endGuard else { return floored }
        return min(floored, duration - endGuard)
    }

    /// AetherEngine can report ready while duration is still zero, which clamps every VOD seek
    /// to the start.
    private func awaitSeekableDuration() async {
        func durationKnown() -> Bool {
            guard let engine else { return true } // torn down — don't block the drain
            return engine.duration.isFinite && engine.duration > 0
        }
        if durationKnown() { return }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if Task.isCancelled || (host?.seekDidStop ?? true) { return }
            if durationKnown() { return }
            try? await Task.sleep(nanoseconds: 50_000_000) // 50ms
        }
    }

    func requestSeek(to seconds: TimeInterval, immediately: Bool = false) {
        let target = clampedSeekTarget(seconds)
        lastRequestedTarget = target
        requestRevision &+= 1
        let intendsPlayback = host?.seekIntendsPlayback ?? true
        if let engine {
            PlaybackTrace.note("requestSeek to=\(String(format: "%.2f", target)) from=\(String(format: "%.2f", controls.currentSeconds)) dir=\(target < controls.currentSeconds ? "BACK" : "fwd") engineState curr=\(String(format: "%.2f", engine.currentTime)) dur=\(String(format: "%.2f", engine.duration))")
        }
        controls.currentSeconds = target
        controls.pendingSeekTarget = target
        controls.isSeeking = true
        latestSeekTarget = target
        updateSeekLanding(for: target)
        cancelResumeConfirm()
        if intendsPlayback { controls.isResumeConfirming = true }
        if immediately {
            cancelSeekCommit()
            if seekTask == nil { startSeekLoop() }
        } else {
            scheduleSeekCommit()
        }
    }

    private func updateSeekLanding(for target: TimeInterval) {
        controls.skipSegments.seekLanding = SeekLandingClassifier.landing(
            forTarget: target, in: controls.skipSegments.segments)
    }

    private func scheduleSeekCommit() {
        seekCommitTask?.cancel()
        guard seekTask == nil else { return }
        seekCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: self?.seekCommitDebounce ?? 200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.seekCommitTask = nil
            if self.seekTask == nil, self.latestSeekTarget != nil {
                self.startSeekLoop()
            }
        }
    }

    private func cancelSeekCommit() {
        seekCommitTask?.cancel()
        seekCommitTask = nil
    }

    private func startSeekLoop() {
        seekTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.host?.seekIntendsPlayback ?? true { self.controls.isResumeConfirming = true }
            await self.awaitSeekableDuration()
            while let next = self.takeLatestSeekTarget() {
                await self.engine?.seek(to: next, kind: .exact)
                // Only stop cancels the seek task. If a new seek cancels it, the
                // old task can clear the new seek's resume flag.
                if Task.isCancelled || (self.host?.seekDidStop ?? true) {
                    self.controls.isResumeConfirming = false
                    self.seekTask = nil
                    return
                }
            }
            self.seekTask = nil
            self.controls.isSeeking = false
            // The engine can pause transiently during a seek, so the mirrored pause
            // state cannot tell whether the viewer wants playback to resume.
            if !Task.isCancelled, !(self.host?.seekDidStop ?? true), self.host?.seekIntendsPlayback ?? false {
                self.confirmResumeAfterSeek()
            } else {
                self.controls.isResumeConfirming = false
                if !(self.host?.seekDidStop ?? true) {
                    self.engine?.pause()
                    self.controls.isPaused = true
                    self.controls.intendsPause = true
                }
            }
            self.host?.seekDidSettle()
        }
    }

    private func confirmResumeAfterSeek() {
        resumeConfirmTask?.cancel()
        controls.isResumeConfirming = true
        resumeConfirmTask = Task { @MainActor [weak self] in
            guard let self, let engine = self.engine else { return }
            ScrubDiagnostics.note("resume-confirm: start t=\(String(format: "%.2f", engine.currentTime)) enginePaused=\(engine.isPaused)")
            var lastTime = engine.currentTime
            var kicks = 0
            // A keyframe snap can advance the clock once while playback stays frozen.
            var advancingStreak = 0
            var attempt = 0
            var checks = 0
            while attempt < 12, checks < Self.resumeConfirmMaximumChecks {
                if Task.isCancelled { return }
                checks += 1
                let stalled = (advancingStreak == 0)
                // Buffered AirPlay can hold the clock still for seconds while
                // output resumes. Repeated pause and play commands restart
                // synchronization.
                if attempt > 0, stalled, engine.isDrivingPostSeekPlayback ||
                    (engine.nowPlayingPlayer.map { $0.timeControlStatus != .paused } ?? false) {
                    engine.nowPlayingPlayer.map(Self.startIfBuffered)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    if Task.isCancelled { return }
                    let now = engine.currentTime
                    if now > lastTime + 0.05 { advancingStreak += 1 }
                    lastTime = now
                    continue
                }
                defer { attempt += 1 }
                if attempt == 0 {
                    engine.play()
                } else if stalled {
                    engine.pause()
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    if Task.isCancelled { return }
                    engine.play()
                    kicks += 1
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
                if Task.isCancelled { return }
                let now = engine.currentTime
                if now > lastTime + 0.05 {
                    advancingStreak += 1
                    lastTime = now
                    if advancingStreak >= 2 {
                        ScrubDiagnostics.note("resume-confirm: resumed after \(kicks) kick(s)")
                        self.controls.isResumeConfirming = false
                        self.resumeConfirmTask = nil
                        return
                    }
                } else {
                    advancingStreak = 0
                    lastTime = now
                }
            }
            if engine.isDrivingPostSeekPlayback {
                ScrubDiagnostics.note("resume-confirm: software output still recovering; preserving playback intent")
                self.controls.isResumeConfirming = false
                self.resumeConfirmTask = nil
                return
            }
            ScrubDiagnostics.note("resume-confirm: gave up still-stalled after \(kicks) kick(s)")
            self.host?.seekApplyPaused(true)
        }
    }

    static let resumeConfirmMaximumChecks = 50

    /// A server converting at playing speed never builds the cushion AVPlayer waits for.
    private static func startIfBuffered(_ player: AVPlayer) {
        guard player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
              player.reasonForWaitingToPlay == .toMinimizeStalls, let item = player.currentItem else { return }
        let now = item.currentTime()
        guard let loaded = item.loadedTimeRanges.map(\.timeRangeValue).first(where: { $0.containsTime(now) }),
              (loaded.end - now).seconds >= 6 else { return }
        player.playImmediately(atRate: player.rate > 0 ? player.rate : player.defaultRate)
    }

    func cancelResumeConfirm() {
        resumeConfirmTask?.cancel()
        resumeConfirmTask = nil
        controls.isResumeConfirming = false
    }

    func cancelAll() {
        requestRevision &+= 1
        cancelSeekCommit()
        seekTask?.cancel()
        seekTask = nil
        cancelResumeConfirm()
    }

    private func takeLatestSeekTarget() -> TimeInterval? {
        guard let target = latestSeekTarget else { return nil }
        latestSeekTarget = nil
        return target
    }

    func seek(to seconds: TimeInterval) async {
        lastRequestedTarget = max(0, seconds)
        requestRevision &+= 1
        controls.isSeeking = true
        controls.currentSeconds = max(0, seconds)
        controls.pendingSeekTarget = max(0, seconds)
        await engine?.seek(to: seconds, kind: .exact)
        controls.isSeeking = false
    }

    private var lastRequestedTarget: TimeInterval?
    private var requestRevision = 0

    func restoreAfterReload(to position: TimeInterval, timeout: Duration = .seconds(30)) async throws {
        guard let recoveringEngine = engine else { throw CancellationError() }
        var deadline = ContinuousClock.now + timeout
        while !recoveringEngine.isPlaybackPositionReady {
            try Task.checkCancellation()
            guard engine === recoveringEngine else { throw CancellationError() }
            guard ContinuousClock.now < deadline else {
                PlozzLog.playback.error("Foreground playback did not become ready to restore its position.")
                throw AppError.invalidResponse
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        let target = controls.pendingSeekTarget ?? clampedSeekTarget(position)
        if !controls.isSeeking, abs(recoveringEngine.currentTime - target) <= 1 { return }
        if !controls.isSeeking { requestSeek(to: target) }
        var revision = requestRevision
        while controls.isSeeking {
            try Task.checkCancellation()
            guard engine === recoveringEngine else { throw CancellationError() }
            if requestRevision != revision {
                revision = requestRevision
                deadline = ContinuousClock.now + timeout
            }
            guard ContinuousClock.now < deadline else {
                PlozzLog.playback.error("Foreground position restoration did not finish.")
                throw AppError.invalidResponse
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        guard engine === recoveringEngine else { throw CancellationError() }
        let expected = lastRequestedTarget ?? target
        guard recoveringEngine.isPlaybackPositionReady,
              recoveringEngine.currentTime.isFinite,
              abs(recoveringEngine.currentTime - expected) <= 2 else {
            HandoffDiagnostics.emit("foreground SEEK_MISSED target=\(String(format: "%.3f", expected)) actual=\(String(format: "%.3f", recoveringEngine.currentTime))")
            throw AppError.invalidResponse
        }
    }
}
