#if canImport(SwiftUI)
import CoreModels
import SwiftUI

package struct HomeLiveTVCardContent<Logo: View>: View {
    let channel: HomeLiveTVChannel
    let width: CGFloat
    let height: CGFloat
    let isPoster: Bool
    let logo: (CGSize) -> Logo
    @Environment(\.themePalette) private var palette

    package init(channel: HomeLiveTVChannel, width: CGFloat, height: CGFloat, isPoster: Bool,
                 @ViewBuilder logo: @escaping (CGSize) -> Logo) {
        self.channel = channel
        self.width = width
        self.height = height
        self.isPoster = isPoster
        self.logo = logo
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: width * 0.025) {
            HStack {
                Label("Live", systemImage: "antenna.radiowaves.left.and.right")
                Spacer(minLength: 0)
                if channel.number > 0 {
                    Text(verbatim: channel.displayNumber).monospacedDigit().lineLimit(1)
                }
            }
            .font(.caption.weight(.semibold))
            let layout = isPoster ? AnyLayout(VStackLayout(alignment: .leading, spacing: width * 0.06))
                : AnyLayout(HStackLayout(spacing: width * 0.04))
            layout {
                logo(CGSize(width: width * (isPoster ? 0.76 : 0.30), height: width * (isPoster ? 0.60 : 0.24)))
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: channel.name).font(.headline).lineLimit(2)
                    Text(verbatim: channel.sourceName).font(.caption).lineLimit(1)
                        .foregroundStyle(palette.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
        }
        .padding(width * 0.055)
        .frame(width: width, height: height, alignment: .leading)
        .foregroundStyle(palette.primaryText)
    }
}
#endif
