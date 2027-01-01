import Foundation
import SQLite3
import CoreModels
import CoreNetworking
import MetadataKit

final class LocalMetadataPresence {
    var cached: Bool?
    init(_ cached: Bool? = nil) { self.cached = cached }
}

struct CatalogReadQueries {
    /// Older SQLite runtimes limit a statement to 999 bound variables, and a folder can supply
    /// thousands of IDs.
    private static let browseHydrationBatchSize = 200

    let connection: CatalogConnection
    let normalizedMetadataReady: Bool
    let metadataConfig: MetadataEnrichmentConfig
    let localMetadataPresence: LocalMetadataPresence

    private var db: OpaquePointer? { connection.db }

    private var castColumn: String {
        connection.hasColumn(table: "enrichment", column: "cast_json") ? "cast_json" : "NULL"
    }

    private var joinedCastColumn: String {
        castColumn == "cast_json" ? "e.cast_json" : "NULL"
    }

    private var enrichmentRepo: EnrichmentRepository { EnrichmentRepository(connection: connection) }

    // MARK: - Read path (build MediaItems)

    func isEmpty() -> Bool { count(where: nil) == 0 }

    func libraryCounts() -> (movies: Int, tvSeries: Int, animeSeries: Int) {
        let movies = count(where: "library='movies' AND kind='movie'")
        let tv = distinctSeriesCount(library: .tv)
        let anime = distinctSeriesCount(library: .anime)
        return (movies, tv, anime)
    }

    func populatedLibraries() -> Set<CatalogLibrary> {
        var result = Set<CatalogLibrary>()
        query("""
        SELECT EXISTS(SELECT 1 FROM assets WHERE library='movies' AND kind='movie'),
               EXISTS(SELECT 1 FROM assets WHERE library='tv' AND kind='episode' AND series_key IS NOT NULL),
               EXISTS(SELECT 1 FROM assets WHERE library='anime' AND kind='episode' AND series_key IS NOT NULL);
        """) { stmt in
            if sqlite3_column_int(stmt, 0) != 0 { result.insert(.movies) }
            if sqlite3_column_int(stmt, 1) != 0 { result.insert(.tv) }
            if sqlite3_column_int(stmt, 2) != 0 { result.insert(.anime) }
        }
        return result
    }

    func catalogSummary() -> String {  // l10n:content — developer-facing diagnostic, never shown in UI
        guard db != nil else { return "catalog unavailable" }
        var parts: [String] = []
        parts.append("assets=" + String(count(where: nil)))
        for kind in ["movie", "episode"] {
            parts.append("\(kind)=" + String(count(where: "kind='\(kind)'")))
        }
        for library in ["movies", "tv", "anime"] {
            parts.append("lib.\(library)=" + String(count(where: "library='\(library)'")))
        }
        parts.append("episodeNoSeriesKey="
            + String(count(where: "kind='episode' AND series_key IS NULL")))
        parts.append("tvSeries=" + String(distinctSeriesCount(library: .tv)))
        parts.append("animeSeries=" + String(distinctSeriesCount(library: .anime)))
        return parts.joined(separator: " ")
    }

    func seriesKeySummary(limit: Int = 400) -> [String] {
        guard db != nil else { return [] }
        var rows: [String] = []
        query("""
        SELECT series_key, library, COUNT(*), MIN(series_title)
        FROM assets WHERE kind='episode'
        GROUP BY series_key, library ORDER BY series_key LIMIT ?;
        """, bind: { sqlite3_bind_int($0, 1, Int32(limit)) }) { stmt in
            let key = CatalogConnection.columnText(stmt, 0) ?? "<null>"
            let library = CatalogConnection.columnText(stmt, 1) ?? "?"
            let count = Int(sqlite3_column_int64(stmt, 2))
            let title = CatalogConnection.columnText(stmt, 3) ?? "?"
            rows.append("\(library)/\(key) n=\(count) title=\(title)")
        }
        return rows
    }

    func pathProbe(_ needles: [String], limit: Int = 12) -> [String] {
        guard db != nil else { return [] }
        var rows: [String] = []
        for needle in needles {
            var found = 0
            query("""
            SELECT rel_path, kind, library, series_key, season, episode
            FROM assets WHERE rel_path LIKE ? LIMIT ?;
            """, bind: { stmt in
                self.bindText(stmt, 1, "%\(needle)%")
                sqlite3_bind_int(stmt, 2, Int32(limit))
            }) { stmt in
                found += 1
                let path = CatalogConnection.columnText(stmt, 0) ?? "?"
                let kind = CatalogConnection.columnText(stmt, 1) ?? "?"
                let library = CatalogConnection.columnText(stmt, 2) ?? "?"
                let key = CatalogConnection.columnText(stmt, 3) ?? "<null>"
                let season = CatalogConnection.columnOptInt(stmt, 4).map(String.init) ?? "nil"
                let episode = CatalogConnection.columnOptInt(stmt, 5).map(String.init) ?? "nil"
                rows.append("probe<\(needle)> kind=\(kind) lib=\(library) key=\(key) s=\(season) e=\(episode) path=\(path)")
            }
            if found == 0 { rows.append("probe<\(needle)> NO ROWS in assets") }
        }
        return rows
    }

    /// Within a single scan, discovery timestamps reflect directory traversal order rather than
    /// when files arrived.
    static let discoveryBucketSeconds = 300

    func latest(limit: Int, libraries: Set<CatalogLibrary> = Set(CatalogLibrary.allCases)) -> [MediaItem] {
        guard db != nil, limit > 0, !libraries.isEmpty else { return [] }
        var out: [(bucket: Int64, mtime: Double, item: MediaItem)] = []
        var movieRepresentatives: [String: String] = [:]

        func appendMovie(_ stmt: OpaquePointer?) {
            let item = MediaItem(
                id: self.columnText(stmt, 0) ?? "",
                title: self.columnText(stmt, 1) ?? "",
                kind: .movie,
                productionYear: self.columnOptInt(stmt, 2),
                libraryID: ShareCatalogID.moviesLibrary,
                librarySortValues: .init(dateAdded: Date(timeIntervalSince1970: self.columnDouble(stmt, 5)))
            )
            movieRepresentatives[item.id] = self.columnText(stmt, 6)
            out.append((sqlite3_column_int64(stmt, 3), self.columnDouble(stmt, 4), item))
        }

        var needsGrouping = libraries.contains(.movies)
        if needsGrouping, normalizedMetadataReady, limit <= Self.browseHydrationBatchSize {
            var multipleVersions = false
            let read = connection.cancellableRead("""
            SELECT \(CatalogConnection.searchMovieID) AS logical_id, title, year,
                   CAST(first_seen_at / \(Self.discoveryBucketSeconds) AS INTEGER) AS bucket,
                   modified_at, first_seen_at, 'f:' || rel_path,
                   EXISTS(SELECT 1 FROM assets b INDEXED BY idx_assets_movie_logical_sort
                          WHERE b.library='movies' AND b.kind='movie'
                            AND COALESCE(b.movie_group_key, b.movie_key, b.rel_path)
                              = COALESCE(a.movie_group_key, a.movie_key, a.rel_path)
                            AND b.rel_path <> a.rel_path)
            FROM assets a INDEXED BY idx_assets_recent_movies WHERE library='movies' AND kind='movie'
            ORDER BY bucket DESC, modified_at DESC, logical_id ASC LIMIT ?;
            """, bind: { sqlite3_bind_int64($0, 1, Int64(limit)) }) { stmt in
                multipleVersions = sqlite3_column_int(stmt, 7) != 0
                guard !multipleVersions else { return false }
                appendMovie(stmt)
                return true
            }
            guard !Task.isCancelled else { return [] }
            needsGrouping = !read || multipleVersions
        }
        if needsGrouping {
            out.removeAll(keepingCapacity: true)
            movieRepresentatives.removeAll(keepingCapacity: true)
            query("""
            SELECT
              CASE WHEN MIN(COALESCE(movie_group_key, movie_key)) IS NOT NULL
                   THEN 'movie:' || MIN(COALESCE(movie_group_key, movie_key))
                   ELSE 'f:' || MIN(rel_path) END AS logical_id,
              MIN(title), MAX(year),
              CAST(MIN(first_seen_at) / \(Self.discoveryBucketSeconds) AS INTEGER) AS bucket,
              MAX(modified_at) AS mtime, MIN(first_seen_at), 'f:' || MIN(rel_path)
            FROM assets WHERE library='movies' AND kind='movie'
            GROUP BY COALESCE(movie_group_key, movie_key, rel_path)
            ORDER BY bucket DESC, mtime DESC, logical_id ASC LIMIT ?;
            """, bind: { sqlite3_bind_int64($0, 1, Int64(limit)) }, row: appendMovie)
        }

        query("""
        SELECT series_key, series_title, library,
          CAST(MAX(first_seen_at) / \(Self.discoveryBucketSeconds) AS INTEGER) AS bucket,
          MAX(year), MAX(modified_at) AS mtime, MIN(first_seen_at)
        FROM assets WHERE kind='episode' AND series_key IS NOT NULL AND library IN (?, ?)
        GROUP BY series_key, library
        ORDER BY bucket DESC, mtime DESC, series_key ASC LIMIT ?;
        """, bind: { stmt in
            if libraries.contains(.tv) { self.bindText(stmt, 1, CatalogLibrary.tv.rawValue) }
            if libraries.contains(.anime) { self.bindText(stmt, 2, CatalogLibrary.anime.rawValue) }
            sqlite3_bind_int64(stmt, 3, Int64(limit))
        }) { stmt in
            guard let key = self.columnText(stmt, 0) else { return }
            let lib = CatalogLibrary(rawValue: self.columnText(stmt, 2) ?? "tv") ?? .tv
            var item = ShareCatalogReadProjection.seriesItem(
                key: key, title: self.columnText(stmt, 1) ?? key,
                library: lib, year: self.columnOptInt(stmt, 4)
            )
            item.librarySortValues = .init(dateAdded: Date(timeIntervalSince1970: self.columnDouble(stmt, 6)))
            out.append((sqlite3_column_int64(stmt, 3), self.columnDouble(stmt, 5), item))
        }

        return withEnrichment(
            out.sorted { lhs, rhs in
                if lhs.bucket != rhs.bucket { return lhs.bucket > rhs.bucket }
                if lhs.mtime != rhs.mtime { return lhs.mtime > rhs.mtime }
                return lhs.item.id < rhs.item.id
            }.prefix(limit).map(\.item),
            movieRepresentativeIDs: movieRepresentatives
        )
    }

