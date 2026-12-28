import Foundation

/// Keyless western-TV artwork from the **TVmaze** API (`api.tvmaze.com`).
///
/// No API key, rate-limited 20 req / 10 s *per IP* — so it scales with the user
/// base. TVmaze's standout capability is **real per-episode stills** (genuine
/// episode thumbnails), which it exposes for an enormous catalogue of western TV,
/// plus a show-level poster. It does not serve wide heroes or clear logos (those
/// stay TMDb's job), so this provider only answers `thumbnail` and `poster`.
///
/// Uses the same show identity and premiere-year matching as metadata enrichment.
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
