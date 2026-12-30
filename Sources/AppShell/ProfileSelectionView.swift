#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureProfiles

struct ProfileSelectionView: View {
    @Bindable var appState: AppState
    let canCancel: Bool

    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var profileIdentity
    @State private var selectedProfileID: String?
    @State private var profileOrder: [String] = []
    @State private var selectionAllowsManagement = false
    @State private var hasPresentedAuthorization = false
    @State private var handoffPhase: HandoffPhase = .picker
    @State private var handoffID = UUID()
    private var handoffAnimation: Animation? { reduceMotion ? nil : .smooth(duration: 0.48) }

    private enum HandoffPhase {
        case picker, clearing, moving, settled, returning, revealing

        var pinOwnsIdentity: Bool { self == .moving || self == .settled }
    }

    private var presentsAuthorization: Bool {
        selectedProfileID != nil && (hasPresentedAuthorization
            || appState.profileFlow.pendingLockedProfile != nil
            || appState.profileFlow.pendingParentalSwitch != nil
            || appState.plexHomeUsers.pendingPlexPINRequest != nil)
    }

    private var selectedProfile: Profile? {
        appState.profilesModel.profiles.first { $0.id == selectedProfileID }
    }

    private var displayedProfiles: [Profile] {
        let recent = appState.profilesModel.profilesByRecency
        let byID = Dictionary(uniqueKeysWithValues: recent.map { ($0.id, $0) })
        let retainedIDs = Set(profileOrder)
        return profileOrder.compactMap { byID[$0] } + recent.filter { !retainedIDs.contains($0.id) }
    }

    /// SwiftUI captures the item when presenting a sheet. Store the profile ID and resolve it
    /// live so changes to the lock appear while the sheet is open.
    @State private var route: PickerRoute?
    @State private var pendingRoute: PickerRoute?
    @State private var pendingAction: PendingAuthorization?
    @State private var authError: LocalizedStringResource?

    private enum PickerRoute: Identifiable, Hashable {
        case actions(String)
        case editingCosmetics(String)
        case creating(isKids: Bool)

        var id: String {
            switch self {
            case let .actions(id): "actions-\(id)"
            case let .editingCosmetics(id): "editing-\(id)"
            case let .creating(isKids): isKids ? "creating-kids" : "creating"
            }
        }
    }

    private enum ManagementAction {
        case add(isKids: Bool)
        case edit(Profile)
    }

    private struct PendingAuthorization: Identifiable {
        let action: ManagementAction
        let gatekeeper: Profile

        var isEditingGatekeeper: Bool {
            if case let .edit(profile) = action { return profile.id == gatekeeper.id }
            return false
        }

        var id: String {
            switch action {
            case let .add(isKids): return "add.\(isKids)"
            case let .edit(profile): return "edit.\(profile.id)"
            }
        }
    }

    private var managementGated: Bool {
        selectedProfileID == nil
            ? appState.profileFlow.managementRequiresParentalPIN : !selectionAllowsManagement
    }

    var body: some View {
        ZStack {
            picker
                .disabled(presentsAuthorization)
                .accessibilityHidden(presentsAuthorization)
            if presentsAuthorization && handoffPhase != .picker && handoffPhase != .revealing {
                ProfileAccessGateView(appState: appState, selectedProfile: selectedProfile) {
                    cancelAuthorization()
                }
                .environment(\.pinProfileTransition, selectedProfile.map {
                    PINProfileTransition(
                        profileID: $0.id, namespace: profileIdentity, avatarSize: ProfilePickerView.avatarSize,
                        nameFont: ProfilePickerView.nameFont,
                        isSource: handoffPhase.pinOwnsIdentity, isIdentitySettled: handoffPhase == .settled
                    )
                })
                .disabled(!handoffPhase.pinOwnsIdentity)
                .accessibilityHidden(!handoffPhase.pinOwnsIdentity)
                .transition(.identity)
                .zIndex(1)
            }
        }
        .onChange(of: presentsAuthorization) { _, presented in
            if presented {
                hasPresentedAuthorization = true
                beginHandoff()
            }
        }
        .onExitCommand {
            if presentsAuthorization { cancelAuthorization() }
        }
        .onChange(of: appState.profileFlow.profilePickerSelectionID) { _, selection in
            if selection == nil, handoffPhase != .returning, handoffPhase != .revealing {
                selectedProfileID = nil
                hasPresentedAuthorization = false
                handoffID = UUID()
                handoffPhase = .picker
            }
        }
        .onDisappear {
            handoffID = UUID()
            if !appState.profileFlow.isChoosingProfile {
                appState.profileFlow.finishProfilePickerPresentation()
            }
        }
    }

