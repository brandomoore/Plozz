import XCTest
@testable import CoreModels

final class RemoveFromContinueWatchingCatalogTests: XCTestCase {

    private func item(
        kind: MediaItemKind = .movie,
        resume: TimeInterval? = nil,
        isPlayed: Bool = false
    ) -> MediaItem {
        MediaItem(
            id: "1",
            title: "Title",
            kind: kind,
            resumePosition: resume,
            isPlayed: isPlayed
        )
    }

    private func actions(for item: MediaItem) -> [MediaItemAction] {
        MediaItemActionCatalog.actions(for: item, supportsWatchState: true)
    }

    func testOfferedForATitleWithSomewhereToResumeFrom() {
        XCTAssertTrue(actions(for: item(resume: 600)).contains(.removeFromContinueWatching))
    }

    func testNotOfferedForATitleThatWasNeverStarted() {
        XCTAssertFalse(actions(for: item()).contains(.removeFromContinueWatching))
    }

    func testUntouchedSuccessorIsRemovableOnlyInAHistoryRow() {
        let episode = item(kind: .episode)
        let context = MediaItemActionContext(isWatchHistoryRow: true)
        XCTAssertFalse(actions(for: episode).contains(.removeFromContinueWatching))
        XCTAssertTrue(MediaItemActionCatalog.actions(for: episode, supportsWatchState: true, context: context).contains(.removeFromContinueWatching))
        XCTAssertFalse(MediaItemActionCatalog.actions(for: episode, supportsWatchState: false, context: context).contains(.removeFromContinueWatching))
        XCTAssertFalse(MediaItemActionCatalog.actions(for: item(kind: .season), supportsWatchState: true, context: context).contains(.removeFromContinueWatching))
    }

    func testOfferedForARewatchOfSomethingAlreadySeen() {
        XCTAssertTrue(
            actions(for: item(resume: 600, isPlayed: true)).contains(.removeFromContinueWatching)
        )
    }

    func testOfferedForAnEpisode() {
        XCTAssertTrue(actions(for: item(kind: .episode, resume: 300)).contains(.removeFromContinueWatching))
    }

    func testNotOfferedForContainers() {
        for kind in [MediaItemKind.series, .season] {
            XCTAssertFalse(
                actions(for: item(kind: kind, resume: 600)).contains(.removeFromContinueWatching),
                "\(kind) has no resume point of its own"
            )
        }
    }

    func testNotOfferedWhenTheProviderCannotWriteWatchState() {
        let offered = MediaItemActionCatalog.actions(
            for: item(resume: 600),
            supportsWatchState: false
        )
        XCTAssertFalse(offered.contains(.removeFromContinueWatching))
    }

    func testTheActionIsNeitherNavigationNorDestructive() {
        XCTAssertFalse(MediaItemAction.removeFromContinueWatching.isNavigation)
        XCTAssertFalse(
            MediaItemAction.removeFromContinueWatching.isDestructive,
            "Nothing is deleted — the file, and the watched history, are untouched"
        )
        XCTAssertFalse(MediaItemAction.removeFromContinueWatching.isDownload)
    }
}

final class RemoveFromContinueWatchingMenuOrderTests: XCTestCase {

    func testItComesLastSoItIsNotHitOnTheWayToSomethingElse() {
        var item = MediaItem(id: "1", title: "Title", kind: .episode, resumePosition: 600)
        item.sourceAccountID = "plex"

        let actions = MediaItemActionCatalog.actions(
            for: item,
            supportsWatchState: true,
            supportsWatchlist: true,
            supportsMetadataRefresh: true,
            downloadState: .some(nil)
        )

        XCTAssertGreaterThan(actions.count, 1, "Precondition: other actions are present to sit above it")
        XCTAssertEqual(actions.last, .removeFromContinueWatching)
    }

    func testTheMenuIsToldToSetItApart() {
        XCTAssertTrue(MediaItemAction.removeFromContinueWatching.isSetApartInMenu)
    }

    func testOnlyHomeRemovalActionsAreSetApart() {
        let setApart = MediaItemAction.allCases.filter(\.isSetApartInMenu)
        XCTAssertEqual(setApart, [.removeFromContinueWatching, .dropShow, .undropShow])
    }
}
