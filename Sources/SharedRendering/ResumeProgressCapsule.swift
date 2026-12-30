import SwiftUI

public struct ResumeProgressCapsule: View {
    public let progress: Double
    public let onLight: Bool
    public var width: CGFloat
    public var height: CGFloat
    public var floorsMinimumFill: Bool
    public var flexesToFitRow: Bool

    @Environment(\.plozzChromeIsFocused) private var isFocused

    public init(
        progress: Double,
        onLight: Bool,
        width: CGFloat = 150,
        height: CGFloat = 6,
        floorsMinimumFill: Bool = true,
        flexesToFitRow: Bool = false
    ) {
        self.progress = progress
        self.onLight = onLight
        self.width = width
        self.height = height
        self.floorsMinimumFill = floorsMinimumFill
        self.flexesToFitRow = flexesToFitRow
    }

    public var body: some View {
        let track = onLight
            ? Color.black.opacity(0.22)
            : PlozzMediaChrome.track(isFocused: isFocused)
        let fill = onLight
            ? Color.black.opacity(0.85)
            : PlozzMediaChrome.foreground(isFocused: isFocused)
        Capsule()
            .fill(track)
            .frame(
                minWidth: flexesToFitRow ? min(height * 2, width) : width,
                maxWidth: width
            )
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(fill)
                        .frame(width: filledWidth(in: geo.size.width), height: height)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: onLight)
    }

    private func filledWidth(in available: CGFloat) -> CGFloat {
        guard progress > 0 else { return 0 }
        let minFill = floorsMinimumFill ? height : 0
        return min(available, max(minFill, available * progress))
    }
}
