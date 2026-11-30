#if os(iOS)
import CoreModels
import CoreUI
import SwiftUI

/// Season navigation above the episode rail: tabs while every season fits the
/// page, and a compact menu once some would sit off screen.
struct PlozziOSSeasonPicker: View {
    let seasons: [MediaItem]
    let selection: String?
    let horizontalInset: CGFloat
    let onSelect: (MediaItem) -> Void

    var body: some View {
        if seasons.count > 1 {
            ViewThatFits(in: .horizontal) {
                tabsFootprint
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay { tabs }
                menu
                    .padding(.horizontal, horizontalInset)
            }
        } else {
            // One season never needs a menu, however long its name.
            tabs
        }
    }

    private var tabs: some View {
        PlozzContentTabs(
            options: seasons, id: \.id, selection: selection,
            horizontalInset: horizontalInset,
            title: { Text(verbatim: $0.title) },
            tabIdentifier: { "season-\($0.id)" },
            onSelect: onSelect
        )
        .accessibilityLabel("Season")
        .accessibilityIdentifier("series-season-tabs")
    }

    /// The tabs' full width with every label at its selected weight, so choosing
    /// another season can't move the row between tabs and a menu.
    private var tabsFootprint: some View {
        HStack(spacing: PlozzContentTabsLayout.spacing) {
            ForEach(seasons) { season in
                Text(verbatim: season.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minHeight: PlozzContentTabsLayout.minimumLabelHeight)
                    .padding(.horizontal, PlozzSeasonTabStyle.horizontalPadding)
                    .padding(.vertical, PlozzSeasonTabStyle.verticalPadding)
            }
        }
        .padding(.horizontal, horizontalInset)
        .padding(.vertical, PlozzContentTabsLayout.verticalInset)
        .hidden()
        .accessibilityHidden(true)
    }

    private var menu: some View {
        Menu {
            // Toggles rather than a Picker: choosing the season already on screen
            // must still reach `onSelect`, as tapping its tab does, so an explicit
            // choice survives a return refresh.
            ForEach(seasons) { season in
                Toggle(isOn: Binding(
                    get: { season.id == selection },
                    set: { _ in onSelect(season) }
                )) {
                    Text(verbatim: season.title)
                }
            }
        } label: {
            PlozziOSSeasonMenuLabel(title: currentTitle)
        }
        // Keep the server's season order when the menu opens upward.
        .menuOrder(.fixed)
        .accessibilityLabel("Season")
        .accessibilityValue(currentTitle)
        .accessibilityIdentifier("series-season-menu")
    }

    private var currentTitle: Text {
        guard let season = seasons.first(where: { $0.id == selection }) else {
            return Text("Season")
        }
        return Text(verbatim: season.title)
    }
}

private struct PlozziOSSeasonMenuLabel: View {
    @Environment(\.themePalette) private var palette
    let title: Text

    var body: some View {
        HStack(spacing: 6) {
            title
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Image(systemName: "chevron.up.chevron.down")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)
        }
        .foregroundStyle(palette.primaryText)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
#endif
