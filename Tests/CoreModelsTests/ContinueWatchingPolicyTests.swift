import XCTest
@testable import CoreModels

final class ContinueWatchingPolicyTests: XCTestCase {
    func testAdaptiveProgressAdmissionAtExactBoundaries() {
        let cases: [(TimeInterval?, TimeInterval)] = [
            (10, 5), (60, 5), (240, 12), (600, 30), (1_200, 60), (7_200, 60),
            (nil, 60), (0, 60), (-1, 60), (.infinity, 60), (.nan, 60)
        ]
        for (duration, threshold) in cases {
            var video = MediaItem(id: "video", title: "Video", kind: .video, runtime: duration)
            XCTAssertEqual(ContinueWatchingPolicy.minimumResumePosition(duration: duration), threshold)
            video.resumePosition = threshold - 0.001
            XCTAssertFalse(ContinueWatchingPolicy.default.keeps(video))
            video.resumePosition = threshold
            XCTAssertTrue(ContinueWatchingPolicy.default.keeps(video))
            video.resumePosition = threshold + 0.001
            XCTAssertTrue(ContinueWatchingPolicy.default.keeps(video))
        }
    }

    func testHistoryMembershipSurvivesCacheWithoutOverridingTrailerOrInvalidPositionRules() throws {
        let legacy = Data(#"{"id":"movie","title":"Movie","kind":"movie","resumePosition":5}"#.utf8)
        let local = try JSONDecoder().decode(MediaItem.self, from: legacy)
        XCTAssertFalse(ContinueWatchingPolicy.admits(local))
        let cached = try JSONEncoder().encode(ContinueWatchingPolicy.serverMember(local).taggingSource("a"))
        var confirmed = try JSONDecoder().decode(MediaItem.self, from: cached)
        XCTAssertFalse(ContinueWatchingPolicy.admits(confirmed.taggingSource("b")))
        for position in [0.0, 5, 15] {
            confirmed.resumePosition = position
            XCTAssertTrue(ContinueWatchingPolicy.admits(confirmed))
        }
        XCTAssertFalse(ContinueWatchingPolicy.admits(confirmed.markingAsTrailer()))
        for invalid in [-1.0, .nan, .infinity] {
            confirmed.resumePosition = invalid
            XCTAssertFalse(ContinueWatchingPolicy.admits(confirmed))
        }
    }

    func testTrailersStayOutRegardlessOfPositionAndNextUpRemains() {
        for position in [0.0, 30, 120] {
            let trailer = MediaItem(
                id: "trailer", title: "Trailer", kind: .video, isTrailer: true,
                runtime: 120, resumePosition: position
            )
            XCTAssertFalse(ContinueWatchingPolicy.default.keeps(trailer))
        }
        XCTAssertFalse(ContinueWatchingPolicy.default.keeps(
            .youTubeTrailer(videoID: "abcdefghijk", title: "Trailer")
        ))
        XCTAssertTrue(ContinueWatchingPolicy.default.keeps(
            MediaItem(id: "next", title: "Next episode", kind: .episode, resumePosition: 0)
        ))
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func item(
        id: String,
        resume: TimeInterval? = nil,
        lastPlayedDaysAgo: Double? = nil
    ) -> MediaItem {
        var item = MediaItem(id: id, title: "Title-\(id)", kind: .episode)
        item.resumePosition = resume
        item.lastPlayedAt = lastPlayedDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) }
        return item
    }

    private var policy: ContinueWatchingPolicy { ContinueWatchingPolicy(nextUpCutoff: 90 * 86_400) }

    // MARK: In-progress titles are never retired

    func testAnInProgressTitleSurvivesAnyAge() {
        XCTAssertTrue(policy.keeps(item(id: "a", resume: 1_200, lastPlayedDaysAgo: 3_650), now: now))
    }

    func testAnInProgressTitleWithNoTimestampIsKept() {
        XCTAssertTrue(policy.keeps(item(id: "a", resume: 1_200), now: now))
    }

    // MARK: Explicit age restrictions

    func testARecentSuggestionIsKept() {
        XCTAssertTrue(policy.keeps(item(id: "a", lastPlayedDaysAgo: 10), now: now))
    }

