import XCTest
import CoreModels
@testable import CoreUI

final class MediaRowUniquingTests: XCTestCase {
    private func item(_ id: String, _ title: String) -> MediaItem {
        MediaItem(id: id, title: title, kind: .movie)
    }

    func testCollapsesRepeatedIDs() {
        let deduped = MediaRowView.uniqued([
            item("movie:solo", "Solo"),
            item("movie:rogue-one", "Rogue One"),
            item("movie:solo", "Solo")
        ])
        XCTAssertEqual(deduped.map(\.id), ["movie:solo", "movie:rogue-one"])
    }

    func testKeepsTheFirstOccurrenceAndOrder() {
        let deduped = MediaRowView.uniqued([
            item("a", "First"),
            item("b", "Second"),
            item("a", "Duplicate of first"),
            item("c", "Third")
        ])
        XCTAssertEqual(deduped.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(deduped.first?.title, "First")
    }

    func testLeavesAnAlreadyUniqueRowUntouched() {
        let items = [item("a", "A"), item("b", "B"), item("c", "C")]
        XCTAssertEqual(MediaRowView.uniqued(items).map(\.id), items.map(\.id))
    }

    func testHandlesAnEmptyRow() {
        XCTAssertTrue(MediaRowView.uniqued([]).isEmpty)
    }

    func testDoesNotCollapseDistinctIDsSharingATitle() {
        let deduped = MediaRowView.uniqued([
            item("share-a:avatar", "Avatar"),
            item("share-b:avatar", "Avatar")
        ])
        XCTAssertEqual(deduped.count, 2)
    }

    func testDoesNotCollapseProviderLocalIDSharedAcrossAccounts() {
        var first = item("same-id", "First server")
        first.sourceAccountID = "account-a"
        var second = item("same-id", "Second server")
        second.sourceAccountID = "account-b"

        let deduped = MediaRowView.uniqued([first, second])

        XCTAssertEqual(deduped.count, 2)
        XCTAssertNotEqual(
            deduped[0].stablePresentationID,
            deduped[1].stablePresentationID
        )
    }

    func testRawFocusIDNormalizesToPresentationIdentity() {
        var item = item("episode-8", "Episode")
        item.sourceAccountID = "account-a"

        XCTAssertEqual(
            MediaRowView.presentationID(
                matching: "episode-8",
                in: [item]
            ),
            item.stablePresentationID
        )
    }

    func testPresentationElementsKeepUniqueItemsThenAppendPlaceholders() {
        let first = item("a", "First")
        let second = item("b", "Second")
        let elements = MediaRowView.presentationElements(
            items: [
                first,
                second,
                item("a", "Duplicate"),
            ],
            loadingPlaceholderCount: 3
        )

        XCTAssertEqual(
            elements.map(\.id),
            [
                .item(first.stablePresentationID),
                .item(second.stablePresentationID),
                .loadingPlaceholder(0),
                .loadingPlaceholder(1),
                .loadingPlaceholder(2),
            ]
        )
        XCTAssertEqual(elements.count, 5)
    }

    func testPresentationElementsClampNegativePlaceholderCount() {
        let only = item("a", "Only")
        let elements = MediaRowView.presentationElements(
            items: [only],
            loadingPlaceholderCount: -2
        )

        XCTAssertEqual(
            elements.map(\.id),
            [.item(only.stablePresentationID)]
        )
    }
}
