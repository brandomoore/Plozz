#if canImport(SwiftUI)
import CoreGraphics
#if canImport(UIKit)
import UIKit
#endif
import SwiftUI

public enum ArtworkColorExtractor {
    #if canImport(UIKit)
    public static func palette(from image: UIImage, maxColors: Int = 5) -> [Color] {
        guard let bitmap = image.cgImage else { return [] }
        return palette(from: bitmap, maxColors: maxColors)
    }
    #endif

    package static func palette(from image: CGImage, maxColors: Int = 5) -> [Color] {
        rawPalette(from: image, maxColors: maxColors).map {
            Color(red: $0.r, green: $0.g, blue: $0.b)
        }
    }

    struct RGB: Equatable {
        var r: Double
        var g: Double
        var b: Double
    }

    private static let sampleSize = 48

    private static func rawPalette(from cgImage: CGImage, maxColors: Int) -> [RGB] {
        guard maxColors > 0 else { return [] }

        let size = sampleSize
        let bytesPerRow = size * 4
        var pixels = [UInt8](repeating: 0, count: size * bytesPerRow)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let sampled = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        guard sampled else { return [] }

        struct Bucket {
            var count = 0
            var r = 0.0
            var g = 0.0
            var b = 0.0
        }

        var buckets: [Int: Bucket] = [:]
        buckets.reserveCapacity(512)

        var index = 0
        let total = pixels.count
        while index < total {
            let alpha = pixels[index + 3]
            if alpha > 24 {
                let r = pixels[index]
                let g = pixels[index + 1]
                let b = pixels[index + 2]
                let key = (Int(r) >> 3) << 10 | (Int(g) >> 3) << 5 | (Int(b) >> 3)
                var bucket = buckets[key] ?? Bucket()
                bucket.count += 1
                bucket.r += Double(r) / 255.0
                bucket.g += Double(g) / 255.0
                bucket.b += Double(b) / 255.0
                buckets[key] = bucket
            }
            index += 4
        }

        guard !buckets.isEmpty else { return [] }

        let scored: [(color: RGB, score: Double)] = buckets.values.map { bucket in
            let n = Double(bucket.count)
            let color = RGB(r: bucket.r / n, g: bucket.g / n, b: bucket.b / n)
            let maxC = max(color.r, color.g, color.b)
            let minC = min(color.r, color.g, color.b)
            let saturation = maxC <= 0 ? 0 : (maxC - minC) / maxC
            let luminance = 0.299 * color.r + 0.587 * color.g + 0.114 * color.b
            let luminanceWeight = 1.0 - pow(abs(luminance - 0.5) * 2.0, 1.5)
            let vibrancy = 0.35 + saturation * 1.4
            let coverage = pow(n, 0.65)
            let score = coverage * vibrancy * max(luminanceWeight, 0.18)
            return (color, score)
        }
        .sorted { $0.score > $1.score }

        var chosen: [RGB] = []
        let minDistance = 0.22
        for candidate in scored {
            if chosen.allSatisfy({ distance($0, candidate.color) >= minDistance }) {
                chosen.append(candidate.color)
                if chosen.count >= maxColors { break }
            }
        }

        if chosen.isEmpty {
            chosen = scored.prefix(maxColors).map(\.color)
        }

        return chosen
    }

    private static func distance(_ a: RGB, _ b: RGB) -> Double {
        let dr = a.r - b.r
        let dg = a.g - b.g
        let db = a.b - b.b
        return (dr * dr + dg * dg + db * db).squareRoot()
    }
}
#endif
