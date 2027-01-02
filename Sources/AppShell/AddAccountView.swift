#if canImport(SwiftUI)
import SwiftUI
import FeatureShareOnboarding
import CoreModels
import CoreUI
import FeatureAuth
import FeatureDiscovery
import FeatureDiscoveryCore
import FeatureSettings

struct AddAccountView: View {
    let deviceID: String
    let canReturnToApp: Bool
    let onMediaBrowserServerSelected: (MediaServer) -> Void
    let onAuthenticated: (UserSession) throws -> Void
    let onIPTVAuthenticated: (UserSession) throws -> Void
    let onSubsonicAuthenticated: (UserSession) throws -> Void
    let onPlexAuthenticatedMany: ([UserSession]) throws -> Void
    let onShareConfigured: (ShareDraft) -> Void
    let onWebDAVShareConfigured: (WebDAVShareConfiguration) -> Void
    let onMediaShareConfigured: (MediaShareOnboardingResult) -> Void
    let onCancel: () -> Void
    let setupSync: Binding<Bool>
    var onSetUpFromAnotherDevice: (() -> Void)?
    let onSkipSource: (() -> Void)?
    let onCloseSetup: (() -> Void)?
    let onLeaveProvider: (() -> Void)?
    let initialIPTVPlaylist: LiveTVPlaylistSource?
    let reconnectingIPTV: UserSession?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choice: ProviderKind?
    @State private var plexAuthViewModel: PlexAuthViewModel
    @State private var navigationDirection: OnboardingNavigationDirection = .forward
    @State private var pageIsReady = true
    @State private var isTransitioning = false
    @State private var isPreparingPlex = false
    @State private var showsEmbyConnect = false

    init(
        deviceID: String,
        canReturnToApp: Bool,
        initialProvider: ProviderKind? = nil,
        initialIPTVPlaylist: LiveTVPlaylistSource? = nil,
        reconnectingIPTV: UserSession? = nil,
        onMediaBrowserServerSelected: @escaping (MediaServer) -> Void,
        onPlexAuthenticated: @escaping (UserSession) throws -> Void,
        onIPTVAuthenticated: ((UserSession) throws -> Void)? = nil,
        onSubsonicAuthenticated: ((UserSession) throws -> Void)? = nil,
        onPlexAuthenticatedMany: @escaping ([UserSession]) throws -> Void = { _ in },
        onShareConfigured: @escaping (ShareDraft) -> Void = { _ in },
        onWebDAVShareConfigured: @escaping (WebDAVShareConfiguration) -> Void = { _ in },
        onMediaShareConfigured: @escaping (MediaShareOnboardingResult) -> Void = { _ in },
        onCancel: @escaping () -> Void,
        setupSync: Binding<Bool> = .constant(false),
        onSetUpFromAnotherDevice: (() -> Void)? = nil,
        onSkipSource: (() -> Void)? = nil,
        onCloseSetup: (() -> Void)? = nil,
        onLeaveProvider: (() -> Void)? = nil
    ) {
        self.deviceID = deviceID
        self.initialIPTVPlaylist = initialIPTVPlaylist
        self.reconnectingIPTV = reconnectingIPTV
        self.canReturnToApp = canReturnToApp
        self.onMediaBrowserServerSelected = onMediaBrowserServerSelected
        self.onAuthenticated = onPlexAuthenticated
        self.onIPTVAuthenticated = onIPTVAuthenticated ?? onPlexAuthenticated
        self.onSubsonicAuthenticated = onSubsonicAuthenticated ?? onPlexAuthenticated
        self.onPlexAuthenticatedMany = onPlexAuthenticatedMany
        self.onShareConfigured = onShareConfigured
        self.onWebDAVShareConfigured = onWebDAVShareConfigured
        self.onMediaShareConfigured = onMediaShareConfigured
        self.onCancel = onCancel
        self.setupSync = setupSync
        self.onSetUpFromAnotherDevice = onSetUpFromAnotherDevice
        self.onSkipSource = onSkipSource
        self.onCloseSetup = onCloseSetup
        self.onLeaveProvider = onLeaveProvider
        _choice = State(initialValue: initialProvider)
        _plexAuthViewModel = State(initialValue: PlexAuthViewModel(
            service: PlexAuthService(deviceID: deviceID),
            onAuthenticated: onPlexAuthenticated,
            onAuthenticatedMany: onPlexAuthenticatedMany
        ))
    }

    var body: some View {
        ZStack {
            ZStack { pageContent }
                .id(pageID)
                .geometryGroup()
                .transition(pageTransition)
                .allowsHitTesting(!isTransitioning)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .vertical)
        .onChange(of: plexAuthViewModel.phase) { _, phase in
            continueToPreparedPlexPage(for: phase)
        }
        .onDisappear {
            if isPreparingPlex { plexAuthViewModel.cancel() }
        }
    }

