#if os(tvOS)
import CoreUI
import FeatureLiveTVCore
import SwiftUI

struct LiveTVCategoryTile: View {
    let name: String?
    let count: Int
    let action: () -> Void
    @ScaledMetric(relativeTo: .headline) private var height: CGFloat = 96
    private let contentAlignment: VerticalAlignment = .top

    static var searchWidth: CGFloat {
        320
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: contentAlignment, spacing: 8) {
                Group {
                    if let name { Text(verbatim: name) }
                    else { Text("All channels") }
                }
                .font(.headline)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: height, alignment: .topLeading)
            .padding(.vertical, 6)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 12))
        .tint(nil)
        .accessibilityValue(Text("\(count) channels"))
    }
}
#endif