    private func beginHandoff() {
        let requestID = UUID()
        handoffID = requestID
        if reduceMotion {
            handoffPhase = .settled
            return
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2), completionCriteria: .removed) {
            handoffPhase = .clearing
        } completion: {
            guard handoffID == requestID, presentsAuthorization, handoffPhase == .clearing else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.48), completionCriteria: .removed) {
                handoffPhase = .moving
            } completion: {
                guard handoffID == requestID, presentsAuthorization, handoffPhase == .moving else { return }
                handoffPhase = .settled
            }
        }
    }

    private func cancelAuthorization() {
        guard handoffPhase != .returning, handoffPhase != .revealing else { return }
        let requestID = UUID()
        handoffID = requestID
        if reduceMotion {
            appState.profileFlow.cancelPickerAuthorization()
            selectedProfileID = nil
            hasPresentedAuthorization = false
            handoffPhase = .picker
            return
        }
        withAnimation(handoffAnimation, completionCriteria: .logicallyComplete) {
            handoffPhase = .returning
            appState.profileFlow.cancelPickerAuthorization()
        } completion: {
            guard handoffID == requestID, handoffPhase == .returning else { return }
            revealPicker(after: requestID)
        }
    }

    private func revealPicker(after requestID: UUID) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2), completionCriteria: .removed) {
            handoffPhase = .revealing
        } completion: {
            guard handoffID == requestID, handoffPhase == .revealing else { return }
            selectedProfileID = nil
            hasPresentedAuthorization = false
            handoffPhase = .picker
        }
    }

    private var picker: some View {
        ProfilePickerView(
            profiles: displayedProfiles,
            activeProfileID: appState.profilesModel.activeProfileID,
            onSelect: { profile in
                profileOrder = displayedProfiles.map(\.id)
                selectionAllowsManagement = !appState.profileFlow.managementRequiresParentalPIN
                selectedProfileID = profile.id
                hasPresentedAuthorization = false
                handoffPhase = .picker
                appState.profileFlow.selectProfileFromPicker(to: profile.id)
            },
            // Creating a profile switches into it, so an ungated Add action lets a
            // child leave a restricted profile without the parental PIN.
            onAddProfile: managementGated ? nil : { request(.add(isKids: false)) },
            onEditProfile: managementGated ? nil : { request(.edit($0)) },
            onAddKidsProfile: managementGated ? nil : { request(.add(isKids: true)) },
            onCancel: canCancel ? { appState.profileFlow.cancelProfileSelection() } : nil,
            onOpenSettings: { appState.profileFlow.requestSettingsFromProfileSelection() },
            showsPINLock: appState.accountsProviders.profileShowsPINLock,
            identityNamespace: profileIdentity,
            isCovered: handoffPhase != .picker && handoffPhase != .revealing,
            isClearingForHandoff: handoffPhase != .picker && handoffPhase != .revealing,
            isIdentitySource: !handoffPhase.pinOwnsIdentity
        )
        .onExitCommand {
            if presentsAuthorization {
                cancelAuthorization()
            } else if canCancel {
                appState.profileFlow.cancelProfileSelection()
            }
        }
        .plozzSheet(item: $route, onDismiss: {
            if let next = pendingRoute {
                pendingRoute = nil
                route = next
            }
        }) { destination in
            switch destination {
            case let .actions(profileID):
                if let profile = appState.profilesModel.profiles.first(where: { $0.id == profileID }) {
                    ProfileActionsSheet(
                        profile: profile,
                        syncEnabled: SyncSetupFeatureFlag().isEnabled,
                        offersPlexPINReuse: profile.playsAsPINProtectedPlexUser,
                        hasParentalPIN: appState.profilesModel.parentalPIN != nil,
                        restrictedActionsSealed: managementGated,
                        onEditAppearance: {
                            pendingRoute = .editingCosmetics(profile.id)
                            route = nil
                        },
                        onSetLock: { appState.setLock($0, forProfile: profile.id) },
                        onSetKids: { appState.setKidsProfile($0, forProfile: profile.id) },
                        onSetParentalPIN: { appState.profilesModel.setParentalPIN($0) },
                        validatePlexPIN: {
                            await appState.plexHomeUsers.validatePlexPIN(
                                $0,
                                forProfile: profile.id
                            )
                        },
                        onDelete: appState.profilesModel.profiles.count < 2 ? nil : {
                            appState.profileFlow.removeProfile(id: profile.id)
                            route = nil
                        },
                        isUnlocked: appState.profileFlow.isUnlockedThisRun(profile.id),
                        onUnlock: { appState.profileFlow.noteUnlocked(profile.id) },
                        onClose: { route = nil }
                    )
                }
            case let .editingCosmetics(profileID):
                if let profile = appState.profilesModel.profiles.first(where: { $0.id == profileID }) {
                    ProfileEditorView(
                        editingProfile: profile,
                        canDelete: appState.profilesModel.profiles.count > 1,
                        photoSourceAccounts: profile.id == appState.profilesModel.activeProfileID
                            ? appState.accountsProviders.navigationAccounts : [],
                        plexHomeUsersFetcher: { await appState.plexHomeUsers.plexHomeUsers(forAccountID: $0) },
                        onSave: { appState.profileFlow.saveProfile($0); route = nil },
                        onLiveChange: { appState.profileFlow.updateProfileCosmetics($0) },
                        onDelete: {
                            appState.profileFlow.removeProfile(id: profile.id)
                            route = nil
                        },
                        onCancel: { route = nil }
                    )
                }
            case let .creating(isKids):
                ProfileEditorView(
                    canDelete: false,
                    photoSourceAccounts: [],
                    existingColorIndices: appState.profilesModel.profiles.map(\.colorIndex),
                    existingEmojiAvatars: appState.profilesModel.profiles.compactMap(\.avatarEmoji),
                    plexHomeUsersFetcher: { await appState.plexHomeUsers.plexHomeUsers(forAccountID: $0) },
                    isSetupStep: true,
                    onSave: { draft in
                        appState.createProfileForSetup(draft, isKids: isKids)
                        route = nil
                    },
                    onCancel: { route = nil }
                )
            }
        }
        .plozzFullScreenCover(item: $pendingAction, onDismiss: {
            if let next = pendingRoute {
                pendingRoute = nil
                route = next
            }
        }) { pending in
            PINEntryScaffold(
                title: ProfileLockCopy.manageTitle,
                subtitle: ProfileLockCopy.manageSubtitle,
                name: Text(verbatim: pending.gatekeeper.name),
                errorMessage: authError,
                onSubmit: { submitAuthorization($0, pending: pending) },
                onCancel: { pendingAction = nil; authError = nil; pendingRoute = nil }
            ) {
                ProfileAvatarView(profile: pending.gatekeeper, size: PINLayout.badgeSize)
            }
        }
    }


    // MARK: Authorization

    private func gatekeeper(for action: ManagementAction) -> Profile? {
        switch action {
        case .edit:
            return nil
        case .add:
            guard householdUsesParentalControls else { return nil }
            return guardianProfile
        }
    }

    private var guardianProfile: Profile? {
        appState.profilesModel.profiles.first { $0.isLocked && !$0.isKids }
    }

    private var householdUsesParentalControls: Bool {
        let profiles = appState.profilesModel.profiles
        return profiles.contains(where: \.isKids) && profiles.contains { $0.isLocked && !$0.isKids }
    }

    private func request(_ action: ManagementAction) {
        guard let gate = gatekeeper(for: action) else {
            perform(action)
            return
        }
        authError = nil
        pendingAction = PendingAuthorization(action: action, gatekeeper: gate)
    }

    private func submitAuthorization(_ pin: String, pending: PendingAuthorization) {
        guard let lock = pending.gatekeeper.lock, lock.matches(pin: pin) else {
            authError = ProfileLockCopy.incorrectPIN
            return
        }
        appState.profileFlow.noteUnlocked(pending.gatekeeper.id)
        authError = nil
        pendingRoute = route(for: pending.action)
        pendingAction = nil
    }

    private func perform(_ action: ManagementAction) {
        route = route(for: action)
    }

    private func route(for action: ManagementAction) -> PickerRoute {
        switch action {
        case let .add(isKids): .creating(isKids: isKids)
        case let .edit(profile): .actions(profile.id)
        }
    }
}

#endif
