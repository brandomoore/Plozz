import Foundation

/// Canonical episode metadata, never a playable or downloadable library item.
public struct SeasonEpisodeMetadata: Equatable, Sendable {
    public let id: Int
    public let seasonNumber: Int
    public let episodeNumber: Int
    public let title: String?
    public let airDate: Date?
    public let stillURL: URL?

    public init(
        id: Int,
        seasonNumber: Int,
        episodeNumber: Int,
        title: String? = nil,
        airDate: Date? = nil,
        stillURL: URL? = nil
    ) {
        self.id = id
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.title = title
        self.airDate = airDate
        self.stillURL = stillURL
    }
}

/// A complete metadata response for one season, not a capped upcoming schedule.
public struct SeasonEpisodeRoster: Equatable, Sendable {
    public let seriesTMDbID: Int
    public let seasonNumber: Int
    public let episodeIDNamespace: ProviderIDNamespace
    public let episodes: [SeasonEpisodeMetadata]

    public init(
        seriesTMDbID: Int, seasonNumber: Int, episodeIDNamespace: ProviderIDNamespace = .tmdb,
        episodes: [SeasonEpisodeMetadata]
    ) {
        self.seriesTMDbID = seriesTMDbID
        self.seasonNumber = seasonNumber
        self.episodeIDNamespace = episodeIDNamespace
        self.episodes = episodes
    }
}

public enum SeasonEpisodeRosterFailure: String, Sendable {
    case unreachable, accessDenied, notFound, rateLimited, requestFailed
    case unreadable, wrongSeason, episodeNumbering, invalidAirDate

    public var message: LocalizedStringResource {
        switch self {
        case .unreachable: "Couldn’t reach Seerr for the episode list."
        case .accessDenied: "Seerr denied access to the episode list. Check the Seerr connection in Settings."
        case .notFound: "Seerr couldn’t find this season."
        case .rateLimited: "Seerr is receiving too many requests. Try again later."
        case .requestFailed: "Seerr couldn’t provide the episode list."
        case .unreadable: "The episode list from Seerr couldn’t be read."
        case .wrongSeason: "Seerr returned a different season."
        case .episodeNumbering: "Seerr returned missing or conflicting episode numbers or IDs."
        case .invalidAirDate: "Seerr returned an invalid episode air date."
        }
    }
}

public enum SeasonEpisodeRosterResult: Equatable, Sendable {
    case loaded(SeasonEpisodeRoster)
    case unavailable
    case failed(SeasonEpisodeRosterFailure, httpStatus: Int? = nil)
}

public enum SeasonEpisodeRosterLoadState: Equatable, Sendable {
    case notLoaded
    case loading
    case loaded(SeasonEpisodeRoster)
    case unavailable
    case failed(SeasonEpisodeRosterFailure, httpStatus: Int? = nil)

    public var roster: SeasonEpisodeRoster? {
        guard case .loaded(let roster) = self else { return nil }
        return roster
    }
}
