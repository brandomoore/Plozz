#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import FeatureSettings
import HeroUI
import MediaDownloads
import MetadataKit
import SwiftUI

private struct PlozziOSFeaturedRow: View {
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let items: [MediaItem]
    let appModel: PlozziOSAppModel

    var body: some View {
        PlozziOSHomeRailLayout { rail(metrics: $0) }
    }

    private func rail(metrics: PlozzMetrics) -> some View {
        PlozziOSMediaSection(title: Text("Trending"), artworkInset: cardStyle == .framed ? metrics.cardInset : 0) {
            ScrollView(.horizontal) {
                LazyHStack(
                    alignment: .top,
                    spacing: PlozziOSMediaRailLayout.stackSpacing(
                        metrics: metrics,
                        cardStyle: cardStyle
                    )
                ) {
                    ForEach(items, id: \.stablePresentationID) { item in
                        PlozziOSHomeMediaCard(
                            item: item,
                            isLandscape: false,
                            provider: appModel.accountsProviders.primaryProvider
                        )
                        .frame(
                            width: metrics.cardSlotWidth(
                                for: .poster,
                                cardStyle: cardStyle
                            )
                        )
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .contentMargins(
                .horizontal,
                PlozziOSMediaRailLayout.artworkAlignedInset(
                    PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing),
                    metrics: metrics, cardStyle: cardStyle),
                for: .scrollContent
            )
            .plozziOSMediaRailClearance()
        }
        .environment(\.plozzCardCaptionView, .home)
    }
}

struct PlozziOSHomeRowSettingsRoute: Hashable {
    let rowID: HomeRowID
    let profile: ObjectIdentifier
    let choice: HomeRowChoice?
    let libraries: [AggregatedLibrary]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rowID == rhs.rowID && lhs.profile == rhs.profile
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(rowID)
        hasher.combine(profile)
    }
}

struct PlozziOSHomeRowSettingsDestination: View {
    let route: PlozziOSHomeRowSettingsRoute
    let appModel: PlozziOSAppModel

    static func choice(
        for id: HomeRowID, content: HomeViewModel.Content, visibility: HomeLibraryVisibility
    ) -> HomeRowChoice? {
        let catalog = HomeSectionCatalog(
            libraries: content.libraries,
            serverRows: content.serverRows.map(\.definition),
            recommendations: Dictionary(
                content.librarySections.map { ($0.library.key, $0.sections) },
                uniquingKeysWith: { first, _ in first }
            )
        )
        return catalog.availableChoices(in: visibility).first { $0.id == id }
            ?? content.sectionIssues.first { $0.id == id }?.choice
    }

    var body: some View {
        if route.profile == ObjectIdentifier(appModel.settings.homeVisibility),
           let choice = route.choice {
            HomeRowSettingsView(
                choice: choice, libraries: route.libraries,
                accounts: appModel.accountsProviders.resolvedActiveAccounts,
                visibility: appModel.settings.homeVisibility, spoilerSettings: appModel.settings.spoilers.settings
            )
            .environment(appModel.settings.cardStyle)
            .environment(appModel.settings.hero)
            .environment(appModel.settings.heroBackground)
            .environment(appModel.settings.libraryPresentation)
            .environment(\.homeRowEditAction, nil)
        } else {
            ContentUnavailableView("Setting unavailable", systemImage: "magnifyingglass")
        }
    }
}

private struct PlozziOSHomeSectionStatusRow: View {
    let issue: HomeSectionIssue
    let browseItem: MediaItem?
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let onCustomizeHome: (() -> Void)?
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var isBrowsing = false

    var body: some View {
        PlozziOSMediaSection(
            title: issue.choice.localizedTitle.map(Text.init) ?? Text(verbatim: issue.choice.title),
            onSeeAll: browseItem.map { _ in { isBrowsing = true } }
        ) {
            HomeSectionStatusView(
                issue: issue, showsTitle: false, onCustomizeHome: onCustomizeHome,
                onDismissEmpty: { appModel.settings.homeVisibility.setEmptyHomeRowDismissed(true, id: issue.id) }
            ) {
                if issue.id.isUpcoming {
                    viewModel.upcoming.refreshRevision += 1
                } else {
                    Task { await viewModel.load(showLoadingState: false) }
                }
            }
            .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: sizeClass))
        }
        .disabled(issue.id.isUpcoming ? viewModel.upcoming.isLoading : viewModel.isRefreshing)
        .navigationDestination(isPresented: $isBrowsing) {
            if let item = browseItem {
                PlozziOSHomeCardDetail(
                    item: item,
                    fallbackProvider: item.sourceAccountID.flatMap {
                        appModel.accountsProviders.provider(forAccountID: $0)
                    }
                )
            }
        }
    }
}

