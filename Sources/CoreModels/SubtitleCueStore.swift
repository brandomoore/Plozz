import Foundation

public struct SubtitleCueStore: Sendable {
    public let metadata: SubtitleStreamMetadata

    private let cues: [SubtitleCue]
    private let starts: [Double]
    private let maxDuration: Double

    public init(_ stream: SubtitleCueStream) {
        self.init(cues: stream.cues, metadata: stream.metadata)
    }

    public init(
        cues: [SubtitleCue],
        metadata: SubtitleStreamMetadata = SubtitleStreamMetadata(format: .unknown)
    ) {
        let sorted = cues.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.end < rhs.end : lhs.start < rhs.start
        }
        self.cues = sorted
        self.starts = sorted.map(\.start)
        self.metadata = metadata
        self.maxDuration = sorted.reduce(0) { Swift.max($0, $1.end - $1.start) }
    }

    public var isEmpty: Bool { cues.isEmpty }
    public var count: Int { cues.count }

    public func active(at time: Double, offset: Double = 0) -> [SubtitleCue] {
        guard !cues.isEmpty else { return [] }
        let t = time - offset
        let hi = upperBound(of: t)                       // first cue with start > t
        guard hi > 0 else { return [] }
        let lo = lowerBound(of: t - maxDuration)         // first cue that could still be active
        var result: [SubtitleCue] = []
        result.reserveCapacity(hi - lo)
        var i = lo
        while i < hi {
            let cue = cues[i]
            if cue.start <= t, t < cue.end { result.append(cue) }
            i += 1
        }
        return result
    }

    // MARK: Binary search over `starts`

    private func lowerBound(of value: Double) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] < value { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func upperBound(of value: Double) -> Int {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= value { low = mid + 1 } else { high = mid }
        }
        return low
    }
}

@MainActor
public final class SubtitleCueTimeline {
    public private(set) var store: SubtitleCueStore
    public private(set) var active: [SubtitleCue] = []
    /// A positive offset delays subtitles by that many seconds.
    public var offset: Double {
        didSet { if offset != oldValue { lastActiveIDs = nil } }
    }

    private var lastActiveIDs: [Int]?

    public init(store: SubtitleCueStore, offset: Double = 0) {
        self.store = store
        self.offset = offset
    }

    public convenience init(stream: SubtitleCueStream, offset: Double = 0) {
        self.init(store: SubtitleCueStore(stream), offset: offset)
    }

    public var metadata: SubtitleStreamMetadata { store.metadata }

    public func replace(store newStore: SubtitleCueStore) {
        store = newStore
        lastActiveIDs = nil
    }

    @discardableResult
    public func update(to time: Double) -> Bool {
        let next = store.active(at: time, offset: offset)
        let ids = next.map(\.id)
        if let last = lastActiveIDs, last == ids { return false }
        lastActiveIDs = ids
        active = next
        return true
    }

    public func clear() {
        guard !active.isEmpty || lastActiveIDs != nil else { return }
        active = []
        lastActiveIDs = nil
    }
}
