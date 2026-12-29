#if os(macOS)
import CoreModels
import CoreNetworking
import FeatureAuthCore
import FeatureDiscoveryCore
import ProviderPlex
import ProviderSilo
import SharedRendering
import SwiftUI
import UniformTypeIdentifiers

extension View {
    func macServerSheet(_ session: MacSession, in window: MacSession.ServerSheet) -> some View {
        sheet(isPresented: Binding(get: { session.serverSheet == window }, set: { presented in
            if !presented, session.serverSheet == window { session.serverSheet = nil }
        }), onDismiss: {
            guard !session.choosingServer else { return }
            session.initialProvider = nil
            session.cloud.suggestedServer = nil
            session.cloud.refreshPending()
        }) {
            if let store = session.store, let owner = session.viewer {
                MacSignIn(deviceID: store.deviceID(), connect: { user in
                    guard session.serverSheet == window, session.viewer === owner else { throw AppError.accessRestricted }
                    try session.connect(user)
                }, connectMany: { users in
                    guard session.serverSheet == window, session.viewer === owner else { throw AppError.accessRestricted }
                    try session.connectServers(users)
                }, initialProvider: session.initialProvider, suggestedServer: session.cloud.suggestedServer) { prepare in
                    guard session.serverSheet == window, session.viewer === owner else { throw AppError.accessRestricted }
                    try session.connectShare(prepare)
                }
                .onChange(of: session.viewer.map(ObjectIdentifier.init)) {
                    if session.serverSheet == window { session.serverSheet = nil }
                }
                .onDisappear {
                    if session.serverSheet == window { session.serverSheet = nil }
                }
            }
        }
    }
}

struct MacSignIn: View {
    let deviceID: String
    let connect: (UserSession) throws -> Void
    let connectMany: ([UserSession]) throws -> Void
    let connectShare: MacShareForm.Connect
    let suggestedServer: SyncedAccountDescriptor?
    let discoveryModel: @MainActor (ProviderKind) -> ServerPickerViewModel
    @State private var kind: ProviderKind
    @State private var plex: PlexAuthViewModel?
    @State private var subsonic: SubsonicAuthViewModel?
    @State private var iptv: IPTVAuthViewModel?

    init(
        deviceID: String,
        connect: @escaping (UserSession) throws -> Void,
        connectMany: @escaping ([UserSession]) throws -> Void,
        initialProvider: ProviderKind?,
        suggestedServer: SyncedAccountDescriptor? = nil,
        discoveryModel: @escaping @MainActor (ProviderKind) -> ServerPickerViewModel = {
            ServerPickerViewModel(provider: $0, store: DiscoveryOnlyServerStore())
        },
        connectShare: @escaping MacShareForm.Connect
    ) {
        self.deviceID = deviceID
        self.connect = connect
        self.connectMany = connectMany
        self.connectShare = connectShare
        self.suggestedServer = suggestedServer
        self.discoveryModel = discoveryModel
        _kind = State(initialValue: initialProvider ?? .jellyfin)
        _selected = State(initialValue: initialProvider != nil)
    }

    @State private var selected: Bool

    var body: some View {
        VStack(spacing: 0) {
            if !selected {
                MacProviderSheet(title: Text("Connect a server"), height: 288, width: 660) {
                    MacProviderChoices { kind = $0; selected = true }
                } actions: {}
            } else if kind == .mediaShare {
                MacShareForm(connectShare: connectShare)
            } else {
                form
            }
        }
        .onChange(of: selected, initial: true) { _, selected in
            guard selected else { return }
            if kind == .plex {
                plex = PlexAuthViewModel(service: .init(deviceID: deviceID), onAuthenticated: connect,
                                         onAuthenticatedMany: connectMany)
                plex?.start()
            } else if kind == .iptv {
                iptv = IPTVAuthViewModel(deviceID: deviceID, onAuthenticated: connect)
            }
            #if DEBUG
            if kind == .subsonic {
                subsonic = SubsonicAuthViewModel(deviceID: deviceID, address: suggestedServer?.candidateBaseURLs.first?.absoluteString ?? "",
                                                 onAuthenticated: connect)
            }
            #endif
        }
        .onDisappear {
            plex?.cancel()
            subsonic?.cancel()
            iptv?.cancel()
        }
    }

