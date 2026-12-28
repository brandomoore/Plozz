#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

#if os(iOS)
extension EnvironmentValues {
    @Entry package var usesScrollingAppTabs = false
}
#endif

/// Shared navigation arrangement. Hiding a shortcut never disables its content.
public struct NavigationLibrariesDetailView: View {
    let scope: ProfileLibrariesScope
    let navigation: NavigationStyleSettingsModel
    let includesIndividualLibraries: Bool
    let excludedKeys: Set<String>
    let automaticallyHiddenKeys: Set<String>?
    let editLibrary: ((String) -> Void)?

    @State private var isReordering = false
    @State private var renamedKey: String?
    @State private var renamedTitle = Text(verbatim: "")
    @State private var showsNameEditor = false
    #if os(iOS)
    @State private var addingTabs = false
    @Environment(\.usesScrollingAppTabs) private var usesScrollingAppTabs
    #endif

    public init(
        scope: ProfileLibrariesScope,
        navigation: NavigationStyleSettingsModel,
        includesIndividualLibraries: Bool = true,
        excludedKeys: Set<String> = [],
        automaticallyHiddenKeys: Set<String>? = nil,
        editLibrary: ((String) -> Void)? = nil
    ) {
        self.scope = scope
        self.navigation = navigation
        self.includesIndividualLibraries = includesIndividualLibraries
        self.excludedKeys = excludedKeys
        self.automaticallyHiddenKeys = automaticallyHiddenKeys
        self.editLibrary = editLibrary
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: sectionSpacing) {
            content(for: discoveredLibraries)
            switch scope.discoveredLibraries {
            case .idle, .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, alignment: .center)
            case .empty:
                Text(Self.noLibraries)
                    .font(.callout)
                    .plozzForeground(.secondary)
            case .failed:
                Text(Self.unavailable)
                    .font(.callout)
                    .plozzForeground(.secondary)
            case .loaded:
                EmptyView()
            }
        }
        .task { await scope.reloadLibraries() }
        .settingsPageDestination(isPresented: $showsNameEditor) {
            [renamedKey, renamedTitle, navigation, visibility = scope.homeVisibility] in
            if let renamedKey {
                NavigationNameEditor(
                    key: renamedKey,
                    defaultTitle: renamedTitle,
                    navigation: navigation, visibility: visibility
                )
                .id(ObjectIdentifier(visibility))
            }
        }
    }

    private var discoveredLibraries: [AggregatedLibrary] {
        guard case let .loaded(libraries) = scope.discoveredLibraries else { return [] }
        return libraries
    }

    private var sectionSpacing: CGFloat {
        #if os(iOS)
        PlozzTheme.Spacing.medium
        #else
        SettingsMetrics.sectionSpacing
        #endif
    }

    @ViewBuilder
    private func content(for all: [AggregatedLibrary]) -> some View {
        let visible = all.filter { scope.homeVisibility.isEnabled($0.key) }
        #if os(iOS)
        let keys = NavigationDestinationDefaults.iOS(
            visibleLibraries: includesIndividualLibraries ? visible : [],
            hasMusic: !excludedKeys.contains(NavigationLibraryLayout.musicKey) && AppReleaseChannel.current.isBeta
        )
        let automaticallyHiddenDestinations = automaticallyHiddenKeys ?? NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: keys)
        #else
        let keys = NavigationRailPlan.customizableKeys(
            visibleLibraries: includesIndividualLibraries ? visible : [], style: navigation.style
        )
        let automaticallyHiddenDestinations: Set<String> = []
        #endif
        let available = navigation.availableNavigationKeys(keys).filter { !excludedKeys.contains($0) }
        let defaults = Self.rowsByKey(visible: visible, editLibrary: editLibrary)
        let titles = defaults.reduce(into: defaults) { result, entry in
            let key = entry.key
            if let name = navigation.libraryLayout.customName(for: key, homeVisibility: scope.homeVisibility.visibility) {
                result[key]?.title = Text(verbatim: name)
            }
        }
        let sections = navigation.librarySections(
            available: available, automaticallyHiddenKeys: automaticallyHiddenDestinations
        )
        #if os(iOS)
        let requiredEnabled = sections.enabled.count == 1 ? Set(sections.enabled) : navigation.requiredNavigationKeys
        #else
        let requiredEnabled = navigation.style == .tabBar && sections.enabled.count == 1
            ? Set(sections.enabled) : navigation.requiredNavigationKeys
        #endif

        let list = LiftableReorderList(
            sections: sections,
            disabledSectionTitle: Self.hiddenDivider,
            disabledPlaceholder: Self.hiddenPlaceholder,
            isLifting: $isReordering,
            requiredEnabled: requiredEnabled,
            onMove: { navigation.recordNavigationMove(of: $0) },
            onRename: {
                renamedKey = $0
                renamedTitle = defaults[$0]?.title ?? Text(verbatim: $0)
                showsNameEditor = true
            },
            row: { key in titles[key] ?? LiftableReorderList.Row(title: Text(verbatim: key)) },
            onChange: {
                navigation.applyLibrarySections(
                    $0, available: available, automaticallyHiddenKeys: automaticallyHiddenDestinations
                )
            }
        )

        #if os(iOS)
        let overflow = UIDevice.current.userInterfaceIdiom == .phone && !usesScrollingAppTabs
            ? NavigationDestinationDefaults.iPhoneOverflowKeys(visible: sections.enabled) : []
        VStack(spacing: 12) {
            NavigationTabPreview(keys: sections.enabled, overflow: overflow, titles: titles)
                .settingsSearchAnchor("navigation-order", fallbackFor: sections.disabled.isEmpty ? ["navigation-add-tab"] : [])
            SettingsSectionGroup {
                VStack(spacing: 8) {
                    list.mobileVisibilityButtons(enabledOnly: true, moreBefore: sections.enabled.first(where: overflow.contains))
                    if !sections.disabled.isEmpty {
                        Button { addingTabs = true } label: {
                            Label("Add tab", systemImage: "plus").plozzPageActionLabel()
                        }
                        .plozzPageActionButton(role: .secondary)
                        .buttonBorderShape(.capsule)
                        .accessibilityIdentifier("navigation-add-tab")
                        .settingsSearchAnchor("navigation-add-tab")
                        .padding(.horizontal, MobileSettingsMetrics.rowInset)
                        .padding(.bottom, MobileSettingsMetrics.rowInset)
                    }
                }
                .settingsRowInsets(horizontal: 0, vertical: 0)
            }
            if navigation.libraryLayout.order != NavigationLibraryLayout.default.order
                || !navigation.libraryLayout.hiddenKeys.isEmpty || !navigation.libraryLayout.shownKeys.isEmpty {
                Button("Reset app tabs") { navigation.resetLibraryLayout() }
                    .plozzInlineActionButton()
                    .accessibilityIdentifier("navigation-reset")
            }
        }
        .plozzSheet(isPresented: $addingTabs) {
            NavigationStack {
                NavigationTabPicker(
                    keys: sections.disabled, titles: titles, libraries: visible,
                    navigation: navigation, visibility: scope.homeVisibility
                ) { selected in
                    let current = navigation.librarySections(
                        available: available, automaticallyHiddenKeys: automaticallyHiddenDestinations
                    )
                    let next = selected.reduce(current) { OrderedVisibilityList.enabling($1, in: $0) }
                    navigation.applyLibrarySections(
                        next, available: available, automaticallyHiddenKeys: automaticallyHiddenDestinations
                    )
                }
            }
        }
        #else
        VStack(alignment: .leading, spacing: sectionSpacing) {
            list
            Text(footnote)
                .font(.caption)
                .plozzForeground(.secondary)

            Button(role: .destructive) {
                navigation.resetLibraryLayout()
            } label: {
                Label {
                    Text(Self.resetTitle)
                } icon: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(SettingsFormButtonStyle())
            .disabled(isReordering)
        }
        #endif
    }

    /// Content glyphs match navigation; provider and server share the subtitle.
    static func rowsByKey(
        visible: [AggregatedLibrary], editLibrary: ((String) -> Void)? = nil
    ) -> [String: LiftableReorderList<String>.Row] {
        var rows = builtins.mapValues { LiftableReorderList<String>.Row(title: Text($0.title), symbolName: $0.symbol) }
        for aggregated in NavigationRailPlan.browsableLibraries(visible) {
            rows[aggregated.key] = LiftableReorderList<String>.Row(
                title: aggregated.library.displayName,
                symbolName: aggregated.library.navigationSymbolName,
                providerKind: aggregated.providerKind,
                mediaShareTransport: aggregated.transportKind,
                subtitle: Text(verbatim: aggregated.serverName),
                providerMarkInSubtitle: true
            )
            #if os(iOS)
            if let editLibrary, LibraryPresentationSettingsView.supportsEditing(aggregated) {
                rows[aggregated.key]?.mobileAction = { editLibrary(aggregated.key) }
            }
            #endif
        }
        return rows
    }

    fileprivate static let builtins: [String: (title: LocalizedStringResource, symbol: String)] = [
        NavigationLibraryLayout.homeKey: ("Home", "house.fill"),
        NavigationLibraryLayout.searchKey: ("Search", "magnifyingglass"),
        NavigationLibraryLayout.watchlistKey: ("Watchlist", "bookmark.fill"),
        NavigationLibraryLayout.upcomingKey: ("Upcoming", "calendar"),
        NavigationLibraryLayout.musicKey: ("Music", "music.note"),
        NavigationLibraryLayout.downloadsKey: ("Downloads", "arrow.down.circle"),
        NavigationLibraryLayout.settingsKey: ("Settings", "gearshape.fill"),
        NavigationLibraryLayout.allLibrariesKey: (AllLibrariesBrowse.title, "square.stack.3d.up.fill"),
        NavigationLibraryLayout.liveTVKey: ("Live TV", "antenna.radiowaves.left.and.right")
    ]

    // MARK: - Copy

    private static let hiddenDivider = LocalizedStringResource(
        "navigationArrangement.hiddenDivider",
        defaultValue: "Hidden",
        comment: "Divider before shortcuts hidden from navigation."
    )
    private static let hiddenPlaceholder = LocalizedStringResource(
        "navigationArrangement.hiddenPlaceholder",
        defaultValue: "Hidden items appear here. Move them back up or choose Show to restore them.",
        comment: "Empty-state drop target under the Hidden divider."
    )
    #if !os(iOS)
    private var footnote: LocalizedStringResource {
        navigation.style == .tabBar ? Self.topBarFootnote : Self.sidebarFootnote
    }
    private static let topBarFootnote = LocalizedStringResource(
        "navigationArrangement.footnote.horizontal",
        defaultValue: "Press and hold to rename, hide, show, or move. Settings stays fixed until moved. Settings is also in the profile picker.",
        comment: "Instructions for arranging the scrolling horizontal navigation."
    )
    private static let sidebarFootnote = LocalizedStringResource(
        "navigationArrangement.footnote",
        defaultValue: "Press and hold an item to rename, hide, show, or move it. Unused pages hide automatically unless you show them. Settings always stays visible.",
        comment: "Instructions and the always-visible Settings safety rule for navigation customization."
    )
    #endif
    private static let resetTitle = LocalizedStringResource(
        "navigationArrangement.reset",
        defaultValue: "Reset Navigation",
        comment: "Button that restores the default navigation arrangement."
    )
    private static let noLibraries = LocalizedStringResource(
        "navigationArrangement.none",
        defaultValue: "Add a server to arrange its library shortcuts here too.",
        comment: "Shown when the household has no libraries to arrange."
    )
    private static let unavailable = LocalizedStringResource(
        "navigationArrangement.unavailable",
        defaultValue: "Couldn't load your library shortcuts. Their saved arrangement is unchanged.",
        comment: "Shown when library discovery failed while arranging the navigation."
    )
}

