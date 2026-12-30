import Foundation
import CoreModels

public actor RatingsCache {
    /// Bump this for matching or validation changes that invalidate cached scores, even when
    /// the stored format stays the same.
    static let currentSchemaVersion = 1

    struct Entry: Codable {
        var ratings: [ExternalRating]
        var storedAt: Date
        var version: Int?
    }

    private var entries: [String: Entry] = [:]
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date
    private let diskURL: URL?
    private var didLoadFromDisk = false

    public init(
        ttl: TimeInterval = 60 * 60 * 24 * 7,
        diskURL: URL? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.ttl = ttl
        self.diskURL = diskURL
        self.now = now
    }

    public func ratings(forKey key: String) -> [ExternalRating]? {
        loadFromDiskIfNeeded()
        guard let entry = entries[key] else { return nil }
        if entry.version != Self.currentSchemaVersion {
            entries[key] = nil
            return nil
        }
        if now().timeIntervalSince(entry.storedAt) > ttl {
            entries[key] = nil
            return nil
        }
        return entry.ratings
    }

    public func store(_ ratings: [ExternalRating], forKey key: String) {
        loadFromDiskIfNeeded()
        entries[key] = Entry(
            ratings: ratings,
            storedAt: now(),
            version: Self.currentSchemaVersion
        )
        persistToDisk()
    }

    // MARK: Disk persistence (best-effort)

    private func loadFromDiskIfNeeded() {
        guard !didLoadFromDisk else { return }
        didLoadFromDisk = true
        guard let diskURL, let data = try? Data(contentsOf: diskURL) else { return }
        if let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
        }
    }

    private func persistToDisk() {
        guard let diskURL else { return }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: diskURL, options: .atomic)
    }
}