    @ViewBuilder private var form: some View {
        let title = Text(verbatim: kind.displayName)
        if let iptv {
            MacPlaylistForm(model: iptv)
        } else if let plex {
            MacPlexLink(plex: plex)
        } else if let subsonic {
            @Bindable var model = subsonic
            MacProviderSheet(title: title, height: 198, width: 504, provider: kind) {
                Form {
                    TextField("Server URL", text: $model.address, prompt: Text(verbatim: "https://music.local"))
                    TextField("Username", text: $model.username).textContentType(.username)
                    SecureField(model.usesAPIKey ? "API Key" : "Password", text: $model.password)
                    Toggle("Use API key", isOn: $model.usesAPIKey)
                }
                .formStyle(.columns)
                .autocorrectionDisabled()
                .disabled(model.isConnecting)
                if let error = model.errorMessage { MacSetupIssue(message: Text(error)) }
            } actions: {
                if model.isConnecting { ProgressView().controlSize(.small).accessibilityLabel("Signing in…") }
                Button("Sign In", action: model.signIn).macProviderPrimary().disabled(!model.canSubmit)
            }
        } else if kind == .plex || kind == .iptv || kind == .subsonic {
            MacProviderSheet(title: title) { ProgressView() } actions: {}
        } else {
            MacManagedSignIn(kind: kind, deviceID: deviceID, connect: connect, picker: discoveryModel(kind),
                             suggestedURL: suggestedServer?.candidateBaseURLs.first)
        }
    }
}

struct MacManagedSignIn: View {
    let kind: ProviderKind
    let deviceID: String
    let connect: (UserSession) throws -> Void
    @State private var picker: ServerPickerViewModel
    @State private var server: MediaServer?
    @State private var emby: EmbyConnectModel?
    @State private var validating = false
    @State private var searched = false
    @FocusState private var addressFocused: Bool

    init(kind: ProviderKind, deviceID: String, connect: @escaping (UserSession) throws -> Void,
         picker: ServerPickerViewModel, suggestedURL: URL? = nil) {
        self.kind = kind
        self.deviceID = deviceID
        self.connect = connect
        if let suggestedURL { picker.manualURLText = suggestedURL.absoluteString }
        _picker = State(initialValue: picker)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let emby {
                MacEmbyConnect(model: emby)
                    .environment(\.macSignInBack, { emby.cancel(); self.emby = nil })
            } else if let server {
                MacServerLogin(server: server, deviceID: deviceID, connect: connect)
                    .environment(\.macSignInBack, { self.server = nil })
            } else {
                addressForm
            }
        }
        .onDisappear { emby?.cancel() }
    }

    private var addressForm: some View {
        @Bindable var picker = picker
        let hasResults = !picker.discoveredServers.isEmpty
        return MacProviderSheet(title: Text(verbatim: kind.displayName), height: hasResults ? 248 : 174,
                                width: 504, provider: kind) {
            HStack {
                if picker.phase == .scanning {
                    ProgressView("Looking on your local network…").controlSize(.small)
                    Button("Stop") {
                        picker.stopScan()
                        searched = false
                    }
                } else {
                    Button(searched || hasResults ? "Scan Again" : "Find Nearby Servers",
                           systemImage: "network", action: startDiscovery)
                    .keyboardShortcut("r")
                    .accessibilityIdentifier("add-server-scan")
                    .disabled(OfflineMode.shared.isEnabled)
                }
                if kind == .emby {
                    Button("Sign in with Emby Connect", systemImage: "link") {
                        picker.stopScan()
                        let model = EmbyConnectModel(service: .init(deviceID: deviceID), onAuthenticated: connect)
                        emby = model
                        model.start()
                    }
                }
            }
            .controlSize(.regular)
            .disabled(validating)
            if searched && picker.phase == .idle && !hasResults {
                Text("No nearby servers found.").foregroundStyle(.secondary)
            }
            ForEach(picker.discoveredServers) { result in
                MacDiscoveredServer(name: result.name, address: result.baseURL) {
                    picker.manualURLText = result.baseURL.absoluteString
                    validating = true
                }.disabled(validating)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Server address").font(.headline).accessibilityHidden(true)
                TextField("Server address", text: $picker.manualURLText, prompt: Text(verbatim: "https://media.local"))
                    .autocorrectionDisabled().disabled(validating)
                    .focused($addressFocused)
                    .onSubmit { if picker.canSubmitManualURL { validating = true } }
                    .accessibilityIdentifier("add-server-address")
                if case .error(let message) = picker.phase {
                    MacSetupIssue(message: Text(message))
                } else {
                    Text("Use a hostname, IP address, or full URL.").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        } actions: {
            if validating { ProgressView().controlSize(.small).accessibilityLabel("Connecting…") }
            Button("Continue") { validating = true }.macProviderPrimary()
                .disabled(!picker.canSubmitManualURL || validating)
        }
        .defaultFocus($addressFocused, true)
        .onAppear(perform: startDiscovery)
        .onDisappear { picker.stopScan() }
        .task(id: validating) {
            guard validating else { return }
            let result = await picker.submitManualURL()
            guard !Task.isCancelled else { return }
            validating = false
            server = result
            if result == nil { addressFocused = true }
        }
    }

    private func startDiscovery() {
        guard !OfflineMode.shared.isEnabled, !validating else { return }
        searched = true
        picker.startScan()
    }
}

private struct MacDiscoveredServer: View {
    let name: String
    let address: URL?
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack {
                Image(systemName: "server.rack").font(.title2).accessibilityHidden(true)
                VStack(alignment: .leading) {
                    Text(verbatim: name).font(.headline)
                    if let address {
                        Text(verbatim: address.formatted(.url.scheme(.never).port(.always).path(.always)))
                            .foregroundStyle(.secondary).font(.subheadline)
                    }
                }
                Spacer()
                Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
            }.padding(6).contentShape(.rect)
        }
        .buttonStyle(MacCardButtonStyle())
        .controlSize(.regular)
    }
}

