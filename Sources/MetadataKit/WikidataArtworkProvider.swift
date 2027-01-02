import Foundation
import CoreModels

public struct WikidataArtworkProvider: ArtworkProvider {
    public let id = "wikidata"

    public init() {}

    public func artworkURL(_ kind: ArtworkKind, for query: MetadataQuery) async -> URL? {
        switch query.contentType {
        case .movie, .tvShow, .unknown: break
        case .anime:
            guard kind == .logo else { return nil }
        case .music: return nil // served by its specialized keyless chain
        }
        switch kind {
        case .thumbnail: return nil // Wikidata has no per-episode stills
        case .hero, .poster, .logo: break
        }

        guard let qid = await resolveQID(for: query) else { return nil }
        guard let claims = await fetchClaims(qid: qid) else { return nil }

        switch kind {
        case .logo:
            return await CommonsArtwork.shared.approved(Self.logoURL(from: claims, qid: qid, contentType: query.contentType))
        case .poster:
            guard let file = Self.filename(in: claims, qid: qid, property: "P18") else { return nil }
            return await CommonsArtwork.shared.approved(Self.commonsFileURL(file, width: Self.width(for: .poster)))
        case .hero:
            guard let file = Self.filename(in: claims, qid: qid, property: "P18"),
                  let size = await imageSize(of: file),
                  Self.isUsableHero(width: size.width, height: size.height)
            else { return nil }
            return await CommonsArtwork.shared.approved(Self.commonsFileURL(file, width: Self.width(for: .hero)))
        case .thumbnail:
            return nil
        }
    }

    // MARK: - QID resolution

    func logoURL(forQID qid: String, contentType: ContentType) async -> URL? {
        guard let claims = await fetchClaims(qid: qid) else { return nil }
        return await CommonsArtwork.shared.approved(Self.logoURL(from: claims, qid: qid, contentType: contentType))
    }

    private func resolveQID(for query: MetadataQuery) async -> String? {
        if let imdb = query.providerIDs.providerID(.imdb) ?? query.providerIDs.providerID(.seriesImdb),
           !imdb.isEmpty,
           let qid = await searchQID(statement: "P345=\(imdb)") {
            return qid
        }
        if let tmdb = query.providerIDs.providerID(.tmdb) ?? query.providerIDs.providerID(.seriesTmdb),
           !tmdb.isEmpty {
            let property = query.isTV ? "P4983" : "P4947"
            if let qid = await searchQID(statement: "\(property)=\(tmdb)") { return qid }
        }
        if query.isTV, query.year != nil { return nil }
        return await searchQIDByTitle(query.title)
    }

    private func searchQID(statement: String) async -> String? {
        guard let escaped = metadataEscaped("haswbstatement:\(statement)"),
              let url = URL(string: "https://www.wikidata.org/w/api.php?action=query&format=json&list=search&srlimit=1&srsearch=\(escaped)")
        else { return nil }
        let response = await MetadataHTTP.get(SearchResponse.self, url: url)
        return response?.query?.search?.first?.title
    }

    private func searchQIDByTitle(_ title: String) async -> String? {  // l10n:content — media title used as a Wikidata lookup key
        guard let escaped = metadataEscaped(title),
              let url = URL(string: "https://www.wikidata.org/w/api.php?action=wbsearchentities&format=json&language=en&uselang=en&type=item&limit=1&search=\(escaped)")
        else { return nil }
        let response = await MetadataHTTP.get(WBSearchResponse.self, url: url)
        return response?.search?.first?.id
    }

    // MARK: - Claims + image size

    private func fetchClaims(qid: String) async -> ClaimsResponse? {
        guard let url = URL(string: "https://www.wikidata.org/w/api.php?action=wbgetentities&format=json&props=claims&ids=\(qid)") else {
            return nil
        }
        return await MetadataHTTP.get(ClaimsResponse.self, url: url)
    }

    private func imageSize(of file: String) async -> (width: Int, height: Int)? {
        guard let escaped = metadataEscaped("File:\(file)"),
              let url = URL(string: "https://commons.wikimedia.org/w/api.php?action=query&format=json&prop=imageinfo&iiprop=size&titles=\(escaped)")
        else { return nil }
        guard let response = await MetadataHTTP.get(ImageInfoResponse.self, url: url),
              let info = response.query?.pages?.values.first?.imageinfo?.first,
              let w = info.width, let h = info.height
        else { return nil }
        return (w, h)
    }

    // MARK: - Pure helpers (unit-tested)

    static func commonsFileURL(_ file: String, width: Int) -> URL? {
        let normalized = file.replacingOccurrences(of: " ", with: "_")
        guard let encoded = normalized.addingPercentEncoding(withAllowedCharacters: .commonsPathAllowed) else {
            return nil
        }
        return URL(string: "https://commons.wikimedia.org/wiki/Special:FilePath/\(encoded)?width=\(width)")
    }

