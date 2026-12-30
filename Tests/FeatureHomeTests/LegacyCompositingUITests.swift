#if os(tvOS)
import CoreModels
import CoreUI
@testable import FeatureHome
import SwiftUI
import UIKit
import XCTest

@MainActor
final class LegacyCompositingUITests: XCTestCase {
    func testShowcaseRowsRevealTheBackdropGraduallyAboveThePinnedHeading() throws {
        for tier in HardwarePerformanceTier.allCases {
            let model = FocusHeroModel()
            let host = UIHostingController(rootView: FocusHeroScrollingRows(
                rows: [FocusHeroRow(id: "first", itemIDs: ["movie"], leadItem: nil)],
                model: model, rowContent: { _, _ in Color.white.frame(height: 300) }
            ).environment(\.plozzHardwareTier, tier))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true; window.rootViewController = nil }
            host.view.layoutIfNeeded()

            let mask = try XCTUnwrap(model.motion.mask)
            func usesMask(_ view: UIView) -> Bool {
                view.layer.mask === mask.layer || view.subviews.contains(where: usesMask)
            }
            XCTAssertTrue(usesMask(host.view), "The scrolling rows must use the fade on \(tier).")
            let band = FocusHeroLayout.fadeBand
            func alpha(at y: CGFloat) throws -> UInt8 {
                var pixel = [UInt8](repeating: 0, count: 4)
                try pixel.withUnsafeMutableBytes { bytes in
                    let context = try XCTUnwrap(CGContext(
                        data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    ))
                    context.translateBy(x: -mask.bounds.midX, y: -y)
                    mask.layer.render(in: context)
                }
                return pixel[3]
            }
            XCTAssertLessThan(try alpha(at: 0), 16)
            XCTAssertEqual(Double(try alpha(at: band / 2)), 128, accuracy: 12)
            XCTAssertEqual(try alpha(at: band + 1), 255)
            XCTAssertEqual(try alpha(at: mask.bounds.maxY - 1), 255)
        }
    }
}
#endif
