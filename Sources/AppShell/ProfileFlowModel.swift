import Foundation
import Observation
import AppRuntime
import CoreModels
import CoreNetworking
import CoreUI
import FeatureMusic
import FeatureProfiles

@MainActor
@Observable
public final class ProfileFlowModel {
    public private(set) var isChoosingProfile = false
    public private(set) var profilePickerSelectionID: String?
    public var profilePickerOwnsAuthorization: Bool { profilePickerSelectionID != nil }
    public var isPresentingProfileSelection: Bool {
        isChoosingProfile || (profilePickerOwnsAuthorization && (
            pendingLockedProfile != nil || pendingParentalSwitch != nil
                || plexHomeUsers.pendingPlexPINRequest != nil
        ))
    }
    public private(set) var isProfileSelectionCancelable = false
    public private(set) var foregroundLockedProfileID: String?
    public var isForegroundLocked: Bool { foregroundLockedProfileID != nil }
    public var foregroundReturnDelay: TimeInterval? {
        ProfileReturnPolicy.delay(
            for: profilesModel.profiles,
            automaticallySignIn: plexHomeUsers.automaticallySignIn
        )
    }
    public private(set) var pendingSettingsProfileID: String?
    @ObservationIgnored private var settingsSelectionProfileID: String?
    public private(set) var isPickingAppearanceForNewProfile = false

    public private(set) var pendingSetupProfile: Profile?
    private(set) var setupStep: ProfileSetupCheckpoint = .details
    private(set) var setupVisit = UUID()
    @ObservationIgnored private var setupSelectionGeneration = 0
    private(set) var usesSetupLibraryManagement = false
    public private(set) var pendingLockOfferProfile: Profile?

    @ObservationIgnored private let profilesModel: ProfilesModel
    @ObservationIgnored private let accountsProviders: AccountsProvidersModel
    @ObservationIgnored private let plexHomeUsers: PlexHomeUsersModel
    @ObservationIgnored private let profileSettings: ProfileSettingsModel
    @ObservationIgnored private let audioController: AudioPlaybackController
    @ObservationIgnored private let appearanceSetupStore:
        any ProfileAppearanceSetupStoring
    @ObservationIgnored private let setupCheckpoints: ProfileSetupCheckpointStore
    @ObservationIgnored private let updateTrackersForActiveProfile: @MainActor () async -> Void
    @ObservationIgnored private let discardWatchReconciler: @MainActor (String) -> Void
    @ObservationIgnored private let removeMediaAliases: @MainActor (String) -> Void
    @ObservationIgnored private let activateUniversalWatchlist:
        @MainActor () -> Void

    public init(
        profilesModel: ProfilesModel,
        accountsProviders: AccountsProvidersModel,
        plexHomeUsers: PlexHomeUsersModel,
        profileSettings: ProfileSettingsModel,
        audioController: AudioPlaybackController,
        appearanceSetupStore: any ProfileAppearanceSetupStoring =
            ProfileAppearanceSetupStore(),
        setupCheckpoints: ProfileSetupCheckpointStore = .init(),
        updateTrackersForActiveProfile: @escaping @MainActor () async -> Void,
        discardWatchReconciler: @escaping @MainActor (String) -> Void,
        removeMediaAliases: @escaping @MainActor (String) -> Void = { _ in },
        activateUniversalWatchlist: @escaping @MainActor () -> Void = {}
    ) {
        self.profilesModel = profilesModel
        self.accountsProviders = accountsProviders
        self.plexHomeUsers = plexHomeUsers
        self.profileSettings = profileSettings
        self.audioController = audioController
        self.appearanceSetupStore = appearanceSetupStore
        self.setupCheckpoints = setupCheckpoints
        self.updateTrackersForActiveProfile = updateTrackersForActiveProfile
        self.discardWatchReconciler = discardWatchReconciler
        self.removeMediaAliases = removeMediaAliases
        self.activateUniversalWatchlist = activateUniversalWatchlist
    }

    // MARK: Launch picker lifecycle (driven by AppState bootstrap / onboarding)

    public func prepareLaunchPicker() {
        clearSettingsEntry()
        let restored = plexHomeUsers.restoreAutomaticSignInAtLaunch()
        isChoosingProfile = !restored && (
            activeProfileAwaitsUnlock || profilesModel.profiles.count > 1
        )
        isProfileSelectionCancelable = false
    }

