#if os(iOS)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

/// Swapping the NavigationLink when a PIN succeeds removes the active destination and pops the
/// page. Keep the gate inside the destination.
struct PlozziOSParentalGate<Content: View>: View {
    let appModel: PlozziOSAppModel
    let isSealed: Bool
    let onUnlock: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var errorMessage: LocalizedStringResource?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if isSealed {
            ParentalPINView(
                errorMessage: errorMessage,
                onSubmit: submit,
                onCancel: {
                    errorMessage = nil
                    dismiss()
                }
            )
        } else {
            content()
        }
    }

    private func submit(_ pin: String) {
        guard appModel.profiles.matchesParentalPIN(pin) else {
            errorMessage = ProfileLockCopy.incorrectPIN
            return
        }
        errorMessage = nil
        onUnlock()
    }
}
#endif
