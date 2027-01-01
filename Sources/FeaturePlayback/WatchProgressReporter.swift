import CoreModels
import CoreNetworking
import Foundation
import TraktService

@MainActor
protocol WatchProgressReporterHost: AnyObject {
    var reporterEngineCurrentTime: TimeInterval { get }
    var reporterEngineDuration: TimeInterval { get }
    var reporterEngineIsPaused: Bool { get }
    var reporterControlsDuration: TimeInterval { get }
    var reporterRequest: PlaybackRequest? { get }
    var reporterResumePosition: TimeInterval { get }
}

@MainActor
final class WatchProgressReporter {
    private weak var host: WatchProgressReporterHost?
    private let provider: any MediaProvider
    private let itemID: String
    private let scrobbler: any TraktScrobbling
    private let checkpointInterval: TimeInterval
    private let scrobblesLibraryItem: Bool
    private let onCheckpoint: @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void
    private let onTrackerPlayback: @Sendable (TrackerPlaybackSample) -> Void
    private let trackerSessionID = UUID()
    private var trackerStartedAt: Date?
    private var duration = WatchProgressDuration()
    private let now: () -> Date

    private var checkpointTask: Task<Void, Never>?
    private var lastCheckpointPosition: TimeInterval = 0

    private var hasEnqueuedPlaybackStart = false
    private var lastActivity: (date: Date, progress: PlaybackProgress)?
    private var pausedCheckIn: Task<Void, Never>?
    private(set) var wasPlayedElsewhere = false
    private var pendingPlaybackStateReport: Bool?
    private var isEndingSession = false
    private var reportTail: Task<Void, Never>?
    private var terminalReport: Task<Void, Never>?
    private var pendingProgress: (entry: PendingProgress, task: Task<Void, Never>)?

    private struct Report {
        let progress: PlaybackProgress
        let event: PlaybackEvent
        let item: MediaItem
        let percent: Double
        let scrobble: Bool
        let permitsSourceHistory: Bool
    }

    private final class PendingProgress {
        var report: Report?

        init(_ report: Report) {
            self.report = report
        }
    }

    init(
        host: WatchProgressReporterHost,
        provider: any MediaProvider,
        itemID: String,
        scrobbler: any TraktScrobbling,
        checkpointInterval: TimeInterval,
        scrobblesLibraryItem: Bool = true,
        onCheckpoint: @escaping @Sendable (_ position: TimeInterval, _ watchedPercent: Double) -> Void,
        onTrackerPlayback: @escaping @Sendable (TrackerPlaybackSample) -> Void = { _ in },
        now: @escaping () -> Date = Date.init
    ) {
        self.host = host
        self.provider = provider
        self.itemID = itemID
        self.scrobbler = scrobbler
        self.checkpointInterval = checkpointInterval
        self.scrobblesLibraryItem = scrobblesLibraryItem
        self.onCheckpoint = onCheckpoint
        self.onTrackerPlayback = onTrackerPlayback
        self.now = now
    }

    // MARK: - Reporting

    func beginSession() {
        discardPendingProgress()
        duration.beginSession()
        hasEnqueuedPlaybackStart = false
        pendingPlaybackStateReport = nil
        isEndingSession = false
        terminalReport = nil
    }

    func report(
        event: PlaybackEvent,
        isPaused: Bool,
        positionOverride: TimeInterval? = nil,
        durationOverride: TimeInterval? = nil
    ) async {
        await enqueueReport(
            event: event, isPaused: isPaused,
            positionOverride: positionOverride, durationOverride: durationOverride
        )?.value
    }

    func finishSession(
        position: TimeInterval, duration: TimeInterval?, scrobble: Bool = true
    ) -> Task<Void, Never>? {
        enqueueReport(
            event: .stop, isPaused: true, positionOverride: position,
            durationOverride: duration, scrobble: scrobble
        )
    }

