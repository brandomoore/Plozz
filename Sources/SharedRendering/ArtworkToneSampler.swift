import CoreGraphics

/// Mean colour and luminance of the artwork behind a wordmark.
public struct HeroBackgroundSample: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double
    public let luminance: Double

    public init(red: Double, green: Double, blue: Double, luminance: Double) {
        self.red = red
        self.green = green
        self.blue = blue
        self.luminance = luminance
    }
}

/// Measurements of visible logo ink, excluding transparent margins.
public struct ResolvedLogoTone: Equatable, Sendable {
    public let luminance: Double
    /// Alpha-weighted fraction of the trimmed bounding box.
    public let coverage: Double
    public let red: Double
    public let green: Double
    public let blue: Double
    /// Share of the ink bright enough to carry its own contrast, such as a white keyline.
    public let brightInk: Double
    /// Original solid backing, including a retained box inside transparent margins.
    public let backgroundPlate: HeroBackgroundSample?

    public init(
        luminance: Double, coverage: Double, red: Double = 0, green: Double = 0,
        blue: Double = 0, brightInk: Double = 0, backgroundPlate: HeroBackgroundSample? = nil
    ) {
        self.luminance = luminance
        self.coverage = coverage
        self.red = red
        self.green = green
        self.blue = blue
        self.brightInk = brightInk
        self.backgroundPlate = backgroundPlate
    }

    package var isMonochrome: Bool {
        let chroma = max(red, green, blue) - min(red, green, blue)
        return coverage < 0.85 && chroma < 0.10 && (luminance < 0.22 || luminance > 0.85)
    }

    package func needsHeroHalo(on background: HeroBackgroundSample) -> Bool {
        abs(luminance - background.luminance) < 0.26 && perceptualDistance(to: background) < 0.40
    }

    /// Weighted ("redmean") RGB distance, from zero (identical) to about three.
    package func perceptualDistance(to background: HeroBackgroundSample) -> Double {
        let rMean = (red + background.red) / 2
        let dr = red - background.red
        let dg = green - background.green
        let db = blue - background.blue
        return ((2 + rMean) * dr * dr + 4 * dg * dg + (3 - rMean) * db * db).squareRoot()
    }
}

/// UIKit feeds the same accumulator during plate removal, without a second pixel pass.
package struct LogoInk {
    package private(set) var minX = Int.max
    package private(set) var minY = Int.max
    package private(set) var maxX = -1
    package private(set) var maxY = -1
    private var lumaSum = 0.0
    private var rSum = 0.0
    private var gSum = 0.0
    private var bSum = 0.0
    private var brightWeight = 0.0
    package private(set) var squaredColorSum = 0.0
    package private(set) var weight = 0.0

    package init() {}

    /// Input is premultiplied RGBA. Ignore near-transparent pixels when trimming.
    @discardableResult
    package mutating func measure(_ data: [UInt8], at i: Int, x: Int, y: Int) -> SIMD3<Double>? {
        let a = data[i + 3]
        guard a > 10 else { return nil }
        minX = min(minX, x)
        maxX = max(maxX, x)
        minY = min(minY, y)
        maxY = max(maxY, y)
        let af = Double(a) / 255.0
        let r = Double(data[i]) / 255.0 / af
        let g = Double(data[i + 1]) / 255.0 / af
        let b = Double(data[i + 2]) / 255.0 / af
        let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
        lumaSum += luma * af
        rSum += r * af
        gSum += g * af
        bSum += b * af
        squaredColorSum += (r * r + g * g + b * b) * af
        weight += af
        if luma > 0.72 { brightWeight += af }
        return SIMD3(r, g, b)
    }

    package var tone: ResolvedLogoTone? {
        guard weight > 0 else { return nil }
        let area = Double((maxX - minX + 1) * (maxY - minY + 1))
        return ResolvedLogoTone(luminance: lumaSum / weight, coverage: min(1, weight / area),
                                red: rSum / weight, green: gSum / weight, blue: bSum / weight,
                                brightInk: min(1, brightWeight / weight))
    }
}

/// Samples already decoded pictures. Run off the main actor and cache by image identity.
package enum ArtworkToneSampler {
    package static func logo(_ image: CGImage) -> ResolvedLogoTone? {
        guard let (buf, width, height) = thumbnail(image, width: min(180, image.width),
                                                  maximumHeight: 180) else { return nil }
        var ink = LogoInk()
        for y in 0..<height {
            for x in 0..<width {
                ink.measure(buf, at: (y * width + x) * 4, x: x, y: y)
            }
        }
        return ink.tone
    }

    package static func background(_ image: CGImage, region: CGRect) -> HeroBackgroundSample? {
        guard let (buf, width, height) = thumbnail(image, width: 100) else { return nil }
        // Row 0 is the top of the image, matching the normalized top-left region.
        let x0 = max(0, Int(region.minX * Double(width)))
        let x1 = min(width, max(x0 + 1, Int(region.maxX * Double(width))))
        let y0 = max(0, Int(region.minY * Double(height)))
        let y1 = min(height, max(y0 + 1, Int(region.maxY * Double(height))))
        guard x0 < x1, y0 < y1 else { return nil }

        var rSum = 0.0, gSum = 0.0, bSum = 0.0
        var count = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                let i = (y * width + x) * 4
                let a = Double(buf[i + 3]) / 255.0
                guard a > 0 else { continue }
                rSum += Double(buf[i]) / 255.0 / a
                gSum += Double(buf[i + 1]) / 255.0 / a
                bSum += Double(buf[i + 2]) / 255.0 / a
                count += 1
            }
        }
        guard count > 0 else { return nil }
        let n = Double(count)
        let r = rSum / n, g = gSum / n, b = bSum / n
        return HeroBackgroundSample(
            red: r, green: g, blue: b,
            luminance: 0.2126 * r + 0.7152 * g + 0.0722 * b
        )
    }

    private static func thumbnail(_ cg: CGImage, width: Int, maximumHeight: Int = .max) -> ([UInt8], Int, Int)? {
        guard cg.width > 0, cg.height > 0 else { return nil }
        let height = min(maximumHeight, max(1, Int((Double(cg.height) / Double(cg.width)) * Double(width))))
        let bytesPerRow = width * 4
        var buf = [UInt8](repeating: 0, count: bytesPerRow * height)
        let drawn = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? (buf, width, height) : nil
    }
}
