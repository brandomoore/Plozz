import CoreGraphics
#if os(tvOS)
import CoreNetworking

private typealias ShowcaseLogoContrast = ShowcaseLogoVariant<CGImage>
#endif

package struct HeroLogoBitmap: Sendable {
    package let image: CGImage
    package let tone: ResolvedLogoTone
    #if os(tvOS)
    package var showcaseContrast: ShowcaseLogoVariant<CGImage>?
    #endif

    package static func prepare(_ cg: CGImage) -> Self? {
        let width = cg.width
        let height = cg.height
        guard width > 0, height > 0, width <= 8_000_000 / height else { return nil }

        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var data = [UInt8](repeating: 0, count: width * height * bytesPerPixel)
        let success = data.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { return nil }

        let plate = Self.detectBackgroundPlate(data, width: width, height: height, bytesPerRow: bytesPerRow)
        let stats = Self.stripPlateAndMeasure(
            &data, width: width, height: height, bytesPerRow: bytesPerRow, plate: plate
        )

        let ink = stats.ink
        guard let tone = ink.tone else { return nil }
        let weight = ink.weight
        let luminance = tone.luminance, coverage = tone.coverage, brightInk = tone.brightInk
        let meanR = tone.red, meanG = tone.green, meanB = tone.blue
        let colorVariance = max(0, ink.squaredColorSum / weight - meanR * meanR - meanG * meanG - meanB * meanB)
        var originalPlate = plate
        if originalPlate == nil,
           colorVariance > 0.001,
           let insetPlate = Self.detectBackgroundPlate(
               data, width: width, height: height, bytesPerRow: bytesPerRow,
               bounds: (ink.minX, ink.minY, ink.maxX, ink.maxY)
           ) {
            originalPlate = insetPlate
        }
        let backgroundPlate = originalPlate.map {
            let r = $0.red / 255, g = $0.green / 255, b = $0.blue / 255
            return HeroBackgroundSample(
                red: r, green: g, blue: b, luminance: 0.2126 * r + 0.7152 * g + 0.0722 * b
            )
        }
        guard let processedFull = Self.makeImage(&data, width: width, height: height, bytesPerRow: bytesPerRow) else {
            return nil
        }
        let cropRect = CGRect(x: ink.minX, y: ink.minY, width: ink.maxX - ink.minX + 1, height: ink.maxY - ink.minY + 1)
        #if os(tvOS)
        var showcaseContrast: ShowcaseLogoContrast?
        if backgroundPlate == nil, coverage < 0.98, !tone.isMonochrome,
           brightInk < 0.35, stats.darkWeight >= weight * 0.20 {
            var liftedDarkSum = SIMD3<Double>(repeating: 0)
            for y in ink.minY...ink.maxY {
                guard !Task.isCancelled else { return nil }
                for x in ink.minX...ink.maxX {
                    let i = y * bytesPerRow + x * 4
                    let alpha = Double(data[i + 3])
                    guard alpha > 0 else { continue }
                    let original = SIMD3(Double(data[i]), Double(data[i + 1]), Double(data[i + 2])) / alpha
                    let lifted = ShowcaseLogoContrast.lifted(original)
                    if alpha > 10, ShowcaseLogoContrast.isDarkInk(original) {
                        liftedDarkSum += lifted * (alpha / 255)
                    }
                    for channel in 0..<3 {
                        data[i + channel] = UInt8(clamping: Int((lifted[channel] * alpha).rounded()))
                    }
                }
            }
            if let full = Self.makeImage(&data, width: width, height: height, bytesPerRow: bytesPerRow),
               let lifted = full.cropping(to: cropRect) {
                showcaseContrast = ShowcaseLogoContrast(
                    image: lifted,
                    originalDarkInk: stats.darkColorSum / stats.darkWeight,
                    liftedDarkInk: liftedDarkSum / stats.darkWeight
                )
            } else {
                PlozzLog.networking.error("Could not prepare Showcase logo contrast variant")
            }
        }
        #endif
        let image = processedFull.cropping(to: cropRect) ?? processedFull
        let measured = ResolvedLogoTone(luminance: luminance, coverage: coverage, red: meanR, green: meanG,
                                        blue: meanB, brightInk: brightInk, backgroundPlate: backgroundPlate)
        #if os(tvOS)
        return HeroLogoBitmap(image: image, tone: measured, showcaseContrast: showcaseContrast)
        #else
        return HeroLogoBitmap(image: image, tone: measured)
        #endif
    }

    private static func makeImage(_ data: inout [UInt8], width: Int, height: Int, bytesPerRow: Int) -> CGImage? {
        return data.withUnsafeMutableBytes { raw -> CGImage? in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return ctx.makeImage()
        }
    }

    private static func detectBackgroundPlate(
        _ data: [UInt8], width: Int, height: Int, bytesPerRow: Int,
        bounds: (minX: Int, minY: Int, maxX: Int, maxY: Int)? = nil
    ) -> PlateColor? {
        let bpp = 4
        let minX = bounds?.minX ?? 0, minY = bounds?.minY ?? 0
        let maxX = bounds?.maxX ?? (width - 1), maxY = bounds?.maxY ?? (height - 1)
        let sampleWidth = maxX - minX + 1, sampleHeight = maxY - minY + 1
        guard sampleWidth > 2, sampleHeight > 2 else { return nil }

        var rSum = 0, gSum = 0, bSum = 0, aSum = 0, count = 0, ringCount = 0
        func sample(_ x: Int, _ y: Int) {
            let i = y * bytesPerRow + x * bpp
            ringCount += 1
            guard data[i + 3] > 0 else { return }
            rSum += Int(data[i]); gSum += Int(data[i + 1]); bSum += Int(data[i + 2]); aSum += Int(data[i + 3])
            count += 1
        }
        for x in stride(from: minX, through: maxX, by: max(1, sampleWidth / 64)) {
            sample(x, minY)
            sample(x, maxY)
        }
        for y in stride(from: minY, through: maxY, by: max(1, sampleHeight / 64)) {
            sample(minX, y)
            sample(maxX, y)
        }
        guard count > 0, count * 10 >= ringCount * 9 else { return nil }

        let avgA = aSum / count
        guard avgA > 250 else { return nil }
        let avgAf = Double(avgA) / 255.0
        let bgR = Double(rSum) / Double(count) / avgAf
        let bgG = Double(gSum) / Double(count) / avgAf
        let bgB = Double(bSum) / Double(count) / avgAf

        var maxDev = 0.0
        var outliers = 0
        func dev(_ x: Int, _ y: Int) {
            let i = y * bytesPerRow + x * bpp
            let a = Double(data[i + 3]) / 255.0
            guard a > 0 else { return }
            let r = Double(data[i]) / 255.0 / a * 255.0
            let g = Double(data[i + 1]) / 255.0 / a * 255.0
            let b = Double(data[i + 2]) / 255.0 / a * 255.0
            let d = max(abs(r - bgR), max(abs(g - bgG), abs(b - bgB)))
            if d > 26 { outliers += 1 }
            if d > maxDev { maxDev = d }
        }
        for x in stride(from: minX, through: maxX, by: max(1, sampleWidth / 64)) {
            dev(x, minY); dev(x, maxY)
        }
        for y in stride(from: minY, through: maxY, by: max(1, sampleHeight / 64)) {
            dev(minX, y); dev(maxX, y)
        }
        let chromatic = max(bgR, bgG, bgB) - min(bgR, bgG, bgB) > 48
        guard maxDev <= 26 || (maxDev.isFinite && maxDev < 100 && chromatic && outliers * 50 <= count) else { return nil }

        return PlateColor(red: bgR, green: bgG, blue: bgB)
    }

    /// A flood fill from the border misses the background trapped inside closed letters such as
    /// O and B.
    private static func stripPlateAndMeasure(
        _ data: inout [UInt8], width: Int, height: Int, bytesPerRow: Int, plate: PlateColor?
    ) -> LogoStats {
        let bpp = 4
        let innerTol = 45.0 * 45.0
        let outerTol = 120.0 * 120.0

        var stats = LogoStats()
        for y in 0..<height {
            let rowStart = y * bytesPerRow
            for x in 0..<width {
                let i = rowStart + x * bpp

                if let plate {
                    let oldA = Double(data[i + 3]) / 255.0
                    if oldA > 0 {
                        let r = Double(data[i]) / 255.0 / oldA * 255.0
                        let g = Double(data[i + 1]) / 255.0 / oldA * 255.0
                        let b = Double(data[i + 2]) / 255.0 / oldA * 255.0
                        let dr = r - plate.red, dg = g - plate.green, db = b - plate.blue
                        let distSq = dr * dr + dg * dg + db * db
                        if distSq <= innerTol {
                            data[i] = 0; data[i + 1] = 0; data[i + 2] = 0; data[i + 3] = 0
                        } else if distSq <= outerTol {
                            let t = (distSq - innerTol) / (outerTol - innerTol)
                            let outA = max(0.0, min(1.0, t)) * oldA
                            data[i] = UInt8(max(0, min(255, r / 255.0 * outA * 255.0)))
                            data[i + 1] = UInt8(max(0, min(255, g / 255.0 * outA * 255.0)))
                            data[i + 2] = UInt8(max(0, min(255, b / 255.0 * outA * 255.0)))
                            data[i + 3] = UInt8(max(0, min(255, outA * 255.0)))
                        }
                    }
                }

                #if os(tvOS)
                if let rgb = stats.ink.measure(data, at: i, x: x, y: y), ShowcaseLogoContrast.isDarkInk(rgb) {
                    let af = Double(data[i + 3]) / 255.0
                    stats.darkWeight += af
                    stats.darkColorSum += rgb * af
                }
                #else
                stats.ink.measure(data, at: i, x: x, y: y)
                #endif
            }
        }
        return stats
    }
}

private struct PlateColor {
    let red: Double
    let green: Double
    let blue: Double
}

private struct LogoStats {
    var ink = LogoInk()
    #if os(tvOS)
    var darkWeight = 0.0
    var darkColorSum = SIMD3<Double>(repeating: 0)
    #endif
}
