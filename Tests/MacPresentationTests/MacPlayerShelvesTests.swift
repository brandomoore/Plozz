import CoreModels
import XCTest
@testable import AppShellMac

@MainActor
final class MacPlayerShelvesTests: XCTestCase {
    private let playing = MediaItem(id: "two", title: "Night", kind: .episode, seasonNumber: 1, episodeNumber: 2,
                                    seriesID: "show", seasonID: "first", sourceAccountID: "home")

    func testContinueWatchingKeepsSameIDsOnOtherAccountsAndRejectsUnscopedOrUnplayableRows() {
        let other = playing.taggingSource("away")
        let movie = MediaItem(id: "movie", title: "Coast", kind: .movie, resumePosition: 480, sourceAccountID: "home")
        let merged = MediaItem(id: "alias", title: "Night", kind: .episode, sourceAccountID: "away",
                               sources: [.init(accountID: "home", itemID: playing.id)])
        let rows = MacPlayerShelves.resumeItems([
            playing, other, other, merged,
            MediaItem(id: "sibling", title: "Dawn", kind: .episode, seriesID: "show", sourceAccountID: "home"),
            MediaItem(id: "unknown", title: "Missing account", kind: .movie),
            MediaItem(id: "show", title: "Series", kind: .series, sourceAccountID: "home"),
            MediaItem(id: "virtual", title: "Future", kind: .episode, locallyValidatedPlayableSource: false,
                      sourceAccountID: "home"),
            movie, movie.taggingSource("away")
        ], excluding: playing)
        XCTAssertEqual(rows.map(\.id), ["two", "movie", "movie"])
        XCTAssertEqual(rows.compactMap(\.sourceAccountID), ["away", "home", "away"])
        XCTAssertEqual(rows.last?.resumePosition, 480)
    }

    func testSeasonOrdersPlayableRowsAndNeverRetagsConflictingChildren() {
        let first = MediaItem(id: "one", title: "Morning", kind: .episode, episodeNumber: 1)
        let third = MediaItem(id: "three", title: "Evening", kind: .episode, episodeNumber: 3)
        let episodes = MacPlayerShelves.episodeItems([
            third, playing, first.taggingSource("away"), first, first,
            MediaItem(id: "wrong", title: "Another season", kind: .episode, seasonID: "second"),
            MediaItem(id: "conflict", title: "Another show", kind: .episode, seriesID: "other"),
            MediaItem(id: "bonus", title: "Bonus", kind: .episode, isExtra: true),
            MediaItem(id: "future", title: "Not aired", kind: .episode, scheduledAirDate: .distantFuture)
        ], for: playing, seasonID: playing.seasonID, number: playing.seasonNumber)
        XCTAssertEqual(episodes.map(\.id), ["one", "two", "three"])
        XCTAssertTrue(episodes.allSatisfy { $0.sourceAccountID == "home" && $0.seriesID == "show" && $0.seasonID == "first" })
        XCTAssertEqual(episodes.first?.seasonEpisodeLabel, "S1 E1")
    }
}
