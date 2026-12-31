import Foundation
import FeaturePlayback
import os

/// Producer callbacks can arrive in decode order, long before the picture is displayed.
final class SubtitlePictureClock: Sendable {
    typealias Frame = SubtitlePicture

    private struct Window {
        var generation: UInt64 = 0
        var frames: [Frame] = []

        func upperBound(_ time: Double) -> Int {
            var lo = 0, hi = frames.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if frames[mid].presentation <= time { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
    }

    private let window = OSAllocatedUnfairLock(initialState: Window())

    func record(source: Double, presentation: Double, generation: UInt64) {
        guard source.isFinite, presentation.isFinite else { return }
        let frame = Frame(source: source, presentation: presentation)
        window.withLock { state in
            guard generation >= state.generation else { return }
            if generation > state.generation {
                state.frames.removeAll(keepingCapacity: true)
                state.generation = generation
            }
            let i = state.upperBound(presentation)
            if i > 0, state.frames[i - 1].presentation == presentation {
                state.frames[i - 1] = frame
            } else {
                state.frames.insert(frame, at: i)
            }
            if state.frames.count > 65_536 { state.frames.removeFirst(8_192) }
        }
    }

    func frame(at time: Double, after previous: Double? = nil) -> Frame? {
        guard time.isFinite else { return nil }
        return window.withLock { state in
            let end = state.upperBound(time)
            guard end > 0, time - state.frames[end - 1].presentation < 0.25 else { return nil }
            if let previous, previous < time, time - previous <= 0.35 {
                return state.frames[min(end - 1, state.upperBound(previous))]
            }
            return state.frames[end - 1]
        }
    }

    func pictures(from start: Double, through end: Double) -> [Frame] {
        guard start.isFinite, end.isFinite, start <= end else { return [] }
        return window.withLock { state in
            let first = state.upperBound(start) - 1
            guard first >= 0, start - state.frames[first].presentation < 0.25 else { return [] }
            return Array(state.frames[first..<state.upperBound(end)])
        }
    }
}
