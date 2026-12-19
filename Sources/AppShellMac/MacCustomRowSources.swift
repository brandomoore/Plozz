#if os(macOS)
import CoreModels
import MDBListService
import SharedRendering
import SwiftUI
import TrackerSettingsUI

extension HomeContentSource {
    var macSourceTitle: Text { localizedTitle.map { Text($0) } ?? Text(verbatim: title) }

    @MainActor
    func macSourceSubtitle(in library: MacLibrary, accounts: [ResolvedAccount]? = nil) -> Text? {
        let accounts = accounts ?? library.customRowAccounts
        guard library.supportsCustomRowSource(self, accounts: accounts) else { return Text("Unavailable source") }
        if isMDBList { return Text(verbatim: "MDBList") }
        guard let account = accounts.first(where: matches) else { return nil }
        guard let owner = library.source(account.account.id) else { return Text("Unavailable source") }
        let context = Text(verbatim: owner.sourceLabel)
        if case .library = feed { return context }
        if let entry = library.homeLibraries.first(where: { $0.key == libraryKey }) {
            return entry.library.displayName + Text(verbatim: " · ") + context
        }
        return context
    }
}

struct MacRowSourceCatalog {
    struct Group: Identifiable {
        let id: String
        let title: Text
        let feeds: [HomeContentSource]
        let directories: [Directory]
    }

    struct Directory: Hashable {
        enum Kind { case collections, playlists, personal }
        let kind: Kind
        let accountID: String
        let serverUserID: String
        let credential: CredentialRevision
        let libraryID: String?
        let root: ObjectIdentifier

        var title: LocalizedStringResource {
            switch kind {
            case .collections: "Collections"
            case .playlists: "Playlists"
            case .personal: "Personal collections"
            }
        }

        @MainActor
        private func owner(in library: MacLibrary) throws -> MacLibrary {
            guard ObjectIdentifier(library) == root, let owner = library.source(accountID), owner.authorized,
                  owner.account.credentialRevision == credential, owner.provider.session.userID == serverUserID,
                  libraryID == nil || library.homeLibraries.contains(where: {
                      $0.accountID == accountID && $0.library.id == libraryID
                  }) else { throw AppError.accessRestricted }
            return owner
        }

        @MainActor
        func page(in library: MacLibrary, after sources: [HomeContentSource]) async throws
            -> (sources: [HomeContentSource], hasMore: Bool) {
            try Task.checkCancellation()
            let account = try owner(in: library)
            let request = PageRequest(startIndex: sources.count, limit: 50)
            let page: MediaPage
            switch (kind, libraryID) {
            case (.collections, let id?): page = try await account.provider.collections(in: id, page: request)
            case (.playlists, let id?): page = try await account.provider.videoPlaylists(in: id, page: request)
            case (.personal, nil): page = try await account.provider.personalCollections(page: request)
            default: throw AppError.invalidResponse
            }
            try Task.checkCancellation()
            guard try owner(in: library) === account else { throw AppError.accessRestricted }
            guard page.startIndex == request.startIndex, page.items.count <= request.limit else {
                throw AppError.invalidResponse
            }
            let checked = try HomeRowPage(page)
            var seen = Set(sources.map(\.id))
            let additions = try checked.items.map { item in
                let source = HomeContentSource(
                    feed: kind == .playlists ? .playlist(item.id) : .collection(item.id),
                    accountID: accountID, serverUserID: serverUserID, libraryID: libraryID, title: item.title
                )
                guard item.kind == (kind == .playlists ? .playlist : .collection),
                      item.sourceAccountID == nil || item.sourceAccountID == accountID,
                      item.libraryID == nil || item.libraryID == libraryID,
                      source.isValid, seen.insert(source.id).inserted else { throw AppError.invalidResponse }
                return source
            }
            return (additions, checked.nextOffset != nil)
        }
    }

    let shared: [HomeContentSource]
    let groups: [Group]