struct MacEmbyConnect: View {
    let model: EmbyConnectModel

    var body: some View {
        switch model.phase {
        case .waiting(let code):
            MacAccountPairing(code: code, url: EmbyConnectService.approvalURL, countdown: nil, method: .emby)
        case .servers(let servers) where !servers.isEmpty:
            MacProviderSheet(title: Text("Choose a server"), height: 210, provider: .emby) {
                ForEach(servers) { server in
                    MacDiscoveredServer(name: server.name, address: server.address) { model.select(server.id) }
                }
            } actions: {}
        default:
            MacProviderSheet(title: Text("Link your Emby account"), provider: .emby) {
                switch model.phase {
                case .failed(let message): MacSetupIssue(message: Text(message))
                case .servers: Text("No servers are linked to this Emby Connect account.")
                default: ProgressView("Connecting…")
                }
            } actions: {
                switch model.phase {
                case .failed, .servers:
                    Button("Try Again", action: model.retry).macProviderPrimary()
                default: EmptyView()
                }
            }
        }
    }
}

struct MacServerLogin: View {
    @Environment(MacSession.self) private var session: MacSession?
    let server: MediaServer
    let deviceID: String
    let connect: (UserSession) throws -> Void
    @State private var password: PasswordSignInViewModel?
    @State private var quick: QuickConnectViewModel?
    @State private var silo: SiloAuthViewModel?

    var body: some View {
        VStack(spacing: 0) {
            if let silo {
                MacSiloForm(model: silo)
            } else if let quick {
                MacQuickConnect(model: quick, showPassword: showPassword)
            } else if let password {
                MacPasswordForm(server: server, model: password, showQuickConnect: showQuickConnect)
            } else { ProgressView() }
        }
        .onAppear {
            if server.provider == .silo {
                silo = SiloAuthViewModel(server: server, deviceID: deviceID, onAuthenticated: connect)
                silo?.start()
            } else if server.provider == .jellyfin { showQuickConnect() }
            else { showPassword() }
        }
        .onDisappear { password?.cancel(); quick?.cancel(); silo?.cancel() }
    }

