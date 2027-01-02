import Foundation
import CoreModels

public struct AniListArtworkProvider: ArtworkProvider {
    public let id = "anilist"
    private let endpoint = URL(string: "https://graphql.anilist.co")!

    public init() {}

    public func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL? {
        guard query.contentType == .anime else { return nil }
        switch kind {
        case .hero, .poster:
            break
        case .thumbnail, .logo:
            return nil // AniList has no per-episode stills or clear logos.
        }
        guard let media = await fetchMedia(for: query) else { return nil }
        switch kind {
        case .hero:
            if let banner = media.bannerImage, let url = URL(string: banner) { return url }
            return nil
        case .poster:
            let raw = media.coverImage?.extraLarge ?? media.coverImage?.large
            return raw.flatMap { URL(string: $0) }
        case .thumbnail, .logo:
            return nil
        }
    }

    public func fetchMedia(for query: MetadataQuery) async -> Media? {
        let calendarFields = query.scheduleStartDate == nil ? "" : """
            startDate { year }
            relations {
              edges {
                relationType
                node { id type format status nextAiringEpisode { id airingAt episode } }
              }
            }
        """
        let document = """
        query ($id: Int, $idMal: Int, $search: String) {
          Media(id: $id, idMal: $idMal, search: $search, type: ANIME) {
            id
            idMal
            averageScore
            bannerImage
            coverImage { extraLarge large }
            title { romaji english native }
            synonyms
            nextAiringEpisode { id airingAt episode }
            \(calendarFields)
          }
        }
        """
        var variables: [String: Any] = [:]
        var resolvedByTitleSearch = false
        if let anilist = query.animeIDs.anilist {
            variables["id"] = anilist
        } else if let mal = query.animeIDs.mal {
            variables["idMal"] = mal
        } else if !query.title.isEmpty {
            variables["search"] = query.title
            resolvedByTitleSearch = true
        } else {
            return nil
        }
        let body: [String: Any] = ["query": document, "variables": variables]
        let response = await MetadataHTTP.postJSON(GraphQLResponse.self, url: endpoint, body: body)
        guard let media = response?.data?.Media else { return nil }
        guard !resolvedByTitleSearch
                || AnimeTitleMatch.names(query, among: media.allTitles) else {
            return nil
        }
        return media
    }

    // MARK: - DTOs

    struct GraphQLResponse: Decodable {
        let data: DataField?
        struct DataField: Decodable { let Media: Media? }
    }

    public struct Media: Decodable, Sendable {
        public let id: Int?
        public let idMal: Int?
        public let averageScore: Int?
        public let bannerImage: String?
        public let coverImage: CoverImage?
        public let title: Title?
        public let synonyms: [String]?
        public let nextAiringEpisode: AiringSchedule?
        let startDate: StartDate?
        let relations: Relations?

        struct StartDate: Decodable, Sendable {
            let year: Int?
        }

        struct Relations: Decodable, Sendable {
            let edges: [Edge?]?

            struct Edge: Decodable, Sendable {
                let relationType: String?
                let node: Node?
            }

            struct Node: Decodable, Sendable {
                let id: Int
                let type: String?
                let format: String?
                let status: String?
                let nextAiringEpisode: AiringSchedule?
            }

            func series(_ relation: String) -> [Node] {
                (edges ?? []).compactMap { edge in
                    guard edge?.relationType == relation, let node = edge?.node,
                          node.id > 0, node.type == "ANIME",
                          ["TV", "TV_SHORT", "ONA"].contains(node.format) else { return nil }
                    return node
                }
            }
        }

        public init(
            id: Int?,
            idMal: Int?,
            averageScore: Int?,
            bannerImage: String?,
            coverImage: CoverImage?,
            nextAiringEpisode: AiringSchedule? = nil,
            title: Title? = nil,
            synonyms: [String]? = nil
        ) {
            self.id = id
            self.idMal = idMal
            self.averageScore = averageScore
            self.bannerImage = bannerImage
            self.coverImage = coverImage
            self.nextAiringEpisode = nextAiringEpisode
            self.startDate = nil
            self.relations = nil
            self.title = title
            self.synonyms = synonyms
        }

        var allTitles: [String?] {  // l10n:content — provider-supplied media titles compared as lookup keys
            [title?.romaji, title?.english, title?.native]
                + (synonyms?.map { $0 } ?? [])
        }

        func contradictsSeries(_ query: MetadataQuery) -> Bool {
            guard let year = query.year, year > 0, let start = startDate?.year, start > 0,
                  abs(year - start) > 1, !query.searchTitles.isEmpty,
                  allTitles.contains(where: { $0?.isEmpty == false }) else { return false }
            // A season's premiere year isn't evidence against an older parent series.
            if year < start, relations?.series("PREQUEL").isEmpty == false { return false }
            let tvIDs: [ProviderIDNamespace] = [.tvdb, .tvmaze, .tmdb, .imdb]
            return tvIDs.contains { query.providerIDs.providerID($0) != nil }
                && !AnimeTitleMatch.names(query, among: allTitles)
        }

        public struct CoverImage: Decodable, Sendable {
            public let extraLarge: String?
            public let large: String?

            public init(extraLarge: String?, large: String?) {
                self.extraLarge = extraLarge
                self.large = large
            }
        }

        public struct Title: Decodable, Sendable {
            public let romaji: String?
            public let english: String?
            public let native: String?

            public init(romaji: String?, english: String?, native: String?) {
                self.romaji = romaji
                self.english = english
                self.native = native
            }
        }

        /// AniList reports `airingAt` in Unix seconds and numbers episodes across the media
        /// entry, not within a season.
        public struct AiringSchedule: Decodable, Sendable {
            let id: Int?
            public let airingAt: Int?
            public let episode: Int?

            public init(id: Int? = nil, airingAt: Int?, episode: Int?) {
                self.id = id
                self.airingAt = airingAt
                self.episode = episode
            }
        }
    }
}