private struct PlozziOSHomeRowFailure: View {
    let title: Text
    let error: AppError
    let viewModel: HomeViewModel
    var report: PlaybackDiagnosticReport? = nil
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        PlozziOSMediaSection(title: title) {
            MediaRowStatusContent(message: error.userMessage, symbol: "exclamationmark.triangle") {
                EmptyView()
            } actions: {
                ProfileUnlockButton(error)
                ContentFailureActions(report: report) {
                    Task { await viewModel.load(showLoadingState: false) }
                }
            }
            .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: sizeClass))
            .disabled(viewModel.isRefreshing)
        }
    }
}

struct PlozziOSHomeLibraryPresentationRow: View, Equatable {
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    let choice: HomeRowChoice
    let row: HomeLibrarySectionGroup.Row
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let coordinator: FeaturedTrailerCoordinator
    let controller: HeroTrailerController
    let isActive: Bool
    @Binding var rowBrowser: HomeRowBrowseModel?
    @Binding var showingHomeCustomization: Bool

    private var presentation: HomePresentationRow {
        HomePresentationRow(choice: choice, source: .library(row))
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        // Bindings address the same owning Home state for this model/row identity.
        // Settings read inside body still invalidate through Observation/environment.
        lhs.choice == rhs.choice && lhs.row == rhs.row
            && lhs.appModel === rhs.appModel && lhs.viewModel === rhs.viewModel
            && lhs.coordinator === rhs.coordinator && lhs.controller === rhs.controller
            && lhs.isActive == rhs.isActive
    }

    private var onBrowse: (() -> Void)? {
        guard presentation.supportsBrowsing(
            loadedItemThreshold: isRunningOnMac ? PlozziOSMediaRailLayout.desktopBrowseThreshold : nil
        ) else { return nil }
        return { rowBrowser = viewModel.browseRow(presentation) }
    }

    var body: some View {
        let section = row.section
        if let issue = row.issue {
            PlozziOSHomeSectionStatusRow(
                issue: issue, browseItem: row.browseItem, appModel: appModel, viewModel: viewModel,
                onCustomizeHome: appModel.allowsHomeContentAccess && !appModel.managementRequiresParentalPIN
                    && !appModel.isOfflineMode ? { showingHomeCustomization = true } : nil
            )
        } else if let failure = row.failure {
            PlozziOSHomeRowFailure(
                title: section.displayName, error: failure, viewModel: viewModel
            )
        } else if row.isLoading && row.collectionCardStyle != .featured {
            PlozziOSHomeSkeletonRail(
                title: section.displayName,
                style: row.cardStyle == .landscape ? .landscape : .poster,
                showsCaption: appModel.settings.cardStyle.captions.showsLabels(in: .home)
            )
        } else if row.collectionCardStyle == .featured {
            PlozziOSFeaturedCollectionRail(
                title: section.displayName, items: section.items, isLoading: row.isLoading, browseItem: row.browseItem,
                appModel: appModel, scope: ObjectIdentifier(viewModel),
                coordinator: coordinator, controller: controller, isActive: isActive, onBrowse: onBrowse
            )
        } else {
            PlozziOSHomeMediaRail(
                title: section.displayName, items: section.items,
                style: row.cardStyle == .landscape ? .landscape : .poster,
                appModel: appModel, usesPersonalVideoLayout: row.usesPersonalVideoLayout,
                browseItem: row.browseItem, onBrowse: onBrowse,
                onNavigationInteraction: viewModel.noteHomeNavigationInteraction
            )
        }
    }
}

