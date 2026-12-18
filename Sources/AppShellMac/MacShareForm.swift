#if os(macOS)
import CoreModels
import FeatureShareOnboarding
import ShareRuntimeCore
import SwiftUI

struct MacShareForm: View {
    typealias Prepare = (MediaShareAccountConfigurationService) throws -> PreparedMediaShareAccount
    typealias Connect = (@escaping Prepare) throws -> Void

    let connectShare: Connect
    @State private var model: UnifiedAddShareModel
    @State private var saveError: LocalizedStringResource?
    @State private var approving = false

    init(model: UnifiedAddShareModel? = nil, connectShare: @escaping Connect) {
        _model = State(initialValue: model ?? UnifiedAddShareModel())
        self.connectShare = connectShare
    }

    private var title: Text {
        switch model.step {
        case .verifyTrust: Text("Verify Server")
        case .pickLocation: Text("Choose a Folder")
        default: Text("Add Share")
        }
    }

    var body: some View {
        MacProviderSheet(title: title, height: 276, groupedForm: true, provider: .mediaShare) {
            switch model.step {
            case .chooseDevice:
                MacShareDevices(model: model)
            case .connect:
                MacShareConnection(model: model)
                    .disabled(model.detecting)
            case .verifyTrust(let fingerprint):
                Section(model.selectedTransport == .sftp ? "SSH Host Key SHA-256" : "Certificate SHA-256") {
                    Text(verbatim: model.address).textSelection(.enabled)
                    Text(verbatim: fingerprint.map { String(format: "%02X", $0) }.joined(separator: ":"))
                        .font(.body.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Label("Approve only if the fingerprint matches your server. Changes require approval again.",
                          systemImage: "exclamationmark.shield")
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .pickLocation:
                MacShareLocations(model: model)
            case .comingSoon:
                Text("This protocol isn’t available yet.")
            }
        } actions: {
            if model.step != .connect && model.step != .chooseDevice {
                Button("Back") {
                    model.backToConnect()
                    model.rejectTrust()
                }
            }
            switch model.step {
            case .chooseDevice:
                Button("Enter Address", action: model.openManualConnect)
                Button("Rescan", systemImage: "arrow.clockwise", action: model.startScan)
                    .disabled(model.scanning)
            case .connect:
                Button("Find Servers", action: model.backToDevices)
                    .accessibilityIdentifier("share-discover")
                    .disabled(model.detecting)
                if model.detecting {
                    ProgressView().controlSize(.small).accessibilityLabel("Connecting…")
                } else {
                    Button("Connect", action: model.connect)
                        .macProviderPrimary()
                        .disabled(!model.canConnect || !hasDestination)
                }
            case .verifyTrust:
                if approving {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Approve & Continue") {
                        approving = true
                        model.approveTrust()
                    }
                    .macProviderPrimary(defaultAction: false)
                }
            case .pickLocation where model.showsCurrentFolder && model.locationLoad == .loaded:
                Button("Use This Folder", action: model.useCurrentFolder)
                    .macProviderPrimary()
            default:
                EmptyView()
            }
        }
        .onAppear {
            wireCompletion()
            model.openManualConnect()
        }
        .onChange(of: model.step) { approving = false }
        .onDisappear {
            model.openManualConnect()
            model.onSMBConfigured = { _ in }
            model.onWebDAVConfigured = { _ in }
            model.onMediaShareConfigured = { _ in }
        }
        .alert("Couldn’t save this share.", isPresented: Binding(
            get: { saveError != nil }, set: { if !$0 { saveError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            if let saveError { Text(saveError) }
        }
    }

    private var hasDestination: Bool {
        model.addressIssue == nil && (model.authMode != .token ||
            !model.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private func wireCompletion() {
        let save: (@escaping Prepare) -> Void = { [connectShare, failure = $saveError] prepare in
            do {
                try connectShare(prepare)
            } catch {
                failure.wrappedValue = (error as? MediaShareAccountConfigurationError)?.errorDescription
                    ?? (error as? AppError)?.userMessage ?? "Check the share settings and try again."
            }
        }
        model.onSMBConfigured = { draft in
            save {
                try $0.prepareSMB(
                    host: draft.host, port: draft.port, share: draft.share,
                    username: draft.username, password: draft.password, displayName: draft.displayName,
                    subpath: draft.subpath, libraryConfiguration: draft.libraryConfiguration
                )
            }
        }
        model.onWebDAVConfigured = { config in
            save {
                try $0.prepareWebDAV(
                    baseURL: config.baseURL, auth: config.auth, trustPin: config.trustPin,
                    displayName: config.displayName, libraryConfiguration: config.libraryConfiguration
                )
            }
        }
        model.onMediaShareConfigured = { result in
            save { service in
                switch result {
                case .nfs(let config):
                    try service.prepareNFS(
                        host: config.host, port: config.port, exportPath: config.exportPath,
                        subpath: config.subpath, displayName: config.displayName,
                        libraryConfiguration: config.libraryConfiguration
                    )
                case .sftp(let config):
                    try service.prepareSFTP(
                        host: config.host, port: config.port, path: config.path,
                        username: config.username, password: config.password, hostKeyPin: config.hostKeyPin,
                        displayName: config.displayName, libraryConfiguration: config.libraryConfiguration
                    )
                case .ftp(let config):
                    try service.prepareFTP(
                        baseURL: config.baseURL, auth: config.auth, trustPin: config.trustPin,
                        displayName: config.displayName, libraryConfiguration: config.libraryConfiguration
                    )
                }
            }
        }
    }
}

extension UnifiedAddShareModel {
    var addressIssue: LocalizedStringResource? {
        let input = address.trimmingCharacters(in: .whitespaces)
        guard !input.isEmpty else { return nil }
        let includesScheme = input.contains("://")
        // A bare WebDAV host would trigger automatic HTTP/HTTPS detection.
        if selectedTransport == .webDAV && !includesScheme && detectedWebDAVScheme == nil {
            return "Enter a WebDAV URL starting with https:// or http://."
        }
        guard let parts = URLComponents(string: includesScheme ? input : "//\(input)"),
              parts.host?.isEmpty == false, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil else {
            return "Enter a server address without credentials, a query or a fragment."
        }
        if includesScheme && MediaShareTransportKind(mediaShareScheme: parts.scheme) != selectedTransport {
            return "The URL doesn’t match the selected protocol."
        }
        return nil
    }
}

private struct MacShareDevices: View {
    let model: UnifiedAddShareModel

    var body: some View {
        Section("Nearby Servers") {
            if model.scanning {
                ProgressView("Searching…").controlSize(.small)
            } else if model.boxes.isEmpty {
                Text("No servers found.").foregroundStyle(.secondary)
            }
            ForEach(model.boxes) { box in
                Button {
                    model.openConnect(for: box)
                } label: {
                    Label {
                        VStack(alignment: .leading) {
                            Text(verbatim: box.displayName)
                            let protocols = box.doors.map { $0.transport.badgeLabel }.joined(separator: " · ")
                            Text(verbatim: "\(box.host) · \(protocols)").font(.callout).foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "externaldrive.connected.to.line.below.fill")
                    }
                }
            }
        }
    }
}

private struct MacShareConnection: View {
    @Bindable var model: UnifiedAddShareModel
    @FocusState private var addressFocused: Bool

    var body: some View {
        Section {
            Picker("Protocol", selection: Binding(
                get: { model.selectedTransport }, set: { model.applyTransport($0) }
            )) {
                ForEach(MediaShareTransportCatalog.preferenceOrder, id: \.self) { kind in
                    Text(verbatim: kind.badgeLabel).tag(kind)
                }
            }
            let webDAV = model.selectedTransport == .webDAV
            TextField(webDAV && model.detectedWebDAVScheme == nil ? "WebDAV URL" : "Address", text: $model.address,
                      prompt: Text(verbatim: webDAV ? "https://nas.local/media" : "nas.local"))
                .autocorrectionDisabled()
                .focused($addressFocused)
                .accessibilityIdentifier("share-address")
            TextField("Port", text: $model.portText)
            let ports = model.detectedPorts(for: model.selectedTransport)
            if model.isDiscoveredAddress && ports.count > 1 {
                Picker("Detected Ports", selection: $model.portText) {
                    ForEach(ports, id: \.self) { port in
                        Text(verbatim: String(port)).tag(String(port))
                    }
                    if !ports.contains(where: { String($0) == model.portText }) {
                        Text("Custom").tag(model.portText)
                    }
                }
            }
            if let scheme = model.detectedWebDAVScheme {
                LabeledContent("Connection") { Text(verbatim: scheme.uppercased()) }
            }
            if let issue = model.addressIssue {
                MacSetupIssue(message: Text(issue))
            }
        }
        .defaultFocus($addressFocused, true)
        if let descriptor = model.descriptor(model.selectedTransport), !descriptor.authModes.isEmpty {
            Section {
                if descriptor.authModes.contains(.token) {
                    Picker("Sign in", selection: $model.authMode) {
                        Text("Username & Password").tag(UnifiedAddShareModel.AuthMode.usernamePassword)
                        Text("Token").tag(UnifiedAddShareModel.AuthMode.token)
                    }
                }
                if model.authMode == .token {
                    SecureField("Token", text: $model.token)
                } else {
                    TextField("Username", text: $model.username,
                              prompt: descriptor.allowsBlankGuest ? Text("Blank for guest") : nil)
                        .autocorrectionDisabled().textContentType(.username)
                    SecureField("Password", text: $model.password)
                        .textContentType(.password)
                }
                if let warning = model.plaintextWarning {
                    Text(warning).foregroundStyle(.secondary)
                }
            }
        }
        if let error = model.connectError { MacSetupIssue(message: Text(error)) }
    }
}

private struct MacShareLocations: View {
    @Bindable var model: UnifiedAddShareModel

    var body: some View {
        Section("Library") {
            TextField("Name", text: $model.displayName, prompt: Text("Optional"))
            Picker("Content", selection: $model.libraryContentType) {
                ForEach(MediaShareLibraryConfiguration.ContentType.allCases, id: \.self) { type in
                    Text(title(for: type)).tag(type)
                }
            }
        }
        if model.showsCurrentFolder {
            Section("Folder") {
                Text(verbatim: model.currentPath).font(.body.monospaced()).textSelection(.enabled)
                if model.canNavigateUp {
                    Button("Up one level", systemImage: "arrow.up", action: model.navigateUp)
                }
            }
        } else if model.showsManualRootEntry && model.locationLoad != .loading && model.locationLoad != .idle {
            Section {
                if model.selectedTransport == .nfs {
                    TextField("Export path", text: $model.manualShare, prompt: Text(verbatim: "/volume1/Media"))
                } else {
                    TextField("Share path", text: $model.manualShare, prompt: Text(verbatim: "Share/Folder"))
                }
                HStack {
                    Button("Browse", action: model.browseManualLocation)
                    Button("Use This Path") {
                        if model.selectedTransport == .nfs {
                            model.chooseNFSManualExport()
                        } else {
                            model.chooseSMBShare(model.manualShare)
                        }
                    }
                }
                .disabled(model.manualShare.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        Section("Locations") {
            switch model.locationLoad {
            case .idle, .loading:
                ProgressView("Loading…")
            case .needsAuth, .badCredentials:
                Text("Go back and check your username and password.")
            case .unreachable:
                Text("Couldn’t connect. Check the address and network.")
                Button("Try Again", action: model.retryLocations)
            case .failed(let message):
                Text(message)
                Button("Try Again", action: model.retryLocations)
            case .loaded:
                if model.locations.isEmpty {
                    Text("No folders found.").foregroundStyle(.secondary)
                }
                ForEach(model.locations) { item in
                    Button(item.name, systemImage: model.showsCurrentFolder ? "folder" : "externaldrive") {
                        model.selectLocation(item)
                    }
                    .disabled(!item.isBrowsable)
                }
            }
        }
    }

    private func title(for type: MediaShareLibraryConfiguration.ContentType) -> LocalizedStringResource {
        switch type {
        case .automatic: "Mixed (Automatic)"
        case .movies: "Movies"
        case .tvShows: "TV Shows"
        case .anime: "Anime"
        case .personalVideos: "Personal Videos"
        }
    }
}
#endif