    private func showQuickConnect() {
        password?.cancel()
        password = nil
        quick = QuickConnectViewModel(service: .init(server: server, deviceID: deviceID), onAuthenticated: connect)
        quick?.start()
    }

    private func showPassword() {
        quick?.cancel()
        quick = nil
        password = PasswordSignInViewModel(
            service: .init(server: server, deviceID: deviceID),
            onEmbySetup: { [weak session] user, password in
                guard let session, session.needsSetup else { return }
                session.viewer?.discovery?.seer.prepareEmbySignIn(user, password: password, accounts: session.accounts)
            },
            onAuthenticated: connect
        )
    }
}

struct MacQuickConnect: View {
    let model: QuickConnectViewModel
    let showPassword: () -> Void

    var body: some View {
        MacProviderSheet(title: Text("Quick Connect"), height: 80, provider: .jellyfin) {
            switch model.phase {
            case .awaitingApproval(let code, let expiresAt):
                MacPairingCode(code: code, countdown: (expiresAt, model.codeLifetime))
                    .accessibilityHint("Enter this code in Jellyfin’s Quick Connect.")
            case .error(let message): MacSetupIssue(message: Text(message))
            default: ProgressView()
            }
        } actions: {
            Button("Use Password", action: showPassword)
            if case .error = model.phase {
                Button("Try Again", action: model.retry).macProviderPrimary()
            }
        }
    }
}

extension EnvironmentValues {
    @Entry var macSignInBack: (@MainActor () -> Void)?
}

struct MacSetupIssue: View {
    let message: Text
    @Environment(\.themePalette) private var palette

