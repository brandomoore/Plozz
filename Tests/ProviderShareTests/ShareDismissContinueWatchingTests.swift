import XCTest
@testable import ProviderShare

final class ShareDismissContinueWatchingTests: XCTestCase {

    private let played = Date(timeIntervalSince1970: 1_000)
    private let later = Date(timeIntervalSince1970: 2_000)

    private func record(position: TimeInterval = 600, dismissedAt: Date? = nil) -> ShareWatchStore.Record {
        ShareWatchStore.Record(
            position: position,
            played: false,
            updatedAt: played,
            duration: 5_400,
            dismissedAt: dismissedAt
        )
    }

    func testAnUntouchedRecordIsNotDismissed() {
        XCTAssertFalse(record().isDismissedFromContinueWatching)
    }

    func testADismissalAfterTheLastPlayHidesTheTitle() {
        XCTAssertTrue(record(dismissedAt: later).isDismissedFromContinueWatching)
    }

    func testTheViewersPlaceIsKept() {
        XCTAssertEqual(record(dismissedAt: later).position, 600)
    }

    func testAPlayAfterTheDismissalBringsItBack() {
        let dismissedThenPlayed = ShareWatchStore.Record(
            position: 900,
            played: false,
            updatedAt: later,
            duration: 5_400,
            dismissedAt: played
        )
        XCTAssertFalse(dismissedThenPlayed.isDismissedFromContinueWatching)
    }

    func testAnOlderPlayDrainingLateDoesNotBringItBack() {
        let stale = ShareWatchStore.Record(
            position: 300,
            played: false,
            updatedAt: played,
            duration: 5_400,
            dismissedAt: later
        )
        XCTAssertTrue(stale.isDismissedFromContinueWatching)
    }

    func testLegacyRecordsDecodeAsNotDismissed() throws {
        let legacy = #"{"position":600,"played":false,"updatedAt":1000,"duration":5400}"#
        let decoded = try JSONDecoder().decode(
            ShareWatchStore.Record.self,
            from: Data(legacy.utf8)
        )
        XCTAssertNil(decoded.dismissedAt)
        XCTAssertFalse(decoded.isDismissedFromContinueWatching)
        XCTAssertEqual(decoded.position, 600)
    }
}
