// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import Foundation

public enum PlayerArtworkPalette {

    // MARK: Tuning

    public enum Tuning {
        public static let sampleDim = 48
        public static let maxColors = 5
        public static let minSeparation: Double = 0.22
        public static let vibrancyBase: Double = 0.35
        public static let vibrancyGain: Double = 1.4
        public static let coverageExponent: Double = 0.65
        public static let luminanceFalloff: Double = 1.5
        public static let luminanceFloor: Double = 0.18

        public static let saturationBoost: Double = 1.1
        public static let minBrightness: Double = 0.14
        public static let maxBrightness: Double = 0.58
        public static let dominantCohesion: Double = 0.45
    }

    // MARK: Output

    public struct Tone: Sendable, Equatable, Codable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(red: Double, green: Double, blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }
    }

    public struct Tones: Sendable, Equatable, Codable {
        public var top: Tone
        public var middle: Tone
        public var bottom: Tone
    }

    // MARK: Extraction

    public static func tones(rgba pixels: [UInt8], width: Int, height: Int) -> Tones? {
        guard width > 0, height > 0, pixels.count >= width * height * 4 else { return nil }
        let palette = prominent(rgba: pixels, width: width, height: height)
        guard let dominant = palette.first else { return nil }

        func accent(_ index: Int) -> RGB {
            let base = index < palette.count ? palette[index] : dominant
            return blend(base, toward: dominant, amount: Tuning.dominantCohesion)
        }

        return Tones(
            top: backdropAdjusted(accent(1)),
            middle: backdropAdjusted(dominant),
            bottom: backdropAdjusted(accent(2))
        )
    }

    // MARK: - Internals

    struct RGB { var r: Double; var g: Double; var b: Double }

    static func prominent(rgba pixels: [UInt8], width: Int, height: Int) -> [RGB] {
        struct Bucket { var count = 0.0; var r = 0.0; var g = 0.0; var b = 0.0 }
        var buckets: [Int: Bucket] = [:]
        buckets.reserveCapacity(512)

        var index = 0
        let total = width * height * 4
        while index < total {
            if pixels[index + 3] > 24 {
                let r = Int(pixels[index]), g = Int(pixels[index + 1]), b = Int(pixels[index + 2])
                let key = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
                var bucket = buckets[key] ?? Bucket()
                bucket.count += 1
                bucket.r += Double(r) / 255
                bucket.g += Double(g) / 255
                bucket.b += Double(b) / 255
                buckets[key] = bucket
            }
            index += 4
        }
        guard !buckets.isEmpty else { return [] }

        let scored: [(colour: RGB, score: Double)] = buckets.values.map { bucket in
            let n = bucket.count
            let colour = RGB(r: bucket.r / n, g: bucket.g / n, b: bucket.b / n)
            let maxC = max(colour.r, colour.g, colour.b)
            let minC = min(colour.r, colour.g, colour.b)
            let saturation = maxC <= 0 ? 0 : (maxC - minC) / maxC
            let luminance = 0.299 * colour.r + 0.587 * colour.g + 0.114 * colour.b
            let luminanceWeight = 1 - pow(abs(luminance - 0.5) * 2, Tuning.luminanceFalloff)
            let vibrancy = Tuning.vibrancyBase + saturation * Tuning.vibrancyGain
            let coverage = pow(n, Tuning.coverageExponent)
            return (colour, coverage * vibrancy * max(luminanceWeight, Tuning.luminanceFloor))
        }
        .sorted { $0.score > $1.score }

        var chosen: [RGB] = []
        for candidate in scored where chosen.allSatisfy({
            distance($0, candidate.colour) >= Tuning.minSeparation
        }) {
            chosen.append(candidate.colour)
            if chosen.count >= Tuning.maxColors { break }
        }
        return chosen.isEmpty ? Array(scored.prefix(Tuning.maxColors).map(\.colour)) : chosen
    }

    static func distance(_ a: RGB, _ b: RGB) -> Double {
        let dr = a.r - b.r, dg = a.g - b.g, db = a.b - b.b
        return (dr * dr + dg * dg + db * db).squareRoot()
    }

    static func blend(_ from: RGB, toward: RGB, amount: Double) -> RGB {
        let f = min(max(amount, 0), 1)
        return RGB(
            r: from.r + (toward.r - from.r) * f,
            g: from.g + (toward.g - from.g) * f,
            b: from.b + (toward.b - from.b) * f
        )
    }

    static func backdropAdjusted(_ colour: RGB) -> Tone {
        var (h, s, v) = hsv(colour)
        s = min(s * Tuning.saturationBoost, 1)
        v = min(max(v, Tuning.minBrightness), Tuning.maxBrightness)
        let adjusted = rgb(h: h, s: s, v: v)
        return Tone(red: adjusted.r, green: adjusted.g, blue: adjusted.b)
    }

    static func hsv(_ colour: RGB) -> (h: Double, s: Double, v: Double) {
        let maxC = max(colour.r, colour.g, colour.b)
        let minC = min(colour.r, colour.g, colour.b)
        let delta = maxC - minC
        var hue = 0.0
        if delta > 0 {
            switch maxC {
            case colour.r: hue = ((colour.g - colour.b) / delta).truncatingRemainder(dividingBy: 6)
            case colour.g: hue = (colour.b - colour.r) / delta + 2
            default: hue = (colour.r - colour.g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }
        return (hue, maxC <= 0 ? 0 : delta / maxC, maxC)
    }

    static func rgb(h: Double, s: Double, v: Double) -> RGB {
        if s <= 0 { return RGB(r: v, g: v, b: v) }
        let sector = (h - h.rounded(.down)) * 6
        let i = Int(sector)
        let f = sector - Double(i)
        let p = v * (1 - s)
        let q = v * (1 - s * f)
        let t = v * (1 - s * (1 - f))
        switch i {
        case 0: return RGB(r: v, g: t, b: p)
        case 1: return RGB(r: q, g: v, b: p)
        case 2: return RGB(r: p, g: v, b: t)
        case 3: return RGB(r: p, g: q, b: v)
        case 4: return RGB(r: t, g: p, b: v)
        default: return RGB(r: v, g: p, b: q)
        }
    }
}

#endif