    public func setAutomaticallySignIn(_ enabled: Bool) {
        plexHomeUsers.setAutomaticallySignIn(
            enabled,
            profileIsUnlocked: !activeProfileAwaitsUnlock && !isChoosingProfile
        )
    }

    public func dismissPicker() {
        clearSettingsEntry()
        isChoosingProfile = false
        profilePickerSelectionID = nil
    }

    @discardableResult
    public func finishPickingAppearanceForNewProfile() -> Bool {
        guard isPickingAppearanceForNewProfile else { return false }
        isPickingAppearanceForNewProfile = false
        appearanceSetupStore.markCompleted(profileID: profilesModel.activeProfileID)
        return true
    }

    public var hasResumableSetup: Bool {
        let active = profilesModel.activeProfile
        return active.needsSetup || setupCheckpoints.firstUnfinished(for: active.id) != nil
            || appearanceSetupStore.isPending(profileID: active.id)
    }

    // MARK: Profiles

    public func requestProfileSelection() {
        clearSettingsEntry()
        profilePickerSelectionID = nil
        isProfileSelectionCancelable = !isForegroundLocked
        isChoosingProfile = true
    }

    public func cancelProfileSelection() {
        guard isProfileSelectionCancelable, !isForegroundLocked else { return }
        clearSettingsEntry()
        isChoosingProfile = false
        profilePickerSelectionID = nil
    }

    public func selectProfileFromPicker(to id: String) {
        if id == profilesModel.activeProfileID, isChoosingProfile, isProfileSelectionCancelable,
           !isForegroundLocked, !activeProfileAwaitsUnlock, parentalFallThrough == nil,
           pendingLockedProfile == nil, pendingParentalSwitch == nil,
           plexHomeUsers.pendingPlexPINRequest == nil, !accountsProviders.activeProfileAwaitsIdentity {
            cancelProfileSelection()
            return
        }
        cancelProfileLockPrompt()
        cancelParentalSwitch()
        switchProfile(to: id)
        profilePickerSelectionID = id
    }

    public func cancelPickerAuthorization() {
        if isForegroundLocked {
            cancelForegroundProfileSelection()
        } else if pendingParentalSwitch != nil {
            cancelParentalSwitch()
        } else if pendingLockedProfile != nil {
            cancelProfileLockPrompt()
        } else {
            plexHomeUsers.cancelPlexPIN()
        }
        isChoosingProfile = true
    }

    public func finishProfilePickerPresentation() {
        profilePickerSelectionID = nil
    }

    public func lockForForegroundIfNeeded() {
        if isForegroundLocked {
            cancelForegroundProfileSelection()
            return
        }
        guard !isChoosingProfile || isProfileSelectionCancelable,
              pendingSetupProfile == nil, !hasResumableSetup,
              foregroundReturnDelay != nil else { return }
        foregroundLockedProfileID = profilesModel.activeProfileID
        cancelForegroundProfileSelection()
    }

    public var canFinishForegroundUnlock: Bool {
        isForegroundLocked && !isChoosingProfile
            && pendingLockedProfile == nil && pendingParentalSwitch == nil
            && plexHomeUsers.pendingPlexPINRequest == nil
            && !activeProfileAwaitsUnlock
    }

    public func finishForegroundUnlockIfReady() {
        guard canFinishForegroundUnlock else { return }
        foregroundLockedProfileID = nil
    }

    public func cancelForegroundProfileSelection() {
        guard isForegroundLocked else { return }
        profilePickerSelectionID = nil
        profilesModel.forgetProfileUnlock(profilesModel.activeProfileID)
        cancelProfileLockPrompt()
        cancelParentalSwitch()
        plexHomeUsers.suspendProfileAccessForForeground()
        isChoosingProfile = true
        isProfileSelectionCancelable = false
    }

    public func requestSettingsFromProfileSelection() {
        guard isChoosingProfile else {
            PlozzLog.app.error("Ignoring Settings entry outside the profile picker")
            return
        }
        clearSettingsEntry()
        profilePickerSelectionID = nil
        let id = profilesModel.activeProfileID
        if isProfileSelectionCancelable, !isForegroundLocked, !activeProfileAwaitsUnlock, parentalFallThrough == nil {
            pendingSettingsProfileID = id
            isChoosingProfile = false
        } else {
            settingsSelectionProfileID = id
            requestProfileSwitch(to: id)
        }
    }

