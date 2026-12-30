import XCTest
import CoreModels
@testable import MetadataKit

final class WikipediaPersonBiographyProviderTests: XCTestCase {
    private typealias Page = WikipediaPersonBiographyProvider.SearchResponse.Page

    private func page(_ title: String, _ description: String?) -> Page {
        Page(title: title, extract: "…", description: description, index: nil)
    }

    private func accepts(_ page: Page, as name: String) -> Bool {
        WikipediaPersonBiographyProvider.isPlausiblePerson(page: page, name: name)
    }

    // MARK: Picking the right namesake

    func testPrefersTheScreenNamesakeOverAnUnrelatedOne() {
        XCTAssertTrue(accepts(
            page("Richard Armitage (actor)", "British actor (born 1971)"),
            as: "Richard Armitage"
        ))
        XCTAssertFalse(accepts(
            page("Richard Armitage (government official)", "American diplomat and government official (1945–2025)"),
            as: "Richard Armitage"
        ))
    }

    func testRejectsDisambiguationPages() {
        XCTAssertFalse(accepts(
            page("Martin Freeman (disambiguation)", "Topics referred to by the same term"),
            as: "Martin Freeman"
        ))
        XCTAssertFalse(accepts(
            page("Richard Armitage", "Disambiguation page"),
            as: "Richard Armitage"
        ))
    }

    func testRejectsADifferentPersonSharingASurname() {
        XCTAssertFalse(accepts(
            page("Joe Freeman", "English actor (born 2006)"),
            as: "Martin Freeman"
        ))
    }

    func testRejectsALongerNameContainingTheRequestedOne() {
        XCTAssertFalse(accepts(
            page("Michael B. Jordan", "American actor (born 1987)"),
            as: "Michael Jordan"
        ))
    }

    func testAcceptsAParentheticalQualifier() {
        XCTAssertTrue(accepts(
            page("Richard Armitage (actor)", "British actor (born 1971)"),
            as: "Richard Armitage"
        ))
    }

    func testAcceptsAReorderedName() {
        XCTAssertTrue(accepts(
            page("Ai Kayano", "Japanese voice actress (born 1987)"),
            as: "Kayano Ai"
        ))
    }

    func testRejectsTitlesThatRankForAPersonName() {
        XCTAssertFalse(accepts(
            page("Fool Me Once (TV series)", "British television series"),
            as: "Richard Armitage"
        ))
        XCTAssertFalse(accepts(
            page("Black Panther: Wakanda Forever", "2022 Marvel Studios film"),
            as: "Chadwick Boseman"
        ))
    }

    func testRejectsAPersonWithNoScreenOccupation() {
        XCTAssertFalse(accepts(
            page("Jane Smith", "British chemist"),
            as: "Jane Smith"
        ))
    }

    func testRejectsWhenThereIsNoDescriptionToVerifyAgainst() {
        XCTAssertFalse(accepts(page("Martin Freeman", nil), as: "Martin Freeman"))
        XCTAssertFalse(accepts(page("Martin Freeman", ""), as: "Martin Freeman"))
    }

    func testAcceptsAccentedAndPunctuatedNames() {
        XCTAssertTrue(accepts(
            page("Penélope Cruz", "Spanish actress (born 1974)"),
            as: "Penelope Cruz"
        ))
        XCTAssertTrue(accepts(
            page("Ai Kayano", "Japanese voice actress"),
            as: "Kayano, Ai"
        ))
    }

    // MARK: Trimming

    func testKeepsShortBiographiesWhole() {
        let text = "An English actor."
        XCTAssertEqual(WikipediaPersonBiographyProvider.trimmed(text, to: 100), text)
    }

    func testClipsLongBiographiesAtASentenceBoundary() {
        let text = "One sentence here. Two sentence here. Three sentence here."
        let result = WikipediaPersonBiographyProvider.trimmed(text, to: 40)
        XCTAssertEqual(result, "One sentence here. Two sentence here.")
        XCTAssertFalse(result.hasSuffix("…"))
    }

    func testFallsBackToAnEllipsisWhenTheFirstSentenceEndsTooEarly() {
        let text = "Hi. " + String(repeating: "a", count: 200)
        let result = WikipediaPersonBiographyProvider.trimmed(text, to: 100)
        XCTAssertTrue(result.hasSuffix("…"))
        XCTAssertGreaterThan(result.count, 50)
    }
}
