#if canImport(SwiftUI)
import SwiftUI
import Observation
import CoreModels
import CoreUI
import FeatureHomeCore

#if os(tvOS)
import UIKit

@MainActor
@Observable
final class ShowcaseNavigationVisibility {
    static let transitionDuration: TimeInterval = 0.18
    var focusedRowID: String?

    func showsNavigation(in rowIDs: [String]) -> Bool {
        guard let focusedRowID, rowIDs.contains(focusedRowID) else { return true }
        return focusedRowID == rowIDs.first
    }
}

struct ShowcaseDetailsTopModifier: ViewModifier {
    let visibility: ShowcaseNavigationVisibility
    let rowIDs: [String]
    let visibleTop: CGFloat
    let hiddenTop: CGFloat
    @State private var clearanceReleased = false

    func body(content: Content) -> some View {
        let isVisible = visibility.showsNavigation(in: rowIDs)
        content.environment(
            \.focusHeroMinimumDetailsTop,
            isVisible ? visibleTop : hiddenTop
        )
        .environment(
            \.focusHeroVisibleDetailsTop,
            isVisible || !clearanceReleased ? visibleTop : hiddenTop
        )
        .task(id: isVisible) {
            if isVisible {
                clearanceReleased = false
            } else {
                try? await Task.sleep(for: .seconds(ShowcaseNavigationVisibility.transitionDuration))
                guard !Task.isCancelled else { return }
                clearanceReleased = true
            }
        }
    }
}

private struct ShowcaseNavigationVisibilityModifier: ViewModifier {
    let visibility: ShowcaseNavigationVisibility
    let isRecommended: Bool
    let rowIDs: [String]

    func body(content: Content) -> some View {
        let isVisible = !isRecommended || visibility.showsNavigation(in: rowIDs)
        content
            .opacity(isVisible ? 1 : 0)
            .disabled(!isVisible)
            .accessibilityHidden(!isVisible)
            .animation(.easeOut(duration: ShowcaseNavigationVisibility.transitionDuration), value: isVisible)
    }
}
#endif

