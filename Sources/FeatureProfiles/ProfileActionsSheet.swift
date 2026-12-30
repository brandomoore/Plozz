#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct ProfileActionsSheet: View {
    private let profile: Profile
    private let syncEnabled: Bool
    private let offersPlexPINReuse: Bool
    private let hasParentalPIN: Bool
    private let restrictedActionsSealed: Bool
    private let onEditAppearance: () -> Void
    private let onSetLock: (ProfileLock?) -> Void
    private let onSetKids: (Bool) -> Void
    private let onSetParentalPIN: (ParentalPIN?) -> Bool
    private let validatePlexPIN: (String) async -> PlexPINValidationResult
    private let onDelete: (() -> Void)?
    private let isUnlocked: Bool
    private let onUnlock: () -> Void
    private let onClose: () -> Void

    public init(
        profile: Profile,
        syncEnabled: Bool,
        offersPlexPINReuse: Bool = false,
        hasParentalPIN: Bool,
        restrictedActionsSealed: Bool,
        onEditAppearance: @escaping () -> Void,
        onSetLock: @escaping (ProfileLock?) -> Void,
        onSetKids: @escaping (Bool) -> Void,
        onSetParentalPIN: @escaping (ParentalPIN?) -> Bool = { _ in false },
        validatePlexPIN: @escaping (String) async -> PlexPINValidationResult = {
            _ in .unavailable
        },
        onDelete: (() -> Void)? = nil,
        isUnlocked: Bool = true,
        onUnlock: @escaping () -> Void = {},
        onClose: @escaping () -> Void
    ) {
        self.profile = profile
        self.syncEnabled = syncEnabled
        self.offersPlexPINReuse = offersPlexPINReuse
        self.hasParentalPIN = hasParentalPIN
        self.restrictedActionsSealed = restrictedActionsSealed
        self.onEditAppearance = onEditAppearance
        self.onSetLock = onSetLock
        self.onSetKids = onSetKids
        self.onSetParentalPIN = onSetParentalPIN
        self.validatePlexPIN = validatePlexPIN
        self.onDelete = onDelete
        self.isUnlocked = isUnlocked
        self.onUnlock = onUnlock
        self.onClose = onClose
    }

    @Environment(\.themePalette) private var palette

    private enum SetupStep: Identifiable {
        case lock
        case parental
        var id: Self { self }
    }

    @State private var setupStep: SetupStep?

    public var body: some View {
        switch setupStep {
        case .lock:
            ProfileLockSetupView(
                profile: profile,
                offersPlexPINReuse: offersPlexPINReuse,
                syncEnabled: syncEnabled,
                validatePlexPIN: validatePlexPIN,
                onComplete: { lock in
                    onSetLock(lock)
                    setupStep = nil
                },
                onCancel: { setupStep = nil }
            )
        case .parental:
            ParentalPINSetupView(
                onComplete: { pin in
                    guard onSetParentalPIN(pin) else { return false }
                    setupStep = nil
                    return true
                },
                onCancel: { setupStep = nil }
            )
        case .none:
            actionsContent
        }
    }

    @ViewBuilder
    private var actionsContent: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 28) {
            header
            ProfileActionsList(
                profile: profile,
                syncEnabled: syncEnabled,
                offersPlexPINReuse: offersPlexPINReuse,
                hasParentalPIN: hasParentalPIN,
                restrictedActionsSealed: restrictedActionsSealed,
                onEditAppearance: onEditAppearance,
                onEditLock: { setupStep = .lock },
                onCreateParentalPIN: { setupStep = .parental },
                onSetLock: onSetLock,
                onSetKids: onSetKids,
                onSetParentalPIN: onSetParentalPIN,
                validatePlexPIN: validatePlexPIN,
                onDelete: onDelete,
                isUnlocked: isUnlocked,
                onUnlock: onUnlock
            )
        }
        .frame(width: 1080, alignment: .topLeading)
        .padding(48)
        .background { AppBackground(palette: palette).ignoresSafeArea() }
        .onExitCommand(perform: onClose)
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        #else
        ZStack {
            AppBackground(palette: palette).ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    ProfileActionsList(
                        profile: profile,
                        syncEnabled: syncEnabled,
                        offersPlexPINReuse: offersPlexPINReuse,
                        hasParentalPIN: hasParentalPIN,
                restrictedActionsSealed: restrictedActionsSealed,
                        onEditAppearance: onEditAppearance,
                onEditLock: { setupStep = .lock },
                onCreateParentalPIN: { setupStep = .parental },
                        onSetLock: onSetLock,
                        onSetKids: onSetKids,
                onSetParentalPIN: onSetParentalPIN,
                        validatePlexPIN: validatePlexPIN,
                        onDelete: onDelete,
                        isUnlocked: isUnlocked,
                        onUnlock: onUnlock
                    )
                }
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.horizontal, 60)
                .padding(.vertical, 60)
            }
            .scrollClipDisabled()
        }
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        #endif
    }

    private var header: some View {
        HStack(spacing: 24) {
            ProfileAvatarView(profile: profile, size: 120)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: profile.name)
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(palette.primaryText)
                    .lineLimit(1)
                if profile.isKids || profile.isLocked {
                    HStack(spacing: 14) {
                        if profile.isLocked {
                            Label(ProfileLockCopy.title, systemImage: "lock.fill")
                        }
                        if profile.isKids {
                            Label(KidsProfileCopy.title, systemImage: "figure.and.child.holdinghands")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(palette.secondaryText)
                }
            }
            Spacer(minLength: 0)
        }
    }
}
#endif
