#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

public struct SearchView: View {
    @State private var viewModel: SearchViewModel
    @State private var scope = SearchSection.Kind.topResults
    @State private var refresh = 0
    @State private var completedSearch: SearchWork?
    @State private var browseHasFocus = false
    @Binding private var submittedTerm: String?
    @FocusState private var focusedResultID: String?
    @FocusState private var focusedScope: SearchSection.Kind?
    @Environment(\.plozzPinnedSidebarInteraction) private var pinnedSidebarInteraction

    private let spoilerSettings: SpoilerSettings
    private let isActive: Bool
    private let hasBrowse: Bool
    private let browse: (Bool) -> AnyView
    private let onSelect: (MediaItem) -> Void
    private let onSelectPerson: ((SearchPerson) -> Void)?
    private let musicCard: ((MusicSearchHit) -> AnyView)?

    public init(
        viewModel: SearchViewModel,
        spoilerSettings: SpoilerSettings = .default,
        onSelect: @escaping (MediaItem) -> Void
    ) {
        self.init(viewModel: viewModel, spoilerSettings: spoilerSettings, isActive: true,
                  hasBrowse: false, browse: { _ in EmptyView() }, onSelect: onSelect)
    }

    public init<Browse: View>(
        viewModel: SearchViewModel,
        spoilerSettings: SpoilerSettings = .default,
        isActive: Bool,
        hasBrowse: Bool,
        submittedTerm: Binding<String?> = .constant(nil),
        onSelectPerson: ((SearchPerson) -> Void)? = nil,
        musicCard: ((MusicSearchHit) -> AnyView)? = nil,
        @ViewBuilder browse: @escaping (Bool) -> Browse,
        onSelect: @escaping (MediaItem) -> Void
    ) {
        _viewModel = State(initialValue: viewModel)
        self.spoilerSettings = spoilerSettings
        self.isActive = isActive
        self.hasBrowse = hasBrowse
        _submittedTerm = submittedTerm
        self.browse = { AnyView(browse($0)) }
        self.onSelect = onSelect
        self.onSelectPerson = onSelectPerson
        self.musicCard = musicCard
    }

    private var query: String { SearchPolicy.normalized(viewModel.query) }
    private var showsBrowser: Bool { hasBrowse && query.isEmpty }

    public var body: some View {
        let work = SearchWork(query: viewModel.query, refresh: refresh, historyRevision: viewModel.watchHistoryRevision,
                              musicLibraries: viewModel.musicLibraries)
        #if !os(tvOS)
        let scopes = query.isEmpty ? [] : SearchSection.scopes(in: viewModel.state.value ?? [])
        #endif
        ZStack {
            if hasBrowse {
                // Keep the actual scroll views mounted, not a reconstruction of their offsets.
                browse(showsBrowser && isActive)
                .disabled(!showsBrowser || !isActive)
                .allowsHitTesting(showsBrowser && isActive)
                .accessibilityHidden(!showsBrowser || !isActive)
                .opacity(showsBrowser ? 1 : 0)
                #if os(tvOS)
                .background {
                    NativeFocusRegionObserver(
                        isEnabled: showsBrowser && isActive, onFocusExited: { browseHasFocus = false },
                        onFocusEntered: { browseHasFocus = true }
                    )
                }
                #endif
            }
            if !showsBrowser {
                editor
            }
        }
        .searchable(text: $viewModel.query, prompt: work.musicLibraries.isEmpty
                    ? Text("Movies, shows, people, and studios") : Text("Search your libraries"))
        #if !os(tvOS)
        .searchScopes($scope) {
            ForEach(scopes, id: \.self) { kind in Text(kind.title).tag(kind) }
        }
        #endif
        .environment(\.plozzCardCaptionView, .search)
        .onChange(of: isActive ? submittedTerm : nil, initial: true) { _, term in
            guard let term else { return }
            scope = .topResults
            viewModel.query = term
            submittedTerm = nil
        }
        .task(id: isActive ? work : nil) {
            guard isActive, work != completedSearch else { return }
            completedSearch = nil
            await viewModel.search()
            if !Task.isCancelled { completedSearch = work }
        }
        .onChange(of: query) { _, _ in scope = .topResults }
        .onChange(of: (isActive && (showsBrowser ? browseHasFocus : focusedResultID != nil || focusedScope != nil)), initial: true) {
            _, hasFocus in pinnedSidebarInteraction?.setSearchResultsFocused(hasFocus)
        }
        .onDisappear { pinnedSidebarInteraction?.setSearchResultsFocused(false) }
        .onReceive(NotificationCenter.default.publisher(for: .mediaItemDidMutate)) { note in
            if let mutation = MediaItemMutation.from(note) {
                viewModel.applyWatchedState(mutation)
            } else if !query.isEmpty {
                refresh &+= 1
            }
        }
    }

