import CoreModels
import Foundation

struct LiveChannelTimelineLayout: Equatable {
    let start: Date
    let end: Date
    let boundaries: [Double]
    let seekableStart: Double?
    let showsOldestPoint: Bool
    let aired: Double
    let playing: Double

    struct Viewport: Equatable {
        let duration: TimeInterval
        let initialEnd: Date
        fileprivate var scrolledBack: TimeInterval = 0

        fileprivate mutating func visibleRange(now: Date, onScreen: Date) -> DateInterval {
            let liveEnd = max(initialEnd, now)
            let distance = liveEnd.timeIntervalSince(onScreen)
            scrolledBack = min(max(scrolledBack, distance - duration), distance)
            let end = liveEnd.addingTimeInterval(-scrolledBack)
            return DateInterval(start: end.addingTimeInterval(-duration), end: end)
        }
    }
    let viewport: Viewport?

    static let maximumLookback: TimeInterval = 4 * 3_600

    init(
        now: Date,
        program: LiveChannelProgramInfo?,
        earlierPrograms: [LiveChannelProgramInfo] = [],
        seekWindowSeconds: TimeInterval?,
        behindLiveSeconds: TimeInterval,
        preserving viewport: Viewport? = nil, minimumViewportDuration: TimeInterval = 0
    ) {
        let behind = behindLiveSeconds.isFinite ? max(0, behindLiveSeconds) : 0
        let window = seekWindowSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let onScreen = now.addingTimeInterval(-behind)
        let windowStart = window.map {
            now.addingTimeInterval(-min($0, Self.maximumLookback))
        }

        var start = program?.start ?? windowStart ?? now
        var end = program.map { max($0.end, now) } ?? now
        var boundaries: [Date] = []
        if window != nil, var viewport {
            let range = viewport.visibleRange(now: now, onScreen: onScreen)
            start = range.start
            end = range.end
            boundaries = earlierPrograms.compactMap { $0.duration > 0 ? $0.start : nil }
            if let program { boundaries.append(program.start) }
            self.viewport = viewport
        } else {
            if let windowStart, windowStart < start {
                let earlier = earlierPrograms
                    .filter { $0.end <= start && $0.end > windowStart && $0.duration > 0 }
                    .sorted { $0.start > $1.start }
                var cursor = start
                for previous in earlier where previous.end >= cursor.addingTimeInterval(-1) {
                    boundaries.append(cursor)
                    cursor = previous.start
                    if cursor <= windowStart { break }
                }
                if cursor > windowStart {
                    boundaries.append(cursor)
                    cursor = windowStart
                }
                start = max(cursor, now.addingTimeInterval(-Self.maximumLookback))
            }
            if window != nil { start = min(start, end.addingTimeInterval(-minimumViewportDuration)) }
            self.viewport = window != nil && end > start
                ? Viewport(duration: end.timeIntervalSince(start), initialEnd: end) : nil
        }

        let span = end.timeIntervalSince(start)
        func fraction(_ date: Date) -> Double {
            guard span > 0 else { return date < start ? 0 : 1 }
            return min(max(date.timeIntervalSince(start) / span, 0), 1)
        }
        self.start = start
        self.end = end
        self.boundaries = boundaries.map(fraction).filter { $0 > 0 && $0 < 1 }.sorted()
        let oldest = window.map { now.addingTimeInterval(-$0) }
        self.seekableStart = oldest.map(fraction)
        self.showsOldestPoint = oldest.map { $0 >= start && $0 <= end } ?? false
        self.aired = fraction(now)
        self.playing = fraction(onScreen)
    }

    var maskRanges: [Range<Double>] {
        stride(from: 0, to: boundaries.count, by: 2).map { index in
            boundaries[index]..<(index + 1 < boundaries.count ? boundaries[index + 1] : 1)
        }
    }
}
