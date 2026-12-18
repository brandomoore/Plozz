#if canImport(SwiftUI)
import CoreModels
import CoreUI
import MDBListService
import SwiftUI

struct HomeContentPickerView: View {
    struct Creation {
        let spoilers: SpoilerSettings
        let cards: CardStyleSettingsModel
        let onAdded: (HomeRowID) -> Void
    }

    @Binding var selections: [HomeContentSource]
    let inventory: HomeSectionCatalogModel
    let visibility: HomeLibraryVisibilityModel
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    @Environment(\.homeContentSnapshot) private var homeSnapshot
    @Environment(\.mdbListService) private var mdbList
    var allowsEmpty = true
    var creation: Creation?
    @State private var search = ""
    @State private var revision = 0
    #if os(tvOS)
    @Environment(\.settingsPageContext) private var page
    @FocusState private var doneFocused: Bool
    #endif

    var body: some View {
        let groupedFeeds = Dictionary(grouping: feedChoices.filter(matchesSearch), by: \.libraryKey)
        let shared = HomeGlobalRow.selectable.map { HomeContentSource(home: $0) }.filter(matchesSearch)
        HomeEditorPage(title: creation == nil ? Text("Manage sources") : Text("Choose a source"), showsHeader: true) {
            if creation == nil {
                HomeContentPickerDoneButton()
                    #if os(tvOS)
                    .focused($doneFocused)
                    .onChange(of: page?.isCurrent) { _, current in
                        // The Selected link is disabled after removing the last draft source.
                        if current == true, selections.isEmpty { doneFocused = true }
                    }
                    #endif
            }
        } content: {
            if creation == nil {
                SettingsPageLink {
                    HomeEditorPage(title: Text("Selected sources"), showsHeader: true) {
                        #if os(tvOS)
                        HomeContentPickerDoneButton().settingsPageEntryFocus()
                        #endif
                    } content: {
                        HomeContentSelectionSummary(
                            selections: $selections, libraries: libraries, accounts: accounts,
                            visibility: visibility.visibility, allowsEmpty: allowsEmpty
                        )
                    }
                } label: {
                    HomeEditorRowLabel(title: Text("Selected"), value: Text(selections.count, format: .number))
                }
                .buttonStyle(SettingsFormButtonStyle())
                .disabled(selections.isEmpty)
                .accessibilityIdentifier("home-content-selected")
            }
            SettingsSectionGroup {
                TextField("Search sources", text: $search).settingsSignInFields().autocorrectionDisabled()
            }
            SettingsSectionGroup {
                if let mdbList, mdbList.connectionID != nil {
                    SettingsPageLink {
                        nestedPicker { select in
                            MDBListPickerView(
                                service: mdbList, allowsDiscovery: homeSnapshot?.mdbListHome?.allowsDiscovery() == true
                            ) { select(.init(mdbList: $0)) }
                        }
                    } label: { HomeEditorRowLabel(title: Text("MDBList")) }
                    .settingsActionRow()
                    .accessibilityIdentifier("home-content-mdblist")
                }
                containers(playlists: false)
                containers(playlists: true)
            }
            if !shared.isEmpty {
                SettingsSectionGroup("Home") { ForEach(shared) { choice($0) } }
            }
            ForEach(availableLibraries) { library in
                if let account = accounts.first(where: { $0.account.id == library.accountID }) {
                    let root = HomeContentSource(
                        feed: .library(library.library.kind), accountID: library.accountID,
                        serverUserID: account.plexHomeUserID ?? account.provider.session.userID,
                        libraryID: library.library.id, title: library.library.title
                    )
                    let feeds = groupedFeeds[library.key] ?? []
                    if matchesSearch(root) || !feeds.isEmpty {
                        SettingsSectionGroup(verbatim: "\(library.library.title) · \(library.serverName)") {
                            if matchesSearch(root) { choice(root) }
                            ForEach(feeds) { choice($0) }
                        }
                    }
                }
            }
            let serverFeeds = groupedFeeds[nil] ?? []
            if !serverFeeds.isEmpty {
                SettingsSectionGroup("Recommended") {
                    ForEach(serverFeeds) { source in choice(source) }
                }
            }
            if inventory.isLoading { ProgressView() }
            if !inventory.libraryFailures.isEmpty || !inventory.serverFailures.isEmpty {
                InlineErrorMessage(Text("Some sources couldn't be loaded."))
                Button("Retry") { revision += 1 }.plozzActionButton(role: .secondary)
            }
        }
        #if os(iOS)
        .toolbar {
            if creation == nil {
                ToolbarItem(placement: .confirmationAction) { HomeContentPickerDoneButton() }
            }
        }
        #endif
        .task(id: HomeSectionCatalogModel.loadID(
            libraries: libraries, accounts: accounts, visibility: visibility, revision: revision
        )) {
            await inventory.load(
                libraries: libraries, accounts: accounts, visibility: visibility,
                recommendationScope: homeSnapshot?.recommendationScope, refreshRecommendations: revision > 0
            )
        }
    }

