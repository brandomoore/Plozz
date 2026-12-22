#if canImport(SwiftUI)
import SwiftUI
import CoreModels
#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import Metal
#endif

@MainActor
package enum ThemeMesh {
    #if os(macOS)
    // On Sequoia a virtual GPU can exist without a usable Metal shader target.
    // RenderBox aborts instead of reporting a failed draw on those devices.
    package static let supportsMesh: Bool = {
        if #available(macOS 26, *) { return true }
        return MTLCreateSystemDefaultDevice()?.supportsFamily(.mac2) == true
    }()

    @ViewBuilder
    package static func mesh(colors: [Color], points: [SIMD2<Float>] = ThemeMesh.points) -> some View {
        if supportsMesh {
            MeshGradient(width: 3, height: 3, points: points, colors: colors, smoothsColors: true)
        } else {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
    #else
    static let supportsMesh = true

    package static func mesh(colors: [Color], points: [SIMD2<Float>] = ThemeMesh.points) -> MeshGradient {
        MeshGradient(width: 3, height: 3, points: points, colors: colors, smoothsColors: true)
    }
    #endif

    nonisolated package static let points: [SIMD2<Float>] = [
        [0, 0], [0.5, 0], [1, 0],
        [0, 0.5], [0.58, 0.55], [1, 0.45],
        [0, 1], [0.45, 1], [1, 1]
    ]

    private static let dark: [(Double, Double, Double)] = [
        (0.196, 0.227, 0.251), (0.188, 0.208, 0.235), (0.212, 0.208, 0.220),
        (0.192, 0.216, 0.231), (0.165, 0.163, 0.165), (0.190, 0.182, 0.176),
        (0.165, 0.149, 0.114), (0.129, 0.129, 0.118), (0.149, 0.165, 0.149)
    ]
    private static let light: [(Double, Double, Double)] = [
        (0.86, 0.89, 0.93), (0.88, 0.90, 0.93), (0.91, 0.90, 0.91),
        (0.88, 0.90, 0.92), (0.93, 0.93, 0.93), (0.92, 0.91, 0.90),
        (0.91, 0.89, 0.84), (0.94, 0.94, 0.92), (0.89, 0.92, 0.89)
    ]
    private static let tintSlots = [0, 0, 1, 0, 1, 1, 2, 2, 3]

    package static func meshColors(tint: [Color]?, palette: ThemePalette, tintSaturation: Double = 1) -> [Color] {
        let stock = palette.isLight ? light : dark
        let brightnessScale = (palette.isLight ? 1.0 : (palette == .pureBlack ? 0.32 : 0.88))
            * palette.backgroundGradientIntensity
        return stock.indices.map { index in
            let stop = stock[index]
            let fallback = Color(
                red: stop.0 * brightnessScale, green: stop.1 * brightnessScale, blue: stop.2 * brightnessScale
            )
            guard let tint, !tint.isEmpty else { return fallback }
            #if canImport(UIKit)
            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
            guard UIColor(tint[tintSlots[index] % tint.count])
                .getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else {
                return fallback
            }
            let value = max(stop.0, stop.1, stop.2)
            return Color(
                hue: Double(hue),
                saturation: (palette.isLight ? Double(min(saturation, 0.6)) * 0.3 : Double(min(saturation, 0.75)) * 0.8)
                    * tintSaturation,
                brightness: palette.isLight ? value : min(value * 1.25, 0.36) * brightnessScale
            )
            #else
            return fallback
            #endif
        }
    }
}
#endif
