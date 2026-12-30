import Foundation

public enum MediaIdentity: Hashable, Sendable, Codable {
    case external(source: String, value: String)
    case title(normalizedTitle: String, year: Int?, kind: MediaItemKind)
    /// Persisted snapshots can contain this case, but raw item IDs are unique only within a
    /// physical server.
    case sameItemID(String)
}

public enum MediaItemIdentity {
    public static let strongExternalNamespaces: [(namespace: ProviderIDNamespace, canonical: String)] = [
        (.imdb, "imdb"),
        (.tmdb, "tmdb"),
        (.tvdb, "tvdb"),
        (.tvmaze, "tvmaze"),
        (.aniList, "anilist"),
        (.myAnimeList, "myanimelist"),
        (.aniDB, "anidb")
    ]

    public static let strongExternalSources = strongExternalNamespaces.map(\.canonical)

    public static func externalIdentitiesConflict(
        _ lhs: [MediaIdentity],
        _ rhs: [MediaIdentity]
    ) -> Bool {
        func valuesByNamespace(_ identities: [MediaIdentity]) -> [String: Set<String>] {
            var result: [String: Set<String>] = [:]
            for case let .external(source, value) in identities {
                result[source, default: []].insert(value)
            }
            return result
        }
        let left = valuesByNamespace(lhs)
        let right = valuesByNamespace(rhs)
        return left.contains { namespace, values in
            guard let other = right[namespace] else { return false }
            let comparableLeft = values.subtracting(left["series-\(namespace)"] ?? [])
            let comparableRight = other.subtracting(right["series-\(namespace)"] ?? [])
            return !comparableLeft.isEmpty && !comparableRight.isEmpty
                && comparableLeft.isDisjoint(with: comparableRight)
        }
    }

    public static func hasStrongRetargetIdentity(_ item: MediaItem) -> Bool {
        guard item.kind != .collection, !item.isPersonalVideo else { return false }
        let hasStrongExternal = strongExternalNamespaces.contains {
            item.providerIDs.providerID($0.namespace) != nil
        }
        if hasStrongExternal { return true }
        guard let plexGuid = item.providerIDs["PlexGuid"]?
            .trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !plexGuid.isEmpty
    }

    /// Adding a title key alongside a strong ID can transitively merge unrelated works that
    /// share a name and year.
    public static func identities(for item: MediaItem) -> [MediaIdentity] {
        guard item.kind != .collection, !item.isPersonalVideo else { return [] }
        var result: [MediaIdentity] = []

        for entry in strongExternalNamespaces {
            if let value = item.providerIDs.providerID(entry.namespace) {
                guard let source = externalSource(
                    entry.canonical,
                    for: item
                ) else { continue }
                result.append(.external(source: source, value: value.lowercased()))
            }
        }

        if let plexGuid = item.providerIDs["PlexGuid"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !plexGuid.isEmpty {
            if let source = externalSource("plexguid", for: item) {
                result.append(.external(source: source, value: plexGuid.lowercased()))
            }
        }

        result.append(contentsOf: seriesEpisodeIdentities(for: item))

        if result.isEmpty, let titleIdentity = titleIdentity(for: item) {
            result.append(titleIdentity)
        }
        return result
    }

    /// Plex and file shares can repeat a show's external IDs on every episode, so even strong
    /// IDs need season and episode numbers.
    private static func externalSource(
        _ canonical: String,
        for item: MediaItem
    ) -> String? {
        guard item.kind == .episode else { return canonical }
        guard let season = item.seasonNumber,
              let episode = item.episodeNumber else { return nil }
        return "\(canonical):s\(season)e\(episode)"
    }

    private static func titleIdentity(for item: MediaItem) -> MediaIdentity? {
        guard item.kind == .movie else { return nil }
        guard let year = item.productionYear else { return nil }
        let normalized = normalizedTitle(item.title)
        guard !normalized.isEmpty else { return nil }
        return .title(normalizedTitle: normalized, year: year, kind: item.kind)
    }

    private static func seriesEpisodeIdentities(
        for item: MediaItem
    ) -> [MediaIdentity] {
        guard item.kind == .episode,
              let season = item.seasonNumber,
              let episode = item.episodeNumber else { return [] }
        return seriesIdentities(for: item).compactMap {
            guard case .external(let source, let value) = $0 else { return nil }
            return .external(source: "series-\(source):s\(season)e\(episode)", value: value)
        }
    }

    public static func seriesIdentities(for item: MediaItem) -> [MediaIdentity] {
        guard item.kind == .episode else { return [] }
        let namespaces: [(ProviderIDNamespace, String)] = [
            (.seriesImdb, "imdb"),
            (.seriesTmdb, "tmdb"),
            (.seriesTvdb, "tvdb"),
            (.seriesTvmaze, "tvmaze"),
            (.seriesAniList, "anilist"),
            (.seriesMal, "myanimelist"),
            (.seriesAniDB, "anidb")
        ]
        return namespaces.compactMap { namespace, canonical in
            guard let value = item.providerIDs.providerID(namespace) else {
                return nil
            }
            return .external(
                source: canonical,
                value: value.lowercased()
            )
        }
    }

    public static func titlesPlausiblyContradict(
        titleA: String,
        yearA: Int?,
        kindA: MediaItemKind,
        titleB: String,
        yearB: Int?,
        kindB: MediaItemKind
    ) -> Bool {
        guard kindA == kindB, kindA == .movie || kindA == .series else { return false }

        if kindA == .series {
            guard let ya = yearA, let yb = yearB else { return false }
            return abs(ya - yb) >= largeProductionYearGap
        }

        let a = normalizedTitle(titleA)
        let b = normalizedTitle(titleB)
        guard !a.isEmpty, !b.isEmpty else { return false }

        let yearsCorroborate: Bool
        let yearsConflict: Bool
        if let ya = yearA, let yb = yearB {
            let gap = abs(ya - yb)
            yearsCorroborate = gap <= 1
            yearsConflict = gap > 1
        } else {
            yearsCorroborate = false
            yearsConflict = false
        }

        if a == b { return false }
        if normalizedTitlesCompatible(a, b) {
            return yearsConflict
        }
        return !yearsCorroborate
    }

    static let largeProductionYearGap = 5

    public static func normalizedTitlesCompatible(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        return a.hasPrefix(b + " ") || b.hasPrefix(a + " ")
    }

    public static func normalizedTitle(_ raw: String) -> String {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let stripped = folded.unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : " "
        }
        return String(stripped)
            .split(separator: " ", omittingEmptySubsequences: true)
            .joined(separator: " ")
    }
}
