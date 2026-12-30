import Foundation

public enum ProviderIDNamespace: String, Codable, Hashable, Sendable, CaseIterable {
    case imdb
    case tmdb
    case tvdb
    case tvmaze
    case aniList
    case myAnimeList
    case aniDB
    /// Plex Discover omits external IDs, so its server-independent Plex GUID is the only strong
    /// ID on a Watchlist row.
    case plexGuid
    case wetrakr

    case seriesImdb
    case seriesTmdb
    case seriesTvdb
    case seriesTvmaze
    case seriesAniList
    case seriesMal
    case seriesAniDB

    case musicBrainzReleaseGroup
    case musicBrainzRelease
    case musicBrainzTrack
    case musicBrainzArtist

    public var canonicalKey: String {
        switch self {
        case .imdb: return "Imdb"
        case .tmdb: return "Tmdb"
        case .tvdb: return "Tvdb"
        case .tvmaze: return "TvMaze"
        case .aniList: return "AniList"
        case .myAnimeList: return "Mal"
        case .aniDB: return "AniDB"
        case .plexGuid: return "PlexGuid"
        case .wetrakr: return "Wetrakr"
        case .seriesImdb: return "SeriesImdb"
        case .seriesTmdb: return "SeriesTmdb"
        case .seriesTvdb: return "SeriesTvdb"
        case .seriesTvmaze: return "SeriesTvMaze"
        case .seriesAniList: return "SeriesAniList"
        case .seriesMal: return "SeriesMal"
        case .seriesAniDB: return "SeriesAniDB"
        case .musicBrainzReleaseGroup: return "MusicBrainzReleaseGroup"
        case .musicBrainzRelease: return "MusicBrainzRelease"
        case .musicBrainzTrack: return "MusicBrainzTrack"
        case .musicBrainzArtist: return "MusicBrainzArtist"
        }
    }

    fileprivate var aliases: [String] {
        switch self {
        case .imdb: return ["imdb", "imdbid"]
        case .tmdb: return ["tmdb", "tmdbid", "themoviedb", "themoviedbcom", "moviedb"]
        case .tvdb: return ["tvdb", "thetvdb", "tvdbid", "thetvdbcom"]
        case .tvmaze: return ["tvmaze", "tvmazeid"]
        case .aniList: return ["anilist", "anilistid"]
        case .myAnimeList: return ["myanimelist", "myanimelistid", "mal"]
        case .aniDB: return ["anidb", "anidbid"]
        case .plexGuid: return ["plexguid"]
        case .wetrakr: return ["wetrakr", "wetrakrid"]

        case .seriesImdb: return ["seriesimdb"]
        case .seriesTmdb: return ["seriestmdb", "seriesthemoviedb"]
        case .seriesTvdb: return ["seriestvdb", "seriesthetvdb"]
        case .seriesTvmaze: return ["seriestvmaze"]
        case .seriesAniList: return ["seriesanilist"]
        case .seriesMal: return ["seriesmal", "seriesmyanimelist"]
        case .seriesAniDB: return ["seriesanidb"]

        case .musicBrainzReleaseGroup:
            return ["musicbrainzreleasegroup", "musicbrainzreleasegroupid", "mbreleasegroupid"]
        case .musicBrainzRelease:
            return ["musicbrainzrelease", "musicbrainzreleaseid", "mbreleaseid", "musicbrainzalbum"]
        case .musicBrainzTrack:
            return ["musicbrainztrack", "musicbrainztrackid", "mbrecordingid"]
        case .musicBrainzArtist:
            return ["musicbrainzartist", "musicbrainzartistid", "mbartistid", "musicbrainzalbumartist"]
        }
    }
}

public extension Dictionary where Key == String, Value == String {
    func providerID(_ namespace: ProviderIDNamespace) -> String? {
        let aliases = namespace.aliases
        var bestIndex = aliases.endIndex
        var result: String?
        for (key, value) in self {
            guard let index = aliases.firstIndex(of: normalizeProviderIDKey(key)),
                  index < bestIndex,
                  let cleaned = sanitizeProviderIDValue(value) else { continue }
            if index == aliases.startIndex { return cleaned }
            bestIndex = index
            result = cleaned
        }
        return result
    }

    mutating func removeProviderIDs(
        in namespaces: Set<ProviderIDNamespace>
    ) {
        let aliases = Set(namespaces.flatMap(\.aliases))
        let doomed = keys.filter {
            aliases.contains(normalizeProviderIDKey($0))
        }
        for key in doomed { removeValue(forKey: key) }
    }

    /// Promote base IDs only from a series. A season or episode's base IDs identify that
    /// entity, not its parent show.
    mutating func mergeSeriesProviderIDs(
        from source: [String: String],
        promotingBaseIDs: Bool = true
    ) {
        let mappings: [
            (series: ProviderIDNamespace, base: ProviderIDNamespace)
        ] = [
            (.seriesImdb, .imdb),
            (.seriesTmdb, .tmdb),
            (.seriesTvdb, .tvdb),
            (.seriesTvmaze, .tvmaze),
            (.seriesAniList, .aniList),
            (.seriesMal, .myAnimeList),
            (.seriesAniDB, .aniDB),
        ]
        for mapping in mappings where providerID(mapping.series) == nil {
            guard let value = source.providerID(mapping.series)
                ?? (promotingBaseIDs ? source.providerID(mapping.base) : nil)
            else {
                continue
            }
            self[mapping.series.canonicalKey] = value
        }
    }

    mutating func removeProviderID(_ namespace: ProviderIDNamespace) {
        let aliases = Set(namespace.aliases.map(normalizeProviderIDKey))
        self = filter {
            !aliases.contains(normalizeProviderIDKey($0.key))
        }
    }

    var normalizedProviderIDs: [String: String] {
        var normalized: [String: String] = [:]
        for (key, value) in self {
            guard let cleanedValue = sanitizeProviderIDValue(value) else { continue }
            let normalizedKey = normalizeProviderIDKey(key)
            if normalized[normalizedKey] == nil {
                normalized[normalizedKey] = cleanedValue
            }
        }
        return normalized
    }
}

public extension MediaItem {
    func providerID(_ namespace: ProviderIDNamespace) -> String? {
        providerIDs.providerID(namespace)
    }

    var isLikelyAnime: Bool {
        if providerID(.aniList) != nil || providerID(.myAnimeList) != nil || providerID(.aniDB) != nil {
            return true
        }
        return genres.contains { $0.localizedCaseInsensitiveContains("anime") }
    }
}

private func normalizeProviderIDKey(_ raw: String) -> String {
    var normalized: [UInt8] = []
    normalized.reserveCapacity(raw.utf8.count)
    for byte in raw.utf8 {
        switch byte {
        case 65...90: normalized.append(byte + 32)
        case 48...57, 97...122: normalized.append(byte)
        case 0...127: continue
        default:
            return raw.unicodeScalars
                .filter { CharacterSet.alphanumerics.contains($0) }
                .map { Character($0).lowercased() }
                .joined()
        }
    }
    return String(decoding: normalized, as: UTF8.self)
}

private func sanitizeProviderIDValue(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return trimmed
}
