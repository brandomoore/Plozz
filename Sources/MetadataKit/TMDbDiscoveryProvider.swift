import CoreModels
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Weekly trends and recent popular releases, plus verified currently airing TV.
/// Application authentication only: no TMDb account or watch-history upload.
/// API: https://developer.themoviedb.org/reference/discover-movie
/// and https://developer.themoviedb.org/reference/discover-tv.
public struct TMDbDiscoveryProvider: HeroDiscoveryProviding {
    public let source: HeroDiscoverySource = .tmdb
    public let usesTitleSeeds = false
    private let access: TMDbAccess
    private let http: MetadataDiscoveryHTTPClient

    public init(
        access: TMDbAccess = MetadataProviderConfig.resolved().tmdb,
        http: MetadataDiscoveryHTTPClient = .init()
    ) {
        self.access = access
        self.http = http
    }

    public var isEnabled: Bool { access.isEnabled }

    /// Only for a server promotion carrying the advertised movie's title and
    /// release year. Never use a trailer filename or the first search hit.
    public func promotedMovie(title: String, year: Int) async throws -> MediaItem? {
        let key = MediaItemIdentity.normalizedTitle(title)
        guard isEnabled, !key.isEmpty, (1888...9999).contains(year) else { return nil }
        let response = try await http.decode(BrowseResponse.self, from: makeRequest(
            path: "3/search/movie", query: [
                .init(name: "query", value: title), .init(name: "year", value: String(year)),
                .init(name: "include_adult", value: "false")
            ]
        ))
        guard response.page == 1, response.total_pages == 1 else { return nil }
        let matches = response.results.compactMap { $0.mediaItem(kind: .movie) }.filter {
            $0.productionYear == year &&
                [$0.title, $0.originalTitle].compactMap { $0 }.map(MediaItemIdentity.normalizedTitle).contains(key)
        }
        return matches.count == 1 ? matches.first : nil
    }

    public func title(tmdbID: Int, kind: MediaItemKind, language: String) async throws -> MediaItem {
        try Task.checkCancellation()
        guard tmdbID > 0, kind == .movie || kind == .series else { throw AppError.invalidResponse }
        guard isEnabled else { throw AppError.notFound }
        let language = language.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        let record = try await http.decode(
            Record.self,
            from: makeRequest(
                path: "3/\(kind == .movie ? "movie" : "tv")/\(tmdbID)",
                query: [.init(name: "language", value: language.isEmpty ? "en" : language)]
            )
        )
        guard record.id == tmdbID, let item = record.mediaItem(kind: kind) else {
            throw MetadataDiscoveryHTTPError.invalidResponse
        }
        return item
    }

    public var cacheIdentifier: String {
        let configuration: String
        switch access {
        case .disabled: configuration = "disabled"
        case .proxy(let baseURL): configuration = "proxy:\(baseURL.absoluteString)"
        case .directToken(let token): configuration = "application:\(token)"
        case .userToken(let token): configuration = "user:\(token)"
        }
        return "tmdb:" + MetadataDiscoveryHTTPClient.configurationFingerprint(configuration)
    }

    public func discover(_ request: HeroDiscoveryRequest) async throws -> [MediaItem] {
        try Task.checkCancellation()
        guard isEnabled, request.limit > 0 else { return [] }
        var feeds: [[MediaItem]] = []
        var currentlyAiring = Set<String>()
        for feed in Self.feeds(for: request) {
            try Task.checkCancellation()
            let response = try await http.decode(
                Response.self,
                from: makeRequest(path: feed.path, query: feed.query)
            )
            let items = response.results.prefix(100).compactMap { $0.mediaItem(kind: feed.kind) }
            if feed.isCurrentlyAiring {
                currentlyAiring.formUnion(items.map(\.id))
            }
            feeds.append(items)
        }
        try Task.checkCancellation()
        let recent = feeds.map { items in
            items.filter { item in
                request.recency.includesRelease(of: item, at: request.now)
                    || (item.kind == .series && currentlyAiring.contains(item.id))
            }
        }
        return Self.interleaved(recent, limit: request.limit)
    }

