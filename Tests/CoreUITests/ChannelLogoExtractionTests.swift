#if canImport(UIKit)
import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import CoreUI

final class ChannelLogoExtractionTests: XCTestCase {
    // MARK: Synthetic buffers

    private func buffer(
        width: Int, height: Int, fill: (Int, Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8)
    ) throws -> ChannelLogoPixels {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = fill(x, y)
                bytes += [pixel.r, pixel.g, pixel.b, pixel.a]
            }
        }
        return try XCTUnwrap(ChannelLogoPixels(width: width, height: height, bytes: bytes))
    }

    private func solid(_ r: UInt8, _ g: UInt8, _ b: UInt8, width: Int = 16, height: Int = 16) throws -> ChannelLogoPixels {
        try buffer(width: width, height: height) { _, _ in (r, g, b, 255) }
    }

    func testTrimFindsInkInsideTransparentPadding() throws {
        let pixels = try buffer(width: 20, height: 10) { x, y in
            (3..<9).contains(x) && (2..<5).contains(y) ? (200, 0, 0, 255) : (0, 0, 0, 0)
        }
        XCTAssertEqual(
            ChannelLogoExtraction.trimRect(pixels),
            ChannelLogoPixelRect(x: 3, y: 2, width: 6, height: 3)
        )
    }

    func testTrimIgnoresFaintHaloAtOrBelowThreshold() throws {
        let pixels = try buffer(width: 10, height: 10) { x, y in
            if (4..<6).contains(x), (4..<6).contains(y) { return (10, 10, 10, 255) }
            return (10, 10, 10, 12)
        }
        XCTAssertEqual(
            ChannelLogoExtraction.trimRect(pixels),
            ChannelLogoPixelRect(x: 4, y: 4, width: 2, height: 2)
        )
    }

    func testFullyTransparentImageHasNoTrimAndIsNotDark() throws {
        let pixels = try buffer(width: 8, height: 8) { _, _ in (0, 0, 0, 0) }
        XCTAssertNil(ChannelLogoExtraction.trimRect(pixels))
        XCTAssertNil(ChannelLogoExtraction.colourProfile(pixels))
        XCTAssertFalse(ChannelLogoExtraction.isDark(pixels, providerRequestsDarkBackground: false))
    }

    /// Dark ink of any hue (black, dark grey, navy) is drawn as a white silhouette; brand colours and light logos are left alone.
    func testDarkInkIsRedrawnLightAndBrandColoursAreNot() throws {
        func treatment(_ r: UInt8, _ g: UInt8, _ b: UInt8) throws -> ChannelLogoExtraction.InkTreatment {
            ChannelLogoExtraction.inkTreatment(try solid(r, g, b))
        }
        XCTAssertEqual(try treatment(0, 0, 0), .whole, "black")
        XCTAssertEqual(try treatment(40, 42, 44), .whole, "dark grey")
        XCTAssertEqual(try treatment(10, 20, 80), .whole, "navy")
        XCTAssertEqual(try treatment(110, 20, 30), .unchanged, "maroon is a colour")
        XCTAssertEqual(try treatment(240, 70, 60), .unchanged, "red")
        XCTAssertEqual(try treatment(255, 255, 255), .unchanged, "white is already light")
        XCTAssertTrue(ChannelLogoExtraction.isDark(try solid(10, 20, 80), providerRequestsDarkBackground: false))
    }

    /// A black wordmark beside a red mark. The wordmark turns white, the red stays exactly as it was.
    func testDarkWordmarkBesideAColourMarkIsWhitenedAndTheMarkKept() throws {
        let pixels = try buffer(width: 20, height: 10) { x, _ in
            x < 6 ? (230, 30, 40, 255) : x < 18 ? (12, 12, 14, 255) : (0, 0, 0, 0)
        }
        XCTAssertEqual(ChannelLogoExtraction.inkTreatment(pixels), .inkOnly, "12 of 18 columns are dark ink")
        XCTAssertFalse(ChannelLogoExtraction.isDark(pixels, providerRequestsDarkBackground: false))
        let out = ChannelLogoExtraction.whiteningDarkInk(pixels)
        func rgba(_ x: Int) -> [UInt8] { Array(out.bytes[(x * 4)..<(x * 4 + 4)]) }
        XCTAssertEqual(rgba(2), [230, 30, 40, 255], "the red mark is untouched")
        XCTAssertEqual(rgba(10), [255, 255, 255, 255], "the wordmark is white")
        XCTAssertEqual(rgba(19), [255, 255, 255, 0], "transparent stays transparent")
    }

    func testDarkLetteringOnAColourPlateIsLeftAlone() throws {
        let pixels = try buffer(width: 20, height: 10) { x, _ in x < 15 ? (250, 200, 0, 255) : (10, 10, 10, 255) }
        XCTAssertEqual(ChannelLogoExtraction.inkTreatment(pixels), .unchanged, "it reads on its own plate")
    }

    /// The analysis is one pass over the pixels at preparation (off the main thread, once per logo): record what it costs at the largest
    /// size a logo is decoded at; drawing and scrolling do no extra work.
    func testInkAnalysisCostIsOneCheapPassAtTheLargestLogoSize() throws {
        let size = ChannelLogoExtraction.maximumPixelSize
        let pixels = try buffer(width: size, height: size) { x, _ in x < size / 4 ? (230, 30, 40, 255) : (12, 12, 14, 255) }
        let start = ContinuousClock.now
        _ = ChannelLogoExtraction.inkTreatment(pixels)
        _ = ChannelLogoExtraction.whiteningDarkInk(pixels)
        let elapsed = ContinuousClock.now - start
        add({ let a = XCTAttachment(string: "ink analysis + whitening at \(size)x\(size): \(elapsed)"); a.lifetime = .keepAlways; return a }())
        XCTAssertLessThan(elapsed, .seconds(2))
    }

    func testLightLogoAndTransparentImageAreUnchanged() throws {
        XCTAssertEqual(ChannelLogoExtraction.inkTreatment(try solid(240, 240, 240)), .unchanged)
        let clear = try buffer(width: 8, height: 8) { _, _ in (0, 0, 0, 0) }
        XCTAssertEqual(ChannelLogoExtraction.inkTreatment(clear), .unchanged)
    }

    /// The whole decision is made once, in `prepare` (off the main thread, cached by the loader): the drawn image is already final.
    func testPrepareWhitensTheWordmarkOnceAndKeepsTheFlag() throws {
        let pixels = try buffer(width: 40, height: 20) { x, _ in
            x < 10 ? (230, 30, 40, 255) : x < 36 ? (10, 10, 12, 255) : (0, 0, 0, 0)
        }
        let png = try pngData(pixels)
        let prepared = try XCTUnwrap(ChannelLogoExtraction.prepare(data: png, providerRequestsDarkBackground: false))
        XCTAssertFalse(prepared.isDark, "mixed logos are recoloured in the image, not tinted at draw time")
        let drawn = try XCTUnwrap(ChannelLogoExtraction.rgbaPixels(try XCTUnwrap(prepared.image.cgImage)))
        let wordmark = Array(drawn.bytes[((10 * drawn.width + 20) * 4)..<((10 * drawn.width + 20) * 4 + 3)])
        XCTAssertEqual(wordmark, [255, 255, 255])
        let mark = Array(drawn.bytes[((10 * drawn.width + 2) * 4)..<((10 * drawn.width + 2) * 4 + 3)])
        XCTAssertEqual(mark, [230, 30, 40])
    }

    func testAWhiteLogoWithAColourAccentStaysInColour() throws {
        let pixels = try buffer(width: 16, height: 16) { x, _ in x < 12 ? (20, 20, 20, 255) : (230, 30, 30, 255) }
        XCTAssertFalse(ChannelLogoExtraction.isDark(pixels, providerRequestsDarkBackground: false), "a quarter of the ink is red")
    }

    func testProviderFlagForcesDarkTreatment() throws {
        let red = try solid(240, 70, 60)
        XCTAssertFalse(ChannelLogoExtraction.isDark(red, providerRequestsDarkBackground: false))
        XCTAssertTrue(ChannelLogoExtraction.isDark(red, providerRequestsDarkBackground: true))
    }

    func testDarkTestIgnoresMostlyTransparentPixels() throws {
        // Dark pixels at alpha 100 are skipped; the opaque light pixels decide.
        let pixels = try buffer(width: 16, height: 4) { x, _ in x < 8 ? (0, 0, 0, 100) : (250, 250, 250, 255) }
        XCTAssertFalse(ChannelLogoExtraction.isDark(pixels, providerRequestsDarkBackground: false))
    }

    func testWideAndSquareLogosCoverEqualAreaWithinTheBox() throws {
        let box = CGSize(width: 164, height: 52)
        let wide = ChannelLogoExtraction.fittedSize(aspect: 2, in: box)
        let tall = ChannelLogoExtraction.fittedSize(aspect: 1.5, in: box)
        XCTAssertEqual(wide.width * wide.height, tall.width * tall.height, accuracy: 0.01)
        XCTAssertEqual(wide.width * wide.height, 0.42 * 164 * 52, accuracy: 0.01)
    }

    func testExtremeAspectIsClampedToTheBox() {
        let box = CGSize(width: 164, height: 52)
        let ribbon = ChannelLogoExtraction.fittedSize(aspect: 12, in: box)
        XCTAssertLessThanOrEqual(ribbon.width, box.width + 0.001)
        XCTAssertLessThanOrEqual(ribbon.height, box.height + 0.001)
        XCTAssertEqual(ribbon.width / ribbon.height, 12, accuracy: 0.001)
        let column = ChannelLogoExtraction.fittedSize(aspect: 1.0 / 12, in: box)
        XCTAssertLessThanOrEqual(column.height, box.height + 0.001)
    }

    /// A tall mark (0.31 aspect) is fitted by height to the whole logo box, scaled uniformly.
    func testATallNarrowMarkUsesTheFullBoxHeight() {
        let geometry = ChannelLogoExtraction.GuideGeometry(cellSize: CGSize(width: 252, height: 82))
        for aspect in [0.31, 0.2, 0.5] {
            let size = geometry.logoSize(aspect: aspect, hasBadge: false)
            XCTAssertEqual(size.height, geometry.box.height, accuracy: 0.001, "aspect \(aspect)")
            XCTAssertEqual(size.width / size.height, aspect, accuracy: 0.005, "aspect \(aspect)")
        }
        let badged = geometry.logoSize(aspect: 0.31, hasBadge: true)
        XCTAssertEqual(badged.height, geometry.box.height, accuracy: 0.001, "a narrow mark keeps its height beside the 4K badge")
    }

    func testDegenerateAspectHasNoSize() {
        XCTAssertEqual(ChannelLogoExtraction.fittedSize(aspect: 0, in: CGSize(width: 10, height: 10)), .zero)
    }

    /// The quality badge is the detail pages' resolution chip at its own 15 pt (not the mockup's 18.5 pt `.pqc` word), so the room
    /// reserved beside a logo is round(15 × 2.5) = 38 pt, leaving 164 − 38 = 126 pt of the 1080p logo box for a badged logo.
    private static let referenceBadgeRoom: CGFloat = 38
    private static let referenceBadgedLogoRoom: CGFloat = 164 - referenceBadgeRoom

    func testGuideGeometryMatchesReferenceRow() {
        let geometry = ChannelLogoExtraction.GuideGeometry(cellSize: CGSize(width: 252, height: 82))
        XCTAssertEqual(geometry.box, CGSize(width: 164, height: 52))
        XCTAssertEqual(geometry.badgeWidth, Self.referenceBadgeRoom)
    }

    func testBadgeRoomShrinksOnlyLogosThatNeedIt() {
        let geometry = ChannelLogoExtraction.GuideGeometry(cellSize: CGSize(width: 252, height: 82))
        let plain = geometry.logoSize(aspect: 6, hasBadge: false)
        let badged = geometry.logoSize(aspect: 6, hasBadge: true)
        XCTAssertGreaterThan(plain.width, Self.referenceBadgedLogoRoom)
        XCTAssertEqual(badged.width, Self.referenceBadgedLogoRoom, accuracy: 0.001)
        XCTAssertEqual(badged.width / badged.height, 6, accuracy: 0.001)
        let narrow = geometry.logoSize(aspect: 1, hasBadge: true)
        XCTAssertEqual(narrow, geometry.logoSize(aspect: 1, hasBadge: false))
    }

    func testPrepareTrimsPaddedImageAndReportsTrimmedAspect() throws {
        let pixels = try buffer(width: 40, height: 20) { x, y in
            (10..<30).contains(x) && (5..<15).contains(y) ? (240, 70, 60, 255) : (0, 0, 0, 0)
        }
        let png = try pngData(pixels)
        let prepared = try XCTUnwrap(
            ChannelLogoExtraction.prepare(data: png, providerRequestsDarkBackground: false)
        )
        XCTAssertEqual(prepared.aspect, 2, accuracy: 0.0001)
        XCTAssertEqual(prepared.image.cgImage?.width, 20)
        XCTAssertEqual(prepared.image.cgImage?.height, 10)
        XCTAssertFalse(prepared.isDark)
    }

    /// Whatever `prepare` returns, `aspect` must be the returned image's own width / height,
    /// for wide, square and tall logos, trimmed or not.
    func testPrepareReportsTheAspectOfTheReturnedImage() throws {
        let shapes: [(width: Int, height: Int, aspect: Double)] = [(60, 20, 3), (24, 24, 1), (12, 24, 0.5)]
        for shape in shapes {
            let inked = try buffer(width: shape.width, height: shape.height) { _, _ in (240, 70, 60, 255) }
            let padded = try buffer(width: shape.width + 8, height: shape.height + 8) { x, y in
                (4..<(4 + shape.width)).contains(x) && (4..<(4 + shape.height)).contains(y)
                    ? (240, 70, 60, 255) : (0, 0, 0, 0)
            }
            for pixels in [inked, padded] {
                let prepared = try XCTUnwrap(
                    ChannelLogoExtraction.prepare(data: try pngData(pixels), providerRequestsDarkBackground: false)
                )
                let image = try XCTUnwrap(prepared.image.cgImage)
                XCTAssertEqual(prepared.aspect, Double(image.width) / Double(image.height), accuracy: 0.0001)
                XCTAssertEqual(prepared.aspect, shape.aspect, accuracy: 0.0001)
            }
        }
    }

    func testPrepareRejectsUndecodableData() {
        XCTAssertNil(ChannelLogoExtraction.prepare(data: Data([1, 2, 3]), providerRequestsDarkBackground: false))
    }

    // MARK: Drawn logos against the design's sizes

    /// The size the design draws a logo at in the 252 x 82 guide row, by the size of its trimmed ink in pixels: equal area (42% of the
    /// 164 x 52 box), clamped to the box. Worked out from the mockup, not from the code under test.
    private static let designSizes: [(inkWidth: Int, inkHeight: Int, guideWidth: Double, guideHeight: Double)] = [
        (320, 32, 164, 16.4), (320, 55, 144.358, 24.812), (320, 57, 141.803, 25.259), (320, 66, 131.781, 27.18),
        (320, 70, 127.96, 27.991), (320, 77, 122.005, 29.357), (320, 83, 117.513, 30.48), (320, 87, 114.779, 31.206),
        (320, 90, 112.85, 31.739), (320, 92, 111.617, 32.09), (320, 102, 106.004, 33.789), (320, 105, 104.479, 34.282),
        (320, 110, 102.077, 35.089), (320, 117, 98.976, 36.188), (320, 118, 98.556, 36.342), (320, 124, 96.142, 37.255),
        (320, 150, 87.413, 40.975), (320, 185, 78.711, 45.505), (320, 199, 75.892, 47.195), (320, 205, 74.773, 47.902),
        (320, 208, 74.232, 48.251), (320, 263, 63.27, 52), (236, 320, 38.35, 52)
    ]

    /// Each ink size is drawn flush with the image and inside uneven transparent margins, in every ink the dark test tells apart.
    func testDrawnLogosMatchTheDesignOracle() throws {
        typealias Colour = SyntheticLogo.Colour
        let inks: [(first: Colour, second: Colour, dark: Bool)] = [
            (.red, .black, false), (.white, .white, false), (.black, .navy, true), (.blue, .orange, false)]
        let margins: [(left: Int, top: Int, right: Int, bottom: Int)] = [(0, 0, 0, 0), (17, 9, 40, 23)]
        let geometry = ChannelLogoExtraction.GuideGeometry(cellSize: CGSize(width: 252, height: 82))
        for size in Self.designSizes {
            for (index, ink) in inks.enumerated() {
                let margin = margins[index % 2], key = "\(size.inkWidth) x \(size.inkHeight), ink \(index)"
                // Two halves side by side: a block, and a word that reaches the right, top and bottom edges.
                let half = size.inkWidth / 2
                let logo = SyntheticLogo(
                    name: key, width: margin.left + size.inkWidth + margin.right, height: margin.top + size.inkHeight + margin.bottom,
                    marks: [
                        .init(.box, ink.first, x: margin.left, y: margin.top, width: half - 8, height: size.inkHeight),
                        .init(.word("ZEN"), ink.second, x: margin.left + half, y: margin.top, width: size.inkWidth - half, height: size.inkHeight)
                    ])
                let pixels = try XCTUnwrap(ChannelLogoExtraction.rgbaPixels(try XCTUnwrap(ChannelLogoExtraction.decode(logo.png))), key)
                XCTAssertEqual([pixels.width, pixels.height], [logo.width, logo.height], key)
                let trim = try XCTUnwrap(ChannelLogoExtraction.trimRect(pixels), key)
                XCTAssertEqual(trim, ChannelLogoPixelRect(x: margin.left, y: margin.top, width: size.inkWidth, height: size.inkHeight), key)
                XCTAssertEqual(ChannelLogoExtraction.isDark(pixels, providerRequestsDarkBackground: false), ink.dark, key)
                XCTAssertTrue(ChannelLogoExtraction.isDark(pixels, providerRequestsDarkBackground: true), "\(key): the provider's flag wins")
                let aspect = Double(trim.width) / Double(trim.height)
                let plain = geometry.logoSize(aspect: aspect, hasBadge: false)
                XCTAssertEqual(plain.width, size.guideWidth, accuracy: 0.01, key)
                XCTAssertEqual(plain.height, size.guideHeight, accuracy: 0.01, key)
                // Beside a badge the logo is scaled uniformly into the 126 pt that remain.
                let badgeScale = min(1, Self.referenceBadgedLogoRoom / size.guideWidth)
                let badged = geometry.logoSize(aspect: aspect, hasBadge: true)
                XCTAssertEqual(badged.width, size.guideWidth * badgeScale, accuracy: 0.01, key)
                XCTAssertEqual(badged.height, size.guideHeight * badgeScale, accuracy: 0.01, key)
            }
        }
    }

    // MARK: Helpers

    private func pngData(_ pixels: ChannelLogoPixels) throws -> Data {
        var bytes = pixels.bytes
        // Premultiply for CoreGraphics; the test inks are opaque or fully transparent.
        let image: CGImage = try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(
                data: raw.baseAddress, width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                bytesPerRow: pixels.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            return try XCTUnwrap(context.makeImage())
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
#endif
