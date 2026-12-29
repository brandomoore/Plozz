import AppKit
import SharedRendering
import SwiftUI
import Synchronization
import XCTest
@testable import AppShellMac

@MainActor
final class MacResumeWordmarkTests: XCTestCase {
    func testRevisitedWordmarkUsesOneOffMainMeasurementPerDecodedImage() async throws {
        let calls = Mutex(0)
        let cache = MacWordmarkSamples<Bool> { _ in
            calls.withLock { $0 += 1 }
            return Thread.isMainThread
        }
        let image = try bitmap(Color.orange)
        let original = try XCTUnwrap(cache.sample(for: image))
        await original.resolve()
        let revisit = try XCTUnwrap(cache.sample(for: image))
        XCTAssertEqual(revisit.value, false)
        await revisit.resolve()
        XCTAssertEqual(calls.withLock { $0 }, 1)
        let replacement = try bitmap(Color.green)
        let next = try XCTUnwrap(cache.sample(for: replacement))
        XCTAssertNil(next.value)
        await next.resolve()
        XCTAssertEqual(calls.withLock { $0 }, 2)
        withExtendedLifetime((image, replacement)) {}
    }

    func testMatchingArtworkDeepensDimAndLiftsInkOnFirstWarmPaint() async throws {
        let bronze = Color(red: 0.52, green: 0.30, blue: 0.12)
        let mark = try bitmap(bronze.frame(width: 80, height: 50).clipShape(Capsule()))
        let matching = try bitmap(bronze)
        let night = try bitmap(Color.white.overlay { Color.black.frame(width: 80, height: 60) })
        let sample = try XCTUnwrap(MacPreparedLogo.samples.sample(for: mark))
        await sample.resolve()
        let prepared = try XCTUnwrap(sample.value)
        await MacResumeWordmark.backdrops.sample(for: matching)?.resolve()
        await MacResumeWordmark.backdrops.sample(for: night)?.resolve()

        func render(_ backdrop: CGImage) throws -> NSBitmapImageRep {
            let view = MacResumeWordmark(logo: prepared, title: "", pending: false, backdropPixels: backdrop)
                .frame(width: 300, height: 225)
                .background(.white)
            return NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: view).cgImage))
        }
        let helped = try render(matching)
        let clear = try render(night)
        let logoY = Int(ContinueWatchingCardShape.logoCenter * CGFloat(clear.pixelsHigh))
        func red(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> CGFloat {
            try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)).redComponent
        }
        XCTAssertLessThan(try red(helped, x: 2, y: 2), try red(clear, x: 2, y: 2) - 0.15)
        XCTAssertGreaterThan(try red(helped, x: helped.pixelsWide / 2, y: logoY),
                             try red(clear, x: clear.pixelsWide / 2, y: logoY) + 0.05)
    }

    func testTransparentMarginsAndDarkInkDoNotDiluteBrightKeyline() async throws {
        let logo = try bitmap(HStack(spacing: 0) {
            Color.white.frame(width: 10)
            Color.black.frame(width: 30)
        }.frame(height: 20))
        let sample = try XCTUnwrap(MacPreparedLogo.samples.sample(for: logo))
        await sample.resolve()
        let tone = try XCTUnwrap(sample.value?.tone)
        XCTAssertEqual(tone.brightInk, 0.25, accuracy: 0.01)
        XCTAssertEqual(tone.luminance, 0.25, accuracy: 0.01)
        XCTAssertEqual(tone.coverage, 1, accuracy: 0.01)
        withExtendedLifetime(logo) {}
    }

    private func bitmap(_ content: some View) throws -> CGImage {
        try XCTUnwrap(ImageRenderer(content: content.frame(width: 100, height: 100)).cgImage)
    }
}
