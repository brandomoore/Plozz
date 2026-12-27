#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacCustomRowDestination: View {
    let library: MacLibrary
    let id: String
    @State private var override: HomeContentQuery?
    @Environment(MacSession.self) private var session

    var body: some View {
        if session.library === library, session.unlockRequest == nil, library.active,
           let section = library.home.visibility.collectionSections.first(where: { $0.id == id }),
           library.home.visibility.isHomeRowVisible(.init(collectionSection: section)) {
            let query = Binding(get: { override ?? section.query }, set: { override = $0 })
            let requested = applying(query.wrappedValue, to: library.presentedRow(section))
            ScrollView {
                MacCustomRowResults(library: library, section: requested, expanded: true, query: query)
                    .id(MacCustomRowRequest(library: library, section: requested))
                    .padding(.vertical, MacPageLayout.verticalInset)
            }
            .onChange(of: section.query) { override = nil }
        } else {
            ContentUnavailableView("Row unavailable", systemImage: "rectangle.stack")
        }
    }

    private func applying(_ query: HomeContentQuery, to section: CollectionSection) -> CollectionSection {
        var result = section
        result.query = query
        return result
    }
}

struct MacCustomRowResults: View {
    @Environment(\.macEditingHome) private var editingHome
    private enum Request { case next, retry }

    let library: MacLibrary
    let section: CollectionSection
    var expanded = false
    var query: Binding<HomeContentQuery>?
    @State private var pager: MacCustomRowPager?
    @State private var items: [MediaItem] = []
    @State private var more = false
    @State private var partial = false
    @State private var failure: AppError?
    @State private var request: Request? = .next

    private var showsLoadMore: Bool { more && (expanded || items.isEmpty) }
    private var dismissed: Bool {
        !expanded && items.isEmpty && request == nil && failure == nil && !partial && !more
            && library.home.visibility.dismissedEmptyHomeRows.contains(section.rowID)
    }

    var body: some View {
        let title = section.localizedTitle.map(Text.init) ?? Text(verbatim: section.title)
        VStack(alignment: .leading, spacing: expanded ? MacPageLayout.spacing : DesktopMediaRailLayout.headingSpacing) {
            if dismissed && !editingHome {
                EmptyView()
            } else if !expanded, items.isEmpty, request != nil {
                MacCardRail(title: title, customTitle: nil, preferredWidth: section.cardStyle.macWidth,
                            loadingCard: .init(style: section.cardStyle, titleLogo: section.titleLogo)) { _ in EmptyView() }
            } else if expanded || items.isEmpty {
                if expanded {
                    MacPageHeader(title) {
                        if let query {
                            Menu("Sort By", systemImage: "arrow.up.arrow.down") {
                                HomeContentSortOptions(query: query)
                            }.fixedSize()
                            Menu("Filter", systemImage: "line.3.horizontal.decrease") {
                                HomeContentFilterOptions(query: query)
                            }.fixedSize()
                        }
                    }
                } else {
                    title.macRailHeading().lineLimit(editingHome ? 1 : nil).padding(.horizontal, MacPageLayout.inset)
                        .padding(.trailing, editingHome ? MacPageLayout.headerHeight : 0)
                }
                if !items.isEmpty { MacGrid(items: items, library: library) }
                else if request != nil { MacPosterGridLoading() }
            } else {
                let appearance = HomeRowAppearance(style: section.cardStyle, titleLogo: section.titleLogo)
                MacCardRail(title: title, customTitle: nil, preferredWidth: section.cardStyle.macWidth,
                            browse: more || items.count > DesktopMediaRailLayout.browseThreshold
                                || section.sources.contains(where: { $0.expandsForSavedQuery(in: library.customRowAccounts) })
                                ? .page(.custom(section.id)) : nil) { width in
                    ForEach(items, id: \.stablePresentationID) { item in
                        MacPoster(item: item, appearance: appearance).frame(width: width)
                    }
                }
            }
            if !editingHome, !dismissed, !items.isEmpty || request == nil { status.padding(.horizontal, MacPageLayout.inset) }
        }
        .task(id: request) {
            guard library.active, let request else { return }
            failure = nil
            do {
                let traversal = try pager ?? library.customRowPager(for: section, expanded: expanded)
                pager = traversal
                let result = try await traversal.loadNext(limit: expanded ? PageRequest.defaultLimit : 20,
                                                          retry: request == .retry)
                guard !Task.isCancelled, library.active else { return }
                if !expanded, section.sources.contains(where: \.isMDBList) {
                    library.feeds.noteMDBListLoad()
                }
                items = result.items
                more = result.hasMore
                partial = result.partial
            } catch {
                guard !Task.isCancelled, library.active else { return }
                let reason = error is CancellationError ? AppError.cancelled : (error as? AppError) ?? .invalidResponse
                if reason.deniesLibraryAccess || reason == .cancelled {
                    items = []
                    more = false
                    partial = false
                    pager = nil
                }
                failure = reason
            }
            self.request = nil
            if !expanded {
                let issue: HomeSectionIssue.Reason?
                if failure == .notFound { issue = .sourceUnavailable }
                else if let failure, failure != .cancelled { issue = .failed(failure) }
                else if partial { issue = pager?.canRetry == true ? .failed(.serverUnreachable) : .sourceUnavailable }
                else if items.isEmpty && !more && failure == nil { issue = .empty }
                else { issue = nil }
                library.shelves.record(issue, for: section, in: library)
            }
        }
    }

    @ViewBuilder private var status: some View {
        if request != nil {
            ProgressView().controlSize(.small)
        } else if failure != nil || partial || showsLoadMore {
            HStack {
                if failure != nil || partial {
                    if failure == .notFound {
                        Text("Section source unavailable")
                    } else {
                        Text(failure?.userMessage ?? "Some sources couldn’t load.")
                    }
                    if partial && pager?.canRetry != true {
                        Button("Retry") { library.revision = UUID() }
                    } else {
                        Button("Retry") { request = .retry }
                    }
                }
                if showsLoadMore {
                    Button("Load more") { request = .next }
                }
            }
        } else if items.isEmpty {
            HStack {
                Text("No titles in this row.").foregroundStyle(.secondary)
                Button("Retry") { pager = nil; request = .next }
                if !expanded {
                    Button("Dismiss") { library.home.setEmptyHomeRowDismissed(true, id: section.rowID) }
                }
            }
        }
    }
}
#endif