public struct LibraryBrowseView: View {
    @State private var viewModel: LibraryBrowseViewModel
    #if os(tvOS)
    @State private var showcaseNavigation = ShowcaseNavigationVisibility()
    @State private var showcaseHeaderBottom: CGFloat = 0
    @State private var isFrontmost = false
    #endif
    @State private var artworkPrefetch = ArtworkPrefetchTracker()
    @Environment(\.scenePhase) private var scenePhase
    @State private var railFocusedLetter: String?
    @State private var railHasRevealed = false
    #if os(tvOS)
    @State private var nativeScrollTarget = NativeLibraryScrollTarget()
    @Environment(LibraryPresentationSettingsModel.self) private var profilePresentation: LibraryPresentationSettingsModel?
    private var layout: LibraryPresentationSettingsModel { profilePresentation ?? viewModel.presentation }
    @State private var previewIndex = 0
    #endif
    private let title: Text
    private let isNavigationRoot: Bool
    private let spoilerSettings: SpoilerSettings
    private let continueWatchingShowsSeriesArtwork: Bool
    private let continueWatchingLayout: ContinueWatchingCardLayout
    private let onSelect: (MediaItem) -> Void
    private let onSelectAtIndex: ((MediaItem, VideoPlaylistPlaybackOrigin?) -> Void)?

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.plozzNavigationStyle) private var navigationStyle
    @Environment(\.plozzTopNavigationScroll) private var topNavigationScroll
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(ShareScanStatusModel.self) private var shareScanStatus: ShareScanStatusModel?

    private var contentLeadingPadding: CGFloat {
        HomeLayout.horizontalPadding + navigationContentInset
    }

    private var gridLeadingPadding: CGFloat {
        metrics.cardRowLeadingPadding(contentLeadingPadding, cardStyle: cardStyle)
    }

    private var gridTrailingPadding: CGFloat {
        metrics.cardRowLeadingPadding(HomeLayout.horizontalPadding, cardStyle: cardStyle)
    }

    private var isEntryContentPending: Bool {
        if viewModel.contentMode == .recommended {
            if case .idle = viewModel.recommendationState { return true }
            return viewModel.recommendationState.isLoading
        }
        if case .idle = viewModel.state { return true }
        return viewModel.state.isLoading
    }

    public init(
        viewModel: LibraryBrowseViewModel,
        title: Text,
        isNavigationRoot: Bool = false,
        spoilerSettings: SpoilerSettings = .default,
        continueWatchingShowsSeriesArtwork: Bool = true,
        continueWatchingLayout: ContinueWatchingCardLayout = .landscape,
        onSelect: @escaping (MediaItem) -> Void,
        onSelectAtIndex: ((MediaItem, VideoPlaylistPlaybackOrigin?) -> Void)? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        self.title = title
        self.isNavigationRoot = isNavigationRoot
        self.spoilerSettings = spoilerSettings
        self.continueWatchingShowsSeriesArtwork = continueWatchingShowsSeriesArtwork
        self.continueWatchingLayout = continueWatchingLayout
        self.onSelect = onSelect
        self.onSelectAtIndex = onSelectAtIndex
    }

    public var body: some View {
        #if os(tvOS)
        NativeLibraryFocusHost(scrollTarget: nativeScrollTarget, content: libraryContent)
            .environment(\.plozzTopNavigationScroll, isNavigationRoot ? topNavigationScroll : nil)
            .ignoresSafeArea(.container, edges: [.vertical, .trailing])
            .toolbar(isNavigationRoot ? .automatic : .hidden, for: .tabBar)
        #else
        libraryContent
        #endif
    }

    private var libraryContent: some View {
        let columns = viewModel.gridStyle == .landscape
            ? Array(metrics.libraryPosterColumns.prefix(max(1, metrics.libraryPosterColumns.count / 2)))
            : metrics.libraryPosterColumns
        let generation = viewModel.contentGeneration
        return ZStack {
            if viewModel.contentMode == .recommended {
                recommendedContent
            } else {
                ContentStateView(
                    state: viewModel.state,
                    emptyMessage: viewModel.emptyMessage,
                    errorMessage: viewModel.queryMessage,
                    errorServers: viewModel.errorServers,
                    errorReport: viewModel.browseDiagnostic.map(PlaybackDiagnosticReport.library),
                    onRetry: { Task { await viewModel.loadFirstPage() } },
                    loadingContent: {
                        if let progress = viewModel.collectionProgress {
                            LibraryCollectionLoadingView(progress: progress) {
                                Task { await viewModel.loadFirstPage() }
                            }
                        } else if let progress = viewModel.queryProgress {
                            LibraryQueryPreparationView(progress: progress) { Task { await viewModel.cancelIndex() } }
                        } else if viewModel.isMediaShare || viewModel.browseScope == .collectionMembers {
                            LibraryBrowseLoadingView()
                        } else {
                            LoadingMessagesView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                ) { total in
                    #if os(tvOS)
                    if layout.settings.usesTVList {
                        mediaList(total: total, generation: generation)
                    } else if focusStyle.usesSystemEffect {
                        nativeGrid(total: total, generation: generation)
                    } else {
                        swiftUIGrid(total: total, generation: generation, columns: columns)
                    }
                    #else
                    swiftUIGrid(total: total, generation: generation, columns: columns)
                    #endif
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationEntryFocus(isEntryContentPending ? .pending : nil)
        .environment(\.plozzCardCaptionView, gridCaptionView)
        .environment(\.plozzArtworkArea, nil)
        .toolbar(isNavigationRoot ? .automatic : .hidden, for: .tabBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            #if os(tvOS)
            NativeLibraryScrollingHeader(
                scrollTarget: nativeScrollTarget,
                content: navigationHeader
                    .padding(.vertical, PlozzTheme.Spacing.large)
            )
            .padding(.top, headerTopClearance)
            .onGeometryChange(for: CGFloat.self) { geometry in
                geometry.frame(in: .global).maxY
            } action: { headerBottom in
                showcaseHeaderBottom = headerBottom
            }
            .modifier(
                ShowcaseNavigationVisibilityModifier(
                    visibility: showcaseNavigation,
                    isRecommended: viewModel.contentMode == .recommended,
                    rowIDs: viewModel.visibleRecommendedRows(viewModel.recommendationState.value ?? []).map(\.id)
                )
            )
            #else
            navigationHeader
                .padding(.vertical, PlozzTheme.Spacing.large)
            #endif
        }
        .safeAreaInset(edge: .bottom) {
            if viewModel.collectionScanIncomplete, viewModel.state.value != nil, viewModel.pageError == nil,
               viewModel.contentMode == .collections {
                LibraryCollectionLoadingView(progress: viewModel.collectionProgress) {
                    Task { await viewModel.loadFirstPage() }
                }
                .padding()
            }
            if viewModel.contentMode == .recommended, let error = viewModel.recommendationError,
               viewModel.recommendationState.value != nil {
                VStack(alignment: .leading, spacing: 12) {
                    InlineErrorMessage(Text(error.userMessage))
                    ContentFailureActions(report: viewModel.recommendationDiagnostic.map(PlaybackDiagnosticReport.library)) {
                        Task { await viewModel.loadRecommendations() }
                    }
                }
                .padding()
            }
            if viewModel.contentMode != .recommended, let error = viewModel.pageError {
                VStack(alignment: .leading, spacing: PlozzTheme.Spacing.large) {
                    if viewModel.collectionScanIncomplete {
                        Text("Some collections haven't been checked yet. The list is incomplete.")
                    }
                    Text(viewModel.queryMessage ?? error.userMessage)
                        .plozzForeground(.secondary)
                    ContentFailureActions(report: viewModel.browseDiagnostic.map(PlaybackDiagnosticReport.library)) {
                        Task { await viewModel.retryFailedPages() }
                    }
                }
                .padding()
            }
        }
        .task { await viewModel.loadFirstPageIfNeeded() }
        .task(id: viewModel.availableContentModes) { await viewModel.reconcileContentMode() }
        .background {
            LibraryAlphabetFeedback(letter: viewModel.alphabet.jumpingTo, message: viewModel.alphabet.message)
        }
        .onDisappear {
            viewModel.cancelPendingQuery()
            artworkPrefetch.isActive = false
            artworkPrefetch.reset()
        }
        .onChange(of: viewModel.contentGeneration) { _, _ in artworkPrefetch.reset() }
        .onChange(of: artworkPolicy.settings.preference(in: gridCaptionView.artworkArea)) { _, _ in
            prefetchArtwork(aheadFrom: viewModel.topVisibleIndex ?? 0)
        }
        .onChange(of: metrics.libraryPosterColumns.count) { _, _ in
            artworkPrefetch.reset()
            prefetchArtwork(aheadFrom: viewModel.topVisibleIndex ?? 0)
        }
        .onChange(of: scenePhase) { _, phase in
            artworkPrefetch.reset()
            if phase == .active { prefetchArtwork(aheadFrom: viewModel.topVisibleIndex ?? 0) }
        }
        .onChange(of: viewModel.contentMode) { _, _ in
            railFocusedLetter = nil
            railHasRevealed = false
            artworkPrefetch.reset()
            #if os(tvOS)
            nativeScrollTarget.moveHeader(with: 0)
            #endif
        }
        .onAppear {
            MainThreadStallProbe.context = "library"
            artworkPrefetch.isActive = true
            prefetchArtwork(aheadFrom: viewModel.topVisibleIndex ?? 0)
            #if os(tvOS)
            isFrontmost = true
            #endif
        }
        #if os(tvOS)
        .onDisappear { isFrontmost = false }
        .onChange(of: layout.settings.usesTVList) { _, _ in
            previewIndex = 0
            railHasRevealed = false
            nativeScrollTarget.moveHeader(with: 0)
        }
        .onChange(of: viewModel.contentGeneration) { _, _ in previewIndex = 0 }
        #endif
        .background {
            if viewModel.isMediaShare {
                ShareCatalogRefreshObserver(
                    shareID: viewModel.sourceServerID,
                    status: shareScanStatus
                ) {
                    await viewModel.refreshAfterCatalogChange()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            if let mutation = MediaItemMutation.from(note) {
                viewModel.applyWatchedState(mutation)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryTitleWatchStateDidCommit)) { note in
            if let commit = note.object as? LibraryTitleWatchCommit {
                viewModel.watchWriteDidCommit(commit)
            }
        }
        .task {
            guard BrowseDiagnostics.isEnabled else { return }
            BrowseDiagnostics.event("screen browse+")
            let sampler = BrowseDiagnostics.startSampler(label: "browse") {
                let decoded = ArtworkImageCache.shared.currentStats()
                let responses = ArtworkSession.cacheUsage()
                let mb = Double(1024 * 1024)
                return (
                    count: decoded.count,
                    decodedMB: decoded.costMB,
                    responseMemoryMB: Double(responses.memoryBytes) / mb,
                    responseDiskMB: Double(responses.diskBytes) / mb
                )
            }
            defer {
                sampler?.cancel()
                BrowseDiagnostics.event("screen browse-")
            }
            while !Task.isCancelled { try? await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        #if os(tvOS)
        .ignoresSafeArea(.container, edges: .top)
        #endif
    }

    #if os(tvOS)
    private var headerTopClearance: CGFloat {
        let overscan = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.safeAreaInsets.top ?? 60
        let hasNativeHeader = navigationStyle == .sidebar || (isNavigationRoot && navigationStyle == .tabBar)
        return overscan + (hasNativeHeader ? 60 : 0)
    }
    #endif

    private var recommendedContent: some View {
        ContentStateView(
            state: viewModel.recommendationState,
            emptyMessage: viewModel.emptyMessage,
            errorServers: viewModel.errorServers,
            errorReport: viewModel.recommendationDiagnostic.map(PlaybackDiagnosticReport.library),
            onRetry: { Task { await viewModel.loadRecommendations() } }
        ) { loaded in
            let sections = viewModel.visibleRecommendedRows(loaded)
            if sections.isEmpty {
                ContentUnavailableView(
                    "No visible rows", systemImage: "rectangle.grid.1x2",
                    description: Text("Show rows in Settings > Screens & Navigation > Customize Libraries.")
                )
            } else {
                #if os(tvOS)
                recommendedShowcase(sections)
                #else
                recommendedRows(sections)
                #endif
            }
        }
    }

    private func recommendedRows(_ sections: [LibrarySection]) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
                ForEach(sections) { section in
                    recommendedRow(section)
                }
            }
            .padding(.top, PlozzTheme.Spacing.large)
            .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
        }
    }

    private func recommendedCardStyle(_ section: LibrarySection) -> PosterCardView.Style {
        section.id == "continueWatching"
            ? continueWatchingLayout.cardStyle
            : (section.style.forMediaGroup(section.items) == .poster ? .poster : .landscape)
    }

    private func recommendedRowArtworkArea(_ section: LibrarySection) -> ArtworkArea {
        section.id == "continueWatching" ? .continueWatching : .recommended
    }

    private func recommendedRow(_ section: LibrarySection) -> some View {
        MediaRowView(
            title: section.displayName,
            items: section.items,
            style: recommendedCardStyle(section),
            spoilerSettings: spoilerSettings,
            showsSeriesArtwork: section.id == "continueWatching" && continueWatchingShowsSeriesArtwork,
            showsResumeChip: section.id == "continueWatching",
            onSelect: onSelect
        )
        .adaptingPersonalVideoSlots(section.id != "continueWatching")
        .mediaItemActionContext(.init(isWatchHistoryRow: section.isWatchHistory))
        .environment(\.plozzArtworkArea, recommendedRowArtworkArea(section))
        .navigationEntryFocus(.content)
    }

    #if os(tvOS)
    private func recommendedShowcase(_ sections: [LibrarySection]) -> some View {
        let rows = sections.map { section in
            FocusHeroRow(
                id: section.id,
                itemIDs: section.items.map(\.stablePresentationID),
                leadItem: section.items.first,
                items: section.items,
                cardArtwork: recommendedCardStyle(section) == .landscape
                    ? { PosterCardView.leadingLandscapeArtwork(
                        for: $0,
                        showsSeriesArtwork: section.id == "continueWatching" && continueWatchingShowsSeriesArtwork,
                        presentationPolicy: artworkPolicy.forArea(recommendedRowArtworkArea(section))
                    ) } : nil
            )
        }
        let sectionsByID = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0) })
        return FocusHeroHomeView(
            rows: rows,
            settings: viewModel.presentation.settings.showcaseSettings,
            spoilerSettings: spoilerSettings,
            navigationStyle: .tabBar,
            isFrontmost: isFrontmost,
            minimumDetailsTop: showcaseHeaderBottom,
            onReturnToTop: { showcaseNavigation.focusedRowID = nil }
        ) { row, reporter in
            if let section = sectionsByID[row.id] {
                MediaRowView(
                    title: section.displayName,
                    items: section.items,
                    style: recommendedCardStyle(section),
                    spoilerSettings: spoilerSettings,
                    showsSeriesArtwork: section.id == "continueWatching" && continueWatchingShowsSeriesArtwork,
                    onFocusEntered: {
                        reporter.entered()
                        showcaseNavigation.focusedRowID = row.id
                    },
                    onFocusChange: { item in
                        if let item { reporter.focusedItem(item) }
                    },
                    onCardFocused: { item in
                        reporter.cardFocused(item)
                        showcaseNavigation.focusedRowID = row.id
                    },
                    showsResumeChip: section.id == "continueWatching",
                    onSelect: onSelect
                )
                .adaptingPersonalVideoSlots(section.id != "continueWatching")
                .mediaItemActionContext(.init(isWatchHistoryRow: section.isWatchHistory))
                .environment(\.plozzArtworkArea, recommendedRowArtworkArea(section))
                .navigationEntryFocus(.content)
            }
        }
        .ignoresSafeArea(.container, edges: .trailing)
        .modifier(ShowcaseDetailsTopModifier(
            visibility: showcaseNavigation, rowIDs: rows.map(\.id),
            visibleTop: showcaseHeaderBottom,
            hiddenTop: headerTopClearance + PlozzTheme.Spacing.large
        ))
    }
    #endif

    #if os(tvOS)
    private func mediaList(total: Int, generation: Int) -> some View {
        LibraryGridFocus { focusedIndex in
            mediaList(total: total, generation: generation, focusedIndex: focusedIndex)
        }
    }

    private func mediaList(total: Int, generation: Int, focusedIndex: FocusState<Int?>.Binding) -> some View {
        ScrollViewReader { proxy in
            TVMediaList(
                item: viewModel.slot(at: previewIndex < total ? previewIndex : 0)?.item,
                spoilers: spoilerSettings, leading: contentLeadingPadding, trailing: HomeLayout.horizontalPadding
            ) {
                scanBanner
            } rows: {
                ForEach(0..<total, id: \.self) { index in
                    VStack {
                        if let item = viewModel.slot(at: index)?.item {
                            TVMediaListRow(item: item, spoilers: spoilerSettings) { select(item, at: index) }
                                .focused(focusedIndex, equals: index)
                                .onAppear {
                                    if let target = viewModel.alphabet.destination, target.focusesItem, target.index == index {
                                        focusedIndex.wrappedValue = index
                                    }
                                }
                        } else {
                            ProgressView().frame(height: 54)
                        }
                    }
                    .id(index)
                    .task(id: generation) { await viewModel.itemAppeared(at: index, generation: generation) }
                    .onDisappear { viewModel.itemDisappeared(at: index, generation: generation) }
                }
            } footer: {
                EmptyView()
            }
            .scrollsTopNavigation()
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in
                nativeScrollTarget.moveHeader(with: offset)
            }
            .onChange(of: focusedIndex.wrappedValue) { _, index in
                guard let index else { return }
                previewIndex = index
                if let target = viewModel.alphabet.destination, target.index == index {
                    viewModel.alphabet.completeDestination(target.id)
                }
            }
            .onChange(of: viewModel.alphabet.destination) { _, target in
                guard let target else { return }
                proxy.scrollTo(target.index, anchor: .top)
                previewIndex = target.index
                if target.focusesItem { focusedIndex.wrappedValue = target.index }
            }
        }
        .id(viewModel.contentMode)
        .overlay(alignment: .trailing) {
            LibraryRailLayer(
                viewModel: viewModel, railFocusedLetter: $railFocusedLetter,
                railHasRevealed: $railHasRevealed, revealThreshold: railRevealThreshold
            )
        }
        .overlay {
            if let letter = railFocusedLetter { LetterJumpBubble(letter: letter).allowsHitTesting(false) }
        }
    }

    private func nativeGrid(total: Int, generation: Int) -> some View {
        NativeLibraryGrid(
            viewModel: viewModel, total: total, generation: generation,
            spoilerSettings: spoilerSettings,
            leadingInset: gridLeadingPadding, trailingInset: gridTrailingPadding,
            scrollTarget: nativeScrollTarget,
            hidesScrollIndicator: isRailVisible,
            header: scanBanner,
            onSelect: { item, index in select(item, at: index) },
            onLoaded: { prefetchArtwork(aheadFrom: $0) },
            onScroll: { updateArtworkDirection(at: $0) }
        )
        .overlay(alignment: .trailing) {
            LibraryRailLayer(
                viewModel: viewModel, railFocusedLetter: $railFocusedLetter,
                railHasRevealed: $railHasRevealed, revealThreshold: railRevealThreshold
            )
        }
        .overlay {
            if let letter = railFocusedLetter {
                LetterJumpBubble(letter: letter).allowsHitTesting(false)
            }
        }
        .onChange(of: viewModel.showsLetterRail) { _, shows in
            if !shows { railHasRevealed = false }
        }
        .onChange(of: viewModel.alphabet.destination) { _, destination in
            if let destination {
                nativeScrollTarget.scroll(to: destination.index, focusesItem: destination.focusesItem)
            }
        }
    }
    #endif

    private func select(_ item: MediaItem, at index: Int) {
        if let onSelectAtIndex {
            onSelectAtIndex(item, viewModel.playlistOrigin(at: index))
        } else {
            onSelect(item)
        }
    }

    private func swiftUIGrid(total: Int, generation: Int, columns: [GridItem]) -> some View {
        LibraryGridFocus { focusedIndex in
            swiftUIGrid(total: total, generation: generation, columns: columns, focusedIndex: focusedIndex)
        }
    }

    private func swiftUIGrid(
        total: Int, generation: Int, columns: [GridItem], focusedIndex: FocusState<Int?>.Binding
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
                    scanBanner
                    LazyVGrid(columns: columns, spacing: metrics.gridSpacing) {
                        ForEach(0..<total, id: \.self) { index in
                            LibraryGridCell(
                                slot: viewModel.slot(at: index),
                                index: index,
                                generation: generation,
                                spoilerSettings: spoilerSettings,
                                style: viewModel.gridStyle == .landscape ? .landscape : .poster,
                                focusRequest: viewModel.alphabet.destination.flatMap {
                                    $0.focusesItem && $0.index == index ? $0.id : nil
                                },
                                onFocusRequestHandled: viewModel.alphabet.completeDestination,
                                onSelect: { select($0, at: index) },
                                onAppear: { idx in
                                    await viewModel.itemAppeared(at: idx, generation: generation)
                                    guard !Task.isCancelled, generation == viewModel.contentGeneration else { return }
                                    prefetchArtwork(aheadFrom: idx)
                                },
                                onDisappear: { viewModel.itemDisappeared(at: $0, generation: generation) }
                            )
                            .id(index)
                            .focused(focusedIndex, equals: index)
                            .navigationEntryFocus(.content)
                        }

                    }
                    .padding(.leading, gridLeadingPadding)
                    .padding(.trailing, gridTrailingPadding)
                    .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
                    .focusSection()
                    .id(viewModel.contentMode)
                }
                .padding(.top, PlozzTheme.Spacing.large)
                #if canImport(UIKit)
                // The indicator hider needs a scroll view ancestor and must stay
                // mounted offscreen, so attach it to the scroll content rather than
                // a lazy child.
                .background(
                    ScrollIndicatorHider(hidden: isRailVisible)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                )
                #endif
            }
            .scrollClipDisabled()
            .scrollsTopNavigation()
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y + $0.contentInsets.top
            } action: { _, offset in
                updateArtworkDirection(at: offset)
                #if os(tvOS)
                nativeScrollTarget.moveHeader(with: offset)
                #endif
            }
            .overlay(alignment: .trailing) {
                LibraryRailLayer(
                    viewModel: viewModel,
                    railFocusedLetter: $railFocusedLetter,
                    railHasRevealed: $railHasRevealed,
                    revealThreshold: railRevealThreshold
                )
            }
            .overlay(alignment: .center) {
                if let letter = railFocusedLetter {
                    LetterJumpBubble(letter: letter)
                        .transition(.scale.combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.15), value: railFocusedLetter)
            .onChange(of: viewModel.showsLetterRail) { _, shows in
                if !shows { railHasRevealed = false }
            }
            .onChange(of: viewModel.alphabet.destination) { _, destination in
                if let destination {
                    proxy.scrollTo(destination.index, anchor: .top)
                    if destination.focusesItem, viewModel.item(at: destination.index)?.kind == .folder {
                        focusedIndex.wrappedValue = destination.index
                    }
                }
            }
        }
        .id(viewModel.contentMode)
    }

    private var isRailVisible: Bool { viewModel.showsLetterRail && railHasRevealed }

    private var railRevealThreshold: Int { max(1, metrics.libraryPosterColumns.count) * 2 }

    private var navigationHeader: some View {
        HStack {
            if viewModel.availableContentModes.count > 1 {
                LibraryContentModeControl(viewModel: viewModel)
                    .layoutPriority(1)
            } else {
                title
                    .font(.largeTitle.bold())
                    .layoutPriority(1)
            }
            Spacer(minLength: PlozzTheme.Spacing.large)
            if viewModel.contentMode != .recommended {
                #if os(tvOS)
                TVBrowseLayoutButton(presentation: layout)
                #endif
                if let library = viewModel.fileBrowserLibrary {
                    LibraryFileBrowseButton(library: library, onSelect: onSelect)
                }
            }
            if !viewModel.availableSortFields.isEmpty {
                BrowseQueryControls {
                    if viewModel.showsFilterMenu {
                        LibraryFilterMenu(
                            filters: viewModel.filters, capabilities: viewModel.queryCapabilities, facets: viewModel.queryFacets,
                            isLoading: viewModel.facetsLoading, hasError: viewModel.facetsError != nil,
                            onChange: { value in Task { await viewModel.setFilters(value) } },
                            onLoadFacets: { await viewModel.loadQueryFacetsIfNeeded() },
                            onRetry: { Task { await viewModel.loadQueryFacetsIfNeeded(retry: true) } }
                        )
                    }
                    sortControl
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
            }
        }
        .lineLimit(1)
        .padding(.leading, contentLeadingPadding)
        .padding(.trailing, HomeLayout.horizontalPadding)
        .focusSection()
    }

    @ViewBuilder
    private var scanBanner: some View {
        if viewModel.isMediaShare {
            ShareScanProgressBanner(
                status: shareScanStatus,
                shareID: viewModel.sourceServerID
            )
            .padding(.leading, contentLeadingPadding)
            .padding(.trailing, HomeLayout.horizontalPadding)
            .padding(.vertical, Self.scanBannerVerticalGap)
        }
    }

    private static let scanBannerVerticalGap: CGFloat = PlozzTheme.Spacing.large

    private var sortControl: some View {
        BrowseSortMenu(sort: viewModel.sort, fields: viewModel.availableSortFields) { sort in
            Task { await viewModel.setSort(sort) }
        }
        .accessibilityIdentifier("library-sort-menu")
    }

    private var gridCaptionView: CardCaptionView {
        viewModel.browseScope.cardCaptionView(for: viewModel.contentMode)
    }

    private func prefetchArtwork(aheadFrom index: Int) {
        #if canImport(UIKit)
        guard artworkPrefetch.isActive, scenePhase == .active,
              viewModel.contentMode != .recommended,
              index >= 0, index < viewModel.totalCount else { return }
        let tracker = artworkPrefetch
        let style: PosterCardView.Style = viewModel.gridStyle == .landscape ? .landscape : .poster
        let policy = artworkPolicy.forArea(gridCaptionView.artworkArea)
        let range = tracker.indices(
            aheadFrom: index, total: viewModel.totalCount,
            columns: metrics.libraryPosterColumns.count, generation: viewModel.contentGeneration
        )
        tracker.window.update(range.flatMap { candidateIndex in
            guard let candidate = viewModel.item(at: candidateIndex) else {
                return [ArtworkPrefetchWindow.Request]()
            }
            return candidate.artworkCandidates(for: style, policy: policy).prefix(2).compactMap {
                ArtworkImageCache.shared.prefetchRequest(
                    for: $0, variant: style == .poster ? .posterCard : .landscapeCard
                )
            }
        })
        #endif
    }

    private func updateArtworkDirection(at offset: CGFloat) {
        if artworkPrefetch.updateDirection(at: offset) {
            prefetchArtwork(aheadFrom: viewModel.topVisibleIndex ?? 0)
        }
    }
}

