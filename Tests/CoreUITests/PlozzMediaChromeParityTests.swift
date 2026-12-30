#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import XCTest
@testable import CoreUI
@testable import TopShelfKit

final class PlozzMediaChromeParityTests: XCTestCase {
    private func white(of color: Color) -> CGFloat {
        var white: CGFloat = 0
        var alpha: CGFloat = 0
        XCTAssertTrue(UIColor(color).getWhite(&white, alpha: &alpha))
        return white
    }

    private func alpha(of color: Color) -> CGFloat {
        var white: CGFloat = 0
        var alpha: CGFloat = 0
        XCTAssertTrue(UIColor(color).getWhite(&white, alpha: &alpha))
        return alpha
    }

    func testShelfBarFillMatchesTheRestingInAppForeground() {
        XCTAssertEqual(
            TopShelfPosterComposer.Bar.fillWhite,
            white(of: PlozzMediaChrome.foreground(isFocused: false)),
            accuracy: 0.01,
            "Top Shelf progress fill drifted from the in-app bar"
        )
    }

    func testShelfBarTrackMatchesTheRestingInAppTrack() {
        XCTAssertEqual(
            TopShelfPosterComposer.Bar.trackAlpha,
            alpha(of: PlozzMediaChrome.track(isFocused: false)),
            accuracy: 0.01,
            "Top Shelf progress track drifted from the in-app bar"
        )
    }

    func testShelfBarFillIsNotTheBrandBlue() {
        XCTAssertTrue(
            TopShelfPosterComposer.Bar.fillWhite > 0.5,
            "The fill must be a white-grey, not a hue"
        )
    }
}
#endif
