import CoreModels
import XCTest
@testable import FeatureHomeCore

final class HeroDurableSnapshotTests: XCTestCase {
    private func item(
        _ id: String,
        runtime: TimeInterval? = 7_200,
        resume: TimeInterval? = nil,
        percentage: Double? = nil,
        isPlayed: Bool = false
    ) -> MediaItem {
        MediaItem(
            id: id,
            title: id,
            kind: .movie,
            runtime: runtime,
            resumePosition: resume,
            playedPercentage: percentage,
            isPlayed: isPlayed
        )
    }

    func testAPlainTitleIsDurable() {
        XCTAssertTrue(HeroDurableSnapshot.isDurable(item("a")))
    }

    func testAResumePositionIsNotDurable() {
        XCTAssertFalse(HeroDurableSnapshot.isDurable(item("a", resume: 600)))
    }

    func testAPartWatchedContainerWithOnlyAPercentageIsNotDurable() {
        // Jellyfin can report `playedPercentage` for a partially watched series or season
        // without any `resumePosition`.
        XCTAssertFalse(HeroDurableSnapshot.isDurable(item("a", percentage: 0.4)))
    }

    func testAResumePositionWithoutARuntimeIsStillNotDurable() {
        let sparse = item("a", runtime: nil, resume: 600)
        XCTAssertNil(sparse.resumeProgressFraction)
        XCTAssertFalse(HeroDurableSnapshot.isDurable(sparse))
    }

    func testAFinishedTitleIsDurable() {
        XCTAssertTrue(
            HeroDurableSnapshot.isDurable(
                item("a", resume: nil, percentage: 1, isPlayed: true)
            )
        )
    }

    func testAnotherServersResumeAlsoDisqualifiesIt() {
        var merged = item("a")
        merged.sources = [
            MediaSourceRef(accountID: "one", itemID: "1", kind: .movie),
            MediaSourceRef(
                accountID: "two",
                itemID: "2",
                kind: .movie,
                resumePosition: 900
            ),
        ]
        XCTAssertNil(merged.resumeProgressFraction)
        XCTAssertFalse(HeroDurableSnapshot.isDurable(merged))
    }

    func testFilterKeepsOrderAndDropsOnlyTheResumables() {
        let items = [
            item("a"),
            item("b", resume: 300),
            item("c"),
            item("d", percentage: 0.2),
        ]

        XCTAssertEqual(HeroDurableSnapshot.filter(items).map(\.id), ["a", "c"])
    }
}
