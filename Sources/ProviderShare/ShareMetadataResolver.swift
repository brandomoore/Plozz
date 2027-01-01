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
            cast: Self.people(in: enrichment)
        )
    }

    private static func people(in enrichment: MetadataEnrichment) -> SourcedValue<[MediaPerson]>? {
        let crew = [enrichment.directors, enrichment.writers, enrichment.producers, enrichment.composers].compactMap { $0 }
        guard var people = enrichment.cast ?? crew.first else { return nil }
        people.value = (enrichment.cast?.value ?? []) + crew.flatMap { $0.value.prefix(10) }
        return people
    }

    static func presentFields(knownIDs: [String: String]) -> Set<MetadataField> {
        Set(knownIDs.keys.map { MetadataField.providerID($0) })
    }

    static func requestedFields(isAnime: Bool) -> Set<MetadataField> {
        var fields: Set<MetadataField> = [
            .title, .overview, .genres,
            .posterURL, .backdropURL, .homeHero, .detailBackdrop, .logoURL,
            .providerID("Imdb"), .providerID("Tvdb"), .providerID("Tmdb"),
            .cast, .directors, .writers, .producers, .composers,
        ]
        if isAnime {
            fields.formUnion([.providerID("AniList"), .providerID("Mal")])
        }
        return fields
    }
}
