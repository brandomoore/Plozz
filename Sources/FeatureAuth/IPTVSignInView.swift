import CoreModels
import CoreUI
import FeatureAuthCore
import SwiftUI
import UniformTypeIdentifiers

public struct IPTVSignInView: View {
    @State private var model: IPTVAuthViewModel
    @State private var showsAdvanced: Bool
    @Environment(\.themePalette) private var palette
    private let onCancel: () -> Void
    private let showsCancelButton: Bool

    public init(
        deviceID: String, address: String = "", name: String = "", guideAddress: String = "",
        guideURLs: [URL] = [], reconnecting: UserSession? = nil, initialMode: IPTVCredential.Mode = .playlist,
        showsCancelButton: Bool = true,
        onAuthenticated: @escaping (UserSession) throws -> Void, onCancel: @escaping () -> Void
    ) {
        let model = IPTVAuthViewModel(
            deviceID: deviceID, address: address, name: name, guideAddress: guideAddress,
            guideURLs: guideURLs, reconnecting: reconnecting, initialMode: initialMode,
            onAuthenticated: onAuthenticated
        )
        _model = State(initialValue: model)
        _showsAdvanced = State(initialValue: model.hasAdvancedConfiguration)
        self.onCancel = onCancel
        self.showsCancelButton = showsCancelButton
    }

    public init(model: IPTVAuthViewModel, showsCancelButton: Bool = true, onCancel: @escaping () -> Void) {
        _model = State(initialValue: model)
        _showsAdvanced = State(initialValue: model.hasAdvancedConfiguration)
        self.onCancel = onCancel
        self.showsCancelButton = showsCancelButton
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if model.isConnecting {
                    OnboardingHeader(Text("Preparing your library"))
                    IPTVConnectionProgress(model: model)
                } else {
                    IPTVConnectionFields(model: model, showsAdvanced: $showsAdvanced)
                    IPTVConnectionStatus(model: model)
                }
                if showsCancelButton {
                    Button(role: .cancel) {
                        model.cancel()
                        onCancel()
                    } label: {
                        Text("Cancel").frame(maxWidth: .infinity).plozzPageActionLabel()
                    }
                    .plozzPageActionButton(role: .secondary)
                    .accessibilityIdentifier("iptv-cancel")
                }
            }
            #if os(iOS)
            .controlSize(.large)
            .frame(maxWidth: 640)
            .padding(20)
            #else
            .frame(maxWidth: 840)
            .padding(32)
            #endif
            .frame(maxWidth: .infinity)
        }
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .background { SettingsPageBackground() }
        .settingsSignInFields()
        #if os(iOS)
        .tint(palette.primaryText)
        #endif
        #if canImport(UIKit)
        .keepsDisplayAwake(while: model.isConnecting)
        #endif
        .navigationTitle("IPTV")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        #else
        .onExitCommand { model.cancel(); onCancel() }
        #endif
        .onDisappear { model.cancel() }
    }
}

