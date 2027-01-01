import FeatureLiveTVCore
import XCTest
@testable import FeatureLiveTV

final class LiveTVGlassLineupLogicTests: XCTestCase {
    func testPageGeometryIsTheTagSheetsWithASubtitleLine() {
        typealias Sheet = LiveTVGlassTagSheetMetrics
        XCTAssertEqual(LiveTVGlassLineupMetrics.fixedRowTop, 48 + 52 + 14 + 34 + 22, "the mockup's topY")
        XCTAssertEqual(LiveTVGlassLineupMetrics.fixedRowTop - Sheet.fixedRowTop, 48, "the tag sheet's, with the subtitle line")
        XCTAssertEqual(LiveTVGlassLineupMetrics.fixedHeight, LiveTVGlassLineupMetrics.fixedRowTop + 56 + 18)
        XCTAssertEqual(LiveTVGlassLineupMetrics.wordGap, 22, "the mockup's tgx")
        XCTAssertEqual(LiveTVGlassLineupMetrics.lineGap, 2, "the mockup's tgy")
    }

    func testCopyMatchesTheMockup() {
        XCTAssertEqual(LiveTVGlassLineupText.title, "My Channels")
        XCTAssertEqual(LiveTVGlassLineupText.subtitle, "Only these channels are loaded, given guides and searched.")
        XCTAssertEqual(LiveTVGlassLineupText.findCountry, "Find a country")
        XCTAssertEqual(LiveTVGlassLineupText.apply, "Apply")
        XCTAssertEqual(LiveTVGlassLineupText.noMatch("zz"), "No countries match “zz”")
        XCTAssertEqual(LiveTVGlassLineupText.withoutCountryNote, "Kept unless you remove them — the 4K groups are here.")
        XCTAssertEqual(LiveTVGlassLineupText.adultNote, "Off unless turned on with the Parental PIN. Never on Kids profiles.")
        XCTAssertEqual(LiveTVGlassLineupText.alwaysKeep, "Always Keep")
        XCTAssertTrue(LiveTVGlassLineupText.count(kept: 14_835, total: 31_330).hasSuffix("channels"))
        XCTAssertTrue(LiveTVGlassLineupText.count(kept: 3, total: 9).hasPrefix("3 of 9"))
    }

    func testAlwaysKeepRowsAreTheMockupsThree() {
        let rows = LiveTVGlassLineupText.keepRows
        XCTAssertEqual(rows.map(\.keep), [.favouritesAndRecents, .liveEvents, .searchLeftOut])
        XCTAssertEqual(rows.map(\.title), ["Favourites and Recently Watched", "All Live Events", "Left-out Channels in Search"])
        XCTAssertEqual(rows.map(\.height), [60, 76, 76])
        XCTAssertEqual(rows.map(\.note), [nil, "From every country", "By name only, without guide"])
    }
}

#if os(tvOS)
import CoreModels
import CoreUI
import SwiftUI
import UIKit

/// A hosted render of Set Up My Channels (the real sheet, 1080p units) measured against the mockup's lineup layout: title at the panel
/// padding, the count before Apply at the line's end, the search row at 170, the countries as words in the column after the section names.
@MainActor
final class LiveTVGlassLineupScreenHostedTests: XCTestCase {
    func testSheetRendersAtTheMockupsGeometry() throws {
        let state = LiveTVLineupState(store: nil)
        state.record(
            inventory: LiveTVLineupInventory(
                total: 31_330, codeCounts: ["US": 3_545, "GB": 1_317, "IN": 1_157, "DE": 979, "FR": 888, "CA": 495],
                groups: [.init(id: "Ultra HD", title: "Ultra HD", count: 45), .init(id: "", title: "Everything Else", count: 20_000)],
                adultCount: 14),
            leftOut: [])
        let size = CGSize(width: 1_180, height: 920)
        let view = ZStack(alignment: .topLeading) {
            Color.black
            LiveTVGlassLineupSheet(state: state, size: size, onApply: {}, onBack: {})
        }
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        let host = UIHostingController(rootView: view.frame(width: size.width, height: size.height, alignment: .topLeading).ignoresSafeArea())
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { context in window.layer.render(in: context.cgContext) }
        let directory = ProcessInfo.processInfo.environment["PLOZZ_LIVETV_SNAPSHOT_DIR"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory
        try? image.pngData()?.write(to: directory.appendingPathComponent("lineup-sheet-1080.png"))
        let cg = try XCTUnwrap(image.cgImage)
        let width = cg.width, height = cg.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(
                data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        func ink(_ rect: CGRect, above threshold: Int = 150) -> CGRect? {
            var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
            for y in Int(rect.minY)..<min(height, Int(rect.maxY)) {
                for x in Int(rect.minX)..<min(width, Int(rect.maxX)) {
                    let i = (y * width + x) * 4
                    if (Int(rgba[i]) * 299 + Int(rgba[i + 1]) * 587 + Int(rgba[i + 2]) * 114) / 1_000 > threshold {
                        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                    }
                }
            }
            return maxX < 0 ? nil : CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
        }
        let title = try XCTUnwrap(ink(CGRect(x: 20, y: 30, width: 400, height: 80)), "title")
        XCTAssertEqual(title.minX, 48, accuracy: 6, "title left = the sheet padding")
        XCTAssertEqual(title.midY, 48 - 2 + 28, accuracy: 10, "title centre y")
        // Apply's word (a dim capsule is close to the glass, so only its 36% ink is measured), clear of the sheet's edge.
        let apply = try XCTUnwrap(ink(CGRect(x: 1_000, y: 30, width: 150, height: 80), above: 60), "Apply")
        XCTAssertEqual(apply.maxX, 1_180 - 48 - 26, accuracy: 8, "Apply's capsule ends at the sheet padding")
        let count = try XCTUnwrap(ink(CGRect(x: 600, y: 30, width: apply.minX - 600 - 30, height: 80), above: 90), "count")
        XCTAssertEqual(count.maxX, apply.minX - 26 - 24, accuracy: 8, "the count sits 24 before Apply's capsule")
        let field = try XCTUnwrap(ink(CGRect(x: 30, y: 160, width: 640, height: 80), above: 15), "search field capsule")
        XCTAssertEqual(field.minY, 170, accuracy: 6, "search row top")
        XCTAssertEqual(field.width, 560, accuracy: 8, "the field is the tag sheet's search width")
        let words = try XCTUnwrap(ink(CGRect(x: 30, y: 250, width: 1_100, height: 120), above: 200), "the picked countries (white words)")
        XCTAssertGreaterThan(words.minY, 244, "countries start below the fixed rows")
        XCTAssertGreaterThan(words.minX, 48 + 250 - 6, "countries sit in the column after the section names")
    }
}
#endif
