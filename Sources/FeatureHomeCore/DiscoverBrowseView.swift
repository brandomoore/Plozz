import CoreModels
import CoreUI
import SwiftUI

/// Feed state and controls are shared; each shell supplies its existing media rail.
public struct DiscoverBrowseView<RowContent: View, PageActions: View, ScrollHeader: View>: View {
    @State private var modelState = LazyViewState<DiscoverBrowseModel>()
    private let makeModel: @MainActor () -> DiscoverBrowseModel
    @State private var libraryRefresh: UUID?
    @State private var pendingLoad: Task<Void, Never>?
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    @Environment(\.shimmerAnimationsEnabled) private var shimmerEnabled
    private let isActive: Bool
    private let embeddedInSearch: Bool
    private let pageActions: PageActions
    private let scrollHeader: ScrollHeader
    private var navigationTitles = NavigationTitles()
    private let rowContent: (DiscoverFeed, [MediaItem], Bool, (@MainActor () async -> Void)?) -> RowContent

    public init(
        model: @autoclosure @escaping @MainActor () -> DiscoverBrowseModel,
        isActive: Bool = true,
        embeddedInSearch: Bool = false,
        @ViewBuilder pageActions: () -> PageActions = { EmptyView() },
        @ViewBuilder scrollHeader: () -> ScrollHeader = { EmptyView() },
        @ViewBuilder rowContent: @escaping (DiscoverFeed, [MediaItem], Bool, (@MainActor () async -> Void)?) -> RowContent
    ) {
        makeModel = model
        self.isActive = isActive
        self.embeddedInSearch = embeddedInSearch
        self.pageActions = pageActions()
        self.scrollHeader = scrollHeader()
        self.rowContent = rowContent
    }

    public var body: some View {
        let model = modelState.value(makeModel)
        ScrollView {
            #if os(iOS)
            // Only five feeds. Keep their horizontal scroll positions when they leave the
            // screen; the unbounded lists of posters inside each rail are still lazy.
            VStack(spacing: 0) {
                scrollHeader
                VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                    if !embeddedInSearch {
                        @Bindable var browse = model
                        PlozziOSPageHeader(navigationTitles(NavigationLibraryLayout.discoverKey, default: Text("Discover"))) {
                            DiscoverFilterMenu(filters: $browse.filters).plozziOSPageAction()
                            pageActions
                        }
                    }
                    feedRows(model)
                }
            }
            .padding(.bottom, 24)
            #else
            // A lazy vertical stack culls still-visible rows beyond Search's inset
            // viewport. Keep the five rail containers; their poster lists stay lazy.
            VStack(alignment: .leading, spacing: metrics.rowSpacing) {
                if !embeddedInSearch {
                    @Bindable var browse = model
                    HStack {
                        Text("Discover").font(.largeTitle.bold())
                        Spacer()
                        BrowseQueryControls { DiscoverFilterMenu(filters: $browse.filters) }
                    }
                    .padding(.leading, PlozzTheme.Metrics.screenPadding + navigationInset)
                    .padding(.trailing, PlozzTheme.Metrics.screenPadding)
                    .focusSection()
                }
                feedRows(model)
            }
            .padding(.vertical, 24)
            #endif
        }
        .scrollClipDisabled()
        .scrollsTopNavigation()
        #if os(iOS)
        .modifier(DiscoverPageChrome(embeddedInSearch: embeddedInSearch))
        #endif
        .task(id: isActive ? model.filters.availableNow : nil) {
            guard isActive else { return }
            // A rapid clear can reopen Browse before cancelled rows release their loading flags.
            let previous = pendingLoad
            let task = Task {
                await previous?.value
                guard !Task.isCancelled else { return }
                let hasLoadedItems = model.rows.contains { !$0.items.isEmpty }
                await model.load()
                if hasLoadedItems { await model.refreshLibrarySources() }
            }
            pendingLoad = task
            await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        }
        .task(id: isActive ? libraryRefresh : nil) {
            guard isActive, let revision = libraryRefresh else { return }
            await model.refreshLibrarySources(.indexUpdate)
            if !Task.isCancelled, libraryRefresh == revision { libraryRefresh = nil }
        }
        .onChange(of: isActive) {
            if !isActive { libraryRefresh = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .identityIndexDidUpdate)) { _ in
            if isActive { libraryRefresh = UUID() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            if let mutation = MediaItemMutation.from(note) { model.applyWatchedState(mutation) }
        }
        .accessibilityIdentifier("discover-page")
    }

