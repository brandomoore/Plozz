#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureDiscoveryCore

public struct ServerPickerView: View {
    @State private var viewModel: ServerPickerViewModel
    @FocusState private var focusedControl: FocusTarget?
    private let provider: ProviderKind
    private let isPageReady: Bool
    private let onSelect: (MediaServer) -> Void
    private let onEmbyConnect: (() -> Void)?
    private let onBack: (() -> Void)?

    private enum FocusTarget: Hashable {
        case back
        case rescan
        case server(String)
        case manualField
        case connect
        case embyConnect
    }

    @MainActor
    public init(
        viewModel: ServerPickerViewModel? = nil,
        provider: ProviderKind = .jellyfin,
        isPageReady: Bool = true,
        onBack: (() -> Void)? = nil,
        onEmbyConnect: (() -> Void)? = nil,
        onSelect: @escaping (MediaServer) -> Void
    ) {
        let vm = viewModel ?? ServerPickerViewModel(provider: provider, store: DiscoveryOnlyServerStore())
        _viewModel = State(initialValue: vm)
        self.provider = provider
        self.isPageReady = isPageReady
        self.onBack = onBack
        self.onSelect = onSelect
        self.onEmbyConnect = onEmbyConnect
    }


    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                header
                if let onEmbyConnect {
                    Button("Sign in with Emby Connect", action: onEmbyConnect)
                        .focused($focusedControl, equals: .embyConnect)
                        .disabled(viewModel.phase == .validating)
                        .accessibilityIdentifier("emby-connect-sign-in")
                }
                if provider == .silo {
                    HStack(spacing: 18) {
                        ProviderBrandMark(provider: .silo, size: 60)
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Choose your Silo server").font(.title2.bold())
                            Text("Select a server below. You'll approve Plozz in your browser, then choose a profile.")
                                .font(.callout).plozzForeground(.secondary)
                        }
                    }
                }

                PickerPanel(title: "Servers", titleAccessory: { scanIndicator }) {
                    let discovered = viewModel.discoveredServers
                    Group {
                        if discovered.isEmpty {
                            emptyServersPlaceholder
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 8)
                                .padding(.horizontal, 12)
                        } else {
                            VStack(spacing: 16) {
                                ForEach(discovered, id: \.self) { server in
                                    serverRow(server)
                                }
                            }
                        }
                    }
                    .transaction { $0.animation = nil }
                }

                if viewModel.isOnTailscale {
                    PickerPanel {
                        tailscaleGuidance
                    }
                }

                PickerPanel(
                    title: "Enter address",
                    footer: manualEntryFooter
                ) {
                    VStack(alignment: .leading, spacing: 18) {
                        TextField("Server address", text: $viewModel.manualURLText)
                            .focused($focusedControl, equals: .manualField)
                            .textContentType(.URL)
                            .autocorrectionDisabled()
                            .disabled(viewModel.phase == .validating)
                            .onSubmit { Task { await connectManually() } }
                        Button {
                            Task { await connectManually() }
                        } label: {
                            if viewModel.phase == .validating {
                                ProgressView("Checking server…")
                            } else {
                                Text("Connect")
                            }
                        }
                            .disabled(!viewModel.canSubmitManualURL)
                            .focused($focusedControl, equals: .connect)
                    }
                }

                if case let .error(message) = viewModel.phase {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 32)
        }
        .scrollClipDisabled()
        .defaultFocus($focusedControl, preferredInitialFocus)
        .onExitCommand { onBack?() }
        .onAppear {
            let initialFocus = preferredInitialFocus
            focusedControl = initialFocus
            if isPageReady { viewModel.startScan() }
        }
        .onChange(of: isPageReady) { _, ready in
            if ready {
                viewModel.startScan()
            } else {
                viewModel.stopScan()
            }
        }
        .onDisappear { viewModel.stopScan() }
    }

    // MARK: - Header (in-bounds Back + Rescan)

    private var manualEntryFooter: LocalizedStringResource {
        if provider == .silo {
            return "Use the address you open Silo with in a browser. An IP address alone uses port 8090; include a different port or path if your server needs it."
        }
        return "Enter an IP address or full URL, e.g. 192.168.1.10 or \(provider == .emby ? "emby.example.com" : "jelly.example.com")"
    }

    private var header: some View {
        HStack {
            if let onBack {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.backward")
                }
                .buttonStyle(.bordered)
                .focused($focusedControl, equals: .back)
            }
            Spacer(minLength: 24)
            Button { viewModel.startScan() } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.phase == .validating)
            .focused($focusedControl, equals: .rescan)
        }
        .padding(.top, PlozzTheme.Spacing.large)
    }

    private var preferredInitialFocus: FocusTarget {
        onEmbyConnect != nil ? .embyConnect : (onBack == nil ? .rescan : .back)
    }

    @ViewBuilder
    private var scanIndicator: some View {
        if case .scanning = viewModel.phase { ProgressView() }
    }

    private var emptyServersPlaceholder: some View {
        Group {
            if case .scanning = viewModel.phase {
                Label("Searching for servers…", systemImage: "antenna.radiowaves.left.and.right")
                    .plozzForeground(.secondary)
            } else {
                Label("No servers found yet. Make sure your server is on and that Plozz is allowed Local Network access (tvOS Settings ▸ General ▸ Privacy), then rescan — or enter an address below.", systemImage: "magnifyingglass")
                    .plozzForeground(.secondary)
            }
        }
    }

    private var tailscaleGuidance: some View {
        HStack(alignment: .top, spacing: 20) {
            TailscaleLogo()
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 8) {
                Text("Connected to Tailscale")
                    .font(.headline)
                Text("Tailscale servers can't be found automatically. Manually type your Tailscale IP or MagicDNS name below.")
                    .font(.subheadline)
                    .plozzForeground(.secondary)
            }
        }
    }

    private func serverRow(_ server: MediaServer) -> some View {
        Button {
            viewModel.manualURLText = server.baseURL.absoluteString
            Task { await connectManually() }
        } label: {
            HStack(alignment: .top, spacing: 20) {
                ProviderBrandMark(
                    provider: server.provider,
                    size: 44,
                    mediaShareTransport: MediaShareTransportKind(mediaShareScheme: server.baseURL.scheme)
                )
                VStack(alignment: .leading, spacing: 6) {
                    Text(server.name).font(.headline)
                    if let host = server.baseURL.host {
                        Text(host).font(.subheadline).settingsRowSecondary()
                    }
                }
                Spacer(minLength: 12)
                statusText("On your network", systemImage: "wifi")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 16)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle(size: .prominent))
        .disabled(viewModel.phase == .validating)
        .focused($focusedControl, equals: .server(ServerIdentity.key(for: server)))
    }

    private func statusText(_ title: LocalizedStringResource, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.footnote)
            .settingsRowSecondary()
            .layoutPriority(1)
            .fixedSize()
    }

    private func connectManually() async {
        if let server = await viewModel.submitManualURL() {
            onSelect(server)
        }
    }
}

private struct PickerPanel<Content: View, Accessory: View>: View {
    var title: LocalizedStringResource? = nil
    var footer: LocalizedStringResource? = nil
    var titleAccessory: () -> Accessory
    var content: () -> Content

    init(
        title: LocalizedStringResource? = nil,
        footer: LocalizedStringResource? = nil,
        @ViewBuilder titleAccessory: @escaping () -> Accessory = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.footer = footer
        self.titleAccessory = titleAccessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if title != nil {
                HStack {
                    if let title {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .textCase(.uppercase)
                            .tracking(1.0)
                            .plozzForeground(.secondary)
                    }
                    Spacer()
                    titleAccessory()
                }
            }
            content()
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .plozzForeground(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(28)
        .background(
            RoundedRectangle(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

#endif
