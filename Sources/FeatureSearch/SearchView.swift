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
        let scopes = query.isEmpty ? [] : SearchSection.scopes(in: viewModel.state.value ?? [])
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
                    #if os(tvOS)
                    .background {
                        NativeSearchScopes(scopes: scopes, selection: $scope)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    #endif
                    .searchable(text: $viewModel.query, prompt: "Search movies, shows, and episodes")
                    #if os(tvOS)
                    .onExitCommand(perform: hasBrowse && isActive ? endEditing : nil)
                    #else
                    .searchScopes($scope) {
                        ForEach(scopes, id: \.self) { kind in Text(kind.title).tag(kind) }
                    }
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
            SearchCards(
                items: items, outside: outside, spoilerSettings: spoilerSettings,
                focusedID: $focusedResultID, onSelect: onSelect
            )
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.bottom, PlozzTheme.Metrics.screenVerticalPadding)
        }
        .scrollClipDisabled()
        .scrollsTopNavigation()
    }

    private struct SearchWork: Equatable {
        let query: String
        let refresh: Int
    }
}

#if os(tvOS)
/// The native scope bar replaces the separator under the keyboard. Its titles
/// arrive with provider results, after the search controller is already active.
private struct NativeSearchScopes: UIViewControllerRepresentable {
    let scopes: [SearchSection.Kind]
    @Binding var selection: SearchSection.Kind
    @Environment(\.locale) private var locale

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.titles = scopes.map {
            var title = $0.title
            title.locale = locale
            return String(localized: title)
        }
        controller.selected = scopes.firstIndex(of: selection) ?? 0
        controller.select = { index in
            guard scopes.indices.contains(index) else { return }
            selection = scopes[index]
        }
        controller.updateScopes()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.detach()
    }

    final class Controller: UIViewController, UISearchBarDelegate {
        var titles: [String] = []
        var selected = 0
        var select: ((Int) -> Void)?
        private weak var bar: UISearchBar?
        private weak var previousDelegate: (any UISearchBarDelegate)?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            updateScopes()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            updateScopes()
        }

        func updateScopes() {
            var ancestor = parent
            while let owner = ancestor {
                if let search = owner as? UISearchController
                    ?? (owner as? UISearchContainerViewController)?.searchController {
                    install(on: search.searchBar)
                    return
                }
                ancestor = owner.parent
            }
        }

        private func install(on bar: UISearchBar) {
            if self.bar !== bar {
                detach()
                self.bar = bar
            }
            if bar.delegate !== self {
                (bar.delegate as? Controller)?.detach()
                previousDelegate = bar.delegate
                bar.delegate = self
            }
            let visible = titles.count > 1
            let newTitles = visible ? titles : nil
            if bar.scopeButtonTitles != newTitles { bar.scopeButtonTitles = newTitles }
            if bar.showsScopeBar != visible { bar.showsScopeBar = visible }
            if visible, bar.selectedScopeButtonIndex != selected { bar.selectedScopeButtonIndex = selected }
        }

        func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange index: Int) {
            select?(index)
        }

        func detach() {
            if let bar, bar.delegate === self {
                bar.delegate = previousDelegate
                bar.showsScopeBar = false
                bar.scopeButtonTitles = nil
            }
            bar = nil
            previousDelegate = nil
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || previousDelegate?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if previousDelegate?.responds(to: selector) == true { return previousDelegate }
            return super.forwardingTarget(for: selector)
        }
    }
}
#endif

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
        if item.kind == .episode {
            if let detail = item.episodeCaptionDetail(spoilers: spoilerSettings) { return "\(detail)" }
            return kind
        }
        if let year = item.productionYear { return "\(kind) · \(String(year))" }
        return kind
    }
}
#endif
