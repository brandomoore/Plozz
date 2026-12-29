#if os(iOS) || os(macOS)
import CoreModels
import SwiftUI

public struct SeasonPickerSetting: View {
    @Binding private var selection: SeasonPickerStyle

    public init(selection: Binding<SeasonPickerStyle>) { _selection = selection }

    public var body: some View {
        Picker("Season picker", selection: $selection) {
            ForEach(SeasonPickerStyle.allCases, id: \.self) { style in
                Text(style.title).tag(style)
            }
        }
        .pickerStyle(.menu)
    }
}

public struct SeriesSeasonPicker<Style: ButtonStyle, ContextActions: View>: View {
    private struct Choice: Identifiable {
        let id: String?
        let title: Text
    }

    private let seasons: [Choice]
    private let selection: String?
    private let style: SeasonPickerStyle
    private let horizontalInset: CGFloat
    private let tabStyle: (Bool) -> Style
    private let contextActions: (String?) -> ContextActions
    private let onSelect: (String?) -> Void

    public init(
        seasons: [MediaItem], selection: String?, hasLooseEpisodes: Bool = false,
        style: SeasonPickerStyle, horizontalInset: CGFloat, tabStyle: @escaping (Bool) -> Style,
        @ViewBuilder contextActions: @escaping (String?) -> ContextActions = { _ in EmptyView() },
        onSelect: @escaping (String?) -> Void
    ) {
        var choices = seasons.map { Choice(id: $0.id, title: Text(verbatim: $0.title)) }
        if hasLooseEpisodes { choices.append(Choice(id: nil, title: Text("Other Episodes"))) }
        self.seasons = choices
        self.selection = selection
        self.style = style
        self.horizontalInset = horizontalInset
        self.tabStyle = tabStyle
        self.contextActions = contextActions
        self.onSelect = onSelect
    }

    public var body: some View {
        switch style {
        case .tabs:
            tabs
        case .menu:
            if seasons.count == 1, let season = seasons.first {
                SeasonMenuLabel(title: season.title, showsIndicator: false)
                    .accessibilityAddTraits(.isHeader)
                    #if os(macOS)
                    .contextMenu { contextActions(season.id) }
                    #endif
                    .padding(.horizontal, horizontalInset)
            } else if !seasons.isEmpty {
                menu.padding(.horizontal, horizontalInset)
            }
        case .adaptive where seasons.count > 1:
            ViewThatFits(in: .horizontal) {
                tabsFootprint
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay { tabs }
                menu
                    .padding(.horizontal, horizontalInset)
            }
        case .adaptive:
            // One season never needs a menu, however long its name.
            tabs
        }
    }

    private var tabs: some View {
        PlozzContentTabs(
            options: seasons, id: \.id, selection: .some(selection),
            horizontalInset: horizontalInset,
            title: \.title,
            tabIdentifier: { $0.id.map { "season-\($0)" } ?? "season-loose-episodes" },
            tabStyle: tabStyle,
            contextActions: { contextActions($0.id) },
            onSelect: { onSelect($0.id) }
        )
        .accessibilityLabel("Season")
        .accessibilityIdentifier("series-season-tabs")
    }

    /// The tabs' full width with every label at its selected weight, so choosing
    /// another season can't move the row between tabs and a menu.
    private var tabsFootprint: some View {
        HStack(spacing: PlozzContentTabsLayout.spacing) {
            ForEach(seasons) { season in
                season.title
                    .font(PlozzContentTabsLayout.selectedFont)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(minHeight: PlozzContentTabsLayout.minimumLabelHeight)
                    .padding(.horizontal, PlozzContentTabsLayout.horizontalPadding)
                    .padding(.vertical, PlozzContentTabsLayout.verticalPadding)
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
                    set: { _ in onSelect(season.id) }
                )) {
                    season.title
                }
            }
        } label: {
            SeasonMenuLabel(title: currentTitle, showsIndicator: true)
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .contextMenu { contextActions(selection) }
        #endif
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
        return season.title
    }
}

private struct SeasonMenuLabel: View {
    @Environment(\.themePalette) private var palette
    let title: Text
    let showsIndicator: Bool

    var body: some View {
        HStack(spacing: 6) {
            title
                #if !os(macOS)
                .font(.title3.weight(.semibold))
                #endif
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if showsIndicator {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(palette.primaryText)
        #if os(macOS)
        .macRailHeading()
        #else
        .frame(minHeight: 44)
        #endif
        .contentShape(Rectangle())
    }
}
#endif
