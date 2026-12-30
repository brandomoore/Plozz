#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

struct ProfileLockSetupPage: View {
    let context: SettingsContext
    let profileID: String
    let syncEnabled: Bool

    @SettingsPageDismiss private var dismiss

    private var profile: Profile? {
        context.profiles.first(where: { $0.id == profileID })
    }

    var body: some View {
        Group {
            if let profile {
                ProfileLockSetupView(
                    profile: profile,
                    offersPlexPINReuse: profile.playsAsPINProtectedPlexUser,
                    syncEnabled: syncEnabled,
                    validatePlexPIN: { await context.validatePlexPIN($0, profileID) },
                    onComplete: { lock in
                        context.onSetProfileLock(profileID, lock)
                        dismiss()
                    },
                    onCancel: { dismiss() }
                )
            }
        }
        .onChange(of: profile == nil) { _, gone in
            if gone { dismiss() }
        }
    }
}

struct ParentalPINSetupPage: View {
    let context: SettingsContext

    @SettingsPageDismiss private var dismiss

    var body: some View {
        ParentalPINSetupView(
            onComplete: { pin in
                guard context.onSetParentalPIN(pin) else { return false }
                dismiss()
                return true
            },
            onCancel: { dismiss() }
        )
    }
}
#endif
