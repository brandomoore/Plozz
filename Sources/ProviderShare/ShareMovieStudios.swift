import CoreModels
import Foundation
import SQLite3

/// Owned by one catalog actor; never shared across databases or reopened handles.
final class ShareStudioFacetCache {
    var snapshot: (writes: Int64, dataVersion: Int64, names: [String])?
}

extension CatalogReadQueries {
    // Start from persisted studio fields, not every asset or every metadata field.
    // As on the movie grid, only the representative file's winning field is visible.
    private static let studioMembership = """
        SELECT \(CatalogConnection.searchMovieID) AS movie_id, a.sort_title,
               trim(name.value) AS studio
        FROM metadata_values v
        CROSS JOIN json_each(CASE WHEN json_valid(v.value_json) THEN v.value_json ELSE '[]' END) name
        CROSS JOIN assets a ON a.rel_path=substr(v.item_id, 3) AND v.item_id='f:' || a.rel_path
        WHERE v.field='studios' AND v.source IN ('localNFO','filename')
          AND typeof(name.key)='integer' AND name.type='text' AND trim(name.value)!=''
          AND NOT EXISTS (SELECT 1 FROM json_each(name.json) entry WHERE entry.type!='text')
          AND a.library='movies' AND a.kind='movie'
          AND NOT EXISTS (
            SELECT 1 FROM metadata_values n
            WHERE v.source='filename' AND n.item_id=v.item_id AND n.field='studios' AND n.source='localNFO'
          )
          AND NOT EXISTS (
            SELECT 1 FROM assets earlier
            WHERE earlier.library='movies' AND earlier.kind='movie'
              AND COALESCE(earlier.movie_group_key, earlier.movie_key, earlier.rel_path)
                  =COALESCE(a.movie_group_key, a.movie_key, a.rel_path)
              AND earlier.rel_path<a.rel_path
          )
        """

    func movieStudios(matching query: String, cache: ShareStudioFacetCache) throws -> [LibraryStudio] {
        guard normalizedMetadataReady, !query.isEmpty, let db = connection.db else { return [] }
        try Task.checkCancellation()
        // total_changes covers this writer; data_version covers commits on other connections.
        // Consecutive keystrokes need only the distinct names, never a library re-read.
        let writes = sqlite3_total_changes64(db)
        var dataVersion: Int64?
        connection.query("PRAGMA data_version") { dataVersion = sqlite3_column_int64($0, 0) }
        guard let dataVersion else { throw AppError.invalidResponse }
        let names: [String]
        if let snapshot = cache.snapshot, snapshot.writes == writes, snapshot.dataVersion == dataVersion {
            names = snapshot.names
        } else {
            var fresh: [String] = []
            let complete = connection.cancellableRead("""
                WITH membership AS (\(Self.studioMembership))
                SELECT MIN(studio) FROM membership GROUP BY studio COLLATE NOCASE ORDER BY studio COLLATE NOCASE;
                """, bind: { _ in }) { row in
                    if let name = CatalogConnection.columnText(row, 0) { fresh.append(name) }
                    return true
                }
            try Task.checkCancellation()
            guard complete else { throw AppError.invalidResponse }
            cache.snapshot = (writes, dataVersion, fresh)
            names = fresh
        }
        return names.compactMap { name in
            guard name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil else {
                return nil
            }
            return LibraryStudio(id: name, name: name)
        }
    }

    func studioMovies(_ studio: LibraryStudio, page: PageRequest) throws -> MediaPage {
        guard page.startIndex >= 0, page.limit > 0, page.sort.field == .name, page.filters.isEmpty else {
            throw AppError.invalidResponse
        }
        var total = 0
        var ids: [String] = []
        if normalizedMetadataReady {
            let direction = page.sort.direction == .ascending ? "ASC" : "DESC"
            let complete = connection.cancellableRead("""
                WITH membership AS (\(Self.studioMembership)),
                hits AS (SELECT DISTINCT movie_id, sort_title FROM membership WHERE studio=?1 COLLATE NOCASE),
                slice AS (SELECT * FROM hits ORDER BY sort_title \(direction), movie_id LIMIT ?2 OFFSET ?3)
                SELECT n, slice.movie_id FROM (SELECT COUNT(*) AS n FROM hits) LEFT JOIN slice ON 1
                ORDER BY slice.sort_title \(direction), slice.movie_id;
                """, bind: {
                    CatalogConnection.bindText($0, 1, studio.id)
                    sqlite3_bind_int64($0, 2, Int64(page.limit))
                    sqlite3_bind_int64($0, 3, Int64(page.startIndex))
                }) { row in
                    total = Int(sqlite3_column_int64(row, 0))
                    if let id = CatalogConnection.columnText(row, 1) { ids.append(id) }
                    return true
                }
            try Task.checkCancellation()
            guard complete else { throw AppError.invalidResponse }
        }
        let hydrated = browseItems(ids: ids)
        let items = ids.compactMap { hydrated[$0] }
        try Task.checkCancellation()
        guard items.map(\.id) == ids, items.allSatisfy({ $0.kind == .movie && $0.libraryID == ShareCatalogID.moviesLibrary })
        else { throw AppError.invalidResponse }
        return MediaPage(items: items, startIndex: page.startIndex, totalCount: total)
    }
}
