import CoreModels
import CoreNetworking
import Foundation

/// AniBridge v3 regular AniDB episodes. A show ID alone cannot distinguish cours.
final class AnimeEpisodeMappings: Sendable {
    private struct Segment: Sendable {
        let episodes: ClosedRange<Int>
        let tmdb: String
        let tvdb: String?
        let season: Int
        let offset: Int
        let allowsAbsolute: Bool
    }

    private let shows: [String: [Segment]]

    init(data: Data) throws {
        guard data.count <= 16_777_216,
              let rows = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = rows["$meta"] as? [String: Any],
              (meta["schema_version"] as? String)?.hasPrefix("3.") == true else {
            throw URLError(.cannotParseResponse)
        }
        var shows: [String: [Segment]] = [:]
        for (key, value) in rows where key.hasPrefix("anidb:") && key.hasSuffix(":R") {
            let id = String(key.dropFirst(6).dropLast(2))
            guard let targets = value as? [String: [String: String]] else { continue }
            let tvdb = Set(targets.keys.filter { $0.hasPrefix("tvdb_show:") }.compactMap {
                $0.split(separator: ":").dropFirst().first.map(String.init)
            })
            if let specials = Self.specials(for: key, targets: targets, rows: rows) {
                shows[id] = [specials]
                continue
            }
            for (name, ranges) in targets where name.hasPrefix("tmdb_show:") {
                let parts = name.split(separator: ":")
                guard parts.count == 3, let show = Int(parts[1]), show > 0,
                      parts[2].first == "s", let season = Int(parts[2].dropFirst()), season > 0,
                      let reverse = rows[name] as? [String: [String: String]] else { continue }
                for (from, to) in ranges {
                    guard let source = Self.range(from), let destination = Self.range(to),
                          source.count == destination.count, reverse[key]?[to] == from else { continue }
                    // Some servers keep absolute numbers within the TMDb season.
                    // Only offer both when the two number spaces cannot overlap.
                    let allowsAbsolute = season > 1 && destination.lowerBound == 1
                        && source.lowerBound > destination.upperBound
                        && reverse.keys.filter { $0.hasPrefix("anidb:") } == [key]
                        && reverse[key]?.count == 1
                    shows[id, default: []].append(Segment(
                        episodes: source, tmdb: String(show), tvdb: tvdb.count == 1 ? tvdb.first : nil,
                        season: season, offset: destination.lowerBound - source.lowerBound,
                        allowsAbsolute: allowsAbsolute
                    ))
                }
            }
        }
        guard !shows.isEmpty else { throw URLError(.cannotParseResponse) }
        self.shows = shows
    }

    private typealias Targets = [String: [String: String]]

    // A finale may be regular on TVDB but a special on TMDb. Require a
    // direct anchor and the same one-to-one range in both directions via TVDB.
    private static func specials(for key: String, targets: Targets, rows: [String: Any]) -> Segment? {
        let tmdb = targets.keys.filter { $0.hasPrefix("tmdb_show:") }
        let tvdb = targets.keys.filter { $0.hasPrefix("tvdb_show:") }
        guard tmdb.count == 1, let special = tmdb.first, special.hasSuffix(":s0"),
              tvdb.count == 1, let regular = tvdb.first, !regular.hasSuffix(":s0"),
              let tmdbID = Int(special.dropFirst("tmdb_show:".count).dropLast(3)), tmdbID > 0,
              let tvdbID = regular.split(separator: ":").dropFirst().first.flatMap({ Int($0) }), tvdbID > 0,
              let links = targets[regular], links.count == 1, let (from, via) = links.first,
              let tv = rows[regular] as? Targets, tv[key]?[via] == from,
              let to = tv[special]?[via], let reverse = rows[special] as? Targets,
              reverse[regular]?[to] == via,
              let source = range(from), let middle = range(via), let destination = range(to),
              source.count == middle.count, source.count == destination.count,
              let anchors = targets[special], !anchors.isEmpty else { return nil }
        let offset = destination.lowerBound - source.lowerBound
        for (a, b) in anchors {
            guard reverse[key]?[b] == a, let start = range(a), let end = range(b),
                  source.contains(start.lowerBound), source.contains(start.upperBound),
                  start.count == end.count, start.lowerBound + offset == end.lowerBound else { return nil }
        }
        return Segment(episodes: source, tmdb: String(tmdbID), tvdb: String(tvdbID),
                       season: 0, offset: offset, allowsAbsolute: false)
    }

