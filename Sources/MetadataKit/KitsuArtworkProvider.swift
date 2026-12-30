import Foundation

public struct KitsuArtworkProvider: ArtworkProvider {
    public let id = "kitsu"
    private let base = "https://kitsu.io/api/edge/anime"
    private static let candidateLimit = 5

    public init() {}

    public func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL? {
        guard query.contentType == .anime else { return nil }
        switch kind {
        case .hero, .poster: break
        case .thumbnail, .logo: return nil
        }
        guard let attributes = await fetchAttributes(for: query) else { return nil }
        switch kind {
        case .hero:
            let raw = attributes.coverImage?.original ?? attributes.coverImage?.large
            return raw.flatMap { URL(string: $0) }
        case .poster:
            let raw = attributes.posterImage?.original ?? attributes.posterImage?.large
            return raw.flatMap { URL(string: $0) }
        case .thumbnail, .logo:
            return nil
        }
    }

    private func fetchAttributes(for query: MetadataQuery) async -> Attributes? {
        guard let escaped = metadataEscaped(query.title),
              let url = URL(
                string: "\(base)?filter[text]=\(escaped)&page[limit]=\(Self.candidateLimit)"
              )
        else { return nil }
        let response = await MetadataHTTP.get(Response.self, url: url)
        return Self.bestMatch(
            for: query,
            among: response?.data.map(\.attributes) ?? []
        )
    }

    static func bestMatch(
        for query: MetadataQuery,
        among candidates: [Attributes]
    ) -> Attributes? {
        var compatible: Attributes?
        for candidate in candidates {
            switch AnimeTitleMatch.confidence(query, among: candidate.allTitles) {
            case .exact: return candidate
            case .compatible: compatible = compatible ?? candidate
            case nil: continue
            }
        }
        return compatible
    }

    private struct Response: Decodable {
        let data: [Resource]
        struct Resource: Decodable { let attributes: Attributes }
    }

    struct Attributes: Decodable {
        let posterImage: Image?
        let coverImage: Image?
        let canonicalTitle: String?
        /// Kitsu can return null for individual localized titles. A nonoptional dictionary
        /// value makes the entire record fail to decode.
        let titles: [String: String?]?
        let abbreviatedTitles: [String]?

        var allTitles: [String?] {  // l10n:content — provider-supplied media titles compared as lookup keys
            [canonicalTitle]
                + (titles?.values.map { $0 } ?? [])
                + (abbreviatedTitles?.map { $0 } ?? [])
        }

        struct Image: Decodable {
            let large: String?
            let original: String?
        }
    }
}
