import XCTest
@testable import CoreModels

final class MarkdownOverviewTests: XCTestCase {
    func testProviderItalicsKeepMarkdownAndOnlyStyleTheTaggedWords() throws {
        let raw = "Before <i>GHOST</i> and <EM>**星** [link](https://example.org)</EM> after"
        let overview = try XCTUnwrap(raw.overviewMarkdown)
        XCTAssertEqual(String(overview.characters), "Before GHOST and 星 link after")
        XCTAssertEqual(overview[try XCTUnwrap(overview.range(of: "GHOST"))].inlinePresentationIntent, .emphasized)
        XCTAssertEqual(overview[try XCTUnwrap(overview.range(of: "星"))].inlinePresentationIntent, [.emphasized, .stronglyEmphasized])
        XCTAssertNil(overview[try XCTUnwrap(overview.range(of: "after"))].inlinePresentationIntent)
        XCTAssertEqual(overview[try XCTUnwrap(overview.range(of: "link"))].link?.host, "example.org")
        let tv = raw.overviewWithoutLinks
        XCTAssertFalse(tv.runs.contains { $0.link != nil })
        XCTAssertEqual(tv[try XCTUnwrap(tv.range(of: "GHOST"))].inlinePresentationIntent, .emphasized)
    }

    func testAdjacentEmphasisAndLiteralTextDoNotLeakFormatting() throws {
        let raw = "2 < 3 · <i>A</i><i>B</i>\n`<i>literal</i>` and <i>unfinished"
        let overview = try XCTUnwrap(raw.overviewMarkdown)
        XCTAssertEqual(raw.overviewPlainText, "2 < 3 · AB\n<i>literal</i> and unfinished")
        XCTAssertEqual(overview[try XCTUnwrap(overview.range(of: "AB"))].inlinePresentationIntent, .emphasized)
        XCTAssertNil(overview[try XCTUnwrap(overview.range(of: "unfinished"))].inlinePresentationIntent)
    }

    func testFlattensAniDBRawLinksToTheirLabel() {
        // AniDB metadata agents on Jellyfin and Plex can put a bare URL before the
        // bracketed name instead of using Markdown link syntax.
        let raw = "http://anidb.net/character/153740 [Tanba Tetsuo] and "
            + "http://anidb.net/character/153741 [Kurogane Misaki] are two operatives."
        XCTAssertEqual(
            raw.overviewPlainText,
            "Tanba Tetsuo and Kurogane Misaki are two operatives."
        )
    }

    func testFlattensMarkdownLinksToTheirLabel() {
        XCTAssertEqual(
            "[Taiju](http://anidb.net/ch99858) wakes up.".overviewPlainText,
            "Taiju wakes up."
        )
    }

    func testHandlesBothFormsInOneOverview() {
        let raw = "http://anidb.net/character/1 [Sei] meets [Taiju](http://anidb.net/ch2)."
        XCTAssertEqual(raw.overviewPlainText, "Sei meets Taiju.")
    }

    func testLeavesABareURLAlone() {
        let raw = "A story about hope. Source: http://anidb.net/anime/1234"
        XCTAssertEqual(raw.overviewPlainText, raw)
    }

    func testLeavesOrdinaryBracketsAlone() {
        let raw = "The [second] season adapts the manga."
        XCTAssertEqual(raw.overviewPlainText, raw)
    }

    func testLeavesPlainProseUntouched() {
        let raw = "Juliette finds sanctuary in a silo long ago destroyed by war."
        XCTAssertEqual(raw.overviewPlainText, raw)
    }

    func testCollapsesTheGapLeftBehindByARemovedURL() {
        let raw = "Meet http://anidb.net/character/1 [Sei]  today."
        XCTAssertFalse(raw.overviewPlainText.contains("  "))
    }

    func testKeepsTheRawStringAvailableForPlatformsThatRenderLinks() {
        let raw = "[Taiju](http://anidb.net/ch99858) wakes up."
        XCTAssertNotNil(raw.overviewMarkdown)
        XCTAssertEqual(raw, "[Taiju](http://anidb.net/ch99858) wakes up.")
    }
    // MARK: Several links in a row

    func testConsecutiveMarkdownLinksEachKeepTheirOwnLabel() {
        let raw = "The story involves five high school students, "
            + "[Taichi](http://anidb.net/ch41928), [Iori](http://anidb.net/ch41929), "
            + "[Himeko](http://anidb.net/ch41930), [Yoshifumi](http://anidb.net/ch41931) and Yui."
        let flattened = raw.overviewPlainText
        XCTAssertEqual(
            flattened,
            "The story involves five high school students, Taichi, Iori, Himeko, Yoshifumi and Yui."
        )
        XCTAssertFalse(flattened.contains("anidb.net"))
        XCTAssertFalse(flattened.contains("["))
        XCTAssertFalse(flattened.contains("("))
    }

    func testConsecutiveAniDBLinksEachKeepTheirOwnLabel() {
        let raw = "Five students, http://anidb.net/ch41928 [Taichi], "
            + "http://anidb.net/ch41929 [Iori] and Yui."
        XCTAssertEqual(raw.overviewPlainText, "Five students, Taichi, Iori and Yui.")
    }

    func testTheTwoSyntaxesSurviveEachOthersCompany() {
        let raw = "See [Taichi](http://anidb.net/ch41928) and http://anidb.net/ch41929 [Iori]."
        XCTAssertEqual(raw.overviewPlainText, "See Taichi and Iori.")
    }

    func testAURLContainingParenthesesIsStillLeftAlone() {
        let raw = "Source: https://en.wikipedia.org/wiki/Fargo_(1996_film)"
        XCTAssertEqual(raw.overviewPlainText, raw)
    }

}
