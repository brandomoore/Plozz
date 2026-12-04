import CoreModels
import CoreUI
import SwiftUI

/// Feed state and controls are shared; each shell supplies its existing media rail.
public struct DiscoverBrowseView<RowContent: View, PageActions: View>: View {
    @State private var modelState = LazyViewState<DiscoverBrowseModel>()
    private let makeModel: @MainActor () -> DiscoverBrowseModel
    @State private var libraryRefresh: UUID?
    @State private var pendingLoad: Task<Void, Never>?
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    private let isActive: Bool
    private let embeddedInSearch: Bool
    private let pageActions: PageActions
    private var navigationTitles = NavigationTitles()
    private let rowContent: (DiscoverFeed, [MediaItem], Bool, (@MainActor () async -> Void)?) -> RowContent

    public init(
        model: @autoclosure @escaping @MainActor () -> DiscoverBrowseModel,
        isActive: Bool = true,
        embeddedInSearch: Bool = false,
        @ViewBuilder pageActions: () -> PageActions = { EmptyView() },
        @ViewBuilder rowContent: @escaping (DiscoverFeed, [MediaItem], Bool, (@MainActor () async -> Void)?) -> RowContent
    ) {
        makeModel = model
        self.isActive = isActive
        self.embeddedInSearch = embeddedInSearch
        self.pageActions = pageActions()
        self.rowContent = rowContent
    }

    public var body: some View {
        let model = modelState.value(makeModel)
        @Bindable var browse = model
        ScrollView {
            LazyVStack(alignment: .leading, spacing: metrics.rowSpacing) {
                #if os(tvOS)
                HStack {
                    if !embeddedInSearch { Text("Discover").font(.largeTitle.bold()) }
                    Spacer()
                    BrowseQueryControls { DiscoverFilterMenu(filters: $browse.filters) }
                }
                .padding(.leading, PlozzTheme.Metrics.screenPadding + navigationInset)
                .padding(.trailing, PlozzTheme.Metrics.screenPadding)
                .focusSection()
                #elseif os(iOS)
                if embeddedInSearch {
                    // A bridged Menu can remain in the accessibility tree of a
                    // retained hidden scroll view. Keep its slot, not the control.
                    Color.clear.frame(height: PlozziOSPageHeaderLayout.actionDiameter)
                        .overlay(alignment: .trailing) {
                            if isActive {
                                DiscoverFilterMenu(filters: $browse.filters).plozziOSPageAction()
                            }
                        }
                        .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
                } else {
                    PlozziOSPageHeader(navigationTitles(NavigationLibraryLayout.discoverKey, default: Text("Discover"))) {
                        DiscoverFilterMenu(filters: $browse.filters)
                            .plozziOSPageAction()
                        pageActions
                    }
                }
                #endif
                ForEach(model.visibleRows) { row in
                    let items = row.items.filter(model.filters.includes)
                    let showsPlaceholders = row.isLoading
                        || (items.isEmpty && row.nextPage != nil && row.error == nil)
                    VStack(alignment: .leading, spacing: 12) {
                        if items.isEmpty && !showsPlaceholders {
                            MediaRowHeader(title: Text(row.feed.title), leadingInset: horizontalInset)
                        } else {
                            DiscoverRailPagination(isActive: isActive, canPaginate: !items.isEmpty) { loadMore in
                                rowContent(row.feed, items, showsPlaceholders, loadMore)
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
                    .modifier(EmptyDiscoverPagination(
                        nextPage: isActive && items.isEmpty && row.error == nil && row.nextPage != 1 ? row.nextPage : nil,
                        load: { await model.loadMore(row.feed) }
                    ))
                    .accessibilityIdentifier("discover-row-\(row.feed.rawValue)")
                }
            }
            .padding(.top, topPadding)
            .padding(.bottom, 24)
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
            await model.refreshLibrarySources()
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
        let canPaginate: Bool
        @ViewBuilder let content: ((@MainActor () async -> Void)?) -> Content
        let load: @MainActor () async -> Void
        @State private var request = 0

        var body: some View {
            content(canPaginate ? { @MainActor in request &+= 1 } : nil)
                .task(id: isActive && canPaginate && request != 0 ? request : nil) {
                    guard isActive, canPaginate, request != 0 else { return }
                    let current = request
                    await load()
                    if !Task.isCancelled, current == request { request = 0 }
                }
        }
    }

    private var topPadding: CGFloat {
        #if os(iOS)
        0
        #else
        24
        #endif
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
            .task(id: isVisible ? nextPage : nil) {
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
