#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

struct HomeRowLayoutPicker: View {
    @Binding var selection: CollectionSection.CardStyle?
    let displayed: CollectionSection.CardStyle?
    let isShowcase: Bool
    let item: MediaItem?
    let spoilers: SpoilerSettings
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let options = CollectionSection.CardStyle.allCases.filter { !isShowcase || $0 != .featured }
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        VStack(alignment: .leading, spacing: 12) {
            Text("Layout").font(.body.weight(.medium))
                #if os(iOS)
                .padding([.top, .horizontal], MobileSettingsMetrics.rowInset - MobileSettingsMetrics.previewGridInset)
                #endif
            layout {
                ForEach(options, id: \.self) { style in
                    PreviewCard(
                        title: style.title, isSelected: style == displayed, accent: palette.accent,
                        compact: true, swatchHeight: previewHeight, titleLineLimit: nil,
                        titleSizeGroup: options.map(\.title), cornerRadius: PlozzTheme.Metrics.Radius.panel,
                        contentInset: 8, action: { if style != displayed { selection = style } }
                    ) {
                        HomeRowLayoutSwatch(style: style, item: item, spoilers: spoilers)
                    }
                    .accessibilityLabel(Text(style.title))
                    .accessibilityAddTraits(style == displayed ? .isSelected : [])
                    .accessibilityIdentifier("collection-section-layout-\(style.rawValue)")
                }
            }
        }
        .settingsPreviewRow()
    }

    private var previewHeight: CGFloat {
        #if os(tvOS)
        192
        #else
        128
        #endif
    }
}
#endif