private struct LibraryContentModeControl: View {
    let viewModel: LibraryBrowseViewModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(viewModel.availableContentModes, id: \.self) { mode in
                let isSelected = viewModel.contentMode == mode
                Button {
                    Task { await viewModel.setContentMode(mode) }
                } label: {
                    Text(mode.displayName)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                }
                .buttonStyle(SegmentedPillStyle(
                    isSelected: isSelected
                ))
                .accessibilityValue(isSelected ? Text("Selected") : Text(verbatim: ""))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("library-content-mode-\(mode.rawValue)")
            }
        }
        .segmentedPillTrack()
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
        .accessibilityIdentifier("library-content-mode")
    }
}

private struct LibraryFileBrowseButton: View {
    let library: MediaLibrary
    let onSelect: (MediaItem) -> Void

    var body: some View {
        Button("Browse Files", systemImage: "folder") {
            var root = MediaItem(id: library.id, title: library.title, kind: .folder)
            if let accountID = library.sourceAccountID {
                root = root.taggingSource(accountID)
            }
            onSelect(root)
        }
    }
}

private struct LibraryBrowseLoadingView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: PlozzTheme.Spacing.large) {
            ProgressView("Loading library…")
            Button("Back") { dismiss() }
                .plozzActionButton()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LibraryGridCell: View {
    let slot: LibrarySlot?
    let index: Int
    let generation: Int
    let spoilerSettings: SpoilerSettings
    var style: PosterCardView.Style = .poster
    let focusRequest: UUID?
    let onFocusRequestHandled: (UUID) -> Void
    let onSelect: (MediaItem) -> Void
    let onAppear: (Int) async -> Void
    let onDisappear: (Int) -> Void

    var body: some View {
        Group {
            if let item = slot?.item {
                if item.kind == .folder {
                    MediaFolderCardLabel(item: item, style: style) {
                        onSelect(item)
                    }
                } else {
                    PosterCardView(
                        item: item,
                        style: style,
                        spoilerSettings: spoilerSettings,
                        focusRequest: focusRequest,
                        onFocusRequestHandled: {
                            if let focusRequest { onFocusRequestHandled(focusRequest) }
                        }
                    ) {
                        onSelect(item)
                    }
                }
            } else {
                PosterPlaceholderView(style: style)
            }
        }
        .task(id: generation) { await onAppear(index) }
        .onDisappear { onDisappear(index) }
    }
}

private struct PosterPlaceholderView: View {
    var style: PosterCardView.Style = .poster
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: PlozzTheme.Metrics.posterArtCornerRadius, style: .continuous)
                .fill(palette.fill)
                .aspectRatio(style == .poster ? 2.0 / 3.0 : 16.0 / 9.0, contentMode: .fit)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 2) {
                Text("Loading").font(.headline)
                Text(verbatim: " ").font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .redacted(reason: .placeholder)
        }
        .padding(10)
    }
}

