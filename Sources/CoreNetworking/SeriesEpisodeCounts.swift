import Foundation
import CoreModels

/// Counts of available episodes for one viewer on one server, not catalog totals.
package struct SeriesEpisodeCounts: Sendable {
    package let total: Int
    package let remaining: Int

    package init?(total: Int?, remaining: Int?) {
        guard let total, let remaining, total > 0, (0...total).contains(remaining) else { return nil }
        self.total = total
        self.remaining = remaining
    }

    package init?(total: Int?, watched: Int?) {
        guard let total, let watched, total > 0, (0...total).contains(watched) else { return nil }
        self.init(total: total, remaining: total - watched)
    }

    /// A specials-only show keeps its original counts. Inconsistent snapshots
    /// must not turn into a false completion by clamping the difference to zero.
    package func excluding(_ specials: Self) -> Self? {
        Self(total: total - specials.total, remaining: remaining - specials.remaining)
    }

    package func applying(to item: MediaItem) -> MediaItem {
        guard item.kind == .series else { return item }
        var result = item
        result.unwatchedEpisodeCount = remaining
        result.isPlayed = remaining == 0 && (item.resumePosition ?? 0) <= 0
        result.hasBeenPlayed = remaining < total || (item.resumePosition ?? 0) > 0
        result.playedPercentage = remaining < total ? Double(total - remaining) / Double(total) : nil
        result.librarySortValues?.watched = remaining == 0
        return result
    }
}

/// Per authenticated provider. Cache only the season IDs, never the user's
/// watch data. Concurrent rails share discovery, then read just their matches.
package actor SeriesSpecialsIndex {
    package static var shouldLoad: Bool {
        !IdentityEnrichment.isBackgroundScan && !HomeRecommendationScope.isPreparingHero
    }

    package struct Season: Sendable {
        package let id: String
        package let seriesID: String

        package init(id: String, seriesID: String) {
            self.id = id
            self.seriesID = seriesID
        }
    }

    private let requests = SharedAsyncRequests<Int, [String: String]>()
    private var snapshot: (date: Date, ids: [String: String])?

    package init() {}

    package func counts(
        for series: Set<String>,
        page: @escaping @Sendable (Int, Int) async throws -> (seasons: [Season], total: Int),
        read: @Sendable ([String]) async throws -> [(Season, SeriesEpisodeCounts)]
    ) async throws -> [String: SeriesEpisodeCounts] {
        guard !series.isEmpty else { return [:] }
        do {
            let ids: [String: String]
            if let snapshot, Date().timeIntervalSince(snapshot.date) < 300 {
                ids = snapshot.ids
            } else {
                ids = try await requests.run(key: 0) {
                    var result: [String: String] = [:]
                    var seen = Set<String>()
                    var expected: Int?
                    // Never put an unbounded catalog walk on the first Home row.
                    for _ in 0..<4 {
                        try Task.checkCancellation()
                        let batch = try await page(seen.count, 500)
                        guard batch.total >= seen.count + batch.seasons.count,
                              expected == nil || expected == batch.total,
                              !batch.seasons.isEmpty || batch.total == 0,
                              batch.seasons.count <= 500 else { throw AppError.invalidResponse }
                        expected = batch.total
                        for season in batch.seasons {
                            guard !season.id.isEmpty, !season.seriesID.isEmpty,
                                  seen.insert(season.id).inserted else { throw AppError.invalidResponse }
                            // An ambiguous season must not be subtracted twice.
                            result[season.seriesID] = result[season.seriesID] == nil ? season.id : ""
                        }
                        if seen.count == batch.total { return result }
                    }
                    PlozzLog.networking.error("Specials index exceeded the page budget; retaining server episode totals.")
                    return [:]
                }
                snapshot = (Date(), ids)
            }
            let matches = series.compactMap { ids[$0] }.filter { !$0.isEmpty }.sorted()
            var counts: [String: SeriesEpisodeCounts] = [:]
            for start in stride(from: 0, to: matches.count, by: 50) {
                try Task.checkCancellation()
                let batch = Array(matches[start..<min(start + 50, matches.count)])
                for (season, value) in try await read(batch) {
                    guard batch.contains(season.id), ids[season.seriesID] == season.id,
                          counts.updateValue(value, forKey: season.seriesID) == nil else {
                        throw AppError.invalidResponse
                    }
                }
            }
            try Task.checkCancellation()
            return counts
        } catch let error as AppError where error.deniesLibraryAccess || error.interruptsAccountReads {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            PlozzLog.networking.error("Specials unavailable; retaining server episode totals.")
            return [:]
        }
    }
}
