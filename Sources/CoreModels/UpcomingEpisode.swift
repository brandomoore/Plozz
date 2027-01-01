import Foundation

public enum AirDatePrecision: String, Codable, Sendable, Hashable {
    case dateOnly
    case dateAndTime
}

/// A separately listed anime season can have an episode number but no known season index.
/// Don't match those numbers against the library's absolute sequence.
public struct UpcomingEpisode: Codable, Sendable, Equatable, Hashable {
    public var seriesIdentity: MediaIdentity
    public var seasonNumber: Int?
    public var episodeNumber: Int?
    public var absoluteEpisodeNumber: Int?
    package var aniListAiringID: Int?
    public var title: String?  // l10n:content — provider-supplied episode title
    public var airDate: Date
    public var datePrecision: AirDatePrecision
    public var source: MetadataSource
    public var sourceURL: URL?
    public var refreshedAt: Date

    public init(
        seriesIdentity: MediaIdentity,
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil,
        absoluteEpisodeNumber: Int? = nil,
        title: String? = nil,  // l10n:content — provider-supplied episode title
        airDate: Date,
        datePrecision: AirDatePrecision,
        source: MetadataSource,
        sourceURL: URL? = nil,
        refreshedAt: Date
    ) {
        self.seriesIdentity = seriesIdentity
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.absoluteEpisodeNumber = absoluteEpisodeNumber
        self.title = title
        self.airDate = airDate
        self.datePrecision = datePrecision
        self.source = source
        self.sourceURL = sourceURL
        self.refreshedAt = refreshedAt
    }
}
