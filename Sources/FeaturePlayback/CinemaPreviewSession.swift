#if canImport(SwiftUI) && canImport(AVFoundation)
import CoreModels
import CoreNetworking
import SwiftUI

/// The visible controls and the compact player menu share one clip's authorization and request state.
@MainActor
public protocol CinemaPreviewActions: AnyObject {
    func controls(showButtons: Bool) -> AnyView
    var watchlistAction: MediaItemAction? { get }
    func performWatchlist(_ action: MediaItemAction)
    var canRequest: Bool { get }
    var requestTitle: LocalizedStringResource { get }
    func beginRequest()
}

/// Owns just the pre-show. The feature's player, watch session and episode queue
/// don't exist until `run` returns successfully.
@MainActor @Observable
public final class CinemaPreviewSession {
    public typealias Actions = @MainActor (MediaItem, @escaping @MainActor (Bool) -> Void) -> (any CinemaPreviewActions)?
    public private(set) var player: PlayerViewModel?
    public private(set) var actions: (any CinemaPreviewActions)?
    public private(set) var index = 0
    public private(set) var durations: [TimeInterval] = []
    public private(set) var isEpisode = false
    public var count: Int { clips.count }
    public var current: CinemaPreview? { clips.indices.contains(index) ? clips[index] : nil }
    var next: CinemaPreview? { clips.indices.contains(index + 1) ? clips[index + 1] : nil }
    public var duration: TimeInterval { durations.reduce(0, +) }
    public var offset: TimeInterval { durations.prefix(index).reduce(0, +) }
    public var isInteracting: Bool { restorePlayback != nil }

    private var clips: [CinemaPreview] = []
    private var cancelled = false
    private var started = false
    @ObservationIgnored private var cancelDiscovery: (() -> Void)?
    private var restorePlayback: Bool?
    private enum Command {
        case finished, skip, feature, failed
        case jump(Int, TimeInterval, paused: Bool)
    }
    @ObservationIgnored private var pending: AsyncStream<Command>.Continuation?

    public init() {}

    private func setInteracting(_ presented: Bool, with player: PlayerViewModel) {
        guard self.player === player, pending != nil else { return }
        if presented, restorePlayback == nil {
            restorePlayback = !player.controls.intendsPause
            player.setPaused(true)
        } else if !presented, let resume = restorePlayback {
            restorePlayback = nil
            if resume { player.setPaused(false) }
        }
    }

    public func skip() { send(.skip) }
    public func playFeature() { send(.feature) }

    public func seek(to seconds: TimeInterval) {
        guard let player, pending != nil, seconds.isFinite else { return }
        var local = max(0, seconds)
        for (target, length) in durations.enumerated() {
            if local < length {
                if target == index {
                    player.requestSeek(to: local)
                } else {
                    send(.jump(target, local, paused: player.controls.intendsPause))
                }
                return
            }
            local -= length
        }
        playFeature()
    }

    public func cancel() {
        cancelled = true
        cancelDiscovery?()
        pending?.finish()
        pending = nil
    }

    func ended(_ source: PlayerViewModel) {
        guard source === player else { return }
        send(.finished)
    }

    func failed(_ source: PlayerViewModel) {
        guard source === player else { return }
        send(.failed)
    }

    func updateDuration(_ seconds: TimeInterval, from source: PlayerViewModel) {
        guard source === player, seconds.isFinite, seconds > 0,
              durations.indices.contains(index), durations[index] != seconds else { return }
        durations[index] = seconds
    }

    private func send(_ command: Command) {
        pending?.yield(command)
        pending?.finish()
        pending = nil
    }

