#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

struct HomeRowStylePicker: View {
    @Binding var immersive: Bool
    var logoSize: HeroLogoSize = .default
    var textSize: HeroTextSize = .default
    @Environment(\.themePalette) private var palette
    @State private var width: CGFloat = 0

    private static let spacing: CGFloat = 16

    private var swatchHeight: CGFloat {
        guard width > 0 else { return 200 }
        let count: CGFloat = 2
        let card = (width - Self.spacing * (count - 1)) / count
        return max(0, card - PlozzTheme.Metrics.Radius.inset * 2) * 9 / 16
    }

    var body: some View {
        HStack(alignment: .top, spacing: Self.spacing) {
            ForEach([true, false], id: \.self) { option in
                PreviewCard(
                    title: option ? "Showcase" : "Classic",
                    isSelected: immersive == option,
                    accent: palette.accent,
                    compact: true,
                    swatchHeight: swatchHeight,
                    action: { immersive = option }
                ) {
                    HomeLayoutSwatch(
                        style: option ? .followsFocus : .carousel,
                        cornerRadius: PlozzTheme.Metrics.Radius.content,
                        logoSize: logoSize, textSize: textSize, rowsOnly: true
                    )
                }
                .accessibilityIdentifier(option ? "home-rows-showcase" : "home-rows-classic")
                .accessibilityAddTraits(immersive == option ? .isSelected : [])
                .settingsSearchAnchor(
                    immersive == option ? "home-layout" : "home-layout-\(option ? "showcase" : "classic")",
                    fallbackFor: option && !immersive
                        ? SettingsSearchCatalog.targets(on: .homeRowStyle).filter { $0 != "home-layout" }
                            + SettingsSearchCatalog.targets(on: .heroDiscovery)
                        : []
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

#endif
