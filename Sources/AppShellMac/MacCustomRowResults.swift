#if os(macOS)
import CoreModels
import SwiftUI

struct MacCustomRowDestination: View {
    let library: MacLibrary
    let id: String

    var body: some View {
        if library.active, let section = library.home.visibility.collectionSections.first(where: { $0.id == id }),
           library.home.visibility.isHomeRowVisible(.init(collectionSection: section)) {
            ScrollView {
                MacCustomRowResults(library: library, section: section, expanded: true)
                    .id(MacCustomRowRequest(library: library, section: section))
                    .padding(.vertical, 18)
            }
        } else {
            ContentUnavailableView("Row unavailable", systemImage: "rectangle.stack")
        }
    }
}

struct MacCustomRowResults: View {
    let library: MacLibrary
    let section: CollectionSection
    var expanded = false
    @Environment(\.macRailInset) private var inset
    @State private var pager: MacCustomRowPager?
    @State private var items: [MediaItem] = []
    @State private var more = false
    @State private var partial = false
    @State private var failure: AppError?
    @State private var loading = true

    var body: some View {
        let title = section.localizedTitle.map(Text.init) ?? Text(verbatim: section.title)
        VStack(alignment: .leading, spacing: 12) {
            if expanded || items.isEmpty {
                title.font(.title2.bold()).accessibilityAddTraits(.isHeader).padding(.horizontal, inset)
                if !items.isEmpty { MacGrid(items: items, library: library) }
            } else {
                let appearance = HomeRowAppearance(style: section.cardStyle, titleLogo: section.titleLogo)
                MacCardRail(title: title, customTitle: nil, preferredWidth: section.cardStyle.macWidth,
                            browse: more || section.sources.contains(where: { $0.home == .recentlyAdded })
                                ? .custom(MacCustomRowDestination(library: library, id: section.id)) : nil) { width in
                    ForEach(items, id: \.stablePresentationID) { item in
                        MacPoster(item: item, appearance: appearance).frame(width: width)
                    }
                }
            }
            status.padding(.horizontal, inset)
        }
        .task(id: loading) {
            guard library.active, loading else { return }
            failure = nil
            do {
                let traversal = try pager ?? library.customRowPager(for: section, expanded: expanded)
                let result = try await traversal.loadNext(limit: expanded ? PageRequest.defaultLimit : 20)
                guard !Task.isCancelled, library.active else { return }
                pager = traversal
                items = result.items
                more = result.hasMore
                partial = result.partial
            } catch {
                guard !Task.isCancelled, library.active else { return }
                failure = error is CancellationError ? .cancelled : (error as? AppError) ?? .invalidResponse
            }
            loading = false
        }
    }

    @ViewBuilder private var status: some View {
        if loading {
            ProgressView().controlSize(.small)
        } else if failure != nil || partial {
            HStack {
                Text(failure?.userMessage ?? "Some sources couldn’t load.")
                Button("Retry") {
                    if partial { pager = nil }
                    loading = true
                }
            }
        } else if more && (expanded || items.isEmpty) {
            Button("Load more") { loading = true }
        } else if items.isEmpty {
            Text("No titles in this row.").foregroundStyle(.secondary)
        }
    }
}
#endif
