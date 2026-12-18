#if canImport(SwiftUI)
import CoreModels
import CoreUI
import MDBListService
import SwiftUI

public struct MDBListManagementView: View {
    private let service: MDBListService
    @Environment(\.themePalette) private var palette
    @Environment(\.mdbListService) private var activeService
    @State private var originalConnection: String?

    public init(service: MDBListService) {
        self.service = service
        _originalConnection = State(initialValue: service.connectionID)
    }

    public var body: some View {
        GroupedSettingsPage(title: "My Lists", backIdentifier: "mdblist.management.back") {
            if activeService === service, let connection = originalConnection, connection == service.connectionID {
                MDBListManagementContent(service: service, connection: connection)
                    .id(connection)
            } else {
                Text("Connect MDBList to manage lists.")
            }
        }
        .tint(palette.primaryText)
    }
}

private struct MDBListManagementContent: View {
    let service: MDBListService
    let connection: String
    @State private var lists: [MDBListCatalogEntry]?
    @State private var newName = ""
    @State private var isPrivate = true
    @State private var editingID: Int?
    @State private var rename = ""
    @State private var deleting: MDBListCatalogEntry?
    @State private var confirmingDelete = false
    @State private var operation = MDBListCatalogOperation()
    @State private var read = MDBListCatalogOperation()

    private var busy: Bool { operation.running || read.running }

    var body: some View {
        SettingsSectionGroup("New static list") {
            TextField("List name", text: $newName).settingsSignInFields()
            Toggle("Private", isOn: $isPrivate)
            Button("Create list") {
                let name = newName
                let privacy = isPrivate
                mutate { try await $0.createList(name: name, isPrivate: privacy) }
            }
            .settingsActionRow()
            .disabled(!valid(newName))
        } footer: {
            if !isPrivate { Text("Anyone can see this list and the titles you add.") }
        }
        .disabled(busy)
        SettingsSectionGroup {
            Button("Refresh lists") { reload(refreshHome: true) }
                .settingsActionRow()
                .disabled(busy)
            MDBListCatalogStatus(operation: read)
            MDBListCatalogStatus(operation: operation)
        } footer: {
            Text("Home reuses list data for up to a day. Refresh to check for changes now.")
        }
        .onAppear { if lists == nil { reload() } }
        .onDisappear {
            operation.cancel()
            read.cancel()
        }
        if let lists {
            SettingsSectionGroup("Static lists") {
                if lists.isEmpty { Text("No static lists") }
                ForEach(lists) { list in
                    Button {
                        editingID = editingID == list.id ? nil : list.id
                        rename = list.name
                    } label: {
                        HStack {
                            Text(verbatim: list.name)
                            Spacer()
                            if list.isPrivate == true {
                                Image(systemName: "lock").accessibilityLabel("Private")
                            }
                            Image(systemName: editingID == list.id ? "chevron.up" : "chevron.down")
                                .accessibilityHidden(true)
                        }
                    }
                    .settingsActionRow()
                    if editingID == list.id {
                        TextField("List name", text: $rename).settingsSignInFields()
                        Button("Rename") {
                            let name = rename
                            mutate { try await $0.renameList(list, name: name) }
                        }
                        .settingsActionRow()
                        .disabled(!valid(rename) || rename == list.name)
                        if lists.first?.id != list.id {
                            Button("Move to top") { mutate { try await $0.moveListToTop(list) } }
                                .settingsActionRow()
                        }
                        Button("Delete list", role: .destructive) {
                            deleting = list
                            confirmingDelete = true
                        }
                        .settingsActionRow()
                        .confirmationDialog(
                            "Delete list from MDBList?", isPresented: $confirmingDelete,
                            titleVisibility: .visible, presenting: deleting
                        ) { target in
                            Button("Delete list", role: .destructive) {
                                mutate { try await $0.deleteList(target) }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: { target in
                            Text("“\(target.name)” will be permanently deleted.")
                        }
                    }
                }
            } footer: {
                Text("Edit dynamic lists on mdblist.com.")
            }
            .disabled(busy)
        }
    }

    private func valid(_ name: String) -> Bool {
        (1...255).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count)
    }

    private func reload(refreshHome: Bool = false) {
        read.run(service, connection: connection) { client in
            if refreshHome {
                try await client.refreshLists()
                NotificationCenter.default.post(name: .mdbListCatalogDidChange, object: nil)
            }
            return try await client.ownedLists().filter(\.isStatic)
        } apply: { result in
            lists = result
            editingID = nil
        }
    }

    private func mutate(_ work: @escaping @MainActor (MDBListClient) async throws -> Void) {
        operation.run(service, connection: connection, work: work) { _ in
            lists = nil
            newName = ""
            isPrivate = true
            editingID = nil
            NotificationCenter.default.post(name: .mdbListCatalogDidChange, object: nil)
            reload()
        }
    }
}
#endif
