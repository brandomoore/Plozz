import Foundation

/// Some providers own transport even for a request without a managed streaming
/// rendition. Closing it must not require sending a fabricated playback position.
public protocol VideoPlaybackSessionReleasing: MediaProvider {
    func releaseVideoPlaybackSession(itemID: String, sessionID: String) async throws
}

private struct VideoHistoryDisabled: Error {}

public extension MediaProvider {
    /// Music uses the ordinary reporting API; the profile's tracker-only setting
    /// governs video. Keep this gate separate from tracker scrobbling.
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
                // A credential, route, or metadata lookup suspended before dispatch.
            }
        }
        if event == .stop, let sessionID = progress.playSessionID, !sessionID.isEmpty,
           let releaser = self as? any VideoPlaybackSessionReleasing {
            try await releaser.releaseVideoPlaybackSession(itemID: progress.itemID, sessionID: sessionID)
        }
    }
}
