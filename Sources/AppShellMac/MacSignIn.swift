#if os(macOS)
import CoreModels
import CoreNetworking
import FeatureAuthCore
import ProviderPlex
import ProviderSilo
import SwiftUI
import UniformTypeIdentifiers

struct MacSignIn: View {
    let deviceID: String
    let connect: (UserSession) throws -> Void
    let connectShare: MacShareForm.Connect
    @Environment(\.dismiss) private var dismiss
    @State private var kind: ProviderKind
    @State private var address = ""
    @State private var failure: LocalizedStringResource?
    @State private var password: PasswordSignInViewModel?
    @State private var plex: PlexAuthViewModel?
    @State private var quick: QuickConnectViewModel?
    @State private var silo: SiloAuthViewModel?
    @State private var subsonic: SubsonicAuthViewModel?
    @State private var iptv: IPTVAuthViewModel?

    init(
        deviceID: String,
        connect: @escaping (UserSession) throws -> Void,
        initialProvider: ProviderKind?,
        connectShare: @escaping MacShareForm.Connect
    ) {
        self.deviceID = deviceID
        self.connect = connect
        self.connectShare = connectShare
        _kind = State(initialValue: initialProvider ?? .jellyfin)
        _selected = State(initialValue: initialProvider != nil)
    }

    @State private var selected: Bool

    var body: some View {
        VStack(spacing: 20) {
            if !selected {
                Text("Connect Server").font(.title.bold())
                ScrollView {
                    MacProviderChoices { kind = $0; selected = true }
                }
                .frame(minHeight: 220, idealHeight: 366, maxHeight: 366)
            } else if kind == .mediaShare {
                MacShareForm(connectShare: connectShare)
            } else {
                Text(verbatim: kind.displayName).font(.title.bold())
                form
            }
            if !selected || kind != .mediaShare {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(32).frame(width: 460).controlSize(.large)
        .onChange(of: selected, initial: true) { _, selected in
            guard selected else { return }
            if kind == .plex || kind == .iptv { start() }
            #if DEBUG
            if kind == .subsonic {
                subsonic = SubsonicAuthViewModel(deviceID: deviceID, address: address, onAuthenticated: connect)
            }
            #endif
        }
        .onDisappear {
            plex?.cancel()
            password?.cancel()
            quick?.cancel()
            silo?.cancel()
            subsonic?.cancel()
            iptv?.cancel()
        }
    }

    @ViewBuilder private var form: some View {
            if let iptv {
                MacPlaylistForm(model: iptv)
            } else if let plex {
                switch plex.phase {
                case .awaitingLink(let code, let url, _):
                    Link("Sign in with Plex", destination: url)
                    Text("Or enter \(code) at plex.tv/link").textSelection(.enabled)
                case .selectingServer(let servers):
                    ScrollView {
                        ForEach(servers) { server in
                            Button(server.name) { plex.selectServer(server) }
                        }
                    }.frame(maxHeight: 220)
                case .error(let message): Text(message)
                default: ProgressView()
                }
            } else if let quick {
                switch quick.phase {
                case .awaitingApproval(let code, _):
                    Text("Enter this code in Quick Connect.")
                    Text(code).font(.largeTitle.monospacedDigit()).textSelection(.enabled)
                case .error(let message): Text(message)
                default: ProgressView()
                }
            } else if let password {
                MacPasswordForm(model: password)
            } else if let silo {
                MacSiloForm(model: silo)
            } else if let subsonic {
                @Bindable var model = subsonic
                TextField("Server URL", text: $model.address)
                TextField("Username", text: $model.username)
                SecureField(model.usesAPIKey ? "API Key" : "Password", text: $model.password)
                Toggle("Use API Key", isOn: $model.usesAPIKey)
                if let error = model.errorMessage { Text(error) }
                Button("Sign In", action: model.signIn).disabled(!model.canSubmit).keyboardShortcut(.defaultAction)
            } else {
                if kind != .plex && kind != .iptv {
                    TextField("Server URL", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { start() }
                }
                if let failure { Text(failure) }
                HStack {
                    if kind == .jellyfin { Button("Quick Connect") { start(useCode: true) } }
                    Button("Continue") { start() }.keyboardShortcut(.defaultAction)
                }
            }
    }

    private func start(useCode: Bool = false) {
        if kind == .iptv {
            iptv = IPTVAuthViewModel(deviceID: deviceID, onAuthenticated: connect)
            return
        }
        if kind == .plex {
            plex = PlexAuthViewModel(service: .init(deviceID: deviceID), onAuthenticated: connect)
            plex?.start()
            return
        }
        guard let url = ServerURLNormalizer.normalize(address, defaultPort: nil),
              ["https", "http"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            failure = "Enter a valid server URL."
            return
        }
        let server = MediaServer(id: "", name: kind.displayName, baseURL: url, provider: kind)
        if kind == .silo {
            silo = SiloAuthViewModel(server: server, deviceID: deviceID, onAuthenticated: connect)
            silo?.start()
        } else if useCode {
            quick = QuickConnectViewModel(service: .init(server: server, deviceID: deviceID), onAuthenticated: connect)
            quick?.start()
        } else {
            password = PasswordSignInViewModel(service: .init(server: server, deviceID: deviceID), onAuthenticated: connect)
        }
    }
}

private struct MacPlaylistForm: View {
    @Bindable var model: IPTVAuthViewModel
    @State private var importing = false
    @State private var fileError = false

    var body: some View {
        if model.isConnecting {
            ProgressView { Text(model.progressMessage) }
        } else {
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
                if fileError { Text("Couldn’t open the playlist.") }
                if let file = model.playlistFileURL { Text(file.lastPathComponent).lineLimit(1) }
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
            SecureField("Guide URL (optional)", text: $model.guideAddress)
            if let issue = model.issue { Text(issue) }
            Button("Connect", action: model.connect).keyboardShortcut(.defaultAction).disabled(!model.canConnect)
        }
    }
}

private struct MacPasswordForm: View {
    @Bindable var model: PasswordSignInViewModel

    var body: some View {
        TextField("Username", text: $model.username)
        SecureField("Password", text: $model.password)
        if case .error(let message) = model.phase { Text(message) }
        Button("Sign In", action: model.submit)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.canSubmit)
    }
}

private struct MacSiloForm: View {
    let model: SiloAuthViewModel
    @State private var pin = ""

    var body: some View {
        switch model.phase {
        case .pairing(let code, let match, let url, _):
            Link("Sign in with Silo", destination: url)
            Text(code).font(.largeTitle.monospacedDigit()).textSelection(.enabled)
            Text(match)
        case .profiles(let profiles):
            ForEach(profiles) { profile in
                Button(profile.name) { model.select(profile) }
            }
        case .pin(let profile):
            SecureField("PIN", text: $pin)
            if let error = model.pinError { Text(error) }
            Button("Continue") {
                model.submitPIN(pin, for: profile)
                pin = ""
            }.disabled(model.checkingPIN || pin.isEmpty)
        case .error(let message): Text(message)
        case .expired: Button("Try Again", action: model.retry)
        default: ProgressView { Text(model.operation.message) }
        }
    }
}
#endif
