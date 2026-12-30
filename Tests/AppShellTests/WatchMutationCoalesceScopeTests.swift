import XCTest
import CoreModels
@testable import AppShell

final class WatchMutationCoalesceScopeTests: XCTestCase {
    private func key(_ item: MediaItem) -> String? {
        WatchMutationFactory.playedToggle(
            item: item,
            played: true,
            primaryAccountID: item.sourceAccountID
        )?.coalesceKey
    }

    func testMovieAndSeriesSharingExternalIDDoNotCoalesce() {
        let movie = MediaItem(id: "m1", title: "Work", kind: .movie,
                              productionYear: 2014,
                              providerIDs: ["tmdb": "550"], sourceAccountID: "acct-a")
        let series = MediaItem(id: "s1", title: "Work", kind: .series,
                               productionYear: 2014,
                               providerIDs: ["tmdb": "550"], sourceAccountID: "acct-a")

        let movieKey = key(movie)
        let seriesKey = key(series)
        XCTAssertNotNil(movieKey)
        XCTAssertNotNil(seriesKey)
        XCTAssertNotEqual(
            movieKey, seriesKey,
            "A movie and a series sharing an external integer id must not share a coalesce key"
        )
    }

    func testGenericEpisodeTitlesAcrossDifferentSeriesDoNotCoalesce() {
        let breakingBadPilot = MediaItem(id: "bb-e1", title: "Pilot", kind: .episode,
                                         parentTitle: "Breaking Bad", seasonNumber: 1,
                                         episodeNumber: 1, sourceAccountID: "acct-a")
        let theWirePilot = MediaItem(id: "tw-e1", title: "Pilot", kind: .episode,
                                     parentTitle: "The Wire", seasonNumber: 1,
                                     episodeNumber: 1, sourceAccountID: "acct-a")

        let bbKey = key(breakingBadPilot)
        let twKey = key(theWirePilot)
        XCTAssertNotNil(bbKey)
        XCTAssertNotNil(twKey)
        XCTAssertNotEqual(
            bbKey, twKey,
            "Two different series' identically-titled pilots must not share a coalesce key"
        )
    }

    func testSameEpisodeAcrossTwoServersStillCoalesces() {
        let onServerA = MediaItem(id: "server-a-item-99", title: "Pilot", kind: .episode,
                                  parentTitle: "Breaking Bad", seasonNumber: 1,
                                  episodeNumber: 1, sourceAccountID: "acct-a")
        let onServerB = MediaItem(id: "server-b-item-42", title: "Pilot", kind: .episode,
                                  parentTitle: "Breaking Bad", seasonNumber: 1,
                                  episodeNumber: 1, sourceAccountID: "acct-b")

        let keyA = key(onServerA)
        let keyB = key(onServerB)
        XCTAssertNotNil(keyA)
        XCTAssertEqual(
            keyA, keyB,
            "The same episode on two servers must share a coalesce key so the writes coalesce"
        )
    }

    // MARK: - Title-fallback must mirror the merge identity (r8-canonicalid)

    func testTwoDifferentSeriesSharingTitleWithoutIDsDoNotCoalesce() {
        let bbcSherlock = MediaItem(id: "srv-a-100", title: "Sherlock", kind: .series,
                                    productionYear: 2010, sourceAccountID: "acct-a")
        let oldSherlock = MediaItem(id: "srv-b-200", title: "Sherlock", kind: .series,
                                    productionYear: 1954, sourceAccountID: "acct-b")

        let a = key(bbcSherlock)
        let b = key(oldSherlock)
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
        XCTAssertNotEqual(
            a, b,
            "Two different id-less series sharing a title must not share a coalesce key"
        )
    }

    func testTwoDifferentYearlessMoviesSharingTitleWithoutIDsDoNotCoalesce() {
        let clipA = MediaItem(id: "srv-a-clip", title: "Home Video", kind: .movie,
                              sourceAccountID: "acct-a")
        let clipB = MediaItem(id: "srv-b-clip", title: "Home Video", kind: .movie,
                              sourceAccountID: "acct-b")

        let a = key(clipA)
        let b = key(clipB)
        XCTAssertNotNil(a)
        XCTAssertNotNil(b)
        XCTAssertNotEqual(
            a, b,
            "Two different year-less id-less movies sharing a title must not coalesce"
        )
    }

    func testSameMovieWithYearAcrossTwoServersWithoutIDsStillCoalesces() {
        let onServerA = MediaItem(id: "srv-a-film", title: "The Matrix", kind: .movie,
                                  productionYear: 1999, sourceAccountID: "acct-a")
        let onServerB = MediaItem(id: "srv-b-film", title: "The Matrix", kind: .movie,
                                  productionYear: 1999, sourceAccountID: "acct-b")

        let a = key(onServerA)
        let b = key(onServerB)
        XCTAssertNotNil(a)
        XCTAssertEqual(
            a, b,
            "The same year-stamped movie on two servers must share a coalesce key"
        )
    }
}
