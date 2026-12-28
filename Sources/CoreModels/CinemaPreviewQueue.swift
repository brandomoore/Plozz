import Foundation

/// One play intent. The shell owns its player; only a successful return from
/// discovery or a clip transition may advance toward the feature.
@MainActor
package final class CinemaPreviewQueue {
    package enum Command: Sendable {
        case finished, skip, feature, failed
        case jump(Int, TimeInterval, paused: Bool)
    }

    package struct Position {
        package let index: Int
        package let offset: TimeInterval
        package let paused: Bool

        package init(index: Int = 0, offset: TimeInterval = 0, paused: Bool = false) {
            self.index = index
            self.offset = offset
            self.paused = paused
        }
    }

    package static func durations(for previews: [CinemaPreview]) -> [TimeInterval] {
        let known = previews.compactMap(\.clip.runtime).filter { $0.isFinite && $0 > 0 }
        let estimate = known.isEmpty ? 1 : known.reduce(0, +) / Double(known.count)
        return previews.map {
            guard let seconds = $0.clip.runtime, seconds.isFinite, seconds > 0 else { return estimate }
            return seconds
        }
    }

    /// A nil destination is the feature boundary, not the end of the current clip.
    package static func destination(for seconds: TimeInterval, durations: [TimeInterval], paused: Bool) -> Position? {
        var local = max(0, seconds)
        for (index, length) in durations.enumerated() {
            if local < length { return Position(index: index, offset: local, paused: paused) }
            local -= length
        }
        return nil
    }

    package static func feature(before item: MediaItem, startPosition: TimeInterval, settings: PlaybackSettings,
                                primaryAccountID: String?) -> MediaItem? {
        guard settings.cinemaPreviews.isEnabled, startPosition == 0, item.kind == .movie || item.kind == .episode,
              !item.isExtra, !item.isTrailer, item.effectiveDiscPlayback(default: settings.discPlayback) != .openMenu
        else { return nil }
        // Never retarget an explicit account that is no longer available.
        if item.sourceAccountID == nil, item.selectedSourceAccountID == nil, let primaryAccountID {
            return item.taggingSource(primaryAccountID)
        }
        return item
    }

    private let log: (String) -> Void
    private let sleep: @MainActor (Duration) async throws -> Void
    private let now: @MainActor () -> ContinuousClock.Instant
    private var cancelled = false
    private var cancelWait: (() -> Void)?
    private var pending: AsyncStream<Command>.Continuation?
    package var awaitingCommand: Bool { pending != nil }

    package init(log: @escaping (String) -> Void,
                 sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                 now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }) {
        self.log = log
        self.sleep = sleep
        self.now = now
    }

    package func canContinue(_ isCurrent: @MainActor () -> Bool) -> Bool {
        !Task.isCancelled && !cancelled && isCurrent()
    }

    package func checkCurrent(_ isCurrent: @MainActor () -> Bool) throws {
        guard canContinue(isCurrent) else { throw CancellationError() }
    }

    package func cancel() {
        cancelled = true
        cancelWait?()
        pending?.finish()
        pending = nil
    }

    package func send(_ command: Command) {
        pending?.yield(command)
        pending?.finish()
        pending = nil
    }

    package func discover(isCurrent: @escaping @MainActor () -> Bool,
                          _ lookup: @escaping @MainActor () async throws -> [CinemaPreview]) async throws -> [CinemaPreview] {
        try checkCurrent(isCurrent)
        let result: [CinemaPreview]? = await race(timeout: .seconds(4), cancelWork: true) { [self] in
            do {
                try checkCurrent(isCurrent)
                return try await lookup()
            } catch {
                // A provider cancelling its own lookup is not a viewer cancellation.
                if canContinue(isCurrent) {
                    log("Cinema preview lookup failed; playing the feature.")
                }
                return []
            }
        }
        try checkCurrent(isCurrent)
        guard let result else {
            log("Cinema preview lookup timed out; playing the feature.")
            return []
        }
        return result
    }

    /// The startup budget includes negotiation, whether the adapter does it
    /// before publishing a player (Mac) or inside the mounted player.
    package func waitForCommand(
        isCurrent: @escaping @MainActor () -> Bool,
        prepare: (@MainActor () async throws -> Void)? = nil,
        progress: @escaping @MainActor () -> (time: TimeInterval, ready: Bool, paused: Bool)
    ) async -> Command? {
        guard canContinue(isCurrent) else { return nil }
        let (commands, output) = AsyncStream<Command>.makeStream()
        pending = output
        let startup = prepare.map { prepare in
            Task {
                guard !Task.isCancelled, awaitingCommand else { return }
                do {
                    try checkCurrent(isCurrent)
                    try await prepare()
                } catch {
                    guard !Task.isCancelled, awaitingCommand else { return }
                    if isCurrent() { send(.failed) } else { cancel() }
                }
            }
        }
        let watchdog = Task {
            var lastProgress = now()
            var previous: TimeInterval = 0
            while awaitingCommand {
                try await sleep(.seconds(1))
                guard !Task.isCancelled, awaitingCommand else { return }
                guard isCurrent() else { cancel(); return }
                let sample = progress()
                if sample.ready && (sample.paused || sample.time > previous) {
                    lastProgress = now()
                } else if lastProgress.duration(to: now()) >= .seconds(12) {
                    send(.failed)
                    return
                }
                previous = sample.time
            }
        }
        defer {
            startup?.cancel()
            watchdog.cancel()
            pending = nil
            output.finish()
        }
        var iterator = commands.makeAsyncIterator()
        return await iterator.next()
    }

    /// Cleanup can outlive the wait. Never cancel a transport release or start
    /// another preview on a transport that hasn't drained.
    package func drain(_ stop: @escaping @MainActor () async -> Void) async -> Bool {
        await race(timeout: .seconds(3), cancelWork: false) {
            await stop()
            return true
        } == true
    }

    package func next(after index: Int, preview: CinemaPreview, command: Command?, drained: Bool,
                      isCurrent: @MainActor () -> Bool, markWatched: @MainActor (CinemaPreview) -> Void) throws -> Position? {
        try checkCurrent(isCurrent)
        guard let command else { throw CancellationError() }
        if case .finished = command, preview.isTrailer { markWatched(preview) }
        guard drained else {
            log("Cinema preview cleanup timed out; skipping remaining previews.")
            return nil
        }
        switch command {
        case .feature: return nil
        case let .jump(target, offset, paused): return Position(index: target, offset: offset, paused: paused)
        case .failed: log("Cinema preview failed; skipping clip.")
        case .finished, .skip: break
        }
        return Position(index: index + 1)
    }

    // A task group would still wait for an uncooperative server on scope exit.
    private func race<Value: Sendable>(timeout: Duration, cancelWork: Bool,
                                       work: @escaping @MainActor () async -> Value) async -> Value? {
        let (results, output) = AsyncStream<Value>.makeStream()
        cancelWait = { output.finish() }
        let worker = Task {
            output.yield(await work())
            output.finish()
        }
        let deadline = Task {
            try await sleep(timeout)
            output.finish()
        }
        defer {
            cancelWait = nil
            if cancelWork { worker.cancel() }
            deadline.cancel()
            output.finish()
        }
        var iterator = results.makeAsyncIterator()
        return await iterator.next()
    }
}
