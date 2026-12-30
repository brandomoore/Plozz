import XCTest
@testable import CoreModels

final class WatchOutboxEvidenceCoalescingTests: XCTestCase {
    private struct NoopWatchMutationApplier: WatchMutationApplying {
        func setPlayed(_ played: Bool, on target: WatchMutationTarget) async throws {}
        func setResumePosition(_ seconds: TimeInterval, on target: WatchMutationTarget, capturedAt: Date) async throws {}
        func scrobbleTrakt(_ intent: TraktScrobbleIntent) async throws {}
    }

    func testConflictingIDsAndRejectedOriginsKeepSeparateQueuedActions() async {
        for sparse in [false, true] {
            var a = mutation(
                canonicalMediaID: "imdb:tt111",
                identities: [.external(source: "imdb", value: "tt111"), .external(source: "tmdb", value: "123")],
                capturedAt: Date(timeIntervalSince1970: 1_000), accountID: "a"
            )
            a.rejectedSourceIDs = ["b:1"]
            var b = mutation(
                canonicalMediaID: sparse ? "tmdb:123" : "imdb:tt222",
                identities: [.external(source: "tmdb", value: "123")]
                    + (sparse ? [] : [.external(source: "imdb", value: "tt222")]),
                capturedAt: Date(timeIntervalSince1970: 2_000), played: false, accountID: "b"
            )
            b.rejectedSourceIDs = ["a:1"]
            XCTAssertNil(WatchStateReconciler.evidenceMatchIndex(for: b, in: [a]))
            let reconciler = WatchStateReconciler(store: InMemoryWatchMutationStore(), applier: NoopWatchMutationApplier())
            await reconciler.enqueue(a)
            await reconciler.enqueue(b)
            let queued = await reconciler.snapshot().pending
            XCTAssertEqual(queued.count, 2)
            XCTAssertEqual(queued.first?.played, true)
            XCTAssertEqual(queued.last?.played, false)
        }
    }

    private func mutation(
        canonicalMediaID: String,
        identities: [MediaIdentity],
        kind: MediaItemKind? = .movie,
        title: String? = "dune",
        year: Int? = 2021,
        capturedAt: Date,
        played: Bool = true,
        accountID: String = "acct",
        seasonNumber: Int? = nil,
        episodeNumber: Int? = nil
    ) -> WatchMutation {
        WatchMutation(
            capturedAt: capturedAt,
            canonicalMediaID: canonicalMediaID,
            seasonNumber: seasonNumber,
            episodeNumber: episodeNumber,
            played: played,
            targets: [WatchMutationTarget(accountID: accountID, itemID: "1")],
            identities: identities,
            kind: kind,
            anchorTitle: title,
            anchorYear: year
        )
    }

    func testTwoServersWithDifferentIDSetsCoalesceIntoOneWrite() {
        let imdb = MediaIdentity.external(source: "imdb", value: "tt1160419")
        let tmdb = MediaIdentity.external(source: "tmdb", value: "438631")
        let now = Date()

        let first = mutation(
            canonicalMediaID: "imdb:tt1160419",
            identities: [imdb, tmdb],
            capturedAt: now,
            accountID: "plex"
        )
        let second = mutation(
            canonicalMediaID: "tmdb:438631",
            identities: [tmdb],
            capturedAt: now.addingTimeInterval(1),
            accountID: "jellyfin"
        )

        XCTAssertNotEqual(
            first.coalesceKey,
            second.coalesceKey,
            "the frozen canonical id genuinely differs — that is the bug"
        )
        XCTAssertEqual(
            WatchStateReconciler.evidenceMatchIndex(for: second, in: [first]),
            0
        )

        let merged = WatchStateReconciler.coalesce(existing: first, incoming: second)
        XCTAssertEqual(
            Set(merged.targets.map(\.accountID)),
            ["plex", "jellyfin"],
            "coalescing must union both servers' targets, not drop one"
        )
    }

    func testContradictingTitlesDoNotCoalesce() {
        let shared = MediaIdentity.external(source: "tmdb", value: "5")
        let now = Date()

        let existing = mutation(
            canonicalMediaID: "imdb:tt1",
            identities: [shared],
            title: "scream 6",
            year: 2023,
            capturedAt: now
        )
        let incoming = mutation(
            canonicalMediaID: "tmdb:5",
            identities: [shared],
            title: "scream 7",
            year: 2025,
            capturedAt: now.addingTimeInterval(1)
        )

        XCTAssertNil(
            WatchStateReconciler.evidenceMatchIndex(for: incoming, in: [existing])
        )
    }

    func testCrossKindEvidenceDoesNotCoalesce() {
        let shared = MediaIdentity.external(source: "tmdb", value: "550")
        let now = Date()

        let existing = mutation(
            canonicalMediaID: "imdb:tt1",
            identities: [shared],
            kind: .movie,
            title: "fight club",
            year: 1999,
            capturedAt: now
        )
        let incoming = mutation(
            canonicalMediaID: "tmdb:550",
            identities: [shared],
            kind: .series,
            title: "shogun",
            year: 2024,
            capturedAt: now.addingTimeInterval(1)
        )

        XCTAssertNil(
            WatchStateReconciler.evidenceMatchIndex(for: incoming, in: [existing])
        )
    }

    func testDifferentEpisodesDoNotCoalesce() {
        let series = MediaIdentity.external(source: "series-tmdb:s1e1", value: "99")
        let now = Date()

        let existing = mutation(
            canonicalMediaID: "a",
            identities: [series],
            kind: .episode,
            title: nil,
            year: nil,
            capturedAt: now,
            seasonNumber: 1,
            episodeNumber: 1
        )
        let incoming = mutation(
            canonicalMediaID: "b",
            identities: [series],
            kind: .episode,
            title: nil,
            year: nil,
            capturedAt: now.addingTimeInterval(1),
            seasonNumber: 1,
            episodeNumber: 2
        )

        XCTAssertNil(
            WatchStateReconciler.evidenceMatchIndex(for: incoming, in: [existing])
        )
    }

    func testLegacyMutationsWithoutIdentitiesKeepTodaysBehavior() {
        let now = Date()
        let existing = mutation(
            canonicalMediaID: "imdb:tt1",
            identities: [],
            capturedAt: now
        )
        let incoming = mutation(
            canonicalMediaID: "tmdb:2",
            identities: [],
            capturedAt: now.addingTimeInterval(1)
        )

        XCTAssertNil(
            WatchStateReconciler.evidenceMatchIndex(for: incoming, in: [existing])
        )
    }
}
