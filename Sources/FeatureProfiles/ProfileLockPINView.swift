#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct ProfileLockPINView: View {
    private let profile: Profile
    private let errorMessage: LocalizedStringResource?
    private let isSyncEnabled: Bool
    private let sequenceStep: PINSequenceStep?
    private let isSubmitting: Bool
    private let onSubmit: (String) async -> Void
    private let onCancel: () -> Void
    @Environment(\.pinProfileTransition) private var profileTransition
    @State private var submission: Task<Void, Never>?

    public init(
        profile: Profile,
        errorMessage: LocalizedStringResource?,
        isSyncEnabled: Bool,
        sequenceStep: PINSequenceStep? = nil,
        isSubmitting: Bool = false,
        onSubmit: @escaping (String) async -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.profile = profile
        self.errorMessage = errorMessage
        self.isSyncEnabled = isSyncEnabled
        self.sequenceStep = sequenceStep
        self.isSubmitting = isSubmitting
        self.onSubmit = onSubmit
        self.onCancel = onCancel
    }

    public var body: some View {
        PINEntryScaffold(
            title: ProfileLockCopy.unlockTitle,
            name: Text(verbatim: profile.name),
            showsLock: true,
            errorMessage: errorMessage,
            isSubmitting: isSubmitting || submission != nil,
            footnote: isSyncEnabled ? nil : ProfileLockCopy.lockIsDeviceOnly,
            sequenceStep: sequenceStep,
            onSubmit: { pin in
                guard submission == nil, !isSubmitting else { return }
                submission = Task {
                    await onSubmit(pin)
                    submission = nil
                }
            },
            onCancel: {
                submission?.cancel()
                onCancel()
            }
        ) {
            ProfileAvatarView(profile: profile, size: profileTransition?.avatarSize ?? PINLayout.badgeSize)
        }
        .onDisappear { submission?.cancel() }
    }
}
#endif
