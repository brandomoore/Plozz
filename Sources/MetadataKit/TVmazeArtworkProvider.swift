import Foundation

public struct TVmazeArtworkProvider: ArtworkProvider {
    public let id = "tvmaze"

    public init() {}

    public func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL? {
        switch kind {
        case .thumbnail:
            guard query.seasonNumber != nil, query.episodeNumber != nil else { return nil }
            return await TVmazeClient().resolve(query, wantEpisodeStill: true, wantOverview: false)?.episodeStillURL
        case .poster:
            return await TVmazeClient().resolve(query, wantEpisodeStill: false, wantOverview: false)?.posterURL
        case .hero, .logo:
            return nil
        }
    }
}
