import CoreModels
import XCTest
@testable import EnginePlozzigenMac

final class MacPlayerChapterTests: XCTestCase {
    private let server = MediaChapter(
        start: 10, title: "The arrival", imageURL: URL(string: "https://example.invalid/chapter.jpg")
    )
    private let embedded = MediaChapter(start: 0, title: "Opening")
    private let disc = MediaChapter(start: 15, title: "Second scene")

    func testUsableServerChaptersWinWithoutMixingTimelines() {
        let chapters = MacChapterTimeline.resolve(
            server: [.init(start: -1), server], media: [embedded], disc: [disc], duration: 60
        )
        XCTAssertEqual(chapters, [server])
    }

    func testInvalidSourcesFallThroughToEmbeddedThenDisc() {
        let invalid = [MediaChapter(start: 60), MediaChapter(start: .nan)]
        XCTAssertEqual(MacChapterTimeline.resolve(
            server: invalid, media: [embedded], disc: [disc], duration: 60
        ), [embedded])
        XCTAssertEqual(MacChapterTimeline.resolve(
            server: invalid, media: invalid, disc: [disc], duration: 60
        ), [disc])
        XCTAssertTrue(MacChapterTimeline.resolve(
            server: invalid, media: [], disc: invalid, duration: 60
        ).isEmpty)
    }

    func testSpoilerProtectionKeepsOnlyTheSeekPosition() {
        XCTAssertEqual(MacChapterTimeline.visible(server, hideSpoilers: true), MediaChapter(start: 10))
        XCTAssertEqual(MacChapterTimeline.visible(server, hideSpoilers: false), server)
    }
}
