import Foundation

public enum EpisodeReleaseState: Sendable, Equatable, Hashable {
    case upcoming(UpcomingEpisode)
    case airedGracePeriod(UpcomingEpisode)
    case airedMissing(UpcomingEpisode)
    case present(item: MediaItem)
    case requested(UpcomingEpisode)

    public var upcomingEpisode: UpcomingEpisode? {
        switch self {
        case .upcoming(let e), .airedGracePeriod(let e), .airedMissing(let e), .requested(let e):
            return e
        case .present:
            return nil
        }
    }

    public var isAbsent: Bool {
        if case .present = self { return false }
        return true
    }
}