struct PlozziOSHomeRowView: View {
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.plozzCardStyle) private var artworkStyle
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let row: HomeRow
    let appModel: PlozziOSAppModel
    let viewModel: HomeViewModel
    let watchlistIntentRevision: Int
    let watchlistLoadingPlaceholderCount: Int
    let onBrowse: (() -> Void)?

    private var cardStyle: PosterCardView.Style {
        if row.kind == .continueWatching {
            return appModel.settings.homeVisibility.continueWatchingLayout.cardStyle
        }
        if row.kind == .libraries { return row.layoutOverride == .poster ? .poster : .landscape }
        return row.style == .landscape ? .landscape : .poster
    }

    private var refreshStatus: MediaRowRefreshStatus? {
        guard row.kind == .continueWatching else { return nil }
        return .init(
            isRefreshing: viewModel.isRefreshingContinueWatching,
            failure: viewModel.rowFailures[.continueWatching],
            report: viewModel.continueWatchingDiagnostic.map(PlaybackDiagnosticReport.library),
            onRetry: { Task { await viewModel.load(showLoadingState: false) } }
        )
    }

    var body: some View {
        Group {
            if let failure = row.failure, row.items.isEmpty, row.libraries.isEmpty {
                PlozziOSHomeRowFailure(
                    title: row.displayName, error: failure, viewModel: viewModel,
                    report: row.kind == .continueWatching
                        ? viewModel.continueWatchingDiagnostic.map(PlaybackDiagnosticReport.library) : nil
                )
            } else if row.kind == .libraries, row.loadingPlaceholderCount == 0 {
                PlozziOSMediaSection(title: row.displayName) {
                    PlozziOSRailViewport { viewport in libraryRow(viewport: viewport) }
                }
            } else if row.items.isEmpty {
                // Reserve the real rail geometry while its items load.
                PlozziOSHomeSkeletonRail(
                    title: row.displayName,
                    style: cardStyle,
                    cardCount: row.loadingPlaceholderCount > 0 ? row.loadingPlaceholderCount : 8,
                    showsCaption: row.kind == .libraries
                        ? appModel.settings.cardStyle.captions.showsLabels(in: .homeLibraries)
                        : appModel.settings.cardStyle.captions.showsLabels(
                            in: .home,
                            hasArtworkTitle: row.kind == .continueWatching
                                && appModel.settings.homeVisibility.continueWatchingUsesSeriesArtwork,
                            isContinueWatching: row.kind == .continueWatching
                        ),
                    showsSeriesArtwork: row.kind == .continueWatching
                        && appModel.settings.homeVisibility.continueWatchingUsesSeriesArtwork,
                    isLibraryRow: row.kind == .libraries,
                    isContinueWatching: row.kind == .continueWatching
                )
            } else {
                PlozziOSHomeMediaRail(
                    title: row.displayName,
                    items: row.items,
                    style: cardStyle,
                    appModel: appModel,
                    usesPersonalVideoLayout: row.kind == .recentlyAdded && row.layoutOverride == nil,
                    interaction: row.playsOnSelect(
                        continueWatchingAction: appModel.settings.homeVisibility.continueWatchingAction
                    ) ? .play : .openDetail,
                    showsResumeChip: row.kind == .continueWatching,
                    prefetchesArtwork: row.kind == .continueWatching,
                    pendingRemovalIDs: row.pendingRemovalIDs(handler: appModel.mediaItemActionHandler, revision: watchlistIntentRevision),
                    loadingPlaceholderCount: row.kind == .watchlist
                        ? watchlistLoadingPlaceholderCount
                        : 0,
                    showsSeriesArtwork: row.kind == .continueWatching
                        && appModel.settings.homeVisibility.continueWatchingUsesSeriesArtwork,
                    onBrowse: row.items.isEmpty ? nil : onBrowse,
                    onNavigationInteraction:
                        viewModel.noteHomeNavigationInteraction
                )
                .environment(\.plozzArtworkArea, row.kind == .continueWatching ? .continueWatching : .homeRows)
            }
        }
        .environment(\.mediaRowRefreshStatus, refreshStatus)
    }

    private func libraryRow(viewport: CGFloat) -> some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: PlozziOSMediaRailLayout.visibleGap(metrics: metrics)) {
                ForEach(row.libraries) { library in
                    // The route resolves its provider again on push, so the row does not retain it.
                    if appModel.accountsProviders.provider(
                        forAccountID: library.accountID
                    ) != nil {
                        // Value-based: the stack builds the grid once per push, so
                        // a Home re-render cannot remount it under the user.
                        NavigationLink(
                            value: PlozziOSLibraryRoute(
                                library: library.library,
                                accountID: library.accountID
                            )
                        ) {
                            PlozziOSHomeLibraryCard(
                                library: library,
                                artworkSource: viewModel.libraryArtworkSource(for: library),
                                width: PlozziOSMediaLayout.libraryWidth(
                                    in: viewport, metrics: metrics, sizeClass: horizontalSizeClass, cardStyle: artworkStyle,
                                    isPoster: cardStyle == .poster
                                ), isPoster: cardStyle == .poster
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
        }
        .contentMargins(
            .horizontal,
            PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing)
                - (metrics.usesDesktopSizing && artworkStyle == .framed ? metrics.cardInset : 0),
            for: .scrollContent
        )
        .plozziOSMediaRailClearance()
    }

}

struct PlozziOSFeaturedCollectionRail: View {
    let title: Text
    let items: [MediaItem]
    let isLoading: Bool
    var browseItem: MediaItem?
    var pendingRemovalIDs: Set<String> = []
    let appModel: PlozziOSAppModel
    let scope: ObjectIdentifier
    let coordinator: FeaturedTrailerCoordinator
    let controller: HeroTrailerController
    let isActive: Bool
    let onBrowse: (() -> Void)?
    @State private var selection: MediaItem?
    @State private var artworkSelection: PlozziOSArtworkItemRoute?

    var body: some View {
        FeaturedMediaRow(
            title: title, items: items, scope: scope,
            coordinator: coordinator, controller: controller,
            settings: appModel.settings.heroBackground.settings,
            resolver: appModel.heroTrailerResolver(),
            isActive: isActive && selection == nil && artworkSelection == nil,
            spoilers: appModel.settings.spoilers.settings,
            pendingRemovalIDs: pendingRemovalIDs,
            onSeeAll: browseItem.map { item in { selection = item } },
            onSelect: { selection = $0 }
        )
        .artworkNavigation { artworkSelection = .init(item: $0, source: $1) }
        .browsingRow(onBrowse)
        .loading(isLoading)
        .navigationDestination(item: $artworkSelection) { route in
            PlozziOSHomeCardDetail(
                item: route.item,
                fallbackProvider: route.item.sourceAccountID.flatMap {
                    appModel.accountsProviders.provider(forAccountID: $0)
                }
            )
            .mediaArtworkZoomDestination(route.source)
        }
        .navigationDestination(item: $selection) { item in
            PlozziOSHomeCardDetail(
                item: item,
                fallbackProvider: item.sourceAccountID.flatMap {
                    appModel.accountsProviders.provider(forAccountID: $0)
                }
            )
        }
    }
}

struct PlozziOSHomeMediaRail: View {
    #if DEBUG
    static var artworkPrefetchSourceBuildCount = 0
    #endif
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzArtworkPolicy) private var artworkPolicy
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale

    let title: Text
    let items: [MediaItem]
    let style: PosterCardView.Style
    let appModel: PlozziOSAppModel
    var usesPersonalVideoLayout = false
    /// A landscape layout does not imply Continue Watching playback behavior.
    var interaction: PlozziOSRailInteraction = .openDetail
    var showsResumeChip: Bool = false
    /// Limit prefetching to expensive artwork rather than warming every library rail at launch.
    var prefetchesArtwork: Bool = false
    var pendingRemovalIDs: Set<String> = []
    var loadingPlaceholderCount = 0
    var showsSeriesArtwork: Bool = false
    var liveChannels: [HomeLiveTVChannel] = []
    var browseItem: MediaItem? = nil
    var onBrowse: (() -> Void)? = nil
    var onNavigationInteraction: () -> Void = {}
    var onLoadMore: (@MainActor () async -> Void)?
    @State private var prefetchedIDs: Set<String> = []
    @State private var prefetchedPreviewIDs: Set<String> = []
    @State private var lastArtworkPrefetchIndex: Int?
    @State private var artworkPrefetchDirection = 1
    @State private var artworkPrefetchTasks = PlozziOSArtworkPrefetchTasks()
    @State private var seriesArtworkPrefetch = ArtworkPrefetchWindow()

    var body: some View {
        PlozziOSHomeRailLayout(isContinueWatching: showsResumeChip && style == .landscape) { rail(metrics: $0) }
    }

    private func rail(metrics: PlozzMetrics) -> some View {
        let revisit = PlozziOSDetailArtworkRevisit(
            scope: appModel.detailArtworkScopeID,
            language: locale.identifier,
            style: horizontalSizeClass == .compact ? .compactPortrait : .landscape,
            policy: ArtworkPresentationPolicy(
                area: .details, settings: appModel.settings.cardStyle.artwork,
                providers: appModel.metadataProviderSettingsModel.settings, logoLanguage: locale.identifier
            )
        )
        return PlozziOSMediaSection(
            title: title, artworkInset: cardStyle == .framed ? metrics.cardInset : 0,
            reservesBrowseSpace: true, onBrowse: onBrowse
        ) {
            if browseItem != nil && items.isEmpty && loadingPlaceholderCount == 0 {
                Text("No titles in this collection.")
                    .plozzForeground(.secondary)
                    .padding(.horizontal, PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass))
            }
            PlozziOSMediaRailScroll(
                onLoadMore: onLoadMore,
                trailingPlaceholderWidth: CGFloat(loadingPlaceholderCount) * (
                    metrics.cardSlotWidth(
                        for: style, cardStyle: cardStyle, showsSeriesArtwork: showsSeriesArtwork
                    ) + PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
                ),
                onNavigationInteraction: onNavigationInteraction
            ) {
                ForEach(MediaRowView.presentationElements(
                    items: items,
                    loadingPlaceholderCount: loadingPlaceholderCount
                )) { element in
                    switch element {
                    case .item(let item):
                        let itemStyle: PosterCardView.Style = usesPersonalVideoLayout && item.isPersonalVideo ? .landscape : style
                        PlozziOSHomeMediaCard(
                            item: item,
                            isLandscape: itemStyle == .landscape,
                            interaction: interaction,
                            showsResumeChip: showsResumeChip,
                            showsSeriesArtwork: showsSeriesArtwork,
                            isPendingRemoval: pendingRemovalIDs.contains(
                                item.stablePresentationID
                            ),
                            provider: provider(for: item),
                            revisit: revisit
                        )
                        .frame(
                            width: metrics.cardSlotWidth(
                                // A personal video can use wide artwork within a mixed poster row.
                                // Keep the row's pitch even when the item's aspect changes.
                                for: metrics.alignsHomeRails ? style : itemStyle,
                                cardStyle: cardStyle,
                                showsSeriesArtwork: showsSeriesArtwork
                            )
                        )
                        .onAppear {
                            if prefetchesArtwork {
                                prefetchArtwork(around: item)
                            }
                        }
                    case .loadingPlaceholder:
                        PlozziOSPosterCard(
                            item: nil,
                            style: style,
                            showsSeriesArtwork: showsSeriesArtwork,
                            reservesSubtitleSpace: style == .poster || showsSeriesArtwork
                        )
                        .frame(
                            width: metrics.cardSlotWidth(
                                for: style,
                                cardStyle: cardStyle,
                                showsSeriesArtwork: showsSeriesArtwork
                            )
                        )
                    }
                }
                ForEach(liveChannels) { channel in
                    HomeLiveTVCard(
                        channel: channel,
                        width: style == .poster ? metrics.posterWidth : metrics.landscapeWidth, isPoster: style == .poster
                    )
                    .padding(.horizontal, cardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin)
                }
            }
        }
        .task(id: artworkPrefetchIdentity) {
            resetArtworkPrefetch()
            guard prefetchesArtwork else { return }
            if let first = MediaRowView.uniqued(items).first {
                prefetchArtwork(around: first)
            }
        }
        .onDisappear {
            artworkPrefetchTasks.cancelAll()
            seriesArtworkPrefetch.cancelAll()
        }
        .environment(\.plozzCardCaptionView, .home)
        .environment(\.continueWatchingLogoScope, detailLogoScope)
        .environment(\.plozzCardCaptionSettings, appModel.settings.cardStyle.captions)
        .environment(\.plozzArtworkSettings, appModel.settings.cardStyle.artwork)
        .environment(\.plozzArtworkProviders, appModel.metadataProviderSettingsModel.settings)
    }

    private func provider(for item: MediaItem) -> (any MediaProvider)? {
        if let accountID = item.sourceAccountID {
            return appModel.accountsProviders.provider(forAccountID: accountID)
        }
        return appModel.accountsProviders.primaryProvider
    }

    private var artworkPrefetchIdentity: PlozziOSArtworkPrefetchIdentity? {
        guard prefetchesArtwork else { return nil }
        // Watch progress can change during a swipe. Key prefetches by card IDs so
        // progress updates do not cancel in-flight artwork.
        return PlozziOSArtworkPrefetchIdentity(
            itemIDs: items.map(\.stablePresentationID),
            logoScope: detailLogoScope, language: locale.identifier,
            isPortrait: style == .poster,
            showsSeriesArtwork: showsSeriesArtwork,
            spoilers: appModel.settings.spoilers.settings,
            artwork: appModel.settings.cardStyle.artwork,
            providers: appModel.metadataProviderSettingsModel.settings
        )
    }

    private func resetArtworkPrefetch() {
        artworkPrefetchTasks.cancelAll()
        seriesArtworkPrefetch.cancelAll()
        prefetchedIDs.removeAll(keepingCapacity: true)
        prefetchedPreviewIDs.removeAll(keepingCapacity: true)
        lastArtworkPrefetchIndex = nil
        artworkPrefetchDirection = 1
    }

    private var detailLogoScope: String? {
        prefetchesArtwork && showsSeriesArtwork && style == .landscape ? appModel.detailArtworkScopeID : nil
    }

    /// Warm the next window before UIKit creates those cards.
    private func prefetchArtwork(around item: MediaItem) {
        let items = MediaRowView.uniqued(self.items)
        guard let index = items.firstIndex(where: {
            $0.stablePresentationID == item.stablePresentationID
        }) else {
            return
        }
        let direction = MediaRowPrefetchWindow.direction(
            from: lastArtworkPrefetchIndex,
            to: index,
            fallback: artworkPrefetchDirection
        )
        if direction != artworkPrefetchDirection {
            artworkPrefetchTasks.cancelAll()
            prefetchedIDs.removeAll(keepingCapacity: true)
            prefetchedPreviewIDs.removeAll(keepingCapacity: true)
        }
        artworkPrefetchDirection = direction
        lastArtworkPrefetchIndex = index

        let variant: ArtworkImageVariant = style == .poster
            ? .posterCard
            : .landscapeCard
        let fullIndices = MediaRowPrefetchWindow.indices(
            from: index,
            direction: direction,
            count: items.count,
            lookahead: MediaRowPrefetchWindow.fullArtworkLookahead
        )
        if showsSeriesArtwork {
            let scope = detailLogoScope
            seriesArtworkPrefetch.update(fullIndices.map {
                let source = seriesArtworkSource(for: items[$0])
                return .init(id: source.identity) { await source.prepare(detailLogoScope: scope) }
            })
            return
        }
        for candidateIndex in fullIndices {
            let candidate = items[candidateIndex]
            let candidates = MediaArtworkPrefetchPolicy.candidates(
                for: candidate,
                style: style,
                spoilerSettings: appModel.settings.spoilers.settings,
                showsSeriesArtwork: showsSeriesArtwork, policy: artworkPolicy
            )
            if style == .poster,
               let preview = candidates.first,
               MediaArtworkPrefetchPolicy.claimPreview(
                   for: candidate.stablePresentationID,
                   prefetchedIDs: &prefetchedPreviewIDs,
                   isDistinct: ArtworkImageVariant.posterPreview.hasDistinctRequestURL(
                       from: variant, for: preview
                   )
               ) {
                trackPrefetch(preview, variant: .posterPreview)
            }
            if prefetchedIDs.insert(candidate.stablePresentationID).inserted {
                for url in candidates.prefix(2) {
                    trackPrefetch(url, variant: variant)
                }
            }
        }

        guard style == .poster else { return }
        let near = Set(fullIndices)
        for candidateIndex in MediaRowPrefetchWindow.indices(
            from: index,
            direction: direction,
            count: items.count,
            lookahead: MediaRowPrefetchWindow.previewArtworkLookahead
        ) where !near.contains(candidateIndex) {
            let candidate = items[candidateIndex]
            guard let preview = MediaArtworkPrefetchPolicy.candidates(
                      for: candidate,
                      style: style,
                      spoilerSettings: appModel.settings.spoilers.settings,
                      showsSeriesArtwork: showsSeriesArtwork, policy: artworkPolicy
                  ).first,
                  MediaArtworkPrefetchPolicy.claimPreview(
                      for: candidate.stablePresentationID,
                      prefetchedIDs: &prefetchedPreviewIDs,
                      isDistinct: ArtworkImageVariant.posterPreview.hasDistinctRequestURL(
                          from: .posterCard, for: preview
                      )
                  )
            else { continue }
            trackPrefetch(preview, variant: .posterPreview)
        }
    }

    private func seriesArtworkSource(for item: MediaItem) -> ContinueWatchingArtworkSource {
        #if DEBUG
        Self.artworkPrefetchSourceBuildCount += 1
        #endif
        return ContinueWatchingArtworkSource(
            item: item, style: style,
            policy: .init(
                area: .continueWatching,
                settings: appModel.settings.cardStyle.artwork,
                providers: appModel.metadataProviderSettingsModel.settings,
                logoLanguage: locale.identifier
            )
        )
    }

    private func trackPrefetch(
        _ url: URL,
        variant: ArtworkImageVariant
    ) {
        if let task = ArtworkImageCache.shared.prefetch(url, variant: variant) {
            artworkPrefetchTasks.track(task)
        }
    }
}

