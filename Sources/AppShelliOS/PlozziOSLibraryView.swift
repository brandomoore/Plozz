#if os(iOS)
import CoreModels
import CoreUI
import AppRuntime
import FeatureHomeCore
import FeatureSettings
import Observation
import SwiftUI

@MainActor
@Observable
final class PlozziOSLibrariesModel {
    private(set) var state: LoadState<[MediaLibrary]> = .idle

    func load(provider: (any MediaProvider)?) async {
        guard let provider else {
            state = .empty
            return
        }
        state = .loading
        do {
            let libraries = try await provider.libraries()
                .filter { !$0.isMusic }
            state = libraries.isEmpty ? .empty : .loaded(libraries)
        } catch is CancellationError {
            return
        } catch let error as AppError {
            state = .failed(error)
        } catch {
            state = .failed(.unknown(error.localizedDescription))
        }
    }
}

struct PlozziOSLibrariesView: View {
    @State private var model = PlozziOSLibrariesModel()

    let appModel: PlozziOSAppModel
    let onAddServer: () -> Void

    var body: some View {
        Group {
            switch model.state {
            case .idle, .loading:
                ProgressView("Loading libraries…")
            case .empty:
                ContentUnavailableView {
                    Label("No video libraries", systemImage: "rectangle.stack")
                } description: {
                    Text("This server did not return any movie or TV libraries.")
                }
            case let .loaded(libraries):
                PlozziOSLibraryList(
                    libraries: libraries,
                    provider: appModel.accountsProviders.primaryProvider,
                    settings: appModel.settings
                )
            case let .failed(error):
                ContentUnavailableView {
                    Label("Unable to load libraries", systemImage: "exclamationmark.triangle")
                } description: {
                    if let server = appModel.accountsProviders.primaryProvider?.session.server {
                        ServerIdentityChip(server: server)
                    }
                    Text(error.userMessage)
                } actions: {
                    Button("Try Again") {
                        Task {
                            await model.load(
                                provider: appModel.accountsProviders.primaryProvider
                            )
                        }
                    }
                }
            }
        }
        .navigationTitle("Home")
        .toolbarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: onAddServer) {
                    Label {
                        Text(SettingsCopy.addSource)
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            }
        }
        .task(id: appModel.accounts.map(\.connectionScopeKey)) {
            await model.load(provider: appModel.accountsProviders.primaryProvider)
        }
    }
}

private struct PlozziOSLibraryList: View {
    let libraries: [MediaLibrary]
    let provider: (any MediaProvider)?
    let settings: PlozziOSSettingsModel

