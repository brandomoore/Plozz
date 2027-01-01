import Foundation
import SQLite3
import CoreModels

struct ShareSeriesReconciler {
    let connection: CatalogConnection

    struct Outcome {
        var ok: Bool
        var mergedCanonicalIDs: [String]
    }

    private enum MergeResult {
        case noop
        case merged
        case failed
    }

    private static let strongIDNamespaces = ["Tvdb", "Imdb", "Tmdb"]

    func reconcileSeriesByStrongID(
        key: String,
        ids: [String: String],
        resolvedTitle: String?
    ) -> Outcome {
        var mergedCanonicalIDs: [String] = []
        guard connection.db != nil else { return Outcome(ok: false, mergedCanonicalIDs: mergedCanonicalIDs) }
        let myStrong = Self.strongIDNamespaces.compactMap { ns -> (String, String)? in
            guard let v = ids[ns], !v.isEmpty else { return nil }
            return (ns.lowercased(), v.lowercased())
        }
        guard !myStrong.isEmpty else { return Outcome(ok: true, mergedCanonicalIDs: mergedCanonicalIDs) }
        let mySet = Set(myStrong.map { "\($0.0):\($0.1)" })

        var candidates: [String] = []
        var resolvedIDs = [key: ids]
        connection.query("SELECT item_id, provider_ids_json FROM enrichment WHERE item_id LIKE 'series:%';") { stmt in
            guard let itemID = CatalogConnection.columnText(stmt, 0),
                  let k = ShareCatalogID.seriesKey(forSeriesID: itemID), k != key,
                  let json = CatalogConnection.columnText(stmt, 1),
                  let other = CatalogJSON.decode([String: String].self, json) else { return }
            let otherSet = Set(Self.strongIDNamespaces.compactMap { ns -> String? in
                guard let v = other[ns], !v.isEmpty else { return nil }
                return "\(ns.lowercased()):\(v.lowercased())"
            })
            if !mySet.isDisjoint(with: otherSet) {
                candidates.append(k)
                resolvedIDs[k] = other
            }
        }
        guard !candidates.isEmpty else { return Outcome(ok: true, mergedCanonicalIDs: mergedCanonicalIDs) }

        let myTitle = seriesDisplayTitle(forKey: key)
        candidates = candidates.filter { ShareTitleSimilarity.titlesNearlyIdentical(myTitle, seriesDisplayTitle(forKey: $0)) }
        if ShareCatalogID.seriesIdentityYear(key) == nil,
           Set(candidates.compactMap(ShareCatalogID.seriesIdentityYear)).count > 1 {
            return Outcome(ok: true, mergedCanonicalIDs: [])
        }
        let group = [key] + candidates
        let identities = group.reduce(into: [String: FolderIdentity]()) {
            $0[$1] = folderIdentity(forKey: $1, resolvedIDs: resolvedIDs[$1] ?? [:])
        }
        func folderTagsConflict(_ a: String, _ b: String) -> Bool {
            guard let a = identities[a], let b = identities[b] else { return false }
            return a.conflicts(with: b)
        }
        candidates.removeAll { other in
            group.contains { folderTagsConflict(key, $0) != folderTagsConflict(other, $0) }
        }
        var current = key
        for other in candidates {
            // A provider's title search can assign the same ID to different remakes, so
            // conflicting explicit years or folder tags outweigh a shared ID.
            if let year = ShareCatalogID.seriesIdentityYear(current),
               let otherYear = ShareCatalogID.seriesIdentityYear(other), year != otherYear { continue }
            let (canonical, loser) = chooseCanonicalSeries(current, other, resolvedTitle: resolvedTitle)
            switch mergeSeries(loser: loser, into: canonical) {
            case .noop:
                continue
            case .merged:
                current = canonical
                mergedCanonicalIDs.append(ShareCatalogID.series(canonical))
            case .failed:
                return Outcome(ok: false, mergedCanonicalIDs: mergedCanonicalIDs)
            }
        }
        return Outcome(ok: true, mergedCanonicalIDs: mergedCanonicalIDs)
    }

    func seriesMergeMap() -> [String: String] {
        var map: [String: String] = [:]
        connection.query("SELECT alias_key, canonical_key FROM series_merge;") { stmt in
            guard let a = CatalogConnection.columnText(stmt, 0), let c = CatalogConnection.columnText(stmt, 1) else { return }
            map[a] = c
        }
        return map
    }

    static func resolveAlias(_ key: String, in map: [String: String]) -> String {
        var current = key
        var seen = Set<String>()
        while let next = map[current], next != current, seen.insert(current).inserted {
            current = next
        }
        return current
    }

    private struct FolderIdentity {
        let tags: [String: String]
        let ids: [String: String]

        func conflicts(with other: Self) -> Bool {
            Set(tags.keys).union(other.tags.keys).contains { namespace in
                guard let mine = ids[namespace], let theirs = other.ids[namespace] else { return false }
                return mine != theirs
            }
        }
    }

