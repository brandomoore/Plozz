import Foundation
import Observation

/// Foreground handoff only: do not persist spoken titles or expose a URL for watchlist writes.
@MainActor @Observable
public final class VideoActionInbox {
    public static let shared = VideoActionInbox()
    public private(set) var pendingID: UUID?
    @ObservationIgnored private var link: MediaDeepLink?
    @ObservationIgnored private var viewer: String?

    public init() {}

    public func submit(_ title: String, action: MediaDeepLink.VideoAction) throws {
        link = try .spokenTitle(title, action: action)
        pendingID = UUID()
    }

    public func bind(to profile: String) {
        if let viewer, viewer != profile {
            link = nil
            pendingID = nil
        }
        viewer = profile
    }

    public func take(_ id: UUID, for profile: String) -> MediaDeepLink? {
        bind(to: profile)
        guard pendingID == id else { return nil }
        defer { link = nil; pendingID = nil }
        return link
    }
}
