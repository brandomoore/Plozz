import CoreModels
import CoreSecureStore
import CoreUI
import FeatureAuth
import FeatureProfiles
import FeatureSyncSetup
import SwiftUI
@testable import AppShell

struct AddedProfileSetupFixture: View {
    private static let state: AppState = {

        SyncSetupFeatureFlag().isEnabled = false
        let defaults = UserDefaults(suiteName: "AddedProfileSetupFixture")!
        defaults.removePersistentDomain(forName: "AddedProfileSetupFixture")
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        profiles.markFirstRunProfileSetupComplete()
        let admission = AppAdmissionStore(defaults: defaults)
        admission.recordStandaloneChoice()
        let registry = ProviderRegistry()
        let app = AppState(
            accountStore: AccountStore(secureStore: InMemorySecureStore()), registry: registry,
            profilesModel: profiles, appAdmissionStore: admission, setupCheckpoints: .init(defaults: defaults)
        )
        app.bootstrap()
        let viewer = app.createProfileForSetup(.init(id: nil, name: "Remote viewer", avatarSymbol: "star", colorIndex: 2), isKids: false)
        if ProcessInfo.processInfo.arguments.contains("--connected-setup-libraries") {
            let provider = ChannelSettingsProvider(kind: .jellyfin, catalog: (1...8).map {
                MediaLibrary(id: "library-\($0)", title: "Library \($0)", kind: .movie)
            }, libraryGate: FixtureLoadGate(notificationKey: "PLOZZ_SETUP_LIBRARIES_NOTIFICATION"))
            registry.register(.jellyfin) { _ in provider }
            app.beginFirstProfileSourceIfNeeded(for: viewer.id)
            app.selectServer(provider.session.server)
            precondition(app.didAuthenticate(provider.session))
            return app
        }
        app.skipFirstProfileSource(generation: profiles.selectionGeneration)
        for _ in 0..<3 { app.advanceProfileSetup(for: viewer.id, visit: app.profileFlow.setupVisit) }
        return app
    }()

    private let app = Self.state

    var body: some View {
        Group {
            if let profile = app.profileFlow.pendingSetupProfile {
                ProfileSetupFlowView(appState: app, profile: profile, deviceColorScheme: .dark, onAppearanceSelected: {})
            } else {
                ProfileSelectionView(appState: app, canCancel: false)
            }
        }
        .environment(app.profilesModel)
        .environment(\.themePalette, .dark)
    }
}

struct SetupPickerFixture: View {
    @State private var closed = false
    private let invite = SyncSetupSourceInvite()

    var body: some View {
        Group {
            if closed {
                Text(verbatim: "Setup closed").accessibilityIdentifier("setup-closed")
            } else {
                SyncSetupSenderPicker(
                    invite: invite, inviteExpired: false,
                    devices: [DiscoveredPairingDevice(serviceName: "856E", displayName: "Test iPhone")],
                    code: .constant("856E"), onRefresh: {}, onSelect: { _ in },
                    onSendCode: {}, onClose: { closed = true }
                )
                .padding(70)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemePalette.dark.settingsBackground)
        .environment(\.themePalette, ThemePalette.dark)
        .preferredColorScheme(.dark)
    }
}

struct SetupSummaryFixture: View {
    @State private var finished = false

    private let groups = SyncedServerAccountGroup.groups(from: (0..<25).map { index in
        SyncedAccountDescriptor(
            id: "account-\(index)", provider: index.isMultiple(of: 2) ? .jellyfin : .plex,
            serverID: "server-\(index)",
            serverName: String(format: "Server %02d with a long library name", index),
            userID: "viewer", userName: "Viewer", candidateBaseURLs: []
        )
    })
    private let profiles = (0..<40).map { index in
        Profile(id: "profile-\(index)", name: "Household viewer \(index)")
    }

    var body: some View {
        Group {
            if finished {
                Text(verbatim: "Setup closed").accessibilityIdentifier("setup-closed")
            } else {
                SetupSummaryView(
                    title: "Your other device is set up", serverGroups: groups,
                    profileCount: profiles.count, actionTitle: "Done", onAction: { finished = true }
                ) {
                    ProfileSummaryGrid(
                        profiles: profiles, avatarSize: 80, itemWidth: 152, spacing: 24,
                        nameFont: .caption, nameLineLimit: nil, focusableProfiles: true
                    )
                }
                .padding(.horizontal, 70)
                .padding(.bottom, 24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemePalette.dark.settingsBackground)
        .environment(\.themePalette, ThemePalette.dark)
        .preferredColorScheme(.dark)
    }
}
