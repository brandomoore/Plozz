import XCTest
@testable import CoreModels

final class LiveChannelInputTests: XCTestCase {
    func testArchiveDescriptionsRedactURLAndHeaders() {
        let url = URL(string: "https://private.example/replay/credential?token=secret")!
        let input = LiveChannelInput.archive(url: url, httpHeaders: ["X-Private": "secret"])
        XCTAssertEqual(String(describing: input), "LiveChannelInput(archive: redacted)")
        XCTAssertEqual(String(reflecting: input), input.description)
        XCTAssertNotEqual(input, .stream(url: url, httpHeaders: ["X-Private": "secret"]))
    }

    func testLibraryInputChangesWhenAuthorizationChanges() {
        let id = UUID()
        let original = LiveChannelInput.libraryChannel(id: id, authorizationID: "first-generation")
        XCTAssertEqual(original, .libraryChannel(id: id, authorizationID: "first-generation"))
        XCTAssertNotEqual(original, .libraryChannel(id: id, authorizationID: "second-generation"))
    }

    func testLibraryInputDescriptionsDoNotExposeAuthorization() {
        let id = UUID()
        let authorization = "private-authorization-marker"
        let input = LiveChannelInput.libraryChannel(id: id, authorizationID: authorization)
        XCTAssertTrue(input.description.contains(id.uuidString))
        XCTAssertFalse(input.description.contains(authorization))
        XCTAssertFalse(input.debugDescription.contains(authorization))
    }
}
