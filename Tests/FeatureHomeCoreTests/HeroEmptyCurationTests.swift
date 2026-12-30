import CoreModels
import XCTest
@testable import FeatureHomeCore

final class HeroEmptyCurationTests: XCTestCase {
    private func settings(_ sources: [HeroSourceKind]) -> HeroSettings {
        HeroSettings(
            isEnabled: true,
            sources: sources,
            maxItems: 8,
            trailersEnabled: false,
            hideWatched: true,
            randomLibraryKeys: [],
            autoAdvance: true,
            autoAdvanceSeconds: 12
        )
    }

    private func item(_ id: String) -> MediaItem {
        MediaItem(id: id, title: id, kind: .movie)
    }

    private let library = HeroRandomLibrary(
        accountID: "a",
        libraryID: "movies",
        kind: .movie
    )

    func testAPopulatedRowMeansAnEmptyCurationIsAFailure() {
        XCTAssertFalse(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([.continueWatching]),
                continueWatching: [item("a")],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: false
            )
        )
    }

    func testOnlyEnabledSourcesCount() {
        XCTAssertTrue(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([.watchlist]),
                continueWatching: [item("a")],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: false
            )
        )
        XCTAssertFalse(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([.watchlist]),
                continueWatching: [],
                watchlist: [item("a")],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: false
            )
        )
    }

    func testAVisibleLibraryKeepsTheRandomSourceAlive() {
        XCTAssertFalse(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([.randomFromLibrary]),
                continueWatching: [],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [library],
                seerConnected: false
            )
        )
        XCTAssertTrue(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([.randomFromLibrary]),
                continueWatching: [],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: false
            )
        )
    }

    func testAConnectedSeerrBlocksAuthorityRatherThanGrantingIt() {
        XCTAssertFalse(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([.featured]),
                continueWatching: [],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: true
            )
        )
        XCTAssertFalse(
            HeroEmptyCuration.isAuthoritative(
                settings: settings(HeroSourceKind.allCases),
                continueWatching: [],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: true
            )
        )
    }

    func testAnUnconfiguredSeerrAbstainsSoTheOtherSourcesDecide() {
        XCTAssertTrue(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([.featured]),
                continueWatching: [],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: false
            )
        )
        XCTAssertFalse(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([.featured, .continueWatching]),
                continueWatching: [item("a")],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: false
            )
        )
    }

    func testHidingEveryLibraryMakesAnEmptyCurationTheAnswer() {
        XCTAssertTrue(
            HeroEmptyCuration.isAuthoritative(
                settings: settings(HeroSourceKind.allCases),
                continueWatching: [],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: false
            )
        )
    }

    func testAnInactiveHeroIsAlwaysAuthoritative() {
        XCTAssertTrue(
            HeroEmptyCuration.isAuthoritative(
                settings: settings([]),
                continueWatching: [item("a")],
                watchlist: [],
                recentlyAdded: [],
                randomLibraries: [],
                seerConnected: false
            )
        )
    }
}
