#if canImport(SwiftUI)
import CoreModels
#if os(macOS)
import SharedRendering
#else
import CoreUI
#endif
import MDBListService
import SwiftUI

public extension EnvironmentValues {
    @Entry var mdbListService: MDBListService? = nil
}

public struct MDBListPickerView: View {
    private let service: MDBListService
    private let allowsDiscovery: Bool
    private let onSelect: (MDBListReference) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.mdbListService) private var activeService
    @State private var originalRevision: UInt64

    public init(
        service: MDBListService, allowsDiscovery: Bool = false,
        onSelect: @escaping (MDBListReference) -> Void
    ) {
        self.service = service
        self.allowsDiscovery = allowsDiscovery
        self.onSelect = onSelect
        _originalRevision = State(initialValue: service.connectionRevision)
    }

    public var body: some View {
        #if os(macOS)
        Form { picker }.formStyle(.grouped).tint(palette.primaryText)
        #else
        GroupedSettingsPage(title: "MDBList", backIdentifier: "mdblist.picker.back") { picker }
            .tint(palette.primaryText)
        #endif
    }

    @ViewBuilder private var picker: some View {
        if activeService === service, originalRevision == service.connectionRevision {
            MDBListPickerContent(
                service: service, connection: service.connectionID, allowsDiscovery: allowsDiscovery, onSelect: onSelect
            )
            .id(service.connectionID)
        } else {
            ContentUnavailableView("Setting unavailable", systemImage: "link")
        }
    }
}

private struct MDBListPickerContent: View {
    let service: MDBListService
    let connection: String?
    let allowsDiscovery: Bool
    let onSelect: (MDBListReference) -> Void
    @State private var owned: [MDBListCatalogEntry]?
    @State private var liked: [MDBListCatalogEntry]?
    @State private var nextOffset: Int?
    @State private var link = ""
    @State private var linkMatches: [MDBListCatalogEntry]?
    @State private var filter = ""
    @State private var ownRead = MDBListCatalogOperation()
    @State private var likedRead = MDBListCatalogOperation()
    @State private var lookup = MDBListCatalogOperation()
    @State private var search = MDBListCatalogOperation()
    @State private var query = ""
    @State private var results: [MDBListCatalogEntry]?
    @State private var nextSearchOffset: Int?

