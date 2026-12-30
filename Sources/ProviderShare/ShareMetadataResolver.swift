import Foundation
import CoreModels
import MetadataKit

struct ShareEnrichRequest: Sendable, Equatable {
    var itemID: String
    var title: String  // l10n:content — media title used for external enrichment lookup
    var year: Int?
    var isMovie: Bool
    var isAnime: Bool
    var episodeHints: [SeriesEpisodeHint] = []
    var titleAlternates: [String] = []
    var knownTVDBID: String? = nil
    var knownProviderIDs: [String: String] = [:]
}

protocol ShareMetadataResolving: Sendable {
    func resolve(_ request: ShareEnrichRequest) async -> EnrichmentRecord
}

struct KeylessShareResolver: ShareMetadataResolving {
    let idResolver: any ShareExternalIDResolving
    let artworkResolver: any ShareSourcedArtworkResolving
    let overviewResolver: any ShareSourcedOverviewResolving

    func resolve(_ request: ShareEnrichRequest) async -> EnrichmentRecord {
        let sourcedIDs = await idResolver.sourcedExternalIDs(
            title: request.title,
            year: request.year,
            isAnime: request.isAnime,
            isTV: !request.isMovie
        )
        let ids = sourcedIDs.mapValues(\.value)

        let item = MediaItem(
            id: request.itemID,
            title: request.title,
            kind: request.isMovie ? .movie : .series,
            productionYear: request.year,
            genres: request.isAnime ? ["Anime"] : [],
            providerIDs: ids
        )

        async let poster = artworkResolver.sourcedArtworkURL(.poster, for: item)
        async let hero = artworkResolver.sourcedArtworkURL(.hero, for: item)
        async let logo = artworkResolver.sourcedArtworkURL(.logo, for: item)
        async let overview = overviewResolver.sourcedOverview(for: item)

        return EnrichmentRecord.sourced(
            providerIDs: sourcedIDs,
            overview: await overview,
            posterURL: await poster,
            backdropURL: await hero,
            logoURL: await logo
        )
    }
}

struct TVDBShareResolver: ShareMetadataResolving {
    let tvdb: any ShareTVDBMetadataResolving
    let idResolver: any ShareExternalIDResolving
    let artworkResolver: any ShareSourcedArtworkResolving
    let overviewResolver: any ShareSourcedOverviewResolving

    func resolve(_ request: ShareEnrichRequest) async -> EnrichmentRecord {
        async let keylessIDsTask = idResolver.sourcedExternalIDs(
            title: request.title, year: request.year, isAnime: request.isAnime, isTV: !request.isMovie
        )
        let knownID = request.knownTVDBID ?? request.knownProviderIDs["tvdb"]
        let meta: TVDBMetadata?
        if let knownID {
            if let byID = await tvdb.resolve(byTVDBID: knownID, isMovie: request.isMovie) {
                meta = byID
            } else {
                meta = await tvdb.resolve(titles: request.titleAlternates + [request.title],
                                          year: request.year, isMovie: request.isMovie,
                                          episodeHints: request.episodeHints)
            }
        } else {
            meta = await tvdb.resolve(titles: request.titleAlternates + [request.title],
                                      year: request.year,
                                      isMovie: request.isMovie, episodeHints: request.episodeHints)
        }
        var sourcedIDs = await keylessIDsTask
        let tvdbSourceURL = meta.flatMap {
            Self.sourceURL(tvdbID: $0.tvdbID, isMovie: request.isMovie)
        }
        if let meta {
            if let t = meta.tvdbID, !t.isEmpty {
                sourcedIDs["Tvdb"] = SourcedValue(
                    value: t,
                    source: .tvdb,
                    sourceURL: tvdbSourceURL
                )
            }
            if let i = meta.imdbID, !i.isEmpty {
                sourcedIDs["Imdb"] = SourcedValue(
                    value: i,
                    source: .tvdb,
                    sourceURL: tvdbSourceURL
                )
            }
            if let t = meta.tmdbID, !t.isEmpty {
                sourcedIDs["Tmdb"] = SourcedValue(
                    value: t,
                    source: .tvdb,
                    sourceURL: tvdbSourceURL
                )
            }
        }
        let ids = sourcedIDs.mapValues(\.value)

        let resolvedTitle = meta?.title?.nonBlank
        let artworkTitle = resolvedTitle ?? request.title
        let item = MediaItem(
            id: request.itemID,
            title: artworkTitle,
            kind: request.isMovie ? .movie : .series,
            productionYear: request.isMovie ? request.year : (meta?.year ?? request.year),
            genres: request.isAnime ? ["Anime"] : (meta?.genres ?? []),
            providerIDs: ids
        )

        async let hero = artworkResolver.sourcedArtworkURL(.hero, for: item)
        async let logo = artworkResolver.sourcedArtworkURL(.logo, for: item)
        let poster: SourcedValue<URL>?
        if let tvdbPoster = meta?.posterURL {
            poster = SourcedValue(
                value: tvdbPoster,
                source: .tvdb,
                sourceURL: tvdbSourceURL
            )
        } else {
            poster = await artworkResolver.sourcedArtworkURL(.poster, for: item)
        }
        let overview: SourcedValue<String>?
        if let tvdbOverview = meta?.overview {
            overview = SourcedValue(
                value: tvdbOverview,
                source: .tvdb,
                sourceURL: tvdbSourceURL
            )
        } else {
            overview = await overviewResolver.sourcedOverview(for: item)
        }
        let genres = meta.flatMap { metadata -> SourcedValue<[String]>? in
            guard !metadata.genres.isEmpty else { return nil }
            return SourcedValue(
                value: metadata.genres,
                source: .tvdb,
                sourceURL: tvdbSourceURL
            )
        }
        let title = resolvedTitle.map {
            SourcedValue(value: $0, source: .tvdb, sourceURL: tvdbSourceURL)
        }

        return EnrichmentRecord.sourced(
            providerIDs: sourcedIDs,
            overview: overview,
            genres: genres,
            posterURL: poster,
            backdropURL: await hero,
            logoURL: await logo,
            title: title
        )
    }

