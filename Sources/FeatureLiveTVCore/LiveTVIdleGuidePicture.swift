import Accelerate
import CoreGraphics
import CoreModels
import Foundation

public enum LiveTVIdleGuidePicture {
    public enum Tone: Sendable {
        case black
        case dark

        var base: Float { self == .black ? 0 : 0.5 }
        var glow: Float { self == .black ? 0.3 : 0.38 }
    }

    public static let width = 1920, height = 1080
    static let gridWidth = 120, gridHeight = 68

    public static func image(_ wallpaper: LiveTVGuideWallpaper, _ tone: Tone) -> CGImage? {
        var grid = [Float](repeating: 1, count: gridWidth * gridHeight * 4)
        let scene = Scene(wallpaper, tone)
        for row in 0..<gridHeight {
            for column in 0..<gridWidth {
                let color = color(atX: (Float(column) + 0.5) / Float(gridWidth), y: (Float(row) + 0.5) / Float(gridHeight), scene)
                let index = (row * gridWidth + column) * 4
                for channel in 0..<3 { grid[index + channel] = color[channel] }
            }
        }
        var wide = vImage_Buffer(), pixels = vImage_Buffer()
        guard vImageBuffer_Init(&wide, vImagePixelCount(height), vImagePixelCount(width), 128, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              let wideData = wide.data else { return nil }
        defer { free(wideData) }
        guard vImageBuffer_Init(&pixels, wide.height, wide.width, 32, vImage_Flags(kvImageNoFlags)) == kvImageNoError,
              let pixelData = pixels.data else { return nil }
        defer { free(pixelData) }
        let isDrawn = grid.withUnsafeMutableBytes { bytes in
            var source = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(gridHeight), width: vImagePixelCount(gridWidth),
                                       rowBytes: gridWidth * 16)
            return vImageScale_ARGBFFFF(&source, &wide, nil, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        }
        let most: [Float] = [1, 1, 1, 1], least: [Float] = [0, 0, 0, 0], order: [UInt8] = [0, 1, 2, 3]
        guard isDrawn, vImageConvert_ARGBFFFFtoARGB8888_dithered(
            &wide, &pixels, most, least, Int32(kvImageConvert_DitherOrderedReproducible | kvImageConvert_OrderedUniformBlue), order,
            vImage_Flags(kvImageNoFlags)) == kvImageNoError,
            let provider = CGDataProvider(data: Data(bytes: pixelData, count: pixels.rowBytes * height) as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pixels.rowBytes, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent)
    }

    static func exactColor(_ wallpaper: LiveTVGuideWallpaper, _ tone: Tone, x: Int, y: Int) -> SIMD3<Float> {
        color(atX: (Float(x) + 0.5) / Float(width), y: (Float(y) + 0.5) / Float(height), Scene(wallpaper, tone))
    }

    private struct Glow {
        var color: SIMD3<Float>
        var center: SIMD2<Float>
        var radius: SIMD2<Float>

        init(_ red: Float, _ green: Float, _ blue: Float, _ strength: Float, at center: SIMD2<Float>, _ radius: SIMD2<Float>) {
            color = SIMD3(red, green, blue) / 255 * strength
            self.center = center
            self.radius = radius
        }
    }

    private struct Scene {
        var base: SIMD3<Float>
        var glows: [Glow]

        init(_ wallpaper: LiveTVGuideWallpaper, _ tone: Tone) {
            let level: SIMD3<Float>
            switch wallpaper {
            case .aurora:
                level = [5, 9, 13]
                glows = [
                    Glow(16, 142, 128, 0.24, at: [0.02, 0.88], [0.46, 0.54]),
                    Glow(72, 62, 172, 0.2, at: [0.94, 0.06], [0.44, 0.52]),
                    Glow(0, 122, 178, 0.15, at: [0.56, 0.54], [0.44, 0.44]),
                    Glow(46, 204, 184, 0.148, at: [0.025, 0.62], [0.2, 0.3]),
                    Glow(92, 86, 208, 0.123, at: [0.8, 0.36], [0.28, 0.24]),
                    Glow(48, 190, 242, 0.139, at: [0.975, 0.52], [0.19, 0.28])
                ]
            case .tide:
                level = [4, 9, 15]
                glows = [
                    Glow(0, 148, 208, 0.24, at: [0.92, 0.08], [0.46, 0.54]),
                    Glow(0, 98, 162, 0.24, at: [0.04, 0.94], [0.5, 0.5]),
                    Glow(68, 196, 248, 0.06, at: [0.7, 0.34], [0.34, 0.36]),
                    Glow(48, 192, 245, 0.164, at: [0.975, 0.48], [0.2, 0.3]),
                    Glow(0, 164, 220, 0.148, at: [0.62, 0.35], [0.28, 0.22]),
                    Glow(72, 198, 248, 0.115, at: [0.025, 0.74], [0.19, 0.28])
                ]
            case .lagoon:
                level = [4, 10, 12]
                glows = [
                    Glow(18, 148, 124, 0.22, at: [0.64, 0.02], [0.5, 0.48]),
                    Glow(0, 124, 180, 0.22, at: [1, 0.62], [0.44, 0.54]),
                    Glow(8, 92, 124, 0.2, at: [0, 0.82], [0.46, 0.5]),
                    Glow(46, 202, 158, 0.131, at: [0.7, 0.35], [0.28, 0.22]),
                    Glow(0, 164, 220, 0.148, at: [0.975, 0.64], [0.2, 0.3]),
                    Glow(40, 198, 210, 0.131, at: [0.025, 0.56], [0.19, 0.28])
                ]
            case .twilight:
                level = [7, 7, 15]
                glows = [
                    Glow(168, 68, 138, 0.18, at: [0.96, 0.08], [0.4, 0.5]),
                    Glow(60, 68, 198, 0.24, at: [0.62, 0.14], [0.46, 0.52]),
                    Glow(0, 124, 182, 0.2, at: [0.08, 0.92], [0.5, 0.5]),
                    Glow(216, 98, 162, 0.131, at: [0.975, 0.44], [0.2, 0.28]),
                    Glow(86, 94, 216, 0.131, at: [0.66, 0.35], [0.28, 0.24]),
                    Glow(0, 164, 220, 0.148, at: [0.025, 0.68], [0.2, 0.3])
                ]
            case .horizon:
                level = [5, 8, 14]
                glows = [
                    Glow(0, 142, 198, 0.24, at: [0.58, 1.06], [0.74, 0.54]),
                    Glow(36, 68, 184, 0.22, at: [0.02, 0.82], [0.44, 0.52]),
                    Glow(40, 118, 210, 0.12, at: [0.98, 0.12], [0.42, 0.44]),
                    Glow(32, 184, 240, 0.148, at: [0.34, 0.96], [0.3, 0.2]),
                    Glow(52, 102, 216, 0.131, at: [0.025, 0.62], [0.2, 0.3]),
                    Glow(0, 164, 220, 0.148, at: [0.8, 0.96], [0.28, 0.2]),
                    Glow(56, 178, 238, 0.148, at: [0.88, 0.36], [0.26, 0.22])
                ]
            case .mist:
                level = [6, 9, 13]
                glows = [
                    Glow(56, 118, 164, 0.2, at: [0.9, 0.06], [0.48, 0.54]),
                    Glow(28, 86, 134, 0.2, at: [0.06, 0.9], [0.5, 0.5]),
                    Glow(0, 164, 220, 0.07, at: [0.56, 0.58], [0.42, 0.4]),
                    Glow(88, 184, 232, 0.123, at: [0.82, 0.35], [0.26, 0.22]),
                    Glow(52, 148, 202, 0.139, at: [0.025, 0.64], [0.2, 0.3]),
                    Glow(48, 182, 235, 0.123, at: [0.975, 0.56], [0.19, 0.28])
                ]
            }
            base = level * tone.base / 255
            for index in glows.indices { glows[index].color *= tone.glow }
        }
    }

    private static func color(atX x: Float, y: Float, _ scene: Scene) -> SIMD3<Float> {
        var color = scene.base
        for glow in scene.glows {
            let offset = (SIMD2(x, y) - glow.center) / glow.radius
            color += glow.color * exp(-(offset * offset).sum())
        }
        return color.clamped(lowerBound: .zero, upperBound: .one)
    }
}