    @discardableResult
    private func enqueueReport(
        event: PlaybackEvent,
        isPaused: Bool,
        positionOverride: TimeInterval? = nil,
        durationOverride: TimeInterval? = nil,
        scrobble: Bool = true
    ) -> Task<Void, Never>? {
        if event == .stop {
            if let terminalReport { return terminalReport }
            cancel()
        } else if isEndingSession {
            return nil
        }
        guard let host, let request = host.reporterRequest,
              !request.suppressOrdinaryWatchReporting else { return nil }
        if event == .start, trackerStartedAt == nil { trackerStartedAt = Date() }
        captureTrackerDuration()
        let position = positionOverride ?? host.reporterEngineCurrentTime
        let finalSample = event == .stop && scrobble
            ? trackerSample(item: request.item, position: position, isFinal: true) : nil
        let knownDuration = WatchProgressMath.knownDuration(
            engineDuration: durationOverride ?? 0,
            controlsDuration: knownPlaybackDuration() ?? 0,
            itemRuntime: nil
        )
        let progress = PlaybackProgress(
            itemID: itemID,
            playSessionID: request.playSessionID,
            positionSeconds: position,
            isPaused: isPaused,
            durationSeconds: duration.measuredFile?.seconds ?? knownDuration,
            measuredFileRevision: duration.measuredFile?.revision
        )
        let percent = WatchProgressMath.watchedPercent(
            position: position, engineDuration: knownDuration ?? 0, itemRuntime: nil
        )
        let report = Report(
            progress: progress, event: event, item: request.item, percent: percent,
            scrobble: scrobble && scrobblesLibraryItem
                && !request.item.isExtra && !request.item.isTrailer && !request.item.isYouTubeTrailer,
            permitsSourceHistory: provider.trackerWatchHistory?.enabled != true
        )
        let idleSince = event == .stop && report.permitsSourceHistory && percent < PlaybackProgress.finishedThreshold
            ? lastActivity.flatMap { abs($0.progress.positionSeconds - position) < 5 ? $0.date : nil } : nil
        let checksOtherDevices = idleSince.map {
            now().timeIntervalSince($0) >= type(of: provider).playedElsewhereAllowance
        } ?? false
        if event != .stop { lastActivity = (now(), progress) }
        if let finalSample, !checksOtherDevices, !wasPlayedElsewhere { onTrackerPlayback(finalSample) }
        if event == .progress, let pendingProgress {
            pendingProgress.entry.report = report
            return pendingProgress.task
        }
        if event != .progress { discardPendingProgress() }
        let progressEntry = event == .progress ? PendingProgress(report) : nil
        let previous = reportTail
        let provider = provider
        let scrobbler = scrobbler
        let onTrackerPlayback = onTrackerPlayback
        // Capture everything before waiting: an engine swap can change the request.
        let task = Task { [weak self] in
            await previous?.value
            let delivery: Report
            if let progressEntry {
                guard let latest = progressEntry.report else { return }
                delivery = latest
                progressEntry.report = nil
                if self?.pendingProgress?.entry === progressEntry {
                    self?.pendingProgress = nil
                }
            } else {
                delivery = report
            }
            let progress = delivery.progress
            let event = delivery.event
            if checksOtherDevices, let idleSince, self?.wasPlayedElsewhere == false {
                let playedElsewhere = await provider.wasPlayedElsewhere(itemID: progress.itemID, since: idleSince)
                self?.wasPlayedElsewhere = playedElsewhere
                if let finalSample, !playedElsewhere { onTrackerPlayback(finalSample) }
            }
            let playedElsewhere = event == .stop && self?.wasPlayedElsewhere == true
            if playedElsewhere { HandoffDiagnostics.emit("session STOP_SKIPPED reason=played-elsewhere") }
            HandoffDiagnostics.emit(
                "session REPORT_INTENT origin=watch-progress provider=\(provider.kind.rawValue)"
                    + " item=\(HandoffDiagnostics.correlationID(progress.itemID))"
                    + " session=\(HandoffDiagnostics.correlationID(progress.playSessionID)) event=\(event)"
            )
            do {
                try await provider.reportVideoPlayback(
                    progress, event: event,
                    permitsSourceHistory: delivery.permitsSourceHistory && !playedElsewhere
                )
            } catch {
                if event == .stop {
                    PlozzLog.playback.error("Final playback report failed.")
                } else {
                    PlozzLog.playback.debug("Progress report failed (non-fatal)")
                }
            }
            if delivery.scrobble, !playedElsewhere {
                await scrobbler.scrobble(item: delivery.item, progress: delivery.percent, event: event)
                if event == .stop { provider.trackerWatchHistory?.requestRefresh() }
            }
        }
        if let progressEntry { pendingProgress = (progressEntry, task) }
        reportTail = task
        if event == .stop { terminalReport = task }
        return task
    }

    private func discardPendingProgress() {
        pendingProgress?.entry.report = nil
        pendingProgress = nil
    }

    func reportStart(isPaused: Bool, positionOverride: TimeInterval?) async {
        if wasPlayedElsewhere {
            guard !isPaused else { return }
            wasPlayedElsewhere = false
        }
        guard let start = enqueueReport(
            event: .start, isPaused: isPaused, positionOverride: positionOverride
        ) else { return }
        hasEnqueuedPlaybackStart = true
        var completion = start
        if let pendingPaused = pendingPlaybackStateReport {
            pendingPlaybackStateReport = nil
            if pendingPaused != isPaused, let deferred = enqueueReport(
                event: pendingPaused ? .pause : .unpause, isPaused: pendingPaused
            ) {
                completion = deferred
            }
        }
        await completion.value
    }

