#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct ProfileLockOfferView: View {
    private let profile: Profile
    private let syncEnabled: Bool
    private let validatePlexPIN: (String) async -> PlexPINValidationResult
    private let onComplete: (ProfileLock) -> Void
    private let onSkip: () -> Void
    private let onBack: (() -> Void)?
    private let onClose: (() -> Void)?

    @Environment(\.themePalette) private var palette
    @State private var isChoosingPIN = false

    public init(
        profile: Profile,
        syncEnabled: Bool,
        validatePlexPIN: @escaping (String) async -> PlexPINValidationResult = {
            _ in .unavailable
        },
        onComplete: @escaping (ProfileLock) -> Void,
        onSkip: @escaping () -> Void,
        onBack: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.profile = profile
        self.syncEnabled = syncEnabled
        self.validatePlexPIN = validatePlexPIN
        self.onComplete = onComplete
        self.onSkip = onSkip
        self.onBack = onBack
        self.onClose = onClose
    }

    public var body: some View {
        ZStack {
            AppBackground(palette: palette).ignoresSafeArea()
            if isChoosingPIN {
                ProfileLockSetupView(
                    profile: profile,
                    offersPlexPINReuse: profile.playsAsPINProtectedPlexUser,
                    syncEnabled: syncEnabled,
                    validatePlexPIN: validatePlexPIN,
                    onComplete: onComplete,
                    onCancel: { isChoosingPIN = false }
                )
            } else {
                #if os(tvOS)
                if onBack != nil || onClose != nil {
                    offer.onExitCommand(perform: onBack)
                        .modifier(ProfileSetupControls(back: onBack, close: onClose))
                } else {
                    offer
                }
                #else
                offer.toolbar {
                    if let onBack {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Back", systemImage: "chevron.backward", action: onBack)
                        }
                    }
                    if let onClose {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Close", systemImage: "xmark", action: onClose)
                        }
                    }
                }
                #endif
            }
        }
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
    }

    private var offer: some View {
        VStack(spacing: 36) {
            Spacer()

            ProfileAvatarView(profile: profile, size: avatarSize)

            VStack(spacing: 14) {
                Text(ProfileLockCopy.offerTitle)
                    .font(.largeTitle.bold())
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.center)

                Text(ProfileLockCopy.offerMessage)
                    .font(.title3)
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(.center)

                if profile.isKids {
                    Text(ProfileLockCopy.offerMessageKids)
                        .font(.callout)
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                }
            }

            Spacer()

            HStack(spacing: 24) {
                Button("No PIN", action: onSkip)
                    .plozzActionButton(role: .secondary)

                Button {
                    isChoosingPIN = true
                } label: {
                    Text(ProfileLockCopy.create)
                }
                .plozzActionButton()
            }
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 40)
        .padding(.vertical, 60)
    }

    private var avatarSize: CGFloat {
        #if os(tvOS)
        190
        #else
        128
        #endif
    }
}
#endif
