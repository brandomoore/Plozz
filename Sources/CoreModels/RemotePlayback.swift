import Foundation

public enum RemotePlaybackCommand: Equatable, Sendable {
    case play, pause, togglePlayPause, stop, next, previous
    case seek(TimeInterval)
    case skip(forward: Bool)
}

public struct RemotePlayback: Sendable {
    public let sessionID: String?
    public let perform: @MainActor @Sendable (RemotePlaybackCommand) -> Bool

    public init(sessionID: String?, perform: @escaping @MainActor @Sendable (RemotePlaybackCommand) -> Bool) {
        self.sessionID = sessionID
        self.perform = perform
    }
}

public protocol RemotePlaybackControlling: MediaProvider {
    func receiveRemoteCommands(for playback: RemotePlayback) async throws
}

@MainActor
public final class RemotePlaybackListener {
    private var task: Task<Void, Never>?

    public init() {}

    deinit { task?.cancel() }

    public func start(
        _ playback: RemotePlayback, provider: any MediaProvider,
        retryDelay: @escaping @Sendable (Int) -> Duration = { .seconds(min(60, 2 << min($0, 5))) }
    ) {
        stop()
        guard let source = provider as? any RemotePlaybackControlling,
              source.trackerWatchHistory?.enabled != true else { return }
        task = Task {
            var failures = 0
            while !Task.isCancelled {
                let started = ContinuousClock.now
                do {
                    try await source.receiveRemoteCommands(for: playback)
                } catch AppError.notFound {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                }
                failures = started.duration(to: .now) > .seconds(60) ? 0 : failures + 1
                do { try await Task.sleep(for: retryDelay(failures)) } catch { return }
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }
}

public enum PausedCheckIn: Sendable {
    case delivered, skipped, playedElsewhere
}

public extension MediaProvider {
    func checkInWhilePaused(
        _ progress: PlaybackProgress, lastReported: TimeInterval
    ) async throws -> PausedCheckIn {
        guard self is any RemotePlaybackControlling, trackerWatchHistory?.enabled != true else { return .skipped }
        let saved = try await item(id: progress.itemID).resumePosition ?? 0
        if saved > lastReported + 5 { return .playedElsewhere }
        let tooEarlyToSave = saved == 0 && lastReported < 0.05 * (progress.durationSeconds ?? 0)
        guard tooEarlyToSave || lastReported - saved < 5 else { return .skipped }
        try Task.checkCancellation()
        try await reportVideoPlayback(progress, event: .pause)
        return .delivered
    }
}
