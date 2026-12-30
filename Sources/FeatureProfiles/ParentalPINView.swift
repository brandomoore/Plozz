#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct ParentalPINView: View {
    private let title: LocalizedStringResource
    private let destination: Profile?
    private let errorMessage: LocalizedStringResource?
    private let sequenceStep: PINSequenceStep?
    private let isCompact: Bool
    private let isSubmitting: Bool
    private let onSubmit: (String) -> Void
    private let onCancel: () -> Void
    @Environment(\.pinProfileTransition) private var profileTransition

    public init(
        title: LocalizedStringResource = KidsProfileCopy.parentalPINEnter,
        destination: Profile? = nil,
        errorMessage: LocalizedStringResource?,
        sequenceStep: PINSequenceStep? = nil,
        isCompact: Bool = false,
        isSubmitting: Bool = false,
        onSubmit: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.destination = destination
        self.errorMessage = errorMessage
        self.sequenceStep = sequenceStep
        self.isCompact = isCompact
        self.isSubmitting = isSubmitting
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    public var body: some View {
        PINEntryScaffold(
            title: title,
            name: destination.map { Text(verbatim: $0.name) } ?? Text(KidsProfileCopy.parentalPIN),
            errorMessage: errorMessage,
            isSubmitting: isSubmitting,
            sequenceStep: sequenceStep,
            isCompact: isCompact,
            onSubmit: onSubmit,
            onCancel: onCancel
        ) {
            if let destination {
                ProfileAvatarView(profile: destination, size: profileTransition?.avatarSize ?? PINLayout.badgeSize)
            } else {
                PINBadge {
                    Image(systemName: "figure.and.child.holdinghands")
                        .font(.system(size: PINLayout.badgeSize * 0.45, weight: .semibold))
                }
            }
        }
    }
}
#endif