@MainActor
final class ArtworkPrefetchTracker {
    var isActive = false
    #if canImport(UIKit)
    let window: ArtworkPrefetchWindow

    init(limiter: ConcurrencyLimiter = ArtworkSession.warmLimiter) {
        window = ArtworkPrefetchWindow(limiter: limiter)
    }
    #endif
    private(set) var forward = true
    private var viewportPosition: CGFloat?
    private var anchor: Int?
    private var generation: Int?
    private var columns: Int?

    /// Cells can finish loading out of order, so their completion order cannot establish scroll
    /// direction.
    @discardableResult
    func updateDirection(at position: CGFloat) -> Bool {
        defer { viewportPosition = position }
        guard let viewportPosition, position != viewportPosition else { return false }
        let nextForward = position > viewportPosition
        guard forward != nextForward else { return false }
        forward = nextForward
        anchor = nil
        return true
    }

    func indices(aheadFrom index: Int, total: Int, columns: Int, generation: Int) -> [Int] {
        if self.generation != generation || self.columns != columns {
            reset()
            self.generation = generation
            self.columns = columns
        }
        guard total > 0, index >= 0, index < total else { return [] }
        let anchor = min(total - 1, self.anchor.map { forward ? max($0, index) : min($0, index) } ?? index)
        self.anchor = anchor
        let lookahead = max(1, columns) * 2
        return forward
            ? Array(anchor...min(anchor + lookahead, total - 1))
            : Array((max(0, anchor - lookahead)...anchor).reversed())
    }

