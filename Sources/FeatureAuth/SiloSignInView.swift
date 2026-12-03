#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureAuthCore
import ProviderSilo

enum SiloSignInFocus: Hashable {
    case profile(String), pin, confirm, retry, profiles, cancel
}

public struct SiloSignInView: View {
    @State private var model: SiloAuthViewModel
    @FocusState private var focused: SiloSignInFocus?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.themePalette) private var palette
    private let server: MediaServer
    private let onCancel: () -> Void
    private let showsCancelButton: Bool

    public init(server: MediaServer, deviceID: String, verificationOnly: Bool = false,
                showsCancelButton: Bool = true,
                onAuthenticated: @escaping (UserSession) throws -> Void, onCancel: @escaping () -> Void) {
        self.init(viewModel: SiloAuthViewModel(server: server, deviceID: deviceID,
                                             verificationOnly: verificationOnly, onAuthenticated: onAuthenticated),
                  server: server, showsCancelButton: showsCancelButton, onCancel: onCancel)
    }

    public init(viewModel: SiloAuthViewModel, server: MediaServer,
                showsCancelButton: Bool = true, onCancel: @escaping () -> Void) {
        _model = State(initialValue: viewModel)
        self.server = server
        self.onCancel = onCancel
        self.showsCancelButton = showsCancelButton
    }

    public var body: some View {
        layout
        .tint(palette.accent)
        .defaultFocus($focused, preferredFocus)
        #if os(tvOS)
        .onExitCommand {
            if case .pin = model.phase { model.chooseAnotherProfile() }
            else { cancel() }
        }
        #endif
        .task { if model.phase == .idle { model.start() } }
        .onChange(of: model.phase) { _, _ in focused = preferredFocus }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.checkPairingExpiry() }
        }
        .onDisappear { model.cancel() }
    }

    @ViewBuilder
    private var layout: some View {
        #if os(tvOS)
        VStack(spacing: 24) {
            header
            content
                .frame(maxWidth: isPairing ? 1500 : 900, maxHeight: .infinity)
            cancelButton
        }
        .padding(.horizontal, 60)
        .padding(.top, 60)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #elseif os(iOS)
        ScrollView {
            VStack(spacing: 28) {
                header
                content
                if showsCancelButton { cancelButton }
            }
            .frame(maxWidth: 640)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .settingsPageSurface(horizontalInset: 20)
        .settingsSignInFields()
        #else
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 28) {
                    header
                    content
                    cancelButton
                }
                .frame(maxWidth: 1040)
                .padding(.horizontal, 28)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollClipDisabled()
        }
        #endif
    }

    private var header: some View {
        VStack(spacing: 14) {
            if !isChoosingProfile {
                #if os(tvOS)
                ProviderBrandMark(provider: .silo, size: 80)
                #else
                ProviderBrandMark(provider: .silo, size: 72)
                #endif
            }
            OnboardingHeader(
                Text(title),
                subtitle: isChoosingProfile ? Text("Choose your user on \(server.name).") : nil
            )
        }
    }

    private var cancelButton: some View {
        Button(role: .cancel, action: cancel) {
            #if os(tvOS)
            Text("Cancel").frame(minWidth: 200)
            #else
            Text("Cancel").frame(maxWidth: .infinity).plozzPageActionLabel()
            #endif
        }
        #if os(tvOS)
        .buttonStyle(.bordered)
        #else
        .plozzPageActionButton(role: .secondary)
        .controlSize(.large)
        #endif
        .focused($focused, equals: .cancel)
    }

    private var title: LocalizedStringResource {
        switch model.phase {
        case .profiles: "Choose your Silo profile"
        case .pin: "Unlock your profile"
        case .pairing: "Connect to Silo"
        case .expired: "Your code has expired"
        case .error: "Let's get you connected"
        default: "Connect to Silo"
        }
    }

    private var isChoosingProfile: Bool {
        if case .profiles = model.phase { return true }
        return false
    }

    private var isPairing: Bool {
        if case .pairing = model.phase { return true }
        return false
    }

    private var preferredFocus: SiloSignInFocus {
        switch model.phase {
        case let .profiles(profiles): profiles.first.map { .profile($0.id) } ?? .cancel
        case .pin: .pin
        case .error, .expired: .retry
        default: .cancel
        }
    }

    private func cancel() {
        model.cancel()
        onCancel()
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .loading:
            ProgressView(model.operation.message)
                .padding(.vertical, 44)
        case let .pairing(code, match, url, expiresAt):
            SiloPairingCard(code: code, match: match, approvalURL: url,
                            verificationURL: model.verificationURL, expiresAt: expiresAt,
                            lifetime: model.codeLifetime)
        case let .profiles(profiles):
            SiloProfileChoices(profiles: profiles, focused: $focused, select: model.select)
        case let .pin(profile):
            VStack(spacing: 20) {
                SiloProfilePINFields(name: profile.name, pin: $model.pin, error: model.pinError, focused: $focused) {
                    model.submitPIN(profile)
                }
                Button {
                    model.chooseAnotherProfile()
                } label: {
                    Text("Choose another profile")
                        .plozzPageActionLabel()
                }
                    #if os(tvOS)
                    .buttonStyle(.bordered)
                    #else
                    .plozzPageActionButton(role: .secondary)
                    .controlSize(.large)
                    #endif
                    .focused($focused, equals: .profiles)
            }
        case .expired:
            VStack(spacing: 20) {
                Image(systemName: "clock.arrow.circlepath").font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("Get a new code to continue. No server has been added.")
                    .multilineTextAlignment(.center)
                Button {
                    model.start()
                } label: {
                    Text("Get a new code")
                        .plozzPageActionLabel()
                }
                    #if os(tvOS)
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(palette.onAccent)
                    #else
                    .plozzPageActionButton()
                    .controlSize(.large)
                    #endif
                    .focused($focused, equals: .retry)
            }
        case let .error(message):
            VStack(spacing: 20) {
                Text(message).multilineTextAlignment(.center)
                Button {
                    model.retry()
                } label: {
                    Text("Try Again")
                        .plozzPageActionLabel()
                }
                    #if os(tvOS)
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(palette.onAccent)
                    #else
                    .plozzPageActionButton()
                    .controlSize(.large)
                    #endif
                    .focused($focused, equals: .retry)
            }
        }
    }
}

