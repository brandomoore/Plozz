#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureHomeCore

/// The full Watchlist, opened from navigation or from Home.
///
/// It shares Home's retained model, so opening this destination never creates a
/// second provider fetch or a second interpretation of cross-provider membership.
public struct WatchlistBrowseView: View {
    private let viewModel: HomeViewModel
    private let visibility: HomeLibraryVisibility
    private let spoilerSettings: SpoilerSettings
    private let onSelect: (MediaItem) -> Void

    @State private var watchlistIntentRevision = 0
    @Environment(\.mediaItemActionHandler) private var mediaItemActionHandler
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    #if os(tvOS)
    @Environment(LibraryPresentationSettingsModel.self) private var presentation: LibraryPresentationSettingsModel?
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Namespace private var entryFocusScope
    @State private var hasResolvedEntryFocus = false
    #endif

    public init(
        viewModel: HomeViewModel,
        visibility: HomeLibraryVisibility,
        spoilerSettings: SpoilerSettings = .default,
        onSelect: @escaping (MediaItem) -> Void
    ) {
        self.viewModel = viewModel
        self.visibility = visibility
        self.spoilerSettings = spoilerSettings
        self.onSelect = onSelect
    }

    public var body: some View {
        browser
        #if os(tvOS)
        .focusScope(entryFocusScope)
        .background {
            NativeFocusRegionObserver(isEnabled: !hasResolvedEntryFocus && !awaitsContentEntry) {
                hasResolvedEntryFocus = true
            }
        }
        #endif
        .environment(\.plozzCardCaptionView, .watchlist)
        .task(id: visibility) {
            await viewModel.loadIfNeeded(for: visibility)
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistDidChange
            )
        ) { _ in
            viewModel.scheduleDurableWatchlistRefresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistCacheDidLoad
            )
        ) { _ in
            viewModel.scheduleDurableWatchlistRefresh()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .universalWatchlistLoadingProgressDidChange
            )
        ) { _ in
            viewModel.refreshWatchlistLoadingProgress()
        }
        .onReceive(
            NotificationCenter.default.publisher(
                for: .watchlistIntentDidChange
            )
        ) { _ in
            watchlistIntentRevision &+= 1
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .mediaItemDidMutate)
        ) { note in
            if let mutation = MediaItemMutation.from(note) {
                viewModel.applyWatchedState(mutation)
            }
        }
        .onMoveCommand { _ in
            viewModel.noteHomeNavigationInteraction()
        }
    }

    private var controls: some View {
        @Bindable var browse = viewModel.watchlistBrowse
        return HStack {
            (visibility.homeRowName(for: .global(.watchlist)).map { Text(verbatim: $0) } ?? Text("Watchlist"))
                .font(.largeTitle.bold())
                .accessibilityIdentifier("watchlist-title")
            Spacer(minLength: PlozzTheme.Spacing.large)
            #if os(tvOS)
            HStack(spacing: PlozzTheme.Spacing.medium) {
                if let presentation { TVBrowseLayoutButton(presentation: presentation) }
                WatchlistBrowseControls(preferences: $browse.preferences)
            }
            .disabled(awaitsContentEntry)
            #else
            WatchlistBrowseControls(preferences: $browse.preferences)
            #endif
        }
        .focusSection()
    }

    @ViewBuilder private var browser: some View {
        #if os(tvOS)
        let items = viewModel.state.value?.watchlist ?? []
        let filtered = MediaRowView.uniqued(viewModel.watchlistBrowse.preferences.items(from: items))
        if presentation?.settings.usesTVList == true {
            WatchlistMediaList(
                items: filtered, spoilers: spoilerSettings, leading: contentLeadingPadding,
                hasResolvedEntryFocus: $hasResolvedEntryFocus, isPendingRemoval: isPendingRemoval,
                onSelect: onSelect
            ) {
                controls
            } footer: {
                ContentStateView(
                    state: viewModel.state,
                    emptyMessage: "Your Watchlist is empty.",
                    onRetry: { Task { await viewModel.load() } },
                    loadingContent: { ProgressView() }
                ) { _ in
                    if viewModel.watchlistLoadingPlaceholderCount > 0 {
                        ProgressView()
                    } else if filtered.isEmpty {
                        emptyState(isFiltered: !items.isEmpty)
                    }
                }
            }
            .scrollsTopNavigation()
        } else if focusStyle.usesSystemEffect, !filtered.isEmpty {
            let _ = watchlistIntentRevision
            TVMediaGrid(
                items: filtered, placeholders: viewModel.watchlistLoadingPlaceholderCount,
                columns: metrics.posterColumns.count, leading: contentLeadingPadding, trailing: HomeLayout.horizontalPadding,
                spoilers: spoilerSettings, firstItemOnly: !hasResolvedEntryFocus,
                onSelect: onSelect, isPendingRemoval: isPendingRemoval, identifier: "watchlist-grid"
            ) {
                controls
                    .padding(.leading, contentLeadingPadding)
                    .padding(.trailing, HomeLayout.horizontalPadding)
                    .padding(.top, PlozzTheme.Spacing.large)
            }
            .background {
                NativeFocusRegionObserver(isEnabled: !hasResolvedEntryFocus) { hasResolvedEntryFocus = true }
            }
        } else {
            grid
        }
        #else
        grid
        #endif
    }

    private var grid: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
                controls
                    .padding(.leading, contentLeadingPadding)
                    .padding(.trailing, HomeLayout.horizontalPadding)

                ContentStateView(
                    state: viewModel.state,
                    emptyMessage: "Your Watchlist is empty.",
                    onRetry: { Task { await viewModel.load() } },
                    loadingContent: {
                        watchlistContent(
                            [],
                            loadingPlaceholderCount: max(metrics.posterColumns.count * 2, 6)
                        )
                    }
                ) { content in
                    watchlistContent(
                        content.watchlist,
                        loadingPlaceholderCount: viewModel.watchlistLoadingPlaceholderCount
                    )
                }
            }
            .padding(.top, PlozzTheme.Spacing.large)
        }
        .scrollClipDisabled()
        .scrollsTopNavigation()
    }

    private func emptyState(isFiltered: Bool) -> some View {
        WatchlistEmptyStateView(isFiltered: isFiltered) {
            viewModel.watchlistBrowse.preferences.filter = .all
        }
    }

    @ViewBuilder
    private func watchlistContent(
        _ items: [MediaItem],
        loadingPlaceholderCount: Int
    ) -> some View {
        let filteredItems = viewModel.watchlistBrowse.preferences.items(from: items)
        if filteredItems.isEmpty, loadingPlaceholderCount == 0 {
            emptyState(isFiltered: !items.isEmpty)
        } else {
            LazyVGrid(columns: metrics.posterColumns, spacing: metrics.gridSpacing) {
                ForEach(MediaRowView.presentationElements(
                    items: filteredItems,
                    loadingPlaceholderCount: loadingPlaceholderCount
                )) { element in
                    switch element {
                    case .item(let item):
                        PosterCardView(
                            item: item,
                            style: .poster,
                            spoilerSettings: spoilerSettings,
                            isPendingRemoval: isPendingRemoval(item)
                        ) {
                            onSelect(item)
                        }
                        .navigationEntryFocus(.content)
                        #if os(tvOS)
                        .disabled(!hasResolvedEntryFocus && item.stablePresentationID != filteredItems.first?.stablePresentationID)
                        .prefersDefaultFocus(
                            !hasResolvedEntryFocus && item.stablePresentationID == filteredItems.first?.stablePresentationID,
                            in: entryFocusScope
                        )
                        #endif
                    case .loadingPlaceholder:
                        SkeletonCardView(style: .poster)
                    }
                }
            }
            .padding(.leading, contentLeadingPadding)
            .padding(.trailing, HomeLayout.horizontalPadding)
            .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
            .focusSection()
            .accessibilityIdentifier("watchlist-grid")
            #if os(tvOS)
            .background {
                NativeFocusRegionObserver(isEnabled: !hasResolvedEntryFocus) { hasResolvedEntryFocus = true }
            }
            #endif
        }
    }

    #if os(tvOS)
    private var awaitsContentEntry: Bool {
        guard !hasResolvedEntryFocus else { return false }
        switch viewModel.state {
        case .idle, .loading:
            return true
        case let .loaded(content):
            return viewModel.watchlistLoadingPlaceholderCount > 0
                || content.watchlist.contains(where: viewModel.watchlistBrowse.preferences.filter.includes)
        case .empty, .failed:
            return false
        }
    }
    #endif

    private var contentLeadingPadding: CGFloat {
        HomeLayout.horizontalPadding
            + navigationContentInset
            + (navigationContentInset > 0 ? 16 : 0)
    }

    private func isPendingRemoval(_ item: MediaItem) -> Bool {
        _ = watchlistIntentRevision
        guard let mediaItemActionHandler else { return false }
        return mediaItemActionHandler
            .isActivelyRemovingFromWatchlist(item)
    }
}