    func reset() {
        #if canImport(UIKit)
        window.cancelAll()
        #endif
        anchor = nil
        generation = nil
        columns = nil
        viewportPosition = nil
        forward = true
    }
}

private struct LibraryGridFocus<Content: View>: View {
    @ViewBuilder let content: (FocusState<Int?>.Binding) -> Content
    @FocusState private var index: Int?

    var body: some View { content($index) }
}
private struct LibraryRailLayer: View {
    let viewModel: LibraryBrowseViewModel
    @Binding var railFocusedLetter: String?
    @Binding var railHasRevealed: Bool
    let revealThreshold: Int

    private var isRailVisible: Bool { viewModel.showsLetterRail && railHasRevealed }

    private var currentLetter: String? {
        if let railFocusedLetter { return railFocusedLetter }
        return viewModel.alphabet.jumpingTo ?? viewModel.alphabet.positionLetter
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if isRailVisible {
                Group {
                    #if os(tvOS)
                    LibraryLetterRailView(
                        entries: viewModel.letterEntries,
                        currentLetter: currentLetter,
                        layoutLetter: currentLetter ?? viewModel.alphabet.lastKnownPositionLetter,
                        isLoading: viewModel.alphabet.isPositionLoading || viewModel.alphabet.jumpingTo != nil,
                        focusedLetter: $railFocusedLetter,
                        onScrollToLetter: { entry in
                            viewModel.beginLetterJump(entry.letter, focusesItem: false)
                        }
                    )
                    #else
                    LibraryLetterRail(
                        entries: viewModel.letterEntries,
                        currentLetter: currentLetter,
                        layoutLetter: currentLetter ?? viewModel.alphabet.lastKnownPositionLetter,
                        isLoading: viewModel.alphabet.isPositionLoading || viewModel.alphabet.jumpingTo != nil,
                        focusedLetter: $railFocusedLetter,
                        onScrollToLetter: { entry in
                            viewModel.beginLetterJump(entry.letter, focusesItem: false)
                        }
                    )
                    .equatable()
                    #endif
                }
                .offset(x: 54, y: -40)
            }
        }
        .onChange(of: viewModel.topVisibleIndex) { _, _ in revealRailIfNeeded() }
        .onChange(of: viewModel.showsLetterRail) { _, _ in revealRailIfNeeded() }
    }

    private func revealRailIfNeeded() {
        guard viewModel.showsLetterRail, !railHasRevealed,
              let index = viewModel.topVisibleIndex, index >= revealThreshold else { return }
        withAnimation(.easeOut(duration: 0.25)) { railHasRevealed = true }
    }
}

