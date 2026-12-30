import Foundation
import CoreModels

public enum ArtworkKind: String, Sendable, Hashable, CaseIterable {
    case hero
    case poster
    case thumbnail
    case logo
}

public struct MetadataQuery: Sendable, Hashable {
    /// Calendar results can include past episodes, so they must not share the detail page's
    /// next-episode cache key.
    public private(set) var scheduleStartDate: Date?

    public func forScheduleStarting(at date: Date) -> Self {
        var copy = self
        copy.scheduleStartDate = date
        return copy
    }

    /// Keep the full locale until provider selection. TVDB distinguishes regions and scripts
    /// that TMDb image tags cannot express.
    public private(set) var artworkLocale: String
    public var artworkLanguage: String { Self.normalizedArtworkLanguage(artworkLocale) }
    public private(set) var metadataLanguage: String

    public func forMetadataLanguage(_ identifier: String) -> Self {
        var copy = self
        copy.metadataLanguage = Locale.canonicalLanguageIdentifier(from: identifier)
        return copy
    }

    public static func normalizedArtworkLanguage(_ identifier: String) -> String {
        Locale(identifier: identifier).language.languageCode?.identifier.lowercased() ?? "en"
    }

    public func forArtworkLanguage(_ identifier: String) -> Self {
        var copy = self
        copy.artworkLocale = identifier
        return copy
    }

    public let contentType: ContentType
    public let kind: MediaItemKind
    public let title: String  // l10n:content — media title used as an external-provider lookup key
    public let alternateTitle: String?
    public let year: Int?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let animeIDs: AnimeIDs
    public let providerIDs: [String: String]
    public let episodeHints: [SeriesEpisodeHint]
    public let titleAlternates: [String]

    public init(
        contentType: ContentType,
        kind: MediaItemKind,
        title: String,  // l10n:content — media title used as an external-provider lookup key
        alternateTitle: String?,
        year: Int?,
        seasonNumber: Int?,
        episodeNumber: Int?,
        animeIDs: AnimeIDs,
        providerIDs: [String: String],
        episodeHints: [SeriesEpisodeHint] = [],
        titleAlternates: [String] = [],
        artworkLanguage: String = Locale.current.identifier,
        metadataLanguage: String = "en",
        scheduleStartDate: Date? = nil
    ) {
        self.artworkLocale = artworkLanguage
        self.metadataLanguage = Locale.canonicalLanguageIdentifier(from: metadataLanguage)
        self.scheduleStartDate = scheduleStartDate
        self.contentType = contentType
        self.kind = kind
        self.title = title
        self.alternateTitle = alternateTitle
        self.year = year
        self.seasonNumber = seasonNumber
        self.episodeNumber = episodeNumber
        self.animeIDs = animeIDs
        self.providerIDs = providerIDs
        self.episodeHints = episodeHints
        self.titleAlternates = titleAlternates
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.artworkLocale == rhs.artworkLocale
            && lhs.scheduleStartDate == rhs.scheduleStartDate
            && lhs.metadataLanguage == rhs.metadataLanguage
            && lhs.contentType == rhs.contentType && lhs.kind == rhs.kind && lhs.title == rhs.title
            && lhs.alternateTitle == rhs.alternateTitle && lhs.year == rhs.year
            && lhs.seasonNumber == rhs.seasonNumber && lhs.episodeNumber == rhs.episodeNumber
            && lhs.animeIDs == rhs.animeIDs && lhs.providerIDs == rhs.providerIDs
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(artworkLocale)
        hasher.combine(scheduleStartDate)
        hasher.combine(metadataLanguage)
        hasher.combine(contentType)
        hasher.combine(kind)
        hasher.combine(title)
        hasher.combine(alternateTitle)
        hasher.combine(year)
        hasher.combine(seasonNumber)
        hasher.combine(episodeNumber)
        hasher.combine(animeIDs)
        hasher.combine(providerIDs)
    }

    public var seriesScoped: Self {
        guard kind == .season || kind == .episode else { return self }
        var ids = providerIDs
        for (_, base) in Self.seriesIDPromotions {
            ids.removeProviderID(base)
        }
        for (series, base) in Self.seriesIDPromotions {
            if let value = ids.providerID(series) { ids[base.canonicalKey] = value }
        }
        return Self(
            contentType: contentType,
            kind: .series,
            title: title,
            alternateTitle: alternateTitle,
            year: year,
            seasonNumber: nil,
            episodeNumber: nil,
            animeIDs: animeIDs,
            providerIDs: ids,
            episodeHints: episodeHints,
            titleAlternates: titleAlternates,
            artworkLanguage: artworkLocale,
            metadataLanguage: metadataLanguage,
            scheduleStartDate: scheduleStartDate
        )
    }

