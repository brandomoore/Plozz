import XCTest
@testable import CoreModels
@testable import FeatureHome

final class HomeViewModelPendingOutboxTests: XCTestCase {

    private func cwItem(
        id: String,
        account: String,
        lastPlayedAt: Date?,
        resume: TimeInterval? = nil
    ) -> MediaItem {
        var item = MediaItem(id: id, title: "Title-\(id)", kind: .movie)
        item.sourceAccountID = account
        item.lastPlayedAt = lastPlayedAt
        item.resumePosition = resume
        item.sources = [
            MediaSourceRef(accountID: account, itemID: id, resumePosition: resume, lastPlayedAt: lastPlayedAt)
        ]
        return item
    }

    private func mutation(
        account: String,
        itemID: String,
        capturedAt: Date,
        resume: TimeInterval? = nil,
        played: Bool? = nil,
        clearResume: Bool = false
    ) -> WatchMutation {
        WatchMutation(
            capturedAt: capturedAt,
            canonicalMediaID: "local:\(itemID)",
            resumePosition: resume,
            played: played,
            clearResume: clearResume,
            targets: [WatchMutationTarget(accountID: account, itemID: itemID)]
        )
    }

    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let t1 = Date(timeIntervalSince1970: 2_000)
    private let t2 = Date(timeIntervalSince1970: 3_000)

    func testEmptyPendingLeavesRowUnchanged() {
        let items = [
            cwItem(id: "a", account: "p", lastPlayedAt: t1),
            cwItem(id: "b", account: "p", lastPlayedAt: t0)
        ]
        XCTAssertEqual(
            HomeViewModel.reconcileContinueWatching(items, pending: []).map(\.id),
            ["a", "b"],
            "With no pending writes the fetched row is returned untouched"
        )
    }

    func testInProgressPlayFloatsTitleToFrontWithFreshRecency() {
        let items = [
            cwItem(id: "b", account: "p", lastPlayedAt: t1),
            cwItem(id: "a", account: "p", lastPlayedAt: t0, resume: 10)
        ]
        let pending = [mutation(account: "p", itemID: "a", capturedAt: t2, resume: 900)]

        let result = HomeViewModel.reconcileContinueWatching(items, pending: pending)
        XCTAssertEqual(result.map(\.id), ["a", "b"], "The just-resumed title floats to the front")

        let a = try! XCTUnwrap(result.first { $0.id == "a" })
        XCTAssertEqual(a.lastPlayedAt, t2, "Recency is stamped from the pending play's capturedAt")
        XCTAssertEqual(a.resumePosition, 900, "Resume position reflects the in-flight write")
        XCTAssertEqual(a.sources.first?.lastPlayedAt, t2, "Matching source ref is stamped too")
        XCTAssertEqual(a.sources.first?.resumePosition, 900)
    }

    func testFinishedPlayDropsTitleFromRow() {
        let items = [
            cwItem(id: "a", account: "p", lastPlayedAt: t0, resume: 500),
            cwItem(id: "b", account: "p", lastPlayedAt: t1)
        ]
        let pending = [mutation(account: "p", itemID: "a", capturedAt: t2, resume: 0, played: true, clearResume: true)]

        let result = HomeViewModel.reconcileContinueWatching(items, pending: pending)
        XCTAssertEqual(result.map(\.id), ["b"], "A finished title leaves Continue Watching")
    }

    func testSupersededPendingWriteIsIgnored() {
        let items = [
            cwItem(id: "a", account: "p", lastPlayedAt: t2, resume: 900),
            cwItem(id: "b", account: "p", lastPlayedAt: t1)
        ]
        let pending = [mutation(account: "p", itemID: "a", capturedAt: t0, resume: 100)]

        let result = HomeViewModel.reconcileContinueWatching(items, pending: pending)
        XCTAssertEqual(result.map(\.id), ["a", "b"], "Order unchanged")
        let a = try! XCTUnwrap(result.first { $0.id == "a" })
        XCTAssertEqual(a.lastPlayedAt, t2, "A superseded write must not rewind recency")
        XCTAssertEqual(a.resumePosition, 900, "A superseded write must not rewind resume")
    }

