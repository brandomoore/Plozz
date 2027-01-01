#if canImport(UIKit)
import UIKit
import XCTest
@testable import CoreUI

/// The deterministic contrast rule over drawn logos of every kind a playlist or logo source sends (`SyntheticLogo`): after recolouring,
/// each quality icon passes on both themes and everything else is shown as text.
final class ChannelLogoContrastRuleTests: XCTestCase {
    /// Quality icons (transparent, wide enough, sane shape) are recoloured and must pass the rule on both themes; everything else
    /// (provider tiles, low resolution, boxed logos) is shown as text. No plate exists.
    func testQualityIconsPassAfterRecolourAndTheRestFallToText() throws {
        let quality: [SyntheticLogo] = [
            .darkWordmark, .darkWordmarkSmallMark, .darkWordmarkThinLine, .marksOverNavyWordmark(scale: 3), .wideMidBlue, .nearlyAllDark]
        let tiles = SyntheticLogo.tiles.map { ($0.name, $0.jpeg) } + [("opaque PNG tile", SyntheticLogo.tiles[1].png), ("large boxed", SyntheticLogo.largeBoxed.png)]
        var failures: [String] = []
        for theme in [ChannelLogoExtraction.Theme.dark, .light] {
            for logo in quality {
                let prepared = try XCTUnwrap(ChannelLogoExtraction.prepare(data: logo.png, providerRequestsDarkBackground: false, theme: theme), logo.name)
                if prepared.needsTextFallback { failures.append("\(logo.name)/\(theme.rawValue) fell to text at \(Int(prepared.readableShare * 100))%") }
            }
            for (name, data) in tiles {
                let prepared = try XCTUnwrap(ChannelLogoExtraction.prepare(data: data, providerRequestsDarkBackground: false, theme: theme), name)
                if !prepared.needsTextFallback { failures.append("\(name)/\(theme.rawValue) tile kept as a logo") }
            }
        }
        XCTAssertEqual(failures, [])
    }

    /// A quality colour icon that already reads is returned exactly as it was: no recolour, no text.
    func testAlreadyGoodQualityIconIsUnchangedByteForByte() throws {
        // SYNTHETIC: a 300 x 100 transparent icon with a red disc and a mid-blue bar.
        var bytes = [UInt8]()
        for y in 0..<100 { for x in 0..<300 {
            let disc = (x - 50) * (x - 50) + (y - 50) * (y - 50) < 1600
            bytes += disc ? [225, 40, 50, 255] : (x > 110 && x < 280 && y > 30 && y < 70) ? [60, 130, 230, 255] : [0, 0, 0, 0]
        } }
        let icon = try XCTUnwrap(ChannelLogoPixels(width: 300, height: 100, bytes: bytes))
        let data = try XCTUnwrap(ChannelLogoExtraction.makeImage(icon).flatMap { UIImage(cgImage: $0).pngData() })
        for theme in [ChannelLogoExtraction.Theme.dark, .light] {
            let treated = try XCTUnwrap(ChannelLogoExtraction.prepare(data: data, providerRequestsDarkBackground: false, theme: theme))
            let untouched = try XCTUnwrap(ChannelLogoExtraction.prepare(data: data, providerRequestsDarkBackground: false, whitensMixedInk: false, theme: theme))
            XCTAssertFalse(treated.needsTextFallback, "\(theme)")
            XCTAssertEqual(
                ChannelLogoExtraction.rgbaPixels(try XCTUnwrap(treated.image.cgImage)),
                ChannelLogoExtraction.rgbaPixels(try XCTUnwrap(untouched.image.cgImage)))
        }
    }

