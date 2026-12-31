#if os(macOS)
import CoreModels
import SeerService
import SharedRendering
import SwiftUI

struct MacSeerSettings: View {
    let discovery: MacDiscovery
    @Environment(\.locale) private var locale
    @State private var editor: Editor?
    @State private var retry = UUID()
    @State private var refreshedRevision: UUID?
    @State private var failure: LocalizedStringResource?

    private struct Editor: Identifiable {
        let id = UUID()
        var replacing: SeerAccountConnection?
    }

    var body: some View {
        let seer = discovery.seer
        let state = seer.profileConnections
        let revision = seer.connectionRevision
        let destinations = seer.requestDestinations
        Form {
            MacSettingsSection(title: "Accounts", systemImage: "person.2") {
                if let message = seer.storageFailure {
                    Text(message).foregroundStyle(.red)
                    Button("Try again", action: discovery.retryStorage)
                } else if state.connections.isEmpty {
                    Text("Request movies and shows missing from your library.").foregroundStyle(.secondary)
                    Button("Connect Seerr") { editor = Editor() }.macSetting("mac-seerr")
                } else {
                    ForEach(state.connections) { connection in
                        MacSeerConnection(discovery: discovery, connection: connection,
                                          preparing: state.selected?.id == connection.id && refreshedRevision != revision) {
                            editor = Editor(replacing: connection)
                        }
                    }
                    Button("Add account") { editor = Editor() }.macSetting("mac-seerr")
                    if case .failed(let message) = seer.phase {
                        Text(message).foregroundStyle(.red)
                        Button("Try again") {
                            refreshedRevision = nil
                            retry = UUID()
                        }
                    } else if case .connected(let summary) = seer.phase {
                        Text(summary).foregroundStyle(.secondary)
                    } else if case .connecting = seer.phase { ProgressView().controlSize(.small) }
                }
            }
            if destinations.count > 1 || state.connections.count > 1 {
                MacSettingsSection(title: "Requests", systemImage: "tray") {
                    if destinations.count > 1 {
                        Picker("Default server", selection: Binding(
                            get: { seer.preferredRequestDestination?.id },
                            set: { id in
                                guard discovery.authorized else { return }
                                seer.setRequestDestination(id, expectedRevision: revision)
                            }
                        )) {
                            Text("Ask each time").tag(Optional<String>.none)
                            ForEach(destinations) { option in
                                Text(verbatim: option.label).tag(Optional(option.id))
                            }
                        }
                        .toggleStyle(.automatic)
                    }
                    if state.connections.count > 1 {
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
                        .toggleStyle(.automatic)
                        if state.offersChoice {
                            Text("Expand an account above to set its request options.").foregroundStyle(.secondary)
                        }
                        if let failure { Text(failure).foregroundStyle(.red) }
                    }
                }
            }
        }
        .sheet(item: $editor) { item in
            MacSeerSignIn(discovery: discovery, replacing: item.replacing)
        }
        .task(id: [revision, retry]) {
            guard discovery.authorized else { return }
            if seer.storageFailure == nil, seer.isConfigured {
                await seer.refreshRequestSettings()
            }
            guard !Task.isCancelled, discovery.authorized, seer.connectionRevision == revision else { return }
            refreshedRevision = revision
        }
    }
}

private struct MacSeerConnection: View {
    let discovery: MacDiscovery
    let connection: SeerAccountConnection
    let preparing: Bool
    let reconnect: () -> Void
    @State private var expanded: Bool?
    @State private var remove = false
    @State private var users: [SeerUser] = []
    @State private var options: SeerService.RequestOptions?
    @State private var loaded: UUID?
    @State private var retry = UUID()
    @State private var failure: LocalizedStringResource?

    var body: some View {
        let seer = discovery.seer
        let revision = seer.connectionRevision
        let state = seer.profileConnections
        let isDefault = !state.offersChoice && state.selected?.id == connection.id
        DisclosureGroup(isExpanded: Binding(get: { expanded ?? isDefault }, set: { expanded = $0 })) {
            VStack(alignment: .leading, spacing: 12) {
                if connection.requiresRelink { Text("Choose the request account again.").foregroundStyle(.red) }
                if case .apiKey = connection.credential, loaded == revision {
                    requestUserMenu(revision: revision)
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
            // Reuse the selected account's verified options instead of racing its status check.
            .task(id: preparing ? nil : [revision, retry]) {
                if !preparing { await load(revision) }
            }
        } label: {
            HStack {
                VStack(alignment: .leading) {
                    Text(verbatim: connection.accountName).font(.headline)
                    Text(verbatim: connection.name.isEmpty ? connection.baseURL.absoluteString : connection.name)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if isDefault {
                    Image(systemName: "checkmark").accessibilityLabel("Selected")
                }
            }
        }
        .onChange(of: isDefault) { expanded = nil }
    }

    private func requestUserMenu(revision: UUID) -> some View {
        let seer = discovery.seer
        var ids: [Int?] = seer.refusesAdminRequests() ? [] : [nil]
        var byID: [Int: SeerUser] = [:]
        for user in users where byID[user.id] == nil {
            ids.append(user.id)
            byID[user.id] = user
        }
        let selection = Binding(get: { connection.configuredUserID }, set: { id in
            guard discovery.authorized, seer.connectionRevision == revision else { return }
            do {
                let user = id.flatMap { byID[$0] }
                guard user?.id == id else { throw AppError.notFound }
                try seer.setRequestUser(user, connectionID: connection.id)
            } catch { failure = "Couldn’t change the request account." }
        })
        let label: (Int?) -> Text = { id in
            guard let id else { return Text("Admin") }
            return Text(verbatim: byID[id]?.name ?? connection.accountName)
        }
        return LabeledContent("Request as") {
            Menu {
                MacMenuChoices(ids, selection: selection, label: label)
            } label: {
                label(connection.configuredUserID)
            }
            .fixedSize()
        }
        .disabled(users.isEmpty)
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
        if seer.profileConnections.selected?.id == connection.id, case .failed = seer.phase {
            // The page already shows the failed connection and its retry action.
            loaded = revision
            return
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
        let choices = [.seerr, .ask] + options.map(\.selection)
        let label: (SeerRequestSelection) -> Text = { value in
            switch value {
            case .seerr: return Text("Seerr default")
            case .ask: return Text("Ask each time")
            case .fixed:
                guard let option = options.first(where: { $0.selection == value }) else { return Text("Unavailable") }
                return Text(verbatim: option.choiceLabel(mixed: mixed, locale: locale))
            }
        }
        return LabeledContent {
            Menu {
                MacMenuChoices(choices, selection: Binding(get: { selection }, set: set), label: label)
            } label: {
                label(selection)
            }
            .fixedSize()
        } label: { Text(title) }
    }

    private func save(_ value: SeerRequestDefaults) {
        guard discovery.authorized else { return }
        do { try discovery.seer.setRequestDefaults(value, connectionID: connection.id, isTV: isTV, expectedRevision: revision) }
        catch { failure = "Couldn’t save the Seerr preferences." }
    }
}
#endif
