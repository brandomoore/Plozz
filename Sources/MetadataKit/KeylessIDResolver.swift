import Foundation
import CoreModels

public struct KeylessIDResolver: Sendable {
    public init() {}

    public func externalIDs(title: String, year: Int?, isAnime: Bool, isTV: Bool) async -> [String: String] {  // l10n:content — media title used as an external-provider lookup key
        await sourcedExternalIDs(
            title: title,
            year: year,
            isAnime: isAnime,
            isTV: isTV
        ).mapValues(\.value)
    }

    public func sourcedExternalIDs(
        title: String,  // l10n:content — media title used as an external-provider lookup key
        year _: Int?,
        isAnime: Bool,
        isTV: Bool
    ) async -> [String: SourcedValue<String>] {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }
        if isAnime {
            return await animeIDs(title: trimmed)
        }
        if isTV {
            return await tvIDs(title: trimmed)
        }
        return [:]
    }

    // MARK: - Anime (AniList)

    private func animeIDs(title: String) async -> [String: SourcedValue<String>] {  // l10n:content — media title used as an external-provider lookup key
        let document = """
        query ($search: String) {
          Media(search: $search, type: ANIME) {
            id
            idMal
            title { romaji english native }
            synonyms
          }
        }
        """
        let body: [String: Any] = ["query": document, "variables": ["search": title]]
        guard let url = URL(string: "https://graphql.anilist.co"),
              let response = await MetadataHTTP.postJSON(AniListIDResponse.self, url: url, body: body),
              let media = response.data?.Media else { return [:] }
        guard AnimeTitleMatch.names(
            [media.title?.romaji, media.title?.english, media.title?.native]
                + (media.synonyms?.map { $0 } ?? []),
            whenAskedFor: [title]
        ) else { return [:] }
        let sourceURL = media.id.flatMap { URL(string: "https://anilist.co/anime/\($0)") }
        var ids: [String: SourcedValue<String>] = [:]
        if let anilist = media.id {
            ids["AniList"] = SourcedValue(
                value: String(anilist),
                source: .anilist,
                sourceURL: sourceURL
            )
        }
        if let mal = media.idMal {
            ids["Mal"] = SourcedValue(
                value: String(mal),
                source: .anilist,
                sourceURL: sourceURL
            )
        }
        return ids
    }

    private struct AniListIDResponse: Decodable {
        let data: DataField?
        struct DataField: Decodable { let Media: Media? }
        struct Media: Decodable {
            let id: Int?
            let idMal: Int?
            let title: Title?
            let synonyms: [String]?
            struct Title: Decodable {
                let romaji: String?
                let english: String?
                let native: String?
            }
        }
    }

    // MARK: - TV (TVmaze)

    private func tvIDs(title: String) async -> [String: SourcedValue<String>] {  // l10n:content — media title used as an external-provider lookup key
        guard let escaped = title.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed),
              let url = URL(string: "https://api.tvmaze.com/singlesearch/shows?q=\(escaped)"),
              let show = await MetadataHTTP.get(TVmazeShow.self, url: url) else { return [:] }
        let sourceURL = URL(string: "https://api.tvmaze.com/shows/\(show.id)")
        var ids: [String: SourcedValue<String>] = [:]
        if let imdb = show.externals?.imdb, !imdb.isEmpty {
            ids["Imdb"] = SourcedValue(value: imdb, source: .tvmaze, sourceURL: sourceURL)
        }
        if let tvdb = show.externals?.thetvdb {
            ids["Tvdb"] = SourcedValue(
                value: String(tvdb),
                source: .tvmaze,
                sourceURL: sourceURL
            )
        }
        return ids
    }

    private struct TVmazeShow: Decodable {
        let id: Int
        let externals: Externals?
        struct Externals: Decodable {
            let imdb: String?
            let thetvdb: Int?
        }
    }
}

private extension CharacterSet {
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=?+")
        return set
    }()
}