    @ViewBuilder
    private var pageContent: some View {
        switch choice {
        case .none:
            chooser
        case .jellyfin:
            ServerPickerView(
                provider: .jellyfin,
                isPageReady: pageIsReady,
                onBack: navigateBackToChooser
            ) { onMediaBrowserServerSelected($0) }
        case .emby:
            if showsEmbyConnect {
                EmbyConnectView(service: .init(deviceID: deviceID), onAuthenticated: onAuthenticated,
                                onCancel: { showsEmbyConnect = false })
            } else {
                ServerPickerView(
                    provider: .emby, isPageReady: pageIsReady, onBack: navigateBackToChooser,
                    onEmbyConnect: { showsEmbyConnect = true }
                ) { onMediaBrowserServerSelected($0) }
            }
        case .plex:
            PlexLinkView(
                viewModel: plexAuthViewModel,
                onCancel: navigateBackToChooser
            )
        case .silo:
            ServerPickerView(
                provider: .silo,
                isPageReady: pageIsReady,
                onBack: navigateBackToChooser
            ) { onMediaBrowserServerSelected($0) }
        case .iptv:
            IPTVSignInView(
                deviceID: deviceID, address: initialIPTVPlaylist?.playlistURL.absoluteString ?? "",
                name: initialIPTVPlaylist?.name ?? "",
                guideAddress: initialIPTVPlaylist?.guideURLs.first?.absoluteString ?? "",
                guideURLs: initialIPTVPlaylist?.guideURLs ?? [],
                reconnecting: reconnectingIPTV,
                onAuthenticated: onIPTVAuthenticated, onCancel: navigateBackToChooser
            )
        case .subsonic:
            SubsonicSignInView(
                deviceID: deviceID, onAuthenticated: onSubsonicAuthenticated,
                onCancel: navigateBackToChooser
            )
        case .mediaShare:
            AddMediaShareView(
                isPageReady: pageIsReady,
                onBack: navigateBackToChooser,
                onSMBConfigured: onShareConfigured,
                onWebDAVConfigured: onWebDAVShareConfigured,
                onMediaShareConfigured: onMediaShareConfigured
            )
        }
    }

    private var chooser: some View {
        ProviderChooserView(
            showsBranding: !canReturnToApp,
            showsBackButton: canReturnToApp,
            isPreparingPlex: isPreparingPlex,
            onBack: cancelPreparationOrReturn,
            onSelect: navigate(to:),
            setupSync: setupSync,
            onSetUpFromAnotherDevice: onSetUpFromAnotherDevice, onSkipSource: onSkipSource,
            onCloseSetup: onCloseSetup
        )
    }

    private var pageTransition: AnyTransition {
        OnboardingPageMotion.transition(
            direction: navigationDirection,
            reduceMotion: reduceMotion
        )
    }

    private var pageID: String {
        switch choice {
        case .none: "providerChooser"
        case .jellyfin: "jellyfin"
        case .emby: "emby"
        case .plex: "plex"
        case .silo: "silo"
        case .subsonic: "subsonic"
        case .iptv: "iptv"
        case .mediaShare: "mediaShare"
        }
    }

    private func navigate(to destination: ProviderKind) {
        if destination == .plex {
            guard !isPreparingPlex, !isTransitioning else { return }
            isPreparingPlex = true
            plexAuthViewModel.start()
            return
        }
        transition(to: destination, direction: .forward)
    }

    private func continueToPreparedPlexPage(for phase: PlexAuthViewModel.Phase) {
        guard isPreparingPlex else { return }
        switch phase {
        case .idle, .requesting:
            return
        case .awaitingLink, .loadingServers, .selectingServer, .error:
            isPreparingPlex = false
            transition(to: .plex, direction: .forward)
        }
    }

    private func cancelPreparationOrReturn() {
        if isPreparingPlex {
            isPreparingPlex = false
            plexAuthViewModel.cancel()
        } else {
            onCancel()
        }
    }

    private func navigateBackToChooser() {
        onLeaveProvider?()
        transition(to: nil, direction: .backward)
    }

    private func transition(to destination: ProviderKind?, direction: OnboardingNavigationDirection) {
        guard !isTransitioning else { return }

        isTransitioning = true
        pageIsReady = false
        navigationDirection = direction
        withAnimation(
            OnboardingPageMotion.animation(reduceMotion: reduceMotion),
            completionCriteria: .logicallyComplete
        ) {
            choice = destination
        } completion: {
            pageIsReady = true
            isTransitioning = false
        }
    }
}

private enum ProviderChooserFocus: Hashable {
    case back, close
    case row(SetupSourceChoice)
}

private struct ProviderChooserView: View {
    let showsBranding: Bool
    let showsBackButton: Bool
    let isPreparingPlex: Bool
    let onBack: () -> Void
    let onSelect: (ProviderKind) -> Void
    let setupSync: Binding<Bool>
    var onSetUpFromAnotherDevice: (() -> Void)?
    let onSkipSource: (() -> Void)?
    let onCloseSetup: (() -> Void)?
    @FocusState private var focusedControl: ProviderChooserFocus?
    @State private var showingOptions = false
    @State private var returnedFromOptions = false

    private var entryFocus: ProviderChooserFocus {
        .row(returnedFromOptions ? .options : .provider(.jellyfin))
    }

