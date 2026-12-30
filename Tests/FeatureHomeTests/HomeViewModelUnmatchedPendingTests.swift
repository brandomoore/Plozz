import XCTest
@testable import CoreModels
@testable import FeatureHome

final class HomeViewModelUnmatchedPendingTests: XCTestCase {

    private func cwItem(id: String, account: String, lastPlayedAt: Date?) -> MediaItem {
        var item = MediaItem(id: id, title: "Title-\(id)", kind: .movie)
        item.sourceAccountID = account
        item.lastPlayedAt = lastPlayedAt
        item.sources = [MediaSourceRef(accountID: account, itemID: id, lastPlayedAt: lastPlayedAt)]
        return item
    }

    private func mutation(
        account: String,
        itemID: String,
        capturedAt: Date,
        resume: TimeInterval? = nil,
        played: Bool? = nil
    ) -> WatchMutation {
        WatchMutation(
            capturedAt: capturedAt,
            canonicalMediaID: "local:\(itemID)",
            resumePosition: resume,
            played: played,
            targets: [WatchMutationTarget(accountID: account, itemID: itemID)]
        )
    }

    private let t0 = Date(timeIntervalSince1970: 1_000)
    private let t1 = Date(timeIntervalSince1970: 2_000)

    func testFreshPlayForATitleTheFeedOmittedNeverReachesTheRow() {
        let fetched = [cwItem(id: "already-on-row", account: "plex", lastPlayedAt: t0)]
        let pending = [mutation(account: "plex", itemID: "just-started-from-search", capturedAt: t1, resume: 300)]

        let reconciled = HomeViewModel.reconcileContinueWatching(fetched, pending: pending)

        XCTAssertEqual(
            reconciled.map(\.id),
            ["already-on-row"],
            "The overlay never invents a card, so a just-started title the server has not listed yet stays invisible"
        )
    }

    func testUnmatchedHelperNamesThePlayTheRowCouldNotShow() {
        let fetched = [cwItem(id: "already-on-row", account: "plex", lastPlayedAt: t0)]
        let pending = [mutation(account: "plex", itemID: "just-started-from-search", capturedAt: t1, resume: 300)]

        XCTAssertEqual(
            HomeViewModel.unmatchedPendingTargets(in: fetched, pending: pending),
            ["plex:just-started-from-search"]
        )
    }

    func testPlayThatMatchesAFetchedCardIsNotReportedAsAGap() {
        let fetched = [cwItem(id: "a", account: "plex", lastPlayedAt: t0)]
        let pending = [mutation(account: "plex", itemID: "a", capturedAt: t1, resume: 300)]

        XCTAssertTrue(HomeViewModel.unmatchedPendingTargets(in: fetched, pending: pending).isEmpty)
    }

    func testFinishedPlayAbsentFromTheFeedIsNotAGap() {
        let fetched = [cwItem(id: "a", account: "plex", lastPlayedAt: t0)]
        let pending = [mutation(account: "plex", itemID: "finished", capturedAt: t1, played: true)]

        XCTAssertTrue(HomeViewModel.unmatchedPendingTargets(in: fetched, pending: pending).isEmpty)
    }

    func testMatchesAgainstEverySourceRefOnAMergedCard() {
        var merged = MediaItem(id: "jf-1", title: "Merged", kind: .movie)
        merged.sourceAccountID = "jellyfin"
        merged.sources = [
            MediaSourceRef(accountID: "jellyfin", itemID: "jf-1"),
            MediaSourceRef(accountID: "plex", itemID: "px-1")
        ]

        let pending = [mutation(account: "plex", itemID: "px-1", capturedAt: t1, resume: 120)]

        XCTAssertTrue(
            HomeViewModel.unmatchedPendingTargets(in: [merged], pending: pending).isEmpty,
            "The play landed on a server this merged card already represents"
        )
    }

    func testNoPendingWritesMeansNoGap() {
        let fetched = [cwItem(id: "a", account: "plex", lastPlayedAt: t0)]
        XCTAssertTrue(HomeViewModel.unmatchedPendingTargets(in: fetched, pending: []).isEmpty)
    }
}

final class ContinueWatchingDiagnosticsRowTests: XCTestCase {

    func testWatchedWithNoResumeOffsetIsFlaggedAsSuspect() {
        let row = ContinueWatchingDiagnostics.ServerRow(
            id: "1", kind: "movie", title: "Finished", viewOffsetMS: 0, durationMS: 7_200_000, viewCount: 1
        )
        XCTAssertTrue(
            row.looksAlreadyWatched,
            "A title the server counts as watched, with no resume point, should not be in a resume feed"
        )
    }

    func testResumePointAtTheVeryEndIsFlaggedAsSuspect() {
        let row = ContinueWatchingDiagnostics.ServerRow(
            id: "2", kind: "episode", title: "Credits", viewOffsetMS: 6_960_000, durationMS: 7_200_000, viewCount: 0
        )
        XCTAssertTrue(row.looksAlreadyWatched, "A resume point sitting in the credits is a finish the server never recorded")
    }

    func testGenuineMidwayResumeIsNotSuspect() {
        let row = ContinueWatchingDiagnostics.ServerRow(
            id: "3", kind: "movie", title: "Halfway", viewOffsetMS: 3_600_000, durationMS: 7_200_000, viewCount: 0
        )
        XCTAssertFalse(row.looksAlreadyWatched)
    }