private struct PlozziOSArtworkPrefetchIdentity: Equatable {
    let itemIDs: [String]
    let logoScope: String?
    let language: String
    let isPortrait: Bool
    let showsSeriesArtwork: Bool
    let spoilers: SpoilerSettings
    let artwork: ArtworkSettings
    let providers: MetadataProviderSettings
}

private final class PlozziOSArtworkPrefetchTasks {
    private var tasks: [Task<Void, Never>] = []

    func track(_ task: Task<Void, Never>) {
        tasks.append(task)
    }

    func cancelAll() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll(keepingCapacity: true)
    }

    deinit {
        tasks.forEach { $0.cancel() }
    }
}

/// Only directly playable cards depend on the page's changing Play handler.
private struct PlozziOSHomePlayButton<Label: View, Fallback: View>: View {
    @Environment(\.plozziOSRailPlay) private var railPlay
    let playItem: () -> MediaItem
    @ViewBuilder let label: () -> Label
    @ViewBuilder let fallback: () -> Fallback

    var body: some View {
        if let railPlay {
            Button { railPlay(playItem()) } label: { label() }
                .buttonStyle(.plain)
        } else {
            fallback()
        }
    }
}

struct PlozziOSRowBrowser: View {
    let browser: HomeRowBrowseModel
    let appModel: PlozziOSAppModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac

