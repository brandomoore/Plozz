import CoreModels
import Foundation
import XCTest
@testable import MetadataKit

final class DiscoverFeedProviderTests: XCTestCase {
    func testUnavailablePublicMetadataDoesNotAskForMediaServerSignIn() async {
        do {
            _ = try await TMDbDiscoveryProvider(access: .disabled).browse(.trending)
            XCTFail("Disabled metadata must report an explicit unavailable state")
        } catch {
            XCTAssertEqual(error as? DiscoverFeedError, .metadataUnavailable)
        }
    }

    func testBrowseUsesSeparateUpcomingPremiereFeedsAndPreservesFutureTitles() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { request, _ in
            let tv = request.url!.path.hasSuffix("/tv")
            return .init(json: """
            {"page":1,"total_pages":3,"results":[
              {"id":7,"\(tv ? "name" : "title")":"Future","\(tv ? "first_air_date" : "release_date")":"2026-07-01"}
            ]}
            """)
        }
        let provider = TMDbDiscoveryProvider(access: .directToken("fixture"), http: fixture.http)
        let now = Date(timeIntervalSince1970: 1_779_494_400)
        let movies = try await provider.browse(.upcomingMovies, language: "fr_CA", region: "DE", now: now)
        let series = try await provider.browse(.upcomingSeries, language: "fr_CA", now: now)
        XCTAssertEqual(movies.items.count, 1)
        XCTAssertEqual(series.items.count, 1)
        XCTAssertEqual(movies.nextPage, 2)
        XCTAssertNotEqual(movies.items.first?.id, series.items.first?.id)
        let requests = await fixture.recorded()
        XCTAssertEqual(requests.map { $0.url!.path }, ["/3/discover/movie", "/3/discover/tv"])
        let movie = TMDbTVDBDiscoveryFixture.query(requests[0]), tv = TMDbTVDBDiscoveryFixture.query(requests[1])
        XCTAssertEqual(movie["primary_release_date.gte"], "2026-05-24")
        XCTAssertEqual(movie["release_date.lte"], "2026-08-21")
        XCTAssertEqual(movie["region"], "DE")
        XCTAssertEqual(movie["language"], "fr-CA")
        XCTAssertEqual(tv["first_air_date.gte"], "2026-05-24")
        XCTAssertEqual(tv["first_air_date.lte"], "2026-08-21")
        XCTAssertNil(tv["vote_count.gte"], "Unreleased premieres need not have audience votes")
    }

    func testPopularChartsAskForRatedReleasesInOneRequestPerPage() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { _, _ in .init(json: """
        {"page":1,"total_pages":1,"results":[
          {"id":1,"name":"News","genre_ids":[10763]},
          {"id":2,"name":"International hit","origin_country":["KR"],"poster_path":"/hit.jpg"},
          {"id":3,"name":"Talk","genre_ids":[10767]},
          {"id":4,"name":"Second","poster_path":"/2.jpg"},
          {"id":5,"name":"Third","poster_path":"/3.jpg"},
          {"id":6,"name":"Fourth","poster_path":"/4.jpg"},
          {"id":7,"name":"Fifth","poster_path":"/5.jpg"},
          {"id":8,"name":"Sixth","poster_path":"/6.jpg"},
          {"id":9,"name":"Local hit","origin_country":["DE"],"poster_path":"/local.jpg"}
        ]}
        """) }
        let provider = TMDbDiscoveryProvider(access: .directToken("fixture"), http: fixture.http)
        let german = try await provider.browse(.popularSeries, language: "en", region: "DE",
                                              now: Date(timeIntervalSince1970: 1_779_494_400))
        let korean = try await provider.browse(.popularSeries, language: "en", region: "KR")
        _ = try await provider.browse(.popularMovies, language: "en", region: "KR")
        XCTAssertEqual(german.items.map(\.title), ["International hit", "Second", "Third", "Fourth", "Fifth", "Local hit", "Sixth"])
        XCTAssertEqual(korean.items.suffix(2).map(\.title), ["Sixth", "Local hit"])
        let requests = await fixture.recorded()
        XCTAssertEqual(requests.count, 3)
        let tv = TMDbTVDBDiscoveryFixture.query(requests[0]), film = TMDbTVDBDiscoveryFixture.query(requests[2])
        XCTAssertEqual(tv["without_genres"], "10763,10767")
        XCTAssertEqual(tv["vote_count.gte"], "50")
        XCTAssertEqual(tv["air_date.gte"], "2026-05-09")
        XCTAssertEqual(tv["air_date.lte"], "2026-05-23")
        XCTAssertNil(tv["with_original_language"])
        XCTAssertEqual(film["vote_count.gte"], "70")
        XCTAssertEqual(film["vote_average.gte"], "6")
        XCTAssertEqual(film["region"], "KR")
        XCTAssertNotNil(film["release_date.lte"])
    }

    func testTrendingRejectsPeopleAdultTitlesAndDuplicateIdentities() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { _, _ in .init(json: """
        {"page":1,"total_pages":1,"results":[
          {"id":1,"media_type":"movie","title":"Movie","vote_count":3},
          {"id":1,"media_type":"movie","title":"Duplicate","vote_count":3},
          {"id":1,"media_type":"tv","name":"Series","vote_count":100,"poster_path":"/series.jpg"},
          {"id":2,"media_type":"person","name":"Person"},
          {"id":3,"media_type":"movie","title":"Adult","adult":true}
        ]}
        """) }
        let page = try await TMDbDiscoveryProvider(
            access: .directToken("fixture"), http: fixture.http
        ).browse(.trending)
        XCTAssertEqual(page.items.map(\.kind), [.series, .movie])
        XCTAssertNil(page.nextPage)
        XCTAssertTrue(page.items.allSatisfy { !$0.locallyValidatedPlayableSource })
    }

    func testUpcomingUsesViewerLanguageWithoutRemovingInternationalTitlesOrPenalizingAnime() async throws {
        let fixture = TMDbTVDBDiscoveryFixture { _, _ in .init(json: """
        {"page":1,"total_pages":1,"results":[
          {"id":1,"name":"Turkish drama","original_language":"tr","poster_path":"/1"},
          {"id":2,"name":"Anime","original_language":"ja","genre_ids":[16],"poster_path":"/2"},
          {"id":3,"name":"Japanese drama","original_language":"ja","genre_ids":[18],"poster_path":"/3"},
          {"id":4,"name":"English drama","original_language":"en","poster_path":"/4"},
          {"id":5,"name":"Unspecified","poster_path":"/5"},
          {"id":6,"name":"Another premiere","original_language":"en","poster_path":"/6"},
          {"id":7,"name":"Later premiere","original_language":"en","poster_path":"/7"}
        ]}
        """) }
        let provider = TMDbDiscoveryProvider(access: .directToken("fixture"), http: fixture.http)
        let english = try await provider.browse(.upcomingSeries, language: "en@rg=uszzzz", region: nil)
        let turkish = try await provider.browse(.upcomingSeries, language: "tr_TR", region: nil)
        XCTAssertEqual(english.items.map(\.title), [
            "Anime", "English drama", "Unspecified", "Another premiere", "Turkish drama", "Later premiere", "Japanese drama"
        ])
        XCTAssertEqual(turkish.items.prefix(2).map(\.title), ["Turkish drama", "Anime"])
    }
}