    @MainActor
    init(library: MacLibrary, accounts: [ResolvedAccount], serverRows: [HomeServerRowDefinition] = [],
         collectionsOnly: Bool = false) {
        shared = collectionsOnly ? [] : HomeGlobalRow.selectable.map(HomeContentSource.init(home:)).filter {
            library.supportsCustomRowSource($0, accounts: accounts)
        }
        let entries = library.homeLibraries
        let catalog = library.shelves.catalog(for: entries, serverRows: serverRows + library.homeCatalog.choices.compactMap(\.serverRow))
        let choices = Dictionary(grouping: catalog.choices.compactMap { HomeContentSource(choice: $0, accounts: accounts) },
                                 by: \.libraryKey)
        var groups: [Group] = []
        for account in accounts {
            let id = account.account.id
            let session = account.provider.session
            let viewer = account.plexHomeUserID ?? session.userID
            let capabilities = (account.provider as? any CapabilityReporting)?.capabilities ?? .videoOnly
            func directory(_ kind: Directory.Kind, _ libraryID: String?) -> Directory {
                Directory(kind: kind, accountID: id, serverUserID: viewer,
                          credential: account.credentialRevision, libraryID: libraryID, root: ObjectIdentifier(library))
            }
            guard let source = library.source(id) else { continue }
            let owner = Text(verbatim: source.sourceLabel)
            let server = collectionsOnly ? [] : (choices[nil] ?? []).filter {
                $0.matches(account) && library.supportsCustomRowSource($0, accounts: accounts)
            }
            let personal = capabilities.contains(.personalCollections) ? [directory(.personal, nil)] : []
            if !personal.isEmpty || !server.isEmpty {
                groups.append(Group(id: id, title: owner, feeds: server, directories: personal))
            }
            for entry in entries where entry.accountID == id {
                let media = entry.library
                guard media.kind != .collection, media.kind != .playlist else { continue }
                var feeds = [HomeContentSource(feed: .library(media.kind), accountID: id, serverUserID: viewer,
                                               libraryID: media.id, title: media.title)]
                feeds += choices[entry.key] ?? []
                var directories: [Directory] = []
                if media.kind == .movie || media.kind == .series {
                    if capabilities.contains(.libraryCollections) { directories.append(directory(.collections, media.id)) }
                    if !collectionsOnly && capabilities.contains(.videoPlaylists) { directories.append(directory(.playlists, media.id)) }
                }
                if collectionsOnly && directories.isEmpty { continue }
                groups.append(Group(id: entry.key, title: media.displayName + Text(verbatim: " · ") + owner,
                                    feeds: collectionsOnly ? [] : feeds.filter { library.supportsCustomRowSource($0, accounts: accounts) },
                                    directories: directories))
            }
        }
        self.groups = groups
    }
}

