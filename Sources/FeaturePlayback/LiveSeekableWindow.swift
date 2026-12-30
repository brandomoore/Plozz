import Foundation

public struct LiveSeekableWindow: Equatable {
    public let lowerBound: TimeInterval
    public let upperBound: TimeInterval

    public init?(ranges: [(start: TimeInterval, duration: TimeInterval)]) {
        let validRanges = ranges.compactMap { range -> (TimeInterval, TimeInterval)? in
            guard range.start.isFinite,
                  range.duration.isFinite,
                  range.duration > 0 else {
                return nil
            }
            let end = range.start + range.duration
            guard end.isFinite, end > range.start else { return nil }
            return (range.start, end)
        }

        guard let liveRange = validRanges.max(by: { $0.1 < $1.1 }) else {
            return nil
        }

        self.lowerBound = liveRange.0
        self.upperBound = liveRange.1
    }

    var duration: TimeInterval {
        upperBound - lowerBound
    }

    var supportsTimeShift: Bool {
        duration >= 3
    }

    func isAtLiveEdge(
        currentTime: TimeInterval,
        tolerance: TimeInterval = 3
    ) -> Bool {
        guard currentTime.isFinite else { return false }
        return upperBound - currentTime <= tolerance
    }
}