    var body: some View {
        Label { message } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .foregroundStyle(palette.errorText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct MacProviderSheet<Content: View, Actions: View>: View {
    let title: Text
    var height: CGFloat = 128
    var width: CGFloat = 460
    var groupedForm = false
    var provider: ProviderKind?
    var onCancel: (() -> Void)?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions
    @Environment(\.dismiss) private var dismiss
    @Environment(\.macSignInBack) private var back
    @Environment(\.themePalette) private var palette

    var body: some View {
        let cancel = Button("Cancel", role: .cancel) {
            if let onCancel { onCancel() } else { dismiss() }
        }
        .buttonStyle(.bordered)
        .keyboardShortcut(.cancelAction)
        .accessibilityIdentifier("provider-cancel")

        VStack(spacing: 16) {
            HStack(spacing: 12) {
                if let provider { MacProviderMark(kind: provider).accessibilityHidden(true) }
                title.font(.title.bold()).multilineTextAlignment(.center)
                    .lineLimit(2).help(title).accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, back == nil ? 0 : MacPageLayout.headerHeight)
            if groupedForm {
                Form { content }
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .frame(height: height)
            } else {
                ScrollView {
                    VStack(spacing: 12) { content }
                        .padding(6)
                        .frame(maxWidth: .infinity, minHeight: height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .textFieldStyle(.roundedBorder)
                .frame(height: height)
            }
            if back == nil || Actions.self != EmptyView.self {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        if back == nil { cancel }
                        actions
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack {
                        if back == nil { cancel }
                        actions
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .macPageControl()
            }
        }
        .controlSize(.regular)
        .tint(palette.accent)
        .padding(24)
        .frame(width: width)
        .overlay(alignment: .topLeading) {
            if let back {
                MacSheetNavigationButton(back: true, action: onCancel ?? back)
                    .padding(16)
                    .accessibilityIdentifier("provider-cancel")
            }
        }
        .macSheetSurface()
    }
}

private struct MacProviderPrimary: ViewModifier {
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content.buttonStyle(.borderedProminent)
            .tint(palette.accent)
            .macPageControl()
    }
}

extension View {
    func macProviderPrimary(defaultAction: Bool = true) -> some View {
        modifier(MacProviderPrimary())
            .keyboardShortcut(defaultAction ? .defaultAction : nil)
    }
}

struct MacPlexLink: View {
    let plex: PlexAuthViewModel

    var body: some View {
        let title = Text(verbatim: ProviderKind.plex.displayName)
        switch plex.phase {
        case .awaitingLink(let code, let url, let expiresAt):
            MacAccountPairing(code: code, url: url, countdown: (expiresAt, plex.codeLifetime), method: .plex)
                .id(expiresAt)
        case .selectingServer(let servers):
            MacPlexServers(servers: servers, submit: plex.selectServers)
        case .error(let message):
            MacProviderSheet(title: Text("Unable to link Plex"), provider: .plex) {
                MacSetupIssue(message: Text(message))
            } actions: {
                Button("Try Again", action: plex.retry).macProviderPrimary()
            }
        case .loadingServers:
            MacProviderSheet(title: title, provider: .plex) { ProgressView("Finding your Plex servers…") } actions: {}
        case .idle, .requesting:
            MacProviderSheet(title: title, provider: .plex) { ProgressView("Requesting a code…") } actions: {}
        }
    }
}

struct MacAccountPairing: View {
    enum Method {
        case plex
        case emby
        case silo(address: URL?, match: String)

        var provider: ProviderKind {
            switch self {
            case .plex: .plex
            case .emby: .emby
            case .silo: .silo
            }
        }

        var address: String? {
            switch self {
            case .plex: "plex.tv/link"
            case .emby: "emby.media/pin"
            case .silo(let url, _): url?.formatted(.url.scheme(.never).port(.always).path(.always))
            }
        }

        var title: LocalizedStringResource {
            switch self {
            case .plex: "Link your Plex account"
            case .emby: "Link your Emby account"
            case .silo: "Link your Silo account"
            }
        }

        var action: LocalizedStringResource {
            switch self {
            case .plex: "Sign in with Plex"
            case .emby: "Open Emby Connect"
            case .silo: "Sign in with Silo"
            }
        }
    }

    let code: String
    let url: URL
    let countdown: (expiresAt: Date, lifetime: TimeInterval)?
    let method: Method
    @Environment(\.openURL) private var openURL
    @State private var browserFailed = false

    var body: some View {
        MacProviderSheet(title: Text(method.title), height: browserFailed ? 264 : 220,
                         width: 552, provider: method.provider) {
            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 12) {
                    if method.provider != .silo {
                        Text("Scan with your phone").font(.headline)
                    }
                    QRCodeView(url.absoluteString)
                        .frame(width: 144, height: 144)
                        .padding(12)
                        .background(.white, in: .rect(cornerRadius: 14))
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Scan with your phone")
                VStack(spacing: 12) {
                    if method.provider != .silo {
                        Text(method.provider == .emby ? "Enter this code at" : "Or enter a code at").font(.headline)
                    }
                    VStack(spacing: 16) {
                        if let address = method.address {
                            Text(verbatim: address)
                                .font(method.provider == .silo ? .headline : .title2.bold())
                                .multilineTextAlignment(.center)
                                .textSelection(.enabled)
                        } else {
                            Text("Sign-in code").font(.headline)
                        }
                        MacPairingCode(code: code, countdown: countdown)
                    }
                    .frame(minHeight: 168)
                }.frame(maxWidth: .infinity)
            }
            if case .silo(_, let match) = method, !match.isEmpty {
                Text("Before approving, check that Silo shows \(Text(verbatim: match).bold()).")
                    .multilineTextAlignment(.center)
            }
            if browserFailed {
                MacSetupIssue(message: Text("Couldn’t open the browser. Scan the code with your phone."))
            }
        } actions: {
            Button {
                openURL(url) { browserFailed = !$0 }
            } label: { Label { Text(method.action) } icon: { Image(systemName: "safari") } }
            .macProviderPrimary()
            .accessibilityIdentifier("provider-open-browser")
        }
    }
}

private struct MacPairingCode: View {
    let code: String
    let countdown: (expiresAt: Date, lifetime: TimeInterval)?
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                Text(verbatim: code)
                    .font(.largeTitle.bold().monospaced())
                    .tracking(5).lineLimit(1).minimumScaleFactor(0.6)
                    .textSelection(.enabled).speechSpellsOutCharacters()
                    .accessibilityIdentifier("provider-pairing-code")
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(palette.fillSubtle, in: CardGeometry.content)
                if let countdown {
                    LinkCodeExpiryCountdown(expiresAt: countdown.expiresAt, lifetime: countdown.lifetime,
                                            size: 44, showsMinutes: true, tint: palette.secondaryText)
                }
            }
            if countdown == nil {
                Text("Waiting for approval…").foregroundStyle(palette.secondaryText)
            }
        }
        .multilineTextAlignment(.center)
    }
}

struct MacPlexServers: View {
    let servers: [PlexServerCandidate]
    let submit: ([PlexServerCandidate]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    @State private var confirming = false

    var body: some View {
        MacProviderSheet(title: Text("Choose your servers"), height: min(240, CGFloat(servers.count) * 56 + 12),
                         provider: .plex, onCancel: { confirming = true }) {
            ForEach(servers) { server in
                Toggle(isOn: Binding(
                    get: { selected.contains(server.id) },
                    set: { if $0 { selected.insert(server.id) } else { selected.remove(server.id) } }
                )) {
                    HStack {
                        Text(verbatim: server.name).font(.headline)
                        Spacer()
                        Text(server.isOwned ? "Owned" : "Shared").foregroundStyle(.secondary)
                    }.contentShape(.rect)
                }
                .toggleStyle(.checkbox)
                .padding(12)
                .background(.primary.opacity(0.055), in: CardGeometry.card)
            }
        } actions: {
            Button("Continue") { submit(servers.filter { selected.contains($0.id) }) }
                .macProviderPrimary().disabled(selected.isEmpty)
        }
        .interactiveDismissDisabled()
        .confirmationDialog("Start over?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Start Over", role: .destructive) { dismiss() }
            Button("Keep Going", role: .cancel) {}
        } message: {
            Text("You'll go back to the start and no server will be added.")
        }
    }
}

private struct MacPlaylistForm: View {
    @Bindable var model: IPTVAuthViewModel
    @State private var importing = false
    @State private var fileError = false

