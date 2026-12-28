import CoreModels
import CoreUI
import SwiftUI

#if os(tvOS)
private struct RowListActions {
    let spoilers: SpoilerSettings
    let select: (MediaItem) -> Void
}

private extension EnvironmentValues {
    @Entry var rowListActions: RowListActions? = nil
}

public extension HomeRowBrowseView {
    func tvListBrowsing(spoilers: SpoilerSettings, select: @escaping (MediaItem) -> Void) -> some View {
        environment(\.rowListActions, RowListActions(spoilers: spoilers, select: select))
    }
}
#endif

/// Both shells supply their normal cards and navigation; membership and controls
/// are shared so a Home shelf means the same thing on either platform.
public struct HomeRowBrowseView<Card: View>: View {
    private let initialModel: HomeRowBrowseModel
    @State private var refreshed: HomeRowBrowseModel?
    private let columns: [GridItem]
    private let card: (MediaItem) -> Card

    public init(model: HomeRowBrowseModel, columns: [GridItem], @ViewBuilder card: @escaping (MediaItem) -> Card) {
        initialModel = model
        self.columns = columns
        self.card = card
    }

    public var body: some View {
        let model = refreshed ?? initialModel
        HomeRowBrowseContent(model: model, columns: columns, card: card)
            .id(model.id)
            .onChange(of: model.scopeIsCurrent, initial: true) { _, current in
                guard !current else { return }
                if let fresh = model.refreshedForHistoryChange() { refreshed = fresh }
                model.invalidate()
            }
    }
}

