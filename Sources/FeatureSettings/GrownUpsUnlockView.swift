#if canImport(SwiftUI)
import CoreModels
import CoreUI
import FeatureProfiles
import SwiftUI

struct GrownUpsUnlockView: View {
    let context: SettingsContext
    var onCancel: (() -> Void)?
    var onUnlock: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: LocalizedStringResource?
    #if os(tvOS)
    @Environment(\.settingsInWorkspace) private var inWorkspace
    #endif

    var body: some View {
        ParentalPINView(
            errorMessage: errorMessage,
            isCompact: usesCompactLayout,
            onSubmit: submit,
            onCancel: { if let onCancel { onCancel() } else { dismiss() } }
        )
        .settingsWorkspaceEntry()
    }

    private var usesCompactLayout: Bool {
        #if os(tvOS)
        inWorkspace
        #else
        false
        #endif
    }

    private func submit(_ pin: String) {
        guard context.matchesParentalPIN(pin) else {
            errorMessage = ProfileLockCopy.incorrectPIN
            return
        }
        errorMessage = nil
        context.onParentalUnlock()
        if let onUnlock { onUnlock() } else { dismiss() }
    }
}
#endif
