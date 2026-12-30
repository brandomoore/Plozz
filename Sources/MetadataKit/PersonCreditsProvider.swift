#if canImport(Foundation)
import Foundation
import CoreModels

public struct PersonCredit: Sendable {
    public let item: MediaItem
    public let preferredTitle: String?

    public init(item: MediaItem, preferredTitle: String? = nil) {
        self.item = item
        self.preferredTitle = preferredTitle
    }
}

public protocol PersonCreditsProviding: Sendable {
    func credits(for name: String, limit: Int) async -> [MediaItem]
    func localizedCredits(for name: String, limit: Int, language: String) async -> [PersonCredit]

    /// CC BY-SA licence requires attribution; a provider that needs none returns
    var attribution: String? { get }
}

public protocol IdentifiedPersonCreditsProviding: PersonCreditsProviding {
    func localizedCredits(tmdbPersonID: Int, limit: Int, language: String) async -> [PersonCredit]
}

public extension PersonCreditsProviding {
    func localizedCredits(for name: String, limit: Int, language: String) async -> [PersonCredit] {
        await credits(for: name, limit: limit).map { PersonCredit(item: $0) }
    }
}

public struct TVmazePersonCreditsProvider: PersonCreditsProviding {
    private let host = "https://api.tvmaze.com"
    private let minimumScore = 0.85

    public init() {}

    public var attribution: String? { "TVmaze" }

    public func credits(for name: String, limit: Int) async -> [MediaItem] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let personID = await resolvePerson(name: trimmed) else { return [] }

        async let regular = regularCredits(personID: personID)
        async let guest = guestCredits(personID: personID)
        let all = await regular + guest

        var seen = Set<String>()
        return all.filter { seen.insert($0.id).inserted }.prefix(max(1, limit)).map { $0 }
    }

    private func resolvePerson(name: String) async -> Int? {
        var components = URLComponents(string: "\(host)/search/people")
        components?.queryItems = [URLQueryItem(name: "q", value: name)]
        guard let url = components?.url,
              let results = await MetadataHTTP.get([SearchResult].self, url: url)
        else { return nil }
        guard let best = results.first, best.score >= minimumScore else { return nil }
        return best.person.id
    }

    private func regularCredits(personID: Int) async -> [MediaItem] {
        guard let url = URL(string: "\(host)/people/\(personID)/castcredits?embed=show"),
              let credits = await MetadataHTTP.get([CastCredit].self, url: url)
        else { return [] }
        return credits.compactMap { credit in
            guard let show = credit.embedded?.show else { return nil }
            return item(id: show.id, title: show.name, year: show.premiered, image: show.image?.medium)
        }
    }

    /// TVmaze rejects embed=show for guest credits. The embedded episode's show link supplies
    /// both the name and the ID.
    private func guestCredits(personID: Int) async -> [MediaItem] {
        guard let url = URL(string: "\(host)/people/\(personID)/guestcastcredits?embed=episode"),
              let credits = await MetadataHTTP.get([GuestCredit].self, url: url)
        else { return [] }
        return credits.compactMap { credit in
            guard let episode = credit.embedded?.episode,
                  let show = episode.links?.show,
                  let name = show.name,
                  let id = show.href.split(separator: "/").last.flatMap({ Int($0) })
            else { return nil }
            return item(id: id, title: name, year: nil, image: nil)
        }
    }

    private func item(id: Int, title: String, year: String?, image: String?) -> MediaItem {
        var item = MediaItem(id: "tvmaze:\(id)", title: title, kind: .series)
        item.providerIDs[ProviderIDNamespace.tvmaze.canonicalKey] = String(id)
        item.productionYear = year.flatMap { Int($0.prefix(4)) }
        item.posterURL = image.flatMap(URL.init(string:))
        item.availability = .unknown
        item.locallyValidatedPlayableSource = false
        return item
    }

    private struct SearchResult: Decodable {
        let score: Double
        let person: Person
        struct Person: Decodable { let id: Int }
    }

    private struct CastCredit: Decodable {
        let embedded: Embedded?
        enum CodingKeys: String, CodingKey { case embedded = "_embedded" }
        struct Embedded: Decodable { let show: Show? }
        struct Show: Decodable {
            let id: Int
            let name: String
            let premiered: String?
            let image: Image?
            struct Image: Decodable { let medium: String? }
        }
    }

    private struct GuestCredit: Decodable {
        let embedded: Embedded?
        enum CodingKeys: String, CodingKey { case embedded = "_embedded" }
        struct Embedded: Decodable { let episode: Episode? }
        struct Episode: Decodable {
            let links: Links?
            enum CodingKeys: String, CodingKey { case links = "_links" }
            struct Links: Decodable { let show: Show? }
            struct Show: Decodable {
                let href: String
                let name: String?
            }
        }
    }
}

