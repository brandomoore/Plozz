#if os(tvOS)
import XCTest
@testable import FeatureHome

final class LibraryLetterRailLayoutTests: XCTestCase {
    func testLettersSwellAroundTheActiveOne() {
        let layout = LibraryLetterRailLayout(count: 27, active: 13, isFocused: false)
        XCTAssertEqual(layout.slots[13].magnification, 1.7, accuracy: 0.0001)
        XCTAssertEqual(layout.slots[13].opacity, 1, accuracy: 0.0001)
        XCTAssertEqual(layout.slots[12].magnification, layout.slots[14].magnification, accuracy: 0.0001)
        XCTAssertEqual(layout.slots[9].magnification, 0.8, accuracy: 0.0001)
        XCTAssertEqual(layout.slots[9].opacity, 0.75, accuracy: 0.0001)
        for (upper, lower) in zip(layout.slots, layout.slots.dropFirst()) {
            XCTAssertEqual(lower.center - lower.height / 2 - (upper.center + upper.height / 2), 2, accuracy: 0.0001)
        }
        XCTAssertEqual(layout.slots[0].center, -layout.slots[26].center, accuracy: 0.0001)
    }

    func testLettersFarFromBothPlacesStayPut() {
        let before = LibraryLetterRailLayout(count: 27, active: 12, isFocused: false)
        let after = LibraryLetterRailLayout(count: 27, active: 13, isFocused: false)
        XCTAssertEqual(before.slots[2].center, after.slots[2].center, accuracy: 0.0001)
        XCTAssertEqual(before.slots[24].center, after.slots[24].center, accuracy: 0.0001)
    }

    func testAllLettersMatchBeforeAPlaceIsKnown() {
        let slots = LibraryLetterRailLayout(count: 5, active: nil, isFocused: false).slots
        XCTAssertTrue(slots.allSatisfy { $0.magnification == 0.8 && $0.opacity == 1 })
    }
}
#endif