    var body: some View {
        ScrollView {
            LazyVGrid(
                columns: [
                    GridItem(.adaptive(minimum: 170, maximum: 260), spacing: 16)
                ],
                spacing: 16
            ) {
                ForEach(libraries) { library in
                    if provider != nil {
                        // Value-based so the pushed grid survives a re-render of
                        // this list; see PlozziOSLibraryRoute.
                        NavigationLink(
                            value: PlozziOSLibraryRoute(
                                library: library,
                                accountID: library.sourceAccountID
                            )
                        ) {
                            PlozziOSLibraryCard(library: library)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
        }
    }
}

struct PlozziOSLibraryCard: View {
    @Environment(\.plozzCardStyle) private var cardStyle
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzCardCaptionSettings) private var captions
    let library: MediaLibrary

    var body: some View {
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(library.displayName)
    }

    private var content: some View {
        VStack(
            alignment: .leading,
            spacing: metrics.landscapeCaptionTopSpacing
        ) {
            AsyncImage(url: library.imageURL) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                Rectangle()
                    .fill(palette.fill)
                    .overlay {
                        Image(systemName: librarySymbol)
                            .font(.largeTitle)
                            .plozzForeground(.secondary)
                    }
            }
            .frame(maxWidth: .infinity)
            .aspectRatio(16 / 10, contentMode: .fit)
            .clipShape(
                RoundedRectangle(
                    cornerRadius: metrics.landscapeArtworkCornerRadius,
                    style: .continuous
                )
            )
            .plozzMediaEdge(
                cornerRadius: metrics.landscapeArtworkCornerRadius
            )

            if captions.showsLabels {
                library.displayName
                    .font(.headline)
                    .lineLimit(2)
                    .padding(.horizontal, metrics.landscapeCaptionHorizontalInset)
                    .padding(
                        .bottom,
                        cardStyle == .framed ? metrics.landscapeCaptionInset : 0
                    )
            }
        }
        .contentShape(Rectangle())
    }

    private var librarySymbol: String {
        switch library.kind {
        case .series: "tv"
        case .collection: "rectangle.stack"
        default: "film"
        }
    }
}

struct PlozziOSEditLibraryView: View {
    let appModel: PlozziOSAppModel
    var initialLibrary: AggregatedLibrary?
    var parentalAccess: () -> Bool = { false }

    var body: some View {
        if appModel.isActiveProfileAuthorized, !appModel.isOfflineMode,
           !appModel.managementRequiresParentalPIN || parentalAccess() {
            LibraryPresentationSettingsView(
                model: appModel.settings.libraryPresentation, cards: appModel.settings.cardStyle,
                visibility: appModel.settings.homeVisibility,
                accounts: appModel.accountsProviders.resolvedActiveAccounts.filter {
                    $0.provider.kind != .mediaShare && $0.provider.kind != .iptv
                },
                loader: LibraryPresentationLoader(
                    settings: appModel.settings.libraryPresentation, namespace: appModel.profiles.activeNamespace
                ),
                initialLibrary: initialLibrary
            )
            .id(appModel.navigationLibrariesScopeKey)
        } else {
            ContentUnavailableView("Setting unavailable", systemImage: "lock")
        }
    }
}

struct PlozziOSLibraryGridView: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.plozziOSIsOverflowDestination) private var isOverflowDestination
    @Environment(\.hasVisibleSettingsNavigationEntry) private var hasVisibleSettingsNavigationEntry
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .headline) private var accessiblePosterWidth: CGFloat = 116
    /// Per-profile card presentation. Decides how far a grid card insets its
    /// artwork, which is what the banner's edges have to match.
    @Environment(\.plozzCardStyle) private var cardStyle
    @State private var viewModel: LibraryBrowseViewModel
    @State private var selectedRecommendedItem: PlozziOSArtworkItemRoute?
    private let title: String   // l10n:content — library name from the server
    private let provider: any MediaProvider
    private let settings: PlozziOSSettingsModel
    /// App-wide media-share scan/enrich status, feeding the banner above the grid.
    /// Passed rather than read from the environment so the pushed destination
    /// carries it explicitly, like every other dependency on this route.
    private let scanStatus: ShareScanStatusModel?
    private let isCombinedLibrary: Bool
    private let libraryKey: String?
    private let onShowSettings: (() -> Void)?
    @State private var editingLibrary = false

    private var isPinnedLibrary: Bool { onShowSettings != nil && !isOverflowDestination }
    private var usesHeaderActions: Bool { isPinnedLibrary && !usesVerticalToolbar }

    private var profileAction: (() -> Void)? {
        usesVerticalToolbar || !hasVisibleSettingsNavigationEntry || editableLibrary != nil ? onShowSettings : nil
    }

    private var editableLibrary: AggregatedLibrary? {
        guard let libraryKey, !isCombinedLibrary, appModel.allowsHomeContentAccess,
              !appModel.managementRequiresParentalPIN, !appModel.isOfflineMode,
              let library = appModel.visibleNavigationLibraries.first(where: { $0.key == libraryKey }),
              LibraryPresentationSettingsView.supportsEditing(library) else { return nil }
        return library
    }

    private var editLibraryAction: (() -> Void)? {
        guard editableLibrary != nil else { return nil }
        let scope = appModel.navigationLibrariesScopeKey
        return {
            guard scope == appModel.navigationLibrariesScopeKey, editableLibrary != nil else { return }
            editingLibrary = true
        }
    }

    init(
        viewModel: LibraryBrowseViewModel,
        title: String,   // l10n:content — library name from the server
        provider: any MediaProvider,
        settings: PlozziOSSettingsModel,
        scanStatus: ShareScanStatusModel? = nil,
        isCombinedLibrary: Bool = false,
        libraryKey: String? = nil,
        onShowSettings: (() -> Void)? = nil
    ) {
        _viewModel = State(initialValue: viewModel)
        self.title = title
        self.provider = provider
        self.settings = settings
        self.scanStatus = scanStatus
        self.isCombinedLibrary = isCombinedLibrary
        self.libraryKey = libraryKey
        self.onShowSettings = onShowSettings
    }

    var body: some View {
        let generation = viewModel.contentGeneration
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if isPinnedLibrary {
                        PlozziOSPageHeader(Text(verbatim: title)) {
                            if usesHeaderActions {
                                Group(subviews: queryControls) { controls in
                                    ForEach(controls) { control in
                                        control.plozziOSPageAction()
                                    }
                                }
                                if let library = viewModel.fileBrowserLibrary {
                                    fileBrowserLink(library).plozziOSPageAction()
                                }
                                if let profileAction {
                                    PlozziOSSettingsAvatarButton(onEditLibrary: editLibraryAction, action: profileAction)
                                }
                            }
                        }
                    }
                    if viewModel.availableContentModes.count > 1 {
                        PlozziOSLibraryContentModeControl(viewModel: viewModel)
                    }
                    Group {
                        if viewModel.contentMode == .recommended {
                            recommendedContent.plozzDesktopMediaRailLayout()
                        } else {
                            browseContent(generation: generation)
                        }
                    }
                    .id(viewModel.contentMode)
                }
                .padding(.top, isPinnedLibrary ? 0 : 8)
                .padding(.bottom, 24)
                // Include the top padding so changing modes returns to the true
                // scroll edge instead of moving the header and navigation chrome.
                .id("library-top")
            }
            .accessibilityIdentifier("library-page")
            .onChange(of: viewModel.contentMode) { _, _ in
                proxy.scrollTo("library-top", anchor: .top)
            }
            .onChange(of: viewModel.alphabet.destination) { _, destination in
                if let destination { proxy.scrollTo(destination.index, anchor: .top) }
            }
        }
        .navigationTitle(Text(verbatim: isPinnedLibrary ? "" : title))
        .environment(\.plozzCardCaptionView, viewModel.browseScope.cardCaptionView(for: viewModel.contentMode))
        .environment(\.plozzArtworkArea, nil)
        .toolbarTitleDisplayMode(.inline)
        .toolbar(usesHeaderActions && horizontalSizeClass == .compact ? .hidden : .visible, for: .navigationBar)
        .navigationDestination(item: $selectedRecommendedItem) { route in
            PlozziOSItemDetailView(
                appModel: appModel,
                provider: provider,
                item: route.item,
                originSourceAccountID: route.item.sourceAccountID
            )
            .mediaArtworkZoomDestination(route.source)
        }
        .safeAreaInset(edge: .bottom) {
            if viewModel.collectionScanIncomplete, viewModel.state.value != nil, viewModel.pageError == nil,
               viewModel.contentMode == .collections {
                LibraryCollectionLoadingView(progress: viewModel.collectionProgress) {
                    Task { await viewModel.loadFirstPage() }
                }
                .padding()
                .frame(maxWidth: .infinity)
                .background(.regularMaterial)
            }
            if viewModel.contentMode == .recommended, let error = viewModel.recommendationError,
               viewModel.recommendationState.value != nil {
                VStack(alignment: .leading, spacing: 12) {
                    InlineErrorMessage(Text(error.userMessage))
                    recommendationFailureActions
                }
                .padding()
                .background(.regularMaterial)
            }
            if viewModel.contentMode != .recommended, let error = viewModel.pageError {
                VStack(alignment: .leading, spacing: 12) {
                    if viewModel.collectionScanIncomplete {
                        Text("Some collections haven't been checked yet. The list is incomplete.")
                    }
                    Text(viewModel.queryMessage ?? error.userMessage)
                        .plozzForeground(.secondary)
                    libraryFailureActions(error, diagnostic: viewModel.browseDiagnostic, retry: viewModel.retryFailedPages)
                }
                .padding()
                .background(.regularMaterial)
            }
        }
        .toolbar {
            if !usesHeaderActions {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    queryControls.labelStyle(.iconOnly)
                    if onShowSettings == nil, let editLibraryAction {
                        Button("Edit library", systemImage: "pencil", action: editLibraryAction)
                            .accessibilityIdentifier("library-edit")
                    }
                }
                .plozziOSPageActions()
                if let profileAction {
                    PlozziOSSettingsToolbarItem(onEditLibrary: editLibraryAction, action: profileAction)
                }
                if let library = viewModel.fileBrowserLibrary {
                    ToolbarItem(placement: .primaryAction) { fileBrowserLink(library) }
                        .plozziOSPageActions()
                }
            }
        }
        .plozzSheet(isPresented: $editingLibrary) {
            NavigationStack {
                Group {
                    if let editableLibrary {
                        PlozziOSEditLibraryView(appModel: appModel, initialLibrary: editableLibrary)
                    } else {
                        ContentUnavailableView("Setting unavailable", systemImage: "lock")
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { editingLibrary = false }
                    }
                }
            }
        }
        .task { await viewModel.loadFirstPageIfNeeded() }
        .task(id: viewModel.availableContentModes) { await viewModel.reconcileContentMode() }
        .background {
            LibraryAlphabetFeedback(letter: viewModel.alphabet.jumpingTo, message: viewModel.alphabet.message)
        }
        .onDisappear { viewModel.cancelPendingQuery() }
        .plozziOSLibraryDestination(appModel: appModel)
        .background {
            if viewModel.isMediaShare {
                ShareCatalogRefreshObserver(
                    shareID: viewModel.sourceServerID,
                    status: scanStatus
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
    }

    @ViewBuilder
    private var recommendedContent: some View {
        switch viewModel.recommendationState {
        case .idle, .loading:
            ProgressView("Loading recommendations…")
                .frame(maxWidth: .infinity, minHeight: 220)
        case .empty:
            ContentUnavailableView("No recommendations in this library", systemImage: "sparkles")
        case .loaded(let loaded):
            let sections = viewModel.visibleRecommendedRows(loaded)
            if sections.isEmpty {
                ContentUnavailableView {
                    Label("No visible rows", systemImage: "rectangle.grid.1x2")
                } actions: {
                    if editableLibrary != nil {
                        Button("Edit library") { editingLibrary = true }.plozzInlineActionButton()
                    }
                }
            }
            VStack(alignment: .leading, spacing: PlozziOSMediaRailLayout.sectionGap(metrics: metrics)) {
                ForEach(sections) { section in
                    PlozziOSLibraryRecommendationRow(
                        section: section,
                        spoilerSettings: settings.spoilers.settings,
                        showsSeriesArtwork: section.id == "continueWatching"
                            && settings.homeVisibility.continueWatchingUsesSeriesArtwork,
                        continueWatchingLayout: settings.homeVisibility.continueWatchingLayout,
                        onSelect: { selectedRecommendedItem = .init(item: $0, source: $1) }
                    )
                    .environment(\.plozzArtworkArea, section.id == "continueWatching" ? .continueWatching : .recommended)
                    .mediaItemActionContext(.init(isWatchHistoryRow: section.isWatchHistory))
                }
            }
        case .failed(let error):
            ContentUnavailableView {
                Label("Unable to load recommendations", systemImage: "exclamationmark.triangle")
            } description: {
                ForEach(viewModel.errorServers, id: \.self) { server in
                    ServerIdentityChip(server: server)
                }
                Text(error.userMessage)
            } actions: {
                recommendationFailureActions
            }
        }
    }

    @ViewBuilder
    private func browseContent(generation: Int) -> some View {
        switch viewModel.state {
        case .idle, .loading:
            if let progress = viewModel.collectionProgress {
                LibraryCollectionLoadingView(progress: progress) {
                    Task { await viewModel.loadFirstPage() }
                }
                .frame(maxWidth: .infinity, minHeight: 220)
                .padding(.horizontal)
            } else if let progress = viewModel.queryProgress {
                LibraryQueryPreparationView(progress: progress) { Task { await viewModel.cancelIndex() } }
                    .frame(height: 320)
            } else {
                ProgressView("Loading \(title)…")
                    .frame(maxWidth: .infinity, minHeight: 220)
            }
        case .empty:
            ContentUnavailableView {
                Label {
                    Text(viewModel.emptyMessage)
                } icon: {
                    Image(systemName: "rectangle.stack")
                }
            }
        case let .loaded(total):
            if total == 0 {
                ContentUnavailableView {
                    Label {
                        Text(viewModel.emptyMessage)
                    } icon: {
                        Image(systemName: "rectangle.stack")
                    }
                }
            } else {
                scanBanner
                LazyVGrid(
                    columns: gridColumns,
                    spacing: 18
                ) {
                    ForEach(0..<total, id: \.self) { index in
                        PlozziOSLibraryItemCell(
                            slot: viewModel.slot(at: index),
                            index: index,
                            generation: generation,
                            style: viewModel.gridStyle == .landscape ? .landscape : .poster,
                            provider: provider,
                            isCombinedLibrary: isCombinedLibrary,
                            childFolderLibrary: viewModel.childFolderLibrary(for:),
                            playlistOrigin: { viewModel.playlistOrigin(at: index) },
                            onAppear: { await viewModel.itemAppeared(at: index, generation: generation) },
                            onDisappear: { viewModel.itemDisappeared(at: index, generation: generation) }
                        )
                        .id(index)
                    }
                }
                .padding(.horizontal, gridInset)
                .accessibilityIdentifier("library-grid")
            }
        case let .failed(error):
            ContentUnavailableView {
                Label("Unable to load \(title)", systemImage: "exclamationmark.triangle")
            } description: {
                ForEach(viewModel.errorServers, id: \.self) { server in
                    ServerIdentityChip(server: server)
                }
                Text(viewModel.queryMessage ?? error.userMessage)
            } actions: {
                libraryFailureActions(error, diagnostic: viewModel.browseDiagnostic) { await viewModel.loadFirstPage() }
            }
        }
    }

    private var recommendationFailureActions: some View {
        libraryFailureActions(viewModel.recommendationsServerUnreachable ? .serverUnreachable : nil,
                              diagnostic: viewModel.recommendationDiagnostic, retry: viewModel.loadRecommendations)
    }

    @ViewBuilder
    private func libraryFailureActions(
        _ error: AppError?, diagnostic: LibraryLoadDiagnostic?, retry: @escaping () async -> Void
    ) -> some View {
        if !appModel.isOfflineMode, error == .serverUnreachable, let server = viewModel.singleSourceServer, server.provider == .plex {
            PlozziOSPlexNetworkRecovery(server: server, failure: .serverUnreachable, retry: retry)
        }
        ContentFailureActions(report: diagnostic.map(PlaybackDiagnosticReport.library)) {
            Task { await retry() }
        }
    }

    private func fileBrowserLink(_ library: MediaLibrary) -> some View {
        NavigationLink(value: PlozziOSLibraryRoute(
            library: library, accountID: library.sourceAccountID ?? provider.session.server.id
        )) {
            Label("Browse Files", systemImage: "folder")
        }
    }

    @ViewBuilder
    private var queryControls: some View {
        if viewModel.showsFilterMenu {
            LibraryFilterMenu(
                filters: viewModel.filters, capabilities: viewModel.queryCapabilities, facets: viewModel.queryFacets,
                isLoading: viewModel.facetsLoading, hasError: viewModel.facetsError != nil,
                onChange: { value in Task { await viewModel.setFilters(value) } },
                onLoadFacets: { await viewModel.loadQueryFacetsIfNeeded() },
                onRetry: { Task { await viewModel.loadQueryFacetsIfNeeded(retry: true) } }
            )
            .frame(minWidth: 44, minHeight: 44)
        }
        if !viewModel.availableSortFields.isEmpty {
            sortControl
        }
    }

    private var gridColumns: [GridItem] {
        guard dynamicTypeSize.isAccessibilitySize else {
            if viewModel.gridStyle == .landscape {
                return settings.density.density.iOSLandscapeGridColumns(
                    horizontalSizeClass: horizontalSizeClass, isRunningOnMac: metrics.usesDesktopSizing
                )
            }
            if viewModel.browseScope == .library, settings.density.density == .standard,
               UIDevice.current.userInterfaceIdiom == .phone, horizontalSizeClass == .compact, verticalSizeClass == .regular {
                // Fit three whole columns from a 375-point phone up, keeping both artwork keylines.
                let gap: CGFloat = 12
                let minimum = (375 - 2 * gridInset - 2 * gap) / 3
                return [GridItem(.adaptive(minimum: minimum), spacing: gap)]
            }
            return settings.density.density.iOSPosterGridColumns(
                horizontalSizeClass: horizontalSizeClass, isRunningOnMac: metrics.usesDesktopSizing
            )
        }
        if horizontalSizeClass == .compact {
            return [GridItem(.flexible(), spacing: 16)]
        }
        let minimum = accessiblePosterWidth * settings.density.density.scale
        let desktopMinimum = viewModel.gridStyle == .landscape ? metrics.landscapeWidth : metrics.posterWidth
        return [GridItem(.adaptive(minimum: metrics.usesDesktopSizing ? max(minimum, desktopMinimum) : minimum), spacing: 16)]
    }

    /// Live scan/enrich progress for the media share backing THIS library, above
    /// the grid so it explains a wall that's short or still growing. Renders
    /// nothing for a server-backed library or an idle share, and does its own
    /// status lookup so progress ticks never reach the grid.
    ///
    /// Horizontally it lines up with the poster ARTWORK below it, not the grid's
    /// column edges: a card insets its artwork inside its own surface, so matching
    /// only the grid padding leaves the banner overhanging every poster by that
    /// inset. Matches the tvOS treatment exactly.
    @ViewBuilder
    private var scanBanner: some View {
        if viewModel.isMediaShare {
            ShareScanProgressBanner(
                status: scanStatus,
                shareID: viewModel.sourceServerID
            )
            .padding(.horizontal, horizontalInset)
        }
    }

    /// How far a grid card insets its artwork inside its own footprint.
    private var posterArtworkInset: CGFloat {
        cardStyle == .framed ? metrics.cardInset : metrics.borderlessCardSideMargin
    }

    private var horizontalInset: CGFloat {
        PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass)
    }

    private var gridInset: CGFloat { horizontalInset - posterArtworkInset }

    private var sortControl: some View {
        BrowseSortMenu(sort: viewModel.sort, fields: viewModel.availableSortFields) { sort in
            Task { await viewModel.setSort(sort) }
        }
        .accessibilityIdentifier("library-sort")
    }

}