    var body: some View {
        let density = appModel.settings.density.density
        HomeRowBrowseView(
            model: browser,
            columns: browser.style == .landscape
                ? density.iOSLandscapeGridColumns(horizontalSizeClass: horizontalSizeClass, isRunningOnMac: isRunningOnMac)
                : density.iOSPosterGridColumns(horizontalSizeClass: horizontalSizeClass, isRunningOnMac: isRunningOnMac)
        ) { item in
            PlozziOSHomeMediaCard(
                item: item, isLandscape: browser.style == .landscape,
                provider: item.sourceAccountID.flatMap { appModel.accountsProviders.provider(forAccountID: $0) }
            )
        }
        .environment(\.plozzMetrics, PlozziOSMediaLayout.metrics(
            density: density, dynamicTypeSize: dynamicTypeSize, isRunningOnMac: isRunningOnMac
        ))
    }
}

struct PlozziOSHomeMediaCard: View {
    #if DEBUG
    static var routingResolutionCount = 0
    #endif
    @Environment(PlozziOSAppModel.self) private var appModel
    let item: MediaItem
    let isLandscape: Bool
    var interaction: PlozziOSRailInteraction = .openDetail
    var showsResumeChip: Bool = false
    var showsSeriesArtwork: Bool = false
    var isPendingRemoval: Bool = false
    let provider: (any MediaProvider)?
    var revisit: PlozziOSDetailArtworkRevisit? = nil
    var body: some View {
        if interaction == .play && item.isPlayableNow {
            PlozziOSHomePlayButton {
                Self.resolvedItem(item, appModel: appModel, playsDirectly: true)
            } label: {
                card
            } fallback: {
                detailLink
            }
        } else {
            detailLink
        }
    }