    /// Dedicated browse feeds do not apply Home's recent-release cutoff.
    public func browse(
        _ feed: DiscoverFeed, page: Int = 1, language: String = "en",
        region: String? = Locale.current.region?.identifier, now: Date = Date()
    ) async throws -> DiscoverPage {
        guard isEnabled else { throw DiscoverFeedError.metadataUnavailable }
        guard (1...500).contains(page) else { throw AppError.invalidResponse }
        try Task.checkCancellation()
        let path: String
        var query = [
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "language", value: language.replacingOccurrences(of: "_", with: "-")),
            URLQueryItem(name: "include_adult", value: "false")
        ]
        let chart = DiscoverChartPolicy(feed: feed, language: language, region: region, now: now)
        switch feed {
        case .trending:
            path = "3/trending/all/day"
        case .popularMovies, .upcomingMovies:
            path = "3/discover/movie"
            query += [
                URLQueryItem(name: "sort_by", value: "popularity.desc"),
                URLQueryItem(name: "include_video", value: "false")
            ]
            if let region = chart.region {
                query.append(.init(name: "region", value: region))
                query.append(.init(name: "with_release_type", value: "2|3|4|5"))
                if let dates = chart.dates {
                    query.append(.init(name: "release_date.lte", value: dates.upperBound))
                    if feed == .upcomingMovies {
                        query.append(.init(name: "release_date.gte", value: dates.lowerBound))
                    }
                }
            }
        case .popularSeries, .upcomingSeries:
            path = "3/discover/tv"
            query += [.init(name: "sort_by", value: "popularity.desc"),
                      .init(name: "without_genres", value: "10763,10767"),
                      .init(name: "include_null_first_air_dates", value: "false")]
            if feed == .popularSeries {
                query += [.init(name: "air_date.gte", value: Self.day(now.addingTimeInterval(-14 * 86_400))),
                          .init(name: "air_date.lte", value: Self.day(now))]
            }
        }
        if let dates = chart.dates {
            let key = feed.kind == .movie ? "primary_release_date" : "first_air_date"
            query += [.init(name: "\(key).gte", value: dates.lowerBound),
                      .init(name: "\(key).lte", value: dates.upperBound)]
        }
        if let votes = chart.minimumVotes, let rating = chart.minimumRating {
            query += [.init(name: "vote_count.gte", value: String(votes)),
                      .init(name: "vote_average.gte", value: String(rating))]
        }
        let response = try await http.decode(
            BrowseResponse.self, from: makeRequest(path: path, query: query)
        )
        try Task.checkCancellation()
        guard response.page == page, response.total_pages >= 0,
              response.results.isEmpty || response.total_pages >= page else {
            throw MetadataDiscoveryHTTPError.invalidResponse
        }
        var seen = Set<String>()
        let ranked = chart.ranked(response.results, genres: \.genre_ids, countries: \.origin_country,
                                  language: \.original_language, votes: \.vote_count, poster: \.poster_path)
        let items = ranked.compactMap { record -> MediaItem? in
            let kind = feed.kind ?? (record.media_type == "movie" ? .movie : .series)
            return record.mediaItem(kind: kind)
        }.filter { seen.insert($0.id).inserted }
        return DiscoverPage(
            items: items,
            nextPage: !response.results.isEmpty && page < min(response.total_pages, 500) ? page + 1 : nil
        )
    }

    private struct BrowseResponse: Decodable, Sendable {
        let page: Int
        let total_pages: Int
        let results: [Record]
    }

    private func makeRequest(path: String, query: [URLQueryItem]) throws -> URLRequest {
        let url = access.metadataAPIBaseURL.appendingPathComponent(path)
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw MetadataDiscoveryHTTPError.invalidResponse
        }
        components.queryItems = (components.queryItems ?? []) + query
        guard let finalURL = components.url else { throw MetadataDiscoveryHTTPError.invalidResponse }
        var request = URLRequest(url: finalURL)
        for (name, value) in access.metadataAuthorizationHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    private struct Feed {
        var path: String
        var kind: MediaItemKind
        var query: [URLQueryItem]
        var isCurrentlyAiring = false
    }

    private static func feeds(for request: HeroDiscoveryRequest) -> [Feed] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let today = calendar.startOfDay(for: request.now)
        let cutoff = request.recency.cutoff(at: request.now)
        let language = request.language.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
        let common = [
            URLQueryItem(name: "language", value: language.isEmpty ? "en" : language),
            URLQueryItem(name: "page", value: "1")
        ]
        var feeds = [
            Feed(path: "3/trending/movie/week", kind: .movie, query: common),
            Feed(path: "3/trending/tv/week", kind: .series, query: common)
        ]
        for kind in [MediaItemKind.movie, .series] {
            let movie = kind == .movie
            let dateKey = movie ? "primary_release_date" : "first_air_date"
            var query = common + [
                URLQueryItem(name: "include_adult", value: "false"),
                URLQueryItem(name: "sort_by", value: "popularity.desc"),
                URLQueryItem(name: "vote_count.gte", value: movie ? "100" : "50"),
                URLQueryItem(name: "vote_average.gte", value: "6.0"),
                URLQueryItem(name: "\(dateKey).gte", value: day(cutoff)),
                URLQueryItem(name: "\(dateKey).lte", value: day(today))
            ]
            if movie {
                let region = request.region.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                query.append(URLQueryItem(name: "region", value: region.isEmpty ? "US" : region))
                query.append(URLQueryItem(name: "include_video", value: "false"))
            } else {
                query.append(URLQueryItem(name: "include_null_first_air_dates", value: "false"))
            }
            feeds.append(Feed(path: "3/discover/\(movie ? "movie" : "tv")", kind: kind, query: query))
        }
        // This endpoint verifies episodes airing in the next seven days; a show's
        // original premiere remains unchanged even when an older series qualifies.
        feeds.append(Feed(
            path: "3/tv/on_the_air", kind: .series,
            query: common + [URLQueryItem(name: "timezone", value: "UTC")],
            isCurrentlyAiring: true
        ))
        return feeds
    }

    private static let dayStyle = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
    private static func day(_ date: Date) -> String { date.formatted(dayStyle) }

    private static func interleaved(_ feeds: [[MediaItem]], limit: Int) -> [MediaItem] {
        var result: [MediaItem] = []
        var seen = Set<String>()
        let depth = feeds.map(\.count).max() ?? 0
        for index in 0..<depth {
            for feed in feeds where index < feed.count {
                let item = feed[index]
                guard seen.insert(item.id).inserted else { continue }
                result.append(item)
                if result.count == limit { return result }
            }
        }
        return result
    }

    private struct Response: Decodable, Sendable {
        let results: [Record]

        private enum CodingKeys: String, CodingKey { case results, success }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            guard try container.decodeIfPresent(Bool.self, forKey: .success) != false else {
                throw DecodingError.dataCorruptedError(
                    forKey: .success, in: container, debugDescription: "TMDb reported an unsuccessful response"
                )
            }
            results = try container.decode([Record].self, forKey: .results)
        }
    }

    private struct Record: Decodable, Sendable {
        let id: Int?
        let adult: Bool?
        let media_type: String?
        let title: String?
        let name: String?
        let original_title: String?
        let original_name: String?
        let overview: String?
        let poster_path: String?
        let backdrop_path: String?
        let release_date: String?
        let first_air_date: String?
        let success: Bool?
        let genre_ids: [Int]?
        let origin_country: [String]?
        let original_language: String?
        let vote_count: Int?

        func mediaItem(kind: MediaItemKind) -> MediaItem? {
            guard success != false, let id, id > 0, adult != true,
                  media_type == nil || media_type == (kind == .movie ? "movie" : "tv"),
                  let title = Self.text(kind == .movie ? title : name) else { return nil }
            let date = kind == .movie ? release_date : first_air_date
            return MediaItem(
                id: "tmdb:\(kind.rawValue):\(id)",
                title: title,
                originalTitle: Self.text(kind == .movie ? original_title : original_name),
                kind: kind,
                overview: Self.text(overview),
                productionYear: date.flatMap { Int($0.prefix(4)) },
                releaseDate: Self.releaseDate(date),
                posterURL: Self.image(poster_path, size: "w500"),
                backdropURL: Self.image(backdrop_path, size: "w1280"),
                heroBackdropURL: Self.image(backdrop_path, size: "original"),
                providerIDs: ["Tmdb": String(id)],
                discoverySources: [.tmdb],
                metadataProvenance: MetadataProvenance([
                    .title: MetadataAttribution(
                        source: .tmdb,
                        sourceURL: URL(string: "https://www.themoviedb.org/\(kind == .movie ? "movie" : "tv")/\(id)")
                    )
                ]),
                availability: .unknown,
                locallyValidatedPlayableSource: false
            )
        }

        private static func text(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }

        private static func image(_ path: String?, size: String) -> URL? {
            guard let path = text(path), path.hasPrefix("/"), !path.hasPrefix("//"),
                  !path.contains(".."), !path.contains("?"), !path.contains("#") else { return nil }
            return URL(string: "https://image.tmdb.org/t/p/\(size)\(path)")
        }

        private static func releaseDate(_ raw: String?) -> Date? {
            guard let raw, raw.utf8.count == 10, let date = MediaItem.calendarDayReleaseDate(from: raw),
                  TMDbDiscoveryProvider.day(date) == raw else { return nil }
            return date
        }
    }
}
