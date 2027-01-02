import Foundation
import CoreModels

public struct WikipediaArtworkProvider: ArtworkProvider {
    public let id = "wikipedia"

    private let wikidata = WikidataArtworkProvider()

    public init() {}

    public func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL? {
        switch query.contentType {
        case .movie, .tvShow, .unknown: break
        case .anime:
            guard kind == .logo else { return nil }
        case .music: return nil
        }
        switch kind {
        case .hero, .poster: break
        case .logo:
            guard let qid = await resolveQID(for: query) else { return nil }
            return await wikidata.logoURL(forQID: qid, contentType: query.contentType)
        case .thumbnail: return nil // no episode stills here
        }

        guard let url = Self.searchURL(title: query.title, year: query.year, isTV: query.isTV),
              let response = await MetadataHTTP.get(QueryResponse.self, url: url),
              let image = response.original
        else { return nil }

        switch kind {
        case .poster:
            return await CommonsArtwork.shared.approved(image.source.flatMap { URL(string: $0) })
        case .hero:
            guard let source = image.source,
                  let w = image.width, let h = image.height,
                  WikidataArtworkProvider.isUsableHero(width: w, height: h)
            else { return nil }
            return await CommonsArtwork.shared.approved(URL(string: source))
        case .thumbnail, .logo:
            return nil
        }
    }

    // MARK: - QID resolution (logo path)

    private func resolveQID(for query: MetadataQuery) async -> String? {
        guard let url = Self.qidSearchURL(title: query.title, year: query.year, isTV: query.isTV),
              let response = await MetadataHTTP.get(PagePropsResponse.self, url: url)
        else { return nil }
        return response.wikibaseItem
    }

    // MARK: - Pure helpers (unit-tested)

    static func searchTerm(title: String, year: Int?, isTV: Bool) -> String? {  // l10n:content — media title used as a Wikipedia search query, not user-facing prose
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed + (year.map { " \($0)" } ?? "") + (isTV ? " television series" : " film")
    }

    static func searchURL(title: String, year: Int?, isTV: Bool) -> URL? {  // l10n:content — media title used as a Wikipedia lookup key
        guard let search = searchTerm(title: title, year: year, isTV: isTV),
              let escaped = metadataEscaped(search) else { return nil }
        let string = "https://en.wikipedia.org/w/api.php?action=query&format=json"
            + "&prop=pageimages&piprop=original&generator=search&gsrnamespace=0&gsrlimit=1"
            + "&gsrsearch=\(escaped)"
        return URL(string: string)
    }

    static func qidSearchURL(title: String, year: Int?, isTV: Bool) -> URL? {  // l10n:content — media title used as a Wikipedia lookup key
        guard let search = searchTerm(title: title, year: year, isTV: isTV),
              let escaped = metadataEscaped(search) else { return nil }
        let string = "https://en.wikipedia.org/w/api.php?action=query&format=json"
            + "&prop=pageprops&ppprop=wikibase_item&generator=search&gsrnamespace=0&gsrlimit=1"
            + "&gsrsearch=\(escaped)"
        return URL(string: string)
    }

    // MARK: - DTOs

    struct QueryResponse: Decodable {
        let query: Query?
        struct Query: Decodable { let pages: [String: Page]? }
        struct Page: Decodable { let original: Image? }
        struct Image: Decodable {
            let source: String?
            let width: Int?
            let height: Int?
        }

        var original: Image? { query?.pages?.values.first?.original }
    }

    struct PagePropsResponse: Decodable {
        let query: Query?
        struct Query: Decodable { let pages: [String: Page]? }
        struct Page: Decodable { let pageprops: PageProps? }
        struct PageProps: Decodable { let wikibase_item: String? }

        var wikibaseItem: String? { query?.pages?.values.first?.pageprops?.wikibase_item }
    }
}