public struct WikidataPersonCreditsProvider: PersonCreditsProviding {
    private let endpoint = "https://query.wikidata.org/sparql"

    private static let televisionTypes: Set<String> = [
        "Q5398426", "Q1259759", "Q15416", "Q1261214",
    ]

    public init() {}

    public var attribution: String? { nil }

    public func credits(for name: String, limit: Int) async -> [MediaItem] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\""),
              !trimmed.contains("\\")
        else { return [] }
        guard let qid = await resolveQID(name: trimmed) else { return [] }

        let query = """
        SELECT ?work ?workLabel (MIN(?y) AS ?year) (SAMPLE(?sitelinks) AS ?links)
               (SAMPLE(?type) AS ?kind) (COUNT(?award) AS ?awarded) WHERE {
          VALUES ?type {
            wd:Q11424 wd:Q506240 wd:Q24862
            wd:Q5398426 wd:Q1259759 wd:Q15416 wd:Q1261214
          }
          ?work wdt:P161 wd:\(qid); wikibase:sitelinks ?sitelinks; wdt:P31 ?type.
          OPTIONAL { ?work wdt:P577 ?d. BIND(YEAR(?d) AS ?y) }
          OPTIONAL { wd:\(qid) p:P166|p:P1411 ?award. ?award pq:P1686 ?work. }
          SERVICE wikibase:label { bd:serviceParam wikibase:language "en". }
        }
        GROUP BY ?work ?workLabel
        ORDER BY DESC(?awarded) DESC(?links)
        LIMIT \(max(1, limit))
        """

        guard let response = await run(query) else { return [] }
        return response.results.bindings.compactMap { row -> MediaItem? in
            guard let id = row.work?.value.split(separator: "/").last.map(String.init),
                  let title = row.workLabel?.value, !title.isEmpty,
                  title != id
            else { return nil }
            let type = row.kind?.value.split(separator: "/").last.map(String.init)
            var item = MediaItem(
                id: "wikidata:\(id)",
                title: title,
                kind: Self.televisionTypes.contains(type ?? "") ? .series : .movie
            )
            item.productionYear = row.year.flatMap { Int($0.value) }
            item.availability = .unknown
            item.locallyValidatedPlayableSource = false
            return item
        }
    }

    /// Wikidata's occupation field can include cameo performers and omit actors with sparse
    /// records. Require a cast credit and reject unresolved namesakes.
    private func resolveQID(name: String) async -> String? {
        let query = """
        SELECT DISTINCT ?person WHERE {
          ?person wdt:P31 wd:Q5; rdfs:label "\(name)"@en.
          ?w wdt:P161 ?person.
        }
        LIMIT 2
        """
        guard let response = await run(query) else { return nil }
        let ids = response.results.bindings.compactMap {
            $0.person?.value.split(separator: "/").last.map(String.init)
        }
        guard ids.count == 1 else { return nil }
        return ids[0]
    }

    private func run(_ query: String) async -> SPARQLResponse? {
        var components = URLComponents(string: endpoint)
        components?.queryItems = [URLQueryItem(name: "query", value: query)]
        guard let url = components?.url else { return nil }
        return await MetadataHTTP.get(
            SPARQLResponse.self,
            url: url,
            accept: "application/sparql-results+json"
        )
    }

    private struct SPARQLResponse: Decodable {
        let results: Results
        struct Results: Decodable {
            let bindings: [Binding]
        }
        struct Binding: Decodable {
            let person: Value?
            let work: Value?
            let workLabel: Value?
            let year: Value?
            let kind: Value?
        }
        struct Value: Decodable {
            let value: String
        }
    }
}