    @ViewBuilder private var detailLink: some View {
        if provider != nil || !appModel.accountsProviders.resolvedActiveAccounts.isEmpty {
            MediaArtworkZoomLink(id: item.stablePresentationID) {
                HomeRailDetailDestination(item: item, provider: provider)
            } label: {
                card
            }
            .buttonStyle(.plain)
            .task(id: revisit, priority: .utility) {
                guard !Task.isCancelled, let revisit,
                      let resources = appModel.detailRevisitResources(for: revisit.scope) else { return }
                await revisit.prepare(for: item, snapshots: resources.snapshots, replay: resources.replay)
            }
        } else {
            card
        }
    }

    static func resolvedItem(
        _ item: MediaItem, appModel: PlozziOSAppModel, playsDirectly: Bool
    ) -> MediaItem {
        #if DEBUG
        Self.routingResolutionCount += 1
        #endif
        let accounts = appModel.accountsProviders.resolvedActiveAccounts
        let identitySources = appModel.identityIndex.identitySourcesProvider
        return playsDirectly
            ? PlaybackSourceSelection.bestPlayItem(item, accounts: accounts, identitySources: identitySources)
            : PlaybackSourceSelection.bestDetailItem(item, accounts: accounts, identitySources: identitySources)
    }

    @ViewBuilder
    private var card: some View {
        PlozziOSPosterCard(
            item: item,
            style: isLandscape ? .landscape : .poster,
            showsSeriesArtwork: showsSeriesArtwork,
            // When series artwork is off, next-up episodes can expose unwatched thumbnails.
            spoilerSettings: appModel.settings.spoilers.settings,
            reservesSubtitleSpace: !isLandscape || showsSeriesArtwork,
            showsResumeChip: item.kind != .collection && (showsResumeChip || (isLandscape && !item.isPersonalVideo) || interaction == .play),
            downloadState: appModel.downloads.cachedRecord(forSelectedVersionOf: item)?.badgeState,
            // Home keeps actions on long press; episode pages also expose a visible menu.
            showsActionsMenu: false,
            isPendingRemoval: isPendingRemoval
        )
    }
}

