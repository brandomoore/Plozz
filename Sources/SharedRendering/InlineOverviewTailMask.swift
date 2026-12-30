#if canImport(SwiftUI)
import SwiftUI

package struct InlineOverviewTailMask: View {
    let moreWidth: CGFloat
    let lineCount: Int

    package init(moreWidth: CGFloat, lineCount: Int) {
        self.moreWidth = moreWidth
        self.lineCount = lineCount
    }

    package var body: some View {
        GeometryReader { geometry in
            let lineHeight = geometry.size.height / CGFloat(max(lineCount, 1))
            VStack(spacing: 0) {
                Rectangle().fill(.white)
                    .frame(height: max(0, geometry.size.height - lineHeight))
                HStack(spacing: 0) {
                    Rectangle().fill(.white)
                    LinearGradient(
                        stops: [
                            .init(color: .white, location: 0),
                            .init(color: .clear, location: min(1, 10 / max(1, moreWidth))),
                            .init(color: .clear, location: 1)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: min(moreWidth, geometry.size.width))
                }
                .frame(height: lineHeight)
            }
        }
    }
}
#endif