    public func consumeSettingsEntry(for profileID: String) {
        guard pendingSettingsProfileID == profileID, profilesModel.activeProfileID == profileID else {
            PlozzLog.app.error("Ignoring Settings entry for a superseded profile")
            return
        }
        pendingSettingsProfileID = nil
    }

    private func clearSettingsEntry() {
        settingsSelectionProfileID = nil
        pendingSettingsProfileID = nil
    }

    public private(set) var pendingLockedProfile: Profile? {
        didSet { profileLockRequestID = UUID() }
    }
    @ObservationIgnored private var profileLockRequestID = UUID()
    public private(set) var profileLockError: LocalizedStringResource?

    public private(set) var pendingParentalSwitch: Profile?
    /// Deleting a Kids Profile can already make an adult profile active. Keep the child's exit
    /// gate through cancellation so Cancel cannot expose the fallback.
    public private(set) var parentalFallThrough: Profile?
    public private(set) var parentalPINError: LocalizedStringResource?

    public var managementRequiresParentalPIN: Bool {
        profilesModel.managementRequiresParentalPIN || parentalFallThrough != nil
    }

    @ObservationIgnored
    private var plexOnboardingSelection: (id: String, onActivated: @MainActor () -> Void)?

    public func switchProfileForPlexOnboarding(to id: String, onActivated: @escaping @MainActor () -> Void) {
        clearSettingsEntry()
        plexOnboardingSelection = (id, onActivated)
        requestProfileSwitch(to: id)
    }

    public func switchProfile(to id: String) {
        clearSettingsEntry()
        plexOnboardingSelection = nil
        requestProfileSwitch(to: id)
    }

    private func requestProfileSwitch(to id: String) {
        guard let target = profilesModel.profiles.first(where: { $0.id == id }) else {
            performSwitch(to: id, reason: "switchProfile-unknown")
            return
        }
        if profilesModel.requiresParentalPIN(
            switchingFrom: parentalFallThrough ?? profilesModel.activeProfile,
            to: target
        ) {
            parentalPINError = nil
            pendingParentalSwitch = target
            return
        }
        continueSwitch(to: target)
    }

    private func continueSwitch(to target: Profile) {
        if target.isLocked,
           target.id != profilesModel.activeProfileID || !profilesModel.isProfileUnlocked(target.id) {
            profileLockError = nil
            pendingLockedProfile = target
            return
        }
        performSwitch(to: target.id, reason: "continueSwitch")
    }

    @discardableResult
    public func submitParentalPIN(_ pin: String) -> Bool {
        guard let target = pendingParentalSwitch else { return false }
        guard profilesModel.matchesParentalPIN(pin) else {
            parentalPINError = ProfileLockCopy.incorrectPIN
            return false
        }
        pendingParentalSwitch = nil
        parentalPINError = nil
        continueSwitch(to: target)
        return true
    }

    public func cancelParentalSwitch() {
        clearSettingsEntry()
        plexOnboardingSelection = nil
        pendingParentalSwitch = nil
        parentalPINError = nil
    }