#if !os(tvOS)
private struct LibraryLetterRail: View, Equatable {
    let entries: [LibraryLetterIndexEntry]
    let currentLetter: String?
    let layoutLetter: String?
    let isLoading: Bool
    @Binding var focusedLetter: String?
    let onScrollToLetter: (LibraryLetterIndexEntry) -> Void

    @FocusState private var focus: String?
    @Namespace private var bubbleNamespace

    static func == (lhs: LibraryLetterRail, rhs: LibraryLetterRail) -> Bool {
        lhs.currentLetter == rhs.currentLetter && lhs.layoutLetter == rhs.layoutLetter
            && lhs.entries == rhs.entries && lhs.isLoading == rhs.isLoading
    }

    var body: some View {
        let activeIndex = activeIndex
        return VStack(spacing: 2) {
            ForEach(Array(entries.enumerated()), id: \.element.letter) { index, entry in
                let isActive = entry.letter == currentLetter
                let magnification = magnification(forRowAt: index, activeIndex: activeIndex)
                Button {
                    onScrollToLetter(entry)
                } label: {
                    Text(entry.letter)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(
                    LetterRailButtonStyle(isCurrent: isActive, magnification: magnification,
                                          showsMagnification: currentLetter != nil)
                )
                .background {
                    if isActive {
                        LetterRailBubble()
                            .padding(.horizontal, -9)
                            .padding(.vertical, -5)
                            .matchedGeometryEffect(id: "activeLetterBubble", in: bubbleNamespace)
                    }
                }
                .opacity(currentLetter == nil ? 1 : opacity(forMagnification: magnification))
                .overlay(alignment: .trailing) {
                    if isActive, isLoading {
                        ProgressView()
                            .scaleEffect(0.45)
                            .frame(width: 14, height: 14)
                            .offset(x: 24)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityValue(isActive && isLoading ? Text("Loading") : Text(verbatim: ""))
                .accessibilityAddTraits(isActive ? .isSelected : [])
                .zIndex(isActive ? 1 : 0)
                .focused($focus, equals: entry.letter)
            }
        }
        .padding(.vertical, PlozzTheme.Spacing.small)
        .frame(width: 64)
        .overlay(alignment: .leading) {
            if isLoading, currentLetter == nil {
                ProgressView()
                    .accessibilityLabel("Loading titles")
                    .frame(width: 24, height: 24)
                    .padding(10)
                    .plozzSurface(.overlay, cornerRadius: 22)
                    .offset(x: -48)
                    .allowsHitTesting(false)
            }
        }
        .animation(focus != nil ? .smooth(duration: 0.32) : .smooth(duration: 0.2), value: currentLetter)
        .animation(.snappy(duration: 0.26, extraBounce: 0.12), value: focus)
        .focusSection()
        .onChange(of: focus) { _, newValue in
            focusedLetter = newValue
            guard let newValue,
                  let entry = entries.first(where: { $0.letter == newValue }),
                  entry.startIndex != nil else { return }
            onScrollToLetter(entry)
        }
        .task(id: focus) {
            guard let focus, let entry = entries.first(where: { $0.letter == focus }),
                  entry.startIndex == nil else { return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            onScrollToLetter(entry)
        }
    }

    private var activeIndex: Int? {
        guard let layoutLetter else { return nil }
        return entries.firstIndex { $0.letter == layoutLetter }
    }

    private let railBase: CGFloat = 0.8

    private var railPeak: CGFloat { focus != nil ? 1.3 : 0.9 }

    private func magnification(forRowAt index: Int, activeIndex: Int?) -> CGFloat {
        guard let activeIndex else { return railBase }
        let spread = 3.5
        let distance = Double(abs(index - activeIndex))
        guard distance <= spread else { return railBase }
        let t = 1 - distance / spread
        let eased = t * t * (3 - 2 * t) // smoothstep for a soft dock falloff
        return railBase + railPeak * CGFloat(eased)
    }

    private func opacity(forMagnification magnification: CGFloat) -> Double {
        guard railPeak > 0 else { return 1 }
        let t = min(1, max(0, Double((magnification - railBase) / railPeak)))
        return 0.75 + 0.25 * t
    }
}

private struct LetterRailButtonStyle: ButtonStyle {
    let isCurrent: Bool
    let magnification: CGFloat
    let showsMagnification: Bool

    func makeBody(configuration: Configuration) -> some View {
        RailLetterBody(configuration: configuration, isCurrent: isCurrent,
                       magnification: magnification, showsMagnification: showsMagnification)
    }

    private struct RailLetterBody: View {
        let configuration: ButtonStyle.Configuration
        let isCurrent: Bool
        let magnification: CGFloat
        let showsMagnification: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.themePalette) private var palette

        private var foreground: Color {
            if isFocused || isCurrent { return palette.primaryText }
            return palette.secondaryText
        }

        var body: some View {
            configuration.label
                .font(.system(size: 26, weight: isFocused || isCurrent ? .heavy : .bold))
                .foregroundStyle(foreground)
                .scaleEffect(showsMagnification ? magnification : 1)
                .frame(width: 56, height: 37 * magnification)
        }
    }
}

private struct LetterRailBubble: View {
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.themePalette) private var palette

    var body: some View {
        let shape = Capsule(style: .continuous)
        backing(shape)
            .shadow(color: .black.opacity(0.22), radius: 8, x: 0, y: 4)
    }

    @ViewBuilder
    private func backing(_ shape: Capsule) -> some View {
        if reduceTransparency {
            shape.fill(palette.cardSurface)
        } else if #available(tvOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.ultraThinMaterial)
        }
    }
}
#endif

private struct LetterJumpBubble: View {
    let letter: String

