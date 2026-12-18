#if os(macOS)
import CoreModels
import SeerService
import SwiftUI

struct MacSeerSettings: View {
    let discovery: MacDiscovery
    @Environment(\.locale) private var locale
    @State private var editor: Editor?
    @State private var retry = UUID()
    @State private var failure: LocalizedStringResource?

    private struct Editor: Identifiable {
        let id = UUID()
        var replacing: SeerAccountConnection?
    }

    var body: some View {
        let seer = discovery.seer
        let state = seer.profileConnections
        let revision = seer.connectionRevision
        Form {
            Section("Accounts") {
                if let message = seer.storageFailure {
                    Text(message).foregroundStyle(.red)
                    Button("Try again", action: discovery.retryStorage)
                } else {
                    ForEach(state.connections) { connection in
                        MacSeerConnection(discovery: discovery, connection: connection) {
                            editor = Editor(replacing: connection)
                        }
                    }
                    Button("Add account") { editor = Editor() }.macSetting("mac-seerr")
                    if case .failed(let message) = seer.phase {
                        Text(message).foregroundStyle(.red)
                        Button("Try again") { retry = UUID() }
                    } else if case .connected(let summary) = seer.phase {
                        Text(summary).foregroundStyle(.secondary)
                    } else if case .connecting = seer.phase { ProgressView().controlSize(.small) }
                }
            }
            if state.connections.count > 1 {
                Section("Requests") {
                    Picker("Account", selection: Binding(get: { state.offersChoice ? nil : state.selected?.id }, set: { id in
                        guard discovery.authorized else { return }
                        do { try seer.setRequestAccount(id, expectedRevision: revision); failure = nil }
                        catch { failure = "Couldn’t save the Seerr preferences." }
                    })) {
                        Text("Ask each time").tag(Optional<UUID>.none)
                        ForEach(state.connections) { connection in
                            Text(verbatim: connection.choiceLabel(in: state.connections, locale: locale)).tag(Optional(connection.id))
                        }
                    }
                    if let failure { Text(failure).foregroundStyle(.red) }
                }
            }
        }
        .sheet(item: $editor) { item in
            MacSeerSignIn(discovery: discovery, replacing: item.replacing)
        }
        .task(id: [revision, retry]) {
            guard discovery.authorized else { return }
            if seer.storageFailure == nil, seer.isConfigured {
                await seer.refreshStatus()
                guard !Task.isCancelled, discovery.authorized, seer.connectionRevision == revision else { return }
                await seer.prepareRequestSettings()
            }
        }
    }
}

