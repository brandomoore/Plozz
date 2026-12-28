import CoreModels
import UIKit
import XCTest
@testable import FeaturePlayback

@MainActor
final class SubtitleLineBackgroundTests: XCTestCase {
    private func height(_ text: String, family: SubtitleFontFamily = .system, background: Bool = true) -> CGFloat {
        let view = SubtitleLineView()
        view.configure(SubtitleLineView.Config(
            text: text, family: family, weight: .regular, fontSize: 42,
            isBold: false, isItalic: false, fill: .white, outline: nil, outlineWidth: 0,
            shadow: nil,
            background: background
                ? SubtitleBackgroundSpec(color: .black, cornerRadius: 6, horizontalPadding: 12, verticalPadding: 6)
                : nil,
            alignment: .left
        ))
        return view.measure(maxWidth: 2000).height
    }

    func testBackgroundHeightDoesNotChangeWhenTallOrDeepLettersArrive() {
        for family in [SubtitleFontFamily.system, .atkinson] {
            let plain = height("was so wide", family: family)
            XCTAssertEqual(height("was so wide open to begin", family: family), plain, "\(family)")
            XCTAssertEqual(height("hold by the minute, yes", family: family), plain, "\(family)")
            XCTAssertEqual(height("was so wide, (yes);", family: family), plain, "\(family)")
            XCTAssertEqual(height("was so wide\nseason", family: family),
                           height("was so wide\nby the gypsy", family: family), "\(family)")
        }
    }

    func testBackgroundVerticalPaddingIsSymmetricWithoutDescenders() throws {
        for family in [SubtitleFontFamily.system, .atkinson] {
            let view = SubtitleLineView()
            view.configure(SubtitleLineView.Config(
                text: "Hold the line", family: family, weight: .regular, fontSize: 42,
                isBold: false, isItalic: false, fill: .white, outline: nil, outlineWidth: 0,
                shadow: nil,
                background: SubtitleBackgroundSpec(
                    color: UIColor(red: 0, green: 0, blue: 1, alpha: 1),
                    cornerRadius: 0, horizontalPadding: 12, verticalPadding: 6
                ),
                alignment: .left
            ))
            let size = view.measure(maxWidth: 2000)
            view.bounds = CGRect(origin: .zero, size: size)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                view.draw(view.bounds)
            }
            let cg = try XCTUnwrap(image.cgImage)
            let w = cg.width, h = cg.height
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            try pixels.withUnsafeMutableBytes { bytes in
                let ctx = try XCTUnwrap(CGContext(
                    data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            var minTextY = h
            var maxTextY = -1
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    // White text has high red channel; pure blue background has red == 0.
                    if pixels[i] > 128 {
                        if y < minTextY { minTextY = y }
                        if y > maxTextY { maxTextY = y }
                    }
                }
            }
            XCTAssertGreaterThan(maxTextY, minTextY, "\(family)")
            let topGap = CGFloat(minTextY)
            let bottomGap = CGFloat(h - 1 - maxTextY)
            // Top headroom sits at half the descender depth above cap height, so
            // it stays balanced for lines both with and without descenders.
            XCTAssertGreaterThan(topGap, 6, "\(family) topGap=\(topGap)")
            XCTAssertLessThan(topGap, bottomGap, "\(family) topGap=\(topGap) bottomGap=\(bottomGap)")
            XCTAssertEqual(bottomGap - topGap, 4.5, accuracy: 3, "\(family) topGap=\(topGap) bottomGap=\(bottomGap)")
        }
    }

    func testTextWithoutABackgroundStillHugsItsInk() {
        XCTAssertLessThan(height("was so", background: false), height("hold gypsy", background: false))
    }
}
