#if os(iOS)
import CoreModels
import CoreNetworking
import CoreUI
import FeatureHomeCore
import FeatureMusic
import FeatureSearchCore
import SwiftUI

extension EnvironmentValues {
    @Entry var plozziOSSearchIsFrontmost = true
    @Entry var plozziOSSearchFocusRequest = 0
    @Entry var plozziOSSpokenSearch: Binding<SiriMediaSession.Search?>?
    @Entry var openSearchPerson: ((SearchPerson) -> Void)?
}

struct PlozziOSSearchView: View {
    let appModel: PlozziOSAppModel
    let onShowSettings: () -> Void
    var keepsNavigationBar = false

    var body: some View {
        if appModel.isActiveProfileAuthorized {
            let audience = PlozziOSSearchAudience(appModel)
            let page = PlozziOSSearchPage(
                appModel: appModel, audience: audience,
                onShowSettings: onShowSettings, keepsNavigationBar: keepsNavigationBar
            )
            .id(audience)
            if #available(iOS 26.0, *) {
                page.scrollEdgeEffectStyle(.soft, for: .top)
            } else {
                page
            }
        }
    }
}

/// Search models capture providers and library permissions; never reuse one across viewers or grants.
struct PlozziOSSearchAudience: Hashable {
    let libraryScope: String
    let disabledLibraryKeys: Set<String>
    let allowsDiscovery: Bool
    let online: Bool
    let isKids: Bool
    let seerRevision: UUID?

    @MainActor init(_ app: PlozziOSAppModel) {
        libraryScope = app.navigationLibrariesScopeKey
        disabledLibraryKeys = app.settings.homeVisibility.visibility.disabledKeys
        isKids = app.profiles.activeProfile.isKids
        online = !app.isOfflineMode && !app.isChangingOfflineMode
            && !OfflineMode.shared.isEnabled && app.offlineMode.hasNetworkConnection != false
        allowsDiscovery = app.isActiveProfileAuthorized && online && !isKids
            && app.settings.navigation.showsDiscoverInSearch
        seerRevision = allowsDiscovery ? app.seerService.connectionRevision : nil
    }

    @MainActor func permitsDiscovery(in app: PlozziOSAppModel) -> Bool {
        allowsDiscovery && self == Self(app)
    }
}