private struct MacSeerConnection: View {
    let discovery: MacDiscovery
    let connection: SeerAccountConnection
    let reconnect: () -> Void
    @State private var expanded = false
    @State private var remove = false
    @State private var users: [SeerUser] = []
    @State private var options: SeerService.RequestOptions?
    @State private var loaded: UUID?
    @State private var retry = UUID()
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let seer = discovery.seer
        let revision = seer.connectionRevision
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 12) {
                    if connection.requiresRelink { Text("Choose the request account again.").foregroundStyle(.red) }
                    if case .apiKey = connection.credential, loaded == revision {
                        Picker("Request as", selection: Binding(get: { connection.configuredUserID }, set: { id in
                            guard discovery.authorized, seer.connectionRevision == revision else { return }
                            do {
                                let user = users.first { $0.id == id }
                                guard user?.id == id else { throw AppError.notFound }
                                try seer.setRequestUser(user, connectionID: connection.id)
                            } catch { failure = "Couldn’t change the request account." }
                        })) {
                            if !seer.refusesAdminRequests() { Text("Admin").tag(Optional<Int>.none) }
                            ForEach(users) { user in Text(verbatim: user.name).tag(Optional(user.id)) }
                            if let id = connection.configuredUserID, !users.contains(where: { $0.id == id }) {
                                Text(verbatim: connection.accountName).tag(Optional(id)).disabled(true)
                            }
                        }.disabled(users.isEmpty)
                    }
                    if loaded != revision { ProgressView().controlSize(.small) }
                    else if let options {
                        MacSeerDefaults(discovery: discovery, connection: connection, options: options.movies,
                                        isTV: false, revision: revision, failure: $failure)
                        MacSeerDefaults(discovery: discovery, connection: connection, options: options.tv,
                                        isTV: true, revision: revision, failure: $failure)
                    }
                    if let failure {
                        Text(failure).foregroundStyle(.red)
                        Button("Try again") { retry = UUID() }
                    }
                    HStack {
                        Button("Sign in again", action: reconnect)
                        Button("Remove connection", role: .destructive) { remove = true }
                            .confirmationDialog("Remove this connection?", isPresented: $remove) {
                                Button("Remove", role: .destructive) {
                                    guard discovery.authorized, seer.connectionRevision == revision else { return }
                                    do { try seer.removeConnection(connection.id) }
                                    catch { failure = "Couldn’t remove the Seerr connection." }
                                }
                            }
                    }
                }
                .task(id: [revision, retry]) { await load(revision) }
            }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: connection.accountName).font(.headline)
                    Text(verbatim: connection.baseURL.absoluteString).foregroundStyle(.secondary)
                }
                if seer.profileConnections.selected?.id == connection.id {
                    Image(systemName: "checkmark").accessibilityLabel("Selected")
                }
            }
        }
    }

    private func load(_ revision: UUID) async {
        let seer = discovery.seer
        func current() -> Bool { !Task.isCancelled && discovery.authorized && seer.connectionRevision == revision }
        guard current() else { return }
        failure = nil
        loaded = nil
        users = []
        options = nil
        if case .apiKey = connection.credential {
            do {
                let result = try await seer.users(for: connection.id)
                guard current() else { return }
                users = result
            } catch {
                guard current() else { return }
                failure = "Couldn’t load Seerr users."
            }
        }
        if !connection.requiresRelink {
            do {
                let result = try await seer.requestOptions(for: connection.id)
                guard current() else { return }
                options = result
                if result.movies.failed || result.tv.failed { failure = "Couldn’t load all request options." }
            } catch {
                guard current() else { return }
                failure = "Couldn’t load request options."
            }
        }
        loaded = revision
    }
}

private struct MacSeerDefaults: View {
    let discovery: MacDiscovery
    let connection: SeerAccountConnection
    let options: SeerRequestOptions
    let isTV: Bool
    let revision: UUID
    @Binding var failure: LocalizedStringResource?
    @Environment(\.locale) private var locale

    var body: some View {
        let defaults = discovery.seer.profileConnections.requestDefaults(for: connection, isTV: isTV)
        let quality: LocalizedStringResource = isTV ? "TV quality" : "Movie quality"
        if options.showsServer(defaults) {
            let server: LocalizedStringResource = isTV ? "TV server" : "Movie server"
            picker(options.tiersOnly && !options.showsQuality(defaults) ? quality : server, defaults.server, options.servers) {
                guard $0 != defaults.server else { return }
                var updated = defaults
                updated.server = $0
                if case .fixed = updated.quality { updated.quality = .seerr }
                save(updated)
            }
        }
        if options.showsQuality(defaults) {
            picker(quality, defaults.quality, options.profiles) { save(.init(server: defaults.server, quality: $0)) }
        }
    }

    private func picker(_ title: LocalizedStringResource, _ selection: SeerRequestSelection,
                        _ options: [SeerRequestQuality], set: @escaping (SeerRequestSelection) -> Void) -> some View {
        let mixed = Set(options.map(\.is4k)).count > 1
        return Picker(selection: Binding(get: { selection }, set: set)) {
            Text("Seerr default").tag(SeerRequestSelection.seerr)
            Text("Ask each time").tag(SeerRequestSelection.ask)
            if case .fixed = selection, !options.contains(where: { $0.selection == selection }) {
                Text("Unavailable").tag(selection).disabled(true)
            }
            ForEach(options) { option in
                Text(verbatim: option.choiceLabel(mixed: mixed, locale: locale)).tag(option.selection)
            }
        } label: { Text(title) }
    }

    private func save(_ value: SeerRequestDefaults) {
        guard discovery.authorized else { return }
        do { try discovery.seer.setRequestDefaults(value, connectionID: connection.id, isTV: isTV, expectedRevision: revision) }
        catch { failure = "Couldn’t save the Seerr preferences." }
    }
}
#endif