    func search(query q: String, limit: Int, libraries: [CatalogLibrary] = CatalogLibrary.allCases) -> [MediaItem] {
        let needle = q.trimmingCharacters(in: .whitespacesAndNewlines)
        let budget = min(limit, 2_000)
        guard budget > 0, !libraries.isEmpty, !needle.isEmpty, !Task.isCancelled else { return [] }
        let literal = Self.likeLiteral(needle)
        var seen = Set<String>()
        var out: [MediaItem] = []
        for pattern in [literal + "%", "%" + literal + "%"] {
            let remaining = budget - out.count
            var lanes: [[(item: MediaItem, exact: Bool)]] = []
            for library in libraries {
                guard let lane = searchCandidates(in: library, needle: needle, pattern: pattern,
                                                  limit: remaining, excluding: seen) else { return [] }
                lanes.append(lane)
            }
            let rows = HomeContentPager.interleave(lanes)
            for exact in [true, false] {
                for row in rows where row.exact == exact && out.count < budget {
                    if seen.insert(row.item.id).inserted { out.append(row.item) }
                }
            }
            if out.count == budget { break }
        }
        guard !Task.isCancelled else { return [] }
        let enriched = withEnrichment(out)
        return Task.isCancelled ? [] : enriched
    }

    private func searchCandidates(
        in library: CatalogLibrary, needle: String, pattern: String, limit: Int, excluding: Set<String>
    ) -> [(item: MediaItem, exact: Bool)]? {
        let movies = library == .movies
        let title = movies ? "title" : "series_title"
        let key = movies ? CatalogConnection.searchMovieID : "series_key"
        let scope = movies ? "library='movies' AND kind='movie'" : "kind='episode' AND series_key IS NOT NULL"
        let grouping = "\(title) COLLATE NOCASE, \(key)"
        var lane: [(item: MediaItem, exact: Bool)] = []
        var seen = excluding
        let complete = connection.cancellableRead("""
            SELECT \(key), MIN(\(title)), MAX(year), \(title) = ?2 COLLATE NOCASE
            FROM assets WHERE \(scope) AND library=?3 AND \(title) LIKE ?1 ESCAPE '\\'
            GROUP BY \(grouping) ORDER BY \(grouping);
            """, bind: {
                bindText($0, 1, pattern); bindText($0, 2, needle); bindText($0, 3, library.rawValue)
            }) { stmt in
                guard let key = columnText(stmt, 0), let name = columnText(stmt, 1),
                      seen.insert(movies ? key : ShareCatalogID.series(key)).inserted else { return true }
                let year = columnOptInt(stmt, 2)
                let item = movies
                    ? MediaItem(id: key, title: name, kind: .movie, productionYear: year, libraryID: ShareCatalogID.moviesLibrary)
                    : ShareCatalogReadProjection.seriesItem(key: key, title: name, library: library, year: year)
                lane.append((item, sqlite3_column_int(stmt, 3) != 0))
                return lane.count < limit
            }
        return complete ? lane : nil
    }

    func movies(offset: Int, limit: Int) -> [MediaItem] {
        movies(offset: offset, limit: limit, sort: .default)
    }

