#if os(iOS)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

struct PlozziOSProfileSettingsView: View {
    @Environment(\.themePalette) private var palette
    let appModel: PlozziOSAppModel
    let profileID: String
    var isParentalUnlocked: Bool = false

    @State private var route: Route?

    @Environment(\.dismiss) private var dismiss

    private var profile: Profile? {
        appModel.profiles.profiles.first(where: { $0.id == profileID })
    }

    private var canDelete: Bool {
        guard profile != nil else { return false }
        return appModel.profiles.profiles.count > 1
    }


    var body: some View {
        List {
            if let profile {
                ProfileActionsList(
                    profile: profile,
                    syncEnabled: SyncSetupFeatureFlag().isEnabled,
                    offersPlexPINReuse: profile.playsAsPINProtectedPlexUser,
                    hasParentalPIN: appModel.profiles.parentalPIN != nil,
                    restrictedActionsSealed: profile.isKids
                        && appModel.profiles.activeProfileID == profileID
                        && appModel.profiles.parentalPIN != nil
                        && !isParentalUnlocked,
                    groupsActions: true,
                    automaticSignIn: AutomaticSignInSettings(
                        isEnabled: Binding(
                            get: { appModel.plexHomeUsers.automaticallySignIn },
                            set: { appModel.setAutomaticallySignIn($0) }
                        ),
                        error: appModel.plexHomeUsers.automaticSignInError
                    ),
                    onEditAppearance: { route = .appearance },
                    onEditLock: { route = .lockSetup },
                    onCreateParentalPIN: { route = .parentalSetup },
                    onSetLock: { appModel.setLock($0, forProfile: profileID) },
                    onSetKids: { appModel.setKidsProfile($0, forProfile: profileID) },
                    onSetParentalPIN: { appModel.profiles.setParentalPIN($0) },
                    validatePlexPIN: {
                        await appModel.plexHomeUsers.validatePlexPIN(
                            $0,
                            forProfile: profileID
                        )
                    },
                    onDelete: canDelete ? { appModel.removeProfile(profileID) } : nil,
                    isUnlocked: appModel.isUnlockedThisRun(profileID),
                    onUnlock: { appModel.noteUnlocked(profileID) }
                )
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            }
        }
        .settingsPageSurface()
        .navigationTitle(Text(verbatim: profile?.name ?? ""))
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $route) { route in
            destination(for: route)
        }
        .onChange(of: profile == nil) { _, profileIsGone in
            if profileIsGone { dismiss() }
        }
    }

    private enum Route: Hashable, Identifiable {
        case lockSetup
        case parentalSetup
        case appearance
        var id: Self { self }
    }

    @ViewBuilder
    private func destination(for route: Route) -> some View {
        switch route {
        case .lockSetup:
            if let profile {
                ProfileLockSetupView(
                    profile: profile,
                    offersPlexPINReuse: profile.playsAsPINProtectedPlexUser,
                    syncEnabled: SyncSetupFeatureFlag().isEnabled,
                    validatePlexPIN: {
                        await appModel.plexHomeUsers.validatePlexPIN($0, forProfile: profileID)
                    },
                    onComplete: { lock in
                        appModel.setLock(lock, forProfile: profileID)
                        self.route = nil
                    },
                    onCancel: { self.route = nil }
                )
            }
        case .parentalSetup:
            ParentalPINSetupView(
                onComplete: { pin in
                    guard appModel.profiles.setParentalPIN(pin) else { return false }
                    self.route = nil
                    return true
                },
                onCancel: { self.route = nil }
            )
        case .appearance:
            PlozziOSProfileAppearancePage(appModel: appModel, profileID: profileID)
        }
    }
}
#endif
