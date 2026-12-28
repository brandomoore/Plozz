#if canImport(UIKit)
import CoreModels
@testable import CoreUI
import UIKit
import XCTest

final class ServerProfilePhotoTests: XCTestCase {
    @MainActor
    func testChangedPixelsReachTheDecodedCacheWithoutFlushingArtwork() async throws {
        let source = ProfilePhotoSource(accountID: UUID().uuidString)
        let cache = ProfilePhotoCache.shared
        var urls: [URL] = []
        for (color, red) in [(UIColor.red, true), (.blue, false)] {
            let size = CGSize(width: 8, height: 8)
            let data = UIGraphicsImageRenderer(size: size).pngData { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
            }
            let snapshot = try await cache.prepare(.bytes(data), source: source)
            try cache.save(snapshot)
            urls.append(snapshot.url)
            let loaded = await ArtworkImageCache.shared.image(for: snapshot.url, variant: .musicThumbnail)
            let image = try XCTUnwrap(loaded?.cgImage)
            var pixel = [UInt8](repeating: 0, count: 4)
            try pixel.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            XCTAssertGreaterThan(pixel[red ? 0 : 2], 245)
            XCTAssertLessThan(pixel[red ? 2 : 0], 10)
            let unchanged = try await cache.prepare(.bytes(data), source: source)
            XCTAssertEqual(unchanged.url, snapshot.url)
        }
        XCTAssertNotEqual(urls[0], urls[1])
        XCTAssertThrowsError(try cache.read(urls[0]))
    }
}
#endif
