import CoreModels
import XCTest
@testable import MediaDownloads

final class WatchOutboxReuseContractTests: XCTestCase {

    func testOfflineWatchMutationRoundTripsThroughExistingOutbox() throws {
        let store = InMemoryWatchMutationStore()

        let mutation = WatchMutation(
            capturedAt: Date(),
            canonicalMediaID: "imdb:tt0133093",
            resumePosition: 1_234,
            targets: [WatchMutationTarget(accountID: "account1", itemID: "item1")]
        )
        var state = WatchOutboxState.empty
        state.pending = [mutation]

        try store.save(state)

        let reloaded = store.load()
        XCTAssertEqual(reloaded.pending.count, 1)
        XCTAssertEqual(reloaded.pending.first?.canonicalMediaID, "imdb:tt0133093")
        XCTAssertEqual(reloaded.pending.first?.resumePosition, 1_234)
        XCTAssertEqual(reloaded.pending.first?.targets.first?.accountID, "account1")
    }

    func testOutboxStateIsDurableLocalStateValue() {
        XCTAssertEqual(WatchOutboxState.durableLocalStateSchemaID, "com.plozz.watch-outbox.v1")
    }
}
