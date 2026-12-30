import Foundation

public struct ContinueWatchingPolicy: Sendable, Equatable, Codable {
    public var rowLimit: Int

    public var nextUpCutoff: TimeInterval?

    public var refreshAfter: TimeInterval

    public init(
        rowLimit: Int = .max,
        nextUpCutoff: TimeInterval? = nil,
        refreshAfter: TimeInterval = 15
    ) {
        self.rowLimit = max(1, rowLimit)
        self.nextUpCutoff = nextUpCutoff
        self.refreshAfter = max(0, refreshAfter)
    }

    public static let `default` = ContinueWatchingPolicy()

    public static let unbounded = ContinueWatchingPolicy(rowLimit: .max, nextUpCutoff: nil)

    public static let resumeThresholdBounds: ClosedRange<TimeInterval> = 5...60

    public static func minimumResumePosition(duration: TimeInterval?) -> TimeInterval {
        guard let duration, duration.isFinite, duration > 0 else { return resumeThresholdBounds.upperBound }
        return min(resumeThresholdBounds.upperBound, max(resumeThresholdBounds.lowerBound, duration * 0.05))
    }

    public static func isBriefResume(_ position: TimeInterval?, duration: TimeInterval?) -> Bool {
        guard let position else { return false }
        return position > 0 && position < minimumResumePosition(duration: duration)
    }

    public static func serverMember(_ item: MediaItem) -> MediaItem {
        var copy = item
        copy.isServerWatchHistoryMember = true
        return copy
    }

    public static func preservesSuggestion(_ item: MediaItem, afterResume position: TimeInterval?) -> Bool {
        !item.isServerWatchHistoryMember && item.kind == .episode && !item.isPlayed
            && (item.resumePosition ?? 0) == 0 && isBriefResume(position, duration: item.runtime)
    }

    /// A zero-position episode can be a server’s Next Up suggestion, not a brief play.
    public static func admits(_ item: MediaItem) -> Bool {
        guard !item.isTrailer, !item.isYouTubeTrailer else { return false }
        guard let position = item.resumePosition else { return true }
        guard position.isFinite, position >= 0 else { return false }
        if item.isServerWatchHistoryMember { return true }
        if position == 0 { return item.kind == .episode }
        return position >= minimumResumePosition(duration: item.runtime)
    }

    public func keeps(_ item: MediaItem, now: Date = Date()) -> Bool {
        guard Self.admits(item) else { return false }
        guard let nextUpCutoff else { return true }
        if (item.resumePosition ?? 0) > 0 { return true }
        guard let lastPlayedAt = item.lastPlayedAt else { return true }
        return now.timeIntervalSince(lastPlayedAt) <= nextUpCutoff
    }

    public func curated(_ items: [MediaItem], now: Date = Date()) -> [MediaItem] {
        return items.filter { keeps($0, now: now) }
    }
}
