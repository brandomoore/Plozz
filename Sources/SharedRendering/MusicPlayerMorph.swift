// Adapted from brandomoore/Mozz at 58dab0015d09a4978f2c484e072d1bc0e30f69dc.
// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
// See FeatureMusic/iOS/Mozz-NOTICE.txt.
import SwiftUI

package struct MusicPlayerMorph: Sendable {
    package static let expand = Animation.spring(response: 0.5, dampingFraction: 0.82)
    package static let collapse = Animation.spring(response: 0.5, dampingFraction: 0.8)
    package static let songChange = Animation.spring(response: 0.34, dampingFraction: 1)
    package static let panelSwap = Animation.easeInOut(duration: 0.18)

    package let progress: CGFloat

    package init(_ progress: CGFloat) {
        self.progress = min(1, max(0, progress))
    }

    package var miniOpacity: CGFloat { min(1, max(0, (0.34 - progress) / 0.24)) }
    package var bodyOpacity: CGFloat { max(0, (progress - 0.55) / 0.45) }
    package var solidBackground: CGFloat { max(0, (progress - 0.30) / 0.70) }

    // Grow upwards during the catch without moving the bottom of the dock.
    package var receiveGrow: CGFloat {
        guard progress < 0.18 else { return 0 }
        return 4 * sin(.pi * progress / 0.18)
    }

    package func interpolate(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        start + (end - start) * progress
    }
}

package enum MusicBackdropPalette {
    package static func fallbackColors(seed: String) -> [Color] {
        let hue = Double(seed.hashValue.magnitude % 360) / 360.0
        return (0..<9).map { index in
            let h = (hue + Double(index % 3) * 0.03).truncatingRemainder(dividingBy: 1)
            return Color(hue: h, saturation: 0.5, brightness: 0.42 - Double(index / 3) * 0.10)
        }
    }
}