public struct TMDbPersonCreditsProvider: IdentifiedPersonCreditsProviding {
    private let access: TMDbAccess

    public init(access: TMDbAccess) {
        self.access = access
    }

    public var attribution: String? { "TMDB" }

    private var apiBase: String {
        switch access {
        case .proxy(let url):
            let text = url.absoluteString
            return text.hasSuffix("/") ? String(text.dropLast()) : text
        case .directToken, .userToken, .disabled:
            return "https://api.themoviedb.org"
        }
    }

    private var authHeaders: [String: String] {
        switch access {
        case .directToken(let token), .userToken(let token):
            return ["Authorization": "Bearer \(token)"]
        case .proxy, .disabled:
            return [:]
        }
    }

    public func credits(for name: String, limit: Int) async -> [MediaItem] {
        await localizedCredits(for: name, limit: limit, language: "en").map(\.item)
    }

    public func localizedCredits(for name: String, limit: Int, language: String) async -> [PersonCredit] {
        guard access.isEnabled else { return [] }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard let personID = await resolvePerson(name: trimmed) else { return [] }
        return await localizedCredits(tmdbPersonID: personID, limit: limit, language: language)
    }

    public func localizedCredits(tmdbPersonID personID: Int, limit: Int, language: String) async -> [PersonCredit] {
        guard access.isEnabled, personID > 0 else { return [] }
        var displayLocale = Locale.Components()
        displayLocale.languageComponents = Locale.Components(identifier: language).languageComponents
        let tag = Locale(components: displayLocale).identifier(.bcp47)
        async let fallback = cast(personID: personID, language: "en")
        let localized = tag == "en" || tag == "en-US" ? nil : await cast(personID: personID, language: tag)
        let english = await fallback
        let byID = Dictionary((localized ?? []).map { ($0.workID, $0) }, uniquingKeysWith: { first, _ in first })
        return (english ?? localized ?? [])
            .filter { $0.qualifies }
            .sorted { $0.knownForScore > $1.knownForScore }
            .prefix(max(1, limit))
            .compactMap { credit in
                guard let title = credit.displayTitle else { return nil }
                let isTV = credit.mediaType == "tv"
                var item = MediaItem(
                    id: "tmdb:\(isTV ? "tv" : "movie"):\(credit.id)",
                    title: title,
                    originalTitle: credit.originalTitle ?? credit.originalName,
                    kind: isTV ? .series : .movie
                )
                item.providerIDs[ProviderIDNamespace.tmdb.canonicalKey] = String(credit.id)
                if isTV {
                    item.providerIDs[ProviderIDNamespace.seriesTmdb.canonicalKey] = String(credit.id)
                }
                item.productionYear = credit.year
                item.posterURL = credit.posterPath.flatMap {
                    URL(string: "https://image.tmdb.org/t/p/w342\($0)")
                }
                item.availability = .unknown
                item.locallyValidatedPlayableSource = false
                let localized = byID[credit.workID]?.preferredTitle(language: tag, english: title)
                return PersonCredit(item: item, preferredTitle: localized ?? title)
            }
    }

    private func cast(personID: Int, language: String) async -> [Credit]? {
        var components = URLComponents(string: "\(apiBase)/3/person/\(personID)/combined_credits")
        components?.queryItems = [URLQueryItem(name: "language", value: language)]
        guard let url = components?.url else { return nil }
        return await MetadataHTTP.get(CreditsResponse.self, url: url, headers: authHeaders)?.cast
    }

    private func resolvePerson(name: String) async -> Int? {
        var components = URLComponents(string: "\(apiBase)/3/search/person")
        components?.queryItems = [URLQueryItem(name: "query", value: name)]
        guard let url = components?.url,
              let response = await MetadataHTTP.get(
                  PersonSearchResponse.self, url: url, headers: authHeaders
              )
        else { return nil }
        return response.results?.first { $0.name?.caseInsensitiveCompare(name) == .orderedSame }?.id
            ?? response.results?.first?.id
    }

    private struct PersonSearchResponse: Decodable {
        let results: [Person]?
        struct Person: Decodable {
            let id: Int
            let name: String?
        }
    }

