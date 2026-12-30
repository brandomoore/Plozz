import XCTest
import CoreModels
@testable import RatingsService

final class TMDbRatingsProviderTests: XCTestCase {
    private func item(
        kind: MediaItemKind,
        title: String = "The Bad Guys 2",
        parentTitle: String? = nil,
        year: Int? = nil,
        providerIDs: [String: String] = [:],
        allowsTitleBasedMetadataMatching: Bool = true
    ) -> MediaItem {
        MediaItem(
            id: "1",
            title: title,
            kind: kind,
            parentTitle: parentTitle,
            productionYear: year,
            providerIDs: providerIDs,
            allowsTitleBasedMetadataMatching: allowsTitleBasedMetadataMatching
        )
    }

    func testPrefersStampedTMDbIDOverSearch() {
        let lookup = TMDbRatingsProvider.lookup(
            for: item(kind: .movie, providerIDs: ["Tmdb": "1175942"])
        )
        guard case let .id(id, kind) = lookup else {
            return XCTFail("expected a direct id lookup, got \(String(describing: lookup))")
        }
        XCTAssertEqual(id, "1175942")
        XCTAssertEqual(kind, .movie)
    }

    func testProviderIDLookupIsCaseInsensitive() {
        // Jellyfin sends the provider key as `Tmdb`, while Plex sends `tmdb`.
        for key in ["Tmdb", "tmdb", "TMDB"] {
            let lookup = TMDbRatingsProvider.lookup(
                for: item(kind: .movie, providerIDs: [key: "27205"])
            )
            guard case let .id(id, _) = lookup else {
                return XCTFail("\(key) did not resolve to an id lookup")
            }
            XCTAssertEqual(id, "27205")
        }
    }

    func testNonNumericProviderIDFallsBackToSearch() {
        let lookup = TMDbRatingsProvider.lookup(
            for: item(kind: .movie, providerIDs: ["Tmdb": "not-an-id"])
        )
        guard case .search = lookup else {
            return XCTFail("expected search fallback, got \(String(describing: lookup))")
        }
    }

    func testMovieSearchCorroboratesWithYear() {
        let lookup = TMDbRatingsProvider.lookup(for: item(kind: .movie, year: 2025))
        guard case let .search(title, year, kind) = lookup else {
            return XCTFail("expected a search lookup")
        }
        XCTAssertEqual(title, "The Bad Guys 2")
        XCTAssertEqual(year, 2025)
        XCTAssertEqual(kind, .movie)
    }

    func testSeriesSearchOmitsYear() {
        let lookup = TMDbRatingsProvider.lookup(
            for: item(kind: .series, title: "Severance", year: 2025)
        )
        guard case let .search(_, year, kind) = lookup else {
            return XCTFail("expected a search lookup")
        }
        XCTAssertNil(year)
        XCTAssertEqual(kind, .tv)
    }

    func testEpisodesAndSeasonsGetNoRating() {
        for kind in [MediaItemKind.episode, .season] {
            XCTAssertNil(
                TMDbRatingsProvider.lookup(
                    for: item(
                        kind: kind,
                        title: "Good News About Hell",
                        parentTitle: "Severance",
                        providerIDs: ["Tmdb": "95396"]
                    )
                ),
                "\(kind) must not borrow the series' score"
            )
        }
    }

    func testUnsupportedKindsAreSkippedEntirely() {
        for kind in [MediaItemKind.folder, .collection, .video, .unknown] {
            XCTAssertNil(
                TMDbRatingsProvider.lookup(for: item(kind: kind)),
                "\(kind) should not produce a TMDb lookup"
            )
        }
    }

    func testBlankTitleWithNoIDProducesNoLookup() {
        XCTAssertNil(TMDbRatingsProvider.lookup(for: item(kind: .movie, title: "   ")))
    }

    func testDisabledTitleMatchingStillAllowsExactIDOnly() {
        XCTAssertNil(
            TMDbRatingsProvider.lookup(
                for: item(
                    kind: .movie,
                    allowsTitleBasedMetadataMatching: false
                )
            )
        )
        guard case let .id(id, _) = TMDbRatingsProvider.lookup(
            for: item(
                kind: .movie,
                providerIDs: ["Tmdb": "27205"],
                allowsTitleBasedMetadataMatching: false
            )
        ) else {
            return XCTFail("an exact id should remain usable")
        }
        XCTAssertEqual(id, "27205")
    }

    func testYearParameterDiffersByKind() {
        // TMDb silently ignores the wrong year parameter and returns unfiltered matches.
        XCTAssertEqual(TMDbRatingsProvider.Kind.movie.yearParameter, "year")
        XCTAssertEqual(TMDbRatingsProvider.Kind.tv.yearParameter, "first_air_date_year")
    }
}
