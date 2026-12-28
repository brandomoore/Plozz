#if os(iOS) || os(macOS)
import CoreModels
import Foundation

/// A view-friendly, grouped projection of the flat download registry.
///
/// The registry stores one `DownloadedMediaRecord` per item. For a browsable
/// Downloads library we want standalone **movies** as top-level rows and every
/// **show** collapsed into a single row that drills into its seasons/episodes —
/// so a 300-episode grab is one entry to manage, not 300. Grouping keys off the
/// enriched snapshot (`seriesID`/`seriesTitle`/`seasonNumber`) when present and
/// falls back to the durable season `groupID` for records pinned before snapshot
/// enrichment, so legacy downloads still cluster and stay removable as a unit.
public struct DownloadLibrary {
    public var movies: [DownloadedMovie]
    public var shows: [DownloadedShow]

    public init(movies: [DownloadedMovie], shows: [DownloadedShow]) {
        self.movies = movies
        self.shows = shows
    }

    public var isEmpty: Bool { movies.isEmpty && shows.isEmpty }

    /// Top-level entries (movies + shows) ordered by most-recent activity so a
    /// fresh download surfaces at the top.
    public var entries: [DownloadEntry] {
        let movieEntries = movies.map(DownloadEntry.movie)
        let showEntries = shows.map(DownloadEntry.show)
        return (movieEntries + showEntries)
            .sorted { $0.mostRecentActivity > $1.mostRecentActivity }
    }

    public var totalBytes: Int64 {
        movies.reduce(0) { $0 + $1.record.bytesDownloaded }
            + shows.reduce(0) { $0 + $1.totalBytes }
    }
}

public enum DownloadEntry: Identifiable {
    case movie(DownloadedMovie)
    case show(DownloadedShow)

    public var id: String {
        switch self {
        case let .movie(movie): "movie:\(movie.id)"
        case let .show(show): "show:\(show.id)"
        }
    }

    public var mostRecentActivity: Date {
        switch self {
        case let .movie(movie): movie.record.updatedAt
        case let .show(show): show.mostRecentActivity
        }
    }
}

public struct DownloadedMovie: Identifiable {
    public let record: DownloadedMediaRecord
    public var id: String { record.identityKey }
}

public struct DownloadedShow: Identifiable {
    public let id: String
    public let title: String   // l10n:content — downloaded media titles
    public let seasons: [DownloadedSeason]

    public var records: [DownloadedMediaRecord] { seasons.flatMap(\.records) }
    public var episodeCount: Int { records.count }
    public var totalBytes: Int64 { records.reduce(0) { $0 + $1.bytesDownloaded } }
    public var mostRecentActivity: Date {
        records.map(\.updatedAt).max() ?? .distantPast
    }

    public var status: DownloadStatus {
        let records = records
        if !records.isEmpty, records.allSatisfy({ $0.status == .completed }) { return .completed }
        for status in [DownloadStatus.downloading, .preparing, .queued, .failed, .paused] {
            if records.contains(where: { $0.status == status }) { return status }
        }
        return .queued
    }

    public var fractionCompleted: Double? {
        let records = records
        guard !records.isEmpty else { return nil }
        var total = 0.0
        for record in records {
            if record.status == .completed {
                total += 1
            } else if let fraction = record.status == .preparing
                ? record.preparationFraction : record.fractionCompleted {
                total += fraction
            } else {
                return nil
            }
        }
        return total / Double(records.count)
    }

    /// The record whose pinned artwork best represents the show in a row.
    public var artworkRecord: DownloadedMediaRecord? {
        records.first { $0.snapshot.artworkFileName != nil } ?? records.first
    }
}

public struct DownloadedSeason: Identifiable {
    public let id: String
    public let seasonNumber: Int?
    public let title: String   // l10n:content — downloaded media titles
    public let records: [DownloadedMediaRecord]

    public var totalBytes: Int64 { records.reduce(0) { $0 + $1.bytesDownloaded } }
    public var episodeCount: Int { records.count }
}

