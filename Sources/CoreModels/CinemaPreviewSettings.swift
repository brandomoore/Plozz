import Foundation

/// Per-profile preferences for previews before a movie or episode.
public struct CinemaPreviewSettings: Codable, Equatable, Hashable, Sendable {
    public enum Source: String, Codable, CaseIterable, Sendable {
        case server, plozz

        /// Zero requests only the Plex pre-roll. Jellyfin and Emby choose their own count.
        public var trailerCounts: ClosedRange<Int> {
            switch self {
            case .server: 0...5
            case .plozz: 1...5
            }
        }

        fileprivate func boundedCount(_ count: Int) -> Int {
            min(trailerCounts.upperBound, max(trailerCounts.lowerBound, count))
        }
    }

    public enum PlayBefore: String, Codable, CaseIterable, Sendable {
        case movies, episodes, both
    }

    public var isEnabled: Bool
    public var source: Source {
        didSet { trailerCount = source.boundedCount(trailerCount) }
    }
    public var playBefore: PlayBefore
    public var trailerCount: Int {
        didSet { trailerCount = source.boundedCount(trailerCount) }
    }
    public var hideWatchedMovies: Bool
    public var hideWatchedTrailers: Bool

    public init(
        isEnabled: Bool = false,
        source: Source = .server,
        playBefore: PlayBefore = .movies,
        trailerCount: Int = 2,
        hideWatchedMovies: Bool = true,
        hideWatchedTrailers: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.source = source
        self.playBefore = playBefore
        self.trailerCount = source.boundedCount(trailerCount)
        self.hideWatchedMovies = hideWatchedMovies
        self.hideWatchedTrailers = hideWatchedTrailers
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        self.init(
            isEnabled: try values.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? defaults.isEnabled,
            source: try values.decodeIfPresent(Source.self, forKey: .source) ?? defaults.source,
            playBefore: try values.decodeIfPresent(PlayBefore.self, forKey: .playBefore) ?? defaults.playBefore,
            trailerCount: try values.decodeIfPresent(Int.self, forKey: .trailerCount) ?? defaults.trailerCount,
            hideWatchedMovies: try values.decodeIfPresent(Bool.self, forKey: .hideWatchedMovies)
                ?? defaults.hideWatchedMovies,
            hideWatchedTrailers: try values.decodeIfPresent(Bool.self, forKey: .hideWatchedTrailers)
                ?? defaults.hideWatchedTrailers
        )
    }
}
