#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI
import FeatureProfiles

/// Hosts the profile picker — the "Who's watching?" screen.
///
/// Used at launch when automatic sign-in cannot restore a session and there are
/// multiple profiles or a locked profile, and from Settings → "Switch Profile".
///
/// Adding and editing happen here now, not only in Settings. This is where
/// people already are when they think about profiles, and where a household's
/// second profile actually gets made. The screens it opens are the same ones
/// Settings uses — the cosmetic editor and `ProfileLockSetupView` — so there's
/// one implementation of each, reached from two places.
struct ProfileSelectionView: View {
    @Bindable var appState: AppState
    /// `true` when there is already an active session behind the picker, so the
    /// picker can be cancelled (Settings entry); `false` at first launch.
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

    /// The profile whose actions sheet is open (Edit), held as an **id**.
    ///
    /// `.sheet(item:)` captures the value it was presented with, so holding a
    /// `Profile` here meant the sheet kept rendering the profile as it was when
    /// Edit was pressed — set a lock and the row still read "Off". The id is
    /// stable and the profile is resolved live from the observable model on every
    /// render instead.
    ///
    /// All three management sheets share ONE presentation. Stacking a
    /// `.sheet` per destination on a single view is the arrangement SwiftUI
    /// silently drops, and this view had three plus a cover.
    @State private var route: PickerRoute?
    /// A sheet to raise once the current one has actually gone.
    ///
    /// Swapping `route` straight from one case to another is a dismiss and a
    /// present in the same runloop turn — the other half of the same hazard —
    /// so hand-offs park here and `onDismiss` performs them.
    @State private var pendingRoute: PickerRoute?
    /// A management action held back until a PIN proves it's allowed, together
    /// with whose PIN that is.
    @State private var pendingAction: PendingAuthorization?
    /// Error from the last failed authorization attempt.
    @State private var authError: LocalizedStringResource?

    /// The one management sheet this view presents.
    private enum PickerRoute: Identifiable, Hashable {
        /// Held as an **id**, not a `Profile`: `.sheet(item:)` captures the value
        /// it was presented with, so a stored profile kept rendering as it was
        /// when Edit was pressed — set a lock and the row still read "Off".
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

    /// An action waiting on a PIN, and the profile whose PIN unlocks it.
    private struct PendingAuthorization: Identifiable {
        let action: ManagementAction
        let gatekeeper: Profile

        /// True when the PIN being asked for belongs to the very profile being
        /// edited — in which case the prompt needs no explanation beyond the name
        /// and avatar already on screen. Only the *add* case, where the PIN comes
        /// from some other profile, has to justify itself.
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

    /// Whether profile management is withheld right now — see
    /// `ProfilesModel.managementRequiresParentalPIN`.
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
            // Keep the outgoing PIN identity and namespace alive until its return completes.
            selectedProfileID = nil
            hasPresentedAuthorization = false
            handoffPhase = .picker
        }
    }

    private var picker: some View {
        ProfilePickerView(
            // Whoever watched on this Apple TV most recently leads the row, since
            // tvOS opens focus on the first tile and that's the likeliest pick.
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
            // Withheld inside an enforced Kids Profile: creating a profile
            // switches into it, so offering it here would let a child walk
            // straight into an unrestricted profile without the Parental PIN.
            // See `ProfilesModel.managementRequiresParentalPIN`.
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
        // tvOS Menu button: the picker is rendered as a top-level view (not a
        // sheet / NavigationStack push), so without this handler Menu falls
        // through to the system and quits the app.
        //
        // - canCancel: act like Cancel — dismiss back to the current profile.
        // - !canCancel: first launch / no active profile yet — consume the event
        //   silently so Menu can't exit the app from the mandatory picker.
        .onExitCommand {
            if presentsAuthorization {
                cancelAuthorization()
            } else if canCancel {
                appState.profileFlow.cancelProfileSelection()
            }
        }
        .plozzSheet(item: $route, onDismiss: {
            // Perform a parked hand-off only now that the previous sheet is
            // genuinely gone; doing it at the tap loses the second sheet.
            if let next = pendingRoute {
                pendingRoute = nil
                route = next
            }
        }) { destination in
            switch destination {
            case let .actions(profileID):
                // Resolved on every render so the sheet reflects edits made from
                // inside it — the lock it just set, a rename, the Kids toggle.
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
                        // Creates, switches in, and hands off to the app-level
                        // setup step — the picker is dismissed by the switch, so
                        // it can't own what comes next. The watchlist import
                        // stays deferred until setup finishes.
                        appState.createProfileForSetup(draft, isKids: isKids)
                        route = nil
                    },
                    onCancel: { route = nil }
                )
            }
        }
        .plozzFullScreenCover(item: $pendingAction, onDismiss: {
            // The authorized action was parked rather than presented from under
            // this cover; raise it now that the cover has actually gone.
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

    /// Which profile's PIN a given action needs, if any.
    ///
    /// Two different questions, and conflating them is what made the prompt read
    /// oddly ("adding or changing profiles needs the PIN from a locked profile"
    /// while editing your own):
    ///
    /// - **Editing** a profile is gated by *that profile's own* lock, inside the
    ///   actions list — the only PIN that means anything there, since editing
    ///   includes removing the lock.
    /// - **Adding** a profile has no profile to take a PIN from, and a new
    ///   profile is unrestricted — which is an escape hatch out of a Kids
    ///   Profile. So it's gated by any locked grown-up profile, but ONLY when the
    ///   household is actually using parental controls (a Kids Profile exists and
    ///   something is locked). Otherwise there's nothing to escape and the prompt
    ///   would be pure friction on the ordinary "add a second profile" case.
    private func gatekeeper(for action: ManagementAction) -> Profile? {
        switch action {
        case .edit:
            // Not gated here: `ProfileActionsList` seals a locked profile itself,
            // so every route into it — picker, Settings, either platform — is
            // covered by one rule instead of a gate per entry point.
            return nil
        case .add:
            guard householdUsesParentalControls else { return nil }
            return guardianProfile
        }
    }

    /// A locked, unrestricted profile — a grown-up's. A Kids Profile that happens
    /// to carry a lock is still a child's, so its PIN shouldn't be the key to the
    /// household.
    private var guardianProfile: Profile? {
        appState.profilesModel.profiles.first { $0.isLocked && !$0.isKids }
    }

    /// Whether the household has actually set up parental controls: a restricted
    /// profile to contain someone, and a lock to contain them with.
    private var householdUsesParentalControls: Bool {
        let profiles = appState.profilesModel.profiles
        return profiles.contains(where: \.isKids) && profiles.contains { $0.isLocked && !$0.isKids }
    }

    /// Runs a management action, asking for a PIN first when one is required.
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
        // Knowing a profile's PIN is knowing it — don't re-ask to open it later.
        appState.profileFlow.noteUnlocked(pending.gatekeeper.id)
        authError = nil
        // Parked, not presented: the cover is still on screen, and asking for a
        // sheet from under it is the arrangement SwiftUI drops. Its `onDismiss`
        // raises this once the cover is gone.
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
