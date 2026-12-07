#if os(iOS)
import CoreModels
import CoreUI
import FeatureHomeCore
import FeatureSearchCore
import SwiftUI

extension EnvironmentValues {
    @Entry var plozziOSSearchIsFrontmost = true
    @Entry var openSearchPerson: ((SearchPerson) -> Void)?
}

struct PlozziOSSearchView: View {
    let appModel: PlozziOSAppModel
    let onShowSettings: () -> Void
    var keepsNavigationBar = false

    var body: some View {
        if appModel.isActiveProfileAuthorized {
            let audience = PlozziOSSearchAudience(appModel)
            PlozziOSSearchPage(
                appModel: appModel, audience: audience,
                onShowSettings: onShowSettings, keepsNavigationBar: keepsNavigationBar
            )
            .id(audience)
        }
    }
}

/// Search models capture providers and library permissions; never reuse one across viewers or grants.
struct PlozziOSSearchAudience: Hashable {
    let libraryScope: String
    let disabledLibraryKeys: Set<String>
    let allowsDiscovery: Bool
    let seerRevision: UUID?

    @MainActor init(_ app: PlozziOSAppModel) {
        libraryScope = app.navigationLibrariesScopeKey
        disabledLibraryKeys = app.settings.homeVisibility.visibility.disabledKeys
        allowsDiscovery = app.isActiveProfileAuthorized && !app.isOfflineMode && !app.isChangingOfflineMode
            && !OfflineMode.shared.isEnabled && app.offlineMode.hasNetworkConnection != false
            && !app.profiles.activeProfile.isKids
            && app.settings.navigation.showsDiscoverInSearch
        seerRevision = allowsDiscovery ? app.seerService.connectionRevision : nil
    }

    @MainActor func permitsDiscovery(in app: PlozziOSAppModel) -> Bool {
        allowsDiscovery && self == Self(app)
    }
}