    private func folderIdentity(forKey key: String, resolvedIDs: [String: String]) -> FolderIdentity {
        var tagged: [[String: String]] = []
        connection.query("""
        SELECT DISTINCT explicit_ids_json FROM assets
        WHERE series_key=? AND kind='episode' AND explicit_ids_json IS NOT NULL;
        """, bind: { CatalogConnection.bindText($0, 1, key) }) { stmt in
            guard let json = CatalogConnection.columnText(stmt, 0),
                  let ids = CatalogJSON.decode([String: String].self, json) else { return }
            tagged.append(ids)
        }
        let tags = ShareExplicitIDPolicy.unambiguous(tagged).filter { tag in
            Self.strongIDNamespaces.contains { $0.lowercased() == tag.key }
        }
        let ids = ShareExplicitIDPolicy.unambiguous([resolvedIDs]).merging(tags) { _, tag in tag }
        return FolderIdentity(tags: tags, ids: ids)
    }

    // MARK: - Canonical selection

    private func seriesDisplayTitle(forKey key: String) -> String {  // l10n:content — media title parsed from filenames, not user-facing prose
        var title = key
        connection.query("""
        SELECT series_title FROM assets
        WHERE series_key=? AND kind='episode' AND series_title IS NOT NULL AND series_title <> ''
        LIMIT 1;
        """, bind: { CatalogConnection.bindText($0, 1, key) }) { stmt in title = CatalogConnection.columnText(stmt, 0) ?? key }
        return title
    }

    private func chooseCanonicalSeries(_ a: String, _ b: String, resolvedTitle: String?) -> (String, String) {
        // Keep the dated key so an undated copy cannot link two differently dated series
        // across successive merges.
        if ShareCatalogID.seriesIdentityYear(a) != nil, ShareCatalogID.seriesIdentityYear(b) == nil { return (a, b) }
        if ShareCatalogID.seriesIdentityYear(b) != nil, ShareCatalogID.seriesIdentityYear(a) == nil { return (b, a) }
        if let resolved = resolvedTitle.map({ MediaItemIdentity.normalizedTitle($0) }), !resolved.isEmpty {
            let na = MediaItemIdentity.normalizedTitle(seriesDisplayTitle(forKey: a))
            let nb = MediaItemIdentity.normalizedTitle(seriesDisplayTitle(forKey: b))
            if na == resolved, nb != resolved { return (a, b) }
            if nb == resolved, na != resolved { return (b, a) }
        }
        let ea = seriesEpisodeCount(a), eb = seriesEpisodeCount(b)
        if ea != eb { return ea > eb ? (a, b) : (b, a) }
        return a <= b ? (a, b) : (b, a)
    }

    private func seriesEpisodeCount(_ key: String) -> Int {
        var n = 0
        connection.query("SELECT COUNT(*) FROM assets WHERE series_key=? AND kind='episode';",
              bind: { CatalogConnection.bindText($0, 1, key) }) { stmt in n = Int(sqlite3_column_int64(stmt, 0)) }
        return n
    }

    private func mergeSeries(loser: String, into canonical: String) -> MergeResult {
        guard loser != canonical else { return .noop }
        let loserID = ShareCatalogID.series(loser)
        let merged = connection.runUpdate("UPDATE assets SET series_key=? WHERE series_key=?;") {
            CatalogConnection.bindText($0, 1, canonical)
            CatalogConnection.bindText($0, 2, loser)
        } && connection.runUpdate("INSERT OR REPLACE INTO series_merge(alias_key, canonical_key) VALUES (?,?);") {
            CatalogConnection.bindText($0, 1, loser)
            CatalogConnection.bindText($0, 2, canonical)
        } && connection.runUpdate("UPDATE series_merge SET canonical_key=? WHERE canonical_key=?;") {
            CatalogConnection.bindText($0, 1, canonical)
            CatalogConnection.bindText($0, 2, loser)
        } && connection.runUpdate("""
            INSERT OR IGNORE INTO metadata_values(
              item_id, field, source, value_json, source_url,
              source_revision, refreshed_at, expires_at
            )
            SELECT ?, field, source, value_json, source_url,
                   source_revision, refreshed_at, expires_at
            FROM metadata_values
            WHERE item_id=? AND source IN ('localNFO','filename');
            """) {
            CatalogConnection.bindText($0, 1, ShareCatalogID.series(canonical))
            CatalogConnection.bindText($0, 2, loserID)
        } && connection.runUpdate("""
            UPDATE local_metadata_files SET associated_item_id=?
            WHERE associated_item_id=?;
            """) {
            CatalogConnection.bindText($0, 1, ShareCatalogID.series(canonical))
            CatalogConnection.bindText($0, 2, loserID)
        } && connection.runUpdate("DELETE FROM enrichment WHERE item_id=?;") {
            CatalogConnection.bindText($0, 1, loserID)
        } && connection.runUpdate("DELETE FROM metadata_values WHERE item_id=?;") {
            CatalogConnection.bindText($0, 1, loserID)
        } && connection.runUpdate("DELETE FROM metadata_enrichment_state WHERE item_id=?;") {
            CatalogConnection.bindText($0, 1, loserID)
        }
        return merged ? .merged : .failed
    }
}
