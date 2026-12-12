import SwiftUI
import WidgetKit

@main
struct PlozzWidgets: WidgetBundle {
    var body: some Widget {
        ContinueWatchingWidget()
        UpcomingWidget()
    }
}

private struct ContinueWatchingWidget: Widget {
    var body: some WidgetConfiguration { WidgetShelf.watching.configuration }
}

private struct UpcomingWidget: Widget {
    var body: some WidgetConfiguration { WidgetShelf.upcoming.configuration }
}

@MainActor private extension WidgetShelf {
    var configuration: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: ShelfProvider(shelf: self)) { entry in
            HomeShelfEnvironment(shelf: self, entry: entry)
                .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        }
        .configurationDisplayName(title)
        .description(description)
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}

private struct HomeShelfEnvironment: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let shelf: WidgetShelf
    let entry: ShelfEntry

    var body: some View {
        HomeShelfView(shelf: shelf, entry: entry, family: family, renderingMode: renderingMode)
    }
}
