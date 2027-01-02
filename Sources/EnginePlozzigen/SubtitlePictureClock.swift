import CoreMedia
import Foundation
import FeaturePlayback
import os

/// Producer callbacks can arrive in decode order, long before the picture is displayed.
final class SubtitlePictureClock: Sendable {
    typealias Frame = SubtitlePicture

    private struct Window {
        var generation: UInt64 = 0
        var frames: [Frame] = []
        var anchor: CMTime?
        var halfFrame: CMTime?

        // Aether's SoftwareFrameCadence retimes millisecond PTS before enqueue but reports the source PTS.
        mutating func deadline(_ pts: CMTime) -> Double {
            guard let halfFrame, pts.timescale == 1_000 else { return pts.seconds }
            if let anchor, let slot = Int32(exactly: ((pts - anchor).seconds / halfFrame.seconds).rounded()) {
                let target = anchor + CMTimeMultiply(halfFrame, multiplier: slot)
                let late = pts - target
                if late >= .zero, late <= CMTime(value: 1, timescale: 1_000) {
                    if let last = frames.last, last.presentation == target.seconds, last.source != pts.seconds {
                        return pts.seconds
                    }
                    return target.seconds
                }
            }
            anchor = pts
            return pts.seconds
        }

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

    func setSoftwareRate(_ rate: Double?) {
        let halfFrame = Self.halfFrames.first { step in
            guard let rate else { return false }
            return abs(rate * step.seconds * 2 - 1) <= 0.0001
        }
        window.withLock { state in
            if state.halfFrame != halfFrame { state.anchor = nil }
            state.halfFrame = halfFrame
        }
    }

    private static let halfFrames = [Int32(24), 30, 48, 60].flatMap { fps in
        [CMTime(value: 1, timescale: fps * 2), CMTime(value: 1001, timescale: fps * 2000)]
    }

    func record(source: Double, presentation: Double, generation: UInt64) {
        guard source.isFinite, presentation.isFinite else { return }
        _ = insert(generation: generation) { _ in Frame(source: source, presentation: presentation) }
    }

    @discardableResult
    func recordSoftware(_ pts: CMTime, generation: UInt64) -> Bool {
        guard pts.isNumeric else { return false }
        return insert(generation: generation) { state in
            Frame(source: pts.seconds, presentation: state.deadline(pts))
        }
    }

    private func insert(generation: UInt64, makeFrame: (inout Window) -> Frame) -> Bool {
        window.withLock { state in
            guard generation >= state.generation else { return false }
            let firstInLoad = state.frames.isEmpty
            if generation > state.generation {
                state.frames.removeAll(keepingCapacity: true)
                state.anchor = nil
                state.generation = generation
            }
            let frame = makeFrame(&state)
            let i = state.upperBound(frame.presentation)
            if i > 0, state.frames[i - 1].presentation == frame.presentation {
                state.frames[i - 1] = frame
            } else {
                state.frames.insert(frame, at: i)
            }
            if state.frames.count > 65_536 { state.frames.removeFirst(8_192) }
            return firstInLoad
        }
    }

    func frame(at time: Double, lookahead: Double = 0) -> Frame? {
        guard time.isFinite, lookahead.isFinite, lookahead >= 0 else { return nil }
        return window.withLock { state in
            let end = state.upperBound(time + lookahead)
            guard end > 0, time - state.frames[end - 1].presentation < 0.25 else { return nil }
            return state.frames[end - 1]
        }
    }

    func nextPicture(after previous: Double?, playingAt now: Double, through target: Frame) -> Frame? {
        window.withLock { state in
            let end = state.upperBound(target.presentation)
            guard end > 0, state.frames[end - 1] == target else { return nil }
            let current = max(0, state.upperBound(now) - 1)
            let next = previous.map(state.upperBound) ?? current
            return state.frames[min(end - 1, max(current, next))]
        }
    }

    func pictures(from start: Double, through end: Double) -> [Frame] {
        guard start.isFinite, end.isFinite, start <= end else { return [] }
        return window.withLock { state in
            let first = state.upperBound(min(end, max(0, start))) - 1
            guard first >= 0, start - state.frames[first].presentation < 0.25 else { return [] }
            return Array(state.frames[first..<state.upperBound(end)])
        }
    }
}
