#if os(macOS)
import CoreModels
import SeerService
import SwiftUI

struct MacSeerSignIn: View {
    let discovery: MacDiscovery
    let replacing: SeerAccountConnection?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var address = ""
    @State private var methods: SeerLoginMethods?
    @State private var username = ""
    @State private var password = ""
    @State private var key = ""
    @State private var local = false
    @State private var operation: Operation?
    @State private var failure: LocalizedStringResource?
    @State private var plexURL: URL?
    @State private var verified: SeerAuthenticatedAccount?
    @State private var scope: MacDiscovery.Audience?

    private enum Action { case check, existing(SeerLoginOption), plex, password, key }
    private struct Operation: Identifiable {
        let id = UUID()
        let action: Action
    }

    var body: some View {
        let seer = discovery.seer
        let setup = seer.setupDiscovery
        VStack(alignment: .leading) {
            Text(verbatim: "Seerr").font(.title.bold())
            Form {
                if let verified {
                    Section("Account") {
                        Text(verbatim: verified.user.name)
                        Text(verbatim: verified.baseURL.absoluteString)
                        Button("Use this account") { save(verified) }
                        Button("Use another account") { self.verified = nil }
                    }
                } else {
                    Section("Server") {
                        if methods == nil {
                            TextField("Server address", text: $address, prompt: Text(verbatim: "https://server:5055"))
                                .onSubmit { start(.check) }
                            HStack {
                                Button("Continue") { start(.check) }.disabled(address.isEmpty)
                                Button("Find servers") { seer.prepareSetup(force: true, resolvingAllServers: true) }
                                if setup.isSearching { ProgressView().controlSize(.small) }
                            }
                            if let error = setup.error { Text(error).foregroundStyle(.secondary) }
                        } else {
                            Text(verbatim: address)
                            Button("Change server") {
                                methods = nil
                                key = ""
                                username = ""
                                password = ""
                                failure = nil
                            }
                        }
                    }
                    .disabled(operation != nil)
                    if methods == nil, !setup.servers.isEmpty {
                        Section("Found servers") {
                            ForEach(setup.servers) { server in
                                Button { address = server.baseURL.absoluteString; start(.check) } label: {
                                    HStack {
                                        Text(verbatim: server.baseURL.absoluteString)
                                        Spacer()
                                        Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                                            .accessibilityHidden(true)
                                    }
                                    .frame(minHeight: 24)
                                    .contentShape(.rect)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Select server")
                            }
                        }
                        .disabled(operation != nil)
                    }
                    if let methods {
                        signIn(methods).disabled(operation != nil)
                    }
                }
                if let plexURL { Link("Open Plex", destination: plexURL) }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            HStack {
                if operation != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { operation = nil; dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 480, height: 490).padding(20)
        .onAppear {
            scope = discovery.audience
            address = replacing?.baseURL.absoluteString ?? seer.profileConnections.setupServer?.canonicalURL ?? ""
            if address.isEmpty, discovery.authorized { seer.prepareSetup() }
        }
        .onChange(of: discovery.audience) { _, newValue in if newValue != scope { dismiss() } }
        .onDisappear { operation = nil; setup.cancel(); seer.clearEmbySignIn() }
        .task(id: operation?.id) { if let operation { await perform(operation) } }
    }

    @ViewBuilder private func signIn(_ methods: SeerLoginMethods) -> some View {
        let seer = discovery.seer
        let media = methods.mediaServerLogin == true
        let credentials = media && [2, 3].contains(methods.mediaServerType)
        if media {
            Section {
                if methods.mediaServerType == 3, discovery.root?.viewer.step == .libraries,
                   let url = SeerConfig.normalizedBaseURL(from: address),
                   let option = seer.embySetupOption(for: url) {
                    Button { start(.existing(option)) } label: {
                        HStack {
                            MacProviderMark(kind: .emby)
                                .accessibilityLabel(Text(verbatim: ProviderKind.emby.displayName))
                            Text("Continue as \(option.name)")
                        }
                    }
                }
                if methods.jellyfinQuickConnect != false {
                    ForEach(seer.loginOptions().filter { $0.mediaServerType == methods.mediaServerType }) { option in
                        Button("Continue as \(option.name) · \(option.serverName ?? "")") { start(.existing(option)) }
                    }
                }
                if methods.mediaServerType == 1, seer.plexSignIn != nil {
                    Button("Sign in with Plex") { start(.plex) }
                }
                if methods.jellyfinQuickConnect == false { Text("This server needs your Jellyfin password.") }
            }
        }
        if credentials || methods.localLogin == true {
            Section {
                if credentials && methods.localLogin == true {
                    Picker("Sign in with", selection: $local) {
                        Text(verbatim: methods.mediaServerType == 3 ? "Emby" : "Jellyfin").tag(false)
                        Text(verbatim: "Seerr").tag(true)
                    }.onChange(of: local) { username = ""; password = "" }
                }
                TextField(local ? "Email" : "Username", text: $username)
                SecureField("Password", text: $password)
                Button("Sign in") { start(.password) }.disabled(username.isEmpty || (local && password.isEmpty))
            }
        }
        if !seer.refusesAdminRequests() {
            Section {
                SecureField("API key", text: $key)
                Text("An API key gives this profile administrator access.").foregroundStyle(.secondary)
                Button("Connect") { start(.key) }.disabled(key.isEmpty)
            }
        }
    }

    private func start(_ action: Action) {
        guard operation == nil, discovery.authorized, scope == discovery.audience else { return }
        discovery.seer.setupDiscovery.cancel()
        failure = nil
        operation = Operation(action: action)
    }

    private func perform(_ work: Operation) async {
        let seer = discovery.seer
        defer {
            if operation?.id == work.id { operation = nil; plexURL = nil }
        }
        func current() -> Bool {
            !Task.isCancelled && operation?.id == work.id && discovery.authorized && discovery.audience == scope
        }
        guard current() else { return }
        guard let url = SeerConfig.normalizedBaseURL(from: address), SeerServerIdentity(baseURL: url) != nil,
              url.fragment == nil else { failure = "Enter a valid server address."; return }
        let auth = seer.authentication(url)
        do {
            let result: SeerAuthenticatedAccount
            switch work.action {
            case .check:
                let checked = try await auth.setupMethods()
                guard current(), let profileID = seer.activeProfileID else { return }
                if replacing == nil, seer.profileConnections.connections.isEmpty {
                    do { try seer.rememberSetupServer(url, expectedProfileID: profileID) }
                    catch { failure = "Couldn’t save the server address. Try again."; return }
                }
                methods = checked
                address = url.absoluteString
                local = checked.localLogin == true && !(checked.mediaServerLogin == true && [2, 3].contains(checked.mediaServerType))
                if !local, checked.mediaServerType == 3, seer.embyUsernames().count == 1 {
                    username = seer.embyUsernames().first ?? ""
                } else if !local, checked.jellyfinQuickConnect == false {
                    let accounts = seer.loginOptions().filter { $0.mediaServerType == 2 }
                    if accounts.count == 1 { username = accounts.first?.name ?? "" }
                }
                return
            case .existing(let option): result = try await option.authenticate(url)
            case .plex:
                guard let signIn = seer.plexSignIn else { throw AppError.unauthorized }
                result = try await signIn(url) { link in
                    guard current() else { return }
                    plexURL = link
                    openURL(link)
                }
            case .password: result = try await auth.password(username: username, password: password, local: local)
            case .key:
                guard !seer.refusesAdminRequests() else { throw AppError.accessRestricted }
                result = try await auth.apiKey(key)
            }
            guard current() else { return }
            password = ""
            key = ""
            verified = result
            if case .existing = work.action { save(result) }
        } catch {
            guard current() else { return }
            if case .check = work.action { failure = "Couldn’t check this server. Check the address and try again." }
            else if error is SeerAuthentication.Failure, case .existing(let account) = work.action {
                methods?.jellyfinQuickConnect = false
                username = account.name
                local = false
            }
            else { failure = (error as? AppError)?.userMessage ?? "Couldn’t sign in to Seerr." }
        }
    }

    private func save(_ account: SeerAuthenticatedAccount) {
        guard let scope, discovery.audience == scope, let profile = discovery.seer.activeProfileID else { return }
        do {
            try discovery.seer.saveAccount(account, expectedProfileID: profile,
                                            expectedRevision: scope.connection, replacing: replacing?.id)
            dismiss()
        } catch { failure = "Couldn’t save the Seerr connection." }
    }
}
#endif