#if os(iOS)
private struct NavigationTabPreview: View {
    let keys: [String]
    let overflow: Set<String>
    let titles: [String: LiftableReorderList<String>.Row]
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tabs
            ScrollView(.horizontal) { tabs }.scrollIndicators(.hidden)
        }
        .padding(6)
        .plozzGlassPanel(cornerRadius: 40)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("navigation-tab-preview")
    }

    private var tabs: some View {
        HStack(spacing: 2) {
            ForEach(keys.filter { !overflow.contains($0) }, id: \.self) { key in
                if let row = titles[key], let symbol = row.symbolName {
                    tab(row.title, symbol: symbol, selected: key == keys.first)
                }
            }
            if !overflow.isEmpty { tab(Text("More"), symbol: "ellipsis", selected: false) }
        }
    }

    private func tab(_ title: Text, symbol: String, selected: Bool) -> some View {
        Label {
            title
                .fixedSize(horizontal: typeSize.isAccessibilitySize, vertical: true)
        } icon: {
            Image(systemName: symbol).accessibilityHidden(true)
        }
        .labelStyle(PlozzTabLabelStyle())
        .settingsControlTarget()
        .frame(maxWidth: .infinity)
        .padding(.vertical, PlozzTheme.Spacing.xSmall)
        .background {
            if selected { Color.clear.settingsGroupSurface(in: Capsule()) }
        }
    }
}