    func movies(
        offset: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor
    ) -> [MediaItem] {
        guard db != nil else { return [] }
        var rows: [(item: MediaItem, enrichmentID: String, record: EnrichmentRecord?)] = []
        let order = catalogOrderClause(sort: sort)
        query("""
        SELECT g.logical_id, g.title, g.year, g.rep_id,
               e.provider_ids_json, e.overview, e.genres_json, e.runtime,
               e.poster_url, e.backdrop_url, e.logo_url, e.title, \(joinedCastColumn),
               COALESCE(
                 CASE WHEN json_valid(sv.value_json) THEN json_extract(sv.value_json, '$') END,
                 g.gsort
               ) AS catalog_sort_name,
               g.date_added AS catalog_date_added,
               CASE
                 WHEN json_valid(pd.value_json)
                   THEN json_extract(pd.value_json, '$')
                 WHEN json_valid(py.value_json)
                   THEN printf('%04d', CAST(json_extract(py.value_json, '$') AS INTEGER))
                 WHEN g.year IS NOT NULL
                   THEN printf('%04d', g.year)
               END AS catalog_release_date,
               (
                 SELECT
                   CAST(json_extract(j.value, '$.value') AS REAL)
                   / NULLIF(CAST(COALESCE(json_extract(j.value, '$.max'), 10) AS REAL), 0)
                 FROM json_each(
                   CASE WHEN json_valid(cr.value_json) THEN cr.value_json ELSE '[]' END
                 ) j
                 WHERE j.type='object'
                   AND json_type(j.value, '$.value') IN ('integer', 'real')
                   AND CAST(json_extract(j.value, '$.value') AS REAL) >= 0
                 ORDER BY COALESCE(json_extract(j.value, '$.isDefault'), 0) DESC, j.key
                 LIMIT 1
               ) AS catalog_community_rating,
               COALESCE(
                 CASE WHEN json_valid(rt.value_json)
                   THEN CAST(json_extract(rt.value_json, '$') AS REAL) END,
                 e.runtime
               ) AS catalog_runtime,
               \(stableRandomOrderExpression("g.logical_id")) AS catalog_random,
               g.title AS catalog_display_title,
               g.logical_id AS catalog_stable_id
        FROM (
          SELECT
            CASE WHEN MIN(COALESCE(movie_group_key, movie_key)) IS NOT NULL
                 THEN 'movie:' || MIN(COALESCE(movie_group_key, movie_key))
                 ELSE 'f:' || MIN(rel_path) END AS logical_id,
            'f:' || MIN(rel_path) AS rep_id,
            MIN(title) AS title, MAX(year) AS year, MIN(sort_title) AS gsort,
            MIN(first_seen_at) AS date_added
          FROM assets WHERE library='movies' AND kind='movie'
          GROUP BY COALESCE(movie_group_key, movie_key, rel_path)
        ) g
        LEFT JOIN enrichment e ON e.item_id = g.rep_id
        -- A winning NFO `sortTitle` candidate (see the Step 3 field table) sorts
        -- the grid AHEAD of the scan-owned `assets.sort_title` — computed here so
        -- pagination (LIMIT/OFFSET) already reflects it; `assets.sort_title` itself
        -- is never mutated (it stays the scanner's own fallback).
        LEFT JOIN metadata_values sv
          ON sv.item_id = g.rep_id AND sv.field = 'sortTitle' AND sv.source = 'localNFO'
        LEFT JOIN metadata_values pd
          ON pd.item_id = g.rep_id AND pd.field = 'premiereDate' AND pd.source = 'localNFO'
        LEFT JOIN metadata_values py
          ON py.item_id = g.rep_id AND py.field = 'productionYear' AND py.source = 'localNFO'
        LEFT JOIN metadata_values cr
          ON cr.item_id = g.rep_id AND cr.field = 'ratings' AND cr.source = 'localNFO'
        LEFT JOIN metadata_values rt
          ON rt.item_id = g.rep_id AND rt.field = 'runtime' AND rt.source = 'localNFO'
        ORDER BY \(order)
        LIMIT ? OFFSET ?;
        """, bind: { sqlite3_bind_int64($0, 1, Int64(limit)); sqlite3_bind_int64($0, 2, Int64(offset)) }) { stmt in
            let item = MediaItem(
                id: self.columnText(stmt, 0) ?? "",
                title: self.columnText(stmt, 1) ?? "",
                kind: .movie,
                productionYear: self.columnOptInt(stmt, 2),
                libraryID: ShareCatalogID.moviesLibrary,
                librarySortValues: LibrarySortValues(
                    sortName: self.columnText(stmt, 13),
                    dateAdded: sqlite3_column_type(stmt, 14) == SQLITE_NULL
                        ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14))
                )
            )
            rows.append((
                item,
                self.columnText(stmt, 3) ?? item.id,
                ShareCatalogReadProjection.enrichmentRecord(fromColumns: stmt, startingAt: 4)
            ))
        }
        let records = Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            row.record.map { (row.enrichmentID, $0) }
        })
        let hydrated = hydratedEnrichmentRecords(records)
        let artworkKeys = Dictionary(
            rows.map { ($0.item.id, $0.enrichmentID) },
            uniquingKeysWith: { first, _ in first }
        )
        return withLocalOverlay(
            rows.map { row in
                hydrated[row.enrichmentID].map { ShareCatalogReadProjection.applyEnrichment(row.item, $0) } ?? row.item
            },
            artworkKeys: artworkKeys
        )
    }

    func series(in library: CatalogLibrary, offset: Int, limit: Int) -> [MediaItem] {
        series(in: library, offset: offset, limit: limit, sort: .default)
    }

    func series(
        in library: CatalogLibrary,
        offset: Int,
        limit: Int,
        sort: CoreModels.SortDescriptor
    ) -> [MediaItem] {
        guard db != nil, library != .movies else { return [] }
        var rows: [(item: MediaItem, enrichmentID: String, record: EnrichmentRecord?)] = []
        let order = catalogOrderClause(sort: sort)
        let latest = sort.field == .lastEpisodeDateAdded
        let episodeRows = latest ? """
            SELECT series_key, MIN(series_title) AS series_title, MAX(year) AS year,
                   MIN(sort_title) AS sort_title, MIN(first_seen_at) AS first_seen_at
            FROM scoped GROUP BY series_key, COALESCE(season, 1), COALESCE(episode, rel_path)
            """ : "SELECT * FROM scoped"
        query("""
        WITH scoped AS (
          SELECT series_key, series_title, year, sort_title, first_seen_at, season, episode, rel_path
          FROM assets WHERE library=? AND kind='episode' AND series_key IS NOT NULL
        ), grouped AS (
          SELECT series_key, MIN(series_title) AS title, MAX(year) AS year,
                 MIN(sort_title) AS sort_name, MIN(first_seen_at) AS date_added,
                 \(latest ? "MAX(first_seen_at)" : "NULL") AS last_episode_date_added
          FROM (\(episodeRows))
          GROUP BY series_key
        )
        SELECT g.series_key, g.title, g.year, g.sort_name,
               e.provider_ids_json, e.overview, e.genres_json, e.runtime,
               e.poster_url, e.backdrop_url, e.logo_url, e.title, \(joinedCastColumn),
               COALESCE(
                 CASE WHEN json_valid(sv.value_json) THEN json_extract(sv.value_json, '$') END,
                 g.sort_name
               ) AS catalog_sort_name,
               g.date_added AS catalog_date_added,
               g.last_episode_date_added AS catalog_last_episode_date_added,
               CASE
                 WHEN json_valid(pd.value_json)
                   THEN json_extract(pd.value_json, '$')
                 WHEN json_valid(py.value_json)
                   THEN printf('%04d', CAST(json_extract(py.value_json, '$') AS INTEGER))
                 WHEN g.year IS NOT NULL
                   THEN printf('%04d', g.year)
               END AS catalog_release_date,
               (
                 SELECT
                   CAST(json_extract(j.value, '$.value') AS REAL)
                   / NULLIF(CAST(COALESCE(json_extract(j.value, '$.max'), 10) AS REAL), 0)
                 FROM json_each(
                   CASE WHEN json_valid(cr.value_json) THEN cr.value_json ELSE '[]' END
                 ) j
                 WHERE j.type='object'
                   AND json_type(j.value, '$.value') IN ('integer', 'real')
                   AND CAST(json_extract(j.value, '$.value') AS REAL) >= 0
                 ORDER BY COALESCE(json_extract(j.value, '$.isDefault'), 0) DESC, j.key
                 LIMIT 1
               ) AS catalog_community_rating,
               COALESCE(
                 CASE WHEN json_valid(rt.value_json)
                   THEN CAST(json_extract(rt.value_json, '$') AS REAL) END,
                 e.runtime
               ) AS catalog_runtime,
               \(stableRandomOrderExpression("g.series_key")) AS catalog_random,
               g.title AS catalog_display_title,
               'series:' || g.series_key AS catalog_stable_id
        FROM grouped g
        LEFT JOIN enrichment e ON e.item_id = 'series:' || g.series_key
        LEFT JOIN metadata_values sv
          ON sv.item_id = 'series:' || g.series_key AND sv.field = 'sortTitle' AND sv.source = 'localNFO'
        LEFT JOIN metadata_values pd
          ON pd.item_id = 'series:' || g.series_key AND pd.field = 'premiereDate' AND pd.source = 'localNFO'
        LEFT JOIN metadata_values py
          ON py.item_id = 'series:' || g.series_key AND py.field = 'productionYear' AND py.source = 'localNFO'
        LEFT JOIN metadata_values cr
          ON cr.item_id = 'series:' || g.series_key AND cr.field = 'ratings' AND cr.source = 'localNFO'
        LEFT JOIN metadata_values rt
          ON rt.item_id = 'series:' || g.series_key AND rt.field = 'runtime' AND rt.source = 'localNFO'
        ORDER BY \(order)
        LIMIT ? OFFSET ?;
        """, bind: {
            self.bindText($0, 1, library.rawValue)
            sqlite3_bind_int64($0, 2, Int64(limit)); sqlite3_bind_int64($0, 3, Int64(offset))
        }) { stmt in
            guard let key = self.columnText(stmt, 0) else { return }
            var item = ShareCatalogReadProjection.seriesItem(key: key, title: self.columnText(stmt, 1) ?? key, library: library, year: self.columnOptInt(stmt, 2))
            item.librarySortValues = LibrarySortValues(
                sortName: self.columnText(stmt, 13),
                dateAdded: sqlite3_column_type(stmt, 14) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 14)),
                lastEpisodeDateAdded: sqlite3_column_type(stmt, 15) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 15))
            )
            rows.append((
                item,
                ShareCatalogID.series(key),
                ShareCatalogReadProjection.enrichmentRecord(fromColumns: stmt, startingAt: 4)
            ))
        }
        let records = Dictionary(uniqueKeysWithValues: rows.compactMap { row in
            row.record.map { (row.enrichmentID, $0) }
        })
        let hydrated = hydratedEnrichmentRecords(records)
        return withLocalOverlay(rows.map { row in
            hydrated[row.enrichmentID].map { ShareCatalogReadProjection.applyEnrichment(row.item, $0) } ?? row.item
        })
    }

    private func catalogOrderClause(sort: CoreModels.SortDescriptor) -> String { // l10n:content - SQL syntax
        let direction = sort.direction == .ascending ? "ASC" : "DESC"
        switch sort.field {
        case .name:
            return "catalog_sort_name IS NULL, catalog_sort_name \(direction), catalog_display_title \(direction), catalog_stable_id ASC"
        case .dateAdded:
            return "catalog_date_added IS NULL, catalog_date_added \(direction), catalog_sort_name ASC, catalog_stable_id ASC"
        case .lastEpisodeDateAdded:
            return "catalog_last_episode_date_added IS NULL, catalog_last_episode_date_added \(direction), catalog_sort_name ASC, catalog_stable_id ASC"
        case .releaseDate:
            return "catalog_release_date IS NULL, catalog_release_date \(direction), catalog_sort_name ASC, catalog_stable_id ASC"
        case .communityRating:
            return "catalog_community_rating IS NULL, catalog_community_rating \(direction), catalog_sort_name ASC, catalog_stable_id ASC"
        case .runtime:
            return "catalog_runtime IS NULL, catalog_runtime \(direction), catalog_sort_name ASC, catalog_stable_id ASC"
        case .random:
            return "catalog_random \(direction), catalog_stable_id ASC"
        case .year, .criticRating, .userRating, .contentRating, .progress, .plays, .lastPlayed:
            return "catalog_sort_name ASC, catalog_stable_id ASC"
        }
    }

    func libraryQueryFacets(in library: CatalogLibrary) -> LibraryQueryFacets {
        var genres = Set<String>()
        var years = Set<Int>()
        let includesLocal = normalizedMetadataReady && hasAnyLocalMetadata()
        let localColumns: [(MetadataField, Int32, Int32)] = [(.productionYear, 2, 3), (.genres, 4, 5)]
        query("""
        WITH catalog_items AS (
          SELECT 'f:' || MIN(rel_path) AS item_id, MAX(year) AS year
          FROM assets WHERE library=? AND library='movies' AND kind='movie'
          GROUP BY COALESCE(movie_group_key, movie_key, rel_path)
          UNION ALL
          SELECT 'series:' || series_key, MAX(year)
          FROM assets WHERE library=? AND library!='movies' AND kind='episode' AND series_key IS NOT NULL
          GROUP BY series_key
        )
        SELECT DISTINCT c.year, e.genres_json, yn.value_json, yf.value_json, gn.value_json, gf.value_json
        FROM catalog_items c
        LEFT JOIN enrichment e ON e.item_id=c.item_id
        LEFT JOIN metadata_values yn
          ON yn.item_id=c.item_id AND yn.field='productionYear' AND yn.source='localNFO'
        LEFT JOIN metadata_values yf
          ON yf.item_id=c.item_id AND yf.field='productionYear' AND yf.source='filename'
        LEFT JOIN metadata_values gn
          ON gn.item_id=c.item_id AND gn.field='genres' AND gn.source='localNFO'
        LEFT JOIN metadata_values gf
          ON gf.item_id=c.item_id AND gf.field='genres' AND gf.source='filename';
        """, bind: {
            self.bindText($0, 1, library.rawValue)
            self.bindText($0, 2, library.rawValue)
        }) { stmt in
            var item = MediaItem(
                id: "", title: "", kind: library == .movies ? .movie : .series,
                productionYear: self.columnOptInt(stmt, 0),
                genres: CatalogJSON.decode([String].self, self.columnText(stmt, 1)) ?? []
            )
            if includesLocal {
                var fields: [MetadataField: ShareCatalogReadProjection.LocalFieldRow] = [:]
                for (field, nfoColumn, filenameColumn) in localColumns {
                    if let json = self.columnText(stmt, nfoColumn) {
                        fields[field] = .init(source: .localNFO, valueJSON: json)
                    } else if let json = self.columnText(stmt, filenameColumn) {
                        fields[field] = .init(source: .filename, valueJSON: json)
                    }
                }
                item = ShareCatalogReadProjection.applyLocalMetadata(item, fields)
            }
            if let year = item.productionYear { years.insert(year) }
            genres.formUnion(item.genres)
        }
        return LibraryQueryFacets(genres: Array(genres), years: Array(years))
    }

    func libraryQueryEpisodes(in library: CatalogLibrary, offset: Int, limit: Int) -> MediaPage {
        var total = 0
        query("SELECT COUNT(*) FROM assets WHERE library=? AND kind='episode';",
              bind: { self.bindText($0, 1, library.rawValue) }) { total = Int(sqlite3_column_int64($0, 0)) }
        var items: [MediaItem] = []
        query("""
        SELECT rel_path, title, kind, library, year, series_title, series_key, season, episode,
               basename, size
        FROM assets WHERE library=? AND kind='episode'
        ORDER BY series_key, season, episode, rel_path LIMIT ? OFFSET ?;
        """, bind: {
            self.bindText($0, 1, library.rawValue)
            sqlite3_bind_int64($0, 2, Int64(limit))
            sqlite3_bind_int64($0, 3, Int64(offset))
        }) { stmt in
            guard let seriesKey = self.columnText(stmt, 6) else { return }
            items.append(ShareCatalogReadProjection.episodeItem(from: stmt, seriesKey: seriesKey))
        }
        return MediaPage(items: withEnrichment(items), startIndex: offset, totalCount: total)
    }

    private func stableRandomOrderExpression(_ id: String) -> String { // l10n:content - SQL syntax
        """
        printf(
          '%016x',
          abs(
            length(\(id)) * 1103515245
            + COALESCE(unicode(substr(\(id), -1, 1)), 0) * 12345
            + COALESCE(unicode(substr(\(id), (length(\(id)) + 1) / 2, 1)), 0) * 2654435761
          )
        )
        """
    }

    func movieCount() -> Int {
        guard db != nil else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(DISTINCT COALESCE(movie_group_key, movie_key, rel_path)) FROM assets WHERE library='movies' AND kind='movie';", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    func seriesCount(in library: CatalogLibrary) -> Int {
        library == .movies ? 0 : distinctSeriesCount(library: library)
    }

    func episodeWatchIdentities(seriesKey: String) -> [(season: Int, logicalKey: String, fileID: String)] {
        guard db != nil else { return [] }
        var out: [(season: Int, logicalKey: String, fileID: String)] = []
        query("""
        SELECT COALESCE(season, 1) AS s, episode, rel_path FROM assets
        WHERE series_key=? AND kind='episode';
        """, bind: { self.bindText($0, 1, seriesKey) }) { stmt in
            let season = Int(sqlite3_column_int64(stmt, 0))
            let episode: Int? = sqlite3_column_type(stmt, 1) == SQLITE_NULL
                ? nil
                : Int(sqlite3_column_int64(stmt, 1))
            guard let rel = self.columnText(stmt, 2) else { return }
            let logicalKey = episode.map(String.init) ?? "path:\(rel)"
            out.append((season: season, logicalKey: logicalKey, fileID: ShareCatalogID.file(rel)))
        }
        return out
    }

    func seriesKeys(containingFiles ids: [String]) -> Set<String> {
        var keys = Set<String>()
        forEachQueryBatch(ids.compactMap(ShareCatalogID.relPath(forFileID:))) { paths in
            let placeholders = Array(repeating: "?", count: paths.count).joined(separator: ",")
            query("""
            SELECT DISTINCT series_key FROM assets
            WHERE kind='episode' AND series_key IS NOT NULL AND rel_path IN (\(placeholders));
            """, bind: { stmt in
                for (offset, path) in paths.enumerated() { self.bindText(stmt, Int32(offset + 1), path) }
            }) { stmt in
                if let key = self.columnText(stmt, 0) { keys.insert(key) }
            }
        }
        return keys
    }

    func seasons(seriesKey: String) -> [MediaItem] {
        guard db != nil else { return [] }
        var seriesTitle = seriesKey
        var library: CatalogLibrary = .tv
        var seasons: [Int] = []
        query("""
        SELECT COALESCE(season,1) AS s,
               MIN(series_title) AS canonical_title,
               MAX(CASE WHEN library='anime' THEN 1 ELSE 0 END) AS has_anime
        FROM assets
        WHERE series_key=? AND kind='episode'
        GROUP BY COALESCE(season,1)
        ORDER BY s;
        """, bind: { self.bindText($0, 1, seriesKey) }) { stmt in
            seasons.append(Int(sqlite3_column_int64(stmt, 0)))
            if let t = self.columnText(stmt, 1) { seriesTitle = t }
            if sqlite3_column_int64(stmt, 2) != 0 { library = .anime }
        }
        return withEnrichment(seasons.map { n in
            MediaItem(
                id: ShareCatalogID.season(seriesKey, n),
                title: "Season \(n)",
                kind: .season,
                parentTitle: seriesTitle,
                seasonNumber: n,
                seriesID: ShareCatalogID.series(seriesKey),
                libraryID: ShareCatalogID.library(library)
            )
        })
    }

    func episodeTitleHints(seriesKey: String, limit: Int = 12) -> [(season: Int, episode: Int, title: String)] {
        guard db != nil, limit > 0 else { return [] }
        var out: [(season: Int, episode: Int, title: String)] = []
        query("""
        SELECT COALESCE(season,1) AS s, episode, title FROM assets
        WHERE series_key=? AND kind='episode' AND episode IS NOT NULL
          AND title IS NOT NULL AND title <> ''
          AND title NOT LIKE 'S%·E%'
        ORDER BY s, episode
        LIMIT ?;
        """, bind: {
            self.bindText($0, 1, seriesKey)
            sqlite3_bind_int64($0, 2, Int64(limit))
        }) { stmt in
            let s = Int(sqlite3_column_int64(stmt, 0))
            let e = Int(sqlite3_column_int64(stmt, 1))
            guard let t = self.columnText(stmt, 2) else { return }
            out.append((season: s, episode: e, title: t))
        }
        return out
    }

    func seriesSearchTitleAlternates(seriesKey: String, storedTitle: String, sampleLimit: Int = 24) -> [String] {
        guard db != nil, sampleLimit > 0 else { return [] }
        var relPaths: [String] = []
        query("""
        SELECT rel_path FROM assets
        WHERE series_key=? AND kind='episode' AND rel_path IS NOT NULL AND rel_path <> ''
        ORDER BY COALESCE(season,1), COALESCE(episode, 999999)
        LIMIT ?;
        """, bind: {
            self.bindText($0, 1, seriesKey)
            sqlite3_bind_int64($0, 2, Int64(sampleLimit))
        }) { stmt in
            if let p = self.columnText(stmt, 0) { relPaths.append(p) }
        }
        let storedNorm = storedTitle.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .trimmingCharacters(in: .whitespaces)
        let storedWordCount = storedNorm.split(separator: " ").count
        var seen = Set<String>()
        var alternates: [String] = []
        for path in relPaths {
            guard let title = ShareMediaParser.filenameSeriesTitle(relPath: path) else { continue }
            let norm = title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                .trimmingCharacters(in: .whitespaces)
            guard !norm.isEmpty, norm != storedNorm, seen.insert(norm).inserted,
                  norm.split(separator: " ").count > storedWordCount else { continue }
            alternates.append(title)
        }
        return alternates.sorted { $0.count > $1.count }
    }

    func seriesEmbeddedTVDBID(seriesKey: String) -> String? {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        guard db != nil else { return nil }
        var relPath: String?
        query("""
        SELECT rel_path FROM assets
        WHERE series_key=? AND kind='episode' AND rel_path IS NOT NULL AND rel_path <> ''
        LIMIT 1;
        """, bind: { self.bindText($0, 1, seriesKey) }) { stmt in
            relPath = self.columnText(stmt, 0)
        }
        guard let relPath, let tag = ShareMediaParser.embeddedProviderTag(relPath: relPath),
              tag.hasPrefix("tvdb-") else { return nil }
        let id = String(tag.dropFirst("tvdb-".count))
        return id.isEmpty ? nil : id
    }

    func episodes(seriesKey: String, season: Int) -> [MediaItem] {
        guard db != nil else { return [] }
        var out: [MediaItem] = []
        query("""
        SELECT rel_path, title, kind, library, year, series_title, series_key, season, episode,
               basename, size FROM assets
        WHERE series_key=? AND kind='episode' AND COALESCE(season,1)=?
        ORDER BY COALESCE(episode, 999999), sort_title, rel_path;
        """, bind: { self.bindText($0, 1, seriesKey); sqlite3_bind_int64($0, 2, Int64(season)) }) { stmt in
            out.append(ShareCatalogReadProjection.episodeItem(from: stmt, seriesKey: seriesKey))
        }
        return withEnrichment(out)
    }

    private static func containsPattern(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return Self.neverMatchesPattern }
        return "%\(likeLiteral(value))%"
    }

    private static func likeLiteral(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    private static func asciiFoldedProbe(_ name: String) -> String {
        guard !name.isEmpty else { return Self.neverMatchesPattern }
        var best = ""
        var current = ""
        for character in name {
            let folded = String(character).folding(
                options: .diacriticInsensitive, locale: nil
            )
            if folded == String(character) {
                current.append(character)
                if current.count > best.count { best = current }
            } else {
                current = ""
            }
        }
        let trimmed = best.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 4 else { return Self.neverMatchesPattern }
        return Self.containsPattern(trimmed)
    }

    private static let neverMatchesPattern = "\u{0}"

    func itemsWithPerson(id personID: String?, name: String, limit: Int, searchLibraries: [CatalogLibrary]? = nil) -> [MediaItem] {
        guard db != nil, limit > 0, castColumn == "cast_json" else { return [] }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty || personID?.isEmpty == false else { return [] }

        let search = searchLibraries.map { _ in LibrarySearchQuery(trimmedName) }
        let allowed = searchLibraries.map { Set($0.map(ShareCatalogID.library)) }
        var matches: [MediaItem] = []
        let complete = connection.cancellableRead("""
        SELECT item_id, cast_json FROM enrichment
        WHERE cast_json IS NOT NULL
          AND (cast_json LIKE ?1 ESCAPE '\\' OR cast_json LIKE ?2 ESCAPE '\\'
               OR cast_json LIKE ?3 ESCAPE '\\')
        ORDER BY enriched_at DESC;
        """, bind: { stmt in
            self.bindText(stmt, 1, Self.containsPattern(trimmedName))
            self.bindText(stmt, 2, Self.containsPattern(personID))
            // SQLite LIKE does not fold diacritics. A strict prefilter can exclude rows
            // that would match after decoding.
            self.bindText(stmt, 3, Self.asciiFoldedProbe(trimmedName))
        }) { stmt in
            guard let itemID = self.columnText(stmt, 0),
                  let json = self.columnText(stmt, 1),
                  let people = CatalogJSON.decode([MediaPerson].self, json)
            else { return true }
            let hit = people.contains { person in
                if let personID, !personID.isEmpty, person.id == personID { return true }
                if let search { return search.matchesPerson(person.name) }
                return !trimmedName.isEmpty
                    && person.name.compare(trimmedName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            if hit, var item = search == nil ? self.item(id: itemID) : self.browseItems(ids: [itemID])[itemID],
               allowed.map({ libraries in item.libraryID.map(libraries.contains) == true }) ?? true {
                if let search {
                    var known = Set(item.people.map(\.id))
                    item.people += people.filter { search.matchesPerson($0.name) && known.insert($0.id).inserted }
                }
                matches.append(item)
            }
            return matches.count < limit
        }
        return complete ? matches : []
    }

    func item(id: String) -> MediaItem? {
        guard var item = browseItems(ids: [id])[id] else { return nil }
        item.fileBrowserContainerID = fileBrowserContainerID(for: item.id)
        return item
    }

    private func fileBrowserContainerID(for id: String) -> String? { // l10n:content - SQL and share-relative navigation IDs
        let parent = "substr(rel_path,1,length(rel_path)-length(basename)-1)"
        let directory: String
        let predicate: String
        let key: String
        var season: Int?
        if let movieKey = ShareCatalogID.movieKey(forMovieID: id) {
            directory = parent
            predicate = "COALESCE(movie_group_key,movie_key)=? AND kind='movie'"
            key = movieKey
        } else if let seriesKey = ShareCatalogID.seriesKey(forSeriesID: id) {
            directory = "COALESCE(metadata_root,\(parent))"
            predicate = "series_key=? AND kind='episode'"
            key = seriesKey
        } else if let components = ShareCatalogID.seasonComponents(forSeasonID: id) {
            directory = parent
            predicate = "series_key=? AND kind='episode' AND COALESCE(season,1)=?"
            key = components.seriesKey
            season = components.season
        } else if let path = ShareCatalogID.relPath(forFileID: id) {
            directory = parent
            predicate = "rel_path=?"
            key = path
        } else {
            return nil
        }
        var folder: String?
        query("""
        SELECT MIN(\(directory)),MAX(\(directory))
        FROM assets WHERE \(predicate);
        """, bind: { stmt in
            self.bindText(stmt, 1, key)
            if let season { sqlite3_bind_int64(stmt, 2, Int64(season)) }
        }) { stmt in
            guard let first = self.columnText(stmt, 0),
                  let last = self.columnText(stmt, 1) else { return }
            folder = zip(first.split(separator: "/"), last.split(separator: "/"))
                .prefix { $0.0 == $0.1 }
                .map { String($0.0) }
                .joined(separator: "/")
        }
        return folder.map {
            ShareCatalogID.fileBrowserID(for: $0.isEmpty ? "share:root" : "d:\($0)")
        }
    }

    func browseItems(ids: [String]) -> [String: MediaItem] {
        guard db != nil, !ids.isEmpty else { return [:] }

        var seen = Set<String>()
        let uniqueIDs = ids.filter { seen.insert($0).inserted }
        var movieKeysByRequest: [String: String] = [:]
        var seriesKeysByRequest: [String: String] = [:]
        var seasonsByRequest: [String: (seriesKey: String, season: Int)] = [:]
        var filePathsByRequest: [String: String] = [:]

        for id in uniqueIDs {
            if let key = ShareCatalogID.movieKey(forMovieID: id) {
                movieKeysByRequest[id] = key
            } else if let key = ShareCatalogID.seriesKey(forSeriesID: id) {
                seriesKeysByRequest[id] = key
            } else if let components = ShareCatalogID.seasonComponents(forSeasonID: id) {
                seasonsByRequest[id] = components
            } else if let relPath = ShareCatalogID.relPath(forFileID: id) {
                filePathsByRequest[id] = relPath
            }
        }

        let resolvedGroupsByKey = resolvedMovieGroupKeys(
            Array(Set(movieKeysByRequest.values))
        )
        let directFilesByPath = baseFileItems(
            relPaths: Array(Set(filePathsByRequest.values))
        )
        let missingFileIDs = filePathsByRequest.compactMap { requestID, relPath in
            directFilesByPath[relPath] == nil ? requestID : nil
        }
        let aliasGroupsByID = movieAliasGroups(for: missingFileIDs)
        let resolvedAliasGroups = resolvedMovieGroupKeys(
            Array(Set(aliasGroupsByID.values))
        )
        let canonicalAliasGroupsByID = aliasGroupsByID.mapValues {
            resolvedAliasGroups[$0] ?? $0
        }

        let requiredGroups = Set(resolvedGroupsByKey.values)
            .union(canonicalAliasGroupsByID.values)
        let groupedMovies = baseMovieItems(groupKeys: Array(requiredGroups))
        let seriesItems = baseSeriesItems(
            keys: Array(Set(seriesKeysByRequest.values))
        )
        let seasonItems = baseSeasonItems(
            requests: Array(seasonsByRequest.values)
        )

        var baseByRequest: [String: MediaItem] = [:]
        var movieRepresentativeIDs: [String: String] = [:]

        for (requestID, key) in movieKeysByRequest {
            guard let group = resolvedGroupsByKey[key],
                  let base = groupedMovies[group] else { continue }
            baseByRequest[requestID] = base.item
            movieRepresentativeIDs[base.item.id] = base.representativeID
        }
        for (requestID, key) in seriesKeysByRequest {
            if let item = seriesItems[key] { baseByRequest[requestID] = item }
        }
        for (requestID, components) in seasonsByRequest {
            let canonicalID = ShareCatalogID.season(
                components.seriesKey,
                components.season
            )
            if let item = seasonItems[canonicalID] {
                baseByRequest[requestID] = item
            }
        }
        for (requestID, relPath) in filePathsByRequest {
            if let item = directFilesByPath[relPath] {
                baseByRequest[requestID] = item
            } else if let group = canonicalAliasGroupsByID[requestID],
                      let base = groupedMovies[group] {
                baseByRequest[requestID] = base.item
                movieRepresentativeIDs[base.item.id] = base.representativeID
            }
        }

        var uniqueBaseItems: [MediaItem] = []
        var baseItemIDs = Set<String>()
        for requestID in uniqueIDs {
            guard let item = baseByRequest[requestID],
                  baseItemIDs.insert(item.id).inserted else { continue }
            uniqueBaseItems.append(item)
        }

        var hydratedByItemID: [String: MediaItem] = [:]
        forEachQueryBatch(uniqueBaseItems) { batch in
            for item in withEnrichment(
                Array(batch),
                movieRepresentativeIDs: movieRepresentativeIDs
            ) {
                hydratedByItemID[item.id] = item
            }
        }

        return baseByRequest.reduce(into: [:]) { result, entry in
            if let hydrated = hydratedByItemID[entry.value.id] {
                result[entry.key] = hydrated
            }
        }
    }

    // MARK: - Item builders

    private struct GroupedMovieBase {
        var item: MediaItem
        var representativeID: String
    }

    private struct MovieFileRow {
        var relPath: String
        var basename: String
        var size: Int64
        var title: String // l10n:content - indexed movie title
        var year: Int?
        var firstSeen: TimeInterval
    }

    private func resolvedMovieGroupKeys(_ keys: [String]) -> [String: String] {
        guard !keys.isEmpty else { return [:] }
        var resolved: [String: String] = [:]

        forEachQueryBatch(keys) { batch in
            let values = Array(repeating: "(?)", count: batch.count).joined(separator: ",")
            query("""
            WITH requested(key) AS (VALUES \(values))
            SELECT r.key, (
                SELECT COALESCE(a.movie_group_key, a.movie_key)
                FROM assets a
                WHERE a.movie_key=r.key
                LIMIT 1
            )
            FROM requested r;
            """, bind: { stmt in
                for (offset, key) in batch.enumerated() {
                    self.bindText(stmt, Int32(offset + 1), key)
                }
            }) { stmt in
                guard let key = self.columnText(stmt, 0),
                      let group = self.columnText(stmt, 1) else { return }
                resolved[key] = group
            }
        }

        let unresolvedDirectGroups = keys.filter { resolved[$0] == nil }
        forEachQueryBatch(unresolvedDirectGroups) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            query("""
            SELECT DISTINCT movie_group_key FROM assets
            WHERE library='movies' AND kind='movie'
              AND movie_group_key IN (\(placeholders));
            """, bind: { stmt in
                for (offset, key) in batch.enumerated() {
                    self.bindText(stmt, Int32(offset + 1), key)
                }
            }) { stmt in
                guard let group = self.columnText(stmt, 0) else { return }
                resolved[group] = group
            }
        }

        let unresolvedAliases = keys.filter { resolved[$0] == nil }
        for (alias, group) in movieAliasGroups(for: unresolvedAliases) {
            resolved[alias] = group
        }
        return resolved
    }

    private func movieAliasGroups(for aliasIDs: [String]) -> [String: String] {
        guard !aliasIDs.isEmpty else { return [:] }
        var groups: [String: String] = [:]
        forEachQueryBatch(aliasIDs) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            query("""
            SELECT alias_id, group_key FROM movie_alias
            WHERE alias_id IN (\(placeholders));
            """, bind: { stmt in
                for (offset, aliasID) in batch.enumerated() {
                    self.bindText(stmt, Int32(offset + 1), aliasID)
                }
            }) { stmt in
                guard let aliasID = self.columnText(stmt, 0),
                      let group = self.columnText(stmt, 1) else { return }
                groups[aliasID] = group
            }
        }
        return groups
    }

    private func baseMovieItems(groupKeys: [String]) -> [String: GroupedMovieBase] {
        guard !groupKeys.isEmpty else { return [:] }
        var filesByGroup: [String: [MovieFileRow]] = [:]

        forEachQueryBatch(groupKeys) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            query("""
            SELECT COALESCE(movie_group_key, movie_key) AS resolved_group,
                   rel_path, basename, size, title, year, first_seen_at
            FROM assets
            WHERE library='movies' AND kind='movie'
              AND COALESCE(movie_group_key, movie_key) IN (\(placeholders))
            ORDER BY resolved_group, rel_path;
            """, bind: { stmt in
                for (offset, group) in batch.enumerated() {
                    self.bindText(stmt, Int32(offset + 1), group)
                }
            }) { stmt in
                guard let group = self.columnText(stmt, 0) else { return }
                let relPath = self.columnText(stmt, 1) ?? ""
                filesByGroup[group, default: []].append(MovieFileRow(
                    relPath: relPath,
                    basename: self.columnText(stmt, 2) ?? relPath,
                    size: sqlite3_column_int64(stmt, 3),
                    title: self.columnText(stmt, 4) ?? group,
                    year: self.columnOptInt(stmt, 5),
                    firstSeen: self.columnDouble(stmt, 6)
                ))
            }
        }

        return filesByGroup.reduce(into: [:]) { result, entry in
            let (group, files) = entry
            guard let representative = files.first else { return }
            var versions = files.map {
                Self.movieVersion(relPath: $0.relPath, basename: $0.basename, size: $0.size)
            }.sortedForPicker()
            if !versions.isEmpty { versions[0].isDefault = true }
            let year = files.compactMap(\.year).max()
            let item = MediaItem(
                id: ShareCatalogID.movie(group),
                title: representative.title,
                kind: .movie,
                productionYear: year,
                libraryID: ShareCatalogID.moviesLibrary,
                versions: versions,
                librarySortValues: .init(dateAdded: files.lazy.map(\.firstSeen).min().map(Date.init(timeIntervalSince1970:)))
            )
            result[group] = GroupedMovieBase(
                item: item,
                representativeID: ShareCatalogID.file(representative.relPath)
            )
        }
    }

    private func baseSeriesItems(keys: [String]) -> [String: MediaItem] {
        guard !keys.isEmpty else { return [:] }
        var result: [String: MediaItem] = [:]

        forEachQueryBatch(keys) { batch in
            let values = Array(repeating: "(?)", count: batch.count).joined(separator: ",")
            query("""
            WITH requested(key) AS (VALUES \(values))
            SELECT r.key, a.series_title, a.library, (
                SELECT b.year FROM assets b
                WHERE b.series_key=r.key AND b.kind='episode' AND b.year IS NOT NULL
                GROUP BY b.year ORDER BY COUNT(*) DESC, b.year ASC LIMIT 1
            )
            FROM requested r
            LEFT JOIN assets a ON a.rowid = (
                SELECT candidate.rowid FROM assets candidate
                WHERE candidate.series_key=r.key AND candidate.kind='episode'
                LIMIT 1
            );
            """, bind: { stmt in
                for (offset, key) in batch.enumerated() {
                    self.bindText(stmt, Int32(offset + 1), key)
                }
            }) { stmt in
                guard let key = self.columnText(stmt, 0),
                      let title = self.columnText(stmt, 1) else { return }
                let library = CatalogLibrary(
                    rawValue: self.columnText(stmt, 2) ?? "tv"
                ) ?? .tv
                result[key] = ShareCatalogReadProjection.seriesItem(
                    key: key,
                    title: title,
                    library: library,
                    year: self.columnOptInt(stmt, 3)
                )
            }
        }
        return result
    }

    private func baseSeasonItems(
        requests: [(seriesKey: String, season: Int)]
    ) -> [String: MediaItem] {
        guard !requests.isEmpty else { return [:] }
        let requestedBySeries = Dictionary(grouping: requests) { $0.seriesKey }
        var seriesRows: [String: (title: String, library: CatalogLibrary, seasons: Set<Int>)] = [:]

        forEachQueryBatch(Array(requestedBySeries.keys)) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            query("""
            SELECT series_key, COALESCE(season,1) AS s,
                   MIN(series_title) AS canonical_title,
                   MAX(CASE WHEN library='anime' THEN 1 ELSE 0 END) AS has_anime
            FROM assets
            WHERE series_key IN (\(placeholders)) AND kind='episode'
            GROUP BY series_key, COALESCE(season,1)
            ORDER BY series_key, s;
            """, bind: { stmt in
                for (offset, key) in batch.enumerated() {
                    self.bindText(stmt, Int32(offset + 1), key)
                }
            }) { stmt in
                guard let key = self.columnText(stmt, 0) else { return }
                var row = seriesRows[key] ?? (key, .tv, [])
                row.seasons.insert(Int(sqlite3_column_int64(stmt, 1)))
                if let title = self.columnText(stmt, 2) { row.title = title }
                if sqlite3_column_int64(stmt, 3) != 0 { row.library = .anime }
                seriesRows[key] = row
            }
        }

        var result: [String: MediaItem] = [:]
        for (key, requested) in requestedBySeries {
            guard let row = seriesRows[key] else { continue }
            for request in requested where row.seasons.contains(request.season) {
                let id = ShareCatalogID.season(key, request.season)
                result[id] = MediaItem(
                    id: id,
                    title: "Season \(request.season)",
                    kind: .season,
                    parentTitle: row.title,
                    seasonNumber: request.season,
                    seriesID: ShareCatalogID.series(key),
                    libraryID: ShareCatalogID.library(row.library)
                )
            }
        }
        return result
    }

    private func baseFileItems(relPaths: [String]) -> [String: MediaItem] {
        guard !relPaths.isEmpty else { return [:] }
        var result: [String: MediaItem] = [:]

        forEachQueryBatch(relPaths) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            query("""
            SELECT rel_path, title, kind, library, year, series_title, series_key, season, episode,
                   basename, size, first_seen_at
            FROM assets WHERE rel_path IN (\(placeholders));
            """, bind: { stmt in
                for (offset, relPath) in batch.enumerated() {
                    self.bindText(stmt, Int32(offset + 1), relPath)
                }
            }) { stmt in
                guard let relPath = self.columnText(stmt, 0) else { return }
                let kind = self.columnText(stmt, 2) ?? "movie"
                if kind == "episode" {
                    result[relPath] = ShareCatalogReadProjection.episodeItem(
                        from: stmt,
                        seriesKey: self.columnText(stmt, 6) ?? ""
                    )
                } else {
                    result[relPath] = MediaItem(
                        id: ShareCatalogID.file(relPath),
                        title: self.columnText(stmt, 1) ?? relPath,
                        kind: .movie,
                        productionYear: self.columnOptInt(stmt, 4),
                        libraryID: ShareCatalogID.moviesLibrary,
                        versions: [Self.movieVersion(
                            relPath: relPath,
                            basename: self.columnText(stmt, 9) ?? relPath,
                            size: sqlite3_column_int64(stmt, 10)
                        )]
                    )
                }
                if sqlite3_column_type(stmt, 11) != SQLITE_NULL {
                    result[relPath]?.librarySortValues = .init(dateAdded: Date(timeIntervalSince1970: self.columnDouble(stmt, 11)))
                }
            }
        }
        return result
    }

    func defaultMovieRelPath(forKey key: String) -> String? {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        guard db != nil else { return nil }
        let groupKey = resolvedMovieGroupKey(key)
        var best: (rel: String, height: Int, size: Int64)?
        query("""
        SELECT rel_path, basename, size FROM assets
        WHERE COALESCE(movie_group_key, movie_key)=?
          AND library='movies' AND kind='movie';
        """,
              bind: { self.bindText($0, 1, groupKey) }) { stmt in
            let rel = self.columnText(stmt, 0) ?? ""
            guard !ShareMediaParser.isExternalLinkFile(rel) else { return }
            let h = Self.resolutionHeight(fromName: self.columnText(stmt, 1) ?? "") ?? 0
            let sz = sqlite3_column_int64(stmt, 2)
            if best == nil || h > best!.height || (h == best!.height && sz > best!.size) {
                best = (rel, h, sz)
            }
        }
        return best?.rel
    }

    func canonicalItemID(_ id: String) -> String {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        guard db != nil else { return id }
        if let key = ShareCatalogID.movieKey(forMovieID: id) {
            return ShareCatalogID.movie(resolvedMovieGroupKey(key))
        }
        guard let rel = ShareCatalogID.relPath(forFileID: id) else { return id }
        var key: String?
        query("SELECT COALESCE(movie_group_key, movie_key) FROM assets WHERE rel_path=? AND kind='movie';",
              bind: { self.bindText($0, 1, rel) }) { stmt in key = self.columnText(stmt, 0) }
        if let key { return ShareCatalogID.movie(key) }
        if let group = movieAliasGroup(for: id) { return ShareCatalogID.movie(group) }
        return id
    }

    func watchStateAliases(for itemIDs: [String]) -> [String: String] {
        guard db != nil, !itemIDs.isEmpty else { return [:] }

        var aliases: [String: String] = [:]
        var canonicalByGroup: [String: String] = [:]
        for id in itemIDs {
            let canonical = canonicalItemID(id)
            aliases[id] = canonical
            aliases[canonical] = canonical
            if let group = ShareCatalogID.movieKey(forMovieID: canonical) {
                canonicalByGroup[group] = canonical
            }
        }

        let groups = Array(canonicalByGroup.keys)
        guard !groups.isEmpty else { return aliases }
        let placeholders = Array(repeating: "?", count: groups.count).joined(separator: ",")
        query("SELECT alias_id, group_key FROM movie_alias WHERE group_key IN (\(placeholders));",
              bind: { stmt in
                  for (offset, group) in groups.enumerated() {
                      self.bindText(stmt, Int32(offset + 1), group)
                  }
              }) { stmt in
            guard let alias = self.columnText(stmt, 0),
                  let group = self.columnText(stmt, 1),
                  let canonical = canonicalByGroup[group] else { return }
            let storedID = alias.hasPrefix("f:") ? alias : ShareCatalogID.movie(alias)
            aliases[storedID] = canonical
        }
        return aliases
    }

    func containsFileAsset(id: String) -> Bool {
        guard db != nil, let relPath = ShareCatalogID.relPath(forFileID: id) else { return false }
        var found = false
        query("SELECT 1 FROM assets WHERE rel_path=? LIMIT 1;",
              bind: { self.bindText($0, 1, relPath) }) { _ in found = true }
        return found
    }

    /// Saved Continue Watching entries, deep links and queued writes can still refer to a
    /// movie’s key from before adjacent years were grouped.
    func resolvedMovieGroupKey(_ key: String) -> String {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        guard db != nil else { return key }
        var resolved: String?
        query("""
        SELECT COALESCE(movie_group_key, movie_key) FROM assets
        WHERE library='movies' AND kind='movie' AND movie_key=? LIMIT 1;
        """, bind: { self.bindText($0, 1, key) }) { stmt in
            resolved = self.columnText(stmt, 0)
        }
        if let resolved { return resolved }
        query("""
        SELECT movie_group_key FROM assets
        WHERE library='movies' AND kind='movie' AND movie_group_key=? LIMIT 1;
        """, bind: { self.bindText($0, 1, key) }) { stmt in
            resolved = self.columnText(stmt, 0)
        }
        if let resolved { return resolved }
        return movieAliasGroup(for: key) ?? key
    }

    private func movieAliasGroup(for aliasID: String) -> String? {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        var group: String?
        query("SELECT group_key FROM movie_alias WHERE alias_id=? LIMIT 1;",
              bind: { self.bindText($0, 1, aliasID) }) { stmt in
            group = self.columnText(stmt, 0)
        }
        return group
    }

    private static func movieVersion(relPath: String, basename: String, size: Int64) -> MediaVersion {
        if ShareMediaParser.isExternalLinkFile(relPath) {
            return MediaVersion(id: relPath, fileName: basename, container: "strmlnk")
        }
        return MediaVersion(
            id: relPath,
            name: (basename as NSString).deletingPathExtension,
            fileName: basename,
            height: resolutionHeight(fromName: basename),
            sizeBytes: size > 0 ? size : nil,
            videoRange: videoRange(fromName: basename),
            container: (basename as NSString).pathExtension.lowercased()
        )
    }

    private static func resolutionHeight(fromName name: String) -> Int? {
        let l = name.lowercased()
        if l.contains("2160p") || l.contains("4k") || l.contains("uhd") { return 2160 }
        if l.contains("1440p") { return 1440 }
        if l.contains("1080p") || l.contains("1080i") { return 1080 }
        if l.contains("720p") { return 720 }
        if l.contains("576p") { return 576 }
        if l.contains("480p") { return 480 }
        return nil
    }

    private static func videoRange(fromName name: String) -> String? {
        let lower = name.lowercased()
        let compact = lower
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: " ", with: "")
        let tokens = lower.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if compact.contains("dolbyvision") || tokens.contains("dovi") || tokens.contains("dv") {
            return HDRRange.dolbyVision.rawValue
        }
        if compact.contains("hdr10+") || compact.contains("hdr10plus") || compact.contains("hdr10") {
            return HDRRange.hdr10.rawValue
        }
        if compact.contains("hlg") { return HDRRange.hlg.rawValue }
        return nil
    }

    // MARK: - Enrichment read overlay

    func pendingEnrichment(forItemID id: String, version: Int) -> PendingEnrichment? {
        enrichmentCandidate(forItemID: id, skippingUsableAt: version)
    }

    func enrichmentCandidate(forItemID id: String, skippingUsableAt version: Int? = nil) -> PendingEnrichment? {
        guard db != nil else { return nil }

        if let mkey = ShareCatalogID.movieKey(forMovieID: id) {
            let groupKey = resolvedMovieGroupKey(mkey)
            var rep: String?
            query("""
            SELECT MIN(rel_path) FROM assets
            WHERE COALESCE(movie_group_key, movie_key)=?
              AND library='movies' AND kind='movie';
            """,
                  bind: { self.bindText($0, 1, groupKey) }) { stmt in rep = self.columnText(stmt, 0) }
            guard let rep else { return nil }
            return enrichmentCandidate(forItemID: ShareCatalogID.file(rep), skippingUsableAt: version)
        }

        if ShareCatalogID.isSeries(id), let key = ShareCatalogID.seriesKey(forSeriesID: id) {
            let itemID = ShareCatalogID.series(key)
            if let version, enrichmentRepo.hasUsableEnrichment(itemID: itemID, version: version) { return nil }
            var out: PendingEnrichment?
            query("""
            SELECT series_title, library, MIN(first_seen_at) FROM assets WHERE series_key=?1 AND kind='episode' LIMIT 1;
            """,
                  bind: { self.bindText($0, 1, key) }) { stmt in
                guard sqlite3_column_type(stmt, 0) != SQLITE_NULL else { return }
                let lib = self.columnText(stmt, 1) ?? "tv"
                out = PendingEnrichment(
                    itemID: itemID,
                    title: self.columnText(stmt, 0) ?? key,
                    year: ShareCatalogID.seriesIdentityYear(key),
                    isMovie: false, isAnime: lib == "anime",
                    discoveredAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
                )
            }
            return out
        }

        if let relPath = ShareCatalogID.relPath(forFileID: id) {
            let itemID = ShareCatalogID.file(relPath)
            if let version, enrichmentRepo.hasUsableEnrichment(itemID: itemID, version: version) { return nil }
            var out: PendingEnrichment?
            query("SELECT title, year, kind, first_seen_at FROM assets WHERE rel_path=?;",
                  bind: { self.bindText($0, 1, relPath) }) { stmt in
                guard (self.columnText(stmt, 2) ?? "movie") == "movie" else { return }
                out = PendingEnrichment(
                    itemID: itemID,
                    title: self.columnText(stmt, 0) ?? relPath,
                    year: self.columnOptInt(stmt, 1),
                    isMovie: true, isAnime: ShareScanner.isAnimePath(relPath),
                    discoveredAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                )
            }
            return out
        }
        return nil
    }

    private func hydratedEnrichmentRecords(
        _ records: [String: EnrichmentRecord]
    ) -> [String: EnrichmentRecord] {
        guard !records.isEmpty else { return [:] }
        guard normalizedMetadataReady else {
            return records.mapValues { record in
                var legacy = record
                legacy.inferLegacyProvenanceForMissingFields()
                return legacy
            }
        }
        var provenanceByItem: [String: MetadataProvenance] = [:]
        forEachQueryBatch(records.keys.sorted()) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let sql = """
            SELECT item_id, field, source, value_json, source_url
            FROM metadata_values
            WHERE item_id IN (\(placeholders))
            ORDER BY item_id, field,
                     CASE WHEN source='legacyUnknown' THEN 1 ELSE 0 END,
                     COALESCE(refreshed_at, 0) DESC;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                for (offset, itemID) in batch.enumerated() {
                    bindText(stmt, Int32(offset + 1), itemID)
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let itemID = columnText(stmt, 0),
                          let record = records[itemID],
                          let fieldRaw = columnText(stmt, 1),
                          let sourceRaw = columnText(stmt, 2),
                          !sourceRaw.isEmpty,
                          let valueJSON = columnText(stmt, 3) else { continue }
                    let field = MetadataField(rawValue: fieldRaw)
                    var provenance = provenanceByItem[itemID] ?? MetadataProvenance()
                    guard provenance[field] == nil,
                          ShareCatalogReadProjection.metadataValueMatches(
                              field: field,
                              valueJSON: valueJSON,
                              record: record
                          ) else { continue }
                    provenance[field] = MetadataAttribution(
                        source: MetadataSource(rawValue: sourceRaw),
                        sourceURL: columnText(stmt, 4).flatMap(URL.init(string:))
                    )
                    provenanceByItem[itemID] = provenance
                }
            }
            sqlite3_finalize(stmt)
        }

        return records.reduce(into: [:]) { result, entry in
            let (itemID, record) = entry
            var hydrated = record
            hydrated.provenance = provenanceByItem[itemID] ?? MetadataProvenance()
            hydrated.inferLegacyProvenanceForMissingFields()
            result[itemID] = hydrated
        }
    }

    func enrichmentRow(itemID: String) -> EnrichmentRecord? {
        guard db != nil else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, """
        SELECT provider_ids_json, overview, genres_json, runtime, poster_url, backdrop_url, logo_url, title, \(castColumn)
        FROM enrichment WHERE item_id=?;
        """, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, itemID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        guard let record = ShareCatalogReadProjection.enrichmentRecord(fromColumns: stmt, startingAt: 0) else { return nil }
        return hydratedEnrichmentRecords([itemID: record])[itemID]
    }

    private func enrichmentKey(
        for item: MediaItem,
        movieRepresentativeIDs: [String: String]? = nil
    ) -> String? {
        switch item.kind {
        case .series:
            return item.id
        case .movie:
            return movieRepresentativeIDs?[item.id] ?? movieEnrichmentKey(forID: item.id)
        case .season, .episode:
            return item.seriesID
        default:
            return nil
        }
    }

    private func withEnrichment(
        _ items: [MediaItem],
        movieRepresentativeIDs: [String: String]? = nil
    ) -> [MediaItem] {
        let keyed = items.map {
            ($0, enrichmentKey(for: $0, movieRepresentativeIDs: movieRepresentativeIDs))
        }
        let itemIDs = Array(Set(keyed.compactMap { $0.1 })).sorted()
        guard !itemIDs.isEmpty else { return withLocalOverlay(items) }
        var records: [String: EnrichmentRecord] = [:]
        forEachQueryBatch(itemIDs) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
            SELECT item_id, provider_ids_json, overview, genres_json, runtime,
                   poster_url, backdrop_url, logo_url, title, \(castColumn)
            FROM enrichment WHERE item_id IN (\(placeholders));
            """, -1, &stmt, nil) == SQLITE_OK else { return }
            for (offset, itemID) in batch.enumerated() {
                bindText(stmt, Int32(offset + 1), itemID)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let itemID = columnText(stmt, 0),
                      let record = ShareCatalogReadProjection.enrichmentRecord(
                          fromColumns: stmt,
                          startingAt: 1
                      ) else { continue }
                records[itemID] = record
            }
            sqlite3_finalize(stmt)
        }
        let hydrated = hydratedEnrichmentRecords(records)
        return withLocalOverlay(keyed.map { item, itemID in
            guard let itemID, let record = hydrated[itemID] else { return item }
            return ShareCatalogReadProjection.applyEnrichment(item, record)
        }, artworkKeys: movieRepresentativeIDs)
    }

    private func withLocalOverlay(
        _ items: [MediaItem],
        artworkKeys: [String: String]? = nil
    ) -> [MediaItem] {
        let items = withExternalSourceInventory(items)
        guard normalizedMetadataReady, hasAnyLocalMetadata() else {
            return withLocalArtwork(items, artworkKeys: artworkKeys)
        }

        let keyed = items.map { item in (item, localMetadataKey(for: item, precomputed: artworkKeys)) }
        let itemIDs = Array(Set(keyed.compactMap { $0.1 })).sorted()
        guard !itemIDs.isEmpty else { return withLocalArtwork(items, artworkKeys: artworkKeys) }
        let rows = localMetadataRows(itemIDs: itemIDs)
        guard !rows.isEmpty else { return withLocalArtwork(items, artworkKeys: artworkKeys) }
        return withLocalArtwork(keyed.map { item, key in
            guard let key, let fields = rows[key], !fields.isEmpty else { return item }
            return ShareCatalogReadProjection.applyLocalMetadata(item, fields)
        }, artworkKeys: artworkKeys)
    }

    private func withExternalSourceInventory(_ items: [MediaItem]) -> [MediaItem] {
        let keys = Array(Set(items.filter { $0.versions.isEmpty }.compactMap {
            ShareCatalogID.movieKey(forMovieID: $0.id)
        }))
        var linkGroups: [String] = []
        forEachQueryBatch(keys) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            query("""
            SELECT DISTINCT COALESCE(movie_group_key, movie_key) FROM assets
            WHERE COALESCE(movie_group_key, movie_key) IN (\(placeholders))
              AND LOWER(rel_path) LIKE '%.strmlnk';
            """, bind: { statement in
                for (offset, key) in batch.enumerated() {
                    self.bindText(statement, Int32(offset + 1), key)
                }
            }) { statement in
                if let key = self.columnText(statement, 0) { linkGroups.append(key) }
            }
        }
        let grouped = baseMovieItems(groupKeys: linkGroups)
        return items.map { item in
            guard item.versions.isEmpty else { return item }
            var copy = item
            if let key = ShareCatalogID.movieKey(forMovieID: item.id) {
                copy.versions = grouped[key]?.item.versions ?? []
            } else if let path = ShareCatalogID.relPath(forFileID: item.id),
                      ShareMediaParser.isExternalLinkFile(path) {
                copy.versions = [Self.movieVersion(
                    relPath: path, basename: (path as NSString).lastPathComponent, size: 0
                )]
            }
            return copy
        }
    }

    private func withLocalArtwork(
        _ items: [MediaItem],
        artworkKeys: [String: String]? = nil
    ) -> [MediaItem] {
        guard normalizedMetadataReady, !items.isEmpty else { return items }
        let keyed = items.map { (item: $0, key: localArtworkKey(for: $0, precomputed: artworkKeys)) }
        let keys = Array(Set(keyed.flatMap { entry -> [String] in
            var keys = entry.key.map { [$0] } ?? []
            if entry.item.kind == .episode, let seriesID = entry.item.seriesID {
                keys.append(seriesID)
            }
            return keys
        })).sorted()
        guard !keys.isEmpty else { return items }
        var selections: [String: [ArtworkSelection]] = [:]
        forEachQueryBatch(keys) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            query("""
            SELECT item_id,value_json FROM metadata_values
            WHERE source='localArtwork' AND field LIKE 'artwork.%' AND item_id IN (\(placeholders))
            ORDER BY item_id,field;
            """, bind: { statement in
                for (offset, key) in batch.enumerated() {
                    self.bindText(statement, Int32(offset + 1), key)
                }
            }) { statement in
                guard let itemID = self.columnText(statement, 0),
                      let json = self.columnText(statement, 1),
                      let selection = CatalogJSON.decode(ArtworkSelection.self, json) else { return }
                selections[itemID, default: []].append(selection)
            }
        }
        return keyed.map { item, key in
            var values = key.flatMap { selections[$0] } ?? []
            if item.kind == .episode,
               let seriesID = item.seriesID,
               let seriesPoster = selections[seriesID]?.first(where: { $0.placement == .poster }) {
                values.append(
                    ArtworkSelection(
                        placement: .seriesPoster,
                        references: seriesPoster.references
                    )
                )
            }
            return ShareCatalogReadProjection.applyLocalArtwork(
                item,
                values,
                metadataConfig: metadataConfig
            )
        }
    }

    private func localArtworkKey(
        for item: MediaItem,
        precomputed: [String: String]? = nil
    ) -> String? {
        guard item.kind == .movie else { return item.id }
        return precomputed?[item.id] ?? movieEnrichmentKey(forID: item.id)
    }

    private func hasAnyLocalMetadata() -> Bool {
        if let cached = localMetadataPresence.cached { return cached }
        guard db != nil else { return false }
        var found = false
        query("SELECT 1 FROM metadata_values WHERE source IN ('localNFO','filename') LIMIT 1;") { _ in found = true }
        localMetadataPresence.cached = found
        return found
    }

    private func localMetadataKey(
        for item: MediaItem,
        precomputed: [String: String]? = nil
    ) -> String? {
        switch item.kind {
        case .movie:
            return precomputed?[item.id] ?? movieEnrichmentKey(forID: item.id)
        case .series, .episode:
            return item.id
        case .season:
            return item.seriesID
        default:
            return nil
        }
    }

    private func localMetadataRows(itemIDs: [String]) -> [String: [MetadataField: ShareCatalogReadProjection.LocalFieldRow]] {
        guard !itemIDs.isEmpty, db != nil else { return [:] }
        var out: [String: [MetadataField: ShareCatalogReadProjection.LocalFieldRow]] = [:]
        forEachQueryBatch(itemIDs) { batch in
            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, """
            SELECT item_id, field, source, value_json FROM metadata_values
            WHERE item_id IN (\(placeholders)) AND source IN ('localNFO','filename')
            ORDER BY item_id, field, CASE WHEN source='localNFO' THEN 0 ELSE 1 END;
            """, -1, &stmt, nil) == SQLITE_OK else { return }
            for (offset, itemID) in batch.enumerated() {
                bindText(stmt, Int32(offset + 1), itemID)
            }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let itemID = columnText(stmt, 0),
                      let fieldRaw = columnText(stmt, 1),
                      let sourceRaw = columnText(stmt, 2),
                      let valueJSON = columnText(stmt, 3) else { continue }
                let field = MetadataField(rawValue: fieldRaw)
                var perItem = out[itemID] ?? [:]
                guard perItem[field] == nil else { continue }
                perItem[field] = ShareCatalogReadProjection.LocalFieldRow(
                    source: MetadataSource(rawValue: sourceRaw),
                    valueJSON: valueJSON
                )
                out[itemID] = perItem
            }
            sqlite3_finalize(stmt)
        }
        return out
    }

    private func movieEnrichmentKey(forID id: String) -> String {  // l10n:content — SQL query text embedded in the function body, not user-facing prose
        guard let mkey = ShareCatalogID.movieKey(forMovieID: id) else { return id }
        let groupKey = resolvedMovieGroupKey(mkey)
        var rep: String?
        query("""
        SELECT 'f:' || MIN(rel_path) FROM assets
        WHERE COALESCE(movie_group_key, movie_key)=?
          AND library='movies' AND kind='movie';
        """,
              bind: { self.bindText($0, 1, groupKey) }) { stmt in rep = self.columnText(stmt, 0) }
        return rep ?? id
    }

    // MARK: - Assets-count query intents

    func metadataCountPerSource() -> [MetadataSource: Int] {
        guard db != nil else { return [:] }
        var result: [MetadataSource: Int] = [:]
        query("SELECT source, COUNT(*) FROM metadata_values GROUP BY source;") { stmt in
            guard let raw = self.columnText(stmt, 0) else { return }
            result[MetadataSource(rawValue: raw)] = Int(sqlite3_column_int64(stmt, 1))
        }
        return result
    }

    private func count(where clause: String?) -> Int {
        guard db != nil else { return 0 }
        let sql = "SELECT COUNT(*) FROM assets" + (clause.map { " WHERE \($0)" } ?? "") + ";"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    private func distinctSeriesCount(library: CatalogLibrary) -> Int {
        guard db != nil else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(DISTINCT series_key) FROM assets WHERE library=? AND kind='episode' AND series_key IS NOT NULL;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, library.rawValue)
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    private func forEachQueryBatch<Value>(
        _ values: [Value],
        _ body: (ArraySlice<Value>) -> Void
    ) {
        var start = values.startIndex
        while start < values.endIndex {
            let end = values.index(
                start,
                offsetBy: Self.browseHydrationBatchSize,
                limitedBy: values.endIndex
            ) ?? values.endIndex
            body(values[start..<end])
            start = end
        }
    }

    // MARK: - Small SQLite helpers

    private func query(_ sql: String, bind: (OpaquePointer?) -> Void = { _ in }, row: (OpaquePointer?) -> Void) {
        connection.query(sql, bind: bind, row: row)
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        CatalogConnection.bindText(stmt, idx, value)
    }
    private func columnText(_ stmt: OpaquePointer?, _ idx: Int32) -> String? {
        CatalogConnection.columnText(stmt, idx)
    }
    private func columnDouble(_ stmt: OpaquePointer?, _ idx: Int32) -> Double {
        CatalogConnection.columnDouble(stmt, idx)
    }
    private func columnOptInt(_ stmt: OpaquePointer?, _ idx: Int32) -> Int? {
        CatalogConnection.columnOptInt(stmt, idx)
    }
}