    static func isUsableHero(width: Int, height: Int) -> Bool {
        guard height > 0 else { return false }
        return width > height && width >= 1200
    }

    static func width(for kind: ArtworkKind) -> Int {
        switch kind {
        case .hero: return 3840
        case .poster: return 1000
        case .logo: return 800
        case .thumbnail: return 1280
        }
    }

    static func filename(in claims: ClaimsResponse, qid: String, property: String) -> String? {
        guard let entity = claims.entities?[qid],
              let statements = entity.claims?[property] else { return nil }
        for statement in statements {
            if let value = statement.mainsnak?.datavalue?.stringValue, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    // MARK: - Language-aware logo selection (keyless)

    static let englishLanguageQIDs: Set<String> = [
        "Q1860", // English
        "Q7979", // British English
        "Q7976"  // American English
    ]

    struct LogoCandidate: Equatable {
        let file: String
        let languages: [String]
    }

    static func logoCandidates(in claims: ClaimsResponse, qid: String) -> [LogoCandidate] {
        guard let entity = claims.entities?[qid],
              let statements = entity.claims?["P154"] else { return [] }
        return statements.compactMap { statement in
            guard let file = statement.mainsnak?.datavalue?.stringValue, !file.isEmpty else { return nil }
            let languages = (statement.qualifiers?["P407"] ?? [])
                .compactMap { $0.datavalue?.entityID }
            return LogoCandidate(file: file, languages: languages)
        }
    }

    static func originalLanguages(in claims: ClaimsResponse, qid: String) -> [String] {
        guard let entity = claims.entities?[qid],
              let statements = entity.claims?["P364"] else { return [] }
        return statements.compactMap { $0.mainsnak?.datavalue?.entityID }
    }

    static func selectLogoFilename(
        candidates: [LogoCandidate],
        originalLanguages: [String],
        isAnime: Bool
    ) -> String? {
        guard !candidates.isEmpty else { return nil }
        if let english = candidates.first(where: { candidate in
            candidate.languages.contains(where: englishLanguageQIDs.contains)
        }) {
            return english.file
        }
        if isAnime {
            return candidates.first?.file
        }
        let workEnglishOrUnknown = originalLanguages.isEmpty
            || originalLanguages.contains(where: englishLanguageQIDs.contains)
        if workEnglishOrUnknown,
           let untagged = candidates.first(where: { $0.languages.isEmpty }) {
            return untagged.file
        }
        return nil
    }

    static func logoURL(from claims: ClaimsResponse, qid: String, contentType: ContentType) -> URL? {
        let file = selectLogoFilename(
            candidates: logoCandidates(in: claims, qid: qid),
            originalLanguages: originalLanguages(in: claims, qid: qid),
            isAnime: contentType == .anime
        )
        guard let file else { return nil }
        return commonsFileURL(file, width: width(for: .logo))
    }

    // MARK: - DTOs

    struct SearchResponse: Decodable {
        let query: Query?
        struct Query: Decodable { let search: [Hit]? }
        struct Hit: Decodable { let title: String? }  // l10n:content — Wikidata entity label, not user-facing prose
    }

    struct WBSearchResponse: Decodable {
        let search: [Hit]?
        struct Hit: Decodable { let id: String? }
    }

    struct ClaimsResponse: Decodable {
        let entities: [String: Entity]?
        struct Entity: Decodable {
            let claims: [String: [Statement]]?
        }
        struct Statement: Decodable {
            let mainsnak: Snak?
            let qualifiers: [String: [Snak]]?
        }
        struct Snak: Decodable {
            let datavalue: DataValue?
        }
        struct DataValue: Decodable {
            let stringValue: String?
            let entityID: String?
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                let string = try? container.decode(String.self, forKey: .value)
                stringValue = string
                if string == nil,
                   let nested = try? container.nestedContainer(keyedBy: EntityKeys.self, forKey: .value) {
                    entityID = try? nested.decode(String.self, forKey: .id)
                } else {
                    entityID = nil
                }
            }
            enum CodingKeys: String, CodingKey { case value }
            enum EntityKeys: String, CodingKey { case id }
        }
    }

    struct ImageInfoResponse: Decodable {
        let query: Query?
        struct Query: Decodable { let pages: [String: Page]? }
        struct Page: Decodable { let imageinfo: [Info]? }
        struct Info: Decodable {
            let width: Int?
            let height: Int?
        }
    }
}

private extension CharacterSet {
    static let commonsPathAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "_-.,()!'")
        return set
    }()
}
