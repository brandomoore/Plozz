#if canImport(SwiftUI)
import CoreModels
import CoreUI
import MDBListService
import Observation
import SwiftUI

public extension View {
    func mdbListTitleActions(service: MDBListService?) -> some View {
        modifier(MDBListTitleModifier(service: service))
    }
}

private struct MDBListTitleSelection: Identifiable {
    let item: MediaItem
    let title: MDBListTitleIdentity
    let connection: String
    var id: String { item.id }
}

@MainActor
@Observable
private final class MDBListTitlePresenter: MediaTitleActionProviding {
    var selection: MDBListTitleSelection?
    var connection: String?
    weak var service: MDBListService?

    func action(for item: MediaItem) -> MediaTitleAction? {
        guard let connection, let title = MDBListTitleIdentity(item) else { return nil }
        return MediaTitleAction(
            scope: "\(connection):\(title.kind.rawValue):\(title.tmdbID)",
            title: "MDBList", symbol: "list.star"
        ) { [weak self] in
            guard let self, self.connection == connection, service?.connectionID == connection,
                  service?.permitsTracking() == true else { return }
            selection = MDBListTitleSelection(item: item, title: title, connection: connection)
        }
    }
}

private struct MDBListTitleModifier: ViewModifier {
    let service: MDBListService?
    @State private var presenter = MDBListTitlePresenter()
    @Environment(\.themePalette) private var palette

    private struct Scope: Equatable {
        let service: ObjectIdentifier
        let revision: UInt64
    }

    private var scope: Scope? {
        guard let service, let revision = service.validatedConnectionRevision else { return nil }
        return Scope(service: ObjectIdentifier(service), revision: revision)
    }

    func body(content: Content) -> some View {
        @Bindable var presenter = presenter
        content
            .environment(\.mediaTitleActions, scope == nil ? nil : presenter)
            .onChange(of: scope, initial: true) { _, _ in
                presenter.selection = nil
                presenter.service = service
                presenter.connection = service?.connectionID
            }
            .sheet(item: $presenter.selection) { selection in
                if let service, service.connectionID == selection.connection {
                    NavigationStack {
                        MDBListTitleView(service: service, selection: selection)
                    }
                    .tint(palette.primaryText)
                }
            }
    }
}

private struct MDBListTitleView: View {
    let service: MDBListService
    let selection: MDBListTitleSelection
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        GroupedSettingsPage(verbatim: selection.item.title, backIdentifier: "mdblist.title.back") {
            MDBListPersonalRatingSection(service: service, selection: selection)
            MDBListTitleListsSection(service: service, selection: selection)
            if selection.title.kind != .episode {
                MDBListSourceRatingsSection(service: service, selection: selection)
            }
            SettingsSectionGroup {
                Button("Done") { dismiss() }.settingsActionRow()
            }
        }
    }
}

private struct MDBListPersonalRatingSection: View {
    let service: MDBListService
    let selection: MDBListTitleSelection
    @State private var operation = MDBListCatalogOperation()
    @State private var state: MDBListTitleState?

    var body: some View {
        SettingsSectionGroup("MDBList") {
            if let state {
                SettingsMenuRow(title: "Your rating", value: score(state.personalRating), icon: "star") {
                    ForEach(2...20, id: \.self) { step in
                        let rating = Double(step) / 2
                        Button { setRating(rating) } label: {
                            if state.personalRating == rating {
                                Label { score(rating) } icon: { Image(systemName: "checkmark") }
                            } else {
                                score(rating)
                            }
                        }
                        .disabled(state.personalRating == rating)
                    }
                    if state.personalRating != nil {
                        Button("Remove rating", role: .destructive) { setRating(nil) }
                    }
                }
                if let included = state.watchlist, selection.title.kind != .episode {
                    Button(included ? "Remove from MDBList watchlist" : "Add to MDBList watchlist") {
                        toggleWatchlist(included)
                    }
                    .settingsActionRow()
                }
            }
            MDBListCatalogStatus(operation: operation)
            if operation.failure != nil {
                Button("Refresh") { load() }.settingsActionRow()
            }
        }
        .disabled(operation.running)
        .onAppear { load() }
        .onDisappear { operation.cancel() }
    }

    private func score(_ rating: Double?) -> Text {
        if let rating { return Text("\(rating, format: .number) / 10") }
        return Text("Not rated")
    }

    private func load() {
        operation.run(service, connection: selection.connection) {
            try await $0.titleState(for: selection.title)
        } apply: { state = $0 }
    }

    private func setRating(_ rating: Double?) {
        operation.run(service, connection: selection.connection) { client in
            try await client.setRating(rating, for: selection.title)
            return try await client.titleState(for: selection.title)
        } apply: { state = $0 }
    }

