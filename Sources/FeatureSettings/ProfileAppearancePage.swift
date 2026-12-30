#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

struct ProfileAppearancePage: View {
    let context: SettingsContext
    let profileID: String

    @SettingsPageDismiss private var dismiss

    private var profile: Profile? {
        context.profiles.first(where: { $0.id == profileID })
    }

    var body: some View {
        content
            .onChange(of: profile == nil) { _, gone in
                if gone { dismiss() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if let profile {
            ProfileEditorView(
                editingProfile: profile,
                canDelete: false,
                photoSourceAccounts: context.accounts,
                plexHomeUsersFetcher: context.plexHomeUsersFetcher,
                onSave: { draft in
                    context.onSaveProfile(draft)
                    dismiss()
                },
                onLiveChange: { context.onUpdateProfileCosmetics($0) },
                ownsFullScreen: false,
                onCancel: { dismiss() }
            )
            // Each live edit can reorder profiles by recency. Tying editor identity to
            // array position can reset its state and trigger another save.
            .id(profileID)
        }
        // The profile lookup can be empty during the push. Dismissing then can wedge the
        // navigation stack, so dismiss only on a subsequent change.
        else {
            Color.clear
        }
    }
}
#endif
