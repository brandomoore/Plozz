#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

public struct SearchView: View {
    @State private var viewModel: SearchViewModel
    @State private var isEditing = false
    @State private var scope = SearchSection.Kind.topResults
    @State private var refresh = 0
    @State private var completedSearch: SearchWork?
    @State private var browseHasFocus = false
    @FocusState private var focusedResultID: String?
    @Environment(\.plozzPinnedSidebarInteraction) private var pinnedSidebarInteraction
    @Environment(\.plozzTopNavigationContentInsets) private var topNavigationInsets
    @Environment(\.plozzMetrics) private var metrics

    private let spoilerSettings: SpoilerSettings
    private let isActive: Bool
    private let hasBrowse: Bool
    private let browse: (Bool) -> AnyView
    private let onSelect: (MediaItem) -> Void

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
        @ViewBuilder browse: @escaping (Bool) -> Browse,
        onSelect: @escaping (MediaItem) -> Void
    ) {
        _viewModel = State(initialValue: viewModel)
        self.spoilerSettings = spoilerSettings
        self.isActive = isActive
        self.hasBrowse = hasBrowse
        self.browse = { AnyView(browse($0)) }
        self.onSelect = onSelect
    }

    private var query: String { SearchPolicy.normalized(viewModel.query) }
    private var showsBrowser: Bool { hasBrowse && !isEditing && query.isEmpty }

    public var body: some View {
        let work = SearchWork(query: viewModel.query, refresh: refresh)
        ZStack {
            if hasBrowse {
                // Keep the actual scroll views mounted, not a reconstruction of their offsets.
                VStack(spacing: 0) {
                    Button { isEditing = true } label: {
                        Label("Search movies, shows, and episodes", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .plozzPageActionButton(role: .secondary)
                    .navigationEntryFocus(.content)
                    .accessibilityIdentifier("search-browse-field")
                    .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
                    .padding(.top, topNavigationInsets.top)
                    browse(showsBrowser && isActive)
                }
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
                    .searchable(text: $viewModel.query, prompt: "Search movies, shows, and episodes")
                    #if os(tvOS)
                    .onExitCommand(perform: hasBrowse && isActive ? endEditing : nil)
                    #endif
            }
        }
        .environment(\.plozzCardCaptionView, .search)
        .task(id: isActive ? work : nil) {
            guard isActive, work != completedSearch else { return }
            completedSearch = nil
            await viewModel.search()
            if !Task.isCancelled { completedSearch = work }
        }
        .onChange(of: query) { previous, current in
            scope = .topResults
            if !previous.isEmpty, current.isEmpty { isEditing = false }
        }
        .onChange(of: (isActive && (showsBrowser ? browseHasFocus : focusedResultID != nil)), initial: true) {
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

    private func endEditing() {
        viewModel.query = ""
        isEditing = false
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
        let items = SearchSection.results(in: sections, scope: selected)
        let outside = Set(SearchSection.results(in: sections, scope: .notInLibrary).map(\.stablePresentationID))
        return ScrollView {
            VStack(alignment: .leading, spacing: metrics.sectionTitleSpacing) {
                if scopes.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: metrics.gridSpacing) {
                            scopeRule
                            scopePicker(scopes)
                            scopeRule
                        }
                        scopePicker(scopes)
                        ScrollView(.horizontal) { scopePicker(scopes) }
                            .scrollIndicators(.hidden)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .focusSection()
                }
                SearchCards(
                    items: items, outside: outside, spoilerSettings: spoilerSettings,
                    focusedID: $focusedResultID, onSelect: onSelect
                )
            }
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            // The native search controller already insets content below the keyboard.
            .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
        }
        .scrollClipDisabled()
        .scrollsTopNavigation()
    }

    private var scopeRule: some View {
        Rectangle()
            .fill(.secondary.opacity(0.45))
            .frame(minWidth: metrics.gridSpacing)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private func scopePicker(_ scopes: [SearchSection.Kind]) -> some View {
        Picker("Filter", selection: $scope) {
            ForEach(scopes, id: \.self) { kind in Text(kind.title).tag(kind) }
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .accessibilityIdentifier("search-result-scope")
    }

    private struct SearchWork: Equatable {
        let query: String
        let refresh: Int
    }
}

private struct SearchCards: View {
    let items: [MediaItem]
    let outside: Set<String>
    let spoilerSettings: SpoilerSettings
    let focusedID: FocusState<String?>.Binding
    let onSelect: (MediaItem) -> Void
    @Environment(\.plozzMetrics) private var metrics
    @State private var focusedOrder: [String] = []

    var body: some View {
        LazyVGrid(columns: metrics.posterColumns, alignment: .leading, spacing: metrics.gridSpacing) {
            ForEach(presentedItems, id: \.stablePresentationID) { item in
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
        .padding(.vertical, metrics.sectionTitleSpacing)
        .focusSection()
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

    private var presentedItems: [MediaItem] {
        guard !focusedOrder.isEmpty else { return items }
        var remaining = Dictionary(items.map { ($0.stablePresentationID, $0) }, uniquingKeysWith: { first, _ in first })
        let retained = focusedOrder.compactMap { remaining.removeValue(forKey: $0) }
        return retained + items.filter { remaining[$0.stablePresentationID] != nil }
    }

    private func subtitle(for item: MediaItem) -> LocalizedStringResource? {
        guard let kind = item.kind.mediaLinkChoiceLabel else { return nil }
        if item.kind == .episode, let episode = item.subtitle { return "\(kind) · \(episode)" }
        if let year = item.productionYear { return "\(kind) · \(String(year))" }
        return kind
    }
}
#endif
