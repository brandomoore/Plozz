import XCTest
@testable import CoreModels
@testable import FeatureHome

final class HomeViewModelCarryForwardTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func card(_ id: String, account: String = "plex", resume: TimeInterval? = 600) -> MediaItem {
        var item = MediaItem(id: id, title: "Title-\(id)", kind: .movie)
        item.sourceAccountID = account
        item.resumePosition = resume
        item.lastPlayedAt = now
        item.sources = [MediaSourceRef(accountID: account, itemID: id, resumePosition: resume, lastPlayedAt: now)]
        return item
    }

    private func pendingPlay(_ id: String, account: String = "plex") -> WatchMutation {
        WatchMutation(
            capturedAt: now,
            canonicalMediaID: "local:\(id)",
            resumePosition: 600,
            targets: [WatchMutationTarget(accountID: account, itemID: id)]
        )
    }

    private func applied(_ id: String, account: String = "plex", secondsAgo: TimeInterval) -> [String: AppliedResumeRecord] {
        [
            "\(account):\(id)": AppliedResumeRecord(
                capturedAt: now.addingTimeInterval(-secondsAgo),
                appliedAt: now.addingTimeInterval(-secondsAgo)
            )
        ]
    }

    // MARK: The prediction

    func testACardIsKeptWhileItsWriteIsStillQueued() {
        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [pendingPlay("just-played")],
            carryForward: [card("just-played")],
            now: now
        )
        XCTAssertEqual(result.map(\.id), ["just-played"])
    }

    func testACardIsKeptBrieflyAfterItsWriteLands() {
        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [],
            appliedRecency: applied("just-played", secondsAgo: 3),
            carryForward: [card("just-played")],
            now: now
        )
        XCTAssertEqual(result.map(\.id), ["just-played"])
    }

    // MARK: The server winning

    func testTheServerWinsOnceTheWindowHasPassed() {
        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [],
            appliedRecency: applied("watched-elsewhere", secondsAgo: 3_600),
            carryForward: [card("watched-elsewhere")],
            now: now,
            carryForwardWindow: 300
        )
        XCTAssertTrue(
            result.isEmpty,
            "A stale prediction must never outlive the server's answer, or this becomes the bug it fixes"
        )
    }

    func testACardWeNeverWroteToIsNeverCarried() {
        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [pendingPlay("something-else")],
            carryForward: [card("removed-in-plex")],
            now: now
        )
        XCTAssertTrue(result.isEmpty)
    }

    func testAFinishedTitleIsNotCarried() {
        let finished = card("finished", resume: 0)
        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [],
            appliedRecency: applied("finished", secondsAgo: 3),
            carryForward: [finished],
            now: now
        )
        XCTAssertTrue(result.isEmpty)
    }

    // MARK: No duplicates

    func testTheServersOwnCardReplacesThePredictionRatherThanJoiningIt() {
        let result = HomeViewModel.reconcileContinueWatching(
            [card("just-played")],
            pending: [pendingPlay("just-played")],
            carryForward: [card("just-played")],
            now: now
        )
        XCTAssertEqual(result.map(\.id), ["just-played"], "Exactly one card, the server's")
    }

    func testAMergedCardCoveringThePlayIsNotDuplicated() {
        var merged = MediaItem(id: "jf-1", title: "Merged", kind: .movie)
        merged.sourceAccountID = "jellyfin"
        merged.resumePosition = 600
        merged.sources = [
            MediaSourceRef(accountID: "jellyfin", itemID: "jf-1"),
            MediaSourceRef(accountID: "plex", itemID: "px-1")
        ]

        let result = HomeViewModel.reconcileContinueWatching(
            [merged],
            pending: [pendingPlay("px-1")],
            carryForward: [card("px-1")],
            now: now
        )
        XCTAssertEqual(result.map(\.id), ["jf-1"])
    }

    // MARK: Once the server has answered, it keeps answering

    func testACardTheServerAlreadyShowedUsIsNotCarriedWhenItLaterDisappears() {
        let confirmed: Set<String> = ["plex\u{1}removed-after-playing"]
        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [],
            appliedRecency: applied("removed-after-playing", secondsAgo: 30),
            carryForward: [card("removed-after-playing")],
            serverConfirmed: confirmed,
            now: now
        )
        XCTAssertTrue(
            result.isEmpty,
            "A removal made after the server acknowledged the play must take effect at once, not after the carry window"
        )
    }

    func testACardTheServerHasNotYetShownUsIsStillCarried() {
        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [],
            appliedRecency: applied("just-played", secondsAgo: 3),
            carryForward: [card("just-played")],
            serverConfirmed: [],
            now: now
        )
        XCTAssertEqual(result.map(\.id), ["just-played"])
    }

    func testConfirmingOneTitleDoesNotAffectAnother() {
        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [],
            appliedRecency: applied("just-played", secondsAgo: 3),
            carryForward: [card("just-played")],
            serverConfirmed: ["plex\u{1}something-else"],
            now: now
        )
        XCTAssertEqual(result.map(\.id), ["just-played"])
    }

    func testConfirmationOnAnySourceOfAMergedCardCounts() {
        var merged = MediaItem(id: "jf-1", title: "Merged", kind: .movie)
        merged.sourceAccountID = "jellyfin"
        merged.resumePosition = 600
        merged.sources = [
            MediaSourceRef(accountID: "jellyfin", itemID: "jf-1"),
            MediaSourceRef(accountID: "plex", itemID: "px-1")
        ]

        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [],
            appliedRecency: applied("px-1", secondsAgo: 30),
            carryForward: [merged],
            serverConfirmed: ["plex\u{1}px-1"],
            now: now
        )
        XCTAssertTrue(result.isEmpty)
    }

    // MARK: One server's removal is not another's

    func testARemovalOnOneServerDoesNotDropACardStillInProgressOnAnother() {
        var merged = MediaItem(id: "jf-1", title: "Watched on both", kind: .movie)
        merged.sourceAccountID = "jellyfin"
        merged.resumePosition = 600
        merged.sources = [
            MediaSourceRef(accountID: "jellyfin", itemID: "jf-1"),
            MediaSourceRef(accountID: "plex", itemID: "px-1")
        ]

        let result = HomeViewModel.reconcileContinueWatching(
            [merged],
            pending: [],
            appliedRecency: applied("px-1", secondsAgo: 30),
            carryForward: [merged],
            serverConfirmed: ["plex\u{1}px-1"],
            now: now
        )

        XCTAssertEqual(
            result.map(\.id),
            ["jf-1"],
            "A copy still in progress on another server keeps the card on the row"
        )
    }

    func testACardGoesWhenNoServerReportsItAnyMore() {
        var merged = MediaItem(id: "jf-1", title: "Removed on both", kind: .movie)
        merged.sourceAccountID = "jellyfin"
        merged.resumePosition = 600
        merged.sources = [
            MediaSourceRef(accountID: "jellyfin", itemID: "jf-1"),
            MediaSourceRef(accountID: "plex", itemID: "px-1")
        ]

        let result = HomeViewModel.reconcileContinueWatching(
            [],
            pending: [],
            appliedRecency: applied("px-1", secondsAgo: 30),
            carryForward: [merged],
            serverConfirmed: ["plex\u{1}px-1", "jellyfin\u{1}jf-1"],
            now: now
        )

        XCTAssertTrue(result.isEmpty)
    }

    // MARK: Inertness

    func testNothingHappensWithoutPendingOrAppliedWrites() {
        let result = HomeViewModel.reconcileContinueWatching(
            [card("a")],
            pending: [],
            carryForward: [card("b")],
            now: now
        )
        XCTAssertEqual(result.map(\.id), ["a"], "With no evidence of a write, the feed stands alone")
    }
}

final class HomeRowClearedResumeTests: XCTestCase {

    private func card(_ id: String) -> MediaItem {
        var item = MediaItem(id: id, title: "Title-\(id)", kind: .movie)
        item.sourceAccountID = "plex"
        item.resumePosition = 600
        item.sources = [MediaSourceRef(accountID: "plex", itemID: id, resumePosition: 600)]
        return item
    }

    func testAClearedResumePointTakesTheCardOffTheRow() {
        let mutation = MediaItemMutation(
            itemIDs: ["removed"],
            scopedItemIDs: ["plex:removed"],
            resumePosition: 0,
            playedPercentage: 0
        )

        XCTAssertTrue(mutation.targets(card("removed")))
        XCTAssertEqual(mutation.resumePosition, 0, "0 says there is no position; nil would say nothing at all")
        XCTAssertNil(mutation.played, "Taking it off the row makes no claim about having watched it")
    }

    func testAnAbsentResumePositionIsNotAClearedOne() {
        let unrelated = MediaItemMutation(itemIDs: ["x"], favorite: true)
        XCTAssertNil(unrelated.resumePosition)
    }
}
