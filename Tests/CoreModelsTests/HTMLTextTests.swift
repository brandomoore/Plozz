import XCTest
@testable import CoreModels

/// Provider biographies are HTML. Rendering them raw showed tags to the viewer on a
/// cast member's page, so the conversion is pinned here.
final class HTMLTextTests: XCTestCase {
    func testStripsInlineTagsAndKeepsProse() {
        XCTAssertEqual(
            HTMLText.plainText(from: "<p><strong>Hobbies</strong> include acting.</p>"),
            "Hobbies include acting."
        )
    }

    func testParagraphsBecomeLineBreaks() {
        XCTAssertEqual(
            HTMLText.plainText(from: "<p>First line.</p><p>Second line.</p>"),
            "First line.\nSecond line."
        )
    }

    func testBreakTagsBecomeLineBreaks() {
        XCTAssertEqual(
            HTMLText.plainText(from: "First<br />Second<br/>Third"),
            "First\nSecond\nThird"
        )
    }

    func testDecodesNamedAndNumericEntities() {
        XCTAssertEqual(
            HTMLText.plainText(from: "M&amp;M said &quot;hi&quot; to &#39;you&#39;"),
            "M&M said \"hi\" to 'you'"
        )
    }

    func testDecodesHexEntities() {
        XCTAssertEqual(HTMLText.plainText(from: "caf&#xE9;"), "café")
    }

    func testDecodesOnlyEntitiesPresentInOriginalBiography() {
        XCTAssertEqual(
            HTMLText.plainText(
                from: "<p>🎭 &#38;lt; &#x26;lt; &amp;lt; &#38;#x3C; &#x26;#60; &amp;#60;</p>"
            ),
            "🎭 &lt; &lt; &lt; &#x3C; &#60; &#60;"
        )
        XCTAssertEqual(
            HTMLText.plainText(from: "&lt;b&gt;Acting&lt;/b&gt;"),
            "<b>Acting</b>"
        )
        XCTAssertEqual(HTMLText.plainText(from: "caf&#101;&#x301;"), "café")
    }

    func testSinglePassPreservesUnknownEntitiesAndInvalidNumericScalars() {
        XCTAssertEqual(
            HTMLText.plainText(
                from: "&#x1F3AD; &unknown; &AMP; &#xD800; &#1114112; &#12345678; &#x0000041; &amp;"
            ),
            "🎭 &unknown; &AMP; &#xD800; &#1114112; &#12345678; &#x0000041; &"
        )
    }

    func testListItemsGetBullets() {
        XCTAssertEqual(
            HTMLText.plainText(from: "<ul><li>Acting</li><li>Voice work</li></ul>"),
            "• Acting\n• Voice work"
        )
    }

    func testPlainTextIsUnchanged() {
        XCTAssertEqual(HTMLText.plainText(from: "Plain biography."), "Plain biography.")
    }

    func testCollapsesWhitespaceAndTrailingBreaks() {
        XCTAssertEqual(
            HTMLText.plainText(from: "<p>A   B</p>\n\n\n"),
            "A B"
        )
    }
}