private struct PlozziOSSearchPage: View {
    private var navigationTitles = NavigationTitles()
    @Environment(\.locale) private var locale
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozziOSIsOverflowDestination) private var isOverflowDestination
    @Environment(\.plozziOSSearchIsFrontmost) private var isFrontmost
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var isSearchFocused: Bool
    @State private var restingTitleHeight: CGFloat = 0
    @State private var viewModel: SearchViewModel
    @State private var browseState = LazyViewState<DiscoverBrowseModel>()
    @State private var selection = SearchSection.Kind.topResults
    @State private var isVisible = false
    @State private var revision = 0
    private let appModel: PlozziOSAppModel
    private let audience: PlozziOSSearchAudience
    private let onShowSettings: () -> Void
    private let keepsNavigationBar: Bool

    init(
        appModel: PlozziOSAppModel, audience: PlozziOSSearchAudience,
        onShowSettings: @escaping () -> Void, keepsNavigationBar: Bool
    ) {
        self.appModel = appModel
        self.audience = audience
        self.onShowSettings = onShowSettings
        self.keepsNavigationBar = keepsNavigationBar
        let search: (@Sendable (String) async throws -> MediaSearchPage)?
        let availability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
        if audience.allowsDiscovery, appModel.seerService.isConfigured {
            search = { @MainActor [weak appModel] query in
                guard let appModel, !Task.isCancelled, audience.permitsDiscovery(in: appModel) else { throw CancellationError() }
                let hits = try await appModel.seerService.searchWithPeople(query)
                guard !Task.isCancelled, audience.permitsDiscovery(in: appModel) else { throw CancellationError() }
                return hits
            }
            availability = { @MainActor [weak appModel] item in
                guard let appModel, !Task.isCancelled, audience.permitsDiscovery(in: appModel) else { return nil }
                let result = await appModel.seerService.requestAvailability(for: item)
                return !Task.isCancelled && audience.permitsDiscovery(in: appModel) ? result : nil
            }
        } else {
            search = nil
            availability = nil
        }
        _viewModel = State(initialValue: SearchViewModel(
            accounts: appModel.accountsProviders.homeAccounts,
            identitySources: appModel.identityIndex.identitySourcesProvider,
            titleIndex: appModel.identityIndex.identitySnapshotStore,
            disabledLibraryKeys: { [weak appModel] in appModel?.settings.homeVisibility.visibility.disabledKeys ?? [] },
            seerSearch: search, seerRequestAvailability: availability
        ))
    }

    var body: some View {
        let hasQuery = !SearchPolicy.normalized(viewModel.query).isEmpty
        let isActive = isFrontmost && isVisible && scenePhase == .active && !appModel.isSettingsPresented
        let browse = audience.allowsDiscovery && isActive && !hasQuery
            ? browseState.value(forKey: locale.identifier) {
                PlozziOSDiscoverView.makeModel(appModel: appModel, audience: audience, language: locale.identifier)
            } : browseState.existingValue(forKey: locale.identifier)
        let filterModel = isActive && !isSearchFocused && !hasQuery ? browse : nil
        VStack(spacing: 0) {
            PlozziOSSearchHeader(
                query: $viewModel.query,
                isFocused: $isSearchFocused,
                restingTitleHeight: $restingTitleHeight,
                filterModel: usesVerticalToolbar || isOverflowDestination || horizontalSizeClass == .regular ? nil : filterModel,
                onShowSettings: onShowSettings
            )
            .zIndex(1)
            ZStack {
                if audience.allowsDiscovery, let browse {
                    PlozziOSDiscoverView(appModel: appModel, browseModel: browse, isActive: isActive && !hasQuery)
                        .id(locale.identifier)
                        // The results follow the collapsing header and keyboard; the retained
                        // browse scroll view keeps its resting viewport and scroll position.
                        .padding(.top, !isOverflowDestination && (isSearchFocused || hasQuery) ? restingTitleHeight : 0)
                        .ignoresSafeArea(.keyboard, edges: .bottom)
                        .opacity(hasQuery ? 0 : 1)
                        .scrollDisabled(hasQuery)
                        .allowsHitTesting(!hasQuery)
                        .accessibilityHidden(hasQuery)
                }
                if hasQuery {
                    searchOutcome
                } else if !audience.allowsDiscovery {
                    ContentUnavailableView(
                        "Search your libraries",
                        systemImage: "magnifyingglass",
                        description: Text("Find titles, cast, and crew across your libraries.")
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { isSearchFocused = false })
        }
        // Compact tabs do not need a second bar above the explicit Search header.
        // Regular-width iPad keeps the bar so the system sidebar toggle remains
        // reachable when the adaptable tab sidebar is collapsed.
        .toolbar(
            horizontalSizeClass == .compact && !keepsNavigationBar && !usesVerticalToolbar ? .hidden : .visible,
            for: .navigationBar
        )
        .toolbar {
            if usesVerticalToolbar || isOverflowDestination {
                PlozziOSSettingsToolbarItem(action: onShowSettings)
            }
            if usesVerticalToolbar || isOverflowDestination || horizontalSizeClass == .regular, let filterModel {
                ToolbarItem(placement: .topBarTrailing) {
                    SearchDiscoverFilter(model: filterModel)
                }
            }
        }
        .navigationTitle(isOverflowDestination
            ? navigationTitles(NavigationLibraryLayout.searchKey, default: Text("Search")) : Text(verbatim: ""))
        .toolbarTitleDisplayMode(.inline)
        .environment(\.plozzCardCaptionView, .search)
        .onAppear { isVisible = true }
        .onDisappear { isVisible = false }
        .onChange(of: SearchPolicy.normalized(viewModel.query)) { _, _ in selection = .topResults }
        .task(id: SearchRequest(query: viewModel.query, revision: revision, isActive: isActive)) {
            guard isActive else { return }
            await viewModel.search()
        }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            if let mutation = MediaItemMutation.from(note) {
                viewModel.applyWatchedState(mutation)
            } else if hasQuery && isActive {
                revision &+= 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .identityIndexDidUpdate)) { _ in
            if hasQuery && isActive { revision &+= 1 }
        }
    }

    private struct SearchRequest: Equatable {
        let query: String
        let revision: Int
        let isActive: Bool
    }

    @ViewBuilder
    private var searchOutcome: some View {
        switch viewModel.state {
        case .idle, .loading:
            ProgressView("Searching…")
        case .empty:
            PlozzEmptyStateView("No results. Try a different search.", imageSize: 96)
                .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
        case let .failed(error):
            ContentUnavailableView {
                Label("Search unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error.userMessage)
            } actions: {
                Button("Try Again") { revision &+= 1 }
            }
        case let .loaded(sections):
            PlozziOSSearchResults(sections: sections, selection: selection) { scope in
                selection = scope
                isSearchFocused = false
            }
        }
    }
}

private struct PlozziOSSearchResults: View {
    @Environment(\.openSearchPerson) private var openPerson
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozzMetrics) private var metrics
    let sections: [SearchSection]
    let selection: SearchSection.Kind
    let onSelect: (SearchSection.Kind) -> Void

    var body: some View {
        let scopes = SearchSection.scopes(in: sections).filter { $0 != .notInLibrary }
        let scope = scopes.contains(selection) ? selection : .topResults
        let items = SearchSection.results(in: sections, scope: scope)
        let people = sections.first { $0.kind == scope }?.people ?? []
        let outside = Set(sections.first { $0.kind == .notInLibrary }?.items.map(\.stablePresentationID) ?? [])
        ScrollView {
            LazyVStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
                PlozzContentTabs(
                    options: scopes, id: \.self, selection: scope,
                    horizontalInset: PlozziOSPageHeaderLayout.horizontalInset,
                    title: { Text($0.title) }, tabIdentifier: { "search-scope-\($0.rawValue)" },
                    onSelect: onSelect
                )
                LazyVGrid(columns: columns, alignment: .leading, spacing: sizeClass == .regular ? metrics.gridSpacing : 0) {
                    ForEach(items, id: \.stablePresentationID) { item in
                        PlozziOSSearchResultRow(item: item, outsideLibrary: outside.contains(item.stablePresentationID),
                                               hasFollowingRow: !people.isEmpty || item.stablePresentationID != items.last?.stablePresentationID)
                    }
                    ForEach(people) { hit in
                        let diameter = sizeClass == .regular ? metrics.posterWidth * 0.8 : 56 * metrics.scale
                        Button {
                            openPerson?(hit)
                        } label: {
                            HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) {
                                PersonSearchPortrait(person: hit.person)
                                    .frame(width: diameter, height: diameter)
                                VStack(alignment: .leading) {
                                    Text(verbatim: hit.person.name)
                                        .font(sizeClass == .regular ? .title3.weight(.semibold) : .headline)
                                    if let credit = hit.distinguishingCredit {
                                        Text(verbatim: credit).font(.subheadline).plozzForeground(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.forward").plozzForeground(.secondary).accessibilityHidden(true)
                            }
                            .padding(.vertical, PlozziOSPageHeaderLayout.actionSpacing)
                            .plozzForeground(.primary)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search-person-\(hit.id)")
                    }
                }
                .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
            }
            .padding(.vertical)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollClipDisabled()
        .accessibilityIdentifier("search-matches")
    }

    private var columns: [GridItem] {
        let size: GridItem.Size = sizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
            ? .adaptive(minimum: max(metrics.posterWidth * 2.5, metrics.cardTitleFontSize * 19))
            : .flexible()
        return [GridItem(size, spacing: metrics.gridSpacing, alignment: .leading)]
    }
}

/// Keep a local Settings entry only when native navigation does not expose it.
private struct SearchDiscoverFilter: View {
    @Bindable var model: DiscoverBrowseModel

    var body: some View { DiscoverFilterMenu(filters: $model.filters) }
}

private struct PlozziOSSearchHeader: View {
    private var navigationTitles = NavigationTitles()
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.hasVisibleSettingsNavigationEntry) private var hasVisibleSettingsNavigationEntry
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.plozziOSIsOverflowDestination) private var isOverflowDestination
    @Binding var query: String
    @FocusState.Binding var isFocused: Bool
    @Binding var restingTitleHeight: CGFloat
    let filterModel: DiscoverBrowseModel?
    let onShowSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PlozziOSPageHeader(navigationTitles(NavigationLibraryLayout.searchKey, default: Text("Search"))) {
                if !hidesTitle, let filterModel {
                    SearchDiscoverFilter(model: filterModel).plozziOSPageAction()
                }
                if !hasVisibleSettingsNavigationEntry && !usesVerticalToolbar && !isOverflowDestination {
                    PlozziOSSettingsAvatarButton(action: onShowSettings)
                        .accessibilityIdentifier("search-settings-avatar")
                }
            }
            .padding(.bottom, 12)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { restingTitleHeight = $0 }
            .frame(height: hidesTitle ? 0 : nil, alignment: .top)
            .opacity(hidesTitle ? 0 : 1)
            .allowsHitTesting(!hidesTitle)
            .accessibilityHidden(hidesTitle)

            HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) {
                searchField
                if isActive {
                    cancelButton
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
        }
        .padding(.bottom, 10)
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: isActive)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .plozzForeground(.secondary)
            TextField(
                "Movies, shows, and people",
                text: $query,
                prompt: Text("Movies, shows, and people").foregroundColor(palette.secondaryText)
            )
            .focused($isFocused)
            .textFieldStyle(.plain)
            .foregroundStyle(palette.primaryText)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .accessibilityLabel("Search your libraries")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .plozzForeground(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background { fieldBackground }
        .contentShape(Capsule())
        .onTapGesture { isFocused = true }
        .frame(maxWidth: .infinity)
    }

    private var hidesTitle: Bool { isActive || isOverflowDestination }

    private var isActive: Bool {
        isFocused || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var cancelButton: some View {
        Button("Cancel search", systemImage: "xmark") {
            query = ""
            isFocused = false
        }
        .plozziOSPageAction()
    }

    @ViewBuilder
    private var fieldBackground: some View {
        let flat = Color.clear.settingsGroupSurface(in: Capsule())
        if #available(iOS 26.0, *), !reduceTransparency {
            // Keep both surfaces mounted; replacing the field on focus loses
            // its first responder and can interrupt typing.
            ZStack {
                flat.opacity(isActive ? 0 : 1)
                Color.clear
                    .glassEffect(.regular, in: Capsule())
                    .opacity(isActive ? 1 : 0)
            }
        } else {
            flat
        }
    }
}