    @ViewBuilder
    private var editor: some View {
        if query.isEmpty {
            Color.clear
        } else if case .empty = viewModel.state {
            PlozzEmptyStateView("No results. Try a different search.")
        } else {
            ContentStateView(
                state: viewModel.state,
                emptyMessage: "No results. Try a different search.",
                onRetry: { refresh &+= 1 }
            ) { sections in
                results(sections)
            }
        }
    }

    private func results(_ sections: [SearchSection]) -> some View {
        let scopes = SearchSection.scopes(in: sections)
        let selected = scopes.contains(scope) ? scope : .topResults
        let section = sections.first { $0.kind == selected }
        let outside = Set(SearchSection.results(in: sections, scope: .notInLibrary).map(\.stablePresentationID))
        return ScrollView {
            #if os(tvOS)
            if scopes.count > 1 {
                SearchCategoryTags(scopes: scopes, selected: selected, focus: $focusedScope) { scope = $0 }
            }
            #endif
            if let section {
                SearchCards(
                    section: section, outside: outside, spoilerSettings: spoilerSettings,
                    focusedID: $focusedResultID, onSelectPerson: onSelectPerson, musicCard: musicCard, onSelect: onSelect
                )
                .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
                .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
            }
        }
        .scrollClipDisabled()
        .scrollsTopNavigation()
    }

    private struct SearchWork: Equatable {
        let query: String
        let refresh: Int
        let historyRevision: UInt64?
        let musicLibraries: [String: [String]]
    }
}

#if os(tvOS)
private struct SearchCategoryTags: View {
    let scopes: [SearchSection.Kind]
    let selected: SearchSection.Kind
    let focus: FocusState<SearchSection.Kind?>.Binding
    let select: (SearchSection.Kind) -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var leadingFade: CGFloat = 0

    var body: some View {
        let enteringWithRemote = focus.wrappedValue == nil && !voiceOver && !switchControl
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: PlozzTheme.Spacing.small) {
                    ForEach(scopes, id: \.self) { kind in
                        Button { select(kind) } label: {
                            Text(kind.title)
                                .font(.subheadline.weight(.semibold))
                                .fixedSize()
                        }
                        .buttonStyle(PlozzSeasonTabStyle(isSelected: kind == selected))
                        .focusEffectDisabled()
                        .focused(focus, equals: kind)
                        // Enter on the active filter, not the tag nearest the keyboard key or poster.
                        .disabled(enteringWithRemote && kind != selected)
                        .accessibilityAddTraits(kind == selected ? .isSelected : [])
                        .accessibilityIdentifier("search-scope-\(kind.rawValue)")
                        .id(kind)
                    }
                }
                .padding(PlozzTheme.Spacing.small)
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.leading)
            .defaultScrollAnchor(.center, for: .alignment)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                min(PlozzTheme.Spacing.xLarge, max(0, geometry.contentOffset.x + geometry.contentInsets.leading))
            } action: { _, width in
                leadingFade = width
            }
            .leadingEdgeFadeMask(fadeWidth: leadingFade)
            .accessibilityIdentifier("search-category-row")
            .onChange(of: scopes, initial: true) { _, _ in
                proxy.scrollTo(selected, anchor: selected == .topResults ? .leading : nil)
            }
            .onChange(of: selected) { _, kind in
                // Focus reveals its own tag; a new query can reset the selection from the keyboard.
                if focus.wrappedValue != kind { proxy.scrollTo(kind, anchor: kind == .topResults ? .leading : nil) }
            }
        }
        .focusSection()
        .onChange(of: focus.wrappedValue) { _, kind in
            if let kind { select(kind) }
        }
    }
}
#endif

