import Foundation
import Observation

/// Foreground handoff only: do not persist spoken titles or expose a URL for watchlist writes.
@MainActor @Observable
public final class VideoActionInbox {
    public static let shared = VideoActionInbox()
    public private(set) var pendingID: UUID?
    @ObservationIgnored private var link: MediaDeepLink?
    @ObservationIgnored private var viewer: String?
    @ObservationIgnored private var stillAuthorized: (@MainActor () -> Bool)?

    public init() {}

    public func submit(_ title: String, action: MediaDeepLink.VideoAction) throws {
        link = try .spokenTitle(title, action: action)
        stillAuthorized = nil
        pendingID = UUID()
    }

    public func submit(_ selection: MediaDeepLink, for profile: String,
                       stillAuthorized: @escaping @MainActor () -> Bool) {
        bind(to: profile)
        link = selection
        self.stillAuthorized = stillAuthorized
        pendingID = UUID()
    }

    public func bind(to profile: String) {
        if let viewer, viewer != profile {
            link = nil
            pendingID = nil
            stillAuthorized = nil
        }
        viewer = profile
    }

    public func take(_ id: UUID, for profile: String) -> MediaDeepLink? {
        bind(to: profile)
        guard pendingID == id else { return nil }
        defer { link = nil; pendingID = nil; stillAuthorized = nil }
        return stillAuthorized?() == false ? nil : link
    }
}