    func testMarkUnwatchedNeitherReordersNorDrops() {
        let items = [
            cwItem(id: "a", account: "p", lastPlayedAt: t0),
            cwItem(id: "b", account: "p", lastPlayedAt: t1)
        ]
        let pending = [mutation(account: "p", itemID: "a", capturedAt: t2, played: false)]

        let result = HomeViewModel.reconcileContinueWatching(items, pending: pending)
        XCTAssertEqual(result.map(\.id), ["b", "a"], "Non-play mutation leaves the server order intact")
    }

    func testUnwatchedResetCannotReturnFromStaleFeedOrCarriedResume() {
        let item = cwItem(id: "a", account: "plex", lastPlayedAt: t0, resume: 600)
        let unrelated = cwItem(id: "a", account: "other", lastPlayedAt: t1, resume: 900)
        var reset = WatchMutation(
            capturedAt: t2, canonicalMediaID: "movie", played: false, clearResume: true,
            targets: [
                .init(accountID: "plex", itemID: "a"),
                .init(accountID: "jellyfin", itemID: "jf")
            ]
        )
        reset.targets.removeFirst()
        let result = HomeViewModel.reconcileContinueWatching([item, unrelated], pending: [reset])
        XCTAssertEqual(result.map(\.sourceAccountID), ["other"])
        XCTAssertTrue(HomeViewModel.reconcileContinueWatching(
            [], pending: [reset],
            appliedRecency: ["plex:a": .init(capturedAt: t0, appliedAt: t2)],
            carryForward: [item], now: t2
        ).isEmpty)
    }

    func testNewerPlaybackStillWinsOverAnOlderUnwatchedReset() {
        let item = cwItem(id: "a", account: "plex", lastPlayedAt: t2, resume: 600)
        let reset = mutation(account: "plex", itemID: "a", capturedAt: t1, played: false, clearResume: true)
        XCTAssertEqual(
            HomeViewModel.reconcileContinueWatching([item], pending: [reset]).first?.resumePosition,
            600
        )
    }

    func testSupersededServerTargetNeverReplaysTheOldResetAfterRestoration() throws {
        let item = cwItem(id: "a", account: "plex", lastPlayedAt: t0, resume: 600)
        var reset = mutation(account: "plex", itemID: "a", capturedAt: t2, played: false, clearResume: true)
        reset.supersededTargetIDs = ["plex:a"]
        let restored = try JSONDecoder().decode(WatchMutation.self, from: JSONEncoder().encode(reset))
        XCTAssertEqual(HomeViewModel.reconcileContinueWatching([item], pending: [restored]), [item])
        XCTAssertNil(MediaItemMutation(watchMutation: restored))
        XCTAssertEqual(restored.optimisticTargets.map(\.id), ["plex:a"])
    }

    func testResetRecognizesAlreadyObservedServerPlaybackAheadOfTheClientClock() throws {
        let observed = t1.addingTimeInterval(0.75)
        for played in [nil, false, true] as [Bool?] {
            var reset = mutation(account: "plex", itemID: "a", capturedAt: t1, played: played, clearResume: true)
            reset.observedLastPlayedAt = ["plex:a": observed]
            let restored = try JSONDecoder().decode(WatchMutation.self, from: JSONEncoder().encode(reset))
            XCTAssertEqual(restored.observedLastPlayedAt, reset.observedLastPlayedAt)
            for withSources in [false, true] {
                var stale = cwItem(id: "a", account: "plex", lastPlayedAt: observed, resume: 600)
                if !withSources { stale.sources = [] }
                XCTAssertTrue(HomeViewModel.reconcileContinueWatching([stale], pending: [restored]).isEmpty)
                var newer = cwItem(id: "a", account: "plex", lastPlayedAt: observed.addingTimeInterval(1), resume: 900)
                if !withSources { newer.sources = [] }
                XCTAssertEqual(HomeViewModel.reconcileContinueWatching([newer], pending: [restored]), [newer])
                var unrelated = stale
                unrelated.sourceAccountID = "other"
                unrelated.sources = []
                XCTAssertEqual(HomeViewModel.reconcileContinueWatching([unrelated], pending: [restored]), [unrelated])
            }
        }
    }

