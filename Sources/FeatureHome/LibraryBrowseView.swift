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

/// A sparse, lazily-loaded poster grid for browsing a single library. System
/// focus uses reusable UIKit media cells; custom styles use `PosterCardView`.
///
/// After the first page loads (which reports the library's total size), the grid
/// is laid out for the *entire* library at once: every slot renders a card, and
/// each card lazily triggers loading of the page it belongs to as it scrolls
/// into view. Not-yet-loaded slots show a placeholder until their page arrives,
/// so even libraries with thousands of items scroll smoothly and never block on
/// a single all-items request.
public struct LibraryBrowseView: View {
    @State private var viewModel: LibraryBrowseViewModel
    #if os(tvOS)
    @State private var showcaseNavigation = ShowcaseNavigationVisibility()
    @State private var showcaseHeaderBottom: CGFloat = 0
    @State private var isFrontmost = false
    #endif
    /// Owns a bounded lookahead without invalidating the view on every scroll update.
    @State private var artworkPrefetch = ArtworkPrefetchTracker()
    @Environment(\.scenePhase) private var scenePhase
    /// The rail letter that currently holds focus, or `nil` when focus is in the
    /// grid. Drives the fly-through highlight + the transient jumbo letter bubble.
    @State private var railFocusedLetter: String?
    /// Latches `true` once the grid has been scrolled a few rows into a name-sorted
    /// library, then stays up. Keeps the rail out of the way on first entry (when
    /// you're just landing on the top of the list) and only brings it in once
    /// you're actually flying through content. Reset when the rail's eligibility
    /// goes away (a non-name sort) so re-entering name sort re-arms the reveal.
    @State private var railHasRevealed = false
    @FocusState private var focusedGridIndex: Int?
    #if os(tvOS)
    @State private var nativeScrollTarget = NativeLibraryScrollTarget()
    @Environment(LibraryPresentationSettingsModel.self) private var profilePresentation: LibraryPresentationSettingsModel?
    private var layout: LibraryPresentationSettingsModel { profilePresentation ?? viewModel.presentation }
    @State private var previewIndex = 0
    #endif
    /// Pre-built so a synthesized library name ("Movies" on a file share) is
    /// our translated copy while a server's own name stays verbatim.
    private let title: Text
    private let isNavigationRoot: Bool
    private let spoilerSettings: SpoilerSettings
    private let continueWatchingShowsSeriesArtwork: Bool
    private let continueWatchingLayout: ContinueWatchingCardLayout
    private let onSelect: (MediaItem) -> Void
    private let onSelectAtIndex: ((MediaItem, VideoPlaylistPlaybackOrigin?) -> Void)?

    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    /// Custom pinned-sidebar clearance. Native top/sidebar styles publish zero.
    @Environment(\.plozzNavigationContentInset) private var navigationContentInset
    @Environment(\.plozzNavigationStyle) private var navigationStyle
    @Environment(\.plozzTopNavigationScroll) private var topNavigationScroll
    /// Align the visible card surface, not its invisible layout margins.
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    /// App-wide media-share scan/enrich status (optional so previews/tests that
    /// don't inject it don't crash). Feeds the banner under this library's title.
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
        // Shared dense "Browse" wall — flexible columns from the live density
        // metrics so each glass tile stretches to fill its column and the wall
        // scales with the UI-density setting, with six columns at default density.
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
        // Root libraries must not remove the focused tab during native navigation.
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
        // The inner hosting controller still inherits the hidden native tab bar's
        // safe area. Only the library controls reserve visible chrome clearance.
        .ignoresSafeArea(.container, edges: .top)
        #endif
    }

    #if os(tvOS)
    private var headerTopClearance: CGFloat {
        let overscan = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.safeAreaInsets.top ?? 60
        // Keep the scrolling header below native root navigation, not behind its controls.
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
                                .focused($focusedGridIndex, equals: index)
                                .onAppear {
                                    if let target = viewModel.alphabet.destination, target.focusesItem, target.index == index {
                                        focusedGridIndex = index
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
            .onChange(of: focusedGridIndex) { _, index in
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
                if target.focusesItem { focusedGridIndex = target.index }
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
                            // Explicit scroll identity so the rail's
                            // `scrollTo(startIndex)` lands on the right row.
                            .id(index)
                            .focused($focusedGridIndex, equals: index)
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
                // Suppress the native scroll indicator while the alphabet rail
                // is up (it can't be reliably killed by `.scrollIndicators`, and
                // it drifts out of sync with the letters). Attached as a
                // NON-LAZY `.background` on the scroll *content* so it (a) lives
                // inside the UIScrollView — its superview walk finds it — and
                // (b) is never culled the way a lazy `LazyVStack` child is the
                // moment it scrolls off, which is exactly when we need it alive.
                .background(
                    ScrollIndicatorHider(hidden: isRailVisible)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                )
                #endif
            }
            // Never clip a focused card's lift, shadow or border.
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
            // Rail + its "you are here" highlight live in a dedicated layer so
            // that tracking `topVisibleIndex` (which ticks on every cell that
            // scrolls in or out) re-renders only this small ~26-letter rail —
            // never the parent's (potentially thousands of) poster cells.
            .overlay(alignment: .trailing) {
                LibraryRailLayer(
                    viewModel: viewModel,
                    railFocusedLetter: $railFocusedLetter,
                    railHasRevealed: $railHasRevealed,
                    revealThreshold: railRevealThreshold
                )
            }
            // A transient jumbo letter that appears while flying the rail so
            // the current jump target is legible from across the room.
            .overlay(alignment: .center) {
                if let letter = railFocusedLetter {
                    LetterJumpBubble(letter: letter)
                        .transition(.scale.combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(.easeOut(duration: 0.15), value: railFocusedLetter)
            // Re-arm the reveal whenever the rail stops being eligible (e.g. a
            // switch to a non-name sort), so the next name sort starts hidden.
            .onChange(of: viewModel.showsLetterRail) { _, shows in
                if !shows { railHasRevealed = false }
            }
            .onChange(of: viewModel.alphabet.destination) { _, destination in
                if let destination {
                    proxy.scrollTo(destination.index, anchor: .top)
                    if destination.focusesItem, viewModel.item(at: destination.index)?.kind == .folder {
                        focusedGridIndex = destination.index
                    }
                }
            }
        }
        .id(viewModel.contentMode)
    }

    /// Whether the alphabet rail should currently be on screen: it must be
    /// eligible (name sort with a resolved index) *and* the user must have scrolled
    /// past the reveal threshold at least once this sort.
    private var isRailVisible: Bool { viewModel.showsLetterRail && railHasRevealed }

    /// How far down (in grid indices) the top of the list must scroll before the
    /// rail reveals — a couple of poster rows, so it only shows up once you're
    /// actually flying through the library rather than sitting at the top.
    private var railRevealThreshold: Int { max(1, metrics.libraryPosterColumns.count) * 2 }

    /// Keep the selected mode's focus target mounted while the grid is replaced.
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

    /// Live scan/enrich progress for the media share backing THIS library, sitting
    /// directly under the title so it explains a grid that's short or still
    /// growing. Renders nothing for a server-backed library or an idle share, and
    /// does its own status lookup so progress ticks never reach the poster grid.
    ///
    /// Horizontally it shares the header and visible card-surface keyline.
    /// Vertically it takes an equal, generous gap on both sides — the first
    /// grid row scales up on focus (``mediumFocusedCardScale``) and would
    /// otherwise crowd the banner's lower edge.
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

    /// Equal breathing room above and below the banner, on top of the stack's own
    /// section spacing. Sized to clear a focused poster's 1.07 bloom.
    private static let scanBannerVerticalGap: CGFloat = PlozzTheme.Spacing.large

    /// A focusable native sort menu.
    private var sortControl: some View {
        BrowseSortMenu(sort: viewModel.sort, fields: viewModel.availableSortFields) { sort in
            Task { await viewModel.setSort(sort) }
        }
        .accessibilityIdentifier("library-sort-menu")
    }

    private var gridCaptionView: CardCaptionView {
        viewModel.browseScope.cardCaptionView(for: viewModel.contentMode)
    }

    /// Warms decoded card art in the viewport's direction once a cell loads.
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
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency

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
                .buttonStyle(LibraryContentSegmentStyle(
                    isSelected: isSelected
                ))
                .accessibilityValue(isSelected ? Text("Selected") : Text(verbatim: ""))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("library-content-mode-\(mode.rawValue)")
            }
        }
        .padding(6)
        .background {
            if reduceTransparency {
                Capsule().fill(palette.raised.fill)
            } else {
                Capsule().fill(.regularMaterial)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show")
        .accessibilityIdentifier("library-content-mode")
    }
}

private struct LibraryContentSegmentStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        SegmentBody(configuration: configuration, isSelected: isSelected)
    }

    private struct SegmentBody: View {
        let configuration: ButtonStyle.Configuration
        let isSelected: Bool
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.themePalette) private var palette

        var body: some View {
            configuration.label
                .font(.body)
                .foregroundStyle(isFocused
                    ? (colorScheme == .dark ? Color.black : .white)
                    : (isSelected ? palette.primaryText : palette.secondaryText))
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background {
                    Capsule()
                        .fill(isFocused
                            ? (colorScheme == .dark ? Color.white : .black)
                            : palette.primaryText.opacity(isSelected ? 0.18 : 0))
                }
                .scaleEffect(configuration.isPressed ? 0.97 : 1)
                .animation(.easeOut(duration: 0.16), value: isFocused)
                .animation(.easeOut(duration: 0.16), value: isSelected)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
        }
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

/// One grid cell, bound to its observable ``LibrarySlot``. Reading `slot.item` in
/// this view's own body is what confines a page fill's re-render to just the cells
/// whose slots changed — mutating one slot invalidates only the cells observing
/// it, not every cell that ever read the parent `loaded` array. That per-cell
/// isolation is the fix for the fast-SMB-paging scroll churn.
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
                    MediaFolderCardLabel(item: item) {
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

/// A poster-shaped, redacted placeholder for a not-yet-loaded grid slot. Sized to
/// match `PosterCardView`'s `.poster` artwork so columns stay aligned while a page
/// is in flight. Inert (non-focusable) so focus skips over it.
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

/// Non-observable ownership keeps scroll bookkeeping out of SwiftUI invalidation.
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

    /// Loading cells may finish in any order; only viewport movement changes direction.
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

/// The alphabet rail plus its scroll-position highlight, isolated into its own
/// view. Observing `topVisibleIndex` — which ticks on every cell that scrolls in
/// or out — only re-renders these ~26 letters here, not the parent's (potentially
/// thousands of) poster cells. Also owns the "reveal after a couple of rows" latch
/// for the same reason. The current letter is passed into `LibraryLetterRail` as a
/// plain value, so its heavier body only re-runs when the letter actually changes.
private struct LibraryRailLayer: View {
    let viewModel: LibraryBrowseViewModel
    @Binding var railFocusedLetter: String?
    @Binding var railHasRevealed: Bool
    let revealThreshold: Int

    private var isRailVisible: Bool { viewModel.showsLetterRail && railHasRevealed }

    /// The letter to highlight as "current": the focused rail letter while flying
    /// the rail, otherwise the letter owning the top-most visible grid row.
    private var currentLetter: String? {
        if let railFocusedLetter { return railFocusedLetter }
        return viewModel.alphabet.jumpingTo ?? viewModel.alphabet.positionLetter
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            if isRailVisible {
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
                // Gate re-renders on the rail's meaningful inputs (entries +
                // current letter). This layer re-evaluates on every cell that
                // scrolls in or out (to track `topVisibleIndex`), but the rail's
                // heavier body — 26 letters, the glass bubble, the magnification —
                // only needs to rebuild when the highlighted letter actually
                // changes, so focus movement between posters stays smooth.
                .equatable()
                // Nudge the rail into the trailing gutter (where the native scroll
                // indicator used to sit) so it clears the poster wall instead of
                // hugging the last column, and lift it up a touch so it sits above
                // the vertical centre line.
                .offset(x: 54, y: -40)
            }
        }
        // Arm the rail only after the user has flown a few rows past the top of a
        // name-sorted library, then latch it on. Driven off both `topVisibleIndex`
        // and `showsLetterRail` so a letter index that finishes building *after*
        // the user has already scrolled past the threshold still reveals the rail
        // promptly, instead of waiting for the next row to scroll in.
        .onChange(of: viewModel.topVisibleIndex) { _, _ in revealRailIfNeeded() }
        .onChange(of: viewModel.showsLetterRail) { _, _ in revealRailIfNeeded() }
    }

    /// Latch the rail on once a name-sorted library has scrolled a couple of rows
    /// past the top. `topVisibleIndex` is the smallest visible grid index, so it
    /// crosses `revealThreshold` once a couple of rows have scrolled off the top.
    private func revealRailIfNeeded() {
        guard viewModel.showsLetterRail, !railHasRevealed,
              let index = viewModel.topVisibleIndex, index >= revealThreshold else { return }
        withAnimation(.easeOut(duration: 0.25)) { railHasRevealed = true }
    }
}

/// The Infuse-style vertical A–Z fast-scroll rail pinned to the trailing edge of
/// the browse grid. Each present letter is a focusable button; moving focus onto
/// a letter scrolls the grid to that letter's first item (fly-through), and
/// pressing it jumps there too. The letter whose range currently sits at the top
/// of the grid is highlighted so it doubles as a position indicator.
///
/// Only shown when the grid is name-sorted (the view model supplies the per-letter
/// offsets), so it never appears for date/rating/etc. sorts where letters are
/// meaningless.
private struct LibraryLetterRail: View, Equatable {
    let entries: [LibraryLetterIndexEntry]
    let currentLetter: String?
    let layoutLetter: String?
    let isLoading: Bool
    @Binding var focusedLetter: String?
    let onScrollToLetter: (LibraryLetterIndexEntry) -> Void

    @FocusState private var focus: String?
    @Namespace private var bubbleNamespace

    // Only the value inputs that affect rendering participate; the binding and the
    // scroll closure are excluded (they can't be compared and don't change the
    // rail's appearance). Internal @FocusState changes still re-render as usual.
    static func == (lhs: LibraryLetterRail, rhs: LibraryLetterRail) -> Bool {
        lhs.currentLetter == rhs.currentLetter && lhs.layoutLetter == rhs.layoutLetter
            && lhs.entries == rhs.entries && lhs.isLoading == rhs.isLoading
    }

    var body: some View {
        // Resolve the "cursor" row once per render (not per letter) so the whole
        // magnification pass is O(n) rather than O(n²) — this rail re-renders on
        // every scroll tick while it marks the top-visible position.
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
                // A single liquid-glass pill lives behind whichever letter is active
                // and rides `matchedGeometryEffect`, so changing the active letter
                // fluidly slides/morphs the *same* bubble to the new slot instead of
                // cross-fading a separate highlight per letter.
                .background {
                    if isActive {
                        LetterRailBubble()
                            // Inflate the pill beyond the glyph's frame so it reads
                            // as a generous bubble: mostly horizontally (no vertical
                            // neighbours to collide with there) plus a little
                            // vertically — the magnified active frame leaves a gap
                            // to its neighbours' (smaller) glyphs to grow into.
                            .padding(.horizontal, -9)
                            .padding(.vertical, -5)
                            .matchedGeometryEffect(id: "activeLetterBubble", in: bubbleNamespace)
                    }
                }
                // Fade with distance from the active letter (brightest at the
                // "cursor", dimmer further out) but never below a legible floor.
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
        // Sit in the grid's trailing gutter (it hugs the safe-area edge, which is
        // already inset from the bezel by overscan) rather than pushing content.
        // Wide enough to give the enlarged active bubble room without clipping.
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
        // Morph + magnify the letters between slots as the active letter changes —
        // whether that's the focused rail letter or the top-of-grid position marker.
        // A gentle spring makes the dock-style ripple feel slick rather than abrupt.
        // While the rail isn't focused (it's just tracking a manual grid scroll) use
        // a shorter spring so rapid multi-row jumps don't stack several long,
        // overlapping frame-reflow animations that fight the scroll for the main
        // thread; the flying-the-rail interaction keeps the fuller, slicker spring.
        .animation(focus != nil ? .smooth(duration: 0.32) : .smooth(duration: 0.2), value: currentLetter)
        .animation(.snappy(duration: 0.26, extraBounce: 0.12), value: focus)
        .focusSection()
        // Publish which letter is focused up to the parent (drives the jumbo
        // bubble + highlight), and fly the grid to it as focus arrives.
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

    /// Index of the currently-active letter (focused rail letter, or the top-of-grid
    /// position marker), used as the "cursor" the dock-style magnification centres on.
    private var activeIndex: Int? {
        guard let layoutLetter else { return nil }
        return entries.firstIndex { $0.letter == layoutLetter }
    }

    /// Resting scale of the letters far from the cursor. Below 1 so the inactive
    /// alphabet reads as a quiet, compact index and the active letter stands out.
    private let railBase: CGFloat = 0.8

    /// Extra scale added at the cursor on top of `railBase`. Larger while the rail
    /// itself is focused (you're actively flying letters) than when the active
    /// letter is merely marking the top-of-grid scroll position.
    private var railPeak: CGFloat { focus != nil ? 1.3 : 0.9 }

    /// macOS-Dock-style proximity magnification: the active letter is largest and
    /// the effect tapers off smoothly over a few neighbours on each side, which
    /// also pushes those neighbours outward (via their reflowed frame heights).
    private func magnification(forRowAt index: Int, activeIndex: Int?) -> CGFloat {
        guard let activeIndex else { return railBase }
        let spread = 3.5
        let distance = Double(abs(index - activeIndex))
        guard distance <= spread else { return railBase }
        let t = 1 - distance / spread
        let eased = t * t * (3 - 2 * t) // smoothstep for a soft dock falloff
        return railBase + railPeak * CGFloat(eased)
    }

    /// Brightest at the cursor, dimming with distance, but never below a legible
    /// floor so the whole alphabet stays readable on every theme.
    private func opacity(forMagnification magnification: CGFloat) -> Double {
        guard railPeak > 0 else { return 1 }
        let t = min(1, max(0, Double((magnification - railBase) / railPeak)))
        return 0.75 + 0.25 * t
    }
}

/// Focus/selection styling for a single rail letter: a compact glyph that lifts
/// Focus/selection styling for a single rail letter. The glyph scales with the
/// dock-style `magnification` (visually via `scaleEffect` for a smooth zoom, while
/// its reserved frame height grows by the same factor so neighbouring letters
/// reflow outward — the Dock "push" — rather than overlapping).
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
                // Scale the glyph itself (smooth) but reserve the magnified height so
                // the stack reflows and neighbours slide away, like the macOS Dock.
                .scaleEffect(showsMagnification ? magnification : 1)
                .frame(width: 56, height: 37 * magnification)
        }
    }
}