private struct NavigationTabPicker: View {
    let keys: [String]
    let titles: [String: LiftableReorderList<String>.Row]
    let libraries: [AggregatedLibrary]
    let navigation: NavigationStyleSettingsModel
    let visibility: HomeLibraryVisibilityModel
    let add: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var search = ""
    @State private var selected: [String] = []

    var body: some View {
        let available = Set(keys)
        let matches = libraries.filter { library in
            available.contains(library.key) && matchesSearch(
                library.key, title: library.library.localizedTitle,
                content: [library.library.title, library.serverName, library.accountName]
            )
        }
        let groups = Dictionary(grouping: matches, by: \.accountID)
        let builtins = keys.filter { key in
            guard let entry = NavigationLibrariesDetailView.builtins[key] else { return false }
            return matchesSearch(key, title: entry.title, content: [])
        }
        let selection = selected.filter(available.contains)
        SettingsPageScroll {
            HomeRowSearchField(prompt: "Search tabs, libraries or sources", query: $search)
            if !builtins.isEmpty {
                SettingsSectionGroup("App") {
                    ForEach(builtins, id: \.self) { choice($0) }
                }
            }
            ForEach(groups.keys.sorted(), id: \.self) { id in
                if let group = groups[id], let first = group.first {
                    SettingsSectionGroup(verbatim: first.serverName) {
                        ForEach(group) { library in choice(library.key) }
                    }
                }
            }
            if builtins.isEmpty, matches.isEmpty {
                Text("No matching tabs.").settingsHelperText()
            }
        }
        .navigationTitle("Add tab")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark") {
                    add(selection)
                    dismiss()
                }
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("navigation-add-done")
            }
        }
    }

    private func matchesSearch(_ key: String, title: LocalizedStringResource?, content: [String]) -> Bool {
        guard !search.isEmpty else { return true }
        let localizedTitle = title.map { SettingsSearchLabel.localized($0).resolved(locale: locale) }
        let alias = navigation.libraryLayout.customName(for: key, homeVisibility: visibility.visibility)
        let text = (content + [localizedTitle, alias].compactMap { $0 }).joined(separator: " ")
        return search.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedStandardContains(String($0)) }
    }

    @ViewBuilder private func choice(_ key: String) -> some View {
        if let row = titles[key] {
            let included = selected.contains(key)
            Button {
                if included { selected.removeAll { $0 == key } }
                else { selected.append(key) }
            } label: {
                HStack(spacing: 12) {
                    if let symbol = row.symbolName { Image(systemName: symbol).frame(width: 26).accessibilityHidden(true) }
                    row.title
                    Spacer()
                    Image(systemName: included ? "checkmark" : "plus.circle").accessibilityHidden(true)
                }
            }
            .settingsActionRow()
            .accessibilityAddTraits(included ? .isSelected : [])
        }
    }
}
#endif

