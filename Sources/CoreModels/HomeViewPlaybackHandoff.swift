import Foundation

/// Handset players yield synchronously; the new selection waits for any retiring tuner leases.
@MainActor
public final class HomeViewPlaybackHandoff {
    public static let requested = Notification.Name("com.plozz.homeViewPlaybackHandoff")
    private var cleanups: [Task<Void, Never>] = []

    public static func request() -> HomeViewPlaybackHandoff {
        let handoff = HomeViewPlaybackHandoff()
        NotificationCenter.default.post(name: requested, object: handoff)
        return handoff
    }

    public func retainCleanup(_ task: Task<Void, Never>) { cleanups.append(task) }

    public func waitForCleanup() async {
        for task in cleanups { await task.value }
    }
}