    func reportStateChange(paused: Bool) {
        guard !isEndingSession else { return }
        if wasPlayedElsewhere {
            guard !paused else { return }
            wasPlayedElsewhere = false
            hasEnqueuedPlaybackStart = true
            enqueueReport(event: .start, isPaused: false)
        } else if hasEnqueuedPlaybackStart {
            enqueueReport(event: paused ? .pause : .unpause, isPaused: paused)
        } else {
            pendingPlaybackStateReport = paused
        }
    }

    func reportProgress() {
        guard hasEnqueuedPlaybackStart, host?.reporterEngineIsPaused == false else { return }
        enqueueReport(event: .progress, isPaused: false)
    }

    // MARK: - Duration / percent

    func knownPlaybackDuration() -> TimeInterval? {
        guard let host else { return nil }
        return WatchProgressMath.knownDuration(
            engineDuration: host.reporterEngineDuration,
            controlsDuration: host.reporterControlsDuration,
            itemRuntime: host.reporterRequest?.item.runtime
        )
    }

    func watchedPercent(at position: TimeInterval) -> Double {
        WatchProgressMath.watchedPercent(
            position: position,
            engineDuration: knownPlaybackDuration() ?? 0,
            itemRuntime: nil
        )
    }

    // MARK: - Convergence checkpoints

    func startCheckpointLoop(seedPosition: TimeInterval) {
        guard !isEndingSession else { return }
        lastCheckpointPosition = max(0, seedPosition)
        checkpointTask?.cancel()
        guard checkpointInterval > 0 else { return }
        let interval = checkpointInterval
        checkpointTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                if Task.isCancelled { return }
                self?.emitCheckpoint()
                self?.checkInWhilePaused()
            }
        }
    }

    @discardableResult
    func checkInWhilePaused() -> Task<Void, Never>? {
        guard let host, host.reporterEngineIsPaused, !isEndingSession, !wasPlayedElsewhere,
              hasEnqueuedPlaybackStart, let lastActivity else { return nil }
        var progress = lastActivity.progress
        progress.positionSeconds = host.reporterResumePosition
        progress.isPaused = true
        let previous = reportTail
        let provider = provider
        let checkIn = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled, self?.host?.reporterEngineIsPaused == true else { return }
            do {
                let outcome = try await provider.checkInWhilePaused(
                    progress, lastReported: lastActivity.progress.positionSeconds)
                guard let self else { return }
                switch outcome {
                case .delivered: self.lastActivity = (now(), progress)
                case .playedElsewhere: wasPlayedElsewhere = self.host?.reporterEngineIsPaused == true
                case .skipped: break
                }
            } catch {
                PlozzLog.playback.debug("Paused check-in failed.")
            }
        }
        pausedCheckIn = checkIn
        reportTail = checkIn
        return checkIn
    }

    func emitCheckpoint(includingPaused: Bool = false) {
        guard let host, let request = host.reporterRequest,
              !isEndingSession, !wasPlayedElsewhere,
              !request.suppressOrdinaryWatchReporting,
              includingPaused || !host.reporterEngineIsPaused else { return }
        let position = host.reporterResumePosition
        guard position > 1, abs(position - lastCheckpointPosition) >= 1 else { return }
        lastCheckpointPosition = position
        onCheckpoint(position, watchedPercent(at: position))
        if let sample = trackerSample(item: request.item, position: position, isFinal: false) {
            onTrackerPlayback(sample)
        }
    }

    private func captureTrackerDuration() {
        duration.capture(engineDuration: host?.reporterEngineDuration, request: host?.reporterRequest)
    }

    private func trackerSample(item: MediaItem, position: TimeInterval, isFinal: Bool) -> TrackerPlaybackSample? {
        captureTrackerDuration()
        guard scrobblesLibraryItem, !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer,
              item.kind == .movie || item.kind == .episode,
              let trackerStartedAt, let trackerDuration = duration.measured, position > 1 else { return nil }
        do {
            return try TrackerPlaybackSample(
                sessionID: trackerSessionID, startedAt: trackerStartedAt, item: item,
                position: position, duration: trackerDuration, isFinal: isFinal
            )
        } catch {
            PlozzLog.playback.error("Invalid player-clock evidence could not be queued for tracker reporting")
            return nil
        }
    }

    /// TV Home and sleep can suspend the app without calling onDisappear or stop, so checkpoint
    /// before suspension.
    func checkpointNow() {
        emitCheckpoint(includingPaused: true)
    }

    func cancel() {
        isEndingSession = true
        pendingPlaybackStateReport = nil
        discardPendingProgress()
        pausedCheckIn?.cancel()
        checkpointTask?.cancel()
        checkpointTask = nil
    }
}