    private static let seriesIDPromotions: [(ProviderIDNamespace, ProviderIDNamespace)] = [
        (.seriesImdb, .imdb), (.seriesTmdb, .tmdb), (.seriesTvdb, .tvdb),
        (.seriesTvmaze, .tvmaze), (.seriesAniList, .aniList),
        (.seriesMal, .myAnimeList), (.seriesAniDB, .aniDB),
    ]

    public static func parentSeriesIDs(in childIDs: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (series, base) in seriesIDPromotions {
            result[base.canonicalKey] = childIDs.providerID(series)
        }
        return result
    }

    public var logoSubjectIDs: [String: String] {
        guard kind == .series, !providerIDs.isEmpty else { return providerIDs.normalizedProviderIDs }
        var ids = providerIDs
        for (series, base) in Self.seriesIDPromotions {
            if let parent = ids.providerID(series), parent == ids.providerID(base) {
                ids.removeProviderID(series)
            }
        }
        return ids.normalizedProviderIDs
    }

    public func offering(
        episodeHints: [SeriesEpisodeHint] = [],
        titleAlternates: [String] = []
    ) -> Self {
        Self(
            contentType: contentType,
            kind: kind,
            title: title,
            alternateTitle: alternateTitle,
            year: year,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            animeIDs: animeIDs,
            providerIDs: providerIDs,
            episodeHints: episodeHints,
            titleAlternates: titleAlternates,
            artworkLanguage: artworkLocale,
            metadataLanguage: metadataLanguage,
            scheduleStartDate: scheduleStartDate
        )
    }

    public init(_ item: MediaItem) {
        let type = ContentClassifier.classify(item)
        let showTitle: String
        if item.allowsTitleBasedMetadataMatching,
           item.kind != .folder,
           item.kind != .collection,
           item.kind != .unknown {
            switch item.kind {
            case .season, .episode:
                showTitle = item.parentTitle ?? item.title
            default:
                showTitle = item.title
            }
        } else {
            showTitle = ""
        }
        let searchYear = [.movie, .video, .series].contains(item.kind) ? item.productionYear : nil
        self.init(
            contentType: type,
            kind: item.kind,
            title: showTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            alternateTitle: nil,
            year: searchYear,
            seasonNumber: item.seasonNumber,
            episodeNumber: item.episodeNumber,
            animeIDs: AnimeIDs(from: item),
            providerIDs: item.providerIDs
        )
    }

    public var isTV: Bool {
        switch kind {
        case .movie, .video: return false
        default: return true
        }
    }

    public func cacheKey(for kind: ArtworkKind) -> String {
        var parts: [String] = [contentType.rawValue, kind.rawValue]
        if let anilist = animeIDs.anilist { parts.append("anilist:\(anilist)") }
        else if let mal = animeIDs.mal { parts.append("mal:\(mal)") }
        else if let tmdb = providerIDs.providerID(.tmdb) ?? providerIDs.providerID(.seriesTmdb) { parts.append("tmdb:\(tmdb)") }
        else if let imdb = providerIDs.providerID(.imdb) { parts.append("imdb:\(imdb)") }
        else { parts.append("t:\(title.lowercased())|y:\(year.map(String.init) ?? "")") }
        if kind == .thumbnail, let s = seasonNumber, let e = episodeNumber {
            parts.append("s\(s)e\(e)")
        }
        if kind == .logo { parts.append("language-v2:\(artworkLanguage)") }
        return parts.joined(separator: "|")
    }
}

public protocol ArtworkProvider: Sendable {
    var id: String { get }
    func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL?
    func portraitHeroURL(for query: MetadataQuery) async -> URL?
    func landscapeCardURL(for query: MetadataQuery) async -> URL?
    func artworkURLs(_ kind: ArtworkKind, for query: MetadataQuery, limit: Int) async -> [URL]
}

extension ArtworkProvider {
    public func landscapeCardURL(for query: MetadataQuery) async -> URL? { nil }

    public func portraitHeroURL(for query: MetadataQuery) async -> URL? {
        await artworkURL(.hero, for: query)
    }

    public func artworkURLs(
        _ kind: ArtworkKind,
        for query: MetadataQuery,
        limit: Int
    ) async -> [URL] {
        guard limit > 0, let url = await artworkURL(kind, for: query) else { return [] }
        return [url]
    }
}