private struct SearchCards: View {
    let section: SearchSection
    private var items: [MediaItem] { section.items }
    let outside: Set<String>
    let spoilerSettings: SpoilerSettings
    let focusedID: FocusState<String?>.Binding
    let onSelectPerson: ((SearchPerson) -> Void)?
    let musicCard: ((MusicSearchHit) -> AnyView)?
    let onSelect: (MediaItem) -> Void
    @Environment(\.plozzMetrics) private var metrics
    @State private var focusedOrder: [String] = []

    var body: some View {
        let ordered = presentedItems
        LazyVGrid(columns: metrics.posterColumns, alignment: .leading, spacing: metrics.gridSpacing) {
            ForEach(section.resultGroups(columns: metrics.posterGridColumns)) { group in
                Section {
                    posters(ordered[group.itemRange])
                    if let musicCard {
                        ForEach(group.music) { hit in
                            musicCard(hit).focused(focusedID, equals: "music:\(hit.id)")
                        }
                    }
                    if let onSelectPerson {
                        ForEach(group.people) { hit in
                            CircularFocusTile(
                                diameter: metrics.castTileDiameter, focusPadding: metrics.circleFocusPadding,
                                action: { onSelectPerson(hit) }, nativeName: hit.person.name,
                                avatar: { PersonSearchPortrait(person: hit.person) },
                                caption: { _ in
                                    VStack {
                                        Text(verbatim: hit.person.name)
                                        if let credit = hit.distinguishingCredit {
                                            Text(verbatim: credit).font(.caption).plozzForeground(.secondary)
                                        }
                                    }
                                    .multilineTextAlignment(.center)
                                }
                            )
                            .plozzCircularFocusStyle()
                            .focused(focusedID, equals: "person:\(hit.id)")
                        }
                    }
                } header: {
                    if let title = group.title {
                        Text(title)
                            .font(PlozzRailTitle.font(sectionHeaderFontSize: metrics.sectionHeaderFontSize))
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
        }
        .padding(.vertical, metrics.sectionTitleSpacing)
        #if os(tvOS)
        .focusSection()
        #endif
        .onChange(of: focusedID.wrappedValue) { previous, current in
            if current == nil { focusedOrder = [] }
            else if previous == nil { focusedOrder = items.map(\.stablePresentationID) }
        }
        .onChange(of: items.map(\.stablePresentationID)) { _, ids in
            guard focusedID.wrappedValue != nil, !focusedOrder.isEmpty else { return }
            let known = Set(focusedOrder)
            focusedOrder.append(contentsOf: ids.filter { !known.contains($0) })
        }
    }

    private func posters(_ items: ArraySlice<MediaItem>) -> some View {
        ForEach(items, id: \.stablePresentationID) { item in
            let subtitle = subtitle(for: item)
            let cue = outside.contains(item.stablePresentationID)
                ? MediaLibraryMark.notInLibrary.accessibilityLabel : SearchSection.availabilityCue(for: item)
            PosterCardView(
                item: item, style: .poster, spoilerSettings: spoilerSettings,
                captionSubtitle: subtitle, accessibilitySubtitle: subtitle,
                statusCue: cue.map { Text($0) }
            ) { onSelect(item) }
            .focused(focusedID, equals: item.stablePresentationID)
        }
    }

    private var presentedItems: [MediaItem] {
        guard !focusedOrder.isEmpty else { return items }
        var remaining = Dictionary(items.map { ($0.stablePresentationID, $0) }, uniquingKeysWith: { first, _ in first })
        let retained = focusedOrder.compactMap { remaining.removeValue(forKey: $0) }
        return retained + items.filter { remaining[$0.stablePresentationID] != nil }
    }

    private func subtitle(for item: MediaItem) -> LocalizedStringResource? {
        guard let kind = item.kind.mediaLinkChoiceLabel else { return nil }
        if item.kind == .episode {
            if let detail = item.episodeCaptionDetail(spoilers: spoilerSettings) {
                return LocalizedStringResource("search.episode.caption", defaultValue: "\(detail)",
                    comment: "A provider episode title or season/episode code. Keep the placeholder as is.")
            }
            return kind
        }
        if let year = item.productionYear {
            return LocalizedStringResource("search.result.kindAndYear", defaultValue: "\(kind) · \(String(year))",
                comment: "Search result caption: localized media type followed by the release year.")
        }
        return kind
    }
}
#endif
