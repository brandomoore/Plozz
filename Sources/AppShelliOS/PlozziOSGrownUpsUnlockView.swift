#if os(iOS)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

struct PlozziOSGrownUpsUnlockView: View {
    let appModel: PlozziOSAppModel
    let onUnlock: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: LocalizedStringResource?

    var body: some View {
        ParentalPINView(
            errorMessage: errorMessage,
            onSubmit: submit,
            onCancel: { dismiss() }
        )
    }

    private func submit(_ pin: String) {
        guard appModel.profiles.matchesParentalPIN(pin) else {
            errorMessage = ProfileLockCopy.incorrectPIN
            return
        }
        errorMessage = nil
        onUnlock()
        dismiss()
    }
}
#endif
