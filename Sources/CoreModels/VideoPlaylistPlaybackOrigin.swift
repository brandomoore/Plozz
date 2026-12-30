import Foundation

public struct VideoPlaylistPlaybackOrigin: Hashable, Sendable {
    public let playlistID: String
    public let accountID: String
    public let index: Int
    public let totalCount: Int
    public let item: MediaItem

    public init(playlistID: String, accountID: String, index: Int, totalCount: Int, item: MediaItem) {
        self.playlistID = playlistID
        self.accountID = accountID
        self.index = index
        self.totalCount = totalCount
        self.item = item
    }

    public func containsSelection(_ item: MediaItem) -> Bool {
        item.id == self.item.id && item.sourceAccountID == accountID
    }
}