private struct HomeRowBrowseContent<Card: View>: View {
    @Bindable private var model: HomeRowBrowseModel
    private let columns: [GridItem]
    private let card: (MediaItem) -> Card
    @Environment(\.locale) private var locale
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzNavigationContentInset) private var navigationInset
    @State private var moreRequest = 0
    @State private var finishedOpeningLoad = false
    #if os(iOS)
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzCardStyle) private var cardStyle
    #endif
    #if os(tvOS)
    @Namespace private var entryFocusScope
    @State private var hasResolvedEntryFocus = false
    @Environment(LibraryPresentationSettingsModel.self) private var presentation: LibraryPresentationSettingsModel?
    @Environment(\.rowListActions) private var actions
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @FocusState private var focusedID: String?
    @State private var previewID: String?
    #endif
    private struct LoadKey: Equatable {
        let query: HomeRowBrowseQuery
        let snapshot: [MediaItem]?
    }

    init(
        model: HomeRowBrowseModel, columns: [GridItem],
        @ViewBuilder card: @escaping (MediaItem) -> Card
    ) {
        self.model = model
        self.columns = columns
        self.card = card
    }

    @ViewBuilder private var browser: some View {
        #if os(tvOS)
        if presentation?.settings.usesTVList == true, let actions {
            let items = model.query == model.appliedQuery ? model.items : []
            TVMediaList(
                item: items.first { $0.stablePresentationID == previewID } ?? items.first,
                spoilers: actions.spoilers, leading: horizontalPadding + navigationInset, trailing: horizontalPadding
            ) {
                controls
            } rows: {
                ForEach(items, id: \.stablePresentationID) { item in
                    TVMediaListRow(item: item, spoilers: actions.spoilers) { actions.select(item) }
                        .focused($focusedID, equals: item.stablePresentationID)
                        .disabled(!hasResolvedEntryFocus && item.stablePresentationID != items.first?.stablePresentationID)
                        .onAppear { requestMoreIfNeeded(item) }
                }
            } footer: {
                footer
            }
            .onChange(of: focusedID) { _, id in
                if let id {
                    hasResolvedEntryFocus = true
                    previewID = id
                }
            }
        } else if focusStyle.usesSystemEffect, let actions {
            let items = model.query == model.appliedQuery ? model.items : []
            let canLoad = finishedOpeningLoad && model.hasMore && !model.isLoading && model.error == nil
                && model.query == model.appliedQuery
            TVMediaGrid(
                items: items, style: model.style == .landscape ? .landscape : .poster,
                columns: columns.count, leading: horizontalPadding + navigationInset, trailing: horizontalPadding,
                spoilers: actions.spoilers, firstItemOnly: !hasResolvedEntryFocus, onSelect: actions.select,
                loadMore: canLoad ? { moreRequest += 1 } : nil,
                header: {
                    controls
                        .padding(.leading, horizontalPadding + navigationInset)
                        .padding(.trailing, horizontalPadding)
                        .padding(.top, 24)
                },
                footer: AnyView(browseFooter(loadsOnAppearance: items.isEmpty)
                    .padding(.leading, horizontalPadding + navigationInset)
                    .padding(.trailing, horizontalPadding))
            )
            .environment(\.plozzTopNavigationScroll, nil)
            .background {
                NativeFocusRegionObserver(isEnabled: !hasResolvedEntryFocus) { hasResolvedEntryFocus = true }
            }
        } else {
            gridBrowser
        }
        #else
        gridBrowser
        #endif
    }

    #if os(tvOS)
    private var controls: some View {
        HStack {
            heading.layoutPriority(1)
            Spacer(minLength: PlozzTheme.Spacing.large)
            BrowseQueryControls {
                if let presentation, actions != nil { TVBrowseLayoutButton(presentation: presentation) }
                filterControl
                sortControl.fixedSize(horizontal: true, vertical: false)
            }
            .disabled(awaitsGridEntry)
        }
        .lineLimit(1)
        .focusSection()
    }
    #endif

    private var gridBrowser: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                #if os(tvOS)
                controls
                #endif
                #if os(iOS)
                PlozziOSPageHeader(title) {}
                PlozzReservedPlaceholder(isPending: awaitsGrid, revealsPlaceholder: true) {
                    loadingGrid.padding(.horizontal, gridInset)
                } content: {
                    mediaGrid.padding(.horizontal, gridInset)
                    footer.padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
                }
                #else
                mediaGrid
                footer
                #endif
            }
            #if os(iOS)
            .padding(.leading, navigationInset)
            .padding(.bottom, 24)
            #else
            .padding(.leading, horizontalPadding + navigationInset)
            .padding(.trailing, horizontalPadding)
            .padding(.vertical, 24)
            #endif
        }
        .scrollClipDisabled()
    }

    var body: some View {
        browser
        .accessibilityIdentifier("home-row-browser")
        .mediaItemActionContext(.init(isWatchHistoryRow: model.preservesNextUpSuggestions))
        .task(id: LoadKey(query: model.query, snapshot: model.liveSnapshot)) {
            await model.load()
            if !Task.isCancelled { finishedOpeningLoad = true }
        }
        .task(id: moreRequest) {
            guard moreRequest > 0, !model.isLoading else { return }
            await model.load()
        }
        .task {
            for await notification in NotificationCenter.default.notifications(named: .mediaItemDidMutate) {
                if let mutation = MediaItemMutation.from(notification) { await model.applyMutation(mutation) }
            }
        }
        #if os(tvOS)
        .focusScope(entryFocusScope)
        .background {
            NativeFocusRegionObserver(isEnabled: !hasResolvedEntryFocus && !awaitsGridEntry) {
                hasResolvedEntryFocus = true
            }
        }
        #endif
        #if os(iOS)
        .background {
            ZStack {
                palette.backgroundBase.ignoresSafeArea()
                HomeAmbientMeshBackground(isActive: false)
            }
        }
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                filterControl.labelStyle(.iconOnly)
                sortControl.labelStyle(.iconOnly)
            }
            .plozziOSPageActions()
        }
        #endif
    }

    #if os(iOS)
    private var gridInset: CGFloat {
        PlozziOSMediaRailLayout.artworkAlignedInset(
            PlozziOSPageHeaderLayout.horizontalInset, metrics: metrics, cardStyle: cardStyle
        )
    }

    private var awaitsGrid: Bool {
        model.error == nil && (model.query != model.appliedQuery
            || (model.items.isEmpty && (model.isLoading || (!finishedOpeningLoad && model.hasMore))))
    }

    private var loadingGrid: some View {
        // Reserve only the viewport, not a scrollable page of speculative titles.
        Color.clear.containerRelativeFrame(.vertical)
            .overlay(alignment: .top) {
                LazyVGrid(columns: columns, alignment: .leading, spacing: metrics.gridSpacing) {
                    ForEach(0..<PageRequest.defaultLimit, id: \.self) { _ in
                        SkeletonCardView(style: model.style == .landscape ? .landscape : .poster)
                    }
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
    #endif

    private func requestMoreIfNeeded(_ item: MediaItem) {
        if finishedOpeningLoad, item.stablePresentationID == model.items.last?.stablePresentationID,
           model.hasMore, !model.isLoading, model.error == nil {
            moreRequest += 1
        }
    }

    @ViewBuilder private var mediaGrid: some View {
        if model.query == model.appliedQuery {
            LazyVGrid(columns: columns, alignment: .leading, spacing: metrics.gridSpacing) {
                ForEach(model.items, id: \.stablePresentationID) { item in
                    card(item)
                        #if os(tvOS)
                        .disabled(!hasResolvedEntryFocus && item.stablePresentationID != model.items.first?.stablePresentationID)
                        .prefersDefaultFocus(
                            !hasResolvedEntryFocus && item.stablePresentationID == model.items.first?.stablePresentationID,
                            in: entryFocusScope
                        )
                        #endif
                        .onAppear { requestMoreIfNeeded(item) }
                }
            }
            #if os(tvOS)
            .background {
                NativeFocusRegionObserver(isEnabled: !hasResolvedEntryFocus) { hasResolvedEntryFocus = true }
            }
            #endif
        }
    }

    private var footer: some View { browseFooter(loadsOnAppearance: true) }

    @ViewBuilder private func browseFooter(loadsOnAppearance: Bool) -> some View {
        if let error = model.error {
            VStack(alignment: .leading, spacing: 12) {
                Text(error.userMessage)
                Button("Retry") { moreRequest += 1 }
            }
        } else if model.isLoading || model.query != model.appliedQuery || (!finishedOpeningLoad && model.hasMore) {
            ProgressView().frame(maxWidth: .infinity)
        } else if model.hasMore {
            Button("Load more") { moreRequest += 1 }
                #if os(tvOS)
                .disabled(awaitsGridEntry)
                #endif
                .onAppear { if loadsOnAppearance { moreRequest += 1 } }
        } else if model.items.isEmpty {
            Text("No titles to show")
                .plozzForeground(.secondary)
        }
    }

    #if os(tvOS)
    private var awaitsGridEntry: Bool {
        !hasResolvedEntryFocus && model.error == nil && (model.isLoading || model.hasMore || !model.items.isEmpty)
    }
    #endif

    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        PlozzTheme.Metrics.screenPadding
        #else
        20
        #endif
    }

    private var title: Text {
        if let localized = model.localizedTitle {
            if let suffix = model.titleSuffix { return Text(localized) + Text(verbatim: suffix) }
            return Text(localized)
        }
        return Text(verbatim: model.title)
    }

    private var heading: some View {
        title.font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("home-row-browser-title")
    }

    private var sortControl: some View {
        Menu {
            HomeContentSortOptions(query: $model.query)
        } label: {
            Label {
                Text(model.query.sortTitle)
            } icon: {
                Image(systemName: "arrow.up.arrow.down")
            }
            #if os(iOS)
            .frame(minWidth: 44, minHeight: 44)
            #endif
        }
        .accessibilityLabel(Text("Sort: \(model.query.sortTitle)"))
        .accessibilityIdentifier("home-row-sort-menu")
    }

    private var filterControl: some View {
        BrowseFilterMenu(
            activeCount: model.query.activeFilterCount,
            summary: model.query.filterSummary(in: locale)
        ) {
            HomeContentFilterOptions(query: $model.query)
        }
        .accessibilityIdentifier("home-row-filter-menu")
    }

}