    private func matchesSearch(_ source: HomeContentSource) -> Bool {
        search.isEmpty || [
            source.localizedTitle.map { String(localized: $0) }, source.title,
            accounts.first(where: source.matches)?.account.server.name,
            libraries.first { $0.key == source.libraryKey }?.library.title
        ].compactMap { $0 }.contains { $0.localizedStandardContains(search) }
    }

    private func containers(playlists: Bool) -> some View {
        SettingsPageLink {
            nestedPicker { select in
                HeroCollectionPickerView(
                    selections: $selections[containers: playlists, allowsEmpty: allowsEmpty],
                    libraries: availableLibraries, accounts: accounts, playlists: playlists,
                    showsSelectionSummary: false, onSelect: creation == nil ? nil : { value in
                        select(HomeContentSource(
                            feed: playlists ? .playlist(value.collectionID) : .collection(value.collectionID),
                            accountID: value.accountID, serverUserID: value.serverUserID,
                            libraryID: value.libraryID, title: value.title
                        ))
                    }
                )
            }
        } label: {
            HomeEditorRowLabel(title: playlists ? Text("Playlists") : Text("Collections"))
        }
        .settingsActionRow()
        .accessibilityIdentifier(playlists ? "home-content-playlists" : "home-content-collections")
    }

    private func nestedPicker<Content: View>(
        @ViewBuilder content: @escaping (@escaping (HomeContentSource) -> Void) -> Content
    ) -> some View {
        HomeNestedSourcePicker(selections: $selections, creating: creation != nil, content: content, editor: editor)
    }

    @ViewBuilder private func editor(_ source: HomeContentSource) -> some View {
        if let creation {
            CollectionSectionCreationView(
                inventory: inventory,
                visibility: visibility, libraries: libraries, accounts: accounts,
                spoilerSettings: creation.spoilers, source: source, onAdded: creation.onAdded
            )
            .environment(creation.cards)
        }
    }

    private var availableLibraries: [AggregatedLibrary] {
        libraries.filter { library in
            visibility.isEnabled(library.key) && !library.library.isMusic && !library.isRetiredCollectionShortcut
                && accounts.contains { $0.account.id == library.accountID }
        }
    }

    private var feedChoices: [HomeContentSource] {
        inventory.currentCatalog(libraries: libraries, accounts: accounts, visibility: visibility).choices.compactMap { choice in
            let accountID = choice.serverRow?.accountID ?? choice.library?.accountID
            guard let account = accounts.first(where: { $0.account.id == accountID }) else { return nil }
            let feed: HomeContentSource.Feed
            if let server = choice.serverRow {
                guard ![.libraries, .liveTV].contains(server.section.kind) else { return nil }
                feed = .server(server.section)
            } else if let library = choice.library, case let .library(_, section) = choice.id {
                feed = .recommendation(sectionID: section, kind: library.library.kind)
            } else { return nil }
            return HomeContentSource(
                feed: feed, accountID: account.account.id,
                serverUserID: account.plexHomeUserID ?? account.provider.session.userID,
                libraryID: choice.serverRow?.section.libraryID ?? choice.library?.library.id,
                title: choice.title
            )
        }
    }

    @ViewBuilder private func choice(_ source: HomeContentSource) -> some View {
        let index = selections.firstIndex { $0.id == source.id }
        let account = accounts.first(where: source.matches)
        let available = source.isAvailable(accounts: accounts, visibility: visibility.visibility)
        let title = source.localizedTitle.map(Text.init) ?? Text(verbatim: source.title)
        let subtitle = !available ? Text("Unavailable source") : account.map { Text(verbatim: $0.account.server.name) }
        Group {
            if creation != nil {
                SettingsPageLink { editor(source) } label: {
                    HomeEditorRowLabel(title: title, subtitle: subtitle, subtitleProvider: account?.provider.kind)
                }
                .settingsActionRow()
                .disabled(!available)
            } else {
                Button {
                    if let index { selections.remove(at: index) }
                    else { selections.append(source) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            title
                            if let subtitle {
                                HStack(spacing: 6) {
                                    if let account {
                                        ProviderBrandMark(provider: account.provider.kind, size: 20, showsBackground: false)
                                            .accessibilityHidden(true)
                                    }
                                    subtitle.font(SettingsRowMetrics.descriptionFont).settingsRowSecondary()
                                }
                            }
                        }
                        Spacer()
                        if let index {
                            Text(index + 1, format: .number)
                                .font(.footnote.bold())
                                .frame(minWidth: 28, minHeight: 28)
                                .background(.primary.opacity(0.15), in: Circle())
                        }
                    }
                    .frame(minHeight: 44)
                    .multilineTextAlignment(.leading)
                }
                .settingsActionRow()
                .disabled(!allowsEmpty && index != nil && selections.count == 1)
                .accessibilityAddTraits(index == nil ? [] : .isSelected)
            }
        }
        .accessibilityIdentifier("home-content-choice-\(source.home?.rawValue ?? "server")")
    }
}

