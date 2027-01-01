import CoreModels
import Foundation
import Synchronization
import XCTest
@testable import MetadataKit

/// A title a provider lists without an id may only gain one from an exact TMDB match: a guess would put another
/// film's poster and details on it.
final class TMDbStrictMatchTests: XCTestCase {
    private final class Requests: Sendable {
        let urls = Mutex<[String]>([])
    }

    private func provider(
        _ pages: [String: String], status: Int = 200, requests: Requests = Requests()
    ) -> TMDbMetadataProvider {
        TMDbMetadataProvider(access: .directToken("test"), detailHTTP: MetadataDiscoveryHTTPClient { request in
            let url = try XCTUnwrap(request.url)
            requests.urls.withLock { $0.append(url.absoluteString) }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "query" }?.value ?? ""
            let body = pages[query] ?? #"{"results":[]}"#
            return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        })
    }

    private func movie(_ id: Int, _ title: String, _ date: String, original: String? = nil) -> String {
        #"{"id":\#(id),"title":"\#(title)","release_date":"\#(date)""#
            + (original.map { #","original_title":"\#($0)""# } ?? "") + "}"
    }

    private func page(_ results: String...) -> String { #"{"results":["# + results.joined(separator: ",") + "]}" }

    func testAnExactTitleInTheYearMatchesEvenBelowAMorePopularOne() async {
        let tmdb = provider(["The Circle": page(
            movie(343674, "Kingsman: The Golden Circle", "2017-09-20"), movie(339988, "The Circle", "2017-04-27")
        )])
        let result = await tmdb.strictMatch(CatalogTitleQuery(title: "The Circle", year: 2017, isSeries: false))
        XCTAssertEqual(result, .matched(tmdbID: "339988"))
    }

    func testTheYearDecidesBetweenRemakesAndAllowsOneYearEitherSide() async {
        let tmdb = provider(["Rescue": page(movie(1, "Rescue", "1987-01-01"), movie(2, "Rescue", "2021-12-30"))])
        let result = await tmdb.strictMatch(CatalogTitleQuery(title: "Rescue", year: 2022, isSeries: false))
        XCTAssertEqual(result, .matched(tmdbID: "2"))
    }

    func testAWrongYearIsNotAMatch() async {
        let tmdb = provider(["Rescue": page(movie(1, "Rescue", "1987-01-01"))])
        let result = await tmdb.strictMatch(CatalogTitleQuery(title: "Rescue", year: 2022, isSeries: false))
        XCTAssertEqual(result, .notFound)
    }

    func testWithoutAYearOnlyAUniqueExactTitleMatches() async {
        let two = provider(["Rescue": page(movie(1, "Rescue", "1987-01-01"), movie(2, "Rescue", "2021-12-30"))])
        let ambiguous = await two.strictMatch(CatalogTitleQuery(title: "Rescue", isSeries: false))
        XCTAssertEqual(ambiguous, .notFound)
        let one = provider(["Rupasi": page(movie(5, "Rupasi", "2022-02-02"), movie(6, "Rupasi Bangla", "2020-01-01"))])
        let unique = await one.strictMatch(CatalogTitleQuery(title: "Rupasi", isSeries: false))
        XCTAssertEqual(unique, .matched(tmdbID: "5"))
    }

    func testANearTitleIsNotAMatch() async {
        let tmdb = provider(["Before": page(movie(9, "Before Sunrise", "1995-01-27"))])
        let result = await tmdb.strictMatch(CatalogTitleQuery(title: "Before", year: 1995, isSeries: false))
        XCTAssertEqual(result, .notFound)
    }

    func testTheNativeTitleMatchesTheOriginalTitle() async {
        let tmdb = provider(["فیلم کوتاه خفقان": page(
            movie(77, "Suffocation", "2024-03-01", original: "فیلم کوتاه خفقان")
        )])
        let result = await tmdb.strictMatch(CatalogTitleQuery(
            title: "Khafaghan", alternateTitle: "فیلم کوتاه خفقان", year: 2024, isSeries: false
        ))
        XCTAssertEqual(result, .matched(tmdbID: "77"))
    }

    func testSeriesSearchTheTVIndexAndFoldLettersTMDBSpellsPlainly() async {
        let requests = Requests()
        let tmdb = provider(["Qegħdin Sew": #"{"results":[{"id":31,"name":"Qeghdin Sew","first_air_date":"2015-10-04"}]}"#],
                            requests: requests)
        let result = await tmdb.strictMatch(CatalogTitleQuery(title: "Qegħdin Sew", isSeries: true))
        XCTAssertEqual(result, .matched(tmdbID: "31"))
        XCTAssertTrue(requests.urls.withLock { $0.allSatisfy { $0.contains("/3/search/tv?") } })
    }

    /// One odd provider name must not block every title after it.
    func testATitleTMDBRefusesIsAMiss() async {
        for status in [400, 414, 422] {
            let result = await provider([:], status: status)
                .strictMatch(CatalogTitleQuery(title: "Rescue", year: 2022, isSeries: false))
            XCTAssertEqual(result, .notFound)
        }
    }

    func testAFailedRequestIsUnavailableNotAMiss() async {
        let tmdb = provider([:], status: 503)
        let result = await tmdb.strictMatch(CatalogTitleQuery(title: "Rescue", year: 2022, isSeries: false))
        XCTAssertEqual(result, .unavailable)
        let disabled = await TMDbMetadataProvider(access: .disabled)
            .strictMatch(CatalogTitleQuery(title: "Rescue", isSeries: false))
        XCTAssertEqual(disabled, .unavailable)
    }
}
