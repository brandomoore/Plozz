import XCTest
@testable import MetadataKit

final class KeylessIDResolverTests: XCTestCase {
    func testMoviesReturnEmpty() async {
        let ids = await KeylessIDResolver().externalIDs(title: "Some Film", year: 2020, isAnime: false, isTV: false)
        XCTAssertTrue(ids.isEmpty, "no keyless movie-id source in this phase — must return empty, not error")
    }

    func testEmptyTitleReturnsEmpty() async {
        let ids = await KeylessIDResolver().externalIDs(title: "   ", year: nil, isAnime: true, isTV: false)
        XCTAssertTrue(ids.isEmpty)
    }
}