private struct PlozziOSSearchPage: View {
    @Environment(\.locale) private var locale
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.plozziOSSearchIsFrontmost) private var isFrontmost
    @Environment(\.plozziOSSearchFocusRequest) private var focusRequest
    @Environment(\.plozziOSSpokenSearch) private var spokenSearch
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openSearchPerson) private var openPerson
    @Environment(\.themePalette) private var palette
    @FocusState private var isSearchFocused: Bool
    @State private var isSearchPresented = false
    @State private var fieldBarHeight: CGFloat = 0
    @State private var viewModel: SearchViewModel
    @State private var browseState = LazyViewState<DiscoverBrowseModel>()
    @State private var selection = SearchSection.Kind.topResults
    @State private var selectedMusic: MusicSearchSelection?
    @State private var isVisible = false
    @State private var revision = 0
    @State private var recents: [RecentSearchResult] = []
    @State private var historyFailed = false
    private let history: RecentSearchStore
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
        let accounts = appModel.accountsProviders.homeAccounts
        history = RecentSearchStore(namespace: appModel.profiles.activeNamespace, audience: .init(
            accounts: accounts, hiddenLibraries: audience.disabledLibraryKeys, kids: audience.isKids,
            offline: appModel.isOfflineMode, discover: audience.allowsDiscovery,
            server: appModel.seerService.serverIdentity, user: appModel.seerService.requestIdentity.userID
        ), accounts: accounts)
        let search: (@Sendable (String) async throws -> MediaSearchPage)?
        let availability: (@Sendable (MediaItem) async -> MediaRequestAvailability?)?
        if audience.allowsDiscovery, appModel.seerService.hasRequestDestination {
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
            accounts: accounts,
            identitySources: appModel.identityIndex.identitySourcesProvider,
            titleIndex: appModel.identityIndex.identitySnapshotStore,
            disabledLibraryKeys: { [weak appModel] in appModel?.settings.homeVisibility.visibility.disabledKeys ?? [] },
            musicLibraries: { [weak appModel] in
                guard let appModel else { return [:] }
                return Self.musicContext(appModel, audience: audience)?.visibleLibraryIDs ?? [:]
            },
            libraryIsCurrent: { [weak appModel] in
                guard let appModel else { return false }
                return appModel.isActiveProfileAuthorized && audience == .init(appModel)
            },
            searchesStudioCredits: audience.online,
            seerSearch: search, seerRequestAvailability: availability
        ))
    }

    var body: some View {
        let compactHeader = horizontalSizeClass == .compact && !keepsNavigationBar && !usesVerticalToolbar
        let hasQuery = !SearchPolicy.normalized(viewModel.query).isEmpty
        let isEditing = isSearchPresented || hasQuery
        let showsRecents = isEditing && !hasQuery
        let isActive = isFrontmost && isVisible && scenePhase == .active && !appModel.isSettingsPresented
        // Lay out the first rail with the heading. Only its network work needs onAppear.
        let browse = audience.allowsDiscovery && isFrontmost && !isEditing && !appModel.isSettingsPresented
            ? browseState.value(forKey: locale.identifier) {
                audience.makeBrowseModel(appModel: appModel, language: locale.identifier)
            } : browseState.existingValue(forKey: locale.identifier)
        let heading = PlozziOSSearchTitle(filterModel: browse, onShowSettings: onShowSettings)
            .padding(.bottom, 12)
            .anchorPreference(key: SearchHeadingBounds.self, value: .bounds) { $0 }
            .allowsHitTesting(!isEditing)
            .accessibilityHidden(isEditing)
        ZStack {
            ZStack {
                if audience.allowsDiscovery, let browse {
                    PlozziOSDiscoverView(appModel: appModel, browseModel: browse, isActive: isActive && !isEditing) {
                        VStack(spacing: 0) {
                            heading
                            Color.clear.frame(height: fieldBarHeight)
                        }
                    }
                    .id(locale.identifier)
                    .ignoresSafeArea(.keyboard, edges: .bottom)
                    .scrollDisabled(isEditing)
                    .accessibilityHidden(isEditing)
                } else if !isEditing {
                    VStack(spacing: 0) {
                        heading
                        if !audience.allowsDiscovery {
                            ContentUnavailableView(
                                "Search your libraries",
                                systemImage: "magnifyingglass",
                                description: viewModel.musicLibraries.isEmpty ? Text("Search by movie, show, person, or studio.") : nil
                            )
                            .padding(.top, fieldBarHeight)
                        } else {
                            Spacer()
                        }
                    }
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16)) { $0.opacity(isEditing ? 0 : 1) }
            .allowsHitTesting(!isEditing)
            .accessibilityHidden(isEditing)
            if hasQuery { searchOutcome }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { isSearchFocused = false })
        .overlayPreferenceValue(SearchHeadingBounds.self) { anchor in
            GeometryReader { proxy in
                let heading = anchor.map { proxy[$0] } ?? .zero
                let underlapsHeader = isEditing || heading.minY < -1
                PlozziOSSearchFieldBar(query: $viewModel.query, isFocused: $isSearchFocused,
                                       includesMusic: !viewModel.musicLibraries.isEmpty,
                                       isActive: isEditing, showsGlass: underlapsHeader, cancel: cancelSearch)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldBarHeight = $0 }
                    .background(alignment: .top) {
                        ZStack {
                            if showsRecents { recentSearches.transition(.identity) }
                        }
                        .frame(height: proxy.size.height)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16).delay(0.16)) {
                            $0.opacity(showsRecents ? 1 : 0)
                        }
                    }
                    // Field, Clear and rows travel together; only the history's opacity is delayed.
                    .geometryGroup()
                    .offset(y: isEditing ? 0 : max(0, heading.maxY))
                    .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: isEditing)
            }
        }
        .modifier(SearchNavigationChrome(compact: compactHeader))
        .navigationDestination(item: $selectedMusic) { selection in
            if let music = appModel.music, let context = Self.musicContext(appModel, audience: audience) {
                MusicSearchDestination(selection: selection, context: context, controller: music.player.controller,
                                       authenticatedHTTPResolver: appModel.authenticatedHTTPResolver,
                                       showNowPlaying: Binding(get: { music.player.isPresented }, set: { music.player.isPresented = $0 }))
            } else {
                Color.clear.onAppear { selectedMusic = nil }
            }
        }
        .navigationTitle(Text(verbatim: ""))
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if usesVerticalToolbar {
                if audience.allowsDiscovery, !isEditing, let browse {
                    ToolbarItem(placement: .topBarTrailing) {
                        SearchDiscoverFilter(model: browse).labelStyle(.iconOnly)
                    }
                    .plozziOSPageActions()
                }
                PlozziOSSettingsToolbarItem(action: onShowSettings)
            }
        }
        .environment(\.plozzCardCaptionView, .search)
        .onChange(of: isSearchFocused) { _, focused in
            if focused {
                // Start docking after the keyboard's focus transaction so the field doesn't snap.
                loadRecents()
                isSearchPresented = true
            }
        }
        .onAppear { isVisible = true }
        .onDisappear {
            isVisible = false
            isSearchFocused = false
        }
        .onChange(of: isFrontmost) { _, frontmost in
            if !frontmost {
                isSearchFocused = false
                isSearchPresented = false
            }
        }
        .onChange(of: focusRequest) {
            if isActive { isSearchFocused = true }
        }
        .onChange(of: isActive ? spokenSearch?.wrappedValue?.id : nil, initial: true) { _, id in
            guard let id, let request = spokenSearch?.wrappedValue, request.id == id else { return }
            spokenSearch?.wrappedValue = nil
            guard request.isCurrent(in: appModel) else { return }
            viewModel.query = request.term
        }
        .onChange(of: SearchPolicy.normalized(viewModel.query)) { _, _ in selection = .topResults }
        .task(id: SearchRequest(query: viewModel.query, revision: revision, historyRevision: viewModel.watchHistoryRevision,
                                musicLibraries: viewModel.musicLibraries, isActive: isActive)) {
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

    private struct SearchHeadingBounds: PreferenceKey {
        static var defaultValue: Anchor<CGRect>? { nil }
        static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
            value = nextValue() ?? value
        }
    }

    private struct SearchRequest: Equatable {
        let query: String
        let revision: Int
        let historyRevision: UInt64?
        let musicLibraries: [String: [String]]
        let isActive: Bool
    }

    private var recentSearches: some View {
        GeometryReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if historyFailed || !recents.isEmpty {
                        HStack {
                            Text("Recently Searched").font(.headline).accessibilityAddTraits(.isHeader)
                            Spacer()
                            Button("Clear") {
                                history.clear()
                                loadRecents()
                            }
                            .plozzInlineActionButton()
                            .tint(palette.primaryText)
                            .accessibilityLabel("Clear recent searches")
                        }
                        if historyFailed { Text("Recent searches unavailable").plozzForeground(.secondary) }
                        ForEach(recents) { result in
                            switch result {
                            case .item(let item):
                                PlozziOSSearchResultRow(item: item, outsideLibrary: false,
                                                       hasFollowingRow: recents.last?.id != result.id) { record(result) }
                            case .person(let person):
                                PlozziOSSearchPersonRow(hit: person) { open(person) }
                            }
                        }
                    }
                }
                .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
                .padding(.top, fieldBarHeight + 8)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .topLeading)
                .background { Color.clear.contentShape(Rectangle()).onTapGesture(perform: cancelSearch) }
            }
            .accessibilityIdentifier("search-recents")
        }
    }

    private func loadRecents() {
        do {
            recents = try history.results()
            historyFailed = false
        } catch {
            recents = []
            historyFailed = true
            PlozzLog.app.error("Could not read local search selections.")
        }
    }

    private func cancelSearch() {
        isSearchPresented = false
        isSearchFocused = false
        viewModel.query = ""
    }

    private func open(_ person: SearchPerson) {
        guard appModel.isActiveProfileAuthorized, audience == .init(appModel), let openPerson else { return }
        record(.person(person))
        openPerson(person)
    }

    private static func musicContext(_ app: PlozziOSAppModel, audience: PlozziOSSearchAudience) -> MusicContext? {
        guard audience.online, app.isActiveProfileAuthorized, audience == .init(app),
              let music = app.music, let authorization = music.authorizationID,
              authorization == PlozziOSMusicRuntime.authorizationID(appModel: app) else { return nil }
        return music.availability.searchContext(accounts: app.accountsProviders.homeAccounts,
                                                profileID: app.profiles.activeProfileID, visibility: app.settings.homeVisibility.visibility)
    }

    private func openMusic(_ hit: MusicSearchHit) {
        guard let music = appModel.music, let context = Self.musicContext(appModel, audience: audience) else { return }
        isSearchFocused = false
        let scope = context.landingCacheKey
        MusicSearchSelection.open(
            hit, context: context, controller: music.player.controller, authenticatedHTTPResolver: appModel.authenticatedHTTPResolver,
            isAuthorized: { [weak appModel, audience] in
                guard let appModel else { return false }
                return Self.musicContext(appModel, audience: audience)?.landingCacheKey == scope
            }, showNowPlaying: { music.player.isPresented = true }, push: { selectedMusic = $0 }
        )
    }

    private func record(_ result: RecentSearchResult) {
        guard appModel.isActiveProfileAuthorized, audience == .init(appModel) else { return }
        do {
            try history.record(result)
            loadRecents()
        } catch {
            historyFailed = true
            PlozzLog.app.error("Could not save local search selection.")
        }
    }

    @ViewBuilder
    private var searchOutcome: some View {
        switch viewModel.state {
        case .idle, .loading:
            ProgressView("Searching…")
                .padding(.top, fieldBarHeight)
        case .empty:
            PlozzEmptyStateView("No results. Try a different search.", imageSize: 96)
                .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
                .padding(.top, fieldBarHeight)
        case let .failed(error):
            ContentUnavailableView {
                Label("Search unavailable", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error.userMessage)
            } actions: {
                Button("Try Again") { revision &+= 1 }
            }
            .padding(.top, fieldBarHeight)
        case let .loaded(sections):
            PlozziOSSearchResults(sections: sections, selection: selection, headerHeight: fieldBarHeight,
                                  musicAccounts: Self.musicContext(appModel, audience: audience)?.accounts ?? [],
                                  recordItem: { record(.item($0)) }, openPerson: open, openMusic: openMusic) { scope in
                selection = scope
                isSearchFocused = false
            }
        }
    }
}