    func testNextUpSuggestionIsNotSuspect() {
        let row = ContinueWatchingDiagnostics.ServerRow(
            id: "4", kind: "episode", title: "Next up", viewOffsetMS: nil, durationMS: 7_200_000, viewCount: 0
        )
        XCTAssertFalse(row.looksAlreadyWatched)
    }

    func testFeedLineCountsSuspectRows() {
        let line = ContinueWatchingDiagnostics.serverFeedLine(
            provider: "plex",
            accountID: "acct",
            endpoint: "/library/onDeck",
            rows: [
                .init(id: "1", kind: "movie", title: "Finished", viewOffsetMS: 0, durationMS: 100, viewCount: 1),
                .init(id: "2", kind: "movie", title: "Halfway", viewOffsetMS: 50, durationMS: 100, viewCount: 0)
            ]
        )
        XCTAssertTrue(line.contains("rows=2"))
        XCTAssertTrue(line.contains("suspect=1"))
        XCTAssertTrue(line.contains("<<SUSPECT-ALREADY-WATCHED"))
    }

    func testOverlayLineCallsOutAPlayWithNoCard() {
        let line = ContinueWatchingDiagnostics.overlayLine(
            fetched: 5, reconciled: 5, pending: 1, unmatched: ["plex:99"]
        )
        XCTAssertTrue(line.contains("<<PENDING-PLAY-WITH-NO-CARD"))
        XCTAssertTrue(line.contains("plex:99"))
    }

    func testHomeMutationLineCallsOutADroppedPlay() {
        let dropped = ContinueWatchingDiagnostics.homeMutationLine(
            played: nil, resumePosition: 300, onRow: false, reloadScheduled: false, state: "loading"
        )
        XCTAssertTrue(dropped.contains("<<DROPPED-NO-ROW-UPDATE"))

        let handled = ContinueWatchingDiagnostics.homeMutationLine(
            played: nil, resumePosition: 300, onRow: false, reloadScheduled: true, state: "loaded"
        )
        XCTAssertFalse(handled.contains("<<DROPPED-NO-ROW-UPDATE"))
    }
}

/// Plex hides dismissed titles from the Continue Watching hub but leaves their resume positions in
/// the feed without a dismissal flag.
final class ContinueWatchingDiagnosticsDiffTests: XCTestCase {

    private func row(_ id: String, _ title: String, pct: Int = 40) -> ContinueWatchingDiagnostics.ServerRow {
        .init(id: id, kind: "movie", title: title, viewOffsetMS: pct * 100, durationMS: 10_000, viewCount: nil)
    }

    func testTitleInFeedButNotInHubIsFlagged() {
        let line = ContinueWatchingDiagnostics.feedVersusHubLine(
            feed: [row("1", "Kept"), row("2", "Dismissed")],
            hub: [row("1", "Kept")],
            hubEndpoint: "/hubs/continueWatching/items"
        )
        XCTAssertTrue(line.contains("feedOnly=1"))
        XCTAssertTrue(line.contains("FEED-ONLY"))
        XCTAssertTrue(line.contains("<<SHOWN-BY-US-BUT-NOT-BY-PLEX"))
        XCTAssertTrue(line.contains("Dismissed"))
    }

    func testDismissedTitleIsNotOtherwiseSuspicious() {
        let dismissed = row("2", "Dismissed", pct: 40)
        XCTAssertFalse(
            dismissed.looksAlreadyWatched,
            "Nothing about the row itself betrays the dismissal; only the diff can"
        )
        XCTAssertTrue(
            ContinueWatchingDiagnostics
                .feedVersusHubLine(feed: [dismissed], hub: [], hubEndpoint: "/hubs/continueWatching/items")
                .contains("<<SHOWN-BY-US-BUT-NOT-BY-PLEX")
        )
    }

    func testAgreeingListsProduceNoFindings() {
        let line = ContinueWatchingDiagnostics.feedVersusHubLine(
            feed: [row("1", "A"), row("2", "B")],
            hub: [row("2", "B"), row("1", "A")],
            hubEndpoint: "/hubs/continueWatching/items"
        )
        XCTAssertTrue(line.contains("feedOnly=0"))
        XCTAssertTrue(line.contains("hubOnly=0"))
        XCTAssertFalse(line.contains("<<"), "Order alone is not a disagreement")
    }

    func testTitleInHubButNotInFeedIsReportedSeparately() {
        let line = ContinueWatchingDiagnostics.feedVersusHubLine(
            feed: [],
            hub: [row("9", "Missing from our row")],
            hubEndpoint: "/hubs/continueWatching/items"
        )
        XCTAssertTrue(line.contains("hubOnly=1"))
        XCTAssertTrue(line.contains("<<PLEX-SHOWS-IT-WE-DO-NOT"))
    }

    func testUnavailableHubIsNotReadAsDismissal() {
        let line = ContinueWatchingDiagnostics.feedVersusHubLine(
            feed: [row("1", "A")],
            hub: nil,
            hubEndpoint: "/hubs/continueWatching",
            hubError: "notFound"
        )
        XCTAssertTrue(line.contains("UNAVAILABLE"))
        XCTAssertTrue(line.contains("<<CANNOT-CONFIRM-DISMISSALS"))
        XCTAssertFalse(
            line.contains("<<SHOWN-BY-US-BUT-NOT-BY-PLEX"),
            "A hub we could not reach proves nothing about any title"
        )
    }
}
