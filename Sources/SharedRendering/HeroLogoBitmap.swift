import CoreGraphics
#if os(tvOS)
import CoreNetworking

private typealias ShowcaseLogoContrast = ShowcaseLogoVariant<CGImage>
#endif

/// Strip solid plates, trim transparent margins and measure surviving ink off the main actor.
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

        // Identify an opaque background plate (a deliberate solid title-card box)
        // from the border ring; `nil` means the logo is genuinely transparent and
        // nothing is stripped.
        let plate = Self.detectBackgroundPlate(data, width: width, height: height, bytesPerRow: bytesPerRow)
        // Single fused pass: strip the plate (when present) *and* measure the
        // content bounds + tone of what survives, so the full image is touched
        // exactly once instead of in two separate O(width*height) passes.
        let stats = Self.stripPlateAndMeasure(
            &data, width: width, height: height, bytesPerRow: bytesPerRow, plate: plate
        )

        // If background removal (or a fully transparent source) left essentially
        // nothing visible — e.g. a logo whose colour matched its own plate — the
        // logo is unusable. Return nil so the caller falls through to the next
        // source and ultimately the clean styled title, never a blank or boxed logo.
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
            // A boxed logo can have transparent padding. Retain its pixels, but
            // expose the box colour so channel plates can extend it seamlessly.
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

    /// Builds a CGImage from a premultiplied-RGBA byte buffer. Takes the buffer
    /// `inout` so it can be read in place — `CGContext.makeImage()` copies the
    /// pixels into the returned image, so no defensive copy of `data` is needed.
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

    /// Detects a logo shipped on a solid opaque plate (e.g. a black "title card"
    /// box behind the title) and returns its straight (un-premultiplied) RGB, or
    /// `nil` when there is no plate to strip.
    ///
    /// The colour is identified from the border ring; a plate is only reported
    /// when that ring is opaque and near-uniform, the signature of a deliberate
    /// box rather than real artwork — a genuinely transparent logo has a
    /// transparent border, so this returns `nil` for it. Reads the buffer without
    /// mutating it; the actual removal happens in `stripPlateAndMeasure`.
    private static func detectBackgroundPlate(
        _ data: [UInt8], width: Int, height: Int, bytesPerRow: Int,
        bounds: (minX: Int, minY: Int, maxX: Int, maxY: Int)? = nil
    ) -> PlateColor? {
        let bpp = 4
        let minX = bounds?.minX ?? 0, minY = bounds?.minY ?? 0
        let maxX = bounds?.maxX ?? (width - 1), maxY = bounds?.maxY ?? (height - 1)
        let sampleWidth = maxX - minX + 1, sampleHeight = maxY - minY + 1
        guard sampleWidth > 2, sampleHeight > 2 else { return nil }

        // Sample the border ring to estimate the background colour and confirm it
        // is opaque + uniform enough to be a deliberate plate rather than artwork.
        var rSum = 0, gSum = 0, bSum = 0, aSum = 0, count = 0
        func sample(_ x: Int, _ y: Int) {
            let i = y * bytesPerRow + x * bpp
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
        guard count > 0 else { return nil }

        let avgA = aSum / count
        // A transparent or semi-transparent border means there is no solid plate.
        guard avgA > 250 else { return nil }
        let avgAf = Double(avgA) / 255.0
        // Un-premultiply the averaged border colour to its true RGB.
        let bgR = Double(rSum) / Double(count) / avgAf
        let bgG = Double(gSum) / Double(count) / avgAf
        let bgB = Double(bSum) / Double(count) / avgAf

        // Reject non-uniform borders (real artwork) by checking spread against the
        // mean: if any sampled border pixel is far from the average, bail out.
        var maxDev = 0.0
        var outliers = 0
        func dev(_ x: Int, _ y: Int) {
            let i = y * bytesPerRow + x * bpp
            let a = Double(data[i + 3]) / 255.0
            guard a > 0 else { maxDev = .greatestFiniteMagnitude; return }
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
        // Tolerance for "the border is one flat colour". Loose enough to absorb
        // JPEG noise, tight enough to spare gradient/photographic backgrounds.
        // A few compression artifacts on an otherwise flat brand-colour edge
        // should not leave a smaller coloured box inside the channel plate.
        let chromatic = max(bgR, bgG, bgB) - min(bgR, bgG, bgB) > 48
        guard maxDev <= 26 || (maxDev.isFinite && maxDev < 100 && chromatic && outliers * 50 <= count) else { return nil }

        return PlateColor(red: bgR, green: bgG, blue: bgB)
    }

    /// Single fused full-image pass that both strips an opaque background `plate`
    /// (when one was detected) *and* measures the surviving content's bounding
    /// box, alpha-weighted luminance and mean colour. Folding removal and
    /// measurement into one loop halves the per-pixel work versus running them
    /// separately, while producing byte-for-byte identical output.
    ///
    /// Removal is a *global* soft chroma-key, not a border flood-fill: every pixel
    /// near the plate colour is cleared, with a graded edge so anti-aliased
    /// borders feather cleanly. Going global is what clears the colour trapped
    /// *inside* enclosed letter shapes (the counters of B, O, D, P, R…), which a
    /// border-connected flood-fill leaves behind as ugly solid blobs. It is safe
    /// because the plate colour and the logo's bright/coloured letters are far
    /// apart in colour space, so the letters survive intact. Measurement reads the
    /// post-removal alpha so stripped pixels and transparent margins are excluded
    /// from the tone. Operates in place on a premultiplied RGBA buffer.
    private static func stripPlateAndMeasure(
        _ data: inout [UInt8], width: Int, height: Int, bytesPerRow: Int, plate: PlateColor?
    ) -> LogoStats {
        let bpp = 4
        // `innerTol` is the squared colour distance from the plate colour treated
        // as pure background (fully transparent); `outerTol` is where a pixel
        // becomes fully opaque logo. Between them the alpha is graded.
        let innerTol = 45.0 * 45.0
        let outerTol = 120.0 * 120.0

        var stats = LogoStats()
        for y in 0..<height {
            let rowStart = y * bytesPerRow
            for x in 0..<width {
                let i = rowStart + x * bpp

                // Strip the plate first (if any) so the measurement below reads the
                // post-removal alpha.
                if let plate {
                    let oldA = Double(data[i + 3]) / 255.0
                    if oldA > 0 {
                        // Un-premultiply to straight RGB to compare against the plate.
                        let r = Double(data[i]) / 255.0 / oldA * 255.0
                        let g = Double(data[i + 1]) / 255.0 / oldA * 255.0
                        let b = Double(data[i + 2]) / 255.0 / oldA * 255.0
                        let dr = r - plate.red, dg = g - plate.green, db = b - plate.blue
                        let distSq = dr * dr + dg * dg + db * db
                        if distSq <= innerTol {
                            // Pure background: fully transparent.
                            data[i] = 0; data[i + 1] = 0; data[i + 2] = 0; data[i + 3] = 0
                        } else if distSq <= outerTol {
                            // Anti-aliased edge: feather alpha toward 0.
                            let t = (distSq - innerTol) / (outerTol - innerTol)
                            let outA = max(0.0, min(1.0, t)) * oldA
                            // Re-premultiply the original straight RGB by the new alpha.
                            data[i] = UInt8(max(0, min(255, r / 255.0 * outA * 255.0)))
                            data[i + 1] = UInt8(max(0, min(255, g / 255.0 * outA * 255.0)))
                            data[i + 2] = UInt8(max(0, min(255, b / 255.0 * outA * 255.0)))
                            data[i + 3] = UInt8(max(0, min(255, outA * 255.0)))
                        }
                        // else: logo body, leave untouched.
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

/// Straight (un-premultiplied) RGB of a detected solid background plate, 0…255
/// per channel.
private struct PlateColor {
    let red: Double
    let green: Double
    let blue: Double
}

/// Accumulated content bounds + alpha-weighted tone produced by the fused
/// strip/measure pass. `weight` is the summed alpha of measured pixels (the
/// alpha-weighted opaque area).
private struct LogoStats {
    var ink = LogoInk()
    #if os(tvOS)
    var darkWeight = 0.0
    var darkColorSum = SIMD3<Double>(repeating: 0)
    #endif
}