private struct IPTVConnectionFields: View {
    @Bindable var model: IPTVAuthViewModel
    @Binding var showsAdvanced: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Picker("Connection type", selection: Binding(
                get: { model.mode == .xtream ? IPTVCredential.Mode.xtream : .playlist },
                set: { model.mode = $0 == .playlist && model.playlistFileURL != nil ? .file : $0 }
            )) {
                Text("Playlist").tag(IPTVCredential.Mode.playlist)
                Text("Xtream").tag(IPTVCredential.Mode.xtream)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("iptv-connection-type")

            SettingsSectionGroup {
                if model.mode == .xtream {
                    IPTVAddressField(title: "Server address", value: $model.address)
                } else {
                    #if os(iOS)
                    IPTVPlaylistInput(model: model)
                    #else
                    if model.mode == .file {
                        Text("Import this playlist file on an iPhone or iPad.")
                    } else {
                        IPTVAddressField(title: "Playlist URL", value: $model.address)
                    }
                    #endif
                }
                TextField("Name (optional)", text: $model.name)
                if model.mode == .xtream {
                    IPTVLoginFields(username: $model.username, password: $model.password)
                }
                IPTVAddressField(title: "EPG URL (optional)", value: $model.guideAddress)
                Button {
                    showsAdvanced.toggle()
                } label: {
                    HStack {
                        Text("Advanced options")
                        Spacer()
                        Image(systemName: showsAdvanced ? "chevron.up" : "chevron.down")
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(SettingsFormButtonStyle())
                .accessibilityIdentifier("iptv-advanced-options")
                .accessibilityValue(showsAdvanced
                    ? Text("Expanded", comment: "Accessibility state of an expanded section of a form.")
                    : Text("Collapsed", comment: "Accessibility state of a collapsed section of a form."))
            }
            if showsAdvanced {
                if model.mode == .playlist {
                    IPTVPlaylistAuthenticationFields(model: model)
                }
                IPTVAdvancedFields(model: model)
            }
            if model.usesHTTP {
                Text("HTTP is unencrypted. Use HTTPS when available.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.body)
        .onChange(of: model.mode) { _, _ in
            if model.hasAdvancedConfiguration { showsAdvanced = true }
        }
    }
}

private struct IPTVPlaylistAuthenticationFields: View {
    @Bindable var model: IPTVAuthViewModel

    var body: some View {
        SettingsSectionGroup("Authentication") {
            Menu {
                Picker("Authentication", selection: $model.authentication) {
                    ForEach(IPTVAuthViewModel.Authentication.allCases) { method in
                        Text(method.title).tag(method)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack {
                    Text(model.authentication.title)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(SettingsFormButtonStyle())
            .accessibilityLabel("Authentication")
            .accessibilityValue(Text(model.authentication.title))
            .accessibilityIdentifier("iptv-authentication")
            if model.authentication == .basic {
                IPTVLoginFields(username: $model.username, password: $model.password)
            } else if model.authentication == .bearer {
                SecureField("Bearer token", text: $model.token)
                    .textContentType(.password)
            }
        }
    }
}

#if os(iOS)
private struct IPTVPlaylistInput: View {
    @Bindable var model: IPTVAuthViewModel
    @State private var showsFilePicker = false
    @State private var fileSelectionFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let file = model.playlistFileURL {
                    Label { Text(verbatim: file.lastPathComponent) } icon: { Image(systemName: "doc") }
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if model.mode == .playlist {
                    IPTVAddressField(title: "Playlist URL", value: $model.address)
                } else {
                    Text("Playlist file").frame(maxWidth: .infinity, alignment: .leading)
                }
                Button { showsFilePicker = true } label: {
                    Label("Choose playlist file", systemImage: "folder")
                        .labelStyle(.iconOnly)
                        .settingsControlTarget()
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("iptv-choose-file")
            }
            if model.mode == .file {
                Button("Use URL instead") {
                    model.playlistFileURL = nil
                    model.mode = .playlist
                }
                Text("Imported files stay on this device. Import a replacement to update the catalogue.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .fileImporter(
            isPresented: $showsFilePicker,
            allowedContentTypes: [.data], allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                model.playlistFileURL = url
                model.mode = .file
            case .failure(let error):
                fileSelectionFailed = (error as? CocoaError)?.code != .userCancelled
            }
        }
        .alert("The playlist file couldn't be opened", isPresented: $fileSelectionFailed) {
            Button("OK", role: .cancel) {}
        }
    }
}
#endif

private struct IPTVLoginFields: View {
    @Binding var username: String
    @Binding var password: String
    var body: some View {
        TextField("Username", text: $username)
            .textContentType(.username)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        SecureField("Password", text: $password)
            .textContentType(.password)
    }
}

private struct IPTVAddressField: View {
    let title: LocalizedStringResource
    @Binding var value: String
    var body: some View {
        TextField(text: $value, prompt: Text(title)) { Text(title) }
            .accessibilityLabel(Text(title))
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            #if os(iOS)
            .keyboardType(.URL)
            #endif
    }
}

private struct IPTVAdvancedFields: View {
    @Bindable var model: IPTVAuthViewModel
    #if os(tvOS)
    @FocusState private var focusedGuideAction: GuideAction?

    private enum GuideAction: Hashable {
        case moveUp(UUID), moveDown(UUID)
    }
    #endif

    var body: some View {
        if model.mode != .file {
            SettingsSectionGroup("Alternate server addresses") {
                ForEach($model.alternateAddresses) { $alternate in
                    IPTVAddressField(title: "Alternate server URL", value: $alternate.address)
                    Button(role: .destructive) { [id = alternate.id] in
                        model.alternateAddresses.removeAll { $0.id == id }
                    } label: {
                        Text("Remove server address").frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(SettingsFormButtonStyle())
                }
                Button(action: model.addAlternateAddress) {
                    Label("Add server address", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(SettingsFormButtonStyle())
                .disabled(model.alternateAddresses.count >= IPTVCredential.maximumAlternateAddresses)
            } footer: {
                Text("Plozz prefers the address that responds quickest and tries another if it can’t connect.")
            }
        }
        SettingsSectionGroup("Program guides") {
            ForEach($model.additionalGuides) { $guide in
                let id = guide.id
                let index = model.additionalGuides.firstIndex(where: { $0.id == id }) ?? 0
                IPTVAddressField(title: "Additional guide URL", value: $guide.address)
                if model.additionalGuides.count > 1 {
                    HStack(spacing: 12) {
                        Button {
                            moveAdditionalGuide(id, by: -1)
                        } label: {
                            Label("Move up", systemImage: "arrow.up").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(SettingsFormButtonStyle())
                        .disabled(index == 0)
                        .opacity(index == 0 ? 0.45 : 1)
                        #if os(tvOS)
                        .focused($focusedGuideAction, equals: .moveUp(id))
                        #endif
                        .accessibilityIdentifier("iptv-move-guide-up-\(index)")
                        .accessibilityLabel(Text("Move guide \(index + 1) up"))

                        Button {
                            moveAdditionalGuide(id, by: 1)
                        } label: {
                            Label("Move down", systemImage: "arrow.down").frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(SettingsFormButtonStyle())
                        .disabled(index == model.additionalGuides.count - 1)
                        .opacity(index == model.additionalGuides.count - 1 ? 0.45 : 1)
                        #if os(tvOS)
                        .focused($focusedGuideAction, equals: .moveDown(id))
                        #endif
                        .accessibilityIdentifier("iptv-move-guide-down-\(index)")
                        .accessibilityLabel(Text("Move guide \(index + 1) down"))
                    }
                }
                Button(role: .destructive) { [id = guide.id] in
                    model.additionalGuides.removeAll { $0.id == id }
                } label: {
                    Text("Remove guide").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(SettingsFormButtonStyle())
            }
            Button(action: model.addGuide) {
                Label("Add guide", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(SettingsFormButtonStyle())
            .disabled(model.additionalGuides.count >= 31)
        }
        if model.mode != .file {
            SettingsSectionGroup("Playlist and stream headers") {
                IPTVHeaderFields(headers: $model.headers, add: model.addHeader)
            }
        }
        SettingsSectionGroup("Guide request headers") {
            IPTVHeaderFields(headers: $model.guideHeaders, add: model.addGuideHeader)
        } footer: {
            Text("These headers apply only to the server in the first guide URL. Leave them empty when the guide uses your playlist credentials.")
        }
    }

    private func moveAdditionalGuide(_ id: UUID, by offset: Int) {
        guard let index = model.additionalGuides.firstIndex(where: { $0.id == id }),
              model.additionalGuides.indices.contains(index + offset) else { return }
        let target = index + offset
        model.additionalGuides.swapAt(index, target)
        #if os(tvOS)
        if offset < 0 {
            focusedGuideAction = target == 0 ? .moveDown(id) : .moveUp(id)
        } else {
            focusedGuideAction = target == model.additionalGuides.count - 1 ? .moveUp(id) : .moveDown(id)
        }
        #endif
    }
}

private struct IPTVHeaderFields: View {
    @Binding var headers: [IPTVAuthViewModel.Header]
    let add: () -> Void
    var body: some View {
        ForEach($headers) { $header in
            VStack(alignment: .leading, spacing: 12) {
                TextField("Header name", text: $header.name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Header value", text: $header.value)
                Button(role: .destructive) { [id = header.id] in
                    headers.removeAll { $0.id == id }
                } label: {
                    Text("Remove header").frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(SettingsFormButtonStyle())
            }
        }
        Button(action: add) {
            Label("Add header", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(SettingsFormButtonStyle())
        .disabled(headers.count >= 32)
    }
}

private struct IPTVConnectionProgress: View {
    let model: IPTVAuthViewModel

    var body: some View {
        SetupProgressCard(
            title: model.progress.title,
            detail: model.progress.detail,
            symbol: model.progress.stage == .catalogCommit ? "square.and.arrow.down" : "text.badge.plus",
            count: model.progress.stage == .connecting ? nil : model.progress.entries,
            countLabel: model.progress.countLabel
        )
        .accessibilityIdentifier("iptv-import-progress")
    }
}

private struct IPTVConnectionStatus: View {
    let model: IPTVAuthViewModel
    @State private var showsDetails = false

    private var retry: (() -> Void)? {
        guard model.canConnect else { return nil }
        return { model.connect() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let issue = model.issue {
                Label(issue, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                if model.failureReport != nil {
                    Button("Details") { showsDetails = true }
                        .accessibilityIdentifier("iptv-failure-details")
                }
            }

            Button(action: model.connect) {
                Text("Connect").frame(maxWidth: .infinity).plozzPageActionLabel()
            }
            .plozzPageActionButton(role: .primary)
            .disabled(!model.canConnect)
            .accessibilityIdentifier("iptv-connect")
        }
        .plozzSheet(isPresented: $showsDetails) {
            if let report = model.failureReport {
                PlaybackDiagnosticDetailsSheet(
                    report: report, fallbackMessage: model.issue,
                    onRetry: retry
                )
            }
        }
    }
}
