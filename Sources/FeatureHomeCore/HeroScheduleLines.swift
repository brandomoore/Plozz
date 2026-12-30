import Foundation
import CoreModels
import CoreNetworking
import MetadataKit

@MainActor
@Observable
public final class HeroScheduleLines {
    public private(set) var lines: [String: LocalizedStringResource] = [:]

    private var fetched: Set<String> = []
    private var fetching: Set<String> = []

    public init() {}

    public func line(for item: MediaItem) -> LocalizedStringResource? {
        lines[item.id]
    }

    public static func canShowLine(for item: MediaItem) -> Bool {
        carriesSchedule(item) || carriesExternalAvailability(item)
    }

    /// Enrichment can add provider IDs without changing the slide ID. Keying only by slide
    /// would prevent retrying an initially unresolvable schedule.
    public func fetchKey(for item: MediaItem?) -> String {
        guard let item else { return "-" }
        let identity = MetadataQuery(item).seriesScoped.enrichmentCacheKey
        return "\(item.id)|\(identity)"
    }

    public func loadCached(_ items: [MediaItem]) async {
        for item in items where Self.carriesSchedule(item) {
            guard lines[item.id] == nil else { continue }
            let record = await SeriesScheduleResolver.shared.cachedRecord(for: MetadataQuery(item).seriesScoped)
            guard let line = Self.cachedLine(from: record) else { continue }
            lines[item.id] = line
        }
    }

    public func refreshFronted(_ item: MediaItem) async {
        let fetchKey = fetchKey(for: item)
        if Self.carriesExternalAvailability(item) {
            let availability =
                await ExternalTitleMetadataResolver.shared.availability(
                    for: item,
                    regionCode:
                        Locale.current.region?.identifier ?? "US"
                )
            let line = availability.primaryLine()
            PlozzLog.boot(
                "HeroAvailability title=\(item.title) key=\(fetchKey) "
                    + "offers=\(availability.watchOffers.count) "
                    + "events=\(availability.releaseEvents.count) "
                    + "line=\(line == nil ? "no" : "yes")"
            )
            if lines[item.id] != line {
                lines[item.id] = line
            }
            if line != nil || !Self.carriesSchedule(item) { return }
        }
        guard Self.carriesSchedule(item) else { return }
        guard !fetched.contains(fetchKey), fetching.insert(fetchKey).inserted else {
            return
        }
        defer { fetching.remove(fetchKey) }
        let query = MetadataQuery(item).seriesScoped
        let record = await SeriesScheduleResolver.shared.refresh(query, tier: .foregroundFill)
        guard !Task.isCancelled else { return }
        fetched.insert(fetchKey)
        apply(record, to: item)
    }

    private func apply(_ record: SeriesScheduleRecord?, to item: MediaItem) {
        guard let record else { return }
        let line = SeriesUpcoming.heroLine(
            nextEpisode: record.upcomingEpisode,
            cadence: record.cadence,
            schedule: record.upcomingEpisodes
        )
        guard lines[item.id] != line else { return }
        lines[item.id] = line
    }

    static func cachedLine(
        from record: SeriesScheduleRecord?,
        now: Date = Date()
    ) -> LocalizedStringResource? {
        guard let record, !record.isRefreshDue(now: now) else { return nil }
        return SeriesUpcoming.heroLine(
            nextEpisode: record.upcomingEpisode,
            cadence: record.cadence,
            schedule: record.upcomingEpisodes,
            now: now
        )
    }

    static func carriesSchedule(_ item: MediaItem) -> Bool {
        switch item.kind {
        case .series, .season, .episode: return true
        default: return false
        }
    }

    static func carriesExternalAvailability(_ item: MediaItem) -> Bool {
        item.isNotInLibraryDiscovery
            && (item.kind == .movie
                || item.kind == .video
                || item.kind == .series)
    }
}