#if os(tvOS)
private struct WatchlistMediaList<Header: View, Footer: View>: View {
    let items: [MediaItem]
    let spoilers: SpoilerSettings
    let leading: CGFloat
    @Binding var hasResolvedEntryFocus: Bool
    let isPendingRemoval: (MediaItem) -> Bool
    let onSelect: (MediaItem) -> Void
    @ViewBuilder let header: Header
    @ViewBuilder let footer: Footer
    @FocusState private var focusedID: String?
    @State private var previewID: String?

    var body: some View {
        let preview = items.first { $0.stablePresentationID == previewID } ?? items.first
        TVMediaList(
            item: preview, spoilers: spoilers, leading: leading, trailing: HomeLayout.horizontalPadding,
            isPendingRemoval: preview.map(isPendingRemoval) ?? false
        ) {
            header
        } rows: {
            ForEach(items, id: \.stablePresentationID) { item in
                TVMediaListRow(item: item, spoilers: spoilers, isPendingRemoval: isPendingRemoval(item)) {
                    onSelect(item)
                }
                .focused($focusedID, equals: item.stablePresentationID)
                .disabled(!hasResolvedEntryFocus && item.stablePresentationID != items.first?.stablePresentationID)
            }
        } footer: {
            footer
        }
        .onChange(of: focusedID) { _, id in
            guard let id else { return }
            hasResolvedEntryFocus = true
            previewID = id
        }
    }
}
#endif

#endif