    public func run(
        feature: MediaItem,
        discover: @escaping @MainActor () async throws -> [CinemaPreview],
        isCurrent: @escaping @MainActor () -> Bool,
        makePlayer: @MainActor (MediaItem, TimeInterval) throws -> PlayerViewModel,
        markWatched: @MainActor (CinemaPreview) -> Void,
        actions: Actions = { _, _ in nil }
    ) async throws {
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard !cancelled, isCurrent() else { throw CancellationError() }
        }
        try checkCurrent()
        guard !started else { throw CancellationError() }
        started = true
        let previews = try await discoverBeforeDeadline(discover)
        try checkCurrent()
        guard !previews.isEmpty else { return }
        HandoffDiagnostics.emit("cinema queued count=\(previews.count)")
        isEpisode = feature.kind == .episode
        clips = previews
        // Unknown lengths get an equal share of the known clips' average
        // until the decoder reports the actual duration.
        let lengths = previews.compactMap(\.clip.runtime).filter { $0.isFinite && $0 > 0 }
        let estimate = lengths.isEmpty ? 1 : lengths.reduce(0, +) / Double(lengths.count)
        durations = previews.map {
            guard let seconds = $0.clip.runtime, seconds.isFinite, seconds > 0 else { return estimate }
            return seconds
        }
        defer {
            self.actions = nil
            player = nil
            clips = []
            durations = []
        }
        var position: TimeInterval = 0
        var paused = false
        #if os(tvOS)
        var cinemaFocus: ControlBarEntryModel.CinemaFocus?
        #endif
        while let preview = current {
            try checkCurrent()
            let model: PlayerViewModel
            do {
                model = try makePlayer(preview.clip, position)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                PlozzLog.playback.error("Cinema preview source unavailable; skipping clip.")
                index += 1
                position = 0
                continue
            }
            let (commands, continuation) = AsyncStream<Command>.makeStream()
            pending = continuation
            #if os(tvOS)
            model.controls.controlBar.cinemaFocus = next == nil && cinemaFocus == .skipAll ? .primary : cinemaFocus
            #endif
            player = model
            if preview.isTrailer, let advertised = preview.advertised {
                self.actions = actions(advertised) { [weak self, weak model] presented in
                    guard let model else { return }
                    self?.setInteracting(presented, with: model)
                }
            }
            if paused { model.setPaused(true) }
            let watchdog = Task { await self.monitor(model, isCurrent: isCurrent) }
            var iterator = commands.makeAsyncIterator()
            let command = await iterator.next()
            watchdog.cancel()
            pending = nil
            #if os(tvOS)
            // Each clip replaces the entire player. Capture intent before the outgoing controls lose focus.
            cinemaFocus = model.controls.controlBarVisible && model.controls.controlsVisible
                ? model.controls.controlBar.cinemaFocus : nil
            #endif
            self.actions = nil
            restorePlayback = nil
            if command != nil, !Task.isCancelled, !cancelled, isCurrent() {
                await model.fadeBeforeEpisodeHandoff(keepingRange: false)
            }
            let drained = await stopPreview(model)
            player = nil
            try checkCurrent()
            guard let command, !model.isDismissingForDisplayTransition else { throw CancellationError() }
            if case .finished = command, preview.isTrailer { markWatched(preview) }
            guard drained else { return }
            position = 0
            paused = false
            switch command {
            case .finished, .skip:
                index += 1
            case .feature:
                return
            case .failed:
                PlozzLog.playback.error("Cinema preview failed; skipping clip.")
                index += 1
            case let .jump(target, local, preservePause):
                index = target
                position = local
                paused = preservePause
            }
        }
    }

    /// Bound unresponsive hosts even if an underlying provider ignores cancellation.
    private func discoverBeforeDeadline(
        _ discover: @escaping @MainActor () async throws -> [CinemaPreview]
    ) async throws -> [CinemaPreview] {
        let (results, output) = AsyncThrowingStream<[CinemaPreview], Error>.makeStream()
        cancelDiscovery = { output.finish(throwing: CancellationError()) }
        let work = Task {
            do {
                output.yield(try await discover())
            } catch {
                // A provider can cancel its own lookup without the viewer
                // leaving playback. The parent checks authorization separately.
                guard !Task.isCancelled else { return }
                PlozzLog.playback.error("Cinema preview lookup failed; playing the feature.")
                output.yield([])
            }
            output.finish()
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(4))
            PlozzLog.playback.error("Cinema preview lookup timed out; playing the feature.")
            output.yield([])
            output.finish()
        }
        defer { cancelDiscovery = nil; work.cancel(); deadline.cancel(); output.finish() }
        var iterator = results.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        return result
    }

    /// Stop silences the engine before draining transport. Keep its idempotent
    /// teardown alive, but abandon the rest of the queue if a server hangs.
    private func stopPreview(_ model: PlayerViewModel) async -> Bool {
        let (results, output) = AsyncStream<Bool>.makeStream()
        Task {
            await model.stop()
            output.yield(true)
            output.finish()
        }
        let deadline = Task {
            try await Task.sleep(for: .seconds(3))
            output.yield(false)
            output.finish()
        }
        defer { deadline.cancel(); output.finish() }
        var iterator = results.makeAsyncIterator()
        let drained = await iterator.next() == true
        if !drained, !Task.isCancelled {
            PlozzLog.playback.error("Cinema preview cleanup timed out; skipping remaining previews.")
        }
        return drained
    }

    private func monitor(_ model: PlayerViewModel, isCurrent: @MainActor () -> Bool) async {
        var lastProgress = ContinuousClock.now
        var previous: TimeInterval = 0
        while !Task.isCancelled, pending != nil, player === model {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard player === model, pending != nil else { return }
            guard isCurrent() else { cancel(); return }
            let time = model.videoEngine.currentTime
            if model.phase == .ready && (model.controls.intendsPause || model.controls.isScrubbing || time > previous) {
                lastProgress = .now
            } else if lastProgress.duration(to: .now) >= .seconds(12) {
                failed(model)
                return
            }
            previous = time
        }
    }
}
#endif