    private static func range(_ text: String) -> ClosedRange<Int>? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let first = Int(parts[0]), first > 0,
              let last = Int(parts[parts.count - 1]), last >= first, last <= 100_000 else { return nil }
        return first...last
    }

    func alias(for watch: TrackerHistoryObservation) throws -> TrackerWatchHistory.AnimeAlias? {
        guard watch.recordID.hasPrefix("anime/"), case .watched = watch.fact,
              watch.season == 1, let episode = watch.episode else { return nil }
        let parents = watch.seriesIdentities
        let ids = parents.compactMap { identity -> String? in
            if case .external("anidb", let value) = identity { return value }
            return nil
        }
        guard ids.count == 1, let id = ids.first,
              let matches = shows[id]?.filter({ $0.episodes.contains(episode) }),
              matches.count == 1, let match = matches.first else { return nil }
        let number = episode + match.offset
        var mapped: [MediaIdentity] = [.external(source: "tmdb", value: match.tmdb)]
        if let tvdb = match.tvdb { mapped.append(.external(source: "tvdb", value: tvdb)) }
        guard !MediaItemIdentity.externalIdentitiesConflict(parents, mapped),
              match.season != watch.season || number != episode || !parents.contains(mapped[0]) else { return nil }
        // Simkl's IMDb ID may identify the cour, not the combined show.
        func record(_ n: Int) throws -> TrackerHistoryObservation {
            let suffix = ":s\(match.season)e\(n)"
            var identities: [MediaIdentity] = [.external(source: "series-tmdb" + suffix, value: match.tmdb)]
            for case let .external("tvdb", value) in Set(parents + mapped) {
                identities.append(.external(source: "series-tvdb" + suffix, value: value))
            }
            return try TrackerHistoryObservation(recordID: watch.recordID, kind: .episode, identities: identities,
                                                 season: match.season, episode: n, episodeOrdering: .tmdb,
                                                 requiresExactEpisodeIdentity: true, fact: watch.fact)
        }
        return try .init(relative: record(number), absolute: match.allowsAbsolute ? record(episode) : nil)
    }
}

/// Fetch the public catalogue once, without sending any watch or account data.
actor AnimeEpisodeMappingStore {
    static let shared = AnimeEpisodeMappingStore()
    private let source = URL(string: "https://github.com/anibridge/anibridge-mappings/releases/download/v3/mappings.min.json")!
    private let file: URL
    private var cached: AnimeEpisodeMappings?
    private var nextRefresh = Date.distantPast
    private var refresh: Task<AnimeEpisodeMappings?, Never>?

    init(file: URL = URL.cachesDirectory.appendingPathComponent("anime-episodes-v3.json")) {
        self.file = file
    }

    func cachedMappings() -> AnimeEpisodeMappings? {
        guard cached == nil, nextRefresh == .distantPast,
              FileManager.default.fileExists(atPath: file.path) else { return cached }
        do {
            cached = try AnimeEpisodeMappings(data: Data(contentsOf: file))
            if let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                nextRefresh = modified.addingTimeInterval(604_800)
            }
        } catch { PlozzLog.app.error("Could not load cached anime episode mappings") }
        return cached
    }

    func mappings() async -> AnimeEpisodeMappings? {
        if let refresh { return await refresh.value }
        _ = cachedMappings()
        guard Date() >= nextRefresh else { return cached }
        let task = Task { await load() }
        refresh = task
        defer { refresh = nil }
        return await task.value
    }

    private func load() async -> AnimeEpisodeMappings? {
        nextRefresh = Date().addingTimeInterval(3600)
        do {
            let (data, response) = try await OfflineNetworkSession.shared.data(for: URLRequest(url: source, timeoutInterval: 30))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            cached = try AnimeEpisodeMappings(data: data)
            nextRefresh = Date().addingTimeInterval(604_800)
            try data.write(to: file, options: .atomic)
        } catch {
            PlozzLog.app.error("Could not refresh anime episode mappings")
        }
        return cached
    }
}
