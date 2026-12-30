#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureHomeCore
import SwiftUI

struct RelatedRowView: View {
    let entries: [RelatedEntry]
    var hasResolved: Bool = true
    var leadingInset: CGFloat = PlozzTheme.Metrics.screenPadding
    var spoilerSettings: SpoilerSettings = .default
    var onSelect: (MediaItem) -> Void
    var onFocusEntered: (() -> Void)?

    @Environment(\.plozzMetrics) private var metrics

    var body: some View {
        Group {
            if !items.isEmpty {
                MediaRowView(
                    title: Text("Related"),
                    items: items,
                    style: .poster,
                    spoilerSettings: spoilerSettings,
                    leadingInset: leadingInset,
                    onFocusEntered: onFocusEntered,
                    statusCue: { item in
                        continuationItemIDs.contains(item.id) ? Text("Continues") : nil
                    },
                    onSelect: onSelect
                )
                #if os(tvOS)
                .frame(maxWidth: .infinity, alignment: .leading)
                .focusSection()
                #endif
            } else if !hasResolved {
                placeholder
            }
        }
        .padding(.top, -metrics.railTopPadding)
        .environment(\.plozzCardCaptionView, .related)
        .padding(.bottom, -metrics.railVerticalPadding)
    }

    private var placeholder: some View {
        MediaRowView(title: Text("Related"), items: [], style: .poster, leadingInset: leadingInset,
                     loadingPlaceholderCount: Self.placeholderCount, onSelect: { _ in })
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let placeholderCount = 8

    private var items: [MediaItem] { entries.map(\.item) }
    private var continuationItemIDs: Set<String> {
        Set(entries.compactMap { entry in
            entry.isContinuation ? entry.item.id : nil
        })
    }
}
#endif