    var body: some View {
        SettingsSectionGroup("Public list") {
            TextField("MDBList URL", text: $link)
                .settingsSignInFields()
                .autocorrectionDisabled()
                .onChange(of: link) { _, _ in
                    lookup.cancel()
                    linkMatches = nil
                }
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
            Button("Use link") {
                let input = link
                linkMatches = nil
                lookup.resolveLink(input, service: service, connection: connection) { result in
                    guard link == input else { return }
                    switch result {
                    case let .single(reference):
                        link = ""
                        onSelect(reference)
                    case let .choices(entries):
                        linkMatches = entries
                    }
                }
            }
            .settingsActionRow()
            .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || lookup.running)
            rows(linkMatches, source: .link)
            MDBListCatalogStatus(operation: lookup)
        }
        .onDisappear {
            lookup.cancel()
            ownRead.cancel()
            likedRead.cancel()
            search.cancel()
        }
        if connection != nil, allowsDiscovery {
            SettingsSectionGroup("Search public lists") {
                TextField("List name", text: $query)
                    .settingsSignInFields()
                    .onChange(of: query) { _, _ in resetSearch() }
                Button("Search") { searchPublicLists(offset: 0) }
                    .settingsActionRow()
                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || search.running)
                rows(results, source: .search)
                MDBListCatalogStatus(operation: search)
                if let nextSearchOffset {
                    #if os(macOS)
                    if search.failure != nil {
                        Button("Retry") { searchPublicLists(offset: nextSearchOffset) }
                    } else {
                        ProgressView().id(nextSearchOffset).onScrollVisibilityChange {
                            if $0 { searchPublicLists(offset: nextSearchOffset) }
                        }
                    }
                    #else
                    Button("Load more") { searchPublicLists(offset: nextSearchOffset) }
                        .settingsActionRow()
                        .disabled(search.running)
                    #endif
                }
            }
            .onDisappear { resetSearch() }
        }
        if let connection {
            SettingsSectionGroup {
                TextField("Filter lists", text: $filter).settingsSignInFields()
            }
            .onAppear {
                if owned == nil { readOwned(connection) }
                if liked == nil { readLiked(connection, offset: 0) }
            }
            SettingsSectionGroup("My Lists") {
                rows(owned)
                MDBListCatalogStatus(operation: ownRead)
                if ownRead.failure != nil {
                    Button("Retry") { readOwned(connection) }.settingsActionRow()
                }
            }
            SettingsSectionGroup("Liked Lists") {
                rows(liked)
                MDBListCatalogStatus(operation: likedRead)
                if likedRead.failure != nil {
                    Button("Retry") { readLiked(connection, offset: nextOffset ?? 0) }
                        .settingsActionRow()
                } else if let nextOffset {
                    #if os(macOS)
                    ProgressView().id(nextOffset).onScrollVisibilityChange {
                        if $0 { readLiked(connection, offset: nextOffset) }
                    }
                    #else
                    Button("Load more") { readLiked(connection, offset: nextOffset) }
                        .settingsActionRow()
                        .disabled(likedRead.running)
                    #endif
                }
            }
        }
    }

    private enum Source { case account, link, search }

    @ViewBuilder private func rows(_ lists: [MDBListCatalogEntry]?, source: Source = .account) -> some View {
        if let lists {
            let matches = lists.filter { source != .account || filter.isEmpty || $0.name.localizedStandardContains(filter) }
            if matches.isEmpty { Text(source == .account && filter.isEmpty ? "No lists" : "No matching lists") }
            ForEach(matches) { entry in
                Button {
                    guard service.connectionID == connection, service.permitsTracking(),
                          source != .search || allowsDiscovery else { return }
                    onSelect(entry.reference)
                } label: {
                    SettingsDisclosureLabel {
                        Text(verbatim: entry.name)
                    } value: {
                        if entry.isPrivate == true { Image(systemName: "lock").accessibilityLabel("Private") }
                        if source == .link, entry.mediaType == "movie" {
                            Text("Movies")
                        } else if source == .link, entry.mediaType == "show" {
                            Text("TV Shows")
                        } else if let owner = entry.owner {
                            Text(verbatim: owner)
                        }
                    }
                }
                .settingsActionRow()
                .disabled(lookup.running)
            }
        }
    }

    private func resetSearch() {
        search.cancel()
        results = nil
        nextSearchOffset = nil
    }

    private func searchPublicLists(offset: Int) {
        guard let connection, allowsDiscovery else { return }
        let input = query
        search.run(service, connection: connection) { client in
            try await client.searchPublicLists(query: input, offset: offset, allowsDiscovery: allowsDiscovery)
        } apply: { page in
            guard query == input, allowsDiscovery else { return }
            let previous = offset == 0 ? [] : results ?? []
            var seen = Set(previous.map(\.id))
            results = previous + page.lists.filter { seen.insert($0.id).inserted }
            nextSearchOffset = page.nextOffset
        }
    }

    private func readOwned(_ connection: String) {
        ownRead.run(service, connection: connection) { try await $0.ownedLists() } apply: { owned = $0 }
    }

    private func readLiked(_ connection: String, offset: Int) {
        likedRead.run(service, connection: connection) { try await $0.likedLists(offset: offset) } apply: { page in
            var seen = Set((liked ?? []).map(\.id))
            liked = (liked ?? []) + page.lists.filter { seen.insert($0.id).inserted }
            nextOffset = page.nextOffset
        }
    }
}
#endif