private struct HomeRailDetailDestination: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozziOSIsRunningOnMac) private var isRunningOnMac
    let item: MediaItem
    let provider: (any MediaProvider)?

    var body: some View {
        PlozziOSHomeCardDetail(item: item, fallbackProvider: provider)
            .environment(\.plozzMetrics, PlozziOSMediaLayout.metrics(
                density: appModel.settings.density.density, dynamicTypeSize: dynamicTypeSize,
                isRunningOnMac: isRunningOnMac))
            .environment(\.plozzCardCaptionView, .related)
    }
}

private struct PlozziOSHomeCardDetail: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let item: MediaItem
    let fallbackProvider: (any MediaProvider)?

    var body: some View {
        // NavigationLink constructs its destination value while browsing. Keep
        // source resolution in the destination's body, after it is activated.
        let target = PlozziOSHomeMediaCard.resolvedItem(item, appModel: appModel, playsDirectly: false)
        if let provider = appModel.provider(for: target) ?? fallbackProvider {
            PlozziOSItemDetailView(
                appModel: appModel, provider: provider, item: target, seerService: appModel.seerService
            )
        } else {
            ContentUnavailableView(
                "Server unavailable",
                systemImage: "exclamationmark.triangle",
                description: Text("This title's server is no longer connected.")
            )
        }
    }
}

