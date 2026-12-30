public enum WatchlistNavigationPolicy {
    public static func resolvedSelection<Destination: Equatable>(
        _ selection: Destination,
        watchlist: Destination,
        home: Destination,
        showsWatchlist: Bool
    ) -> Destination {
        selection == watchlist && !showsWatchlist ? home : selection
    }
}

#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

struct CompactNavigationPicker: View {
    @Binding var selection: NavigationStyle
    @Environment(\.themePalette) private var palette

    private let swatchHeight: CGFloat = 210

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            ForEach(NavigationStyle.allCases) { style in
                PreviewCard(
                    title: style.displayName,
                    detail: style.detail,
                    isSelected: selection == style,
                    accent: palette.accent,
                    compact: true,
                    swatchHeight: swatchHeight,
                    action: { selection = style }
                ) {
                    NavigationStyleSwatch(
                        style: style,
                        cornerRadius: PlozzTheme.Metrics.Radius.content
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