    private func prepared(_ width: Int, _ height: Int, theme: ChannelLogoExtraction.Theme, pixel: (Int, Int) -> [UInt8]) throws
        -> (prepared: ChannelLogoExtraction.Prepared, pixels: ChannelLogoPixels) {
        var bytes = [UInt8]()
        for y in 0..<height { for x in 0..<width { bytes += pixel(x, y) } }
        let icon = try XCTUnwrap(ChannelLogoPixels(width: width, height: height, bytes: bytes))
        let data = try XCTUnwrap(ChannelLogoExtraction.makeImage(icon).flatMap { UIImage(cgImage: $0).pngData() })
        let prepared = try XCTUnwrap(ChannelLogoExtraction.prepare(data: data, providerRequestsDarkBackground: false, theme: theme))
        return (prepared, try XCTUnwrap(ChannelLogoExtraction.rgbaPixels(try XCTUnwrap(prepared.image.cgImage))))
    }

    /// A quality icon of black tiles with white letters and a black word beside them would read only on light rows. On the dark row it
    /// is reversed instead of becoming the channel's name: white tiles whose letters show the row through them, and a white word.
    func testBlackTileWordmarkIsReversedOnTheDarkRowNotDrawnAsText() throws {
        // SYNTHETIC: three 80 x 80 black tiles, each with a 24 x 48 white letter, over a black 200 x 60 word, on transparency.
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let tileX = x - 10 - (x - 10) / 95 * 95
            let inTile = x >= 10 && x < 290 && (x - 10) / 95 < 3 && tileX < 80 && y >= 10 && y < 90
            if inTile { return tileX >= 28 && tileX < 52 && y >= 26 && y < 74 ? [255, 255, 255, 255] : [0, 0, 0, 255] }
            return x >= 90 && x < 290 && y >= 120 && y < 180 ? [0, 0, 0, 255] : [0, 0, 0, 0]
        }
        let dark = try prepared(300, 200, theme: .dark, pixel: pixel)
        XCTAssertFalse(dark.prepared.needsTextFallback, "readable \(dark.prepared.readableShare)")
        XCTAssertFalse(dark.prepared.isDark)
        // Trimmed by 10 on the left and top: tile 1 starts at (0, 0), its letter at (28, 16), the word at (80, 110).
        func rgba(_ x: Int, _ y: Int) -> [UInt8] { Array(dark.pixels.bytes[((y * dark.pixels.width + x) * 4)..<((y * dark.pixels.width + x) * 4 + 4)]) }
        XCTAssertEqual(rgba(5, 5), [255, 255, 255, 255], "the tile is white")
        XCTAssertEqual(rgba(40, 40)[3], 0, "the letter is knocked out: the row shows through")
        XCTAssertEqual(rgba(150, 140), [255, 255, 255, 255], "the word is white")
        XCTAssertFalse(try prepared(300, 200, theme: .light, pixel: pixel).prepared.needsTextFallback)
    }

    /// A quality icon whose wordmark is a mid blue (too bright to count as dark ink, too dark to read on the dark row) beside an orange
    /// mark: the wordmark is whitened and the mark keeps its colour, instead of the channel's name.
    func testLowContrastColourWordmarkIsWhitenedAndTheReadableMarkKeepsItsColour() throws {
        // SYNTHETIC: an orange 120 x 80 mark over a mid-blue 260 x 140 wordmark, on transparency.
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            if x >= 90 && x < 210 && y >= 10 && y < 90 { return [247, 148, 29, 255] }
            return x >= 20 && x < 280 && y >= 110 && y < 250 ? [0, 84, 166, 255] : [0, 0, 0, 0]
        }
        let dark = try prepared(300, 260, theme: .dark, pixel: pixel)
        XCTAssertFalse(dark.prepared.needsTextFallback, "readable \(dark.prepared.readableShare)")
        // Trimmed by 20 on the left and 10 on top.
        func rgba(_ x: Int, _ y: Int) -> [UInt8] { Array(dark.pixels.bytes[((y * dark.pixels.width + x) * 4)..<((y * dark.pixels.width + x) * 4 + 4)]) }
        XCTAssertEqual(rgba(130, 40), [247, 148, 29, 255], "the readable mark is untouched")
        XCTAssertEqual(rgba(130, 170), [255, 255, 255, 255], "the wordmark is whitened")
        XCTAssertFalse(try prepared(300, 260, theme: .light, pixel: pixel).prepared.needsTextFallback)
    }

    /// A tile with a baked box is not an icon even though its box strips cleanly.
    func testBoxedTileIsRejectedByTheOriginalImagesOpaqueShare() throws {
        let boxed = SyntheticLogo.largeBoxed.png
        let stripped = try XCTUnwrap(ChannelLogoExtraction.strippingBackground(boxed))
        XCTAssertLessThan(stripped.originalSeeThrough, ChannelLogoExtraction.minimumOriginalSeeThroughShare)
        XCTAssertTrue(ChannelLogoExtraction.isQualityIcon(stripped.pixels), "the stripped box alone would have passed")
        XCTAssertTrue(try XCTUnwrap(ChannelLogoExtraction.prepare(data: boxed, providerRequestsDarkBackground: false)).needsTextFallback)
    }

    /// A 314 x 204 logo of three colour marks (a red disc and a blue tile, each with a white letter, and a green tile) over a navy
    /// wordmark: the marks keep their exact colours on both themes and only the wordmark is recoloured. Writes before/after PNGs to
    /// /tmp/logo-marks for viewing.
    func testColourMarksAreUntouchedAndOnlyTheNavyWordmarkIsRecoloured() throws {
        let data = SyntheticLogo.marksOverNavyWordmark().png
        let original = try XCTUnwrap(ChannelLogoExtraction.rgbaPixels(try XCTUnwrap(ChannelLogoExtraction.decode(data))))
        for theme in [ChannelLogoExtraction.Theme.dark, .light] {
            let prepared = try XCTUnwrap(ChannelLogoExtraction.prepare(data: data, providerRequestsDarkBackground: false, theme: theme))
            XCTAssertFalse(prepared.isDark, "a mixed logo is recoloured in place, never drawn as one white silhouette (\(theme))")
            let after = try XCTUnwrap(ChannelLogoExtraction.rgbaPixels(try XCTUnwrap(prepared.image.cgImage)))
            XCTAssertEqual(after.width, original.width)
            XCTAssertEqual(after.height, original.height)
            var markChanged = 0, markTotal = 0, wordChanged = 0
            for y in 0..<original.height {
                for x in 0..<original.width {
                    let i = (y * original.width + x) * 4
                    guard original.bytes[i + 3] > 200 else { continue }
                    let same = (0..<3).allSatisfy { abs(Int(original.bytes[i + $0]) - Int(after.bytes[i + $0])) <= 2 }
                    let inMark = y < original.height * 33 / 100 && x > original.width * 40 / 100
                    if inMark { markTotal += 1; if !same { markChanged += 1 } } else if !same { wordChanged += 1 }
                }
            }
            XCTAssertEqual(markChanged, 0, "mark pixels must be untouched (\(theme))")
            XCTAssertGreaterThan(markTotal, 1000)
            if theme == .dark { XCTAssertGreaterThan(wordChanged, 2000, "the navy wordmark is whitened on dark") }
            try? FileManager.default.createDirectory(atPath: "/tmp/logo-marks", withIntermediateDirectories: true)
            let back: UIColor = theme == .dark ? UIColor(white: 0.1, alpha: 1) : UIColor(white: 0.94, alpha: 1)
            let size = CGSize(width: 314 * 2 + 20, height: 204 + 20)
            let sheet = UIGraphicsImageRenderer(size: size).image { _ in
                back.setFill(); UIRectFill(CGRect(origin: .zero, size: size))
                UIImage(data: data)?.draw(at: CGPoint(x: 10, y: 10))
                prepared.image.draw(at: CGPoint(x: 324, y: 10))
            }
            try? sheet.pngData()?.write(to: URL(fileURLWithPath: "/tmp/logo-marks/\(theme)-before-after.png"))
        }
    }

    /// Name text: one line if it fits, else two balanced lines at a word boundary, shrink to the floor, ellipsis only on line 2.
    func testNameTextBreaksAtWordsAndNeverMidWord() {
        let measure: (String) -> Double = { Double($0.count) * 10 }
        func layout(_ name: String, _ width: Double) -> ChannelLogoExtraction.NameLayout { ChannelLogoExtraction.nameLayout(name, maxWidth: width, width: measure) }
        XCTAssertEqual(layout("TV5", 164).lines, ["TV5"])
        XCTAssertEqual(layout("CTV News Channel", 164).lines, ["CTV News Channel"], "fits on one line")
        XCTAssertEqual(layout("CTV News Channel", 120).lines, ["CTV News", "Channel"])
        XCTAssertEqual(layout("Global Calgary SD", 120).lines, ["Global", "Calgary SD"])
        XCTAssertEqual(layout("CTV Calgary News", 100).lines, ["CTV Calgary", "News"], "the break that minimises the longer line")
        XCTAssertEqual(layout("AB CD EF GH", 60).lines, ["AB CD", "EF GH"], "equal splits keep the leading words on line 1")
        XCTAssertEqual(layout("Ici Télé Ottawa-Gatineau", 150).lines, ["Ici Télé", "Ottawa-Gatineau"])
        let long = layout("Supercalifragilisticexpialidocious", 100)
        XCTAssertEqual(long.lines, ["Supercalifragilisticexpialidocious"])
        XCTAssertEqual(long.scale, ChannelLogoExtraction.minimumNameScale, accuracy: 0.0001)
        XCTAssertTrue(long.truncatesLastLine)
        XCTAssertFalse(layout("CTV News Channel", 120).truncatesLastLine)
    }

    /// The logo is centred in its one box, scaled uniformly and never stretched, for any aspect.
    func testLogoIsCentredInItsBoxAtItsOwnAspect() {
        let geometry = ChannelLogoExtraction.GuideGeometry(cellSize: CGSize(width: 252, height: 82))
        for aspect in [0.5, 1, 2.6, 5.5] {
            let logo = geometry.layout(aspect: aspect, badge: nil).logo
            XCTAssertEqual(logo.midX, geometry.box.width / 2, accuracy: 0.5)
            XCTAssertEqual(logo.midY, geometry.box.height / 2, accuracy: 0.5)
            XCTAssertEqual(logo.width / logo.height, aspect, accuracy: aspect * 0.01)
            XCTAssertLessThanOrEqual(logo.width, geometry.box.width + 0.5)
            XCTAssertLessThanOrEqual(logo.height, geometry.box.height + 0.5)
        }
    }

    /// 96 x 96 provider tiles (a logo in a square with a baked box) are never logos.
    func testSquareProviderTilesFallToText() throws {
        for tile in SyntheticLogo.tiles {
            let data = tile.jpeg
            let decoded = try XCTUnwrap(ChannelLogoExtraction.decode(data))
            XCTAssertEqual([decoded.width, decoded.height], [96, 96], tile.name)
            for theme in [ChannelLogoExtraction.Theme.dark, .light] {
                XCTAssertTrue(try XCTUnwrap(ChannelLogoExtraction.prepare(data: data, providerRequestsDarkBackground: false, theme: theme)).needsTextFallback, "\(tile.name) \(theme)")
            }
        }
    }

    /// The treatment is generic: nothing in the extraction code names a channel, network, provider or logo source.
    func testExtractionCodeNamesNoChannelOrProvider() throws {
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CoreUI/ChannelLogoExtraction.swift")
        let code = try String(contentsOf: path, encoding: .utf8).lowercased()
        for word in ["cbc", "global", "ctv", "bbc", "fox", "sportsnet", "tmdb", "xmltv", "wikidata", "plex", "jellyfin", "emby", "iptv", "adult swim", "bnn"] {
            XCTAssertFalse(code.contains(word), "extraction code mentions \(word)")
        }
    }
}
#endif
