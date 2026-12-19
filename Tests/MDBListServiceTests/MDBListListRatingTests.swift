import CoreModels
import Foundation
@testable import MDBListService
@testable import TestSupportNetworking
import XCTest

final class MDBListListRatingTests: XCTestCase {
    func testAggregateVisibilityRespectsSpoilersAndSelectedSourceOrder() {
        var item = MediaItem(id: "movie", title: "Film", kind: .movie)
        var settings = DetailPageSettings(
            ratingSourceOrder: [.imdb, .tmdb, .metacritic],
            enabledRatingSources: [.tmdb, .metacritic]
        )
        let scores = [
            ExternalRating(source: .metacritic, value: 97, scale: .outOfHundred),
            ExternalRating(source: .imdb, value: 9, scale: .outOfTen),
            ExternalRating(source: .tmdb, value: 7.4, scale: .outOfTen)
        ]
        let spoilers = SpoilerSettings(hideRatingsUntilWatched: true)
        var visibility = MDBListRatingVisibility(item: item, settings: settings, spoilers: spoilers)
        XCTAssertFalse(visibility.allowsScores)
        XCTAssertTrue(visibility.visibleScores(scores).isEmpty)
        item.isPlayed = true
        visibility = MDBListRatingVisibility(item: item, settings: settings, spoilers: spoilers)
        XCTAssertTrue(visibility.allowsScores)
        XCTAssertEqual(visibility.visibleScores(scores).map(\.source), [.tmdb, .metacritic])
        settings.showsHeaderRatings = false
        visibility = MDBListRatingVisibility(item: item, settings: settings, spoilers: spoilers)
        XCTAssertFalse(visibility.allowsScores)
        XCTAssertTrue(visibility.visibleScores(scores).isEmpty)
    }

    func testAggregateRatingsFollowCategoryOverridesEvenWhenLegacySelectionIsEmpty() {
        var settings = DetailPageSettings(enabledRatingSources: [])
        settings.setEnabled(true, provider: .init(.tmdb), for: .shows)
        let score = ExternalRating(source: .tmdb, value: 7.4, scale: .outOfTen)
        for kind: MediaItemKind in [.movie, .series] {
            let item = MediaItem(id: "item", title: "Title", kind: kind)
            let visibility = MDBListRatingVisibility(item: item, settings: settings, spoilers: .default)
            XCTAssertEqual(visibility.allowsScores, kind == .series)
            XCTAssertEqual(visibility.visibleScores([score]), kind == .series ? [score] : [])
        }
    }

    func testRatingIsPreciseAndWritesAndRemovalUseEpisodeIDOnly() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let item = MediaItem(
            id: "episode", title: "Pilot", kind: .episode,
            providerIDs: ["Tmdb": "21", "SeriesTmdb": "7"]
        )
        let title = try XCTUnwrap(MDBListTitleIdentity(item))
        http.stub(pathSuffix: "/sync/state/episode/tmdb", json: """
        {"type":"episode","provider":"tmdb","items":[{"id":21,"rating":8,"rating_precise":7.5}]}
        """)
        http.stub(pathSuffix: "/sync/ratings", json: #"{"updated":{"episodes":1}}"#)
        http.stub(pathSuffix: "/sync/ratings/remove", json: #"{"removed":{"episodes":1}}"#)
        let state = try await client.titleState(for: title)
        XCTAssertEqual(state.personalRating, 7.5)
        try await client.setRating(8.5, for: title)
        try await client.setRating(nil, for: title)
        let update = try XCTUnwrap((http.sent[1].json?["episodes"] as? [[String: Any]])?.first)
        XCTAssertEqual(update["rating"] as? Double, 8.5)
        XCTAssertEqual(update["ids"] as? [String: Int], ["tmdb": 21])
        let removal = try XCTUnwrap((http.sent[2].json?["episodes"] as? [[String: Any]])?.first)
        XCTAssertNil(removal["rating"])
        XCTAssertNil(http.sent[2].json?["shows"])
    }

    func testConflictingIdentitiesAndInvalidRatingsNeverSendWrites() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        var item = MediaItem(id: "1", title: "Title", kind: .movie, providerIDs: ["Tmdb": "9", "TMDb ID": "10"])
        XCTAssertNil(MDBListTitleIdentity(item))
        item.kind = .episode
        item.providerIDs = ["SeriesTmdb": "9"]
        XCTAssertNil(MDBListTitleIdentity(item))
        item.providerIDs["Tmdb"] = "9"
        XCTAssertNil(MDBListTitleIdentity(item))
        item.kind = .movie
        let title = try XCTUnwrap(MDBListTitleIdentity(item))
        for invalid in [0, 8.25, 11, Double.nan] {
            do {
                try await client.setRating(invalid, for: title)
                XCTFail("Invalid score")
            } catch MDBListCatalogError.invalidRating {}
        }
        XCTAssertTrue(http.sent.isEmpty)
        http.stub(pathSuffix: "/sync/ratings", json: #"{"updated":{"movies":0},"errors":[{}]}"#)
        do {
            try await client.setRating(9, for: title)
            XCTFail("A failed update must not look like success")
        } catch MDBListCatalogError.unconfirmedWrite {}
    }

    func testUnknownStateDoesNotMeanUnratedAndProviderScoresKeepTheirScales() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let title = try XCTUnwrap(MDBListTitleIdentity(MediaItem(
            id: "1", title: "Film", kind: .movie, providerIDs: ["TMDb": "9"]
        )))
        http.stub(pathSuffix: "/sync/state/movie/tmdb", json: #"{"type":"movie","provider":"tmdb","items":[],"not_found":[9]}"#)
        do {
            _ = try await client.titleState(for: title)
            XCTFail("No match is not an unrated match")
        } catch MDBListCatalogError.missingTitle {}
        http.stub(pathSuffix: "/tmdb/movie/9", json: """
        {"id":9,"ratings":[{"source":"imdb","value":7.3},{"source":"tomatoes","value":84},
          {"source":"popcorn","value":77},{"source":"letterboxd","value":99},{"source":"other","value":5}]}
        """)
        let ratings = try await client.sourceRatings(for: title)
        XCTAssertEqual(ratings.map(\.source), [.imdb, .rottenTomatoes, .rottenTomatoesAudience])
        XCTAssertEqual(ratings.map(\.scale), [.outOfTen, .percent, .percent])
    }
}