    private func toggleWatchlist(_ included: Bool) {
        let title = selection.title
        operation.run(service, connection: selection.connection) { client in
            try await client.setWatchlisted(!included, tmdbID: title.tmdbID, kind: title.kind)
            return try await client.titleState(for: title)
        } apply: { result in
            state = result
            if service.isWatchlistEnabled { service.onConnectionChanged?() }
            NotificationCenter.default.post(name: .mdbListCatalogDidChange, object: nil)
        }
    }
}

private struct MDBListTitleListsSection: View {
    let service: MDBListService
    let selection: MDBListTitleSelection
    @State private var operation = MDBListCatalogOperation()
    @State private var lists: [MDBListCatalogEntry]?
    @State private var membership = Set<Int>()
    @State private var moved: Int?
    @State private var positioning: Int?
    @State private var position = ""

    var body: some View {
        SettingsSectionGroup("My Lists") {
            if let lists {
                if lists.isEmpty { Text("Create a static list in MDBList settings to add titles.") }
                ForEach(lists) { list in
                    let included = membership.contains(list.id)
                    Menu {
                        Button(included ? "Remove from list" : "Add to list") {
                            change(list, included: !included)
                        }
                        if included {
                            Button("Move to top") { move(list, to: .top) }
                            Button("Move to bottom") { move(list, to: .bottom) }
                            Button("Move to position…") {
                                position = ""
                                positioning = list.id
                            }
                        }
                    } label: {
                        HStack {
                            Text(verbatim: list.name)
                            Spacer()
                            if list.isPrivate == false { Text("Public").settingsRowSecondary() }
                            if moved == list.id { Text("Moved").settingsRowSecondary() }
                            Image(systemName: included ? "checkmark.circle.fill" : "plus.circle")
                        }
                    }
                    #if os(tvOS)
                    .menuStyle(.button)
                    #endif
                    .settingsActionRow()
                    .accessibilityValue(included ? "In list" : "Not in list")
                    if included, positioning == list.id {
                        TextField("Position", text: $position)
                            .settingsSignInFields()
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Button("Move") {
                            if let number = Int(position) { move(list, to: .position(number)) }
                        }
                        .settingsActionRow()
                        .disabled((Int(position) ?? 0) < 1)
                        Button("Cancel") { positioning = nil }.settingsActionRow()
                    }
                }
            }
            MDBListCatalogStatus(operation: operation)
            if operation.failure != nil {
                Button("Refresh") { load() }.settingsActionRow()
            }
        }
        .disabled(operation.running)
        .onAppear { load() }
        .onDisappear { operation.cancel() }
    }

    private func load() {
        operation.run(service, connection: selection.connection) { client in
            let owned = try await client.ownedLists().filter(\.isStatic)
            let ids = owned.isEmpty ? Set<Int>() : try await client.membership(for: selection.title)
            return (owned, ids)
        } apply: { result in
            lists = result.0
            membership = result.1
        }
    }

    private func change(_ list: MDBListCatalogEntry, included: Bool) {
        operation.run(service, connection: selection.connection) { client in
            try await client.setMembership(included, for: selection.title, in: list)
        } apply: { _ in
            moved = nil
            positioning = nil
            if included { membership.insert(list.id) } else { membership.remove(list.id) }
            NotificationCenter.default.post(name: .mdbListCatalogDidChange, object: nil)
        }
    }

    private func move(_ list: MDBListCatalogEntry, to placement: MDBListPlacement) {
        operation.run(service, connection: selection.connection) { client in
            try await client.move(selection.title, in: list, to: placement)
        } apply: { _ in
            positioning = nil
            moved = list.id
            NotificationCenter.default.post(name: .mdbListCatalogDidChange, object: nil)
        }
    }
}

private struct MDBListSourceRatingsSection: View {
    let service: MDBListService
    let selection: MDBListTitleSelection
    @Environment(\.detailHeaderSettings) private var detailSettings
    @Environment(SpoilerSettingsModel.self) private var spoilerSettings: SpoilerSettingsModel?
    @State private var operation = MDBListCatalogOperation()
    @State private var ratings: [ExternalRating]?

    var body: some View {
        let visibility = MDBListRatingVisibility(
            item: selection.item,
            settings: detailSettings?.settings ?? DetailPageSettingsStore(namespace: service.namespace).load(),
            spoilers: spoilerSettings?.settings ?? SpoilerSettingsStore(namespace: service.namespace).load()
        )
        if visibility.allowsScores {
            SettingsSectionGroup("Ratings from MDBList") {
                if let ratings {
                    let visible = visibility.visibleScores(ratings)
                    if visible.isEmpty { Text("No ratings from your selected sources.") }
                    else { RatingsBadgeRow(ratings: visible) }
                } else {
                    Button("Show ratings") {
                        operation.run(service, connection: selection.connection) {
                            try await $0.sourceRatings(for: selection.title)
                        } apply: { ratings = $0 }
                    }
                    .settingsActionRow()
                    .disabled(operation.running)
                }
                MDBListCatalogStatus(operation: operation)
            }
            .onDisappear { operation.cancel() }
        }
    }
}
#endif