struct NavigationNameEditor: View {
    let key: String
    let defaultTitle: Text
    let navigation: NavigationStyleSettingsModel
    let visibility: HomeLibraryVisibilityModel
    @State private var name: String
    @FocusState private var isNameFocused: Bool

    init(key: String, defaultTitle: Text, navigation: NavigationStyleSettingsModel, visibility: HomeLibraryVisibilityModel) {
        self.key = key
        self.defaultTitle = defaultTitle
        self.navigation = navigation
        self.visibility = visibility
        _name = State(initialValue: navigation.libraryLayout.customName(for: key, homeVisibility: visibility.visibility) ?? "")
    }

    var body: some View {
        HomeEditorPage(title: defaultTitle, showsHeader: true) {
            SettingsSectionGroup {
                #if os(tvOS)
                HomeEditorAutosavingNameInput(
                    "Name", name: name, prompt: defaultTitle, identifier: "navigation-name-input"
                ) { value in
                    navigation.renameDestination(key, to: value, homeVisibility: visibility)
                }
                #else
                SettingsInputRow("Name") {
                    TextField("Name", text: $name, prompt: defaultTitle)
                        .focused($isNameFocused)
                        .submitLabel(.done)
                        #if os(iOS)
                        .onSubmit { isNameFocused = false }
                        #else
                        .onSubmit(save)
                        #endif
                        .accessibilityIdentifier("navigation-name-input")
                }
                #endif
            }
            #if !os(iOS) && !os(tvOS)
            Button(action: save) {
                Text("Save changes").plozzPageActionLabel()
            }
            .plozzPageActionButton()
            .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines)
                == (navigation.libraryLayout.customName(for: key, homeVisibility: visibility.visibility) ?? ""))
            .accessibilityIdentifier("navigation-name-save")
            #endif
        }
        #if os(iOS)
        .modifier(HomeEditorSaveAction(
            isEnabled: name.trimmingCharacters(in: .whitespacesAndNewlines)
                != (navigation.libraryLayout.customName(for: key, homeVisibility: visibility.visibility) ?? ""),
            identifier: "navigation-name-save", action: save
        ))
        #endif
    }

    private func save() {
        navigation.renameDestination(key, to: name, homeVisibility: visibility)
        name = navigation.libraryLayout.customName(for: key, homeVisibility: visibility.visibility) ?? ""
        isNameFocused = false
    }
}
#endif
