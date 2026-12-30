#if canImport(SwiftUI)
import CoreModels
import CoreNetworking
import CoreUI
import FeatureProfiles
import SwiftUI

struct ProfileSettingsDetailView: View {
    let context: SettingsContext
    let profileID: String
    let syncEnabled: Bool

    @SettingsPageDismiss private var dismiss

    private var profile: Profile? {
        context.profiles.first(where: { $0.id == profileID })
    }

    private var canDelete: Bool {
        context.profiles.count > 1
    }

    var body: some View {
        let _ = PlozzBodyRate.tick("ProfileSettingsDetailView")
        return pageBody
            .onChange(of: profile == nil) { _, profileIsGone in
                if profileIsGone { dismiss() }
            }
    }

    private var pageBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let profile {
                    SettingsPageHeader(
                        verbatim: profile.name,
                        subtitle: "How this profile looks, and who can open it."
                    )
                    actionsPanel(profile)
                        .settingsWorkspaceEntry()
                }
            }
            .frame(maxWidth: PlozzTheme.Metrics.settingsContentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, PlozzTheme.Metrics.screenPadding)
            .padding(.vertical, 24)
        }
        .scrollClipDisabled()
    }

    // MARK: Actions

    private func actionsPanel(_ profile: Profile) -> some View {
            ProfileActionsList(
            profile: profile,
            syncEnabled: syncEnabled,
            offersPlexPINReuse: profile.playsAsPINProtectedPlexUser,
            hasParentalPIN: context.hasParentalPIN,
            restrictedActionsSealed: profile.isKids
                && context.activeProfile.id == profileID
                && context.hasParentalPIN
                && !context.isParentalUnlocked,
            groupsActions: true,
            automaticSignIn: context.automaticSignIn,
            onEditAppearance: { context.pushRoute(.profileAppearance(profileID: profileID)) },
            onEditLock: { context.pushRoute(.profileLockSetup(profileID: profileID)) },
            onCreateParentalPIN: { context.pushRoute(.parentalPINSetup) },
            onSetLock: { context.onSetProfileLock(profileID, $0) },
            onSetKids: { context.onSetKidsProfile(profileID, $0) },
            onSetParentalPIN: context.onSetParentalPIN,
            validatePlexPIN: {
                await context.validatePlexPIN($0, profileID)
            },
            onDelete: canDelete ? { context.onDeleteProfile(profileID) } : nil,
            isUnlocked: context.isProfileUnlocked(profileID),
            onUnlock: { context.onProfileUnlocked(profileID) }
        )
        .tvOSFocusSection()
    }

}
#endif
