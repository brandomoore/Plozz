public enum EpisodeOrdering: String, Codable, Hashable, Sendable {
    case tvdbDefault
    case aired
    case dvd
    case absolute
    case alternate
    case regional
    case tmdb
    case unknown
}
