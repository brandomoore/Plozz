import Foundation

public protocol SeriesPremiereProviding: Sendable {
    func firstEpisodeAirDate(inSeries seriesID: String) async throws -> Date?
}

public protocol SeriesResumeProviding: Sendable {
    func resumeEpisode(inSeries seriesID: String) async throws -> MediaItem?
}

public protocol SeriesIdentityProviding: Sendable {
    func seriesProviderIDs(for seriesIDs: [String]) async throws -> [String: [String: String]]
}

public protocol SeriesScheduleMetadataProviding: MediaProvider {
    func seriesScheduleItems(for seriesIDs: [String]) async throws -> [String: MediaItem]
}
