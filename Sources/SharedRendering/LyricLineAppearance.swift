// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
import SwiftUI

package struct LyricLineAppearance {
    package let opacity: Double
    package let blur: CGFloat
    package let scale: CGFloat

    package init(index: Int, active: Int?) {
        let distance = active.map { abs(index - $0) }
        switch distance {
        case nil: opacity = 0.8
        case 0: opacity = 1
        case 1: opacity = 0.4
        case 2: opacity = 0.28
        default: opacity = 0.2
        }
        blur = min(3.5, CGFloat(max(0, (distance ?? 0) - 1)) * 1.1)
        scale = distance == 0 ? 1 : 0.97
    }

    package static let advance = Animation.spring(response: 0.55, dampingFraction: 0.86)
}
