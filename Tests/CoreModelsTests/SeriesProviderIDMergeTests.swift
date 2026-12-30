import XCTest
import CoreModels

/// Plex and Jellyfin can return seasons in Recently Added, where the TMDb ID identifies the season
/// rather than the series.
final class SeriesProviderIDMergeTests: XCTestCase {

    func testBaseIDsAreNotPromotedWhenSourceIsNotASeries() {
        var target: [String: String] = [:]
        target.mergeSeriesProviderIDs(
            from: ["Tmdb": "466392"],
            promotingBaseIDs: false
        )
        XCTAssertNil(
            target.providerID(.seriesTmdb),
            "a season's own tmdb must not become the series tmdb"
        )
    }

    func testBaseIDsArePromotedWhenSourceIsASeries() {
        var target: [String: String] = [:]
        target.mergeSeriesProviderIDs(from: ["Tmdb": "97546"])
        XCTAssertEqual(target.providerID(.seriesTmdb), "97546")
    }

    func testExplicitSeriesIDsTransferEvenWithoutBasePromotion() {
        var target: [String: String] = [:]
        target.mergeSeriesProviderIDs(
            from: ["SeriesTmdb": "97546", "Tmdb": "466392"],
            promotingBaseIDs: false
        )
        XCTAssertEqual(target.providerID(.seriesTmdb), "97546")
    }

    func testFirstMergeWins() {
        var target: [String: String] = [:]
        target.mergeSeriesProviderIDs(from: ["Tmdb": "97546"])
        target.mergeSeriesProviderIDs(from: ["Tmdb": "466392"])
        XCTAssertEqual(
            target.providerID(.seriesTmdb),
            "97546",
            "the series is merged first, so a later season id cannot displace it"
        )
    }
}
