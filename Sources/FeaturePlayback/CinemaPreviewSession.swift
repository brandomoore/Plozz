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
    public var index: Int { position.index }
    public private(set) var durations: [TimeInterval] = []
    public private(set) var isEpisode = false
    public var count: Int { clips.count }
    public var current: CinemaPreview? { clips.indices.contains(index) ? clips[index] : nil }
    var next: CinemaPreview? { clips.indices.contains(index + 1) ? clips[index + 1] : nil }
    public var duration: TimeInterval { durations.reduce(0, +) }
    public var offset: TimeInterval { durations.prefix(index).reduce(0, +) }
    public var isInteracting: Bool { restorePlayback != nil }

    private var clips: [CinemaPreview] = []
    private let queue = CinemaPreviewQueue(log: PlozzLog.playback.error)
    private var position = CinemaPreviewQueue.Position()
    private var started = false
    private var restorePlayback: Bool?

    public init() {}

    private func setInteracting(_ presented: Bool, with player: PlayerViewModel) {
        guard self.player === player, queue.awaitingCommand else { return }
        if presented, restorePlayback == nil {
            restorePlayback = !player.controls.intendsPause
            player.setPaused(true)
        } else if !presented, let resume = restorePlayback {
            restorePlayback = nil
            if resume { player.setPaused(false) }
        }
    }

    public func skip() { queue.send(.skip) }
    public func playFeature() { queue.send(.feature) }

    public func seek(to seconds: TimeInterval) {
        guard let player, queue.awaitingCommand, seconds.isFinite else { return }
        var local = max(0, seconds)
        for (target, length) in durations.enumerated() {
            if local < length {
                if target == index {
                    player.requestSeek(to: local)
                } else {
                    queue.send(.jump(target, local, paused: player.controls.intendsPause))
                }
                return
            }
            local -= length
        }
        playFeature()
    }

    public func cancel() { queue.cancel() }

    func ended(_ source: PlayerViewModel) {
        guard source === player else { return }
        queue.send(.finished)
    }

    func failed(_ source: PlayerViewModel) {
        guard source === player else { return }
        queue.send(.failed)
    }

    func updateDuration(_ seconds: TimeInterval, from source: PlayerViewModel) {
        guard source === player, seconds.isFinite, seconds > 0,
              durations.indices.contains(index), durations[index] != seconds else { return }
        durations[index] = seconds
    }

    public func run(
        feature: MediaItem,
        discover: @escaping @MainActor () async throws -> [CinemaPreview],
        isCurrent: @escaping @MainActor () -> Bool,
        makePlayer: @MainActor (MediaItem, TimeInterval) throws -> PlayerViewModel,
        markWatched: @MainActor (CinemaPreview) -> Void,
        actions: Actions = { _, _ in nil }
    ) async throws {
        guard !started else { throw CancellationError() }
        started = true
        let previews = try await queue.discover(isCurrent: isCurrent, discover)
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
        #if os(tvOS)
        var cinemaFocus: ControlBarEntryModel.CinemaFocus?
        #endif
        while let preview = current {
            try queue.checkCurrent(isCurrent)
            let model: PlayerViewModel
            do {
                model = try makePlayer(preview.clip, position.offset)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard let landing = try queue.next(after: index, preview: preview, command: .failed, drained: true,
                                                   isCurrent: isCurrent, markWatched: markWatched) else { return }
                position = landing
                continue
            }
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
            if position.paused { model.setPaused(true) }
            let command = await queue.waitForCommand(isCurrent: isCurrent) {
                (model.videoEngine.currentTime, model.phase == .ready, model.controls.intendsPause || model.controls.isScrubbing)
            }
            #if os(tvOS)
            // Each clip replaces the entire player. Capture intent before the outgoing controls lose focus.
            cinemaFocus = model.controls.controlBarVisible && model.controls.controlsVisible
                ? model.controls.controlBar.cinemaFocus : nil
            #endif
            self.actions = nil
            restorePlayback = nil
            if command != nil, queue.canContinue(isCurrent) {
                await model.fadeBeforeEpisodeHandoff(keepingRange: false)
            }
            let drained = await queue.drain { await model.stop() }
            player = nil
            guard !model.isDismissingForDisplayTransition else { throw CancellationError() }
            guard let landing = try queue.next(after: index, preview: preview, command: command, drained: drained,
                                               isCurrent: isCurrent, markWatched: markWatched) else { return }
            position = landing
        }
    }
}
#endif
