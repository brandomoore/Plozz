import CoreNetworking
import CoreModels
import Foundation

public actor AnimeIDBridgeStore {
    public static let defaultSourceURL = URL(
        string: "https://raw.githubusercontent.com/Fribb/anime-lists/master/anime-list-mini.json"
    )!

    private static let refreshInterval: TimeInterval = 60 * 60 * 24 * 7

    private struct Cache: Codable {
        static let currentVersion = 1
        var version: Int
        var fetchedAt: Date
        var mappings: [AnimeIDMapping]
    }

    private struct SourceRow: Decodable {
        let aniDB: String?
        let aniList: String?
        let mal: String?
        let tmdb: String?
        let tvdb: String?
        let imdb: String?

        private enum CodingKeys: String, CodingKey {
            case anidb_id, anilist_id, mal_id, themoviedb_id, tvdb_id, imdb_id
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            aniDB = Self.string(container, .anidb_id)
            aniList = Self.string(container, .anilist_id)
            mal = Self.string(container, .mal_id)
            tmdb = Self.string(container, .themoviedb_id)
            tvdb = Self.string(container, .tvdb_id)
            imdb = Self.string(container, .imdb_id)
        }

        private static func string(
            _ container: KeyedDecodingContainer<CodingKeys>,
            _ key: CodingKeys
        ) -> String? {
            if let value = try? container.decodeIfPresent(Int.self, forKey: key) {
                return String(value)
            }
            if let value = try? container.decodeIfPresent(String.self, forKey: key) {
                return normalized(value)
            }
            if let values = try? container.decodeIfPresent([String].self, forKey: key) {
                guard values.count == 1 else { return nil }
                return normalized(values[0])
            }
            if let value = try? container.decodeIfPresent(
                [String: Int].self,
                forKey: key
            ) {
                guard value.count == 1, let first = value.values.first else {
                    return nil
                }
                return String(first)
            }
            return nil
        }

        private static func normalized(_ value: String) -> String? {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.lowercased() != "unknown" else {
                return nil
            }
            return trimmed
        }

        var mapping: AnimeIDMapping? {
            let value = AnimeIDMapping(
                aniDB: aniDB,
                aniList: aniList,
                myAnimeList: mal,
                tmdb: tmdb,
                tvdb: tvdb,
                imdb: imdb
            )
            return value.identities.count > 1 ? value : nil
        }
    }

    private let fileURL: URL?
    private let fetch: @Sendable (URL) async throws -> Data
    private let sourceURL: URL
    private var loaded: AnimeIDBridge?

    public init(
        directoryURL: URL?,
        sourceURL: URL = AnimeIDBridgeStore.defaultSourceURL,
        fetch: @escaping @Sendable (URL) async throws -> Data = { url in
            try await OfflineNetworkSession.shared.data(from: url).0
        }
    ) {
        fileURL = directoryURL?
            .appendingPathComponent("anime-id-bridge-v1.json")
        self.sourceURL = sourceURL
        self.fetch = fetch
    }

    public func bridge() -> AnimeIDBridge {
        if let loaded { return loaded }
        let value = loadFromDisk().map { AnimeIDBridge(mappings: $0.mappings) }
            ?? .empty
        loaded = value
        return value
    }

    @discardableResult
    public func refreshIfNeeded(now: Date = Date()) async -> AnimeIDBridge {
        let cached = loadFromDisk()
        if let cached,
           now.timeIntervalSince(cached.fetchedAt) < Self.refreshInterval {
            let value = AnimeIDBridge(mappings: cached.mappings)
            loaded = value
            return value
        }
        guard let data = try? await fetch(sourceURL),
              let rows = try? JSONDecoder().decode([SourceRow].self, from: data)
        else {
            let value = cached.map { AnimeIDBridge(mappings: $0.mappings) } ?? .empty
            loaded = value
            return value
        }
        let mappings = rows.compactMap(\.mapping)
        guard !mappings.isEmpty else {
            let value = cached.map { AnimeIDBridge(mappings: $0.mappings) } ?? .empty
            loaded = value
            return value
        }
        save(Cache(
            version: Cache.currentVersion,
            fetchedAt: now,
            mappings: mappings
        ))
        let value = AnimeIDBridge(mappings: mappings)
        loaded = value
        return value
    }

    private func loadFromDisk() -> Cache? {
        guard let fileURL,
              let data = try? Data(contentsOf: fileURL, options: [.mappedIfSafe]),
              let cache = try? JSONDecoder().decode(Cache.self, from: data),
              cache.version == Cache.currentVersion else { return nil }
        return cache
    }

    private func save(_ cache: Cache) {
        guard let fileURL, let data = try? JSONEncoder().encode(cache) else {
            return
        }
        try? FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try? data.write(to: fileURL, options: [.atomic])
    }
}