    var body: some View {
        MacProviderSheet(title: Text(verbatim: ProviderKind.iptv.displayName), height: 260, width: 504, provider: .iptv) {
            if model.isConnecting {
                ProgressView { Text(model.progressMessage) }
            } else {
                fields
            }
        } actions: {
            if !model.isConnecting {
                Button("Connect", action: model.connect).macProviderPrimary().disabled(!model.canConnect)
            }
        }
    }

    @ViewBuilder private var fields: some View {
        Form {
            Picker("Source", selection: $model.mode) {
                Text("Playlist URL").tag(IPTVCredential.Mode.playlist)
                Text("Xtream").tag(IPTVCredential.Mode.xtream)
                Text("File").tag(IPTVCredential.Mode.file)
            }.pickerStyle(.segmented)
            TextField("Name", text: $model.name)
            if model.mode == .file {
                Button("Choose Playlist…") { importing = true }
                    .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                        do { model.playlistFileURL = try result.get(); fileError = false }
                        catch { fileError = true }
                    }
                if fileError { MacSetupIssue(message: Text("Couldn’t open the playlist.")) }
                if let file = model.playlistFileURL { Text(verbatim: file.lastPathComponent) }
            } else {
                SecureField("Source URL", text: $model.address)
            }
            if model.mode == .playlist {
                Picker("Authentication", selection: $model.authentication) {
                    ForEach(IPTVAuthViewModel.Authentication.allCases) { Text($0.title).tag($0) }
                }
            }
            if model.mode == .xtream || (model.mode == .playlist && model.authentication == .basic) {
                TextField("Username", text: $model.username)
                SecureField("Password", text: $model.password)
            } else if model.mode == .playlist && model.authentication != .none {
                SecureField("Token", text: $model.token)
            }
            SecureField("Guide URL", text: $model.guideAddress, prompt: Text("Optional"))
        }
        .formStyle(.columns)
        .autocorrectionDisabled()
        if let issue = model.issue { MacSetupIssue(message: Text(issue)) }
    }
}

