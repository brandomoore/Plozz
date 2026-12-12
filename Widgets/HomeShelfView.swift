import SwiftUI
import WidgetKit

struct HomeShelfView: View {
    let shelf: WidgetShelf
    let entry: ShelfEntry
    let family: WidgetFamily
    var renderingMode: WidgetRenderingMode = .fullColor

    @Environment(\.dynamicTypeSize) private var typeSize
    private var compact: Bool {
        family == .systemSmall || (family == .systemMedium && entry.items.count > 1 && typeSize < .xxxLarge)
    }

    var body: some View {
        if let lead = entry.items.first {
            content(lead: lead)
                .privacySensitive()
                .tint(.primary)
        } else {
            empty
        }
    }

    @ViewBuilder private func content(lead: ShelfItem) -> some View {
        switch family {
        case .systemSmall:
            poster(lead).padding(shelf == .watching ? 12 : 0)
                .widgetURL(lead.link)
        case .systemMedium where !compact:
            target(lead) { poster(lead) }
        case .systemMedium:
            HStack(spacing: shelf == .watching ? 10 : 2) {
                ForEach(entry.items.prefix(2)) { item in
                    target(item) { poster(item) }
                }
            }
            .padding(shelf == .watching ? 12 : 0)
        default:
            VStack(spacing: 0) {
                if shelf == .upcoming && !typeSize.isAccessibilitySize {
                    ReleaseWeekStrip(date: entry.date, releaseDays: entry.releaseDays)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                }
                if family == .systemExtraLarge && entry.items.count > 1 {
                    HStack(spacing: 0) {
                        target(lead) { poster(lead) }
                        rows(accessibilityLimit: 2)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else if family.isTallShelf {
                    GeometryReader { proxy in
                        let fullQueue = entry.items.count == HomeWidgetStore.maximumVisibleCards && !typeSize.isAccessibilitySize
                        VStack(spacing: 0) {
                            target(lead) { poster(lead) }
                                .frame(maxHeight: fullQueue ? .infinity : proxy.size.width * 9 / 16)
                            if entry.items.count > 1 {
                                rows(accessibilityLimit: 2)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                } else {
                    target(lead) { poster(lead) }
                    if entry.items.count > 1 {
                        rows(accessibilityLimit: 1)
                    }
                }
            }
        }
    }

    private func poster(_ item: ShelfItem) -> some View {
        return Group {
            if shelf == .watching {
                ResumeCard(item: item, featured: !compact, renderingMode: renderingMode)
            } else {
                ReleaseCard(item: item, referenceDate: entry.date, compact: compact, renderingMode: renderingMode)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .modifier(ShelfItemAccessibility(shelf: shelf, item: item))
    }

    private func rows(accessibilityLimit: Int) -> some View {
        let queue = entry.items.dropFirst()
        return VStack(spacing: family == .systemExtraLarge || family.isTallShelf ? 12 : shelf == .watching ? 9 : 7) {
            ForEach(typeSize.isAccessibilitySize ? queue.prefix(accessibilityLimit) : queue) { item in
                target(item) {
                    ShelfRow(shelf: shelf, item: item, referenceDate: entry.date, tall: family.isTallShelf)
                        .contentShape(Rectangle())
                        .modifier(ShelfItemAccessibility(shelf: shelf, item: item))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, shelf == .watching ? 12 : 10)
    }

    private struct ReleaseWeekStrip: View {
        let date: Date
        let releaseDays: Set<Date>
        @Environment(\.calendar) private var calendar

        var body: some View {
            let today = calendar.startOfDay(for: date)
            let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
            HStack(spacing: 0) {
                ForEach(days, id: \.self) { day in
                    let isToday = day == today
                    let hasRelease = releaseDays.contains(day)
                    VStack(spacing: 2) {
                        Text(day, format: .dateTime.weekday(.narrow))
                            .font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                        Text(day, format: .dateTime.day())
                            .font(.subheadline.weight(isToday ? .bold : .medium)).monospacedDigit()
                            .foregroundStyle(isToday ? Color(uiColor: .systemBackground) : .primary)
                            .frame(width: 25, height: 25)
                            .background { if isToday { Circle().fill(.primary) } }
                        Circle().fill(.primary).frame(width: 4, height: 4).opacity(hasRelease ? 1 : 0)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(isToday ? Text("Today") : Text(day, format: .dateTime.weekday(.wide).month().day()))
                    .accessibilityValue(hasRelease ? Text("Upcoming") : Text(verbatim: ""))
                }
            }
        }
    }

    @ViewBuilder private func target(_ item: ShelfItem, @ViewBuilder content: () -> some View) -> some View {
        if let url = item.link {
            Link(destination: url, label: content)
                .buttonStyle(.plain)
        } else {
            content()
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !typeSize.isAccessibilitySize {
                Image(systemName: shelf.symbol)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Text(shelf.title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(entry.needsRefresh ? LocalizedStringResource("Open the app to refresh.") : shelf.emptyMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(16)
    }
}