    private func feedRows(_ model: DiscoverBrowseModel) -> some View {
        ForEach(model.visibleRows) { row in
            let items = row.displayedItems.filter(model.filters.includes)
            let showsPlaceholders = row.isLoading
                || (items.isEmpty && row.nextPage != nil && row.error == nil)
            VStack(alignment: .leading, spacing: 12) {
                if items.isEmpty && !showsPlaceholders {
                    MediaRowHeader(title: Text(row.feed.title), leadingInset: horizontalInset)
                } else {
                    DiscoverRailPagination(isActive: isActive, endID: items.last?.stablePresentationID,
                                           pageCommitted: !row.items.isEmpty) { loadMore in
                        rowContent(row.feed, items, showsPlaceholders, loadMore)
                            .environment(\.plozzShowsLibraryStatusText, true)
                    } load: {
                        await model.loadMoreVisibleItems(row.feed)
                    }
                    .id(model.filters)
                }
                DiscoverRowFooter(
                    row: row, isActive: isActive, isEmpty: items.isEmpty,
                    isFiltered: model.filters.activeCount > 0,
                    onClearFilters: { model.filters = .init() },
                    onLoadMore: { await model.loadMore(row.feed) }
                )
                .padding(.leading, horizontalInset + navigationInset)
                .padding(.trailing, horizontalInset)
            }
            #if os(tvOS)
            .environment(\.mediaRowHeaderAccessory,
                embeddedInSearch && isActive && row.id == model.visibleRows.first?.id
                    ? AnyView(BrowseQueryControls { DiscoverFilterMenu(filters: Bindable(model).filters) }) : nil)
            #endif
            .modifier(EmptyDiscoverPagination(
                nextPage: isActive && items.isEmpty && row.error == nil && row.nextPage != 1 ? row.nextPage : nil,
                load: { await model.loadMoreVisibleItems(row.feed) }
            ))
            .environment(\.shimmerAnimationsEnabled, shimmerEnabled && isActive && (row.isLoading || !items.isEmpty))
            .accessibilityIdentifier("discover-row-\(row.feed.rawValue)")
        }
    }

    private var horizontalInset: CGFloat {
        #if os(tvOS)
        PlozzTheme.Metrics.screenPadding
        #else
        20
        #endif
    }

    #if os(iOS)
    private struct DiscoverPageChrome: ViewModifier {
        let embeddedInSearch: Bool

        func body(content: Content) -> some View {
            if embeddedInSearch { content }
            else { content.navigationTitle(Text(verbatim: "")).toolbarTitleDisplayMode(.inline) }
        }
    }
    #endif

    /// Keep the same scrolling rail when Search covers it, but cancel its pending page.
    private struct DiscoverRailPagination<Content: View>: View {
        let isActive: Bool
        let endID: String?
        let pageCommitted: Bool
        @ViewBuilder let content: ((@MainActor () async -> Void)?) -> Content
        let load: @MainActor () async -> Void
        @State private var requestedEnd: String?

        var body: some View {
            content(endID != nil ? { @MainActor in requestedEnd = endID } : nil)
                .task(id: isActive && pageCommitted ? requestedEnd : nil) {
                    guard isActive, pageCommitted, let requestedEnd else { return }
                    // A filtered first page may still end at the preview's last
                    // card. Honor that edge after commit, not a stale shorter rail.
                    if requestedEnd == endID { await load() }
                    if !Task.isCancelled, self.requestedEnd == requestedEnd { self.requestedEnd = nil }
                }
        }
    }

}

/// A rail can be on screen while the footer under its placeholders is still off screen.
private struct EmptyDiscoverPagination: ViewModifier {
    let nextPage: Int?
    let load: () async -> Void
    @State private var isVisible = false

    func body(content: Content) -> some View {
        content
            .onScrollVisibilityChange(threshold: 0.1) { isVisible = $0 }
            // Keep one task until the rail gains a match, fails, or leaves the
            // viewport. Rekeying at every page can cancel the backfill itself.
            .task(id: isVisible && nextPage != nil) {
                if isVisible, nextPage != nil { await load() }
            }
    }
}

private struct DiscoverRowFooter: View {
    let row: DiscoverRow
    let isActive: Bool
    let isEmpty: Bool
    let isFiltered: Bool
    let onClearFilters: () -> Void
    let onLoadMore: () async -> Void
    @State private var request = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error = row.error {
                Text(error.userMessage).foregroundStyle(.secondary)
                Button("Try Again") { request &+= 1 }
                    .plozzPageActionButton(role: .secondary)
            } else if !row.isLoading, row.nextPage == nil {
                if isEmpty {
                    if isFiltered {
                        Text("No titles match these filters.").foregroundStyle(.secondary)
                        Button("Clear Filters", action: onClearFilters)
                            .plozzPageActionButton(role: .secondary)
                    } else {
                        Text("No titles yet.").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: isActive ? request : nil) {
            if isActive, request > 0 {
                await onLoadMore()
                if !Task.isCancelled { request = 0 }
            }
        }
    }
}