private struct SearchNavigationChrome: ViewModifier {
    let compact: Bool
    @State private var windowTop: CGFloat?

    func body(content: Content) -> some View {
        if #available(iOS 26, *), compact {
            // Keep the system bar as the scroll-edge owner, but don't add an empty
            // toolbar-height gap between the status bar and Search's own controls.
            GeometryReader { proxy in
                let top = proxy.frame(in: .global).minY
                content.padding(.top, -max(0, top - (windowTop ?? top)))
            }
            .background {
                PlozziOSWindowSafeAreaTopReader { windowTop = $0 }
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .toolbar(.visible, for: .navigationBar)
        } else {
            content.toolbar(compact ? .hidden : .visible, for: .navigationBar)
        }
    }
}

struct PlozziOSSearchResults: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.plozzMetrics) private var metrics
    @State private var gridWidth: CGFloat = 0
    let sections: [SearchSection]
    let selection: SearchSection.Kind
    let headerHeight: CGFloat
    let musicAccounts: [ResolvedAccount]
    let recordItem: (MediaItem) -> Void
    let openPerson: (SearchPerson) -> Void
    let openMusic: (MusicSearchHit) -> Void
    let onSelect: (SearchSection.Kind) -> Void

    var body: some View {
        let scopes = SearchSection.scopes(in: sections).filter { $0 != .notInLibrary }
        let scope = scopes.contains(selection) ? selection : .topResults
        let section = sections.first { $0.kind == scope }
        let items = section?.items ?? []
        let outside = Set(sections.first { $0.kind == .notInLibrary }?.items.map(\.stablePresentationID) ?? [])
        ScrollView {
            VStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
                PlozzContentTabs(
                    options: scopes, id: \.self, selection: scope,
                    horizontalInset: PlozziOSPageHeaderLayout.horizontalInset,
                    tabPadding: sizeClass == .compact && scopes.contains(.music) ? 12 : 20,
                    title: { Text($0.title) }, tabIdentifier: { "search-scope-\($0.rawValue)" },
                    onSelect: onSelect
                )
                let peopleList = scope == .castAndCrew
                LazyVGrid(columns: peopleList ? [GridItem(.flexible())] : columns, alignment: .leading,
                          spacing: sizeClass == .regular && !peopleList ? metrics.gridSpacing : 0) {
                    ForEach(section?.resultGroups(columns: columnCount) ?? []) { group in
                        Section {
                            rows(items[group.itemRange], outside: outside, more: !group.people.isEmpty)
                            ForEach(group.music) { hit in
                                MusicSearchResultView(hit: hit, accounts: musicAccounts) { openMusic(hit) }
                            }
                            ForEach(group.people) { hit in
                                PlozziOSSearchPersonRow(hit: hit, listStyle: peopleList,
                                                       showsDivider: peopleList && hit.id != group.people.last?.id) { openPerson(hit) }
                            }
                        } header: {
                            if let title = group.title {
                                Text(title)
                                    .font(PlozzRailTitle.font(sectionHeaderFontSize: metrics.sectionHeaderFontSize))
                                    .plozzForeground(.primary)
                                    .padding(.top, sizeClass == .regular ? 0 : PlozziOSPageHeaderLayout.actionSpacing)
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
                .padding(.horizontal, peopleList && sizeClass == .regular ? 32 : PlozziOSPageHeaderLayout.horizontalInset)
            }
            .padding(.vertical)
            .padding(.top, headerHeight)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollClipDisabled()
        .accessibilityIdentifier("search-matches")
    }

    private func rows(_ items: ArraySlice<MediaItem>, outside: Set<String>, more: Bool) -> some View {
        ForEach(items, id: \.stablePresentationID) { item in
            PlozziOSSearchResultRow(item: item, outsideLibrary: outside.contains(item.stablePresentationID),
                                   hasFollowingRow: more || item.stablePresentationID != items.last?.stablePresentationID) {
                recordItem(item)
            }
        }
    }

    private var columnCount: Int {
        guard sizeClass == .regular, !dynamicTypeSize.isAccessibilitySize else { return 1 }
        let minimum = max(metrics.posterWidth * 2.5, metrics.cardTitleFontSize * 19)
        return max(1, Int((gridWidth + metrics.gridSpacing) / (minimum + metrics.gridSpacing)))
    }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: metrics.gridSpacing, alignment: .leading), count: columnCount)
    }
}

