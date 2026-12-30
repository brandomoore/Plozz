import Foundation

public protocol WatchlistProviding: Sendable {
    func setWatchlisted(_ on: Bool, item: MediaItem) async throws

    func watchlist() async throws -> [MediaItem]
}