private struct PlozziOSLibraryContentModeControl: View {
    let viewModel: LibraryBrowseViewModel
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        PlozzContentTabs(
            options: viewModel.availableContentModes, id: \.self,
            selection: viewModel.contentMode,
            horizontalInset: PlozziOSPageLayout.horizontalInset(for: horizontalSizeClass),
            title: { Text($0.displayName) },
            tabIdentifier: { "library-mode-\($0.rawValue)" }
        ) { mode in
            Task { await viewModel.setContentMode(mode) }
        }
        .accessibilityLabel("Show")
        .accessibilityIdentifier("library-content-mode")
    }
}

struct PlozziOSLibraryRecommendationRow: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozzCardStyle) private var cardStyle
    let section: LibrarySection
    let spoilerSettings: SpoilerSettings
    let showsSeriesArtwork: Bool
    var continueWatchingLayout: ContinueWatchingCardLayout = .landscape
    let onSelect: (MediaItem, MediaArtworkZoomSource) -> Void

    var body: some View {
        let style: PosterCardView.Style = section.id == "continueWatching"
            ? continueWatchingLayout.cardStyle
            : (section.style.forMediaGroup(section.items) == .poster ? .poster : .landscape)
        PlozziOSHomeRailLayout(isContinueWatching: style == .landscape && section.id == "continueWatching") { metrics in
            rail(metrics: metrics, style: style)
        }
    }

    private func rail(metrics: PlozzMetrics, style: PosterCardView.Style) -> some View {
        let inset = PlozziOSPageLayout.horizontalInset(
            for: horizontalSizeClass, usesDesktopSizing: metrics.usesDesktopSizing
        )
        return PlozziOSMediaSection(
            title: section.displayName,
            artworkInset: cardStyle == .framed ? metrics.cardInset : 0
        ) {
            ScrollView(.horizontal) {
                LazyHStack(
                    alignment: .top,
                    spacing: PlozziOSMediaRailLayout.stackSpacing(metrics: metrics, cardStyle: cardStyle)
                ) {
                    ForEach(MediaRowView.uniqued(section.items), id: \.stablePresentationID) { item in
                        let itemStyle: PosterCardView.Style = section.id != "continueWatching" && item.isPersonalVideo ? .landscape : style
                        MediaArtworkZoomButton(id: item.stablePresentationID) { source in
                            onSelect(item, source)
                        } label: {
                            PlozziOSPosterCard(
                                item: item, style: itemStyle,
                                showsSeriesArtwork: showsSeriesArtwork,
                                spoilerSettings: spoilerSettings,
                                showsResumeChip: section.id == "continueWatching"
                            )
                            .frame(width: metrics.cardSlotWidth(
                                for: itemStyle, cardStyle: cardStyle, showsSeriesArtwork: showsSeriesArtwork
                            ))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
            .contentMargins(.horizontal,
                            PlozziOSMediaRailLayout.artworkAlignedInset(inset, metrics: metrics, cardStyle: cardStyle),
                            for: .scrollContent)
            .plozziOSMediaRailClearance()
        }
    }

}

private struct PlozziOSLibraryItemCell: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    let slot: LibrarySlot?
    let index: Int
    let generation: Int
    var style: PosterCardView.Style = .poster
    let provider: any MediaProvider
    var isCombinedLibrary = false
    let childFolderLibrary: (MediaItem) -> MediaLibrary?
    let playlistOrigin: () -> VideoPlaylistPlaybackOrigin?
    let onAppear: () async -> Void
    let onDisappear: () -> Void

    var body: some View {
        Group {
            if let item = slot?.item {
                if let route = CollectionBrowseRoute(
                    item: item, fallbackAccountID: provider.session.server.id
                ) {
                    MediaArtworkZoomValueLink(
                        id: item.stablePresentationID, value: PlozziOSLibraryRoute(collection: route)
                    ) {
                        card
                    }
                    .buttonStyle(.plain)
                } else if let library = childFolderLibrary(item) {
                    NavigationLink(
                        value: PlozziOSLibraryRoute(
                            library: library,
                            accountID: library.sourceAccountID ?? provider.session.server.id
                        )
                    ) {
                        card
                    }
                    .buttonStyle(.plain)
                } else if isCombinedLibrary {
                    MediaArtworkZoomLink(id: item.stablePresentationID) {
                        PlozziOSItemPage(appModel: appModel, item: item)
                    } label: {
                        card
                    }
                    .buttonStyle(.plain)
                } else {
                    MediaArtworkZoomLink(id: item.stablePresentationID) {
                        PlozziOSItemDetailView(
                            appModel: appModel,
                            provider: provider,
                            item: item,
                            originSourceAccountID: item.sourceAccountID,
                            playlistOrigin: playlistOrigin()
                        )
                    } label: {
                        card
                    }
                    .buttonStyle(.plain)
                }
            } else {
                card
            }
        }
        .task(id: generation) { await onAppear() }
        .onDisappear(perform: onDisappear)
    }

    private var card: some View {
        Group {
            if let item = slot?.item, item.kind == .folder {
                MediaFolderCardLabel(item: item)
            } else {
                PlozziOSPosterCard(
                    item: slot?.item,
                    style: style,
                    spoilerSettings: appModel.settings.spoilers.settings,
                    reservesSubtitleSpace: true
                )
            }
        }
    }
}
#endif