    var body: some View {
        Text(letter)
            .font(PlozzTypography.font(size: 140, weight: .heavy))
            .foregroundStyle(.white)
            .frame(width: 220, height: 220)
            .background(
                RoundedRectangle(cornerRadius: 36, style: .continuous)
                    .fill(.black.opacity(0.55))
            )
            .shadow(color: .black.opacity(0.4), radius: 24, x: 0, y: 12)
    }
}

#if canImport(UIKit)
private struct ScrollIndicatorHider: UIViewControllerRepresentable {
    var hidden: Bool

    func makeUIViewController(context: Context) -> ScrollIndicatorHiderController {
        let controller = ScrollIndicatorHiderController()
        controller.hidden = hidden
        return controller
    }

    func updateUIViewController(_ controller: ScrollIndicatorHiderController, context: Context) {
        controller.hidden = hidden
    }

    static func dismantleUIViewController(_ controller: ScrollIndicatorHiderController, coordinator: ()) {
        controller.teardown()
    }
}

final class ScrollIndicatorHiderController: UIViewController {
    var hidden: Bool = false {
        didSet { if hidden != oldValue { syncDisplayLink() } }
    }
    private var scrollViews: [UIScrollView] = []
    private var displayLink: CADisplayLink?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent == nil { stopDisplayLink() } else { syncDisplayLink() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        syncDisplayLink()
    }

