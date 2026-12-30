@testable import AppShell
@testable import AppRuntime
import CoreModels
import CoreSecureStore
import CoreUI
import FeatureAuth
import SwiftUI
import UIKit

struct ProfilePINTransitionFixture: View {
    @State private var app: AppState
    @Environment(\.scenePhase) private var scenePhase
    private let testsReturn = ProcessInfo.processInfo.arguments.contains("--plex-foreground-return")

    init() {
        let suite = "ProfilePINTransitionFixture"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        let directPlex = ProcessInfo.processInfo.arguments.contains("--direct-plex-pin")
        let usesPlex = directPlex || ProcessInfo.processInfo.arguments.contains("--plex-pin")
        var locked = profiles.add(name: "Locked viewer")
        locked.avatarEmoji = "🦊"
        if !directPlex {
            locked.replaceLock(with: ProfileLock.make(pin: "1111", iterations: 1))
        }
        if usesPlex {
            locked = locked.settingHomeUserBinding(
                .init(homeUserID: "viewer", name: "Different server name", requiresPIN: true),
                forPlexAccount: "plex"
            )
        }
        profiles.update(locked)
        profiles.select(testsReturn ? locked.id : ProfileStore.defaultProfileID)
        let accountStore = AccountStore(secureStore: InMemorySecureStore())
        if usesPlex {
            let account = Account(
                id: "plex",
                server: MediaServer(
                    id: "plex", name: "Fixture", baseURL: URL(string: "https://plex.example.com")!, provider: .plex
                ),
                userID: "owner", userName: "Owner", deviceID: "fixture"
            )
            try! accountStore.add(account, token: "fixture-token")
        }
        let state = AppState(
            accountStore: accountStore,
            profilesModel: profiles
        )
        state.plexHomeUsers.plexHomeUsersFetch = { _, _ in
            [PlexHomeUser(id: "viewer", name: "Different server name", requiresPIN: true)]
        }
        state.plexHomeUsers.plexHomeUserSwitch = { _, pin, _, _ in
            guard pin == "2222" else { throw AppError.unauthorized }
            return "fixture-viewer-token"
        }
        state.plexHomeUsers.plexServerTokenResolve = { _, _, _ in "fixture-server-token" }
        if testsReturn {
            profiles.setActiveAccountIDs(["plex"], for: locked.id)
            state.accountsProviders.reloadAccounts()
        } else {
            state.profileFlow.requestProfileSelection()
        }
        if ProcessInfo.processInfo.arguments.contains("--foreground-lock") {
            state.profileFlow.lockForForegroundIfNeeded()
        }
        _app = State(initialValue: state)
    }

    var body: some View {
        Group {
            if testsReturn {
                HStack {
                    Button("Play") {}
                    Button("Watchlist") {}
                }
                .background(
                    TVProfileForegroundShield(flow: app.profileFlow) { dismiss in
                        ForegroundProfileGateView(appState: app, onUnlock: dismiss)
                            .environment(app.profilesModel)
                    }
                    .frame(width: 0, height: 0)
                )
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { app.profileFlow.lockForForegroundIfNeeded() }
                }
            } else if app.profileFlow.isPresentingProfileSelection {
                ProfileSelectionView(appState: app, canCancel: false)
            } else {
                Text(verbatim: "Opened \(app.profilesModel.activeProfile.name)")
                    .accessibilityIdentifier("profile-handoff-complete")
            }
        }
        .environment(app.profilesModel)
        .environment(\.themePalette, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        .overlay(alignment: .bottomLeading) {
            Text(verbatim: UIAccessibility.isReduceMotionEnabled ? "Reduced motion" : "Full motion")
                .accessibilityIdentifier("profile-handoff-motion")
        }
        .overlay(alignment: .bottomTrailing) {
            if ProcessInfo.processInfo.arguments.contains("--foreground-lock") {
                Text(verbatim: app.profileFlow.isForegroundLocked ? "Foreground locked" : "Foreground unlocked")
                    .accessibilityIdentifier("profile-handoff-foreground")
            }
        }
    }
}
