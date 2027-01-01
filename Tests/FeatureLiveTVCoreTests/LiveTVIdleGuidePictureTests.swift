import CoreGraphics
import CoreModels
import XCTest
@testable import FeatureLiveTVCore

/// The idle guide's pictures span a few near-black levels, so any 8-bit step in the drawing shows as contours on a television.
final class LiveTVIdleGuidePictureTests: XCTestCase {
    private func pixels(_ wallpaper: LiveTVGuideWallpaper, _ tone: LiveTVIdleGuidePicture.Tone = .dark) throws -> (CGImage, [UInt8]) {
        let image = try XCTUnwrap(LiveTVIdleGuidePicture.image(wallpaper, tone))
        let data = try XCTUnwrap(image.dataProvider?.data) as Data
        return (image, [UInt8](data))
    }

    /// Seen from a few steps away, the picture must show the levels between two 8-bit ones: that is what removes the contours. The
    /// same picture merely rounded to 8 bits misses them.
    func testSmallAreasShowTheLevelsBetweenTwoSteps() throws {
        let side = 16
        for wallpaper in LiveTVGuideWallpaper.allCases {
            for tone in [LiveTVIdleGuidePicture.Tone.black, .dark] {
                let (image, bytes) = try pixels(wallpaper, tone)
                var areas = 0, dithered = 0, rounded = 0
                for top in stride(from: 0, to: image.height - side, by: side * 3) {
                    for left in stride(from: 0, to: image.width - side, by: side * 3) {
                        var shown = 0.0, exact = 0.0, stepped = 0.0
                        for y in top..<(top + side) {
                            for x in left..<(left + side) {
                                shown += Double(bytes[y * image.bytesPerRow + x * 4 + 1])
                                let level = Double(LiveTVIdleGuidePicture.exactColor(wallpaper, tone, x: x, y: y).y * 255)
                                exact += level
                                stepped += level.rounded()
                            }
                        }
                        let count = Double(side * side)
                        areas += 1
                        if abs(shown - exact) / count > 0.25 { dithered += 1 }
                        if abs(stepped - exact) / count > 0.25 { rounded += 1 }
                    }
                }
                XCTAssertLessThan(Double(dithered) / Double(areas), 0.03, "\(wallpaper.rawValue) \(tone)")
                XCTAssertGreaterThan(Double(rounded) / Double(areas), 0.05, "the check must tell a stepped picture apart: \(wallpaper.rawValue) \(tone)")
            }
        }
    }

    func testPictureIsScreenSizedOpaqueAndTheSameEachTime() throws {
        let (image, first) = try pixels(.aurora)
        XCTAssertEqual([image.width, image.height], [1920, 1080])
        XCTAssertEqual(image.alphaInfo, .noneSkipLast)
        XCTAssertEqual(first, try pixels(.aurora).1)
    }

    func testTheDarkThemesPictureIsSubtlyBrighterThanBlack() throws {
        func mean(_ bytes: [UInt8]) -> Double { stride(from: 1, to: bytes.count, by: 4).reduce(0) { $0 + Double(bytes[$1]) } / Double(bytes.count / 4) }
        for wallpaper in LiveTVGuideWallpaper.allCases {
            let black = mean(try pixels(wallpaper, .black).1)
            let dark = mean(try pixels(wallpaper, .dark).1)
            XCTAssertLessThan(black, dark, wallpaper.rawValue)
            XCTAssertLessThan(dark, black * 2, "Dark should stay a subtle step brighter than Black, not blown out: \(wallpaper.rawValue)")
        }
    }

    /// The programme's title and details are read straight on the picture, upper left.
    func testEveryWallpaperStaysDarkBehindTheProgrammeDetails() {
        for wallpaper in LiveTVGuideWallpaper.allCases {
            for (x, y) in [(150, 100), (400, 200), (700, 330)] {
                let color = LiveTVIdleGuidePicture.exactColor(wallpaper, .dark, x: x, y: y)
                XCTAssertLessThan((color * SIMD3(0.213, 0.715, 0.072)).sum(), 0.2, "\(wallpaper.rawValue) at \(x), \(y)")
            }
        }
    }
}