    /// tvOS can put the indicator on an outer hosting scroll view rather than the nearest
    /// scroll view.
    private func locateScrollViewsIfNeeded() {
        guard scrollViews.isEmpty else { return }
        var found: [UIScrollView] = []
        var ancestor = view.superview
        while let current = ancestor {
            if let scrollView = current as? UIScrollView { found.append(scrollView) }
            ancestor = current.superview
        }
        scrollViews = found
    }

    private func syncDisplayLink() {
        guard isViewLoaded, view.window != nil || parent != nil else { return }
        if hidden {
            locateScrollViewsIfNeeded()
            enforce()
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(tick))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            stopDisplayLink()
            enforce()
        }
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    /// CADisplayLink retains its target, and SwiftUI can skip the parent callback on removal.
    /// Invalidate the link during dismantling rather than waiting for deinit.
    func teardown() {
        hidden = false
        stopDisplayLink()
    }

    @objc private func tick() {
        enforce()
    }

    private func enforce() {
        guard isViewLoaded, view.window != nil else { return }
        if scrollViews.isEmpty { locateScrollViewsIfNeeded() }
        for scrollView in scrollViews {
            if scrollView.showsVerticalScrollIndicator == hidden {
                scrollView.showsVerticalScrollIndicator = !hidden
            }
            #if os(tvOS)
            let mode: UIScrollView.IndexDisplayMode = hidden ? .alwaysHidden : .automatic
            if scrollView.indexDisplayMode != mode { scrollView.indexDisplayMode = mode }
            #endif
        }
    }

    deinit { stopDisplayLink() }
}
#endif

#endif
