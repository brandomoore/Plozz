#if canImport(SwiftUI)
import Observation
import XCTest
@testable import CoreUI

@MainActor
final class PinnedSidebarInteractionTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        var value = 0
    }

    func testSearchResultFocusIsIndependentOfHeroFocusAndOpenRequests() {
        let interaction = PlozzPinnedSidebarInteraction()
        XCTAssertFalse(interaction.searchResultsHaveFocus)
        interaction.setSearchResultsFocused(true)
        interaction.requestOpen()
        XCTAssertTrue(interaction.searchResultsHaveFocus)
        XCTAssertFalse(interaction.heroHasFocus)
        XCTAssertEqual(interaction.openRequest, 1)
        interaction.setSearchResultsFocused(false)
        XCTAssertFalse(interaction.searchResultsHaveFocus)
    }

    func testMovingBetweenSearchResultsDoesNotRepublishTheSameFocusState() {
        let interaction = PlozzPinnedSidebarInteraction()
        let publications = Counter()
        let armed = Counter()
        func observe(_ step: () -> Void) {
            if armed.value == 0 {
                armed.value = 1
                withObservationTracking {
                    _ = interaction.searchResultsHaveFocus
                } onChange: {
                    armed.value = 0
                    publications.value += 1
                }
            }
            step()
        }
        observe { interaction.setSearchResultsFocused(true) }
        observe { interaction.setSearchResultsFocused(true) }
        observe { interaction.setSearchResultsFocused(false) }
        observe { interaction.setSearchResultsFocused(false) }
        XCTAssertEqual(publications.value, 2)
    }

    func testRailExpansionMirrorsTheShellAndRepeatsDoNotPublish() {
        let interaction = PlozzPinnedSidebarInteraction()
        let publications = Counter()
        let armed = Counter()
        func observe(_ step: () -> Void) {
            if armed.value == 0 {
                armed.value = 1
                withObservationTracking {
                    _ = interaction.railIsExpanded
                } onChange: {
                    armed.value = 0
                    publications.value += 1
                }
            }
            step()
        }
        XCTAssertFalse(interaction.railIsExpanded)
        observe { interaction.setRailExpanded(true) }
        observe { interaction.setRailExpanded(true) }
        XCTAssertTrue(interaction.railIsExpanded)
        observe { interaction.setRailExpanded(false) }
        observe { interaction.setRailExpanded(false) }
        XCTAssertFalse(interaction.railIsExpanded)
        XCTAssertEqual(publications.value, 2)
    }
}
#endif