    /// Wait for both Plex and tracker credentials to switch before importing, or the previous
    /// viewer's watchlist can be written to the new profile.
    private func performSwitch(to id: String, reason: String, unlocking lock: ProfileLock? = nil) {
        let opensSettings = settingsSelectionProfileID == id
        clearSettingsEntry()
        let onboarding = plexOnboardingSelection?.id == id ? plexOnboardingSelection : nil
        plexOnboardingSelection = nil
        if foregroundLockedProfileID == id, profilesModel.activeProfileID == id, onboarding == nil {
            if let lock, profilesModel.activeProfile.lock == lock { profilesModel.noteProfileUnlocked(id) }
            plexHomeUsers.resumeProfileAccessAfterForegroundSelection()
            isChoosingProfile = false
            if opensSettings { pendingSettingsProfileID = id }
            return
        }
        let before = profilesModel.activeProfileID
        profilesModel.select(id)
        HandoffDiagnostics.emit(
            "profile SWITCH via=" + reason + " to=" + id + " from=" + before
                + " landed=" + profilesModel.activeProfileID
        )
        // A peer can delete the chosen profile before the tap, making selection a no-op.
        // Confirm the switch before releasing the parental gate.
        guard profilesModel.activeProfileID == id else { return }
        if pendingSetupProfile?.id == id, before != id {
            setupSelectionGeneration = profilesModel.selectionGeneration
        }
        if let prior = pendingSetupProfile, prior.id != id {
            pendingSetupProfile = nil
            if onboarding != nil, profilesModel.activeProfile.needsSetup {
                presentSetup(for: profilesModel.activeProfile, at: .libraries, managesLibraries: true)
            }
        }
        if onboarding != nil {
            if profilesModel.activeProfile.needsSetup { appearanceSetupStore.markPending(profileID: id) }
            profileAwaitingAppearancePick = nil
            profileAwaitingLockOffer = nil
            pendingLockOfferProfile = nil
            isPickingAppearanceForNewProfile = false
        }
        if let lock, profilesModel.activeProfile.lock == lock { profilesModel.noteProfileUnlocked(id) }
        plexHomeUsers.beginExplicitProfileActivation()
        audioController.stop()
        parentalFallThrough = nil
        rebuildSettingsModels()
        accountsProviders.reloadAccounts()
        isChoosingProfile = false
        if opensSettings { pendingSettingsProfileID = id }
        if onboarding == nil || lock?.matchesPlexPIN == true {
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }
        if onboarding == nil { resumeSetupIfNeeded() }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.updateTrackersForActiveProfile()
            guard self.profilesModel.activeProfileID == id else { return }
            self.activateUniversalWatchlist()
        }
        onboarding?.onActivated()
    }

    @discardableResult
    public func submitProfileLockPIN(_ pin: String) async -> Bool {
        guard let profile = pendingLockedProfile, let lock = profile.lock else { return false }
        let requestID = profileLockRequestID
        let selection = profilesModel.selectionGeneration
        let matches = await lock.matchesOffMainActor(pin: pin)
        guard !Task.isCancelled, profileLockRequestID == requestID,
              profilesModel.selectionGeneration == selection else { return false }
        guard profilesModel.profiles.first(where: { $0.id == profile.id })?.lock == lock else {
            profileLockError = ProfileLockCopy.profileChanged
            return false
        }
        guard matches else {
            profileLockError = ProfileLockCopy.incorrectPIN
            return false
        }
        pendingLockedProfile = nil
        profileLockError = nil

        if lock.matchesPlexPIN {
            plexHomeUsers.prefillPlexPIN(pin, forProfile: profile.id)
        }
        performSwitch(to: profile.id, reason: "lockPIN", unlocking: lock)
        return true
    }

    public func cancelProfileLockPrompt() {
        clearSettingsEntry()
        plexOnboardingSelection = nil
        pendingLockedProfile = nil
        profileLockError = nil
        if isForegroundLocked { isChoosingProfile = true }
    }

    public var activeProfileAwaitsUnlock: Bool {
        let active = profilesModel.activeProfile
        return active.isLocked && !profilesModel.isProfileUnlocked(active.id)
            && !plexHomeUsers.isAutomaticallySignedIn(active)
    }

    public func isUnlockedThisRun(_ id: String) -> Bool {
        profilesModel.isProfileUnlocked(id)
    }

    public func noteUnlocked(_ id: String) {
        profilesModel.noteProfileUnlocked(id)
    }

    public func forgetUnlock(for id: String) {
        profilesModel.forgetProfileUnlock(id)
    }

    public func saveProfile(_ draft: ProfileDraft) {
        if let id = draft.id {
            if var profile = profilesModel.profiles.first(where: { $0.id == id }) {
                profile.name = draft.name
                profile.avatarSymbol = draft.avatarSymbol
                profile.colorIndex = draft.colorIndex
                profile.linkedAccountID = draft.linkedAccountID
                profile.plexHomeUserID = draft.plexHomeUserID
                profile.plexHomeUserName = draft.plexHomeUserName
                profile.plexHomeUserAccountID = draft.plexHomeUserAccountID
                profile.plexHomeUserRequiresPIN = draft.plexHomeUserRequiresPIN
                profile.plexHomeUserAvatarURL = draft.plexHomeUserAvatarURL
                profile.plexHomeUserBindings = draft.plexHomeUserBindings
                draft.applyAvatar(to: &profile)
                profilesModel.update(profile)
            }
            if !draft.activeAccountIDs.isEmpty {
                profilesModel.setActiveAccountIDs(draft.activeAccountIDs, for: id)
            }
            if id == profilesModel.activeProfileID {
                rebuildSettingsModels()
                Task { await updateTrackersForActiveProfile() }
                accountsProviders.reloadAccounts()
                activateUniversalWatchlist()
                plexHomeUsers.ensurePlexIdentityForActiveProfile()
            }
        } else {
            let created = profilesModel.add(
                name: draft.name,
                avatarSymbol: draft.avatarSymbol,
                colorIndex: draft.colorIndex,
                linkedAccountID: draft.linkedAccountID,
                activeAccountIDs: draft.activeAccountIDs,
                plexHomeUserID: draft.plexHomeUserID,
                plexHomeUserName: draft.plexHomeUserName,
                plexHomeUserAccountID: draft.plexHomeUserAccountID,
                plexHomeUserRequiresPIN: draft.plexHomeUserRequiresPIN,
                plexHomeUserAvatarURL: draft.plexHomeUserAvatarURL,
                plexHomeUserBindings: draft.plexHomeUserBindings,
                avatarImageURL: draft.avatarImageURL,
                avatarPhotoSource: draft.avatarPhotoSource,
                avatarEmoji: draft.avatarEmoji,
                avatarEmojiColorIndex: draft.avatarEmojiColorIndex,
                avatarPhotoDeclined: draft.declinesServerPhoto
            )
            audioController.stop()
            appearanceSetupStore.markPending(profileID: created.id)
            profilesModel.select(created.id)
            rebuildSettingsModels()
            Task { await updateTrackersForActiveProfile() }
            accountsProviders.reloadAccounts()
            activateUniversalWatchlist()
            isChoosingProfile = false
            isPickingAppearanceForNewProfile = true
        }
    }

    public func updateProfileCosmetics(_ draft: ProfileDraft) {
        guard let id = draft.id,
              var profile = profilesModel.profiles.first(where: { $0.id == id }) else { return }
        let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { profile.name = draft.name }
        profile.avatarSymbol = draft.avatarSymbol
        profile.colorIndex = draft.colorIndex
        draft.applyAvatar(to: &profile)
        profilesModel.update(profile)
    }

    @discardableResult
    public func createProfileForSetup(_ draft: ProfileDraft, isKids: Bool) -> Profile {
        let configured = profilesModel.addAwaitingSetup(
            draft,
            isKids: isKids
        )
        guard (try? profilesModel.confirmPersistedProfile(configured)) != nil else {
            PlozzLog.auth.error("Could not save the new profile for setup")
            return configured
        }
        appearanceSetupStore.markPending(profileID: configured.id)
        presentSetup(for: configured, at: .source)
        performSwitch(to: configured.id, reason: "createForSetup")
        HandoffDiagnostics.emit(
            "profile CREATE new=" + configured.id
                + " active=" + profilesModel.activeProfileID
                + " ns=" + (profilesModel.activeNamespace ?? "ROOT")
                + " owner=" + (profilesModel.rootNamespaceOwnerID ?? "nil")
        )
        return configured
    }

    public func resumeSetupIfNeeded(manualICloudSetup: Bool = false) {
        guard !isChoosingProfile, !isForegroundLocked, !activeProfileAwaitsUnlock,
              pendingLockedProfile == nil, pendingParentalSwitch == nil,
              pendingSetupProfile == nil, plexHomeUsers.pendingPlexUserSelection == nil else { return }
        let active = profilesModel.activeProfile
        let saved = setupCheckpoints.firstUnfinished(for: active.id)
        if canEditSetupSource, !setupCheckpoints.stagedPlexAccounts(for: active.id).isEmpty {
            presentSetup(for: active, at: .source)
        } else if active.needsSetup {
            appearanceSetupStore.markPending(profileID: active.id)
            let needsSource = canEditSetupSource && profilesModel.storedActiveAccountIDs(for: active.id) == []
            presentSetup(for: active, at: needsSource ? .source : .libraries,
                         managesLibraries: !needsSource && (saved == nil || !canEditSetupSource))
        } else if let saved {
            presentSetup(for: active, at: saved)
        } else if manualICloudSetup {
            presentSetup(for: active, at: .libraries, managesLibraries: true)
        } else if appearanceSetupStore.isPending(profileID: active.id) {
            presentSetup(for: active, at: .theme, managesLibraries: true)
        }
    }

    private func presentSetup(for profile: Profile, at step: ProfileSetupCheckpoint, managesLibraries: Bool = false) {
        pendingSetupProfile = profile
        setupSelectionGeneration = profilesModel.selectionGeneration
        usesSetupLibraryManagement = managesLibraries
        showSetupStep(step, for: profile.id)
    }

    func ownsSetup(for id: String, visit: UUID) -> Bool {
        pendingSetupProfile?.id == id && profilesModel.activeProfileID == id && visit == setupVisit
            && setupSelectionGeneration == profilesModel.selectionGeneration
            && !isChoosingProfile && !isForegroundLocked && !activeProfileAwaitsUnlock
            && pendingLockedProfile == nil && pendingParentalSwitch == nil
            && plexHomeUsers.pendingPlexPINRequest == nil
    }

    var canEditSetupSource: Bool {
        profilesModel.sourceMembershipsPrepared && !managementRequiresParentalPIN
            && !profilesModel.unconfirmedAccountSelectionProfileIDs.contains(profilesModel.activeProfileID)
            && profilesModel.storedActiveAccountIDs(for: profilesModel.activeProfileID) != nil
    }

    func showSetupStep(_ step: ProfileSetupCheckpoint, for id: String) {
        guard pendingSetupProfile?.id == id else { return }
        setupStep = step
        setupVisit = UUID()
        setupCheckpoints.recordReached(step, for: id)
    }

    func pauseSetupAtProfilePicker(for id: String, visit: UUID) {
        guard ownsSetup(for: id, visit: visit) else { return }
        pendingSetupProfile = nil
        requestProfileSelection()
        isProfileSelectionCancelable = false
    }

    func clearSetupAfterReset(for ids: [String]) {
        for id in ids {
            setupCheckpoints.clear(for: id)
            appearanceSetupStore.markCompleted(profileID: id)
        }
        pendingSetupProfile = nil
        setupVisit = UUID()
    }

    public func completeSetup(for id: String) {
        pendingSetupProfile = nil
        guard profilesModel.finishSetup(for: id) else { return }
        guard let profile = profilesModel.profiles.first(where: { $0.id == id }) else { return }
        activateUniversalWatchlist()
        // SwiftUI can drop a second cover while setup is still presented, so defer
        // presentation until the setup cover's onDismiss.
        profileAwaitingAppearancePick = profile
    }

    public func completeLibrariesInsideSetup(for id: String) {
        guard profilesModel.activeProfileID == id, pendingSetupProfile?.id == id else {
            PlozzLog.app.error("Ignoring library completion for a superseded profile setup")
            return
        }
        if profilesModel.finishSetup(for: id) { activateUniversalWatchlist() }
        showSetupStep(.seerr, for: id)
    }

    func finishSetupFlow(for id: String, visit: UUID) {
        guard ownsSetup(for: id, visit: visit), setupStep == .lockOffer else { return }
        HandoffDiagnostics.emit(
            "profile FINISH_SETUP active=" + profilesModel.activeProfileID
                + " pending=" + (pendingSetupProfile?.id ?? "nil")
        )
        setupCheckpoints.clear(for: id)
        appearanceSetupStore.markCompleted(profileID: id)
        pendingSetupProfile = nil
    }

    public func completeAppearanceSetup(for profileID: String) {
        appearanceSetupStore.markCompleted(profileID: profileID)
    }

    @ObservationIgnored private var profileAwaitingAppearancePick: Profile?
    @ObservationIgnored private var profileAwaitingLockOffer: Profile?

    public func presentPostSetupStep() {
        guard let profile = profileAwaitingAppearancePick else { return }
        profileAwaitingAppearancePick = nil
        profileAwaitingLockOffer = profile
        isPickingAppearanceForNewProfile = true
    }

    public func presentPostAppearanceStep() {
        guard let profile = profileAwaitingLockOffer else { return }
        profileAwaitingLockOffer = nil
        pendingLockOfferProfile = profile
    }

    public func dismissLockOffer() {
        pendingLockOfferProfile = nil
    }

    public func removeProfile(id: String) {
        let wasActive = id == profilesModel.activeProfileID
        let outgoingProfile = profilesModel.activeProfile
        discardWatchReconciler(id)
        removeMediaAliases(id)
        appearanceSetupStore.markCompleted(profileID: id)
        setupCheckpoints.clear(for: id)
        if pendingSetupProfile?.id == id { pendingSetupProfile = nil }
        profilesModel.remove(id)
        if wasActive {
            if enforceLockOnActiveProfile(leaving: outgoingProfile) { return }
            rebuildSettingsModels()
            Task { await updateTrackersForActiveProfile() }
            accountsProviders.reloadAccounts()
            activateUniversalWatchlist()
            plexHomeUsers.ensurePlexIdentityForActiveProfile()
        }
    }

    @discardableResult
    public func enforceLockOnActiveProfile(leaving outgoing: Profile? = nil) -> Bool {
        let active = profilesModel.activeProfile
        if let pendingSetupProfile, pendingSetupProfile.id != active.id {
            self.pendingSetupProfile = nil
        }
        if let outgoing,
           profilesModel.requiresParentalPIN(switchingFrom: outgoing, to: active) {
            clearSettingsEntry()
            parentalFallThrough = outgoing
            parentalPINError = nil
            isProfileSelectionCancelable = false
            isChoosingProfile = true
            return true
        }
        guard activeProfileAwaitsUnlock else { return false }
        clearSettingsEntry()
        isProfileSelectionCancelable = false
        isChoosingProfile = true
        return true
    }

    // MARK: Household preferences

    public func isAccountIncludedInActiveProfile(_ accountID: String) -> Bool {
        accountsProviders.activeAccountIDs.contains(accountID)
    }

    public func setAccount(_ accountID: String, includedInActiveProfile included: Bool) {
        let profileID = profilesModel.activeProfileID
        do {
            try profilesModel.updateSourceMemberships(
                adding: included ? [accountID] : [], removing: included ? [] : [accountID], for: profileID
            )
        } catch { return }
        if included {
            noteServerAwaitingIdentity(accountID, profileID: profileID)
        } else {
            resolveIdentityPrompt(for: accountID)
        }
        accountsProviders.refreshActiveAccountSelection()
    }

    public var pendingIdentityAccountID: String? {
        accountsProviders.pendingIdentityAccount?.id
    }

    private func noteServerAwaitingIdentity(_ accountID: String, profileID: String) {
        guard let account = accountsProviders.accounts.first(where: { $0.id == accountID }),
              var profile = profilesModel.profiles.first(where: { $0.id == profileID }),
              ProfileServerIdentityPolicy.shouldAsk(
                  provider: account.server.provider,
                  hasExistingBinding: profile.homeUserBinding(forPlexAccount: accountID) != nil
              ),
              profile.noteAccountAwaitingIdentity(accountID)
        else { return }
        profilesModel.update(profile)
    }

    public func resolveIdentityPrompt(for accountID: String) {
        applyIdentityAnswer(for: accountID) {
            $0.resolveAccountAwaitingIdentity(accountID)
        }
    }

    public func declineIdentityPrompt(for accountID: String) {
        applyIdentityAnswer(for: accountID) {
            $0.declineAccountWatchlist(accountID)
        }
    }

    private func applyIdentityAnswer(
        for accountID: String,
        _ apply: (inout Profile) -> Bool
    ) {
        let profileID = profilesModel.activeProfileID
        guard var profile = profilesModel.profiles.first(where: { $0.id == profileID }),
              apply(&profile)
        else { return }
        profilesModel.update(profile)
        if !profile.needsSetup, profilesModel.actionableIdentityAccountIDs(
            forProfile: profile.id,
            importAccountIDs: ProfileServerIdentityPolicy
                .importPlexAccountIDs(
                    in: NativeWatchlistAccounts.resolve(
                        profiles: profilesModel,
                        accountsProviders: accountsProviders
                    )
                )
        ).isEmpty {
            activateUniversalWatchlist()
        }
    }

    // MARK: Internals

    private func rebuildSettingsModels() {
        profileSettings.rebuild(namespace: profilesModel.activeNamespace)
    }
}