/// The single liquid-glass pill that sits behind the rail's active letter and
/// slides between letters via `matchedGeometryEffect`. Plain neutral Liquid Glass
/// (native on tvOS 26+, a translucent material below that, a solid fill under
/// Reduce Transparency) — no tint or border, so it stays clean over any artwork.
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

/// The large, centered letter shown briefly while the rail is focused, echoing
/// Infuse's jumbo jump indicator so the target letter is readable at a glance.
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
/// SwiftUI can reassert indicator settings during layout. Enforce only the
/// enclosing scroll views' public properties; never search their descendants
/// or the window for UIKit's dynamically created index-bar views.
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
        // Guarantee the display link stops (breaking its strong retain on the
        // controller) the instant SwiftUI removes this probe, without relying on a
        // `didMove(toParent:)` callback firing during teardown.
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

    /// Collect every `UIScrollView` in the ancestor chain (the tvOS bar can live on
    /// an outer hosting scroll view, not just the innermost one the walk first
    /// hits), so we can enforce on all of them.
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

    /// Stop the display link and restore the native indicators. Invoked from the
    /// representable's `dismantleUIViewController` so cleanup is deterministic on
    /// SwiftUI teardown (a `CADisplayLink` retains its target, so `deinit` alone is
    /// not a reliable fallback if the parent callback is skipped).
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
