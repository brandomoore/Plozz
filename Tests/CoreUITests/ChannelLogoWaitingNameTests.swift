#if canImport(SwiftUI) && canImport(UIKit)
import SwiftUI
import UIKit
import XCTest
@testable import CoreUI

/// A guide row whose logo is not ready draws the channel name, never an empty place.
@MainActor
final class ChannelLogoWaitingNameTests: XCTestCase {
    func testRowWithoutReadyArtworkDrawsTheChannelName() throws {
        let url = try XCTUnwrap(URL(string: "https://img.test/\(UUID().uuidString).png"))
        let size = CGSize(width: 252, height: 82)
        for cacheOnly in [false, true] {
            let view = BareChannelLogo(
                name: "Harbour News", logoURL: url, size: size, cornerRadius: 4, artworkInset: 0, qualityBadge: nil,
                providerRequestsDarkBackground: false,
                preparedArtworkCache: cacheOnly ? ThemedChannelLogoArtworkCache(capacity: 1) : nil)
            let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(image.width, 252, "the name stands in the logo's own cell")
            XCTAssertGreaterThan(try inkedPixels(image), 100, cacheOnly ? "cache-only row" : "loading row")
        }
    }

    private func inkedPixels(_ image: CGImage) throws -> Int {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return stride(from: 3, to: pixels.count, by: 4).reduce(0) { $0 + (pixels[$1] > 40 ? 1 : 0) }
    }
}
#endif
