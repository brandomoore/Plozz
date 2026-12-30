import Foundation

/// Reuse the verified owner only for the same connection and token, then recheck the live owner
/// before returning the list.
package struct AnimeListViewer: Sendable {
    private let id: Int
    private let connectionID: String
    private let credential: String

    package init(id: Int, connectionID: String, accessToken: String) {
        self.id = id
        self.connectionID = connectionID
        credential = WatchlistReconciliationIdentity.credential(accessToken)
    }

    package func id(for connectionID: String, accessToken: String) -> Int? {
        guard self.connectionID == connectionID,
              credential == WatchlistReconciliationIdentity.credential(accessToken) else { return nil }
        return id
    }
}

public struct TrackerAnimeListProgress: Encodable, Hashable, Sendable {
    public enum Status: Encodable, Hashable, Sendable {
        case planning, watching, completed, paused, dropped, rewatching
    }

    public let status: Status?
    public let episodesWatched: Int?
    public let repeats: Int?
    public let score: Double?
    public let updatedAt: Date?

    public init(
        status: Status?, episodesWatched: Int?, repeats: Int?, score: Double?, updatedAt: Date?
    ) throws {
        guard episodesWatched.map({ $0 >= 0 }) ?? true, repeats.map({ $0 >= 0 }) ?? true,
              score.map({ $0.isFinite && (0...10).contains($0) }) ?? true,
              updatedAt.map({ $0.timeIntervalSince1970.isFinite }) ?? true else {
            throw TrackerHistoryError.invalidObservation
        }
        self.status = status
        self.episodesWatched = episodesWatched
        self.repeats = repeats
        self.score = score == 0 ? nil : score
        self.updatedAt = updatedAt
    }
}

package enum AnimeListPlay: Equatable, Sendable {
    case movie, episode(Int)

    package init?(_ item: MediaItem) {
        guard !item.isExtra, !item.isTrailer, !item.isYouTubeTrailer else { return nil }
        switch item.kind {
        case .movie: self = .movie
        case .episode:
            guard let episode = item.episodeNumber, episode > 0,
                  item.episodeNumberEnd.map({ $0 == episode }) ?? true,
                  item.seasonNumber.map({ $0 > 0 }) ?? true,
                  item.episodeOrdering == .absolute ||
                    (item.seasonNumber == 1 && [nil, .aired, .tvdbDefault].contains(item.episodeOrdering))
            else { return nil }
            self = .episode(episode)
        default: return nil
        }
    }

    package func update(
        existing: TrackerAnimeListProgress?, total: Int?
    ) throws -> (completed: Bool, progress: Int?)? {
        if let existing {
            guard let status = existing.status else { throw TrackerHistoryError.invalidObservation }
            guard status == .watching || status == .planning || status == .dropped else { return nil }
        }
        switch self {
        case .movie:
            // Completing a movie can normalize its provider counter. Do not overwrite
            // an unknown or inconsistent count.
            if let existing {
                guard let count = existing.episodesWatched else { throw TrackerHistoryError.invalidObservation }
                guard count <= (total ?? 1) else { return nil }
            }
            return (true, nil)
        case .episode(let episode):
            guard total.map({ episode <= $0 }) ?? true else { return nil }
            if let existing {
                guard let count = existing.episodesWatched else { throw TrackerHistoryError.invalidObservation }
                guard episode >= count, episode > count || total == episode else { return nil }
            }
            return (episode == total, episode)
        }
    }
}

extension TrackerHistoryObservation {
    package func mutationListProgress() throws -> TrackerAnimeListProgress {
        guard case .animeList(let progress) = fact, progress.status != nil else {
            throw TrackerHistoryError.invalidObservation
        }
        return progress
    }
}
