import Foundation
import CoreModels

public struct TVDBArtworkProvider: ArtworkProvider {
    public let id = "tvdb"
    private let client: TVDBClient

    public init(client: TVDBClient) {
        self.client = client
    }

    public func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL? {
        switch query.contentType {
        case .movie, .tvShow, .unknown: break
        case .anime, .music: return nil
        }
        let tvdbID = query.providerIDs.providerID(.tvdb)
        switch kind {
        case .hero:
            return await client.backdropURL(
                title: query.title, year: query.year, isMovie: !query.isTV, tvdbID: tvdbID
            )
        case .poster:
            return await client.posterURL(title: query.title, year: query.year, isMovie: !query.isTV,
                                          tvdbID: tvdbID, language: query.artworkLocale)
        case .logo, .thumbnail:
            return nil
        }
    }

    public func portraitHeroURL(for query: MetadataQuery) async -> URL? {
        switch query.contentType {
        case .movie, .tvShow, .unknown: break
        case .anime, .music: return nil
        }
        return await client.backdropURL(
            title: query.title, year: query.year, isMovie: !query.isTV,
            tvdbID: query.providerIDs.providerID(.tvdb), prefersPortrait: true
        )
    }
}