private struct PlozziOSSearchResultRow: View {
    @Environment(PlozziOSAppModel.self) private var appModel
    @Environment(\.plozzMetrics) private var metrics
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.plozzShowsUnwatchedEpisodeCount) private var showsEpisodeCount
    @Environment(\.plozzSeerConnected) private var seerConnected
    let item: MediaItem
    let outsideLibrary: Bool
    let hasFollowingRow: Bool

    var body: some View {
        let spoilers = appModel.settings.spoilers.settings
        let regular = sizeClass == .regular
        let playback = MediaPlaybackIndicatorState(item)
        let hidesStatus = spoilers.shouldHideThumbnail(for: item)
        let libraryMark = playback.visibleLibraryMark(hidesStatus: hidesStatus, seerConnected: seerConnected)
        let countLabel = playback.episodeCountAccessibilityLabel(enabled: showsEpisodeCount, hidesStatus: hidesStatus)
        let width = regular ? (metrics.posterWidth * 0.8).rounded() : (56 * metrics.scale).rounded()
        let posterMetrics = metrics.fittingPosterIndicators(toWidth: width)
        let markLayout = posterMetrics.posterLibraryMarkLayout(badgeInset: metrics.cardInset)
        let cornerRadius = regular ? metrics.posterArtworkCornerRadius : markLayout.diameter / 2 + markLayout.inset
        NavigationLink {
            PlozziOSItemDetailView(appModel: appModel, provider: appModel.provider(for: item), item: item)
        } label: {
            HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) {
                PosterCardView(
                    item: item, spoilerSettings: spoilers,
                    enablesAsyncArtworkFallback: !appModel.isOfflineMode, action: {}
                )
                .artworkOnly(
                    cornerRadius: cornerRadius, cornerStyle: regular ? .continuous : .circular,
                    playbackTextSize: metrics.cardSubtitleFontSize,
                    playbackInset: metrics.cardInset, showsCornerStatus: libraryMark != .notInLibrary
                )
                .environment(\.plozzMetrics, posterMetrics)
                .frame(width: width, height: width * 1.5)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: metrics.posterCaptionTopSpacing) {
                    if spoilers.shouldHideText(for: item) {
                        Text(spoilers.maskedTitle(for: item))
                    } else {
                        Text(verbatim: item.title)
                    }
                    metadataLine(libraryMark: libraryMark, regular: regular)
                        .font(regular ? .body : .subheadline)
                        .plozzForeground(.secondary)
                    if regular, !outsideLibrary, let cue = SearchSection.availabilityCue(for: item) {
                        Label(cue, systemImage: "rectangle.stack.badge.plus").font(.caption)
                    }
                }
                .font(regular ? .title3.weight(.semibold) : .headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: PlozziOSPageHeaderLayout.actionDiameter)
            .padding(.vertical, regular ? 0 : PlozziOSPageHeaderLayout.actionSpacing)
            .contentShape(Rectangle())
            .plozzForeground(.primary)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if !regular && hasFollowingRow {
                Divider()
                    .padding(.leading, width + PlozziOSPageHeaderLayout.actionSpacing)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
        .mediaItemContextMenu(for: item)
        .accessibilityValue(countLabel.map { Text($0) } ?? Text(verbatim: ""), isEnabled: countLabel != nil)
        .accessibilityIdentifier("search-result-\(item.stablePresentationID)")
    }

    private func metadataLine(libraryMark: MediaLibraryMark?, regular: Bool) -> Text {
        var line = metadata
        if let libraryMark {
            switch libraryMark {
            case .requestable, .requested:
                let status = libraryMark == .requested ? Text("Requested") : Text("Available to request")
                return line.accessibilityLabel(Self.join(line, status))
            case .notInLibrary:
                let status = Self.inlineMark(libraryMark.systemImage, title: Text(SearchSection.Kind.notInLibrary.title))
                line = Self.join(line, status)
            }
        } else if outsideLibrary {
            line = Self.join(line, Text(SearchSection.Kind.notInLibrary.title))
        }
        if !regular, !outsideLibrary, let cue = SearchSection.availabilityCue(for: item) {
            let status = Self.inlineMark("rectangle.stack.badge.plus", title: Text(cue))
            line = Self.join(line, status)
        }
        return line
    }

    private static func inlineMark(_ symbol: String, title: Text) -> Text {
        Text(Image(systemName: symbol)) + Text(verbatim: " ") + title
    }

    private static func join(_ lhs: Text, _ rhs: Text) -> Text {
        lhs + Text(verbatim: " · ") + rhs
    }

    private var metadata: Text {
        if item.kind == .episode, let series = item.parentTitle, !series.isEmpty {
            if let code = item.seasonEpisodeLabel {
                Text(verbatim: "\(series) · \(code)")
            } else if let episode = item.episodeNumber {
                Self.join(Text(verbatim: series), Text("Episode \(episode)"))
            } else {
                Self.join(Text(verbatim: series), Text(kindTitle))
            }
        } else if item.kind == .episode, let code = item.seasonEpisodeLabel {
            Self.join(Text(kindTitle), Text(verbatim: code))
        } else if let year = item.productionYear {
            Self.join(Text(kindTitle), Text(year, format: .number.grouping(.never)))
        } else {
            Text(kindTitle)
        }
    }

    private var kindTitle: LocalizedStringResource {
        switch item.kind {
        case .movie: "Movie"
        case .series: "TV Show"
        case .episode: "Episode"
        case .season: "Season"
        case .video: "Video"
        case .folder: "Folder"
        case .mixedLibrary: "Library"
        case .collection: "Collection"
        case .playlist: "Playlist"
        case .unknown: "Other"
        }
    }
}
#endif