struct MacPasswordForm: View {
    let server: MediaServer
    @Bindable var model: PasswordSignInViewModel
    let showQuickConnect: () -> Void
    @FocusState private var field: Field?

    private enum Field { case username, password }

    var body: some View {
        MacProviderSheet(title: Text(verbatim: server.name), height: 162, width: 504, provider: server.provider) {
            Text(verbatim: server.baseURL.formatted(.url.scheme(.never).port(.always).path(.always)))
                .foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
            Form {
                TextField("Username", text: $model.username)
                    .autocorrectionDisabled().textContentType(.username)
                    .focused($field, equals: .username)
                    .onSubmit { field = .password }
                    .accessibilityIdentifier("provider-username")
                SecureField("Password", text: $model.password)
                    .textContentType(.password)
                    .focused($field, equals: .password)
                    .onSubmit(model.submit)
                    .accessibilityIdentifier("provider-password")
            }
            .formStyle(.columns)
            .disabled(model.phase == .submitting)
            if case .error(let message) = model.phase { MacSetupIssue(message: Text(message)) }
        } actions: {
            if server.provider == .jellyfin { Button("Quick Connect", action: showQuickConnect) }
            if model.phase == .submitting { ProgressView().controlSize(.small).accessibilityLabel("Signing in…") }
            Button("Sign In", action: model.submit)
                .macProviderPrimary(defaultAction: field != .username)
                .disabled(!model.canSubmit)
        }
        .defaultFocus($field, model.username.isEmpty ? .username : .password)
        .onChange(of: model.phase) { _, phase in
            if case .error = phase { field = .password }
        }
    }
}

struct MacSiloForm: View {
    let model: SiloAuthViewModel
    @State private var pin = ""

    var body: some View {
        let title = Text(verbatim: ProviderKind.silo.displayName)
        switch model.phase {
        case .pairing(let code, let match, let url, let expiresAt):
            MacAccountPairing(code: code, url: url, countdown: (expiresAt, model.codeLifetime),
                              method: .silo(address: model.verificationURL, match: match))
                .id(expiresAt)
        case .profiles(let profiles):
            MacProviderSheet(title: Text("Choose a profile"), height: min(256, CGFloat(profiles.count) * 84), provider: .silo) {
                ForEach(profiles) { profile in
                    Button { model.select(profile) } label: {
                        HStack(spacing: 12) {
                            MacServerPortrait(name: profile.name, url: model.portraitURL(for: profile),
                                              source: .init(accountID: profile.id))
                            Text(verbatim: profile.name).font(.headline)
                            Spacer()
                            if profile.has_pin { Image(systemName: "lock.fill").foregroundStyle(.secondary) }
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                        }.padding(6).contentShape(.rect)
                    }
                    .buttonStyle(MacCardButtonStyle())
                    .accessibilityValue(Text("Locked"), isEnabled: profile.has_pin)
                }
            } actions: {}
        case .pin(let profile):
            MacProviderSheet(title: Text(verbatim: profile.name), height: 194, provider: .silo) {
                MacServerPortrait(name: profile.name, url: model.portraitURL(for: profile),
                                  source: .init(accountID: profile.id), size: 64)
                MacPINField("PIN", pin: $pin, variableLength: true).disabled(model.checkingPIN)
                if let error = model.pinError { MacSetupIssue(message: Text(error)) }
            } actions: {
                Button("Unlock") {
                    model.submitPIN(pin, for: profile)
                    pin = ""
                }
                .macProviderPrimary()
                .disabled(model.checkingPIN || pin.isEmpty)
            }
            .environment(\.macSignInBack, {
                pin = ""
                model.chooseAnotherProfile()
            })
        case .error(let message):
            MacProviderSheet(title: title, provider: .silo) { MacSetupIssue(message: Text(message)) } actions: {
                Button("Try Again", action: model.retry).macProviderPrimary()
            }
        case .expired:
            MacProviderSheet(title: title) {
                Text("The pairing code expired.")
            } actions: {
                Button("Try Again", action: model.retry).macProviderPrimary()
            }
        default:
            MacProviderSheet(title: title) { ProgressView { Text(model.operation.message) } } actions: {}
        }
    }
}
#endif
