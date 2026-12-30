import Foundation
import CoreModels

public actor SeriesScheduleResolver {
    public static let shared = SeriesScheduleResolver(
        pipeline: ProductionMetadataProviders.makePipeline()
    )

    public static func catalogEpisodes(for series: MediaItem, refresh: Bool) async -> [UpcomingEpisode] {
        let query = MetadataQuery(series)
        let record = await shared.catalogRecord(for: query, refresh: refresh)
        guard let record else { return [] }
        return record.upcomingEpisodes.isEmpty ? record.upcomingEpisode.map { [$0] } ?? [] : record.upcomingEpisodes
    }

    func catalogRecord(for query: MetadataQuery, refresh: Bool) async -> SeriesScheduleRecord? {
        let cached = await store.catalogRecord(for: query)
        guard refresh, cached?.isRefreshDue(now: now()) != false else { return cached }
        return await self.refresh(query, tier: .foregroundFill)
    }

    private let pipeline: MetadataEnrichmentPipeline
    private let store: SeriesScheduleStore
    private let now: @Sendable () -> Date

    public init(
        pipeline: MetadataEnrichmentPipeline,
        store: SeriesScheduleStore = .shared,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.pipeline = pipeline
        self.store = store
        self.now = now
    }

    public func cachedRecord(for query: MetadataQuery) async -> SeriesScheduleRecord? {
        await store.record(for: query.enrichmentCacheKey)
    }

    public func cachedRecord(forSeriesKey key: String) async -> SeriesScheduleRecord? {
        await store.record(for: key)
    }

    public func calendarEpisodes(
        for query: MetadataQuery, in interval: DateInterval
    ) async throws -> [UpcomingEpisode] {
        let enrichment = await pipeline.enrich(
            query.seriesScoped.forScheduleStarting(at: interval.start),
            requesting: [.nextAiringEpisode], tier: .visiblePrefetch
        )
        let episodes = enrichment.upcomingEpisodes.isEmpty
            ? enrichment.upcomingEpisode.map { [$0] } ?? []
            : enrichment.upcomingEpisodes
        try Task.checkCancellation()
        if enrichment.calendarScheduleNotFound == true,
           enrichment.calendarScheduleAvailable != false, episodes.isEmpty {
            return []
        }
        guard enrichment.calendarScheduleAvailable != false,
              enrichment.calendarScheduleAvailable == true || !episodes.isEmpty else {
            throw AppError.notFound
        }
        return episodes.filter { $0.airDate >= interval.start && $0.airDate < interval.end }
    }

    @discardableResult
    public func refresh(
        _ query: MetadataQuery,
        tier: MetadataWorkTier,
        seriesEnded: Bool = false,
        force: Bool = false
    ) async -> SeriesScheduleRecord {
        let key = query.enrichmentCacheKey
        if !force, let existing = await store.record(for: key), !existing.isRefreshDue(now: now()) {
            return existing
        }

        let enrichment = await pipeline.enrich(query, requesting: [.nextAiringEpisode], tier: tier)
        let refreshedAt = now()
        let upcoming = enrichment.upcomingEpisode
        let due = SeriesScheduleTTLPolicy.refreshDue(
            upcomingEpisode: upcoming,
            seriesEnded: seriesEnded,
            refreshedAt: refreshedAt
        )
        let record = SeriesScheduleRecord(
            seriesKey: key,
            upcomingEpisode: upcoming,
            upcomingEpisodes: enrichment.upcomingEpisodes,
            cadence: enrichment.cadence,
            seriesEnded: seriesEnded,
            refreshedAt: refreshedAt,
            refreshDueAt: due
        )
        await store.store(record)
        return record
    }
}
