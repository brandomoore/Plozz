#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct ProfileLockSetupView: View {
    private let profile: Profile
    private let offersPlexPINReuse: Bool
    private let syncEnabled: Bool
    private let validatePlexPIN: (String) async -> PlexPINValidationResult
    private let onComplete: (ProfileLock) -> Void
    private let onCancel: () -> Void

    public init(
        profile: Profile,
        offersPlexPINReuse: Bool = false,
        syncEnabled: Bool = true,
        validatePlexPIN: @escaping (String) async -> PlexPINValidationResult = {
            _ in .unavailable
        },
        onComplete: @escaping (ProfileLock) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.profile = profile
        self.offersPlexPINReuse = offersPlexPINReuse
        self.syncEnabled = syncEnabled
        self.validatePlexPIN = validatePlexPIN
        self.onComplete = onComplete
        self.onCancel = onCancel
    }

    @State private var firstEntry: String?
    @State private var errorMessage: LocalizedStringResource?
    /// SwiftUI clears the dialog binding on dismissal, but asynchronous Plex validation still
    /// needs the confirmed PIN.
    @State private var confirmedPIN: String?
    @State private var showingPlexChoice = false
    @State private var isValidatingPlexPIN = false
    @State private var plexValidationUnavailable = false
    @State private var validation: Task<Void, Never>?

    private var isConfirming: Bool { firstEntry != nil }

    public var body: some View {
        PINEntryScaffold(
            title: isConfirming
                ? ProfileLockCopy.confirm
                : (offersPlexPINReuse
                    ? ProfileLockCopy.createAlongsidePlexTitle
                    : ProfileLockCopy.createTitle),
            subtitle: isConfirming
                ? nil
                : (offersPlexPINReuse
                    ? ProfileLockCopy.createAlongsidePlexSubtitle
                    : ProfileLockCopy.createSubtitle),
            name: Text(verbatim: profile.name),
            errorMessage: errorMessage,
            isSubmitting: isValidatingPlexPIN,
            footnote: syncEnabled ? nil : ProfileLockCopy.lockIsDeviceOnly,
            onSubmit: submit,
            onCancel: {
                validation?.cancel()
                onCancel()
            }
        ) {
            ProfileAvatarView(profile: profile, size: PINLayout.badgeSize)
        }
        // Reusing the local PIN sends the digits to plex.tv, so it requires explicit
        // consent.
        .confirmationDialog(
            Text(ProfileLockCopy.usePlexPIN),
            isPresented: $showingPlexChoice,
            titleVisibility: .visible
        ) {
            Button {
                verifyAndFinishSharedPIN()
            } label: {
                Text(ProfileLockCopy.usePlexPINYes)
            }
            Button { finish(sharesWithPlex: false) } label: { Text(ProfileLockCopy.usePlexPINNo) }
            Button("Start Over", role: .cancel) {
                confirmedPIN = nil
                firstEntry = nil
            }
        } message: {
            Text(ProfileLockCopy.usePlexPINDetail)
        }
        .alert(
            Text(ProfileLockCopy.plexPINUnavailableTitle),
            isPresented: $plexValidationUnavailable
        ) {
            Button("Try Again") { verifyAndFinishSharedPIN() }
            Button("Keep Separate") { finish(sharesWithPlex: false) }
            Button("Start Over", role: .cancel) {
                confirmedPIN = nil
                firstEntry = nil
            }
        } message: {
            Text(ProfileLockCopy.plexPINUnavailableDetail)
        }
        .onDisappear { validation?.cancel() }
    }

    private func finish(sharesWithPlex: Bool) {
        guard let pin = confirmedPIN,
              let lock = ProfileLock.make(pin: pin, matchesPlexPIN: sharesWithPlex) else {
            confirmedPIN = nil
            errorMessage = ProfileLockCopy.mismatch
            firstEntry = nil
            return
        }
        confirmedPIN = nil
        showingPlexChoice = false
        onComplete(lock)
    }

    private func verifyAndFinishSharedPIN() {
        guard let pin = confirmedPIN else { return }
        showingPlexChoice = false
        isValidatingPlexPIN = true
        validation?.cancel()
        validation = Task {
            let result = await validatePlexPIN(pin)
            guard !Task.isCancelled else { return }
            isValidatingPlexPIN = false
            switch result {
            case .valid:
                finish(sharesWithPlex: true)
            case .invalid:
                confirmedPIN = nil
                firstEntry = nil
                errorMessage = ProfileLockCopy.plexPINMismatch
            case .unavailable:
                plexValidationUnavailable = true
            }
        }
    }

    private func submit(_ pin: String) {
        guard let first = firstEntry else {
            firstEntry = pin
            errorMessage = nil
            return
        }
        guard first == pin else {
            errorMessage = ProfileLockCopy.mismatch
            firstEntry = nil
            return
        }
        firstEntry = nil
        guard offersPlexPINReuse else {
            guard let lock = ProfileLock.make(pin: pin, matchesPlexPIN: false) else {
                errorMessage = ProfileLockCopy.mismatch
                return
            }
            onComplete(lock)
            return
        }
        confirmedPIN = pin
        showingPlexChoice = true
    }
}
#endif