struct PlozziOSHomeLibraryCard: View {
    @ScaledMetric(relativeTo: .headline) private var providerBadgeSize: CGFloat = 24
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzCardCaptionSettings) private var captions
    let library: AggregatedLibrary?
    let artworkSource: LibraryArtworkSource?
    let width: CGFloat
    var isPoster = false

    var body: some View {
        Group {
            if let library {
                card
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(library.library.displayName)
                    .accessibilityValue(Text(library.serverName))
            } else {
                card.shimmering().accessibilityHidden(true)
            }
        }
    }

    private var card: some View {
        Group {
            if cardStyle == .framed {
                content
                    .plozzFramedMediaCard(
                        innerCornerRadius: metrics.landscapeArtworkCornerRadius
                    )
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 4)
            } else {
                content
            }
        }
    }

    private var content: some View {
        VStack(
            alignment: .leading,
            spacing: metrics.landscapeCaptionTopSpacing
        ) {
            Group {
                if let library {
                    LibraryCardArtwork(library: library, source: artworkSource)
                } else {
                    Rectangle().fill(palette.fill)
                }
            }
            .frame(width: width, height: width * (isPoster ? 1.5 : 0.6))
            .clipShape(
                RoundedRectangle(
                    cornerRadius: metrics.landscapeArtworkCornerRadius,
                    style: .continuous
                )
            )
            .plozzMediaEdge(
                cornerRadius: metrics.landscapeArtworkCornerRadius
            )

            if captions.showsLabels(in: .homeLibraries) {
                caption
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private var caption: some View {
        HStack(spacing: 8) {
            if let library {
                ProviderBrandMark(
                    provider: library.providerKind, size: providerBadgeSize,
                    mediaShareTransport: library.transportKind
                )
                .accessibilityHidden(true)
            } else {
                Circle().fill(palette.fill).frame(width: providerBadgeSize, height: providerBadgeSize)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: library?.library.title ?? " ")
                    .font(.headline)
                    .lineLimit(1)
                    .overlay(alignment: .leading) {
                        if library == nil { Capsule().fill(palette.fill).frame(width: width * 0.6, height: 8) }
                    }
                Text(verbatim: library?.serverName ?? " ")
                    .font(.caption)
                    .plozzForeground(.secondary)
                    .lineLimit(1)
                    .overlay(alignment: .leading) {
                        if library == nil { Capsule().fill(palette.fill).frame(width: width * 0.4, height: 6) }
                    }
            }
        }
        .padding(.trailing, metrics.landscapeCaptionHorizontalInset)
        .padding(
            .bottom,
            cardStyle == .framed ? metrics.landscapeCaptionInset : 0
        )
    }
}
#endif
