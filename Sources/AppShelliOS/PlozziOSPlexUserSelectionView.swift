#if os(iOS)
import AppRuntime
import CoreModels
import CoreUI
import SwiftUI

struct PlozziOSPlexUserSelectionView: View {
    let appModel: PlozziOSAppModel
    let selection: PlexHomeUsersModel.PendingPlexUserSelection
    var onSetupBack: (() -> Void)?
    var onSetupClose: (() -> Void)?
    @State private var hasPresentedAuthorization = false

    var body: some View {
        ZStack {
            NavigationStack {
                PlexHomeOnboardingView(
                    serverName: selection.serverName, users: selection.users, existingUserIDs: selection.existingUserIDs,
                    profileChoices: selection.profileChoices, onSetupBack: onSetupBack,
                    onImportAll: { choices in
                        guard appModel.plexHomeUsers.pendingPlexUserSelection?.id == selection.id else { return .failed }
                        return appModel.importPlexHomeProfilesDuringOnboarding(profileChoices: choices)
                    },
                    onSelect: { user, all, choices in
                        guard appModel.plexHomeUsers.pendingPlexUserSelection?.id == selection.id else { return false }
                        return appModel.selectPlexUserDuringOnboarding(user, addAllProfiles: all, profileChoices: choices)
                    }
                )
                    .id(selection.id)
                    .settingsPageSurface()
                    .toolbar {
                        if let onSetupClose {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Close", systemImage: "xmark", action: onSetupClose)
                            }
                        }
                    }
            }
            .opacity(presentsProfileAuthorization ? 0 : 1)
            .allowsHitTesting(!presentsProfileAuthorization)
            .accessibilityHidden(presentsProfileAuthorization)
            if presentsProfileAuthorization {
                PlozziOSProfileAccessGateView(appModel: appModel) {
                    hasPresentedAuthorization = false
                }
            }
        }
        .interactiveDismissDisabled()
        .onChange(of: presentsProfileAuthorization) { _, presented in
            if presented { hasPresentedAuthorization = true }
        }
    }

    private var presentsProfileAuthorization: Bool {
        hasPresentedAuthorization || appModel.parentalSwitch != nil || appModel.lockedSwitch != nil
    }
}
#endif
