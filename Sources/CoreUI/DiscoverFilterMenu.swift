import CoreModels
import SwiftUI

public struct DiscoverFilterMenu: View {
    @Binding private var filters: DiscoverFilters
    @Environment(\.locale) private var locale

    public init(filters: Binding<DiscoverFilters>) {
        _filters = filters
    }

    public var body: some View {
        BrowseFilterMenu(activeCount: filters.activeCount, summary: summary) {
            Toggle("Available now", isOn: $filters.availableNow)
            Toggle(isOn: $filters.notInLibrary) { Text(MediaLibraryMark.notInLibrary.accessibilityLabel) }
            Toggle("Hide watched", isOn: $filters.hideWatched)
            if filters.activeCount > 0 {
                Button("Clear Filters") { filters = .init() }
            }
        }
        .accessibilityIdentifier("discover-filter-menu")
    }

    private var summary: String { // l10n:content - accessibility summary recomputed from the live app locale
        var labels: [String] = []
        if filters.availableNow { labels.append(String(localized: "Available now", locale: locale)) } // l10n:content - localized accessibility String boundary
        if filters.notInLibrary {
            var title = MediaLibraryMark.notInLibrary.accessibilityLabel
            title.locale = locale
            labels.append(String(localized: title)) // l10n:content - Foundation list requires strings resolved with the current environment locale.
        }
        if filters.hideWatched { labels.append(String(localized: "Hide watched", locale: locale)) } // l10n:content - localized accessibility String boundary
        return labels.formatted(.list(type: .and).locale(locale))
    }
}
