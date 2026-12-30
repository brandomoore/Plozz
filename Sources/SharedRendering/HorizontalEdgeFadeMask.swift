#if canImport(SwiftUI)
import SwiftUI

public struct HorizontalEdgeFadeMask: View {
    private let fadeWidth: CGFloat
    private let verticalOverhang: CGFloat
    private let leadingStrength: CGFloat
    private let trailingStrength: CGFloat
    @Environment(\.layoutDirection) private var layoutDirection

    public init(
        fadeWidth: CGFloat,
        verticalOverhang: CGFloat = 0,
        leadingStrength: CGFloat = 1,
        trailingStrength: CGFloat = 1
    ) {
        self.fadeWidth = fadeWidth
        self.verticalOverhang = verticalOverhang
        self.leadingStrength = min(max(leadingStrength, 0), 1)
        self.trailingStrength = min(max(trailingStrength, 0), 1)
    }

    public var body: some View {
        HStack(spacing: 0) {
            edgeFade(
                reversed: false,
                strength: layoutDirection == .rightToLeft ? trailingStrength : leadingStrength
            ).frame(width: fadeWidth)
            Color.black
            edgeFade(
                reversed: true,
                strength: layoutDirection == .rightToLeft ? leadingStrength : trailingStrength
            ).frame(width: fadeWidth)
        }
        .environment(\.layoutDirection, .leftToRight)
        .padding(.vertical, -verticalOverhang)
    }

    private func edgeFade(reversed: Bool, strength: CGFloat) -> some View {
        let samples = 24
        let stops = (0 ... samples).map { step -> Gradient.Stop in
            let t = Double(step) / Double(samples)
            let eased = t * t * (3 - 2 * t)
            let activeOpacity = reversed ? 1 - eased : eased
            return Gradient.Stop(
                color: .black.opacity(1 - Double(strength) * (1 - activeOpacity)),
                location: t
            )
        }
        return LinearGradient(
            stops: stops,
            startPoint: .leading,
            endPoint: .trailing
        )
    }
}
#endif
