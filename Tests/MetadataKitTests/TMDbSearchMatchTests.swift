import XCTest
import CoreModels
@testable import MetadataKit

/// Coverage for picking the right title out of a TMDb search.
///
/// Worth pinning because the failure is silent: TMDb ranks by popularity, so a
/// modest title returns a more famous one containing the same words, and the
/// app then shows one film under another's name with nothing marking it a guess.
final class TMDbSearchMatchTests: XCTestCase {
    func testCreditPosterRejectsFuzzyResultsAndRetriesWithoutYear() async {
        for hasExactMatch in [false, true] {
            let fixture = TMDbTVDBDiscoveryFixture { request, _ in
                let query = TMDbTVDBDiscoveryFixture.query(request)
                if hasExactMatch, query["year"] == nil {
                    return .init(json: #"{"results":[{"title":"DÚNE!","poster_path":"/dune.jpg"}]}"#)
                }
                return .init(json: #"{"results":[{"title":"Dune: Part Two","poster_path":"/sequel.jpg"}]}"#)
            }
            let resolver = TMDbPersonCreditArtworkResolver(
                access: .proxy(baseURL: URL(string: "https://tmdb.example")!), http: fixture.http
            )
            let poster = await resolver.posterURL(title: "Dune", year: 2021, isSeries: false)
            XCTAssertEqual(poster, hasExactMatch ? URL(string: "https://image.tmdb.org/t/p/w342/dune.jpg") : nil)
            let requests = await fixture.recorded()
            XCTAssertEqual(requests.map { TMDbTVDBDiscoveryFixture.query($0)["year"] }, ["2021", nil])
        }
    }

    private func result(_ title: String, _ year: Int?) -> TMDbMetadataProvider.SearchResult {
        TMDbMetadataProvider.SearchResult(
            id: 1,
            poster_path: nil,
            title: title,
            name: nil,
            release_date: year.map { "\($0)-01-01" },
            first_air_date: nil,
            original_language: "en"
        )
    }

    private func query(_ title: String, year: Int?) -> MetadataQuery {
        MetadataQuery(
            contentType: .movie,
            kind: .movie,
            title: title,
            alternateTitle: nil,
            year: year,
            seasonNumber: nil,
            episodeNumber: nil,
            animeIDs: AnimeIDs(),
            providerIDs: [:]
        )
    }

    /// The case that shipped wrong: Emma Watson's The Circle opened Kingsman.
    func testExactTitleBeatsMorePopularSubstringMatch() {
        let results = [result("Kingsman: The Golden Circle", 2017), result("The Circle", 2017)]
        let best = TMDbMetadataProvider.bestMatch(
            for: query("The Circle", year: 2017), among: results
        )
        XCTAssertEqual(best?.displayTitle, "The Circle")
    }

    /// Two films of the same name: the year decides.
    func testYearDisambiguatesIdenticalTitles() {
        let results = [result("The Circle", 1939), result("The Circle", 2017)]
        let best = TMDbMetadataProvider.bestMatch(
            for: query("The Circle", year: 2017), among: results
        )
        XCTAssertEqual(best?.year, 2017)
    }

    /// No exact match is not a reason to return nothing — a server spelling a
    /// title differently is still usually asking for the popular one.
    func testFallsBackToProviderOrderWhenNothingMatchesExactly() {
        let results = [result("Kingsman: The Golden Circle", 2017)]
        let best = TMDbMetadataProvider.bestMatch(
            for: query("The Circle", year: 2017), among: results
        )
        XCTAssertEqual(best?.displayTitle, "Kingsman: The Golden Circle")
    }

    /// An exact match with a disagreeing year still beats a fuzzy one: sources
    /// disagree about years far more often than about titles.
    func testExactTitleWinsEvenWhenYearDisagrees() {
        let results = [result("Kingsman: The Golden Circle", 2017), result("The Circle", 2016)]
        let best = TMDbMetadataProvider.bestMatch(
            for: query("The Circle", year: 2017), among: results
        )
        XCTAssertEqual(best?.displayTitle, "The Circle")
    }

    func testOriginalLanguageIsNormalizedForPlayback() {
        XCTAssertEqual(
            TMDbMetadataProvider.normalizedLanguage(" EN "),
            "en"
        )
    }

    func testBlankOriginalLanguageIsUnknown() {
        XCTAssertNil(TMDbMetadataProvider.normalizedLanguage("  "))
        XCTAssertNil(TMDbMetadataProvider.normalizedLanguage(nil))
    }

    func testReleaseTypeMappingKeepsDigitalDistinctFromStreaming() {
        XCTAssertEqual(TMDbMetadataProvider.releaseKind(3), .theatrical)
        XCTAssertEqual(TMDbMetadataProvider.releaseKind(4), .digital)
        XCTAssertEqual(TMDbMetadataProvider.releaseKind(5), .physical)
        XCTAssertNil(TMDbMetadataProvider.releaseKind(99))
    }

    func testReleaseDateParsesCivilDateFromTimestamp() {
        let date = TMDbMetadataProvider.releaseDate(
            "2026-08-03T00:00:00.000Z"
        )
        let components = Calendar.current.dateComponents(
            [.year, .month, .day],
            from: try! XCTUnwrap(date)
        )
        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 8)
        XCTAssertEqual(components.day, 3)
    }
}