    func testAnAncientSuggestionIsRetired() {
        XCTAssertFalse(policy.keeps(item(id: "a", lastPlayedDaysAgo: 200), now: now))
    }

    func testTheBoundaryItselfIsInclusive() {
        XCTAssertTrue(policy.keeps(item(id: "a", lastPlayedDaysAgo: 90), now: now))
        XCTAssertFalse(policy.keeps(item(id: "b", lastPlayedDaysAgo: 90.5), now: now))
    }

    // MARK: Fail-open

    func testASuggestionWithNoTimestampIsKept() {
        XCTAssertTrue(policy.keeps(item(id: "a"), now: now))
    }

    func testNoCutoffKeepsEverything() {
        let unbounded = ContinueWatchingPolicy(nextUpCutoff: nil)
        XCTAssertTrue(unbounded.keeps(item(id: "a", lastPlayedDaysAgo: 10_000), now: now))
    }

    // MARK: Curation

    func testCurationRetiresOnlyTheStaleSuggestions() {
        let items = [
            item(id: "in-progress-old", resume: 900, lastPlayedDaysAgo: 400),
            item(id: "suggestion-fresh", lastPlayedDaysAgo: 5),
            item(id: "suggestion-stale", lastPlayedDaysAgo: 400),
            item(id: "unknown-recency")
        ]
        XCTAssertEqual(
            policy.curated(items, now: now).map(\.id),
            ["in-progress-old", "suggestion-fresh", "unknown-recency"]
        )
    }

    func testCurationPreservesOrder() {
        let items = [item(id: "a", lastPlayedDaysAgo: 1), item(id: "b", lastPlayedDaysAgo: 2)]
        XCTAssertEqual(policy.curated(items, now: now).map(\.id), ["a", "b"])
    }

    func testCurationIsIdempotent() {
        let items = [
            item(id: "keep", resume: 60, lastPlayedDaysAgo: 500),
            item(id: "drop", lastPlayedDaysAgo: 500)
        ]
        let once = policy.curated(items, now: now)
        XCTAssertEqual(policy.curated(once, now: now).map(\.id), once.map(\.id))
    }

    // MARK: Limits

    func testDefaultHasNoRowLimitOrAgeCutoff() {
        XCTAssertEqual(ContinueWatchingPolicy.default.rowLimit, .max)
        XCTAssertNil(ContinueWatchingPolicy.default.nextUpCutoff)
        let items = [
            item(id: "old-next-up", lastPlayedDaysAgo: 10_000),
            item(id: "zero-offset", resume: 0, lastPlayedDaysAgo: 10_000),
            item(id: "old-resume", resume: 900, lastPlayedDaysAgo: 10_000),
            item(id: "unknown")
        ]
        XCTAssertEqual(ContinueWatchingPolicy.default.curated(items, now: now), items)
    }

    func testRowLimitCannotBeZeroOrNegative() {
        XCTAssertEqual(ContinueWatchingPolicy(rowLimit: 0).rowLimit, 1)
        XCTAssertEqual(ContinueWatchingPolicy(rowLimit: -5).rowLimit, 1)
    }

    func testRefreshWindowCannotBeNegative() {
        XCTAssertEqual(ContinueWatchingPolicy(refreshAfter: -1).refreshAfter, 0)
    }

    func testRefreshWindowIsShortEnoughToNoticeAChangeMadeElsewhere() {
        XCTAssertLessThanOrEqual(
            ContinueWatchingPolicy.default.refreshAfter,
            30,
            "Someone who changes something on another device and walks to the TV should not have to try repeatedly"
        )
        XCTAssertGreaterThanOrEqual(
            ContinueWatchingPolicy.default.refreshAfter,
            5,
            "Flicking between tabs must not re-run a multi-account fan-out each time"
        )
    }

    func testUnboundedKeepsEverything() {
        XCTAssertNil(ContinueWatchingPolicy.unbounded.nextUpCutoff)
        XCTAssertEqual(
            ContinueWatchingPolicy.unbounded.curated(
                [item(id: "a", lastPlayedDaysAgo: 5_000)], now: now
            ).count,
            1
        )
    }
}
