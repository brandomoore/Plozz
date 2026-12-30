#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct ParentalPINSetupView: View {
    private let isReplacing: Bool
    private let onComplete: (ParentalPIN) -> Bool
    private let onCancel: () -> Void

    /// This screen does not verify the old PIN. Only allow replacement after parental
    /// authorization or from a grown-up profile the child cannot open.
    public init(
        isReplacing: Bool = false,
        onComplete: @escaping (ParentalPIN) -> Bool,
        onCancel: @escaping () -> Void
    ) {
        self.isReplacing = isReplacing
        self.onComplete = onComplete
        self.onCancel = onCancel
    }

    @State private var firstEntry: String?
    @State private var errorMessage: LocalizedStringResource?

    public var body: some View {
        PINEntryScaffold(
            title: firstEntry == nil
                ? (isReplacing
                    ? KidsProfileCopy.parentalPINChange
                    : KidsProfileCopy.parentalPINSetTitle)
                : KidsProfileCopy.parentalPINConfirmTitle,
            subtitle: firstEntry == nil ? KidsProfileCopy.parentalPINExplanation : nil,
            name: Text(KidsProfileCopy.parentalPIN),
            errorMessage: errorMessage,
            onSubmit: submit,
            onCancel: onCancel
        ) {
            PINBadge {
                Image(systemName: "figure.and.child.holdinghands")
                    .font(.system(size: PINLayout.badgeSize * 0.45, weight: .semibold))
            }
        }
    }

    private func submit(_ pin: String) {
        guard let first = firstEntry else {
            errorMessage = nil
            firstEntry = pin
            return
        }
        guard pin == first, let created = ParentalPIN.make(pin: pin) else {
            firstEntry = nil
            errorMessage = ProfileLockCopy.mismatch
            return
        }
        firstEntry = nil
        errorMessage = onComplete(created) ? nil : "Couldn't save changes"
    }
}
#endif