    var body: some View {
        if showingOptions, let onSetUpFromAnotherDevice {
            SetupOptionsView(syncEnabled: setupSync, receive: onSetUpFromAnotherDevice)
                .onExitCommand {
                    returnedFromOptions = true
                    showingOptions = false
                }
        } else {
            chooser
        }
    }

    private var chooser: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 72) {
                if showsBranding {
                    FirstRunBranding()
                }

                ProviderChoiceGroup(
                    focusedControl: $focusedControl, isPreparingPlex: isPreparingPlex,
                    includesOptions: onSetUpFromAnotherDevice != nil
                ) { choice in
                    switch choice {
                    case .provider(let provider): onSelect(provider)
                    case .options: showingOptions = true
                    }
                }
                .allowsHitTesting(!isPreparingPlex)
                .frame(width: 720)
            }
            .padding(.top, showsBranding ? 0 : 48)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !showsBranding {
                Text(SettingsCopy.addSource)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity)
            }

            if showsBackButton {
                Button(action: onBack) {
                    Label("Back", systemImage: "chevron.backward")
                }
                .buttonStyle(.bordered)
                .focused($focusedControl, equals: .back)
            }

            if let onCloseSetup {
                Button("Close", action: onCloseSetup)
                    .buttonStyle(.bordered)
                    .focused($focusedControl, equals: .close)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }

            if onSetUpFromAnotherDevice == nil, let onSkipSource {
                Button("Not Now", action: onSkipSource)
                    .buttonStyle(.bordered)
                    .disabled(isPreparingPlex)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .padding(.horizontal, 80)
        .padding(.vertical, 64)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusSection()
        .defaultFocus($focusedControl, entryFocus)
        .onAppear { focusedControl = entryFocus }
        .onMoveCommand(perform: bridgeBackButtonFocus)
        .onExitCommand {
            if showsBackButton || isPreparingPlex { onBack() }
        }
    }

    private func bridgeBackButtonFocus(_ direction: MoveCommandDirection) {
        guard showsBackButton else { return }
        switch (focusedControl, direction) {
        case (.some(.row), .left):
            focusedControl = .back
        case (.some(.back), .right):
            focusedControl = .row(.provider(.jellyfin))
        case (.some(.row(.provider(.jellyfin))), .right) where onCloseSetup != nil:
            focusedControl = .close
        case (.some(.close), .left):
            focusedControl = .row(.provider(.jellyfin))
        default:
            break
        }
    }
}

private struct FirstRunBranding: View {
    var body: some View {
        VStack(spacing: 16) {
            PlozzOnboardingLogo()
                .frame(width: 224, height: 128)

            Text("Free forever and open source.")
                .font(.system(size: 22, weight: .medium))
                .plozzForeground(.secondary)
        }
        .frame(width: 480)
    }
}

private struct ProviderChoiceGroup: View {
    let focusedControl: FocusState<ProviderChooserFocus?>.Binding
    let isPreparingPlex: Bool
    let includesOptions: Bool
    let onSelect: (SetupSourceChoice) -> Void

    var body: some View {
        VStack(spacing: SettingsRowMetrics.formSectionSpacing) {
            section(SetupSourceChoice.providers(includeSubsonic: AppReleaseChannel.current.isBeta))
            if includesOptions { section([.options]) }
        }
    }

    private func section(_ rows: [SetupSourceChoice]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows, id: \.self) { choice in
                if choice != rows.first { Divider().padding(.horizontal, 1) }
                ProviderChoiceRow(
                    choice: choice, height: AppReleaseChannel.current.isBeta ? 88 : 108,
                    isLoading: choice == .provider(.plex) && isPreparingPlex,
                    focusedControl: focusedControl
                ) {
                    guard !isPreparingPlex else { return }
                    onSelect(choice)
                }
            }
        }
        .settingsGroupSurface(cornerRadius: SettingsFormMetrics.groupCornerRadius)
    }
}

private struct ProviderChoiceRow: View {
    let choice: SetupSourceChoice
    let height: CGFloat
    var isLoading = false
    let focusedControl: FocusState<ProviderChooserFocus?>.Binding
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 24) {
                switch choice {
                case .provider(let provider):
                    ProviderBrandMark(provider: provider, size: 64)
                    Text(verbatim: provider.displayName)
                case .options:
                    SetupOptionsMark(size: 64)
                    Text("Setup Options")
                }

                Spacer(minLength: 24)

                if isLoading {
                    ProviderLoadingIndicator()
                } else {
                    Image(systemName: "chevron.forward")
                        .font(PlozzTypography.font(size: 22, weight: .semibold))
                        .settingsRowSecondary()
                }
            }
            .font(PlozzTypography.font(size: 32, weight: .semibold))
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        .focused(focusedControl, equals: .row(choice))
        .padding(12)
    }
}

private struct ProviderLoadingIndicator: View {
    @Environment(\.settingsRowIsFocused) private var isFocused
    @Environment(\.settingsRowFocusForeground) private var focusForeground

    var body: some View {
        ProgressView()
            .controlSize(.regular)
            .tint(isFocused ? focusForeground : .accentColor)
            .accessibilityLabel("Requesting a code")
    }
}

#endif