extension DownloadLibrary {
    /// Groups a flat record list into movies + shows → seasons → episodes.
    public static func make(from records: [DownloadedMediaRecord]) -> DownloadLibrary {
        var movieRecords: [DownloadedMediaRecord] = []
        var episodeRecords: [DownloadedMediaRecord] = []

        for record in records {
            switch record.snapshot.kind {
            case .episode, .series, .season:
                episodeRecords.append(record)
            default:
                movieRecords.append(record)
            }
        }

        let movies = movieRecords
            .sorted { $0.updatedAt > $1.updatedAt }
            .map(DownloadedMovie.init)

        // Group episodes into shows by a stable series key, preserving insertion
        // order so the first-seen title/label wins for the group.
        var showOrder: [String] = []
        var showBuckets: [String: [DownloadedMediaRecord]] = [:]
        for record in episodeRecords {
            let key = seriesKey(for: record)
            if showBuckets[key] == nil {
                showBuckets[key] = []
                showOrder.append(key)
            }
            showBuckets[key]?.append(record)
        }

        let shows = showOrder.compactMap { key -> DownloadedShow? in
            guard let bucket = showBuckets[key], !bucket.isEmpty else { return nil }
            return makeShow(key: key, records: bucket)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }

        return DownloadLibrary(movies: movies, shows: shows)
    }

    private static func seriesKey(for record: DownloadedMediaRecord) -> String {
        if let seriesID = record.snapshot.seriesID, !seriesID.isEmpty {
            return "series:\(seriesID)"
        }
        if let seriesTitle = record.snapshot.seriesTitle,
           !seriesTitle.trimmingCharacters(in: .whitespaces).isEmpty {
            return "seriestitle:\(seriesTitle.lowercased())"
        }
        if let groupID = record.groupID, !groupID.isEmpty {
            return "group:\(groupID)"
        }
        return "single:\(record.identityKey)"
    }

    private static func makeShow(
        key: String,
        records: [DownloadedMediaRecord]
    ) -> DownloadedShow {
        let title = records
            .compactMap { snapshotSeriesTitle($0) }
            .first ?? "Downloaded Episodes"

        // Season key: prefer the snapshot's season number; fall back to the
        // durable season `groupID` so legacy episodes still bucket per season.
        var seasonOrder: [String] = []
        var seasonBuckets: [String: [DownloadedMediaRecord]] = [:]
        for record in records {
            let seasonKey = seasonKey(for: record)
            if seasonBuckets[seasonKey] == nil {
                seasonBuckets[seasonKey] = []
                seasonOrder.append(seasonKey)
            }
            seasonBuckets[seasonKey]?.append(record)
        }

        let seasons = seasonOrder.compactMap { seasonKey -> DownloadedSeason? in
            guard let bucket = seasonBuckets[seasonKey], !bucket.isEmpty else {
                return nil
            }
            return makeSeason(key: seasonKey, records: bucket)
        }
        .sorted { lhs, rhs in
            switch (lhs.seasonNumber, rhs.seasonNumber) {
            case let (l?, r?): return l < r
            case (nil, _?): return false
            case (_?, nil): return true
            case (nil, nil):
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                    == .orderedAscending
            }
        }

        return DownloadedShow(id: key, title: title, seasons: seasons)
    }

    private static func makeSeason(
        key: String,
        records: [DownloadedMediaRecord]
    ) -> DownloadedSeason {
        let seasonNumber = records.compactMap { $0.snapshot.seasonNumber }.first
        let title: String   // l10n:content — downloaded media titles
        if let seasonNumber {
            title = "Season \(seasonNumber)"
        } else {
            title = "Episodes"
        }
        let sorted = records.sorted { lhs, rhs in
            switch (lhs.snapshot.episodeNumber, rhs.snapshot.episodeNumber) {
            case let (l?, r?): return l < r
            case (nil, _?): return false
            case (_?, nil): return true
            case (nil, nil):
                return lhs.snapshot.title.localizedCaseInsensitiveCompare(
                    rhs.snapshot.title
                ) == .orderedAscending
            }
        }
        return DownloadedSeason(
            id: key,
            seasonNumber: seasonNumber,
            title: title,
            records: sorted
        )
    }

    private static func seasonKey(for record: DownloadedMediaRecord) -> String {
        if let seasonNumber = record.snapshot.seasonNumber {
            return "season:\(seasonNumber)"
        }
        if let groupID = record.groupID, !groupID.isEmpty {
            return "group:\(groupID)"
        }
        return "loose"
    }

    private static func snapshotSeriesTitle(
        _ record: DownloadedMediaRecord
    ) -> String? {
        guard let title = record.snapshot.seriesTitle?
            .trimmingCharacters(in: .whitespaces),
            !title.isEmpty else {
            return nil
        }
        return title
    }
}
#endif
