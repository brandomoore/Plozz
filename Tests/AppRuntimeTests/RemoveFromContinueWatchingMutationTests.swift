import XCTest
import CoreModels
@testable import AppRuntime

final class RemoveFromContinueWatchingMutationTests: XCTestCase {

    private func movie(account: String = "plex", id: String = "px-1") -> MediaItem {
        var item = MediaItem(id: id, title: "Abandoned", kind: .movie, resumePosition: 600)
        item.sourceAccountID = account
        item.sources = [MediaSourceRef(accountID: account, itemID: id, providerKind: .plex)]
        return item
    }

    func testClearsTheResumePointWithoutClaimingItWasWatched() {
        let mutation = WatchMutationFactory.removeFromContinueWatching(
            item: movie(),
            primaryAccountID: "plex"
        )

        XCTAssertEqual(mutation?.clearResume, true)
        XCTAssertNil(mutation?.played, "Taking it off the row is not a claim about having seen it")
        XCTAssertNil(mutation?.resumePosition, "There is no position to write — it is being removed")
    }

    func testDoesNotMirrorToTrackers() {
        let mutation = WatchMutationFactory.removeFromContinueWatching(
            item: movie(),
            primaryAccountID: "plex"
        )
        XCTAssertNil(mutation?.trakt)
    }

    func testFansOutToEveryServerHoldingTheTitle() {
        var item = movie()
        item.sources = [
            MediaSourceRef(accountID: "plex", itemID: "px-1", providerKind: .plex),
            MediaSourceRef(accountID: "jellyfin", itemID: "jf-1", providerKind: .jellyfin)
        ]

        let mutation = WatchMutationFactory.removeFromContinueWatching(
            item: item,
            primaryAccountID: "plex"
        )

        XCTAssertEqual(
            Set(mutation?.targets.map(\.id) ?? []),
            ["plex:px-1", "jellyfin:jf-1"]
        )
    }

    func testHonoursCrossServerSyncBeingOff() {
        var item = movie()
        item.sources = [
            MediaSourceRef(accountID: "plex", itemID: "px-1", providerKind: .plex),
            MediaSourceRef(accountID: "jellyfin", itemID: "jf-1", providerKind: .jellyfin)
        ]

        let mutation = WatchMutationFactory.removeFromContinueWatching(
            item: item,
            primaryAccountID: "plex",
            crossServerSync: false
        )

        XCTAssertEqual(mutation?.targets.map(\.id), ["plex:px-1"])
    }

    func testNoMutationWithoutAnyTarget() {
        var orphan = MediaItem(id: "x", title: "No server", kind: .movie, resumePosition: 60)
        orphan.sourceAccountID = nil
        orphan.sources = []

        XCTAssertNil(
            WatchMutationFactory.removeFromContinueWatching(item: orphan, primaryAccountID: nil)
        )
    }
}
