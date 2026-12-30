#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct ProfileActionsList: View {
    private let profile: Profile
    private let syncEnabled: Bool
    private let offersPlexPINReuse: Bool
    private let hasParentalPIN: Bool
    /// Changing the Kids flag, changing the profile lock and deleting the profile can all let a
    /// child undo restrictions from inside the profile.
    private let restrictedActionsSealed: Bool
    private let groupsActions: Bool
    private let automaticSignIn: AutomaticSignInSettings?
    private let onEditAppearance: () -> Void
    private let onEditLock: () -> Void
    private let onCreateParentalPIN: () -> Void
    private let onSetLock: (ProfileLock?) -> Void
    private let onSetKids: (Bool) -> Void
    private let onSetParentalPIN: (ParentalPIN?) -> Bool
    private let validatePlexPIN: (String) async -> PlexPINValidationResult
    private let onDelete: (() -> Void)?
    private let isUnlocked: Bool
    private let onUnlock: () -> Void

    public init(
        profile: Profile,
        syncEnabled: Bool,
        offersPlexPINReuse: Bool = false,
        hasParentalPIN: Bool,
        restrictedActionsSealed: Bool,
        groupsActions: Bool = false,
        automaticSignIn: AutomaticSignInSettings? = nil,
        onEditAppearance: @escaping () -> Void,
        onEditLock: @escaping () -> Void = {},
        onCreateParentalPIN: @escaping () -> Void = {},
        onSetLock: @escaping (ProfileLock?) -> Void,
        onSetKids: @escaping (Bool) -> Void,
        onSetParentalPIN: @escaping (ParentalPIN?) -> Bool = { _ in false },
        validatePlexPIN: @escaping (String) async -> PlexPINValidationResult = {
            _ in .unavailable
        },
        onDelete: (() -> Void)? = nil,
        isUnlocked: Bool = true,
        onUnlock: @escaping () -> Void = {}
    ) {
        self.profile = profile
        self.syncEnabled = syncEnabled
        self.offersPlexPINReuse = offersPlexPINReuse
        self.hasParentalPIN = hasParentalPIN
        self.restrictedActionsSealed = restrictedActionsSealed
        self.groupsActions = groupsActions
        self.automaticSignIn = automaticSignIn
        self.onEditAppearance = onEditAppearance
        self.onEditLock = onEditLock
        self.onCreateParentalPIN = onCreateParentalPIN
        self.onSetLock = onSetLock
        self.onSetKids = onSetKids
        self.onSetParentalPIN = onSetParentalPIN
        self.validatePlexPIN = validatePlexPIN
        self.onDelete = onDelete
        self.isUnlocked = isUnlocked
        self.onUnlock = onUnlock
    }

    @Environment(\.themePalette) private var palette
    @State private var unlocking = false
    @State private var unlockError: LocalizedStringResource?
    @State private var showingLockOptions = false
    @State private var showingKidsOptions = false
    @State private var confirmDelete = false
    /// The app's unlocked-ID set is not observable, so the sheet's initial unlock flag stays
    /// stale until the sheet is recreated.
    @State private var didUnlockHere = false

    /// Editing can remove the profile lock, so every entry point must verify the profile's own
    /// PIN, including for Kids Profiles.
    private var isSealed: Bool {
        profile.isLocked && !isUnlocked && !didUnlockHere
    }

    public var body: some View {
        Group {
            if unlocking {
                // A host already presenting a cover can silently drop another
                // modal, so keep PIN entry inline.
                ProfileActionSection(grouped: groupsActions) {
                    PINEntryScaffold(
                        title: ProfileLockCopy.unlockToEdit,
                        name: Text(verbatim: profile.name),
                        errorMessage: unlockError,
                        isCompact: true,
                        showsIdentity: false,
                        onSubmit: submitUnlock,
                        onCancel: {
                            unlocking = false; unlockError = nil
                        }
                    ) {
                        ProfileAvatarView(profile: profile, size: PINLayout.badgeSize)
                    }
                }
            } else if isSealed {
                sealedContent
            } else {
                actions
            }
        }
    }

    @ViewBuilder
    private var sealedContent: some View {
        ProfileActionSection(grouped: groupsActions) {
            actionRow(
                icon: "lock.fill",
                title: ProfileLockCopy.unlockToEdit,
                subtitle: ProfileLockCopy.unlockToEditDetail
            ) {
                unlockError = nil
                unlocking = true
            }
        }
    }

    private func submitUnlock(_ pin: String) {
        guard let lock = profile.lock, lock.matches(pin: pin) else {
            unlockError = ProfileLockCopy.incorrectPIN
            return
        }
        unlockError = nil
        unlocking = false
        didUnlockHere = true
        onUnlock()
    }

    @ViewBuilder
    private var actions: some View {
        VStack(spacing: groupsActions ? 16 : 14) {
            ProfileActionSection(grouped: groupsActions) {
                actionRow(
                    icon: "paintpalette",
                    title: "Appearance",
                    subtitle: "Name, avatar, and color",
                    action: onEditAppearance
                )
                .accessibilityIdentifier("profile.appearance")

                if !restrictedActionsSealed {
                    actionRow(
                        icon: profile.isLocked || offersPlexPINReuse
                            ? "lock.fill"
                            : "lock.open",
                        title: ProfileLockCopy.title,
                        subtitle: (!profile.isLocked && offersPlexPINReuse) ? ProfileLockCopy.plexAlreadyAsks : nil,
                        value: profile.isLocked
                            ? ProfileLockCopy.on
                            : (offersPlexPINReuse
                                ? ProfileLockCopy.plexPIN
                                : ProfileLockCopy.off)
                    ) {
                        if profile.isLocked {
                            showingLockOptions = true
                        } else {
                            onEditLock()
                        }
                    }
                    .accessibilityIdentifier("profile.lock")
                    .settingsSearchAnchor("profile-lock-entry")

                    actionRow(
                        icon: "figure.and.child.holdinghands",
                        title: KidsProfileCopy.title,
                        value: profile.isKids ? ProfileLockCopy.on : ProfileLockCopy.off
                    ) {
                        showingKidsOptions = true
                    }
                    .accessibilityIdentifier("profile.kids")
                    .settingsSearchAnchor("profile-kids")

                    if profile.isKids, !hasParentalPIN {
                        Label {
                            Text(KidsProfileCopy.kidsNeedsParentalPIN)
                                .font(.footnote)
                                .fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                        }
                        .foregroundStyle(palette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                    }
                }
            }

            if !restrictedActionsSealed {
                if let automaticSignIn {
                    ProfileActionSection(grouped: groupsActions) {
                        AutomaticSignInToggle(settings: automaticSignIn)
                            .toggleStyle(SettingsSwitchToggleStyle(flushLeading: false))
                    }
                    AutomaticSignInErrorMessage(settings: automaticSignIn)
                        .font(.footnote)
                }
                if onDelete != nil {
                    ProfileActionSection(grouped: groupsActions) {
                        deleteButton
                            .labelStyle(.titleAndIcon)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("profile.delete")
                    }
                }
            }
        }
        .confirmationDialog(
            Text(ProfileLockCopy.title),
            isPresented: $showingLockOptions,
            titleVisibility: .visible
        ) {
            Button {
                onEditLock()
            } label: {
                Text(ProfileLockCopy.editPIN)
            }
            Button(role: .destructive) {
                onSetLock(nil)
            } label: {
                Text(ProfileLockCopy.delete)
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            Text(KidsProfileCopy.title),
            isPresented: $showingKidsOptions,
            titleVisibility: .visible
        ) {
            if !hasParentalPIN {
                Button {
                    onCreateParentalPIN()
                } label: {
                    Text(KidsProfileCopy.parentalPINCreate)
                }
            }
            if profile.isKids {
                Button(role: .destructive) {
                    onSetKids(false)
                } label: {
                    Text(KidsProfileCopy.turnOff)
                }
            } else {
                Button {
                    onSetKids(true)
                } label: {
                    Text(KidsProfileCopy.turnOn)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(KidsProfileCopy.explanation)
        }
        .alert("Delete this profile?", isPresented: $confirmDelete) {
            Button("Delete Profile", role: .destructive) { onDelete?() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deleting removes this profile's preferences (theme, playback, subtitles, spoilers, trackers) and which servers it includes. Signed-in server accounts stay shared.")
        }
    }

    // MARK: Rows

    @ViewBuilder
    private var deleteButton: some View {
        #if os(tvOS)
        if groupsActions {
            Button(role: .destructive) { confirmDelete = true } label: {
                SettingsRowLabel(icon: "trash", title: "Delete Profile")
            }
            .buttonStyle(SettingsFocusButtonStyle())
        } else {
            nativeDeleteButton
        }
        #else
        nativeDeleteButton
        #endif
    }

    private var nativeDeleteButton: some View {
        Button(role: .destructive) { confirmDelete = true } label: {
            if groupsActions {
                LabeledContent {
                    EmptyView()
                } label: {
                    deleteLabel
                }
            } else {
                deleteLabel
            }
        }
    }

    private var deleteLabel: some View {
        Label {
            Text("Delete Profile")
        } icon: {
            Image(systemName: "trash")
                .frame(width: groupsActions ? SettingsRowMetrics.iconColumnWidth : nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func actionRow(
        icon: String,
        title: LocalizedStringResource,
        subtitle: LocalizedStringResource? = nil,
        value: LocalizedStringResource? = nil,
        action: @escaping () -> Void
    ) -> some View {
        #if os(iOS)
        if groupsActions {
            Button(action: action) {
                SettingsDisclosureLabel {
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(title)
                                .fixedSize(horizontal: false, vertical: true)
                            if let subtitle {
                                Text(subtitle)
                                    .font(.footnote)
                                    .settingsRowSecondary()
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } icon: {
                        Image(systemName: icon)
                            .frame(width: SettingsRowMetrics.iconColumnWidth)
                            .settingsRowIcon()
                    }
                    .labelStyle(.titleAndIcon)
                } value: {
                    if let value { Text(value) }
                }
            }
            .accessibilityElement(children: .contain)
        } else {
            focusedActionRow(icon: icon, title: title, subtitle: subtitle, value: value, action: action)
        }
        #else
        focusedActionRow(icon: icon, title: title, subtitle: subtitle, value: value, action: action)
        #endif
    }

    private func focusedActionRow(
        icon: String,
        title: LocalizedStringResource,
        subtitle: LocalizedStringResource?,
        value: LocalizedStringResource?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            SettingsRowLabel(icon: icon, title: title) {
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .settingsRowSecondary()
                        .fixedSize(horizontal: false, vertical: true)
                }
            } trailing: {
                HStack(spacing: 16) {
                    if let value {
                        Text(value)
                            .font(.subheadline)
                            .settingsRowSecondary()
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 18, weight: .semibold))
                        .settingsRowSecondary()
                }
            }
        }
        .buttonStyle(SettingsFocusButtonStyle())
    }
}

private struct ProfileActionSection<Content: View>: View {
    let grouped: Bool
    @ViewBuilder let content: Content

    var body: some View {
        if grouped {
            #if os(tvOS)
            VStack(spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(SettingsFormMetrics.pageInset)
                .settingsGroupSurface(cornerRadius: PlozzTheme.Metrics.mediumCardCornerRadius)
            #else
            SettingsSectionGroup { content }
            #endif
        } else {
            VStack(spacing: 14) { content }
        }
    }
}
#endif