    func testObservedServerPlaybackDoesNotHideANewerMergedSource() {
        var card = cwItem(id: "a", account: "plex", lastPlayedAt: t2, resume: 600)
        card.sources.append(.init(accountID: "jellyfin", itemID: "b", resumePosition: 900, lastPlayedAt: t2))
        var reset = mutation(account: "plex", itemID: "a", capturedAt: t0, played: false, clearResume: true)
        reset.observedLastPlayedAt = ["plex:a": t2, "jellyfin:b": t1]
        XCTAssertEqual(HomeViewModel.reconcileContinueWatching([card], pending: [reset]), [card])
    }

    func testMatchesMergedCardViaAnySourceRef() {
        var merged = MediaItem(id: "primary", title: "Dune", kind: .movie)
        merged.sourceAccountID = "plex"
        merged.lastPlayedAt = t0
        merged.sources = [
            MediaSourceRef(accountID: "plex", itemID: "primary", lastPlayedAt: t0),
            MediaSourceRef(accountID: "jelly", itemID: "jf-id", lastPlayedAt: t0)
        ]
        let other = cwItem(id: "other", account: "plex", lastPlayedAt: t1)
        let pending = [mutation(account: "jelly", itemID: "jf-id", capturedAt: t2, resume: 1200)]

        let result = HomeViewModel.reconcileContinueWatching([other, merged], pending: pending)
        XCTAssertEqual(result.map(\.id), ["primary", "other"], "Merged card floats via its Jellyfin source")
        let dune = try! XCTUnwrap(result.first { $0.id == "primary" })
        XCTAssertEqual(dune.lastPlayedAt, t2)
        XCTAssertEqual(dune.sources.first { $0.accountID == "jelly" }?.lastPlayedAt, t2)
        XCTAssertEqual(dune.sources.first { $0.accountID == "jelly" }?.resumePosition, 1200)
        XCTAssertEqual(dune.sources.first { $0.accountID == "plex" }?.lastPlayedAt, t0)
    }

    // MARK: - Drain-time inflation clamp (h2-cw-clamp)

    func testPeerWriteCannotChangeOrRemovePlaybackOriginsHistory() {
        var card = cwItem(id: "a", account: "origin", lastPlayedAt: t0, resume: 90)
        card.usesPlaybackOriginForHistory = true
        card.sources.append(MediaSourceRef(accountID: "peer", itemID: "b", resumePosition: 300))
        for update in [mutation(account: "peer", itemID: "b", capturedAt: t2, resume: 300),
                       mutation(account: "peer", itemID: "b", capturedAt: t2, clearResume: true)] {
            XCTAssertEqual(HomeViewModel.reconcileContinueWatching([card], pending: [update]), [card])
        }
        let removal = mutation(account: "origin", itemID: "a", capturedAt: t2, clearResume: true)
        XCTAssertTrue(HomeViewModel.reconcileContinueWatching([card], pending: [removal]).isEmpty)
    }

    /// Plex timestamps an offline resume when the queued write reaches the server, not when
    /// playback occurred.
    func testFreshRecencyClampsInflatedPlexSourceDownAndReorders() {
        let items = [
            cwItem(id: "a", account: "plex", lastPlayedAt: t2, resume: 900), // inflated to drain time
            cwItem(id: "b", account: "plex", lastPlayedAt: t1)               // genuinely newer than real play
        ]
        let recency = ["plex:a": AppliedResumeRecord(capturedAt: t0, appliedAt: t2)]

        let result = HomeViewModel.reconcileContinueWatching(
            items, pending: [], appliedRecency: recency, now: t2, clampFreshness: 60
        )
        XCTAssertEqual(result.map(\.id), ["b", "a"], "The re-floated title drops back below the genuinely-newer one")
        let a = try! XCTUnwrap(result.first { $0.id == "a" })
        XCTAssertEqual(a.lastPlayedAt, t0, "Recency is clamped down to the real play time")
        XCTAssertEqual(a.sources.first?.lastPlayedAt, t0, "The source ref is clamped too")
    }

