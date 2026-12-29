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

    func testHeaderLimitAppliesAfterMergingAndDoesNotTrimFullInformation() throws {
        let item = MediaItem(id: "movie", title: "Film", kind: .movie)
        let settings = DetailPageSettings(headerRatingLimit: .two)
        let visibility = MDBListRatingVisibility(item: item, settings: settings, spoilers: .default)
        let native = ExternalRating(source: .rottenTomatoes, value: 90, scale: .percent)
        let scores = [
            ExternalRating(source: .tmdb, value: 7, scale: .outOfTen),
            ExternalRating(source: .metacritic, value: 80, scale: .outOfHundred),
            ExternalRating(source: .letterboxd, value: 4, scale: .outOfFive)
        ]
        let supplemental = visibility.visibleScores(scores)
        XCTAssertEqual(supplemental.count, 3)
        let header = settings.headerRatings(from: supplemental.mergedWithAuthoritative([native]),
                                            isAnime: false, hidesRatings: false)
        XCTAssertEqual(header, [native, scores[2]])
        let full = try XCTUnwrap(visibility.informationScores(scores, existing: [native]))
        XCTAssertEqual(full, [native, scores[2], scores[1], scores[0]])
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

    func testEpisodeScoresUseOnlyTheRequestedRowAndConvertHundredPointScores() async throws {
        let http = RecordingHTTPClient()
        var client = MDBListClient(http: http, accessToken: "fixture")
        client.isSupporter = true
        let matrix = """
        {"ids":{"tmdb":7},"type":"show","ratings":[{"source":"imdb","value":9}],"episode_ratings":{"seasons":[
          {"season_number":1,"episodes":[{"episode_number":3,"imdb_rating":95}]},
          {"season_number":2,"episodes":[{"episode_number":1,"imdb_rating":88},
            {"episode_number":3,"rating":80,"imdb_rating":73,"imdb_votes":42,"tmdb_rating":81,"tmdb_votes":8}]}
        ]}}
        """
        http.stub(pathSuffix: "/tmdb/show/7", json: matrix)
        http.stub(pathSuffix: "/tmdb/show/8", json: """
        {"id":8,"episode_ratings":{"overall_average":84,"seasons":[]}}
        """)
        let show = try XCTUnwrap(MDBListTitleIdentity(MediaItem(
            id: "series", title: "Series", kind: .series, providerIDs: ["TMDb": "7"]
        )))
        let showScores = try await client.sourceRatings(for: show)
        XCTAssertEqual(showScores.first?.value, 9)
        let scores = try await client.episodeRatings(series: 7, season: 2, episode: 3)
        XCTAssertEqual(http.sent.first?.queryItems, [.init(name: "append_to_response", value: "episode_ratings")])
        XCTAssertEqual(scores.prefix(2), [
            ExternalRating(source: .imdb, value: 7.3, scale: .outOfTen, ratingCount: 42),
            ExternalRating(source: .tmdb, value: 8.1, scale: .outOfTen, ratingCount: 8)
        ])
        XCTAssertEqual(scores.last?.displayName, "MDBList")
        XCTAssertEqual(scores.last?.displayValue, "80")
        let missing = try await client.episodeRatings(series: 7, season: 2, episode: 2)
        XCTAssertTrue(missing.isEmpty)
        let other = try await client.episodeRatings(series: 7, season: 1, episode: 3)
        XCTAssertEqual(other.first?.value, 9.5)
        XCTAssertEqual(http.sentPaths, ["/tmdb/show/7"])
        let summary = try await client.episodeRatings(series: 8, season: 2, episode: 3)
        XCTAssertTrue(summary.isEmpty)
    }

    func testDetailRevisitsShareRequestsButRevalidateViewerGrantAndExpiry() async throws {
        let http = RecordingHTTPClient()
        let clock = DeviceClock()
        let client = MDBListClient(http: http, accessToken: "fixture", now: { clock.now })
        let title = try XCTUnwrap(MDBListTitleIdentity(MediaItem(
            id: "film", title: "Film", kind: .movie, providerIDs: ["TMDb": "9"]
        )))
        http.stub(pathSuffix: "/tmdb/movie/9", json: #"{"id":9,"score":80}"#)
        http.stub(pathSuffix: "/tmdb/movie/9", json: #"{"id":9,"score":90}"#)
        async let first = client.sourceRatings(for: title)
        async let second = client.sourceRatings(for: title)
        let pair = try await (first, second)
        XCTAssertEqual(pair.0, pair.1)
        clock.advance(43_199)
        let cached = try await client.sourceRatings(for: title)
        XCTAssertEqual(cached.first?.value, 80)
        do {
            _ = try await MDBListClient.$validateScope.withValue({ throw CancellationError() }) {
                try await client.sourceRatings(for: title)
            }
            XCTFail("A cached result must not bypass viewer authorization")
        } catch is CancellationError {}
        XCTAssertEqual(http.sent.count, 1)
        clock.advance(1)
        let fresh = try await client.sourceRatings(for: title)
        XCTAssertEqual(fresh.first?.value, 90)
        var otherViewer = client
        otherViewer.viewer = WatchMutationServerScope(profileID: "other", resolvedAccounts: [])
        _ = try await otherViewer.sourceRatings(for: title)
        _ = try await MDBListClient(http: http, accessToken: "other").sourceRatings(for: title)
        XCTAssertEqual(http.sent.count, 4)
    }

    func testWatchlistWriteDuringPersonalReadDiscardsStaleStateAndRejoinsOnce() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let key = MDBListRatingCache<MDBListTitleState>.Key(viewer: nil, kind: .movie, id: 9)
        http.stub(pathSuffix: "/watchlist/items/add", json: #"{"added":1}"#)
        let state = try await client.stateCache.read(key, client: client) {
            let beforeWrite = http.sentPaths.isEmpty
            if beforeWrite { try await client.setWatchlisted(true, tmdbID: 9, kind: .movie) }
            return .init(id: 9, rating: 7, rating_precise: nil, watchlist: !beforeWrite)
        }
        XCTAssertEqual(state.watchlist, true)
        XCTAssertEqual(state.personalRating, 7)
        XCTAssertEqual(http.sentPaths, ["/watchlist/items/add"])
    }

    func testRepeatedInvalidationOffersRefreshInsteadOfLoopingOrCancelling() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let key = MDBListRatingCache<MDBListTitleState>.Key(viewer: nil, kind: .movie, id: 9)
        http.stub(pathSuffix: "/watchlist/items/add", json: #"{"added":1}"#)
        do {
            _ = try await client.stateCache.read(key, client: client) {
                if http.sentPaths.count < 3 { try await client.setWatchlisted(true, tmdbID: 9, kind: .movie) }
                return .init(id: 9, rating: nil, rating_precise: nil, watchlist: false)
            }
            XCTFail("Superseded state must not escape the cache")
        } catch MDBListCatalogError.stateChanged {}
        XCTAssertEqual(http.sentPaths.count, 2)
    }

    func testUncertainWritesForceReadbackWithoutReplayingTheMutation() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let title = try XCTUnwrap(MDBListTitleIdentity(MediaItem(
            id: "film", title: "Film", kind: .movie, providerIDs: ["TMDb": "9"]
        )))
        let path = "/sync/state/movie/tmdb"
        for item in [#"{"id":9}"#, #"{"id":9,"rating":8}"#, #"{"id":9,"rating":8,"watchlist":true}"#] {
            http.stub(pathSuffix: path, json: #"{"type":"movie","provider":"tmdb","items":[\#(item)]}"#)
        }
        http.stub(pathSuffix: "/sync/ratings", json: "[]")
        http.stub(pathSuffix: "/watchlist/items/add", json: "[]")
        _ = try await client.titleState(for: title)
        do {
            try await client.setRating(8, for: title)
            XCTFail("An unreadable receipt cannot confirm a rating")
        } catch AppError.decoding {}
        let rated = try await client.titleState(for: title)
        XCTAssertEqual(rated.personalRating, 8)
        do {
            try await client.setWatchlisted(true, tmdbID: 9, kind: .movie)
            XCTFail("An unreadable receipt cannot confirm Watchlist membership")
        } catch AppError.decoding {}
        let saved = try await client.titleState(for: title)
        XCTAssertEqual(saved.watchlist, true)
        XCTAssertEqual(http.sentPaths, [path, "/sync/ratings", path, "/watchlist/items/add", path])
    }

    func testPersonalStateUsesConfirmedWritesWithoutReadingAgainUntilExpiry() async throws {
        let http = RecordingHTTPClient()
        let clock = DeviceClock()
        let client = MDBListClient(http: http, accessToken: "fixture", now: { clock.now })
        let title = try XCTUnwrap(MDBListTitleIdentity(MediaItem(
            id: "film", title: "Film", kind: .movie, providerIDs: ["TMDb": "9"]
        )))
        let path = "/sync/state/movie/tmdb"
        http.stub(pathSuffix: path, json: #"{"type":"movie","provider":"tmdb","items":[{"id":9,"watchlist":false}]}"#)
        http.stub(pathSuffix: path, json: #"{"type":"movie","provider":"tmdb","items":[{"id":9,"rating":6}]}"#)
        http.stub(pathSuffix: "/sync/ratings", json: #"{"updated":{"movies":1}}"#)
        http.stub(pathSuffix: "/watchlist/items/add", json: #"{"added":1}"#)
        http.stub(pathSuffix: "/sync/ratings/remove", json: #"{"removed":{"movies":1}}"#)
        _ = try await client.titleState(for: title)
        clock.advance(240)
        try await client.setRating(8.5, for: title)
        try await client.setWatchlisted(true, tmdbID: 9, kind: .movie)
        let updated = try await client.titleState(for: title)
        XCTAssertEqual(updated.personalRating, 8.5)
        XCTAssertEqual(updated.watchlist, true)
        try await client.setRating(nil, for: title)
        let removed = try await client.titleState(for: title)
        XCTAssertNil(removed.personalRating)
        XCTAssertEqual(removed.watchlist, true)
        XCTAssertEqual(http.sentPaths, [path, "/sync/ratings", "/watchlist/items/add", "/sync/ratings/remove"])
        clock.advance(60)
        let refreshed = try await client.titleState(for: title)
        XCTAssertEqual(refreshed.personalRating, 6)
    }

    func testNamedRatingsRemainDistinctAndUseKnownNativeOrNormalizedScales() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let item = MediaItem(id: "film", title: "Film", kind: .movie, providerIDs: ["TMDb": "9"])
        http.stub(pathSuffix: "/tmdb/movie/9", json: """
        {"ids":{"tmdb":9},"score":86,"score_average":89,"ratings":[
          {"source":"trakt","value":78},{"source":"rogerebert","value":3,"score":null},
          {"source":" SCORE_AVERAGE ","score":89},
          {"source":"myanimelist","score":82},{"source":"new_service","score":67},
          {"source":" TRaKt ","score":89},{"source":"metacriticuser","value":null}]}
        """)
        let scores = try await client.sourceRatings(for: XCTUnwrap(MDBListTitleIdentity(item)))
        XCTAssertEqual(scores.map(\.displayName), ["Trakt", "RogerEbert.com", "MyAnimeList", "new_service", "MDBList"])
        XCTAssertEqual(scores.map(\.displayValue), ["78", "75", "82", "67", "86"])
        var settings = DetailPageSettings()
        settings.setEnabled(false, provider: .init(scores[0]), for: .movies)
        settings.setProviderOrder([.init(scores[3]), .init(.imdb), .init(scores[2])])
        let visibility = MDBListRatingVisibility(item: item, settings: settings, spoilers: .default)
        let existing = ExternalRating(source: .imdb, value: 8, scale: .outOfTen)
        XCTAssertTrue(visibility.visibleScores(scores).isEmpty)
        let full = visibility.informationScores(scores, existing: [existing])
        XCTAssertEqual(full?.map(\.id), ["new_service", "imdb", "myanimelist", "mdblist", "rogerebert", "trakt"])
    }

    func testAverageAloneIsNotSubstitutedForTheMDBListScore() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let item = MediaItem(id: "film", title: "Film", kind: .movie, providerIDs: ["TMDb": "9"])
        http.stub(pathSuffix: "/tmdb/movie/9", json: #"{"id":9,"score_average":89}"#)
        let scores = try await client.sourceRatings(for: XCTUnwrap(MDBListTitleIdentity(item)))
        XCTAssertTrue(scores.isEmpty)
    }

    func testMediaInfoUsesNestedTMDbIDAndNormalizesProviderScores() async throws {
        let http = RecordingHTTPClient()
        let client = MDBListClient(http: http, accessToken: "fixture")
        let title = try XCTUnwrap(MDBListTitleIdentity(MediaItem(
            id: "film", title: "Film", kind: .movie, providerIDs: ["TMDb": "9"]
        )))
        http.stub(pathSuffix: "/tmdb/movie/9", json: #"{"id":9,"ids":{"tmdb":10},"ratings":[]}"#)
        http.stub(pathSuffix: "/tmdb/movie/9", json: """
        {"ids":{"tmdb":9,"mdblist":"abc"},"type":"movie","ratings":[{"source":"other","value":"A+"},
         {"source":"imdb","value":7.3,"votes":110},{"source":"tmdb","value":76,"score":76},
         {"source":"letterboxd","value":8,"score":80}]}
        """)
        do {
            _ = try await client.sourceRatings(for: title)
            XCTFail("Conflicting identity")
        } catch MDBListCatalogError.missingTitle {}
        let scores = try await client.sourceRatings(for: title)
        XCTAssertEqual(scores, [
            ExternalRating(source: .imdb, value: 7.3, scale: .outOfTen, ratingCount: 110),
            ExternalRating(source: .tmdb, value: 7.6, scale: .outOfTen),
            ExternalRating(source: .letterboxd, value: 4, scale: .outOfFive)
        ])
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
