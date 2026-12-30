import Foundation
import CoreModels
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct AnimeMappedIDs: Sendable, Equatable, Hashable, Codable {
    public var anidb: Int?
    public var mal: Int?
    public var anilist: Int?
    public var kitsu: Int?

    public init(anidb: Int? = nil, mal: Int? = nil, anilist: Int? = nil, kitsu: Int? = nil) {
        self.anidb = anidb
        self.mal = mal
        self.anilist = anilist
        self.kitsu = kitsu
    }

    public var isEmpty: Bool { anidb == nil && mal == nil && anilist == nil && kitsu == nil }
    public var hasMALAndAniList: Bool { mal != nil && anilist != nil }

    package init?(tracking item: MediaItem) {
        self.init()
        for (key, raw) in item.providerIDs {
            let field: WritableKeyPath<Self, Int?>
            let source = [key: raw]
            if source.providerID(.aniList) != nil || (item.kind == .episode && source.providerID(.seriesAniList) != nil) {
                field = \.anilist
            } else if source.providerID(.myAnimeList) != nil || (item.kind == .episode && source.providerID(.seriesMal) != nil) {
                field = \.mal
            } else if source.providerID(.aniDB) != nil || (item.kind == .episode && source.providerID(.seriesAniDB) != nil) {
                field = \.anidb
            } else if key.lowercased() == "kitsu" {
                field = \.kitsu
            } else { continue }
            guard let id = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)), id > 0,
                  self[keyPath: field].map({ $0 == id }) ?? true else { return nil }
            self[keyPath: field] = id
        }
        if isEmpty { return nil }
    }
}

public actor AnimeIDMapper {
    public static let shared = AnimeIDMapper()

    private let http: HTTPClient
    private let baseURL: URL
    private var cache: [String: AnimeMappedIDs]
    private let cacheURL: URL?

    public init(
        http: HTTPClient = URLSessionHTTPClient(),
        baseURL: URL = URL(string: "https://arm.haglund.dev")!
    ) {
        self.http = http
        self.baseURL = baseURL
        self.cacheURL = Self.makeCacheURL()
        self.cache = Self.loadCache(from: cacheURL)
    }

    public func enrich(_ ids: AnimeMappedIDs) async -> AnimeMappedIDs {
        if ids.hasMALAndAniList { return ids }
        guard let (source, id) = preferredSource(ids) else { return ids }

        let key = "\(source):\(id)"
        if let cached = cache[key] { return merge(ids, cached) }

        let resolved = await fetch(source: source, id: id)
        if let mapped = resolved.ids {
            cache[key] = mapped
            persist()
        } else if resolved.definitive {
            cache[key] = ids
            persist()
        }
        return merge(ids, resolved.ids ?? AnimeMappedIDs())
    }

    // MARK: - Source selection

    private func preferredSource(_ ids: AnimeMappedIDs) -> (String, Int)? {
        if let v = ids.anilist { return ("anilist", v) }
        if let v = ids.mal { return ("myanimelist", v) }
        if let v = ids.anidb { return ("anidb", v) }
        if let v = ids.kitsu { return ("kitsu", v) }
        return nil
    }

    private func merge(_ base: AnimeMappedIDs, _ extra: AnimeMappedIDs) -> AnimeMappedIDs {
        AnimeMappedIDs(
            anidb: base.anidb ?? extra.anidb,
            mal: base.mal ?? extra.mal,
            anilist: base.anilist ?? extra.anilist,
            kitsu: base.kitsu ?? extra.kitsu
        )
    }

    // MARK: - Network

    private struct ARMRecord: Decodable {
        let anidb: Int?
        let anilist: Int?
        let myanimelist: Int?
        let kitsu: Int?
    }

    private func fetch(source: String, id: Int) async -> (ids: AnimeMappedIDs?, definitive: Bool) {
        let endpoint = Endpoint(
            method: .get,
            path: "/api/v2/ids",
            queryItems: [
                URLQueryItem(name: "source", value: source),
                URLQueryItem(name: "id", value: String(id))
            ]
        )
        do {
            let rec = try await http.decode(ARMRecord.self, from: endpoint, baseURL: baseURL, decoder: JSONDecoder())
            return (AnimeMappedIDs(anidb: rec.anidb, mal: rec.myanimelist, anilist: rec.anilist, kitsu: rec.kitsu), true)
        } catch AppError.notFound {
            return (nil, true)
        } catch {
            PlozzLog.networking.debug("AnimeIDMapper lookup failed (non-fatal) for \(source):\(id)")
            return (nil, false)
        }
    }

    // MARK: - Persistence (tiny: a few ints per anime ever played)

    private func persist() {
        guard let cacheURL else { return }
        guard let data = try? JSONEncoder().encode(cache) else { return }
        try? data.write(to: cacheURL, options: .atomic)
    }

    private static func makeCacheURL() -> URL? {
        let fm = FileManager.default
        guard let dir = try? fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true) else {
            return nil
        }
        return dir.appendingPathComponent("plozz-anime-id-map.json")
    }

    private static func loadCache(from url: URL?) -> [String: AnimeMappedIDs] {
        guard let url, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: AnimeMappedIDs].self, from: data) else {
            return [:]
        }
        return decoded
    }
}
