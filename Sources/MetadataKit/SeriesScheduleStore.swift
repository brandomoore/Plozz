import Foundation
import CoreModels

public struct SeriesScheduleRecord: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 15

    public var schemaVersion: Int

    public var seriesKey: String
    public var upcomingEpisode: UpcomingEpisode?
    public var upcomingEpisodes: [UpcomingEpisode]
    public var cadence: AirCadence?
    public var seriesEnded: Bool
    public var refreshedAt: Date
    public var refreshDueAt: Date

    public init(
        seriesKey: String,
        upcomingEpisode: UpcomingEpisode?,
        upcomingEpisodes: [UpcomingEpisode] = [],
        cadence: AirCadence? = nil,
        seriesEnded: Bool = false,
        refreshedAt: Date,
        refreshDueAt: Date,
        schemaVersion: Int = SeriesScheduleRecord.currentSchemaVersion
    ) {
        self.schemaVersion = schemaVersion
        self.seriesKey = seriesKey
        self.upcomingEpisode = upcomingEpisode
        self.upcomingEpisodes = upcomingEpisodes
        self.cadence = cadence
        self.seriesEnded = seriesEnded
        self.refreshedAt = refreshedAt
        self.refreshDueAt = refreshDueAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        seriesKey = try c.decode(String.self, forKey: .seriesKey)
        upcomingEpisode = try c.decodeIfPresent(UpcomingEpisode.self, forKey: .upcomingEpisode)
        upcomingEpisodes = try c.decodeIfPresent([UpcomingEpisode].self, forKey: .upcomingEpisodes) ?? []
        cadence = try c.decodeIfPresent(AirCadence.self, forKey: .cadence)
        seriesEnded = try c.decodeIfPresent(Bool.self, forKey: .seriesEnded) ?? false
        refreshedAt = try c.decode(Date.self, forKey: .refreshedAt)
        refreshDueAt = try c.decode(Date.self, forKey: .refreshDueAt)
    }

    public func isRefreshDue(now: Date = Date()) -> Bool {
        schemaVersion < Self.currentSchemaVersion || refreshDueAt <= now
    }
}

public enum SeriesScheduleTTLPolicy {
    public static let positiveMax: TimeInterval = 6 * 60 * 60
    public static let postAirRefresh: TimeInterval = 6 * 60 * 60
    public static let negativeContinuing: TimeInterval = 3 * 24 * 60 * 60
    public static let negativeEnded: TimeInterval = 30 * 24 * 60 * 60

    public static func refreshDue(
        upcomingEpisode: UpcomingEpisode?,
        seriesEnded: Bool,
        refreshedAt: Date
    ) -> Date {
        guard let upcoming = upcomingEpisode else {
            return refreshedAt.addingTimeInterval(seriesEnded ? negativeEnded : negativeContinuing)
        }
        let cap = refreshedAt.addingTimeInterval(positiveMax)
        let afterAir = upcoming.airDate.addingTimeInterval(postAirRefresh)
        return min(cap, afterAir)
    }
}

public actor SeriesScheduleStore {
    public static let shared = SeriesScheduleStore()

    private var records: [String: SeriesScheduleRecord] = [:]
    private var catalogKeys: [String: String]?
    private let directory: URL?
    private let fileURL: URL?
    private let maxRecords: Int
    private var loaded = false

    private static let fileName = "plozz-series-schedule-v1.json"
    private static let filePrefix = "plozz-series-schedule"

    public init(
        directory: URL? = SeriesScheduleStore.defaultDirectory(),
        maxRecords: Int = 4000
    ) {
        self.directory = directory
        self.fileURL = directory?.appendingPathComponent(Self.fileName)
        self.maxRecords = max(1, maxRecords)
    }

    public func record(for key: String) -> SeriesScheduleRecord? {
        loadIfNeeded()
        return records[key]
    }

    /// Remux supplies only an IMDb ID, so a series can match an existing multi-ID record
    /// without matching its full key.
    func catalogRecord(for query: MetadataQuery) -> SeriesScheduleRecord? {
        loadIfNeeded()
        let key = query.enrichmentCacheKey
        guard query.kind == .series, query.providerIDs.providerID(.imdb) != nil else { return records[key] }
        if catalogKeys == nil {
            var index: [String: String] = [:]
            for record in records.values {
                let parts = record.seriesKey.split(separator: "|")
                guard parts.count >= 4, parts[1] == MediaItemKind.series.rawValue,
                      parts[3].hasPrefix("imdb:") else { continue }
                let alias = parts.prefix(4).joined(separator: "|")
                if let previous = index[alias], let old = records[previous], old.refreshedAt >= record.refreshedAt { continue }
                index[alias] = record.seriesKey
            }
            catalogKeys = index
        }
        return records[catalogKeys?[key] ?? key]
    }

    public func allRecords() -> [SeriesScheduleRecord] {
        loadIfNeeded()
        return Array(records.values)
    }

    public func store(_ record: SeriesScheduleRecord) {
        loadIfNeeded()
        records[record.seriesKey] = record
        catalogKeys = nil
        evictIfNeeded()
        persist()
    }

    public func clear() {
        loadIfNeeded()
        records = [:]
        catalogKeys = nil
        persist()
    }

    private func evictIfNeeded() {
        guard records.count > maxRecords else { return }
        let sorted = records.values.sorted { $0.refreshedAt < $1.refreshedAt }
        for record in sorted.prefix(records.count - maxRecords) {
            records[record.seriesKey] = nil
        }
    }

    private func loadIfNeeded() {
        if loaded { return }
        loaded = true
        guard let directory, let fileURL else { return }
        if let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent != Self.fileName
                && file.lastPathComponent.hasPrefix(Self.filePrefix)
                && file.pathExtension == "json" {
                try? FileManager.default.removeItem(at: file)
            }
        }
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: SeriesScheduleRecord].self, from: data) else {
            return
        }
        records = decoded
    }

    private func persist() {
        guard let fileURL else { return }
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
    }
}
