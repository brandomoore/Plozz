import Foundation

public protocol VideoPlaybackSessionReleasing: MediaProvider {
    func releaseVideoPlaybackSession(itemID: String, sessionID: String) async throws
}

private struct VideoHistoryDisabled: Error {}

public extension MediaProvider {
    static var playedElsewhereAllowance: TimeInterval { 60 }

    func wasPlayedElsewhere(itemID: String, since date: Date) async -> Bool {
        guard let item = try? await item(id: itemID), item.id == itemID, let lastPlayedAt = item.lastPlayedAt else {
            return false
        }
        return lastPlayedAt > date.addingTimeInterval(Self.playedElsewhereAllowance)
    }

    func reportVideoPlayback(
        _ progress: PlaybackProgress, event: PlaybackEvent, permitsSourceHistory: Bool = true
    ) async throws {
        if permitsSourceHistory, trackerWatchHistory?.enabled != true {
            guard let history = trackerWatchHistory else { return try await reportPlayback(progress, event: event) }
            let parent = WatchMutationDeliveryAuthorization.current
            let gate = WatchMutationDeliveryAuthorization {
                if let parent {
                    try await WatchMutationDeliveryAuthorization.$current.withValue(parent) {
                        try await WatchMutationDeliveryAuthorization.check()
                    }
                }
                if history.enabled { throw VideoHistoryDisabled() }
            }
            do {
                try await WatchMutationDeliveryAuthorization.$current.withValue(gate) {
                    try await reportPlayback(progress, event: event)
                }
                return
            } catch is VideoHistoryDisabled {
            }
        }
        if event == .stop, let sessionID = progress.playSessionID, !sessionID.isEmpty,
           let releaser = self as? any VideoPlaybackSessionReleasing {
            try await releaser.releaseVideoPlaybackSession(itemID: progress.itemID, sessionID: sessionID)
        }
    }
}