struct SiloProfilePINFields: View {
    let name: String
    @Binding var pin: String
    let error: LocalizedStringResource?
    let focused: FocusState<SiloSignInFocus?>.Binding
    let submit: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        Label(name, systemImage: "lock.fill")
            .font(.title2.weight(.semibold))
        Text("Enter the PIN you use for this profile in Silo.")
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        SecureField("Profile PIN", text: $pin)
            .textContentType(.password)
            .focused(focused, equals: .pin)
            .frame(maxWidth: 400)
            .onSubmit(submit)
        if let error { Text(error).foregroundStyle(.red) }
        Button(action: submit) { Text("Continue").plozzPageActionLabel() }
            #if os(tvOS)
            .buttonStyle(.borderedProminent)
            .foregroundStyle(palette.onAccent)
            #else
            .plozzPageActionButton()
            .controlSize(.large)
            #endif
            .focused(focused, equals: .confirm)
            .disabled(pin.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

private struct SiloPairingCard: View {
    let code: String
    let match: String
    let approvalURL: URL
    let verificationURL: URL?
    let expiresAt: Date
    let lifetime: TimeInterval
    @Environment(\.openURL) private var openURL
    @Environment(\.themePalette) private var palette
    @State private var browserFailed = false
    @State private var showsAnotherDevice = false

    var body: some View {
        VStack(spacing: 24) {
            #if os(tvOS)
            HStack(alignment: .top, spacing: 64) {
                SiloPairingQRCode(url: approvalURL, size: 400)
                    .frame(maxWidth: .infinity)
                SiloPairingInstructions(
                    code: code, verificationURL: verificationURL, expiresAt: expiresAt, lifetime: lifetime
                ) {
                    SiloMatchPhrase(match: code)
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    RoundedRectangle(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
                        .fill(palette.cardSurface)
                        .overlay {
                            RoundedRectangle(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
                                .strokeBorder(palette.cardBorder.opacity(0.45), lineWidth: 1)
                        }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            #else
            VStack(spacing: 16) {
                Button {
                    browserFailed = false
                    openURL(approvalURL) { accepted in
                        browserFailed = !accepted
                        if !accepted { showsAnotherDevice = true }
                    }
                } label: {
                    Label("Open Silo to approve", systemImage: "arrow.up.forward.app")
                        .plozzPageActionLabel()
                }
                .plozzPageActionButton()
                .controlSize(.large)
                if browserFailed {
                    Text("The browser couldn't open. Use the address below or scan the code with another device.")
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                }
                SiloMatchPhrase(match: code)
                Button {
                    showsAnotherDevice.toggle()
                } label: {
                    Label("Use another device", systemImage: "qrcode")
                        .plozzPageActionLabel()
                }
                .plozzPageActionButton(role: .secondary)
                .controlSize(.large)
                .accessibilityValue(showsAnotherDevice ? Text("Expanded") : Text("Collapsed"))
                if showsAnotherDevice {
                    VStack(spacing: 24) {
                        SiloPairingQRCode(url: approvalURL, size: 220)
                        SiloPairingInstructions(
                            code: code, verificationURL: verificationURL,
                            expiresAt: expiresAt, lifetime: lifetime
                        ) { EmptyView() }
                    }
                    .padding(.vertical, 12)
                }
            }
            .frame(maxWidth: .infinity)
            #endif
        }
        .onChange(of: approvalURL) { _, _ in browserFailed = false }
    }
}

private struct SiloPairingQRCode: View {
    let url: URL
    let size: CGFloat

    var body: some View {
        VStack(spacing: 28) {
            Text("Scan with your phone").font(.title3.bold())
            BrandQRCodeView(payload: url.absoluteString, size: size)
                .accessibilityLabel("Scan to approve Plozz")
        }
    }
}

private struct SiloPairingInstructions<Footer: View>: View {
    let code: String
    let verificationURL: URL?
    let expiresAt: Date
    let lifetime: TimeInterval
    @ViewBuilder var footer: () -> Footer
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 24) {
            if let verificationURL {
                Text("Or enter a code at")
                    .font(.title3.bold())
                    .fixedSize(horizontal: false, vertical: true)
                Text(verbatim: Self.displayAddress(verificationURL))
                    #if os(tvOS)
                    .font(.system(size: 40, weight: .semibold))
                    #else
                    .font(.headline)
                    #endif
                    .fixedSize(horizontal: false, vertical: true)
                    #if os(iOS)
                    .textSelection(.enabled)
                    #endif
            }
            HStack(spacing: 24) {
                ConnectionCodeView(code, size: codeSize)
                    .accessibilityLabel("Sign-in code: \(code)")
                LinkCodeExpiryCountdown(expiresAt: expiresAt, lifetime: lifetime, size: 88, showsMinutes: true)
            }
            .fixedSize(horizontal: false, vertical: true)
            footer()
        }
    }

    private var codeSize: CGFloat? {
        #if os(tvOS)
        64
        #else
        nil
        #endif
    }

    private static func displayAddress(_ url: URL) -> String {
        let address = url.absoluteString
        guard let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()) else { return address }
        return String(address.dropFirst(scheme.count + 3))
    }
}

private struct SiloMatchPhrase: View {
    let match: String
    var body: some View {
        Label {
            #if os(iOS)
            Text("Check Silo shows \(Text(verbatim: match).bold())")
            #else
            Text("Before approving, check that Silo shows \(Text(verbatim: match).bold()).")
            #endif
        } icon: {
            Image(systemName: "checkmark.shield")
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SiloProfileChoices: View {
    let profiles: [SiloProfile]
    let focused: FocusState<SiloSignInFocus?>.Binding
    let select: (SiloProfile) -> Void
    var body: some View {
        PlozzScrollCard {
            #if os(tvOS)
            ScrollView { rows.padding(.horizontal, 40).padding(.vertical, 28) }
            #else
            rows.padding(12)
            #endif
        }
        .frame(maxWidth: 900)
    }

    private var rows: some View {
        VStack(spacing: 14) {
            ForEach(profiles) { profile in
                Button { select(profile) } label: {
                    ServerUserRow(provider: .silo, name: profile.name, requiresPIN: profile.has_pin)
                }
                .buttonStyle(SettingsFocusButtonStyle())
                .focused(focused, equals: .profile(profile.id))
                .accessibilityLabel(Text(profile.name))
                .accessibilityValue(profile.has_pin ? Text("PIN required") : Text(verbatim: ""))
                .accessibilityIdentifier("silo-profile-\(profile.id)")
            }
        }
    }
}
#endif
