import CoreModels
import Foundation

public struct RelatedTitlesRecord: Codable, Sendable, Equatable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var seedKey: String
    public var titles: [RelatedTitle]
    public var refreshedAt: Date

    public init(
        seedKey: String,
        titles: [RelatedTitle],
        refreshedAt: Date,
        schemaVersion: Int = RelatedTitlesRecord.currentSchemaVersion
    ) {
        self.seedKey = seedKey
        self.titles = titles
        self.refreshedAt = refreshedAt
        self.schemaVersion = schemaVersion
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, seedKey, titles, refreshedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seedKey = try c.decode(String.self, forKey: .seedKey)
        titles = (try? c.decode([RelatedTitle].self, forKey: .titles)) ?? []
        refreshedAt = (try? c.decode(Date.self, forKey: .refreshedAt)) ?? .distantPast
        schemaVersion = (try? c.decode(Int.self, forKey: .schemaVersion)) ?? 0
    }

    public func isRefreshDue(now: Date) -> Bool {
        guard schemaVersion >= Self.currentSchemaVersion else { return true }
        let ttl: TimeInterval = titles.isEmpty ? 86_400 : 604_800
        return now.timeIntervalSince(refreshedAt) >= ttl
    }
}

/// Only public recommendations belong in this shared store. Library matches are specific to the
/// viewer's profile.
public actor RelatedTitlesStore {
    public static let shared = RelatedTitlesStore()

    private var records: [String: RelatedTitlesRecord] = [:]
    private let directory: URL?
    private let fileURL: URL?
    private let maxRecords: Int
    private var loaded = false

    private static let fileName = "plozz-related-titles-v1.json"
    private static let filePrefix = "plozz-related-titles"

    public init(
        directory: URL? = RelatedTitlesStore.defaultDirectory(),
        maxRecords: Int = 2000
    ) {
        self.directory = directory
        self.fileURL = directory?.appendingPathComponent(Self.fileName)
        self.maxRecords = max(1, maxRecords)
    }

    public func record(for key: String) -> RelatedTitlesRecord? {
        loadIfNeeded()
        return records[key]
    }

    public func store(_ record: RelatedTitlesRecord) {
        loadIfNeeded()
        records[record.seedKey] = record
        evictIfNeeded()
        persist()
    }

    public func clear() {
        loadIfNeeded()
        records = [:]
        persist()
    }

    private func evictIfNeeded() {
        guard records.count > maxRecords else { return }
        let sorted = records.values.sorted { $0.refreshedAt < $1.refreshedAt }
        for record in sorted.prefix(records.count - maxRecords) {
            records[record.seedKey] = nil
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
              let decoded = try? JSONDecoder().decode([String: RelatedTitlesRecord].self, from: data)
        else { return }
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
