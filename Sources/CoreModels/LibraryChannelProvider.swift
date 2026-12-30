import Foundation

public protocol LibraryChannelCatalogProviding: MediaProvider {
    var libraryChannelPaging: (limit: Int, concurrency: Int) { get }
    func prepareLibraryChannels() async throws
    func libraryChannelItems(in libraryID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage
}

extension LibraryChannelCatalogProviding {
    public var libraryChannelPaging: (limit: Int, concurrency: Int) { (250, 1) }
    public func prepareLibraryChannels() async throws {}
}

/// Channel playback must not write ordinary watch history. Reject transports whose session
/// lifecycle cannot be separated from library updates.
public protocol LibraryChannelPlaybackProviding: MediaProvider {
    func libraryChannelPlayback(for item: LibraryChannelItem) async throws -> PlaybackRequest
    func reportLibraryChannelPlayback(_ progress: PlaybackProgress) async throws
    func releaseLibraryChannelPlayback(_ request: PlaybackRequest) async throws
    func recordLibraryChannelCompletion(itemID: String) async throws
}

extension LibraryChannelPlaybackProviding {
    public func reportLibraryChannelPlayback(_ progress: PlaybackProgress) async throws {}
    public func releaseLibraryChannelPlayback(_ request: PlaybackRequest) async throws {}
}

public struct LibraryChannelWatchCoverage: Equatable, Sendable {
    public private(set) var intervals: [ClosedRange<Double>] = []
    private var lastPosition: Double?
    private var lastInstant: TimeInterval?
    public let duration: Double
    public let completionFraction: Double

    public init(duration: Double, completionFraction: Double = 0.9) {
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.completionFraction = min(1, max(0.5, completionFraction))
    }

    public var secondsWatched: Double {
        intervals.reduce(0) { $0 + $1.upperBound - $1.lowerBound }
    }
    public var watchedPercent: Double { duration > 0 ? min(100, secondsWatched / duration * 100) : 0 }
    public var isComplete: Bool { duration > 0 && secondsWatched >= duration * completionFraction }

    public mutating func discontinuity() {
        lastPosition = nil
        lastInstant = nil
    }

    public mutating func sample(position: Double, instant: TimeInterval, isPlaying: Bool) {
        guard position.isFinite, instant.isFinite, isPlaying,
              position >= 0, position <= duration else {
            discontinuity()
            return
        }
        defer { lastPosition = position; lastInstant = instant }
        guard let previous = lastPosition, let previousInstant = lastInstant else { return }
        let elapsed = instant - previousInstant
        let advanced = position - previous
        guard elapsed > 0, elapsed <= 5, advanced > 0,
              advanced <= elapsed + 0.5, advanced >= elapsed * 0.5 else { return }
        var pending = previous...position
        var merged: [ClosedRange<Double>] = []
        for interval in intervals {
            if interval.upperBound < pending.lowerBound {
                merged.append(interval)
            } else if pending.upperBound < interval.lowerBound {
                merged.append(pending)
                pending = interval
            } else {
                pending = min(pending.lowerBound, interval.lowerBound)...max(pending.upperBound, interval.upperBound)
            }
        }
        merged.append(pending)
        if merged.count <= 4_096 { intervals = merged }
    }
}
