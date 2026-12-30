import UIKit
import XCTest

extension XCUIScreenshot {
    func showsNativeSidebar(in viewport: CGRect) throws -> Bool {
        // The collapsed label isn't hittable and remains in accessibility behind full-screen pages.
        let image = try XCTUnwrap(self.image.cgImage)
        let scale = CGFloat(image.width) / viewport.width
        let region = CGRect(x: 20 * scale, y: 20 * scale, width: 480 * scale, height: 140 * scale)
        let crop = try XCTUnwrap(image.cropping(to: region))
        return try brightPixelCount(in: crop) > 100
    }
}

func brightPixelCount(in crop: CGImage) throws -> Int {
    var bytes = [UInt8](repeating: 0, count: crop.width * crop.height * 4)
    return try bytes.withUnsafeMutableBytes { buffer -> Int in
        let context = try XCTUnwrap(CGContext(
            data: buffer.baseAddress, width: crop.width, height: crop.height,
            bitsPerComponent: 8, bytesPerRow: crop.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        return stride(from: 0, to: buffer.count, by: 4).filter {
            min(buffer[$0], buffer[$0 + 1], buffer[$0 + 2]) > 160
        }.count
    }
}
