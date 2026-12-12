import SwiftUI
import WidgetKit

struct HomeShelfView: View {
    let shelf: WidgetShelf
    let entry: ShelfEntry
    let family: WidgetFamily
    var renderingMode: WidgetRenderingMode = .fullColor

    @Environment(\.dynamicTypeSize) private var typeSize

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
        if family == .systemSmall {
            poster(lead, edgeToEdge: true)
                .widgetURL(lead.link)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                if !typeSize.isAccessibilitySize && !(family == .systemMedium && typeSize >= .xxxLarge) {
                    Text(shelf.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                }
                switch family {
                case .systemMedium where typeSize.isAccessibilitySize:
                    linkedPoster(lead)
                case .systemMedium where typeSize >= .xxxLarge:
                    VStack(spacing: 5) {
                        ForEach(entry.items.prefix(2)) { linkedRow($0) }
                    }
                case .systemMedium:
                    HStack(spacing: 8) {
                        ForEach(entry.items.prefix(2)) { linkedPoster($0) }
                    }
                case .systemExtraLarge where entry.items.count > 1:
                    HStack(spacing: 16) {
                        linkedPoster(lead)
                        VStack(spacing: 8) {
                            ForEach(entry.items.dropFirst().prefix(typeSize.isAccessibilitySize ? 2 : 4)) { linkedRow($0) }
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity)
                    }
                default:
                    VStack(spacing: 8) {
                        linkedPoster(lead)
                        ForEach(entry.items.dropFirst().prefix(typeSize.isAccessibilitySize ? 1 : 2)) { linkedRow($0) }
                    }
                }
            }
            .padding(family == .systemExtraLarge ? 18 : 12)
        }
    }

    private func poster(_ item: ShelfItem, edgeToEdge: Bool) -> some View {
        ShelfPoster(shelf: shelf, item: item, renderingMode: renderingMode, edgeToEdge: edgeToEdge, prominent: family != .systemMedium)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: edgeToEdge ? 0 : 11, style: .continuous))
            .contentShape(Rectangle())
            .modifier(ShelfItemAccessibility(shelf: shelf, item: item))
    }

    private func linkedPoster(_ item: ShelfItem) -> some View {
        target(item) { poster(item, edgeToEdge: false) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func linkedRow(_ item: ShelfItem) -> some View {
        target(item) {
            ShelfRow(shelf: shelf, item: item)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .modifier(ShelfItemAccessibility(shelf: shelf, item: item))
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