private struct PlozziOSSearchPersonRow: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.plozzMetrics) private var metrics
    let hit: SearchPerson
    var listStyle = false
    var showsDivider = false
    let open: () -> Void

    var body: some View {
        let diameter = sizeClass == .regular ? (listStyle ? 76 * metrics.scale : metrics.posterWidth * 0.8) : 56 * metrics.scale
        Button(action: open) {
            HStack(spacing: PlozziOSPageHeaderLayout.actionSpacing) {
                PersonSearchPortrait(person: hit.person)
                    .frame(width: diameter, height: diameter)
                VStack(alignment: .leading) {
                    Text(verbatim: hit.person.name)
                        .font(listStyle ? .body : (sizeClass == .regular ? .title3.weight(.semibold) : .headline))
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
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider().padding(.leading, diameter + PlozziOSPageHeaderLayout.actionSpacing)
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("search-person-\(hit.id)")
    }
}

private struct SearchDiscoverFilter: View {
    @Bindable var model: DiscoverBrowseModel

    var body: some View { DiscoverFilterMenu(filters: $model.filters) }
}

private struct PlozziOSSearchTitle: View {
    private var navigationTitles = NavigationTitles()
    @Environment(\.hasVisibleSettingsNavigationEntry) private var hasVisibleSettingsNavigationEntry
    @Environment(\.plozziOSUsesVerticalToolbar) private var usesVerticalToolbar
    let filterModel: DiscoverBrowseModel?
    let onShowSettings: () -> Void

    var body: some View {
        PlozziOSPageHeader(navigationTitles(NavigationLibraryLayout.searchKey, default: Text("Search"))) {
            if !usesVerticalToolbar, let filterModel {
                SearchDiscoverFilter(model: filterModel).plozziOSPageAction()
            }
            if !usesVerticalToolbar && !hasVisibleSettingsNavigationEntry {
                PlozziOSSettingsAvatarButton(action: onShowSettings)
                    .accessibilityIdentifier("search-settings-avatar")
            }
        }
    }
}

private struct PlozziOSSearchFieldBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var query: String
    @FocusState.Binding var isFocused: Bool
    let includesMusic: Bool
    let isActive: Bool
    let showsGlass: Bool
    let cancel: () -> Void

    var body: some View {
        ZStack(alignment: .trailing) {
            PlozziOSSearchField(
                includesMusic ? Text("Search your libraries") : Text("Movies, shows, people, and studios"),
                query: $query, isFocused: $isFocused,
                label: Text("Search your libraries"), showsGlass: showsGlass
            )
            .padding(.trailing, isActive ? PlozziOSPageHeaderLayout.actionDiameter + PlozziOSPageHeaderLayout.actionSpacing : 0)
            cancelButton
                .opacity(isActive ? 1 : 0)
                .scaleEffect(isActive || reduceMotion ? 1 : 0.85)
                .accessibilityHidden(!isActive)
                .allowsHitTesting(isActive)
        }
        .padding(.horizontal, PlozziOSPageHeaderLayout.horizontalInset)
        .padding(.bottom, 10)
    }

    private var cancelButton: some View {
        Button("Cancel search", systemImage: "xmark", action: cancel)
            .plozziOSPageAction()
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
    let open: () -> Void

    var body: some View {
        let spoilers = appModel.settings.spoilers.settings
        let regular = sizeClass == .regular
        let playback = MediaPlaybackIndicatorState(item)
        let hidesStatus = spoilers.shouldHideThumbnail(for: item)
        let libraryMark = playback.visibleLibraryMark(hidesStatus: hidesStatus, seerConnected: seerConnected)
        let countLabel = playback.episodeCountAccessibilityLabel(enabled: showsEpisodeCount, hidesStatus: hidesStatus)
        let width = regular ? CardGeometry.searchPosterWidth(for: metrics.posterWidth) : (56 * metrics.scale).rounded()
        let posterMetrics = metrics.fittingPosterIndicators(toWidth: width)
        let markLayout = posterMetrics.posterLibraryMarkLayout(badgeInset: metrics.cardInset)
        let cornerRadius = regular ? metrics.posterArtworkCornerRadius : markLayout.diameter / 2 + markLayout.inset
        NavigationLink {
            PlozziOSItemDetailView(appModel: appModel, provider: appModel.provider(for: item), item: item)
                .onAppear(perform: open)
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
                let status = libraryMark == .requested
                    ? Text(item.heroCTA(seerConnected: seerConnected).requestStatusTitle)
                    : Text("Available to request")
                return line.accessibilityLabel(Self.join(line, status))
            case .notInLibrary:
                return Self.join(line, Text(libraryMark.accessibilityLabel))
            }
        } else if outsideLibrary, !seerConnected {
            return Self.join(line, Text(MediaLibraryMark.notInLibrary.accessibilityLabel))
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
