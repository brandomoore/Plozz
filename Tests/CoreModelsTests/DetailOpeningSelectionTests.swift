import XCTest
@testable import CoreModels

final class DetailOpeningSelectionTests: XCTestCase {
    private func item(_ id: String, _ kind: MediaItemKind) -> MediaItem {
        MediaItem(id: id, title: id, kind: kind)
    }

    func testPrefersReportedResumeSeason() {
        let children = [item("s1", .season), item("s2", .season), item("s3", .season)]
        XCTAssertEqual(
            DetailOpeningSelection.openingSeasonID(children: children, resumeSeasonID: "s2"),
            "s2"
        )
    }

    func testFallsBackToFirstSeasonWhenNoResume() {
        let children = [item("s1", .season), item("s2", .season)]
        XCTAssertEqual(
            DetailOpeningSelection.openingSeasonID(children: children, resumeSeasonID: nil),
            "s1"
        )
    }

    func testIgnoresResumeSeasonTheServerNoLongerLists() {
        let children = [item("s1", .season), item("s2", .season)]
        XCTAssertEqual(
            DetailOpeningSelection.openingSeasonID(children: children, resumeSeasonID: "s9"),
            "s1"
        )
    }

    func testSeasonPageHasNoOpeningSeason() {
        let children = [item("e1", .episode), item("e2", .episode)]
        XCTAssertNil(
            DetailOpeningSelection.openingSeasonID(children: children, resumeSeasonID: nil)
        )
    }

    func testLeafPageHasNoOpeningSeason() {
        XCTAssertNil(
            DetailOpeningSelection.openingSeasonID(children: [], resumeSeasonID: nil)
        )
    }

    func testCollectionWithoutSeasonsHasNoOpeningSeason() {
        let children = [item("m1", .movie), item("m2", .movie)]
        XCTAssertNil(
            DetailOpeningSelection.openingSeasonID(children: children, resumeSeasonID: nil)
        )
    }
}