    private struct CreditsResponse: Decodable {
        let cast: [Credit]?
    }

    struct Credit: Decodable {
        let id: Int
        let title: String?
        let name: String?
        let originalTitle: String?
        let originalName: String?
        let originalLanguage: String?
        let mediaType: String?
        let order: Int?
        let episodeCount: Int?
        let voteCount: Int?
        let posterPath: String?
        let releaseDate: String?
        let firstAirDate: String?

        enum CodingKeys: String, CodingKey {
            case id, title, name, order
            case originalTitle = "original_title"
            case originalName = "original_name"
            case originalLanguage = "original_language"
            case mediaType = "media_type"
            case episodeCount = "episode_count"
            case voteCount = "vote_count"
            case posterPath = "poster_path"
            case releaseDate = "release_date"
            case firstAirDate = "first_air_date"
        }

        var workID: String { "\(mediaType ?? ""):\(id)" }

        func preferredTitle(language: String, english: String) -> String {
            guard let displayTitle else { return english }
            // TMDb can return the original name in place of a missing translation.
            if displayTitle == (originalTitle ?? originalName), !LanguageMatch.matches(originalLanguage, language) {
                return english
            }
            return displayTitle
        }

        var displayTitle: String? {
            let text = (title ?? name)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (text?.isEmpty == false) ? text : nil
        }

        var year: Int? {
            Int((releaseDate ?? firstAirDate)?.prefix(4) ?? "")
        }

        var qualifies: Bool {
            displayTitle != nil && ((voteCount ?? 0) >= 800 || (episodeCount ?? 0) >= 10)
        }

        var knownForScore: Double {
            let votes = Double(voteCount ?? 0)
            // TMDb often omits billing order for TV. A zero default would rank guest
            // appearances as leads.
            let billing = 1.0 / (1.0 + Double(order ?? 8))
            let recurring = mediaType == "tv" ? min(Double(episodeCount ?? 0), 40) / 40 : 0
            return pow(votes, 0.6) * (billing + recurring)
        }
    }
}

#endif

public protocol PersonCreditArtworkResolving: Sendable {
    func posterURL(title: String, year: Int?, isSeries: Bool) async -> URL?
}

public struct TMDbPersonCreditArtworkResolver: PersonCreditArtworkResolving {
    private let access: TMDbAccess

    public init(access: TMDbAccess) {
        self.access = access
    }

    public func posterURL(title: String, year: Int?, isSeries: Bool) async -> URL? {
        guard access.isEnabled else { return nil }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let base: String
        switch access {
        case .proxy(let url):
            let text = url.absoluteString
            base = text.hasSuffix("/") ? String(text.dropLast()) : text
        case .directToken, .userToken, .disabled:
            base = "https://api.themoviedb.org"
        }
        var headers: [String: String] = [:]
        if case .directToken(let token) = access { headers["Authorization"] = "Bearer \(token)" }
        if case .userToken(let token) = access { headers["Authorization"] = "Bearer \(token)" }

        for attemptYear in [year, nil] {
            var components = URLComponents(
                string: "\(base)/3/search/\(isSeries ? "tv" : "movie")"
            )
            var query = [URLQueryItem(name: "query", value: trimmed)]
            if let attemptYear {
                query.append(URLQueryItem(
                    name: isSeries ? "first_air_date_year" : "year",
                    value: String(attemptYear)
                ))
            }
            components?.queryItems = query
            guard let url = components?.url,
                  let response = await MetadataHTTP.get(
                      SearchResponse.self, url: url, headers: headers
                  )
            else { continue }
            let matches = response.results ?? []
            let exact = matches.first {
                $0.displayTitle?.caseInsensitiveCompare(trimmed) == .orderedSame
            }
            if let path = (exact ?? matches.first)?.posterPath {
                return URL(string: "https://image.tmdb.org/t/p/w342\(path)")
            }
            if year == nil { break }
        }
        return nil
    }

    private struct SearchResponse: Decodable {
        let results: [Match]?
        struct Match: Decodable {
            let title: String?
            let name: String?
            let posterPath: String?
            enum CodingKeys: String, CodingKey {
                case title, name
                case posterPath = "poster_path"
            }
            var displayTitle: String? { title ?? name }
        }
    }
}