    func testStaleRecencyDoesNotClampGenuineLaterPlay() {
        let items = [
            cwItem(id: "a", account: "plex", lastPlayedAt: t2, resume: 900),
            cwItem(id: "b", account: "plex", lastPlayedAt: t1)
        ]
        let recency = ["plex:a": AppliedResumeRecord(capturedAt: t0, appliedAt: t0)]

        let result = HomeViewModel.reconcileContinueWatching(
            items, pending: [], appliedRecency: recency,
            now: t0.addingTimeInterval(61), clampFreshness: 60
        )
        XCTAssertEqual(result.map(\.id), ["a", "b"], "A stale record leaves a genuine later play on top")
        let a = try! XCTUnwrap(result.first { $0.id == "a" })
        XCTAssertEqual(a.lastPlayedAt, t2, "A stale record must not rewind a genuine later play")
    }

    func testClampNeverRaisesRecency() {
        let items = [cwItem(id: "a", account: "plex", lastPlayedAt: t0, resume: 900)]
        let recency = ["plex:a": AppliedResumeRecord(capturedAt: t1, appliedAt: t1)] // capturedAt newer than reported

        let result = HomeViewModel.reconcileContinueWatching(
            items, pending: [], appliedRecency: recency, now: t1, clampFreshness: 60
        )
        let a = try! XCTUnwrap(result.first { $0.id == "a" })
        XCTAssertEqual(a.lastPlayedAt, t0, "The clamp is strictly downward — it never raises recency")
    }

    func testClampIsNoOpWhenServerHonoredCapturedAt() {
        let items = [
            cwItem(id: "a", account: "jelly", lastPlayedAt: t0, resume: 900),
            cwItem(id: "b", account: "jelly", lastPlayedAt: t1)
        ]
        let recency = ["jelly:a": AppliedResumeRecord(capturedAt: t0, appliedAt: t1)]

        let result = HomeViewModel.reconcileContinueWatching(
            items, pending: [], appliedRecency: recency, now: t1, clampFreshness: 60
        )
        XCTAssertEqual(result.map(\.id), ["b", "a"], "Order reflects the untouched server recency")
        let a = try! XCTUnwrap(result.first { $0.id == "a" })
        XCTAssertEqual(a.lastPlayedAt, t0, "No inflation to undo ⇒ no change")
    }

    func testClampOnMergedCardRefoldsAcrossSources() {
        var merged = MediaItem(id: "primary", title: "Dune", kind: .movie)
        merged.sourceAccountID = "plex"
        merged.lastPlayedAt = t2 // folded from the inflated Plex source
        merged.resumePosition = 900
        merged.sources = [
            MediaSourceRef(accountID: "plex", itemID: "primary", resumePosition: 900, lastPlayedAt: t2),
            MediaSourceRef(accountID: "jelly", itemID: "jf-id", lastPlayedAt: t0)
        ]
        let other = cwItem(id: "other", account: "plex", lastPlayedAt: t1)
        let recency = ["plex:primary": AppliedResumeRecord(capturedAt: t0, appliedAt: t2)]

        let result = HomeViewModel.reconcileContinueWatching(
            [merged, other], pending: [], appliedRecency: recency, now: t2, clampFreshness: 60
        )
        XCTAssertEqual(result.map(\.id), ["other", "primary"], "The de-inflated merged card sorts below the newer one")
        let dune = try! XCTUnwrap(result.first { $0.id == "primary" })
        XCTAssertEqual(dune.lastPlayedAt, t0, "Card recency re-folds down to the clamped source")
        XCTAssertEqual(dune.sources.first { $0.accountID == "plex" }?.lastPlayedAt, t0, "Only the Plex source is clamped")
        XCTAssertEqual(dune.sources.first { $0.accountID == "jelly" }?.lastPlayedAt, t0, "The Jellyfin source is untouched")
    }
}
