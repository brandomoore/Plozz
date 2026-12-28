import CoreModels
import XCTest
@testable import SeerService

@MainActor
final class SeerBrowseTests: XCTestCase {
    func testAllFiveRoutesPreservePaginationLanguageAndRequestStatus() async throws {
        let paths = ["trending", "movies", "movies/upcoming", "tv", "tv/upcoming"]
        let http = SeerRecordingHTTPClient()
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(
            connection: SeerConnection(baseURL: URL(string: "https://requests.example/seerr")!, apiKey: "fixture")
        ), http: http)
        for (feed, path) in zip(DiscoverFeed.allCases, paths) {
            let tv = feed.kind == .series
            http.enqueueStub(pathSuffix: "/discover/\(path)", json: """
            {"page":2,"totalPages":3,"totalResults":60,"results":[
              {"id":42,"mediaType":"\(tv ? "tv" : "movie")","\(tv ? "name" : "title")":"Title",
               "\(tv ? "firstAirDate" : "releaseDate")":"2026-06-01","mediaInfo":{"status":2}},
              {"id":44,"mediaType":"tv","name":"Nightly news","genreIds":[10763]},
              {"id":43,"mediaType":"movie","title":"Excluded","adult":true}
            ]}
            """)
            let page = try await service.discover(feed, page: 2, language: "fr_CA",
                                                  now: Date(timeIntervalSince1970: 1_779_494_400))
            XCTAssertEqual(page.nextPage, 3)
            XCTAssertEqual(page.items.count, 1)
            XCTAssertEqual(page.items.first?.kind, tv ? .series : .movie)
            XCTAssertEqual(page.items.first?.availability?.rawValue, 2)
            XCTAssertEqual(page.items.first?.locallyValidatedPlayableSource, false)
        }
        XCTAssertEqual(http.sent.map(\.path), paths.map { "/api/v1/discover/\($0)" })
        let queries = http.sent.map { Dictionary(uniqueKeysWithValues: $0.queryItems.map { ($0.name, $0.value ?? "") }) }
        XCTAssertEqual(queries[1]["voteCountGte"], "70")
        XCTAssertEqual(queries[1]["primaryReleaseDateLte"], "2026-05-23")
        XCTAssertEqual(queries[3]["voteCountGte"], "50")
        XCTAssertEqual(queries[3]["firstAirDateLte"], "2026-05-23")
        for request in http.sent {
            let language = request.queryItems.first { $0.name == "language" }?.value
            if request.path == "/api/v1/discover/movies" || request.path == "/api/v1/discover/tv" {
                XCTAssertNil(language, "A display locale must not become an original-language filter")
            } else {
                XCTAssertEqual(language, "fr-CA")
            }
            XCTAssertEqual(request.queryItems.first { $0.name == "page" }?.value, "2")
        }
    }

    func testDiscoverSendsOnlyTheSelectedDisplayLanguage() async throws {
        let http = SeerRecordingHTTPClient()
        let client = SeerClient(config: SeerConfig(
            baseURL: URL(string: "https://requests.example")!, apiKey: "fixture"
        ), http: http)
        let cases: [(DiscoverFeed, String, String, String)] = [
            (.trending, "trending", "en@rg=rozzzz", "en"),
            (.upcomingMovies, "movies/upcoming", "en@rg=rozzzz", "en"),
            (.upcomingSeries, "tv/upcoming", "en@rg=rozzzz", "en"),
            (.upcomingMovies, "movies/upcoming", "pt_BR@rg=uszzzz", "pt-BR"),
            (.upcomingSeries, "tv/upcoming", "zh_Hant_TW@rg=uszzzz", "zh-Hant-TW")
        ]
        for (feed, path, locale, expected) in cases {
            http.stub(pathSuffix: "/discover/\(path)", json: """
            {"page":1,"totalPages":0,"totalResults":0,"results":[]}
            """)
            _ = try await client.discover(.init(feed: feed), page: 1, language: locale)
            XCTAssertEqual(http.sent.last?.queryItems.first { $0.name == "language" }?.value, expected)
        }
    }

    func testTitleSearchAndSeasonQueriesExcludeFormattingOverrides() async throws {
        let http = SeerRecordingHTTPClient()
        let client = SeerClient(config: SeerConfig(
            baseURL: URL(string: "https://requests.example")!, apiKey: "fixture"
        ), http: http)
        http.stub(pathSuffix: "/movie/42", json: #"{"id":42,"title":"Film"}"#)
        http.stub(pathSuffix: "/tv/43", json: #"{"id":43,"name":"Show"}"#)
        http.stub(pathSuffix: "/search", json: #"{"page":1,"totalPages":0,"totalResults":0,"results":[]}"#)
        http.stub(pathSuffix: "/tv/43/season/1", json: #"{"seasonNumber":1,"episodes":[]}"#)

        let language = "en@rg=rozzzz"
        _ = try await client.requestedTitle(.init(mediaType: "movie", tmdbID: 42), language: language, previous: nil)
        _ = try await client.requestedTitle(.init(mediaType: "tv", tmdbID: 43), language: language, previous: nil)
        _ = try await client.search(query: "Show", language: "pt_BR@rg=rozzzz")
        _ = try await client.tvSeason(tmdbID: 43, seasonNumber: 1, language: "zh-Hant-TW-u-rg-rozzzz")

        XCTAssertEqual(http.sent.map { request in
            request.queryItems.first { $0.name == "language" }?.value
        }, ["en", "en", "pt-BR", "zh-Hant-TW"])
    }

    func testUpcomingStopsAtAnEntirePageOutsideTheReleaseWindow() async throws {
        let http = SeerRecordingHTTPClient()
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(
            connection: SeerConnection(baseURL: URL(string: "https://requests.example")!, apiKey: "fixture")
        ), http: http)
        http.stub(pathSuffix: "/discover/tv/upcoming", json: """
        {"page":1,"totalPages":500,"totalResults":10000,"results":[
          {"id":7,"mediaType":"tv","name":"Not soon","firstAirDate":"2099-01-01"}
        ]}
        """)
        let page = try await service.discover(.upcomingSeries, now: Date(timeIntervalSince1970: 1_779_494_400))
        XCTAssertTrue(page.items.isEmpty)
        XCTAssertNil(page.nextPage)
        XCTAssertEqual(http.sent.count, 1)
    }

    func testPopularMovieRankingUsesOriginalLanguageNotTitleOrProductionCountry() async throws {
        let http = SeerRecordingHTTPClient()
        let service = SeerService(connectionStore: InMemorySeerConnectionStore(
            connection: SeerConnection(baseURL: URL(string: "https://requests.example")!, apiKey: "fixture")
        ), http: http)
        http.stub(pathSuffix: "/discover/movies", json: """
        {"page":1,"totalPages":1,"totalResults":3,"results":[
          {"id":1,"mediaType":"movie","title":"English title","originalLanguage":"tr","originCountry":["US"],"posterPath":"/1"},
          {"id":2,"mediaType":"movie","title":"Anime","originalLanguage":"ja","genreIds":[16],"posterPath":"/2"},
          {"id":3,"mediaType":"movie","title":"English film","originalLanguage":"en","originCountry":["GB"],"posterPath":"/3"}
        ]}
        """)
        let page = try await service.discover(.popularMovies, language: "en_US")
        XCTAssertEqual(page.items.map(\.title), ["Anime", "English film", "English title"])
        XCTAssertEqual(http.sent.count, 1)
    }

    func testPopularRoutesDoNotFilterByRegionalOrBareDisplayLanguage() async throws {
        let http = SeerRecordingHTTPClient()
        let client = SeerClient(config: SeerConfig(
            baseURL: URL(string: "https://requests.example")!, apiKey: "fixture"
        ), http: http)
        http.stub(pathSuffix: "/discover/movies", json: """
        {"page":1,"totalPages":0,"totalResults":0,"results":[]}
        """)
        http.stub(pathSuffix: "/discover/tv", json: """
        {"page":1,"totalPages":0,"totalResults":0,"results":[]}
        """)
        for language in ["en_US", "en-US", "en", "ja", "pt_BR", "zh_Hant"] {
            _ = try await client.discoverMovies(language: language)
            _ = try await client.discoverTv(language: language)
        }
        XCTAssertEqual(http.sent.count, 12)
        XCTAssertTrue(http.sent.allSatisfy { $0.queryItems == [URLQueryItem(name: "page", value: "1")] })
    }
}