private struct HomeNestedSourcePicker<Content: View, Editor: View>: View {
    @Binding var selections: [HomeContentSource]
    let creating: Bool
    let content: (@escaping (HomeContentSource) -> Void) -> Content
    let editor: (HomeContentSource) -> Editor
    @SettingsPageDismiss private var dismiss
    @State private var source: HomeContentSource?

    var body: some View {
        content { selected in
            if creating {
                source = selected
            } else {
                if !selections.contains(where: { $0.id == selected.id }) { selections.append(selected) }
                dismiss()
            }
        }
        .settingsPageDestination(isPresented: Binding(
            get: { source != nil }, set: { if !$0 { source = nil } }
        )) {
            if let source { editor(source) }
        }
    }
}

private extension Array where Element == HomeContentSource {
    // Keep the original state location observable through retained Settings destinations.
    subscript(containers playlists: Bool, allowsEmpty allowsEmpty: Bool) -> [HeroCollectionSelection] {
        get {
            filter { $0.isContainer(playlists: playlists) }.compactMap { source in
                guard let accountID = source.accountID else { return nil }
                let id: String
                switch source.feed {
                case let .collection(value), let .playlist(value): id = value
                default: return nil
                }
                return HeroCollectionSelection(
                    accountID: accountID, libraryID: source.libraryID,
                    collectionID: id, title: source.title, serverUserID: source.serverUserID
                )
            }
        }
        set {
            let incoming = newValue.map {
                HomeContentSource(
                    feed: playlists ? .playlist($0.collectionID) : .collection($0.collectionID),
                    accountID: $0.accountID, serverUserID: $0.serverUserID,
                    libraryID: $0.libraryID, title: $0.title
                )
            }
            let ids = Set(incoming.map(\.id))
            var result = filter { !$0.isContainer(playlists: playlists) || ids.contains($0.id) }
            let existing = Set(result.map(\.id))
            result += incoming.filter { !existing.contains($0.id) }
            if allowsEmpty || !result.isEmpty { self = result }
        }
    }
}

private extension HomeContentSource {
    func isContainer(playlists: Bool) -> Bool {
        if playlists, case .playlist = feed { return true }
        if !playlists, case .collection = feed { return true }
        return false
    }
}

private struct HomeContentSelectionSummary: View {
    @Binding var selections: [HomeContentSource]
    let libraries: [AggregatedLibrary]
    let accounts: [ResolvedAccount]
    let visibility: HomeLibraryVisibility
    let allowsEmpty: Bool
    @SettingsPageDismiss private var dismiss

    var body: some View {
        SettingsSectionGroup {
            ForEach(selections) { source in
                let title = source.localizedTitle.map(Text.init) ?? Text(verbatim: source.title)
                Button {
                    selections.removeAll { $0.id == source.id }
                    if selections.isEmpty { dismiss() }
                } label: {
                    HomeEditorRowLabel(
                        title: title, subtitle: subtitle(for: source), accessory: "minus.circle",
                        subtitleProvider: accounts.first(where: source.matches)?.provider.kind
                    )
                }
                .settingsActionRow()
                .accessibilityLabel(Text("Remove \(title)"))
                .accessibilityIdentifier("home-content-remove-\(source.home?.rawValue ?? "server")")
                .disabled(!allowsEmpty && selections.count == 1)
            }
        }
    }

    private func subtitle(for source: HomeContentSource) -> Text? {
        guard source.isAvailable(accounts: accounts, visibility: visibility) else { return Text("Unavailable source") }
        if source.isMDBList { return Text("MDBList") }
        guard let account = accounts.first(where: source.matches) else { return nil }
        let library = libraries.first { $0.key == source.libraryKey }
        return Text(verbatim: [library?.library.title, account.account.server.name].compactMap { $0 }.joined(separator: " / "))
    }
}

struct HomeContentPickerDoneButton: View {
    @SettingsPageDismiss private var dismiss

    var body: some View {
        Button("Done") { dismiss() }
            #if os(tvOS)
            .buttonStyle(.bordered)
            #endif
            .accessibilityIdentifier("home-content-done")
    }
}
#endif
