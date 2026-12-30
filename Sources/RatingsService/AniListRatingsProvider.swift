import Foundation
import CoreModels
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct AniListRatingsProvider: ExternalRatingsProviding {
    private let endpoint: URL
    private let session: URLSession

    public init(
        endpoint: URL = URL(string: "https://graphql.anilist.co")!,
        session: URLSession = .plozzDefault
    ) {
        self.endpoint = endpoint
        self.session = session
    }

    public func ratings(for item: MediaItem) async -> [ExternalRating] {
        guard let (variableKey, variableValue) = Self.lookup(for: item) else { return [] }

        let document = """
        query ($id: Int, $idMal: Int, $search: String) {
          Media(id: $id, idMal: $idMal, search: $search, type: ANIME) {
            averageScore
            seasonYear
            startDate { year }
            stats { scoreDistribution { amount } }
          }
        }
        """
        var variables: [String: Any] = [:]
        variables[variableKey] = variableValue
        let body: [String: Any] = ["query": document, "variables": variables]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return [] }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = data

        guard let (responseData, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(GraphQLResponse.self, from: responseData),
              let media = decoded.data?.Media,
              let score = media.averageScore, score > 0
        else { return [] }

        // Jellyfin plugins can assign anime IDs to unrelated films, so check the year even
        // for explicit AniList IDs.
        if let itemYear = item.productionYear,
           let anilistYear = media.seasonYear ?? media.startDate?.year,
           abs(itemYear - anilistYear) > 1 {
            return []
        }

        let count = media.stats?.scoreDistribution?
            .compactMap(\.amount)
            .reduce(0, +)
        return [ExternalRating(
            source: .anilist,
            value: Double(score),
            scale: .percent,
            ratingCount: count.flatMap { $0 > 0 ? $0 : nil }
        )]
    }

    static func lookup(for item: MediaItem) -> (String, Any)? {
        guard isAnime(item) else { return nil }
        guard item.kind != .episode, item.kind != .season else { return nil }

        for (key, value) in item.providerIDs {
            let lowered = key.lowercased()
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if lowered.contains("anilist"), let id = Int(trimmed) { return ("id", id) }
        }
        for (key, value) in item.providerIDs {
            let lowered = key.lowercased()
            let trimmed = value.trimmingCharacters(in: .whitespaces)
            if (lowered.contains("myanimelist") || lowered == "mal"), let id = Int(trimmed) {
                return ("idMal", id)
            }
        }
        guard item.allowsTitleBasedMetadataMatching else { return nil }
        let trimmed = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : ("search", trimmed)
    }

    static func isAnime(_ item: MediaItem) -> Bool {
        let idKeys = ["anilist", "anidb", "myanimelist", "shoko", "kitsu"]
        for key in item.providerIDs.keys {
            let lowered = key.lowercased()
            if lowered == "mal" || idKeys.contains(where: { lowered.contains($0) }) { return true }
        }
        return (item.genres + item.tags).contains { $0.lowercased().contains("anime") }
    }

    private struct GraphQLResponse: Decodable {
        let data: DataField?
        struct DataField: Decodable { let Media: Media? }
        struct Media: Decodable {
            let averageScore: Int?
            let seasonYear: Int?
            let startDate: FuzzyDate?
            let stats: Stats?
        }
        struct FuzzyDate: Decodable {
            let year: Int?
        }
        struct Stats: Decodable {
            let scoreDistribution: [ScoreBucket]?
        }
        struct ScoreBucket: Decodable {
            let amount: Int?
        }
    }
}

public struct CompositeRatingsProvider: ExternalRatingsProviding {
    private let providers: [any ExternalRatingsProviding]

    public init(_ providers: [any ExternalRatingsProviding]) {
        self.providers = providers
    }

    public func ratings(for item: MediaItem) async -> [ExternalRating] {
        var merged: [ExternalRating] = []
        for provider in providers {
            let next = await provider.ratings(for: item)
            merged = merged.mergedWithAuthoritative(next)
        }
        return merged
    }
}