    private static func sourceURL(tvdbID: String?, isMovie: Bool) -> URL? {
        guard let tvdbID, !tvdbID.isEmpty else { return nil }
        let resource = isMovie ? "movies" : "series"
        return URL(string: "https://api4.thetvdb.com/v4/\(resource)/\(tvdbID)/extended")
    }
}

private extension String {
    var nonBlank: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}

struct PipelineShareResolver: ShareMetadataResolving {
    private let makePipeline: @Sendable () -> MetadataEnrichmentPipeline
    var tier: MetadataWorkTier = .idleBacklog

    init(
        makePipeline: @escaping @Sendable () -> MetadataEnrichmentPipeline,
        tier: MetadataWorkTier = .idleBacklog
    ) {
        self.makePipeline = makePipeline
        self.tier = tier
    }

    init(pipeline: MetadataEnrichmentPipeline, tier: MetadataWorkTier = .idleBacklog) {
        self.init(makePipeline: { pipeline }, tier: tier)
    }

    func resolve(_ request: ShareEnrichRequest) async -> EnrichmentRecord {
        let pipeline = makePipeline()
        var ids = request.knownProviderIDs
        if let tvdb = request.knownTVDBID?.nonBlank, ids.providerID(.tvdb) == nil {
            ids["Tvdb"] = tvdb
        }
        let item = MediaItem(
            id: request.itemID,
            title: request.title,
            kind: request.isMovie ? .movie : .series,
            productionYear: request.year,
            genres: request.isAnime ? ["Anime"] : [],
            providerIDs: ids
        )
        let query = MetadataQuery(item).offering(
            episodeHints: request.isMovie ? [] : request.episodeHints,
            titleAlternates: request.titleAlternates
        )

        let enrichment = await pipeline.enrich(
            query,
            present: Self.presentFields(knownIDs: ids),
            requesting: Self.requestedFields(isAnime: request.isAnime),
            tier: tier
        )

        return EnrichmentRecord.sourced(
            providerIDs: enrichment.externalIDs,
            overview: enrichment.overview,
            genres: enrichment.genres,
            posterURL: enrichment.posterURL,
            backdropURL: enrichment.homeHero,
            logoURL: enrichment.logoURL,
            title: enrichment.title,
            cast: enrichment.cast
        )
    }

    static func presentFields(knownIDs: [String: String]) -> Set<MetadataField> {
        Set(knownIDs.keys.map { MetadataField.providerID($0) })
    }

    static func requestedFields(isAnime: Bool) -> Set<MetadataField> {
        var fields: Set<MetadataField> = [
            .title, .overview, .genres,
            .posterURL, .backdropURL, .homeHero, .detailBackdrop, .logoURL,
            .providerID("Imdb"), .providerID("Tvdb"), .providerID("Tmdb"),
            .cast,
        ]
        if isAnime {
            fields.formUnion([.providerID("AniList"), .providerID("Mal")])
        }
        return fields
    }
}
