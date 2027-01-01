#if os(tvOS)
import CoreModels
import CoreUI
@testable import FeatureLiveTV
import UIKit
import XCTest

@MainActor
final class LiveTVGuideDensityTests: XCTestCase {
    func testDenseTitlesAreSlightlySmallerAndMayTakeTwoLines() {
        XCTAssertEqual(LiveTVGuideDensity.normal.cellFontSize(28), 28)
        XCTAssertEqual(LiveTVGuideDensity.dense.cellFontSize(28), 24)
        XCTAssertEqual(LiveTVGuideDensity.dense.cellFontSize(LiveTVGlassLayout.uhd4K.cellFontSize), 19)
        XCTAssertEqual(LiveTVGuideDensity.normal.titleLines, 1)
        XCTAssertEqual(LiveTVGuideDensity.dense.titleLines, 2)
    }

    func testADenseTitleWrapsInsteadOfBeingCutAndStillFitsTheCell() {
        let label = UILabel()
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: LiveTVGuideDensity.dense.cellFontSize(28), weight: .medium)
        label.text = "The Late Show with Stephen Colbert"
        let line = ceil(label.font.lineHeight)

        label.numberOfLines = LiveTVGuideDensity.normal.titleLines
        let cut = PrototypeGuideGlassCell.titleSize(label, available: 200)
        XCTAssertEqual(cut, CGSize(width: 200, height: line), "Normal keeps one line and cuts the title")

        label.numberOfLines = LiveTVGuideDensity.dense.titleLines
        let wrapped = PrototypeGuideGlassCell.titleSize(label, available: 200)
        XCTAssertEqual(wrapped.width, 200)
        XCTAssertGreaterThan(wrapped.height, line * 1.5, "Dense gives a title that doesn't fit a second line")
        XCTAssertLessThanOrEqual(wrapped.height, line * 2)
        XCTAssertLessThanOrEqual(wrapped.height, LiveTVGlassLayout.hd1080.rowHeight, "Two lines fit inside a row")

        let uhd = LiveTVGlassLayout.uhd4K
        label.font = .systemFont(ofSize: LiveTVGuideDensity.dense.cellFontSize(uhd.cellFontSize), weight: .medium)
        XCTAssertLessThanOrEqual(
            PrototypeGuideGlassCell.titleSize(label, available: 150).height, uhd.rowHeight, "Two lines fit inside a 4K row")
        label.font = .systemFont(ofSize: LiveTVGuideDensity.dense.cellFontSize(28), weight: .medium)

        label.text = "News"
        let short = PrototypeGuideGlassCell.titleSize(label, available: 200)
        XCTAssertEqual(short.height, line, "A title that fits stays on one line")
        XCTAssertLessThan(short.width, 200)
    }
}
#endif
