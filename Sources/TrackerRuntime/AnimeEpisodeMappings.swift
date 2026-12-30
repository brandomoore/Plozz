import CoreModels
import CoreNetworking
import Foundation

/// AniBridge v3 episode ranges. A show ID alone cannot distinguish cours.
final class AnimeEpisodeMappings: Sendable {
    private struct Segment: Equatable, Sendable {
        let episodes: ClosedRange<Int>
        let tmdb: String
        let tvdb: String?
        let season: Int
        let offset: Int
        let allowsAbsolute: Bool
    }

    private let shows: [String: [Segment]]
    private struct ListTarget: Sendable {
        let tvdb: String
        let episodes: ClosedRange<Int>
        let namespace: ProviderIDNamespace
        let id: String
    }
    private let listTargets: [String: [ListTarget]]

    init(data: Data) throws {
        guard data.count <= 16_777_216,
              let rows = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let meta = rows["$meta"] as? [String: Any],
              (meta["schema_version"] as? String)?.hasPrefix("3.") == true else {
            throw URLError(.cannotParseResponse)
        }
        var shows: [String: [Segment]] = [:]
        var listTargets: [String: [ListTarget]] = [:]
        var linkedTitles: [(key: String, mal: String, aniDB: String, span: ClosedRange<Int>)] = []
        for (key, value) in rows {
            let aniDB = key.hasPrefix("anidb:") && key.hasSuffix(":R")
            guard aniDB || key.hasPrefix("anilist:") || key.hasPrefix("mal:") else { continue }
            guard let targets = value as? [String: [String: String]] else { continue }
            // Some AniList rows omit TMDb. Only bridge identical numbering
            // when two independent, reciprocal title links agree.
            if key.hasPrefix("anilist:"), !targets.keys.contains(where: { $0.hasPrefix("tmdb_show:") }),
               let mal = targets.keys.first(where: { $0.hasPrefix("mal:") }),
               let db = targets.keys.first(where: { $0.hasPrefix("anidb:") && $0.hasSuffix(":R") }),
               let links = targets[mal], links.count == 1, let (from, to) = links.first,
               from == to, let span = Self.range(from), targets[db] == links,
               (rows[mal] as? Targets)?[key] == links, (rows[db] as? Targets)?[key] == links,
               targets.keys.filter({ $0.hasPrefix("mal:") || $0.hasPrefix("anidb:") }).count == 2 {
                linkedTitles.append((key, mal, db, span))
                continue
            }
            let tvdb = Set(targets.keys.filter { $0.hasPrefix("tvdb_show:") }.compactMap {
                $0.split(separator: ":").dropFirst().first.map(String.init)
            })
            // Display aliases may translate offsets. A write needs two independent
            // reciprocal first-season links agreeing on the original list number.
            if !aniDB, tvdb.count == 1, let tv = tvdb.first,
               let id = Int(key.dropFirst(key.hasPrefix("mal:") ? 4 : 8)), id > 0,
               let tvSpan = Self.directSpan(key, "tvdb_show:\(tv):s1", targets, rows) {
                let firstSeasons = targets.keys.filter { $0.hasPrefix("tmdb_show:") && $0.hasSuffix(":s1") }
                if firstSeasons.count == 1, let name = firstSeasons.first,
                   let show = Int(name.dropFirst(10).dropLast(3)), show > 0,
                   let tmdbSpan = Self.directSpan(key, name, targets, rows) {
                    listTargets[String(show), default: []].append(.init(
                        tvdb: tv, episodes: 1...min(tvSpan.upperBound, tmdbSpan.upperBound),
                        namespace: key.hasPrefix("mal:") ? .seriesMal : .seriesAniList, id: String(id)
                    ))
                }
            }
            if let specials = Self.specials(for: key, targets: targets, rows: rows) {
                shows[key] = [specials]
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
                    let allowsAbsolute = aniDB && season > 1 && destination.lowerBound == 1
                        && source.lowerBound > destination.upperBound
                        && reverse.keys.filter { $0.hasPrefix("anidb:") } == [key]
                        && reverse[key]?.count == 1
                    shows[key, default: []].append(Segment(
                        episodes: source, tmdb: String(show), tvdb: tvdb.count == 1 ? tvdb.first : nil,
                        season: season, offset: destination.lowerBound - source.lowerBound,
                        allowsAbsolute: allowsAbsolute
                    ))
                }
            }
            // A combined and a split season can both be reciprocal. Prefer a
            // split only when TVDB independently confirms the exact same span.
            if !aniDB, tvdb.count == 1, let tv = tvdb.first, let candidates = shows[key], candidates.count > 1 {
                let confirmed = candidates.filter { segment in
                    let name = "tvdb_show:\(tv):s\(segment.season)"
                    guard let links = targets[name], let reverse = rows[name] as? Targets else { return false }
                    return links.contains { from, to in
                        guard reverse[key]?[to] == from, Self.range(from) == segment.episodes,
                              let destination = Self.range(to) else { return false }
                        return destination.count == segment.episodes.count &&
                            destination.lowerBound == segment.episodes.lowerBound + segment.offset
                    }
                }
                shows[key] = candidates.filter { candidate in
                    !confirmed.contains { other in
                        other.tmdb == candidate.tmdb && other.episodes == candidate.episodes &&
                            other.season != candidate.season
                    }
                }
            }
        }
        // AniBridge v3 omits these TMDb seasons entirely. Only supplement
        // verified season pairs (https://www.themoviedb.org/tv/46261/seasons)
        // while the upstream season is absent and both TVDB directions agree.
        for (season, length) in [(2, 48), (3, 54), (4, 25)] where rows["tmdb_show:46261:s\(season)"] == nil {
            let tv = "tvdb_show:114801:s\(season)"
            let span = "1-\(length)"
            guard let reverse = rows[tv] as? Targets else { continue }
            for key in ["anilist:6702", "mal:6702", "anidb:6662:R"] {
                guard let from = reverse[key]?[span], (rows[key] as? Targets)?[tv]?[from] == span,
                      let source = Self.range(from), source.count == length,
                      let segments = shows[key], segments.contains(where: {
                          $0.tmdb == "46261" && $0.tvdb == "114801" && $0.season == 1 && $0.episodes == 1...48
                      }), !segments.contains(where: { $0.episodes.overlaps(source) }) else { continue }
                shows[key, default: []].append(Segment(episodes: source, tmdb: "46261", tvdb: "114801",
                                                       season: season, offset: 1 - source.lowerBound, allowsAbsolute: false))
            }
        }
        for link in linkedTitles {
            guard let mal = shows[link.mal], mal.count == 1, let segment = mal.first,
                  segment.episodes == link.span, segment.season > 0, shows[link.aniDB] == mal else { continue }
            shows[link.key] = mal
        }
        guard !shows.isEmpty else { throw URLError(.cannotParseResponse) }
        self.shows = shows
        self.listTargets = listTargets
    }

    private typealias Targets = [String: [String: String]]

    private static func directSpan(_ source: String, _ target: String, _ links: Targets,
                                   _ rows: [String: Any]) -> ClosedRange<Int>? {
        guard let ranges = links[target], ranges.count == 1, let (from, to) = ranges.first,
              from == to, let span = range(from), span.lowerBound == 1,
              let reverse = rows[target] as? Targets, reverse[source] == ranges else { return nil }
        let prefix = source.hasPrefix("mal:") ? "mal:" : "anilist:"
        guard reverse.keys.filter({ $0.hasPrefix(prefix) }).count == 1 else { return nil }
        return span
    }

    func listItem(_ item: MediaItem, for namespace: ProviderIDNamespace) -> MediaItem {
        guard item.seasonNumber == 1, item.episodeOrdering != .absolute,
              case .episode(let number) = AnimeListPlay(item),
              let tmdb = item.providerIDs.providerID(.seriesTmdb),
              let tvdb = item.providerIDs.providerID(.seriesTvdb),
              let candidates = listTargets[tmdb]?.filter({ $0.namespace == namespace }),
              candidates.count == 1, let target = candidates.first,
              target.tvdb == tvdb, target.episodes.contains(number) else { return item }
        for (key, value) in item.providerIDs {
            let field = [key: value]
            guard field.providerID(.seriesTmdb).map({ $0 == tmdb }) ?? true,
                  field.providerID(.seriesTvdb).map({ $0 == tvdb }) ?? true,
                  ![.seriesAniList, .seriesMal, .seriesAniDB, .aniList, .myAnimeList, .aniDB].contains(where: {
                      field.providerID($0) != nil
                  }), key.lowercased() != "kitsu" else { return item }
        }
        var mapped = item
        mapped.providerIDs[namespace.canonicalKey] = target.id
        return mapped
    }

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
              let bridge = tv[special], let reverse = rows[special] as? Targets,
              let source = range(from), let middle = range(via), source.count == middle.count,
              let anchors = targets[special], !anchors.isEmpty else { return nil }
        // AniList can split a two-episode finale into separate list entries.
        let spans = bridge.compactMap { a, b -> Int? in
            guard reverse[regular]?[b] == a, let start = range(a), let end = range(b),
                  start.count == end.count, start.contains(middle.lowerBound),
                  start.contains(middle.upperBound) else { return nil }
            return end.lowerBound - start.lowerBound + middle.lowerBound - source.lowerBound
        }
        guard spans.count == 1, let offset = spans.first else { return nil }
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

    func listRanges(for snapshot: TrackerHistorySnapshot) throws -> [TrackerWatchHistory.AnimeRange] {
        let source = snapshot.trackerID
        guard source == "anilist" || source == "myanimelist" else { return [] }
        let prefix = source == "anilist" ? "anilist:" : "mal:"
        var result: [TrackerWatchHistory.AnimeRange] = []
        for record in snapshot.observations {
            guard record.kind == .series, case .animeList(let progress) = record.fact,
                  let watched = progress.episodesWatched, watched > 0 else { continue }
            let ids = record.identities.compactMap { identity -> String? in
                guard case .external(source, let id) = identity else { return nil }
                return id
            }
            guard ids.count == 1, let id = ids.first, let segments = shows[prefix + id] else { continue }
            for segment in segments where segment.episodes.lowerBound <= watched {
                guard !segments.contains(where: {
                    $0.episodes.overlaps(segment.episodes) &&
                        ($0.tmdb != segment.tmdb || $0.season != segment.season || $0.offset != segment.offset)
                }) else { continue }
                var parents: [MediaIdentity] = [.external(source: "tmdb", value: segment.tmdb)]
                if let tvdb = segment.tvdb { parents.append(.external(source: "tvdb", value: tvdb)) }
                let hint = try TrackerHistoryObservation(recordID: record.recordID, kind: .series,
                                                         identities: parents, fact: record.fact)
                let first = segment.episodes.lowerBound + segment.offset
                let last = min(watched, segment.episodes.upperBound) + segment.offset
                let namespace: ProviderIDNamespace = source == "anilist" ? .seriesAniList : .seriesMal
                let target = listTargets[segment.tmdb]?.first {
                    $0.namespace == namespace && $0.id == id && $0.tvdb == segment.tvdb
                }
                let aired = segment.season == 1 && segment.offset == 0 && first == 1
                    ? target.map { 1...min(last, $0.episodes.upperBound) } : nil
                result.append(.init(trackerID: source, tmdb: segment.tmdb, season: segment.season,
                                    episodes: first...last, airedEpisodes: aired, hint: hint))
            }
        }
        return result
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
              let matches = shows["anidb:\(id):R"]?.filter({ $0.episodes.contains(episode) }),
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

    func listItem(_ item: MediaItem, for namespace: ProviderIDNamespace) async -> MediaItem {
        guard item.kind == .episode, item.seasonNumber == 1, AnimeListPlay(item) != nil,
              AnimeMappedIDs(tracking: item) == nil,
              item.providerIDs.providerID(.seriesTmdb) != nil, item.providerIDs.providerID(.seriesTvdb) != nil,
              let mappings = await mappings() else { return item }
        return mappings.listItem(item, for: namespace)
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