struct MacCustomRowSources: View {
    let library: MacLibrary
    @Binding var sources: [HomeContentSource]
    var serverRows: [HomeServerRowDefinition] = []
    var collectionsOnly = false
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.themePalette) private var palette
    @State private var directory: MacRowSourceCatalog.Directory?
    @State private var choosingList = false

    private var isCurrent: Bool {
        session.canManageProfiles && session.library === library && session.viewer?.profileID == library.profileID
            && session.unlockRequest == nil && library.active
    }

    var body: some View {
        VStack {
            if isCurrent {
                let accounts = library.customRowAccounts
                let catalog = MacRowSourceCatalog(library: library, accounts: accounts, serverRows: serverRows,
                                                  collectionsOnly: collectionsOnly)
                if choosingList, let service = library.activeMDBList {
                    HStack {
                        Button("Back", systemImage: "chevron.backward") { choosingList = false }
                        Text(verbatim: "MDBList").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                    }
                    MDBListPickerView(service: service, allowsDiscovery: library.allowsMDBListDiscovery) { list in
                        var source = HomeContentSource(mdbList: list)
                        if let existing = sources.first(where: \.isMDBList) {
                            source.includesUnavailableTitles = existing.includesUnavailableTitles
                        }
                        select(source, true)
                        choosingList = false
                    }
                    .environment(\.mdbListService, service)
                } else if let directory, let group = catalog.groups.first(where: { $0.directories.contains(directory) }) {
                    HStack {
                        Button("Back", systemImage: "chevron.backward") { self.directory = nil }
                        Text(directory.title).font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                    }
                    MacRowDirectoryList(library: library, directory: directory, title: group.title,
                                        sources: $sources, select: select)
                        .id(directory)
                } else {
                    (collectionsOnly ? Text("Collections") : Text("Content")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    MacRowSourceList(library: library, accounts: accounts, catalog: catalog, sources: $sources,
                                     directory: $directory, choosingList: $choosingList, collectionsOnly: collectionsOnly,
                                     select: select)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("home-content-done")
            }
        }
        .padding()
        .frame(minWidth: 380, idealWidth: 520, maxWidth: .infinity,
               minHeight: 300, idealHeight: 460, maxHeight: .infinity)
        .background { MacPageBackground(settings: true) }
        .tint(palette.primaryText)
        .onExitCommand {
            if choosingList { choosingList = false }
            else if directory != nil { directory = nil }
            else { dismiss() }
        }
        .onChange(of: isCurrent, initial: true) { _, current in if !current { dismiss() } }
    }

    private struct MacRowSourceList: View {
        let library: MacLibrary
        let accounts: [ResolvedAccount]
        let catalog: MacRowSourceCatalog
        @Binding var sources: [HomeContentSource]
        @Binding var directory: MacRowSourceCatalog.Directory?
        @Binding var choosingList: Bool
        let collectionsOnly: Bool
        let select: (HomeContentSource, Bool) -> Void

        var body: some View {
            List {
                if !sources.isEmpty {
                    Section("Selected (\(sources.count))") {
                        // A selected row and the checkbox below must have distinct List identities.
                        ForEach(sources, id: \.self) { source in
                            HStack {
                                VStack(alignment: .leading) {
                                    source.macSourceTitle
                                    if let subtitle = source.macSourceSubtitle(in: library, accounts: accounts) {
                                        subtitle.font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Button("Remove", systemImage: "xmark") { select(source, false) }
                                    .buttonStyle(.borderless).labelStyle(.iconOnly).help("Remove")
                                    .accessibilityLabel(Text("Remove \(source.macSourceTitle)"))
                                    .accessibilityIdentifier("home-content-remove-\(source.home?.rawValue ?? "server")")
                            }
                        }
                    }
                }
                if !collectionsOnly, library.activeMDBList?.validatedConnectionRevision != nil {
                    Button { choosingList = true } label: {
                        Label { Text(verbatim: "MDBList") } icon: { Image(systemName: "chevron.forward") }
                    }
                    .accessibilityIdentifier("home-content-mdblist")
                }
                if !catalog.shared.isEmpty {
                    Section("Home") {
                        ForEach(catalog.shared) { source in
                            MacRowSourceToggle(source: source, sources: $sources, select: select)
                        }
                    }
                }
                ForEach(catalog.groups) { group in
                    Section {
                        ForEach(group.feeds) { source in
                            MacRowSourceToggle(source: source, sources: $sources, select: select)
                                .accessibilityHint(group.title)
                        }
                        ForEach(group.directories, id: \.self) { target in
                            Button { directory = target } label: {
                                Label { Text(target.title) } icon: { Image(systemName: "chevron.forward") }
                            }
                            .accessibilityHint(group.title)
                        }
                    } header: { group.title.help(group.title) }
                }
                if library.shelves.loading {
                    ProgressView("Loading recommendations…").controlSize(.small)
                } else if !library.shelves.failures.isEmpty {
                    HStack {
                        Text("Some server rows couldn’t load.")
                        Button("Retry") { library.revision = UUID() }
                    }
                } else if catalog.shared.isEmpty && catalog.groups.isEmpty {
                    Text("No video sources available.")
                }
            }
        }
    }

    private func select(_ source: HomeContentSource, _ selected: Bool) {
        guard isCurrent else { return }
        if selected {
            guard library.supportsCustomRowSource(source, accounts: library.customRowAccounts),
                  !sources.contains(where: { $0.id == source.id }) else { return }
            sources.append(source)
        } else {
            sources.removeAll { $0.id == source.id }
        }
    }
}

private struct MacRowSourceToggle: View {
    let source: HomeContentSource
    @Binding var sources: [HomeContentSource]
    let select: (HomeContentSource, Bool) -> Void

    var body: some View {
        Toggle(isOn: Binding(get: { sources.contains { $0.id == source.id } }, set: { select(source, $0) })) {
            if case .library = source.feed { Text("All titles") } else { source.macSourceTitle }
        }
        .toggleStyle(.checkbox)
        .accessibilityIdentifier("home-content-choice-\(source.home?.rawValue ?? "server")")
    }
}

private struct MacRowDirectoryList: View {
    let library: MacLibrary
    let directory: MacRowSourceCatalog.Directory
    let title: Text
    @Binding var sources: [HomeContentSource]
    let select: (HomeContentSource, Bool) -> Void
    @State private var choices: [HomeContentSource] = []
    @State private var hasMore = true
    @State private var loading = true
    @State private var failure: AppError?
    @State private var request = 0

    var body: some View {
        List {
            Section {
                ForEach(choices) { source in
                    MacRowSourceToggle(source: source, sources: $sources, select: select)
                }
                if loading {
                    ProgressView("Loading…").controlSize(.small)
                } else if let failure {
                    HStack {
                        Text(failure.userMessage)
                        Button("Retry") { request += 1 }
                    }
                } else if hasMore {
                    Button("Load more") { request += 1 }
                } else if choices.isEmpty {
                    if directory.kind == .playlists { Text("No video playlists.") } else { Text("No collections.") }
                }
            } header: { title.help(title) }
        }
        .task(id: request) {
            guard hasMore else { return }
            loading = true
            failure = nil
            do {
                let page = try await directory.page(in: library, after: choices)
                try Task.checkCancellation()
                choices += page.sources
                hasMore = page.hasMore
            } catch {
                guard !Task.isCancelled else { return }
                failure = error is CancellationError ? .cancelled : (error as? AppError) ?? .invalidResponse
            }
            loading = false
        }
    }
}
#endif
