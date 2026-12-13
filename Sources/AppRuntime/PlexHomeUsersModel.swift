import Foundation
import Observation
import CoreModels
import CoreUI
import CoreNetworking
import FeatureAuthCore
import ProviderPlex

/// The Plex Home users ("Who's watching?") facet, extracted from `AppState`.
///
/// Owns the in-memory Plex Home-user identity: per-account auth-token overrides
/// and their credential revisions, the resolved-home-user map, the unprotected-
/// token cache, the PIN-prompt state, and the "which Plex user are you?" onboarding
/// selection. It drives switching the active profile's Plex identity across its
/// enabled Plex accounts (unprotected switches happen silently; the first
/// protected one raises a PIN prompt).
///
/// It depends INTO the `AccountsProvidersModel` hub via that hub's typed interface
/// (account store, device id, accounts, registry invalidation) — which is why the
/// hub was extracted first — plus the shared `ProfilesModel` and a `switchProfile`
/// callback for the PIN-cancel fallback. Kept `@MainActor @Observable` so the PIN
/// state and `plexIdentityGeneration` observation is identical to when it lived on
/// `AppState`.
@MainActor
@Observable
public final class PlexHomeUsersModel {
    /// Context for the "Which Plex user are you?" onboarding step.
    public struct PendingPlexUserSelection: Equatable, Identifiable, Sendable {
        public let accountID: String
        public let serverName: String
        public let users: [PlexHomeUser]
        /// Plex accounts from the same sign-in batch that should receive the
        /// selected Home-user binding.
        public let applyToAccountIDs: [String]
        /// Whether this selection is happening during a brand-new-install first
        /// run (drives whether we continue to profile-setup or the app).
        public let isFirstRun: Bool
        public let id: UUID
        fileprivate var matchedProfiles: [String: Set<String>] = [:]
        public fileprivate(set) var profileChoices: [String: [String: String]] = [:]
        fileprivate var expectsUnconnectedTargets = false
        fileprivate var profileScopedTargets: Set<String> = []
        public var existingUserIDs: Set<String> { Set(matchedProfiles.keys) }

        init(
            accountID: String,
            serverName: String,
            users: [PlexHomeUser],
            isFirstRun: Bool,
            applyToAccountIDs: [String]? = nil,
            id: UUID = UUID()
        ) {
            self.id = id
            self.accountID = accountID
            self.serverName = serverName
            self.users = users
            self.isFirstRun = isFirstRun
            self.applyToAccountIDs = applyToAccountIDs ?? [accountID]
        }
    }

    /// A profile activation waiting on a Plex Home user's PIN.
    public struct PlexPINRequest: Identifiable, Equatable, Sendable {
        /// The id of the profile being activated.
        public let id: String
        public let accountID: String
        public let homeUserID: String
        public let homeUserName: String
        /// Optional Plex thumb URL for the Home user — used by the PIN
        /// dialog to render the real avatar above the keypad, like Plex's
        /// own tvOS PIN screen.
        public let homeUserAvatarURL: String?

        public init(
            id: String,
            accountID: String,
            homeUserID: String,
            homeUserName: String,
            homeUserAvatarURL: String? = nil
        ) {
            self.id = id
            self.accountID = accountID
            self.homeUserID = homeUserID
            self.homeUserName = homeUserName
            self.homeUserAvatarURL = homeUserAvatarURL
        }
    }

    /// A pending Plex PIN prompt, raised when activating a profile mapped to a
    /// PIN-protected Plex Home user. `RootView` presents an entry sheet bound to
    /// this; `nil` when no prompt is outstanding.
    public private(set) var pendingPlexPINRequest: PlexPINRequest?
    /// A wrong/failed-PIN message shown in the entry sheet, or `nil`.
    public private(set) var plexPINError: LocalizedStringResource?
    public private(set) var isSubmittingPlexPIN = false
    public private(set) var plexPINEntryAvailability: PINEntryAvailability = .checking
    public private(set) var plexReauthentication: PlexAuthViewModel?
    @ObservationIgnored private var plexReauthenticationID: UUID?
    /// Bumped whenever the active Plex identity (token override) changes so
    /// `RootView` rebuilds the signed-in subtree and content reloads as the new
    /// Plex Home user.
    public private(set) var plexIdentityGeneration = 0
    /// A pending "Which Plex user are you?" step, populated after a Plex account
    /// with 2+ Home users signs in (and this profile hasn't bound one yet).
    /// `RootView` presents the picker bound to this; `nil` when none is pending.
    public private(set) var pendingPlexUserSelection: PendingPlexUserSelection?
    @ObservationIgnored
    private var importedOnboardingProfiles: [String: String] = [:]
    private struct OnboardingRequest {
        let id: UUID
        let profile: AutomaticSignInStore.Session.ProfileAccess
        let selectionGeneration: Int
        let activation: Int
        let isKids: Bool
        let parentalPIN: ParentalPIN?
        let intent: OnboardingIntent
        let accountIDs: [String]
        let sources: [String: CredentialSource]
    }

    @ObservationIgnored private var onboardingRequest: OnboardingRequest?

    /// A PIN entered to unlock a Plozz profile whose lock the user linked to
    /// their Plex PIN, waiting to be spent on that profile's next Plex
    /// Home-user switch so they're only asked once. Never persisted, never
    /// logged, and dropped after a single read — see
    /// `prefillPlexPIN(_:forProfile:)`.
    @ObservationIgnored
    private var prefilledPlexPIN: (profileID: String, pin: String)?
    @ObservationIgnored private var foregroundReauthenticationAccounts: Set<String> = []

    private struct CredentialSource: Equatable {
        let provider: ProviderKind
        let revision: CredentialRevision
        let serverIdentity: String
        let userID: String

        init(_ account: Account) {
            provider = account.server.provider
            revision = account.credentialRevision
            serverIdentity = account.server.identityKey
            userID = account.userID
        }
    }

    private struct PINRequirementContext: Equatable {
        let request: PlexPINRequest
        let profile: AutomaticSignInStore.Session.ProfileAccess
        let binding: PlexHomeUserBinding
        let selectionID: UUID?
        let credentialSource: CredentialSource
        let activation: Int
        let identityGeneration: Int
    }

    private struct PendingBindingChange {
        let id: UUID
        let request: PlexPINRequest
        let profile: AutomaticSignInStore.Session.ProfileAccess
        let previousBinding: PlexHomeUserBinding?
        let binding: PlexHomeUserBinding
        let credentialSource: CredentialSource
        let activation: Int
        let identityGeneration: Int
    }

    @ObservationIgnored
    private var pendingBindingChange: PendingBindingChange?

    @ObservationIgnored
    private var pinRequirementCheck: (context: PINRequirementContext, task: Task<Void, Never>)?

    /// Protected tokens stay in memory unless the device explicitly trusts its
    /// last session for automatic startup. Manual switches never read that session.
    @ObservationIgnored
    private var plexTokenOverrides: [String: String] = [:]
    /// The Home user's ACCOUNT-level plex.tv token per account.
    ///
    /// Separate from `plexTokenOverrides`, which holds the per-SERVER access
    /// token that PMS authorizes browsing with: plex.tv Discover — the watchlist
    /// — needs the account-level one, and given a server token answers 401/403.
    ///
    /// Held in the box rather than a dictionary beside it so there is exactly ONE
    /// copy. A parallel dict was how the clearing paths came to update one and not
    /// the other, leaving a previous identity's token readable.
    @ObservationIgnored
    public let plexDiscoverTokens = PlexDiscoverTokenBox()

    /// Per-account identity generation, bumped whenever THIS account's resolved
    /// Plex identity changes.
    ///
    /// Beside the global `plexIdentityGeneration` (which the watchlist reconciler
    /// keys on, and which must move for any identity change) because supersession
    /// is an account-level question: two in-flight switches on DIFFERENT accounts
    /// are both current, and arbitrating them with one shared counter rejects
    /// whichever finishes second, stranding that account on the owner's token.
    @ObservationIgnored
    private var plexAccountIdentityGenerations: [String: Int] = [:]

    /// Records that `accountID`'s identity changed: bumps its own generation and
    /// the global one together, so neither can be updated without the other.
    private func bumpIdentityGeneration(for accountID: String, site: String) {
        plexAccountIdentityGenerations[accountID, default: 0] += 1
        plexIdentityGeneration += 1
        PlozzLog.boot("genBump=\(self.plexIdentityGeneration) site=\(site) acct=\(accountID)")
        onIdentityChanged()
    }
    /// Runtime revision for the effective Plex Home-user credential. Owner
    /// credentials continue to use the account's persisted revision.
    @ObservationIgnored
    private var plexOverrideCredentialRevisions: [String: CredentialRevision] = [:]
    /// For each account, the Plex Home-user UUID its server/cloud credentials resolve to.
    /// Lets the reconciler tell an already-satisfied protected switch apart from a
    /// stale override left by a previous profile, so a just-entered PIN isn't
    /// re-armed into an infinite prompt/re-prompt loop.
    @ObservationIgnored
    private var plexResolvedHomeUser: [String: String] = [:]
    @ObservationIgnored
    private var plexPINVerifiedHomeUser: [String: String] = [:]
    private struct SharedHomeAuthorization: Equatable {
        let accountID: String
        let token: String
        let generation: Int
        let scope: [String: CredentialSource]
    }

    @ObservationIgnored
    private var plexHomeAuthorizationScopes: [String: [String: CredentialSource]] = [:]
    @ObservationIgnored
    private var plexCredentialSources: [String: CredentialSource] = [:]
    /// Retained to purge credentials saved by older builds. A previously
    /// unprotected Home user may now have a PIN, so this cache cannot grant entry.
    @ObservationIgnored
    private let plexHomeUserTokenCache: PlexHomeUserTokenCache
    @ObservationIgnored private let automaticSignInStore: AutomaticSignInStore
    @ObservationIgnored private let offlineSignInStore: OfflinePlexSignInStore
    @ObservationIgnored private let offlineSignInEnabled: Bool
    @ObservationIgnored private var cachedIdentityAccounts: Set<String> = []
    @ObservationIgnored private var didAttemptAutomaticSignIn = false
    @ObservationIgnored private var startupProfileAccess: AutomaticSignInStore.Session.ProfileAccess?
    @ObservationIgnored private var authenticatedProfileAccess: AutomaticSignInStore.Session.ProfileAccess?
    @ObservationIgnored private var profileActivationGeneration = 0
    @ObservationIgnored private var reconciledProfileID: String?
    public private(set) var automaticallySignIn: Bool
    public private(set) var automaticSignInError: LocalizedStringResource?

    /// The accounts + providers hub (typed). Read for the account store, device
    /// id, signed-in accounts, and per-account provider-cache invalidation.
    @ObservationIgnored
    private let accountsProviders: AccountsProvidersModel
    /// The household's profiles + active selection (shared reference).
    @ObservationIgnored
    private let profilesModel: ProfilesModel
    /// Switches the active profile — used by the PIN-cancel fallback so the UI is
    /// never left under a profile the user couldn't unlock. Injected because
    /// profile switching lives on `AppState` (profile-flow domain).
    @ObservationIgnored
    private let switchProfile: @MainActor (String) -> Void

    /// Switches to a Plex Home user, returning the new auth token. Injectable for
    /// tests; defaults to a live `PlexAuthClient` call.
    @ObservationIgnored
    var plexHomeUserSwitch: @Sendable (_ uuid: String, _ pin: String?, _ adminToken: String, _ deviceID: String) async throws -> String = { uuid, pin, adminToken, deviceID in
        try await PlexAuthClient(deviceProfile: PlexDeviceProfile(clientIdentifier: deviceID))
            .switchHomeUser(uuid: uuid, pin: pin, authToken: adminToken)
    }
    /// Lists a Plex account's Home users. Injectable for tests; defaults to a
    /// live `PlexAuthClient` call.
    @ObservationIgnored
    var plexHomeUsersFetch: @Sendable (_ adminToken: String, _ deviceID: String) async throws -> [PlexHomeUser] = { adminToken, deviceID in
        try await PlexAuthClient(deviceProfile: PlexDeviceProfile(clientIdentifier: deviceID))
            .homeUsers(authToken: adminToken)
    }
    /// Resolves the **server-scoped** access token for `serverID` from a Plex
    /// account/Home-user token, by asking plex.tv (`/api/v2/resources`) for that
    /// user's access to the server. Injectable for tests; defaults to a live
    /// `PlexAuthClient` call. Only a verified absence returns `nil`; storage,
    /// credential and transport failures must not look like a server with no shares.
    @ObservationIgnored
    var plexServerTokenResolve: @Sendable (_ serverID: String, _ userToken: String, _ deviceID: String) async throws -> String? = { serverID, userToken, deviceID in
        let client = PlexAuthClient(deviceProfile: PlexDeviceProfile(clientIdentifier: deviceID))
        return try await client.serverAccessToken(forServerID: serverID, authToken: userToken)
    }

    public init(
        accountsProviders: AccountsProvidersModel,
        profilesModel: ProfilesModel,
        plexHomeUserTokenCache: PlexHomeUserTokenCache = .makeDefault(),
        automaticSignInStore: AutomaticSignInStore = .makeDefault(),
        offlineSignInStore: OfflinePlexSignInStore = .makeDefault(),
        runtimeFeatureFlags: RuntimeFeatureFlags = .buildDefault,
        switchProfile: @escaping @MainActor (String) -> Void,
        onIdentityChanged: @escaping @MainActor () -> Void = {}
    ) {
        self.accountsProviders = accountsProviders
        self.profilesModel = profilesModel
        self.plexHomeUserTokenCache = plexHomeUserTokenCache
        self.automaticSignInStore = automaticSignInStore
        self.offlineSignInStore = offlineSignInStore
        self.offlineSignInEnabled = runtimeFeatureFlags.isEnabled(.offlineMode)
        self.automaticallySignIn = automaticSignInStore.isEnabled
        self.switchProfile = switchProfile
        self.onIdentityChanged = onIdentityChanged
    }

    /// Called after the effective Plex identity changes.
    ///
    /// Switching "watching as" changes whose library, watch state and watchlist
    /// the app should be showing — but it changes neither the profile nor the
    /// account set, so none of the usual refresh triggers fire. Nothing observed
    /// `plexIdentityGeneration` either, so Home, Continue Watching and the
    /// watchlist all went on showing the previous user's world until the viewer
    /// switched profiles away and back, which was the only thing that moved the
    /// namespace. Announcing it is the fix.
    @ObservationIgnored
    private let onIdentityChanged: @MainActor () -> Void

    // MARK: Device-only automatic sign-in

    /// Called once by the shell, before it decides whether to show launch gates.
    @discardableResult
    public func restoreAutomaticSignInAtLaunch() -> Bool {
        guard !didAttemptAutomaticSignIn else { return false }
        didAttemptAutomaticSignIn = true
        guard automaticallySignIn else { return false }
        do {
            guard let session = try automaticSignInStore.load() else { return false }
            let profile = profilesModel.activeProfile
            let accounts = automaticSignInAccounts(for: profile)
            guard session.profile == .init(profile),
                  session.accounts == accounts,
                  !profile.needsSetup else {
                try automaticSignInStore.invalidate()
                return false
            }
            let boundAccounts = accounts.filter { $0.homeUserID != nil }
            guard Set(session.plexCredentials.keys) == Set(boundAccounts.map(\.id)),
                  session.plexCredentials.values.allSatisfy({
                      !$0.serverToken.isEmpty && !$0.discoverToken.isEmpty
                  }),
                  boundAccounts.allSatisfy({ account in
                      guard let binding = profile.homeUserBinding(forPlexAccount: account.id) else { return false }
                      return session.plexCredentials[account.id]?.pinVerified == true
                          || (binding.requiresPIN == false && binding.pinRequirementVerified == true)
                  }) else {
                try automaticSignInStore.invalidate()
                return false
            }
            // Validate the whole session before publishing any identity.
            for account in boundAccounts {
                guard let credential = session.plexCredentials[account.id] else { continue }
                setPlexTokenOverride(credential.serverToken, for: account.id)
                plexDiscoverTokens.setToken(credential.discoverToken, for: account.id)
                plexResolvedHomeUser[account.id] = account.homeUserID
                if let sourceAccount = accountsProviders.accounts.first(where: { $0.id == account.id }) {
                    plexCredentialSources[account.id] = CredentialSource(sourceAccount)
                }
                if credential.pinVerified == true {
                    plexPINVerifiedHomeUser[account.id] = account.homeUserID
                }
                accountsProviders.registry.invalidate(accountID: account.id)
            }
            let restoredIDs = Set(boundAccounts.map(\.id))
            for account in accountsProviders.accounts {
                guard let homeUserID = plexPINVerifiedHomeUser[account.id] else { continue }
                plexHomeAuthorizationScopes[account.id] = homeAuthorizationScope(
                    for: account, homeUserID: homeUserID
                ).filter { restoredIDs.contains($0.key) }
            }
            startupProfileAccess = session.profile
            authenticatedProfileAccess = session.profile
            return true
        } catch {
            reportAutomaticSignInStorageError()
            return false
        }
    }

    public func isAutomaticallySignedIn(_ profile: Profile) -> Bool {
        if startupProfileAccess != .init(profile) {
            startupProfileAccess = nil
        }
        return startupProfileAccess == .init(profile)
    }

    public func setAutomaticallySignIn(_ enabled: Bool, profileIsUnlocked: Bool) {
        automaticSignInError = nil
        if enabled {
            guard profileIsUnlocked,
                  pendingPlexPINRequest == nil,
                  pendingPlexUserSelection == nil else {
                automaticSignInError = "Finish signing in to this profile before enabling automatic sign-in."
                return
            }
            authenticatedProfileAccess = .init(profilesModel.activeProfile)
            guard let session = automaticSignInSession() else {
                automaticSignInError = "Finish signing in to this profile before enabling automatic sign-in."
                return
            }
            do {
                try automaticSignInStore.enable(with: session)
                automaticallySignIn = true
            } catch {
                reportAutomaticSignInStorageError()
            }
        } else {
            automaticallySignIn = false
            do {
                try automaticSignInStore.disable()
            } catch {
                reportAutomaticSignInStorageError()
            }
        }
    }

    /// The shell calls this only after its local profile/parental gates succeed.
    public func beginExplicitProfileActivation() {
        profileActivationGeneration += 1
        reconciledProfileID = nil
        startupProfileAccess = nil
        authenticatedProfileAccess = .init(profilesModel.activeProfile)
        clearPlexOverrides()
        invalidateAutomaticSignInSession()
    }

    /// Re-prove access without discarding an unchanged viewer's browsing credentials.
    public func suspendProfileAccessForForeground() {
        profileActivationGeneration += 1
        reconciledProfileID = nil
        startupProfileAccess = nil
        authenticatedProfileAccess = nil
        cancelPlexReauthentication()
        cancelPINRequirementCheck()
        prefilledPlexPIN = nil
        pendingPlexPINRequest = nil
        plexPINError = nil
        foregroundReauthenticationAccounts = Set(accountsProviders.accounts.compactMap { account in
            guard account.server.provider == .plex,
                  accountsProviders.activeAccountIDs.contains(account.id),
                  profilesModel.activeProfile.homeUserBinding(forPlexAccount: account.id) != nil
            else { return nil }
            return account.id
        })
        plexPINVerifiedHomeUser.removeAll()
        plexHomeAuthorizationScopes.removeAll()
    }

    public func resumeProfileAccessAfterForegroundSelection() {
        authenticatedProfileAccess = .init(profilesModel.activeProfile)
        ensurePlexIdentityForActiveProfile()
    }

    private func automaticSignInAccounts(for profile: Profile) -> [AutomaticSignInStore.Session.AccountAccess] {
        accountsProviders.accounts
            .filter { $0.server.provider != .plex || accountsProviders.activeAccountIDs.contains($0.id) }
            .map { .init($0, profile: profile) }
            .sorted { $0.id < $1.id }
    }

    private func automaticSignInSession() -> AutomaticSignInStore.Session? {
        let profile = profilesModel.activeProfile
        guard !profile.needsSetup,
              !profile.isLocked || authenticatedProfileAccess == .init(profile) else { return nil }
        var credentials: [String: AutomaticSignInStore.Session.PlexCredential] = [:]
        for account in accountsProviders.accounts
        where account.server.provider == .plex && accountsProviders.activeAccountIDs.contains(account.id) {
            guard let binding = profile.homeUserBinding(forPlexAccount: account.id) else { continue }
            guard plexResolvedHomeUser[account.id] == binding.homeUserID,
                  plexCredentialSources[account.id] == CredentialSource(account),
                  let serverToken = plexTokenOverrides[account.id], !serverToken.isEmpty,
                  let discoverToken = plexDiscoverTokens.token(for: account.id), !discoverToken.isEmpty
            else { return nil }
            let pinVerified = plexPINVerifiedHomeUser[account.id] == binding.homeUserID
            guard pinVerified || (binding.requiresPIN == false && binding.pinRequirementVerified == true)
            else { return nil }
            credentials[account.id] = .init(
                serverToken: serverToken, discoverToken: discoverToken, pinVerified: pinVerified
            )
        }
        return .init(
            profile: .init(profile),
            accounts: automaticSignInAccounts(for: profile),
            plexCredentials: credentials
        )
    }

    private func rememberAutomaticSignInIfReady() {
        guard automaticallySignIn, cachedIdentityAccounts.isEmpty else { return }
        do {
            if let session = automaticSignInSession() {
                try automaticSignInStore.save(session)
            } else {
                try automaticSignInStore.invalidate()
            }
        } catch {
            reportAutomaticSignInStorageError()
        }
    }

    private func invalidateAutomaticSignInSession() {
        do {
            try automaticSignInStore.invalidate()
        } catch {
            reportAutomaticSignInStorageError()
        }
    }

    private func reportAutomaticSignInStorageError() {
        automaticallySignIn = false
        automaticSignInStore.blockRestoration()
        PlozzLog.auth.error("Automatic sign-in Keychain operation failed")
        automaticSignInError = "Couldn’t update automatic sign-in on this device. Try again."
    }

    // MARK: Token / credential resolution (the AccountsProviders hub seams)

    /// The auth token to use for `accountID`, preferring an in-memory Plex
    /// Home-user override over the account's stored (admin) token.
    public func resolvedToken(for accountID: String) -> String? {
        guard let account = accountsProviders.accounts.first(where: { $0.id == accountID }) else { return nil }
        if account.server.provider == .plex {
            guard accountsProviders.activeAccountIDs.contains(accountID),
                  !profilesModel.unconfirmedAccountSelectionProfileIDs.contains(profilesModel.activeProfileID),
                  !requiresUnresolvedHomeBinding(for: account) else { return nil }
        }
        guard hasCurrentCredentialSource(for: accountID) else { return nil }
        if let binding = profilesModel.activeProfile.homeUserBinding(forPlexAccount: accountID) {
            guard plexResolvedHomeUser[accountID] == binding.homeUserID else { return nil }
            return plexTokenOverrides[accountID]
        }
        // Removing a binding is not yet an owner credential: reconciliation must first
        // retire the previous Home viewer's override. Never label it as the owner.
        guard plexResolvedHomeUser[accountID] == nil, plexTokenOverrides[accountID] == nil else { return nil }
        return accountsProviders.accountStore.token(for: accountID)
    }

    private func requiresUnresolvedHomeBinding(for account: Account) -> Bool {
        let profile = profilesModel.activeProfile
        guard profile.homeUserBinding(forPlexAccount: account.id) == nil else { return false }
        return profile.pendingIdentityAccountIDs.contains(account.id)
            || pendingPlexUserSelection?.applyToAccountIDs.contains(account.id) == true
            || profile.plexHomeImportIdentity?.ownerUserID == account.userID
            || profilesModel.profiles.contains { $0.homeUserBinding(forPlexAccount: account.id) != nil }
    }

    /// Renewing the household login cannot supply a missing viewer identity.
    /// Reopen the viewer's question only for an already selected, unusable server.
    public func recoverViewerSelectionAfterSignIn(accountID: String) {
        guard accountsProviders.activeAccountIDs.contains(accountID),
              let account = accountsProviders.accounts.first(where: { $0.id == accountID && $0.server.provider == .plex })
        else { return }
        recoverViewerSelection(for: [account], includingDeclined: true)
    }

    private func recoverViewerSelection(for selectedPlexAccounts: [Account], includingDeclined: Bool) {
        guard pendingBindingChange == nil, pendingPlexUserSelection == nil else { return }
        var profile = profilesModel.activeProfile
        var changed = false
        for account in selectedPlexAccounts
        where (includingDeclined || !profile.declinedWatchlistAccountIDs.contains(account.id))
            && requiresUnresolvedHomeBinding(for: account) {
            if profile.noteAccountAwaitingIdentity(account.id) { changed = true }
        }
        if changed { profilesModel.update(profile) }
    }

    private func hasCurrentCredentialSource(for accountID: String) -> Bool {
        guard let source = plexCredentialSources[accountID] else { return true }
        return accountsProviders.accounts.first(where: { $0.id == accountID }).map(CredentialSource.init) == source
    }

    /// Watch outbox dispatch must wait for the selected viewer's actual server
    /// credential, not merely a profile binding that is still being activated.
    public func hasResolvedWatchMutationIdentity(forAccountID accountID: String) -> Bool {
        guard accountsProviders.activeAccountIDs.contains(accountID),
              !profilesModel.unconfirmedAccountSelectionProfileIDs.contains(profilesModel.activeProfileID),
              hasCurrentCredentialSource(for: accountID), let account = accountsProviders.accounts.first(where: {
            $0.id == accountID && $0.server.provider == .plex
        }), !requiresUnresolvedHomeBinding(for: account) else { return false }
        if let binding = profilesModel.activeProfile.homeUserBinding(forPlexAccount: accountID) {
            return plexResolvedHomeUser[accountID] == binding.homeUserID
                && !(plexTokenOverrides[accountID]?.isEmpty ?? true)
        }
        return plexResolvedHomeUser[accountID] == nil && plexTokenOverrides[accountID] == nil
    }

    /// The effective credential revision for an account, using an override-scoped
    /// revision when a Plex Home-user override is active.
    public func effectiveCredentialRevision(for account: Account) -> CredentialRevision {
        guard account.server.provider == .plex,
              hasCurrentCredentialSource(for: account.id),
              plexTokenOverrides[account.id] != nil else {
            return account.credentialRevision
        }
        if let revision = plexOverrideCredentialRevisions[account.id] {
            return revision
        }
        let revision = CredentialRevision()
        plexOverrideCredentialRevisions[account.id] = revision
        return revision
    }

    /// Installs (or clears) the per-server token override for an account.
    ///
    /// Clearing also drops the account-level Discover token, because the two are
    /// one identity: leaving the Discover half behind let a profile that had
    /// switched to the owner — or to a different Home user — keep reading and
    /// writing the PREVIOUS user's watchlist, and made the fail-closed check
    /// pass on a token that no longer applied.
    private func setPlexTokenOverride(_ token: String?, for accountID: String) {
        if plexTokenOverrides[accountID] != token {
            plexOverrideCredentialRevisions[accountID] = token == nil
                ? nil
                : CredentialRevision()
        }
        plexTokenOverrides[accountID] = token
        if token == nil {
            plexDiscoverTokens.setToken(nil, for: accountID)
            plexPINVerifiedHomeUser[accountID] = nil
            plexCredentialSources[accountID] = nil
            plexHomeAuthorizationScopes[accountID] = nil
        }
    }

    private func homeAuthorizationScope(for account: Account, homeUserID: String) -> [String: CredentialSource] {
        Dictionary(uniqueKeysWithValues: accountsProviders.accounts.compactMap { candidate in
            guard candidate.server.provider == .plex,
                  candidate.userID == account.userID,
                  (profilesModel.activeProfile.homeUserBinding(forPlexAccount: candidate.id)?.homeUserID == homeUserID
                    || candidate.id == account.id) else { return nil }
            return (candidate.id, CredentialSource(candidate))
        })
    }

    private func sharedHomeAuthorization(for account: Account, homeUserID: String) -> SharedHomeAuthorization? {
        guard !account.userID.isEmpty else { return nil }
        for source in accountsProviders.accounts
        where source.id != account.id && source.server.provider == .plex && source.userID == account.userID {
            guard accountsProviders.activeAccountIDs.contains(source.id),
                  hasCurrentCredentialSource(for: source.id),
                  profilesModel.activeProfile.homeUserBinding(forPlexAccount: source.id)?.homeUserID == homeUserID,
                  plexResolvedHomeUser[source.id] == homeUserID,
                  plexPINVerifiedHomeUser[source.id] == homeUserID,
                  let token = discoverToken(for: source.id), !token.isEmpty,
                  let scope = plexHomeAuthorizationScopes[source.id],
                  scope[account.id] == CredentialSource(account) else { continue }
            return SharedHomeAuthorization(
                accountID: source.id, token: token,
                generation: plexAccountIdentityGenerations[source.id, default: 0], scope: scope
            )
        }
        return nil
    }

    // MARK: Plex Home users ("Who's watching?")

    public enum OnboardingRoute {
        case restored
        case libraries([String])
        case choose(PendingPlexUserSelection)
    }

    public enum OnboardingIntent {
        case restoreConnections, addSource, profileSetup
    }

    /// Validate a paused identity choice against both the current viewer and the
    /// saved login. A receipt is not a source membership or an unlocked Plex user.
    public func stagedSetupAccounts(matching refs: [String: String], for id: String) -> [Account] {
        guard !refs.isEmpty, id == profilesModel.activeProfileID,
              (try? profilesModel.confirmPersistedProfile(profilesModel.activeProfile)) != nil,
              let members = try? profilesModel.confirmedSourceMembership(for: id),
              Set(refs.keys).isDisjoint(with: members),
              Set(refs.keys).isDisjoint(with: RemovedAccountsStore().removedIDs) else { return [] }
        let persisted = accountsProviders.accountStore.loadAccounts()
        let accounts = accountsProviders.accounts.filter { account in
            guard refs[account.id] == account.credentialRevision.rawValue.uuidString,
                  account.server.provider == .plex, !account.userID.isEmpty, account.userID != "plex-user",
                  persisted.contains(where: {
                      $0.id == account.id && $0.server.provider == .plex && $0.userID == account.userID
                          && $0.server.identityKey == account.server.identityKey && $0.credentialRevision == account.credentialRevision
                  }) else { return false }
            return accountsProviders.accountStore.token(for: account.id)?.isEmpty == false
        }
        return accounts.count == refs.count && Set(accounts.map(\.userID)).count == 1 ? accounts : []
    }

    /// Capture the initiating viewer and every credential before scheduling the roster request.
    @discardableResult
    public func beginOnboarding(accountIDs: [String], intent: OnboardingIntent = .restoreConnections, id: UUID = UUID()) -> UUID {
        clearUserSelection()
        onboardingRequest = OnboardingRequest(
            id: id, profile: .init(profilesModel.activeProfile),
            selectionGeneration: profilesModel.selectionGeneration, activation: profileActivationGeneration,
            isKids: profilesModel.activeProfile.isKids, parentalPIN: profilesModel.parentalPIN,
            intent: intent,
            accountIDs: accountIDs, sources: onboardingSources(for: accountIDs)
        )
        return id
    }

    private func onboardingSources(for ids: [String]) -> [String: CredentialSource] {
        Dictionary(uniqueKeysWithValues: accountsProviders.accounts.compactMap { account in
            guard ids.contains(account.id), account.server.provider == .plex else { return nil }
            return (account.id, CredentialSource(account))
        })
    }

    public func ownsOnboardingRequest(_ id: UUID) -> Bool {
        guard let request = onboardingRequest else { return false }
        return request.id == id && request.selectionGeneration == profilesModel.selectionGeneration
            && request.profile == .init(profilesModel.activeProfile) && request.activation == profileActivationGeneration
            && request.isKids == profilesModel.activeProfile.isKids && request.parentalPIN == profilesModel.parentalPIN
            && request.sources == onboardingSources(for: request.accountIDs)
    }

    private func currentOnboardingRequest(_ id: UUID) throws -> OnboardingRequest {
        guard ownsOnboardingRequest(id), let request = onboardingRequest else { throw CancellationError() }
        profilesModel.retryUnconfirmedAccountSelections()
        guard request.sources.count == request.accountIDs.count,
              profilesModel.unconfirmedAccountSelectionProfileIDs.isEmpty else { throw AppError.invalidResponse }
        return request
    }

    /// A failed roster lookup is never evidence that there is no Plex Home.
    public func prepareOnboarding(
        _ id: UUID, isFirstRun: Bool, requiresHomeSelection: Bool = false
    ) async throws -> OnboardingRoute {
        let request = try currentOnboardingRequest(id)
        let scoped = try profileScopedTargets(for: request)
        func needsDecision(_ id: String) throws -> Bool {
            try needsConnectionDecision(for: id, request: request, profileScopedTargets: scoped)
        }
        let targets = try request.accountIDs.filter(needsDecision)
        guard let first = targets.first else { return .restored }
        guard let owner = accountsProviders.accounts.first(where: { $0.id == first }),
              !owner.userID.isEmpty, owner.userID != "plex-user",
              targets.allSatisfy({ request.sources[$0]?.userID == owner.userID }),
              let token = accountsProviders.accountStore.token(for: first) else { throw AppError.unauthorized }
        let users: [PlexHomeUser]
        do {
            users = try await plexHomeUsersFetch(token, accountsProviders.deviceID)
        } catch {
            _ = try currentOnboardingRequest(id)
            if error as? AppError == .conflict { HandoffDiagnostics.emit("plex.onboarding conflict=homeRosterResponse") }
            throw error
        }
        try Task.checkCancellation()
        _ = try currentOnboardingRequest(id)
        guard accountsProviders.accountStore.token(for: first) == token,
              try targets.allSatisfy(needsDecision) else {
            throw CancellationError()
        }
        guard users.allSatisfy({ !$0.id.isEmpty }), Set(users.map(\.id)).count == users.count else {
            throw AppError.invalidResponse
        }
        if users.isEmpty {
            // A saved Home decision must not turn into owner access when the
            // roster changes while the chooser is closed.
            guard Set(try profilesModel.confirmedSourceRoster()) == Set(profilesModel.profiles) else {
                HandoffDiagnostics.emit("plex.onboarding conflict=changedLocalRoster")
                throw AppError.conflict
            }
            guard !requiresHomeSelection, targets.allSatisfy({ id in
                guard let account = accountsProviders.accounts.first(where: { $0.id == id }) else { return false }
                return profilesModel.activeProfile.homeUserBinding(forPlexAccount: id) == nil
                    && !requiresUnresolvedHomeBinding(for: account)
            }) else { throw AppError.unauthorized }
            try profilesModel.addSourceMemberships(targets, for: request.profile.id)
            accountsProviders.refreshActiveAccountSelection()
            return .libraries(targets)
        }
        let names = targets.compactMap { target in accountsProviders.accounts.first { $0.id == target }?.server.name }
        var selection = PendingPlexUserSelection(
            accountID: first, serverName: names.formatted(.list(type: .and)), users: users, isFirstRun: isFirstRun,
            applyToAccountIDs: targets, id: id
        )
        captureMatches(in: &selection, owner: owner, initiatingProfileID: request.profile.id)
        if selection.matchedProfiles.values.contains(where: { $0.count > 1 }) {
            HandoffDiagnostics.emit("plex.onboarding chooser=sharedHomeIdentity")
        }
        selection.expectsUnconnectedTargets = true
        selection.profileScopedTargets = scoped.intersection(targets)
        return .choose(selection)
    }

    private func profileScopedTargets(for request: OnboardingRequest) throws -> Set<String> {
        switch request.intent {
        case .restoreConnections: return []
        case .profileSetup: return Set(request.accountIDs)
        case .addSource:
            // New servers use the household import flow. Explicitly adding a known
            // server that's missing here needs a decision for this viewer instead.
            let members = try profilesModel.confirmedSourceMembership(for: request.profile.id)
            return Set(try request.accountIDs.filter { id in
                try !members.contains(id) && !accountsProviders.needsPlexConnectionDecision(for: id)
            })
        }
    }

    private func needsConnectionDecision(
        for accountID: String, request: OnboardingRequest, profileScopedTargets: Set<String>
    ) throws -> Bool {
        if profileScopedTargets.contains(accountID) {
            return try !profilesModel.confirmedSourceMembership(for: request.profile.id).contains(accountID)
        }
        return try accountsProviders.needsPlexConnectionDecision(for: accountID)
    }

    /// iOS can queue the page while an add-source sheet dismisses. Never rebase
    /// that queued decision onto whichever viewer or credential is now current.
    @discardableResult
    public func presentPreparedUserSelection(_ selection: PendingPlexUserSelection) -> Bool {
        guard (try? currentOnboardingRequest(selection.id)) != nil else { return false }
        pendingPlexUserSelection = selection
        return true
    }

    private func matchingProfiles(for user: PlexHomeUser, owner: Account) -> [Profile] {
        let origin = PlexHomeImportIdentity(ownerUserID: owner.userID, homeUserID: user.id)
        let siblings = accountsProviders.accounts.filter { $0.server.provider == .plex && $0.userID == owner.userID }
        return profilesModel.profilesForSync.filter { profile in
            let bindings = siblings.compactMap { profile.homeUserBinding(forPlexAccount: $0.id) }
            if bindings.isEmpty { return profile.plexHomeImportIdentity == origin }
            return bindings.allSatisfy { $0.homeUserID == user.id }
        }
    }

    private func captureMatches(in selection: inout PendingPlexUserSelection, owner: Account, initiatingProfileID: String) {
        for user in selection.users {
            let matches = matchingProfiles(for: user, owner: owner)
            guard !matches.isEmpty else { continue }
            let ids = Set(matches.map(\.id))
            selection.matchedProfiles[user.id] = ids
            if matches.count > 1, !ids.contains(initiatingProfileID) {
                selection.profileChoices[user.id] = matches.reduce(into: [:]) { $0[$1.id] = $1.name }
            }
        }
    }

    /// Publish metadata before membership. A partial write may leave an inactive
    /// binding, but can never publish an unbound membership (owner access).
    private func connect(
        _ users: [PlexHomeUser], in selection: PendingPlexUserSelection, selectedUserID: String? = nil,
        profileChoices: [String: String]
    ) throws {
        let request = try currentOnboardingRequest(selection.id)
        guard let owner = accountsProviders.accounts.first(where: { $0.id == selection.accountID }),
              !owner.userID.isEmpty, owner.userID != "plex-user",
              !users.isEmpty, users.allSatisfy({ !$0.id.isEmpty && selection.users.contains($0) }),
              Set(selection.users.map(\.id)).count == selection.users.count else { throw AppError.invalidResponse }
        let targets = selection.applyToAccountIDs.filter { request.sources[$0]?.userID == owner.userID }
        guard targets.contains(owner.id),
              targets.allSatisfy({ accountsProviders.accountStore.token(for: $0)?.isEmpty == false }) else {
            throw AppError.unauthorized
        }
        if selection.expectsUnconnectedTargets, importedOnboardingProfiles.isEmpty {
            guard try targets.allSatisfy({
                try needsConnectionDecision(for: $0, request: request, profileScopedTargets: selection.profileScopedTargets)
            }) else {
                throw AppError.conflict
            }
        }
        guard Set(try profilesModel.confirmedSourceRoster()) == Set(profilesModel.profiles) else {
            throw AppError.conflict
        }
        // Check the whole plan before making the first edit. Never arbitrarily
        // choose between two local profiles that both claim a Home identity.
        let initial = profilesModel.activeProfile
        try profilesModel.confirmPersistedProfile(initial)
        let matches = try users.map { user -> Profile? in
            let candidates = matchingProfiles(for: user, owner: owner)
            let imported = importedOnboardingProfiles[user.id]
            var expected = selection.matchedProfiles[user.id] ?? []
            if let imported { expected.insert(imported) }
            guard Set(candidates.map(\.id)) == expected else { throw AppError.conflict }
            guard !candidates.isEmpty else { return nil }
            let id: String?
            if candidates.count == 1 { id = candidates[0].id }
            else if expected.contains(initial.id) { id = initial.id }
            else { id = profileChoices[user.id] ?? imported }
            guard let profile = candidates.first(where: { $0.id == id }) else { throw AppError.conflict }
            try profilesModel.confirmPersistedProfile(profile)
            _ = try profilesModel.confirmedSourceMembership(for: profile.id)
            return profile
        }
        let priorSources = try profilesModel.confirmedSourceMembership(for: initial.id)
        let useCurrentProfile = !selection.profileScopedTargets.isEmpty
            && (request.intent == .addSource || priorSources.isEmpty) && initial.plexHomeImportIdentity == nil
            && initial.plexHomeUserBindings == nil && initial.plexHomeUserID == nil
        let canSeed = selection.isFirstRun && !profilesModel.firstRunProfileSetupComplete && !profilesModel.hasRememberedSelection
            && profilesModel.profiles.count == 1 && initial.id == ProfileStore.defaultProfileID
            && initial.plexHomeImportIdentity == nil && initial.plexHomeUserBindings == nil && initial.plexHomeUserID == nil
            && initial.linkedAccountID == nil && !initial.isLocked && !initial.isKids
            && Set(priorSources).isSubset(of: targets)
        for (index, user) in users.enumerated() {
            let origin = PlexHomeImportIdentity(ownerUserID: owner.userID, homeUserID: user.id)
            let binding = PlexHomeUserBinding(
                homeUserID: user.id, name: user.name, avatarURL: user.avatarURL?.absoluteString,
                requiresPIN: user.requiresPIN, isManaged: user.isRestricted, pinRequirementVerified: user.pinRequirementVerified
            )
            let profile: Profile
            let useInitiator = (canSeed && index == 0) || (useCurrentProfile && user.id == selectedUserID)
            if let existing = matches[index] ?? (useInitiator ? initial : nil) {
                var linked = existing
                if matches[index] == nil && !useCurrentProfile {
                    linked.name = user.name
                    if linked.avatarPhotoDeclined != true {
                        linked.setAvatarPhoto(user.avatarURL?.absoluteString,
                                              source: .init(accountID: owner.id, homeUserID: user.id))
                    }
                    linked.needsSetup = true
                }
                for id in targets where linked.homeUserBinding(forPlexAccount: id) == nil {
                    linked = linked.settingHomeUserBinding(binding, forPlexAccount: id)
                }
                if let prior = existing.plexHomeImportIdentity, prior.ownerUserID != owner.userID {
                    linked.plexHomeImportIdentity = prior
                } else {
                    linked.plexHomeImportIdentity = origin
                }
                if linked != existing { profilesModel.update(linked) }
                profile = linked
            } else {
                profile = profilesModel.add(
                    name: user.name, colorIndex: profilesModel.profiles.count, linkedAccountID: owner.id,
                    plexHomeUserBindings: Dictionary(uniqueKeysWithValues: targets.map { ($0, binding) }),
                    avatarImageURL: user.avatarURL?.absoluteString,
                    avatarPhotoSource: .init(accountID: owner.id, homeUserID: user.id),
                    isAwaitingSetup: true, plexHomeImportIdentity: origin
                )
            }
            try profilesModel.confirmPersistedProfile(profile)
            importedOnboardingProfiles[user.id] = profile.id
            try profilesModel.addSourceMemberships(targets, for: profile.id)
        }
        // The authorized profile switch reloads the hub. Publishing here would
        // start the initiating viewer's Plex switch before anyone chose a viewer.
    }

    public func importOnboardingProfiles(profileChoices: [String: String] = [:]) -> PlexHomeProfileImportResult {
        guard let selection = pendingPlexUserSelection,
              (try? currentOnboardingRequest(selection.id)) != nil else { return .failed }
        // The local profile already exists; don't assign it to the first Plex
        // user (or create a duplicate) before the viewer chooses their identity.
        if !selection.profileScopedTargets.isEmpty { return .chooseViewer }
        let before = profilesModel.profiles.count
        do {
            let ordered = selection.users.filter(\.isAdmin) + selection.users.filter { !$0.isAdmin }
            try connect(ordered, in: selection, profileChoices: profileChoices)
            return profilesModel.profiles.count > before ? .added : .existing
        } catch {
            PlozzLog.auth.error("Could not connect Plex Home profiles")
            return .failed
        }
    }

    public func importedOnboardingProfileID(for user: PlexHomeUser) -> String? {
        guard let selection = pendingPlexUserSelection, selection.users.contains(user),
              let request = onboardingRequest, request.id == selection.id,
              request.sources == onboardingSources(for: request.accountIDs),
              let owner = request.sources[selection.accountID],
              let id = importedOnboardingProfiles[user.id],
              let profile = profilesModel.profilesForSync.first(where: { $0.id == id }),
              !profilesModel.unconfirmedAccountSelectionProfileIDs.contains(id),
              let members = profilesModel.storedActiveAccountIDs(for: id),
              selection.applyToAccountIDs.filter({ request.sources[$0]?.userID == owner.userID }).allSatisfy({
                  members.contains($0) && profile.homeUserBinding(forPlexAccount: $0)?.homeUserID == user.id
              }) else { return nil }
        return id
    }

    @discardableResult
    public func selectOnboardingUser(_ user: PlexHomeUser, addAllProfiles: Bool, profileChoices: [String: String] = [:]) -> Bool {
        guard let selection = pendingPlexUserSelection, selection.users.contains(user),
              (try? currentOnboardingRequest(selection.id)) != nil else { return false }
        if addAllProfiles && selection.profileScopedTargets.isEmpty {
            if !selection.users.allSatisfy({ importedOnboardingProfileID(for: $0) != nil }),
               importOnboardingProfiles(profileChoices: profileChoices) == .failed { return false }
        } else {
            do {
                try connect(addAllProfiles ? selection.users : [user], in: selection,
                            selectedUserID: user.id, profileChoices: profileChoices)
            }
            catch {
                PlozzLog.auth.error("Could not connect the selected Plex Home profile")
                return false
            }
        }
        return importedOnboardingProfileID(for: user) != nil
    }

    /// Lists the Plex Home users for a signed-in Plex account (for the profile
    /// editor's "Plex User" picker). Returns `[]` for non-Plex/unknown accounts
    /// or on failure. Always uses the account's stored (admin) token.
    public func plexHomeUsers(forAccountID accountID: String) async -> [PlexHomeUser] {
        guard let account = accountsProviders.accounts.first(where: { $0.id == accountID }),
              account.server.provider == .plex,
              let adminToken = accountsProviders.accountStore.token(for: accountID) else { return [] }
        // Log a fetch failure instead of swallowing it silently — an empty picker
        // then reads as a real error, not indistinguishable from "no Home users".
        // Contract unchanged: still returns [] on failure.
        do {
            let users = try await plexHomeUsersFetch(adminToken, accountsProviders.deviceID)
            guard !Task.isCancelled,
                  let current = accountsProviders.accounts.first(where: { $0.id == accountID }),
                  current.credentialRevision == account.credentialRevision else { return [] }
            return users
        } catch {
            PlozzLog.auth.error("Plex Home-users fetch failed acct=\(accountID): \(error)")
            return []
        }
    }

    /// Authenticates a proposed Home-user change before saving or replacing the
    /// current identity. Cancelling the proposal leaves the saved binding intact.
    public func setPlexHomeUserForActiveProfile(accountID: String, user: PlexHomeUser?) {
        guard accountsProviders.activeAccountIDs.contains(accountID),
              let account = accountsProviders.accounts.first(where: {
            $0.id == accountID && $0.server.provider == .plex
        }) else {
            PlozzLog.auth.error("Plex Home-user selection has no matching active account")
            return
        }
        discardPendingBindingChange()
        let profile = profilesModel.activeProfile
        guard let user else {
            profilesModel.update(profile.settingHomeUserBinding(nil, forPlexAccount: accountID))
            ensurePlexIdentityForActiveProfile()
            return
        }
        let binding = PlexHomeUserBinding(
            homeUserID: user.id, name: user.name,
            avatarURL: user.avatarURL?.absoluteString, requiresPIN: user.requiresPIN,
            isManaged: user.isRestricted, pinRequirementVerified: user.pinRequirementVerified
        )
        if profile.homeUserBinding(forPlexAccount: accountID) == binding,
           !profile.pendingIdentityAccountIDs.contains(accountID) {
            ensurePlexIdentityForActiveProfile()
            return
        }
        // Supersede old refreshes without discarding the current user's credentials.
        plexAccountIdentityGenerations[accountID, default: 0] += 1
        let id = UUID()
        let request = pinRequest(profileID: "\(profile.id)#\(id)", target: (accountID, binding))
        pendingBindingChange = PendingBindingChange(
            id: id, request: request, profile: .init(profile),
            previousBinding: profile.homeUserBinding(forPlexAccount: accountID), binding: binding,
            credentialSource: CredentialSource(account), activation: profileActivationGeneration,
            identityGeneration: plexAccountIdentityGenerations[accountID, default: 0]
        )
        pendingPlexPINRequest = request
        plexPINEntryAvailability = .checking
        plexPINError = nil
        checkPlexPINRequirement(for: request, suppliedPIN: nil)
    }

    private func isCurrentBindingChange(_ change: PendingBindingChange) -> Bool {
        pendingBindingChange?.id == change.id
            && accountsProviders.activeAccountIDs.contains(change.request.accountID)
            && change.profile == .init(profilesModel.activeProfile)
            && profilesModel.activeProfile.homeUserBinding(forPlexAccount: change.request.accountID) == change.previousBinding
            && accountsProviders.accounts.first(where: { $0.id == change.request.accountID }).map(CredentialSource.init)
                == change.credentialSource
            && profileActivationGeneration == change.activation
            && plexAccountIdentityGenerations[change.request.accountID, default: 0] == change.identityGeneration
    }

    private func discardPendingBindingChange() {
        guard let change = pendingBindingChange else { return }
        cancelPINRequirementCheck()
        pendingBindingChange = nil
        if pendingPlexPINRequest == change.request {
            pendingPlexPINRequest = nil
            plexPINEntryAvailability = .checking
            plexPINError = nil
        }
    }

    /// Submits a PIN for the outstanding Plex Home-user switch.
    public func submitPlexPIN(_ pin: String) {
        guard let request = pendingPlexPINRequest else { return }
        guard !pin.isEmpty else {
            plexPINError = ProfileLockCopy.incorrectPIN
            return
        }
        PlozzLog.auth.debug("submitPlexPIN len=\(pin.count) acct=\(request.accountID)")
        plexPINError = nil
        checkPlexPINRequirement(for: request, suppliedPIN: pin)
    }

    /// Cancels a proposed selection without changing the existing identity.
    /// An unresolved saved-profile activation instead keeps its authorization
    /// gate until the normal profile-switch flow authorizes a fallback.
    public func cancelPlexPIN() {
        cancelPlexReauthentication()
        guard pendingPlexPINRequest != nil else { return }
        if pendingBindingChange != nil {
            discardPendingBindingChange()
            ensurePlexIdentityForActiveProfile()
            return
        }
        let cancelledRequest = pendingPlexPINRequest
        let cancelledAvailability = plexPINEntryAvailability
        let cancelledError = plexPINError
        profileActivationGeneration += 1
        startupProfileAccess = nil
        authenticatedProfileAccess = nil
        invalidateAutomaticSignInSession()
        clearPlexOverrides()
        // Clearing credentials is not authorization. Keep the gate until a
        // fallback actually activates, including when its own lock is cancelled.
        pendingPlexPINRequest = cancelledRequest
        plexPINEntryAvailability = cancelledAvailability == .checking ? .unavailable : cancelledAvailability
        plexPINError = cancelledError
        if let fallback = profilesModel.profiles.first?.id,
           fallback != profilesModel.activeProfileID {
            HandoffDiagnostics.emit(
                "profile PLEXPIN_CANCEL fallback=" + fallback
                    + " leaving=" + profilesModel.activeProfileID
            )
            switchProfile(fallback)
        }
    }

    /// Treats a programmatic sheet dismissal as a cancel **only** when a prompt
    /// is still outstanding (a successful switch already cleared it).
    public func dismissPlexPINIfPresented() {
        if pendingPlexPINRequest != nil { cancelPlexPIN() }
    }

    /// Reconciles source toggles and sync without starting authentication ahead
    /// of the shell's launch/profile gates.
    public func activeAccountsDidChange() {
        clearDisabledPlexIdentities()
        guard reconciledProfileID == profilesModel.activeProfileID else { return }
        ensurePlexIdentityForActiveProfile()
    }

    private func clearDisabledPlexIdentities() {
        for account in accountsProviders.accounts
        where account.server.provider == .plex && !accountsProviders.activeAccountIDs.contains(account.id) {
            if plexResolvedHomeUser[account.id] != nil
                || plexTokenOverrides[account.id] != nil
                || pendingPlexPINRequest?.accountID == account.id {
                forgetAccount(account.id)
            }
            plexHomeUserTokenCache.removeAll(account: account.id)
        }
    }

    /// Aligns the in-memory Plex identity for each enabled Plex account
    /// with the active profile's per-account Home-user bindings:
    /// - Unresolved bindings verify current protection before authenticating.
    /// - Verification is neutral loading; only confirmed protection shows a PIN.
    ///   Subsequent accounts are processed after the current one authenticates.
    /// - An unbound account drops stale overrides. When a Home identity is
    ///   required, ask the viewer rather than using the household credential.
    public func ensurePlexIdentityForActiveProfile() {
        reconciledProfileID = profilesModel.activeProfileID
        clearDisabledPlexIdentities()
        defer { rememberAutomaticSignInIfReady() }
        if let change = pendingBindingChange {
            if isCurrentBindingChange(change) { return }
            discardPendingBindingChange()
        }
        let profile = profilesModel.activeProfile
        if startupProfileAccess != .init(profile) {
            startupProfileAccess = nil
        }
        let plexAccounts = accountsProviders.accounts.filter {
            $0.server.provider == .plex && accountsProviders.activeAccountIDs.contains($0.id)
        }
        recoverViewerSelection(for: plexAccounts, includingDeclined: false)
        let boundCount = plexAccounts.filter { profile.homeUserBinding(forPlexAccount: $0.id) != nil }.count
        PlozzLog.boot("ensurePlexIdentity profile=\(profile.id) plexAccounts=\(plexAccounts.count) withBinding=\(boundCount) gen=\(self.plexIdentityGeneration)")

        // Take any stashed "same PIN as Plex" value for THIS profile up front, so
        // exactly one pass can ever see it. Reading it here rather than inside the
        // `pinTarget` branch matters: a profile with no protected binding would
        // otherwise leave the plaintext PIN sitting in memory for the rest of the
        // run, to be spent on some unrelated later pass (e.g. after the user links
        // a protected Home user in Settings).
        let prefilledPIN = consumePrefilledPIN(forProfile: profile.id)

        var pinTarget: (accountID: String, binding: PlexHomeUserBinding)?

        for account in plexAccounts {
            if let source = plexCredentialSources[account.id], source != CredentialSource(account) {
                setPlexTokenOverride(nil, for: account.id)
                plexResolvedHomeUser[account.id] = nil
                plexCredentialSources[account.id] = nil
                plexHomeUserTokenCache.removeAll(account: account.id)
                accountsProviders.registry.invalidate(accountID: account.id)
                bumpIdentityGeneration(for: account.id, site: "ensure.replacedCredential")
            }
            if let binding = profile.homeUserBinding(forPlexAccount: account.id) {
                if cachedIdentityAccounts.contains(account.id),
                   !foregroundReauthenticationAccounts.contains(account.id),
                   hasCurrentCredentialSource(for: account.id),
                   plexResolvedHomeUser[account.id] == binding.homeUserID {
                    continue
                }
                let needsForegroundProof = foregroundReauthenticationAccounts.contains(account.id)
                let hasUnprotectedSession = !needsForegroundProof && binding.requiresPIN == false
                    && binding.pinRequirementVerified == true
                    && plexTokenOverrides[account.id] != nil
                    && plexResolvedHomeUser[account.id] == binding.homeUserID
                if !hasUnprotectedSession {
                    plexHomeUserTokenCache.remove(account: account.id, homeUser: binding.homeUserID)
                    // Already resolved to exactly this user? It's satisfied —
                    // leave it, don't re-prompt. (Was the source of the
                    // re-entrancy loop: success cleared the override, the
                    // reconciler immediately re-prompted, cover never tore down.)
                    if plexTokenOverrides[account.id] != nil,
                       plexResolvedHomeUser[account.id] == binding.homeUserID,
                       plexPINVerifiedHomeUser[account.id] == binding.homeUserID {
                        continue
                    }
                    // No authorized identity for this binding; do not expose
                    // stale credentials while its current protection is checked.
                    let retainsSameViewer = needsForegroundProof
                        && hasCurrentCredentialSource(for: account.id)
                        && plexResolvedHomeUser[account.id] == binding.homeUserID
                    if !retainsSameViewer,
                       plexTokenOverrides[account.id] != nil || plexResolvedHomeUser[account.id] != nil {
                        setPlexTokenOverride(nil, for: account.id)
                        plexResolvedHomeUser[account.id] = nil
                        accountsProviders.registry.invalidate(accountID: account.id)
                        bumpIdentityGeneration(for: account.id, site: "ensure.staleOverride")
                    }
                    if pinTarget == nil {
                        pinTarget = (account.id, binding)
                    }
                } else {
                    if discoverToken(for: account.id) != nil {
                        continue
                    }
                    // Repair only an already-authorized in-memory identity.
                    // Explicit activation clears it before checking Plex again.
                    let refreshGeneration = plexAccountIdentityGenerations[account.id, default: 0]
                    let activation = profileActivationGeneration
                    Task {
                        await performPlexSwitch(
                            accountID: account.id, homeUserID: binding.homeUserID,
                            pin: nil, expectedGeneration: refreshGeneration,
                            expectedActivation: activation, refreshServerCredential: false
                        )
                    }
                }
            } else {
                if plexTokenOverrides[account.id] != nil || plexResolvedHomeUser[account.id] != nil {
                    setPlexTokenOverride(nil, for: account.id)
                    plexResolvedHomeUser[account.id] = nil
                    accountsProviders.registry.invalidate(accountID: account.id)
                    bumpIdentityGeneration(for: account.id, site: "ensure.dropOverride")
                }
            }
        }

        if let pin = pinTarget {
            let request = pinRequest(profileID: profile.id, target: pin)
            if pendingPlexPINRequest != request {
                pendingPlexPINRequest = request
                plexPINEntryAvailability = .checking
                plexPINError = nil
            }
            checkPlexPINRequirement(for: request, suppliedPIN: prefilledPIN)
        } else {
            cancelPINRequirementCheck()
            pendingPlexPINRequest = nil
            plexPINEntryAvailability = .checking
            plexPINError = nil
        }
    }

    private func cancelPINRequirementCheck() {
        pinRequirementCheck?.task.cancel()
        pinRequirementCheck = nil
        isSubmittingPlexPIN = false
    }

    public func retryPlexPINRequirement() {
        cancelPlexReauthentication()
        guard let request = pendingPlexPINRequest else { return }
        cancelPINRequirementCheck()
        plexPINError = nil
        checkPlexPINRequirement(for: request, suppliedPIN: nil)
    }

    public func beginPlexReauthentication() {
        beginPlexReauthentication(service: PlexAuthService(deviceID: accountsProviders.deviceID))
    }

    func beginPlexReauthentication(service: PlexAuthService) {
        guard plexPINEntryAvailability == .unavailable,
              let request = pendingPlexPINRequest,
              let account = accountsProviders.accounts.first(where: { $0.id == request.accountID }),
              account.server.provider == .plex,
              accountsProviders.activeAccountIDs.contains(account.id) else {
            PlozzLog.auth.error("Plex recovery has no current failed account activation")
            return
        }
        cancelPlexReauthentication()
        cancelPINRequirementCheck()
        let id = UUID()
        let profile = AutomaticSignInStore.Session.ProfileAccess(profilesModel.activeProfile)
        let binding = profilesModel.activeProfile.homeUserBinding(forPlexAccount: account.id)
        let proposal = pendingBindingChange
        let activation = profileActivationGeneration
        plexReauthenticationID = id
        plexReauthentication = PlexAuthViewModel(
            service: service,
            reconnectingAccount: account,
            onAuthenticated: { [weak self] session in
                guard let self, self.plexReauthenticationID == id else { throw AppError.cancelled }
                guard self.pendingPlexPINRequest == request,
                      self.profileActivationGeneration == activation,
                      profile == .init(self.profilesModel.activeProfile),
                      self.profilesModel.activeProfile.homeUserBinding(forPlexAccount: account.id) == binding,
                      self.pendingBindingChange?.id == proposal?.id,
                      self.accountsProviders.activeAccountIDs.contains(account.id),
                      self.accountsProviders.accounts.first(where: { $0.id == account.id })?.withoutCachedPhotos == account.withoutCachedPhotos
                else {
                    PlozzLog.auth.info("Plex recovery context changed before completion")
                    throw AppError.conflict
                }
                do {
                    try self.accountsProviders.accountStore.replaceAuthenticatedSession(session, expected: account)
                    self.accountsProviders.didAuthenticateLocally(accountID: account.id)
                } catch {
                    PlozzLog.auth.error("Unable to save recovered Plex account")
                    throw error
                }
                self.cancelPlexReauthentication()
                self.forgetAccount(account.id)
                self.accountsProviders.registry.invalidate(accountID: account.id)
                self.accountsProviders.reloadAccounts()
                if let proposed = proposal?.binding {
                    self.setPlexHomeUserForActiveProfile(accountID: account.id, user: PlexHomeUser(
                        id: proposed.homeUserID, name: proposed.name,
                        requiresPIN: proposed.requiresPIN == true,
                        isRestricted: proposed.isManaged == true,
                        avatarURL: proposed.avatarURL.flatMap(URL.init(string:)),
                        pinRequirementVerified: proposed.pinRequirementVerified == true
                    ))
                } else {
                    self.ensurePlexIdentityForActiveProfile()
                }
            }
        )
    }

    public func cancelPlexReauthentication() {
        plexReauthenticationID = nil
        plexReauthentication?.cancel()
        plexReauthentication = nil
    }

    private func checkPlexPINRequirement(for request: PlexPINRequest, suppliedPIN: String?) {
        let profile = profilesModel.activeProfile
        let change = pendingBindingChange
        guard pendingPlexPINRequest == request,
              accountsProviders.activeAccountIDs.contains(request.accountID),
              change == nil || (change?.request == request && change.map(isCurrentBindingChange) == true),
              let binding = change?.binding ?? profile.homeUserBinding(forPlexAccount: request.accountID),
              binding.homeUserID == request.homeUserID,
              let account = accountsProviders.accounts.first(where: { $0.id == request.accountID })
        else { return }
        let context = PINRequirementContext(
            request: request, profile: .init(profile), binding: binding,
            selectionID: change?.id,
            credentialSource: CredentialSource(account),
            activation: profileActivationGeneration,
            identityGeneration: plexAccountIdentityGenerations[account.id, default: 0]
        )
        guard suppliedPIN != nil || pinRequirementCheck?.context != context else { return }
        cancelPINRequirementCheck()
        isSubmittingPlexPIN = suppliedPIN != nil
        if suppliedPIN == nil { plexPINEntryAvailability = .checking }
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled { self.isSubmittingPlexPIN = false }
            }
            await self.refreshPlexPINRequirement(context, suppliedPIN: suppliedPIN)
        }
        pinRequirementCheck = (context, task)
    }

    func waitForPlexPINRequirementCheck() async {
        await pinRequirementCheck?.task.value
    }

    private func isCurrentPINRequirementCheck(_ context: PINRequirementContext, adminToken: String) -> Bool {
        !Task.isCancelled
            && accountsProviders.activeAccountIDs.contains(context.request.accountID)
            && pendingPlexPINRequest == context.request
            && profileActivationGeneration == context.activation
            && AutomaticSignInStore.Session.ProfileAccess(profilesModel.activeProfile) == context.profile
            && bindingMatches(context)
            && accountsProviders.accounts.first(where: { $0.id == context.request.accountID }).map(CredentialSource.init)
                == context.credentialSource
            && accountsProviders.accountStore.token(for: context.request.accountID) == adminToken
            && plexAccountIdentityGenerations[context.request.accountID, default: 0] == context.identityGeneration
    }

    private func bindingMatches(_ context: PINRequirementContext) -> Bool {
        if let selectionID = context.selectionID {
            guard let change = pendingBindingChange, change.id == selectionID else { return false }
            return isCurrentBindingChange(change) && change.binding == context.binding
        }
        return pendingBindingChange?.request.accountID != context.request.accountID
            && profilesModel.activeProfile.homeUserBinding(forPlexAccount: context.request.accountID) == context.binding
    }

    private func refreshPlexPINRequirement(_ context: PINRequirementContext, suppliedPIN: String?) async {
        let request = context.request
        guard let adminToken = accountsProviders.accountStore.token(for: request.accountID) else {
            PlozzLog.auth.error("Plex PIN status refresh has no account credential acct=\(request.accountID)")
            if pendingPlexPINRequest == request {
                plexPINError = AppError.unauthorized.userMessage
                plexPINEntryAvailability = .unavailable
            }
            return
        }
        guard isCurrentPINRequirementCheck(context, adminToken: adminToken) else { return }
        if OfflineMode.shared.isEnabled {
            if !(await restoreCachedIdentity(context, pin: suppliedPIN, adminToken: adminToken)) {
                plexPINError = "Sign in online once on this device to use this profile offline."
                plexPINEntryAvailability = .unavailable
            }
            return
        }
        if suppliedPIN == nil, context.selectionID == nil,
           let account = accountsProviders.accounts.first(where: { $0.id == request.accountID }),
           sharedHomeAuthorization(for: account, homeUserID: request.homeUserID) != nil {
            let result = await performPlexSwitch(
                accountID: request.accountID, homeUserID: request.homeUserID, pin: nil,
                expectedGeneration: context.identityGeneration, expectedActivation: context.activation
            )
            if case let .failure(error) = result,
               isCurrentPINRequirementCheck(context, adminToken: adminToken) {
                plexPINError = (error as? AppError)?.userMessage ?? ProfileLockCopy.plexSwitchFailed
                plexPINEntryAvailability = .unavailable
            }
            return
        }
        if let suppliedPIN, !suppliedPIN.isEmpty {
            // Metadata must never veto, replace, or discard an entered PIN.
            let result = await performPlexSwitch(
                accountID: request.accountID, homeUserID: request.homeUserID, pin: suppliedPIN,
                expectedGeneration: context.identityGeneration, expectedActivation: context.activation,
                selectionID: context.selectionID
            )
            guard case let .failure(error) = result,
                  isCurrentPINRequirementCheck(context, adminToken: adminToken) else { return }
            guard error as? AppError == .unauthorized else {
                if OfflinePlexSignInStore.permitsFallback(after: error),
                   await restoreCachedIdentity(context, pin: suppliedPIN, adminToken: adminToken) {
                    return
                }
                if plexPINEntryAvailability != .available {
                    plexPINEntryAvailability = .unavailable
                }
                return
            }
        }
        do {
            let users = try await plexHomeUsersFetch(adminToken, accountsProviders.deviceID)
            guard isCurrentPINRequirementCheck(context, adminToken: adminToken) else { return }
            guard let user = users.first(where: { $0.id == request.homeUserID }),
                  user.pinRequirementVerified == true else {
                invalidateCachedIdentity(for: request.accountID)
                PlozzLog.auth.error("Plex PIN status refresh missing selected user's protection metadata acct=\(request.accountID)")
                if plexPINError == nil { plexPINError = ProfileLockCopy.plexSwitchFailed }
                plexPINEntryAvailability = .unavailable
                return
            }
            guard !user.requiresPIN else {
                // A fresh PIN requirement may supersede an older unprotected proof.
                if context.binding.requiresPIN != true { invalidateCachedIdentity(for: request.accountID) }
                if context.selectionID == nil,
                   context.binding.requiresPIN != true || context.binding.pinRequirementVerified != true {
                    var binding = context.binding
                    binding.requiresPIN = true
                    binding.pinRequirementVerified = true
                    profilesModel.update(profilesModel.activeProfile.settingHomeUserBinding(
                        binding, forPlexAccount: request.accountID
                    ))
                }
                plexPINEntryAvailability = .available
                return
            }
            plexPINEntryAvailability = .checking
            plexPINError = nil
            // A token-only response may succeed using the owner's credential even
            // while a PIN is enabled. Require explicit metadata AND authentication.
            let result = await performPlexSwitch(
                accountID: request.accountID, homeUserID: request.homeUserID, pin: nil,
                expectedGeneration: context.identityGeneration, expectedActivation: context.activation,
                confirmedUnprotectedUser: user, selectionID: context.selectionID
            )
            if case let .failure(error) = result,
               isCurrentPINRequirementCheck(context, adminToken: adminToken) {
                if OfflinePlexSignInStore.permitsFallback(after: error),
                   await restoreCachedIdentity(context, pin: nil, adminToken: adminToken) {
                    return
                }
                plexPINEntryAvailability = .unavailable
                plexPINError = (error as? AppError)?.userMessage ?? ProfileLockCopy.plexSwitchFailed
            }
        } catch is CancellationError {
            return
        } catch {
            guard isCurrentPINRequirementCheck(context, adminToken: adminToken) else { return }
            if OfflinePlexSignInStore.permitsFallback(after: error),
               await restoreCachedIdentity(context, pin: suppliedPIN, adminToken: adminToken) {
                return
            }
            if CredentialRejection.discardsStoredCredential(error) {
                invalidateCachedIdentity(for: request.accountID)
            }
            PlozzLog.auth.error("Plex PIN status refresh failed acct=\(request.accountID): \(error)")
            plexPINError = (error as? AppError)?.userMessage ?? ProfileLockCopy.plexSwitchFailed
            plexPINEntryAvailability = .unavailable
        }
    }

    private func restoreCachedIdentity(
        _ context: PINRequirementContext, pin: String?, adminToken: String
    ) async -> Bool {
        guard offlineSignInEnabled, context.selectionID == nil,
              isCurrentPINRequirementCheck(context, adminToken: adminToken),
              let account = accountsProviders.accounts.first(where: { $0.id == context.request.accountID })
        else { return false }
        do {
            guard let entry = try offlineSignInStore.load(profile: profilesModel.activeProfile, account: account)
            else { return false }
            if let verifier = entry.pinVerifier {
                guard let pin, !pin.isEmpty else {
                    plexPINError = nil
                    plexPINEntryAvailability = .available
                    return true
                }
                let matches = await verifier.matchesOffMainActor(pin: pin)
                guard isCurrentPINRequirementCheck(context, adminToken: adminToken) else { return true }
                guard matches else {
                    plexPINError = ProfileLockCopy.incorrectPIN
                    plexPINEntryAvailability = .available
                    return true
                }
            }
            guard isCurrentPINRequirementCheck(context, adminToken: adminToken) else { return true }
            setPlexTokenOverride(entry.serverToken, for: account.id)
            plexResolvedHomeUser[account.id] = context.request.homeUserID
            plexPINVerifiedHomeUser[account.id] = entry.pinVerifier == nil ? nil : context.request.homeUserID
            plexCredentialSources[account.id] = CredentialSource(account)
            cachedIdentityAccounts.insert(account.id)
            foregroundReauthenticationAccounts.remove(account.id)
            pendingPlexPINRequest = nil
            plexPINError = nil
            accountsProviders.registry.invalidate(accountID: account.id)
            bumpIdentityGeneration(for: account.id, site: "offlineSignIn")
            ensurePlexIdentityForActiveProfile()
            return true
        } catch {
            PlozzLog.auth.error("Could not read device-local offline sign-in proof")
            return false
        }
    }

    private func invalidateCachedIdentity(for accountID: String) {
        guard let account = accountsProviders.accounts.first(where: { $0.id == accountID }) else { return }
        do {
            try offlineSignInStore.remove(profile: profilesModel.activeProfile, account: account)
        } catch {
            PlozzLog.auth.error("Could not invalidate device-local offline sign-in proof")
        }
    }

    /// Builds the PIN prompt for a protected Home-user binding.
    private func pinRequest(
        profileID: String,
        target: (accountID: String, binding: PlexHomeUserBinding)
    ) -> PlexPINRequest {
        let fallback = target.binding.avatarURL.flatMap(URL.init(string:))
        let account = accountsProviders.accounts.first { $0.id == target.accountID }
        let photo = account.map { $0.homePhotoURL(userID: target.binding.homeUserID, fallback: fallback) } ?? fallback
        return PlexPINRequest(
            id: "\(profileID)#\(target.accountID)",
            accountID: target.accountID,
            homeUserID: target.binding.homeUserID,
            homeUserName: target.binding.name.isEmpty ? "Plex User" : target.binding.name,
            homeUserAvatarURL: photo?.absoluteString
        )
    }

    /// Hands this model the PIN the user just entered to unlock a Plozz profile,
    /// for the case where they set that profile's lock to "same PIN as Plex".
    ///
    /// Read and dropped by the very next `ensurePlexIdentityForActiveProfile()`
    /// pass — which consumes it up front whether or not it ends up being used —
    /// so the plaintext can't linger in memory or be replayed against a later
    /// binding. Purely an optimisation of the *prompt*: the profile is already
    /// unlocked by the time this is called, so if Plex rejects it the person
    /// simply gets the Plex PIN screen they'd have got anyway.
    public func prefillPlexPIN(_ pin: String, forProfile profileID: String) {
        prefilledPlexPIN = (profileID: profileID, pin: pin)
    }

    /// Verifies that `pin` opens every PIN-protected Plex Home user bound to the
    /// profile, without publishing any token or changing the active identity.
    ///
    /// Used while creating a Profile Lock so "same as Plex" is a verified fact,
    /// not an unchecked promise discovered to be wrong at the next login.
    public func validatePlexPIN(
        _ pin: String,
        forProfile profileID: String
    ) async -> PlexPINValidationResult {
        guard let profile = profilesModel.profiles.first(where: { $0.id == profileID })
        else { return .unavailable }

        let targets = accountsProviders.accounts.compactMap { account
            -> (accountID: String, homeUserID: String)? in
            guard account.server.provider == .plex,
                  let binding = profile.homeUserBinding(
                      forPlexAccount: account.id
                  ),
                  binding.requiresPIN == true
            else { return nil }
            return (account.id, binding.homeUserID)
        }
        guard !targets.isEmpty else { return .unavailable }

        for target in targets {
            guard let adminToken = accountsProviders.accountStore.token(
                for: target.accountID
            ) else { return .unavailable }
            do {
                _ = try await plexHomeUserSwitch(
                    target.homeUserID,
                    pin,
                    adminToken,
                    accountsProviders.deviceID
                )
            } catch AppError.unauthorized {
                return .invalid
            } catch {
                return .unavailable
            }
        }
        return .valid
    }

    /// Takes the stashed PIN if it belongs to `profileID`, clearing it either way
    /// — including when it belonged to a different profile, since a stash that
    /// didn't match is stale by definition.
    private func consumePrefilledPIN(forProfile profileID: String) -> String? {
        defer { prefilledPlexPIN = nil }
        guard let stash = prefilledPlexPIN, stash.profileID == profileID else { return nil }
        return stash.pin
    }

    /// The account-level plex.tv token to use for Discover (watchlist) calls on
    /// `accountID`, or `nil` to use the account's stored token.
    public func discoverToken(for accountID: String) -> String? {
        guard accountsProviders.activeAccountIDs.contains(accountID),
              !profilesModel.unconfirmedAccountSelectionProfileIDs.contains(profilesModel.activeProfileID),
              let binding = profilesModel.activeProfile.homeUserBinding(forPlexAccount: accountID),
              plexResolvedHomeUser[accountID] == binding.homeUserID,
              hasCurrentCredentialSource(for: accountID) else { return nil }
        return plexDiscoverTokens.token(for: accountID)
    }

    public func resolveCloudToken(
        for account: Account, expectedRevision: CredentialRevision
    ) async throws -> String? {
        func isCurrent() -> Bool {
            accountsProviders.activeAccountIDs.contains(account.id)
                && accountsProviders.accounts.first(where: { $0.id == account.id }).map(CredentialSource.init)
                    == CredentialSource(account)
                && hasResolvedWatchMutationIdentity(forAccountID: account.id)
                && effectiveCredentialRevision(for: account) == expectedRevision
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let token = try await resolveDiscoverToken(for: account.id)
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        return token
    }

    /// Repairs an authorized unprotected Home user's missing cloud credential
    /// without refreshing the library
    /// session or using an owner credential for cloud requests.
    public func resolveDiscoverToken(for accountID: String) async throws -> String? {
        try Task.checkCancellation()
        try OfflineMode.shared.requireNetworkAccess()
        guard !cachedIdentityAccounts.contains(accountID) else { throw AppError.serverUnreachable }
        guard hasCurrentCredentialSource(for: accountID) else {
            PlozzLog.auth.info("Plex cloud recovery requires reconciliation of replaced account credentials")
            throw AppError.unauthorized
        }
        guard accountsProviders.activeAccountIDs.contains(accountID),
              let account = accountsProviders.accounts.first(where: {
                  $0.id == accountID && $0.server.provider == .plex
              }) else {
            PlozzLog.auth.error("Plex cloud credential requested without an active Plex account")
            throw AppError.unauthorized
        }
        let profile = profilesModel.activeProfile
        guard !requiresUnresolvedHomeBinding(for: account) else { throw AppError.unauthorized }
        guard let binding = profile.homeUserBinding(forPlexAccount: accountID) else { return nil }
        if let token = discoverToken(for: accountID) { return token }
        guard binding.requiresPIN == false, binding.pinRequirementVerified == true,
              hasResolvedWatchMutationIdentity(forAccountID: accountID) else {
            PlozzLog.auth.info("Missing Plex Home authorization requires the normal profile entry flow")
            HandoffDiagnostics.emit("plex-home CLOUD_RECOVERY rejected=requires-pin")
            throw AppError.unauthorized
        }
        let activation = profileActivationGeneration
        let generation = plexAccountIdentityGenerations[accountID, default: 0]
        HandoffDiagnostics.emit("plex-home CLOUD_RECOVERY started")
        let result = await performPlexSwitch(
            accountID: accountID, homeUserID: binding.homeUserID, pin: nil,
            expectedGeneration: generation, expectedActivation: activation,
            refreshServerCredential: false
        )
        let token = try result.get()
        try Task.checkCancellation()
        guard activation == profileActivationGeneration,
              profile.id == profilesModel.activeProfileID,
              binding == profilesModel.activeProfile.homeUserBinding(forPlexAccount: accountID),
              accountsProviders.activeAccountIDs.contains(accountID),
              accountsProviders.accounts.first(where: { $0.id == accountID })?.credentialRevision
                == account.credentialRevision,
              discoverToken(for: accountID) == token else {
            throw CancellationError()
        }
        return token
    }

    /// Drops all Plex token overrides, falling back to stored (admin) tokens.
    private func clearPlexOverrides() {
        cachedIdentityAccounts.removeAll()
        foregroundReauthenticationAccounts.removeAll()
        cancelPlexReauthentication()
        cancelPINRequirementCheck()
        pendingBindingChange = nil
        pendingPlexPINRequest = nil
        plexPINEntryAvailability = .checking
        plexPINError = nil
        let accountIDs = Set(plexTokenOverrides.keys).union(plexResolvedHomeUser.keys)
        plexTokenOverrides.removeAll()
        plexDiscoverTokens.removeAll()
        plexOverrideCredentialRevisions.removeAll()
        plexResolvedHomeUser.removeAll()
        plexPINVerifiedHomeUser.removeAll()
        plexCredentialSources.removeAll()
        plexHomeAuthorizationScopes.removeAll()
        if !accountIDs.isEmpty {
            for accountID in accountIDs {
                accountsProviders.registry.invalidate(accountID: accountID)
                plexAccountIdentityGenerations[accountID, default: 0] += 1
            }
            plexIdentityGeneration += 1
            PlozzLog.boot("genBump=\(self.plexIdentityGeneration) site=clearPlexOverrides")
        }
    }

    /// Authenticates the Home user and optionally refreshes the server credential.
    /// Only a changed server credential advances the library identity generation.
    @discardableResult
    private func performPlexSwitch(
        accountID: String, homeUserID: String, pin: String?,
        expectedGeneration: Int? = nil, expectedActivation: Int,
        refreshServerCredential: Bool = true,
        confirmedUnprotectedUser: PlexHomeUser? = nil,
        selectionID: UUID? = nil
    ) async -> Result<String, Error> {
        guard expectedActivation == profileActivationGeneration,
              accountsProviders.activeAccountIDs.contains(accountID) else {
            return .failure(CancellationError())
        }
        let activationGeneration = profileActivationGeneration
        let profile = profilesModel.activeProfile
        let profileAccess = AutomaticSignInStore.Session.ProfileAccess(profile)
        let change = selectionID.flatMap { id in pendingBindingChange.flatMap { $0.id == id ? $0 : nil } }
        guard selectionID == nil || change.map(isCurrentBindingChange) == true,
              pendingBindingChange?.request.accountID != accountID || change != nil else {
            return .failure(CancellationError())
        }
        let savedBinding = profile.homeUserBinding(forPlexAccount: accountID)
        guard let account = accountsProviders.accounts.first(where: { $0.id == accountID }) else {
            return .failure(CancellationError())
        }
        let sharedAuthorization = pin == nil && confirmedUnprotectedUser == nil && selectionID == nil
            ? sharedHomeAuthorization(for: account, homeUserID: homeUserID)
            : nil
        let authorizationScope = sharedAuthorization?.scope
            ?? homeAuthorizationScope(for: account, homeUserID: homeUserID)
        let checksWithoutPIN = confirmedUnprotectedUser?.id == homeUserID
            && confirmedUnprotectedUser?.requiresPIN == false
            && confirmedUnprotectedUser?.pinRequirementVerified == true && pin == nil
        guard let binding = change?.binding ?? savedBinding,
              binding.homeUserID == homeUserID,
              (binding.requiresPIN == false && binding.pinRequirementVerified == true
                && hasResolvedWatchMutationIdentity(forAccountID: accountID))
                || pin?.isEmpty == false || checksWithoutPIN || sharedAuthorization != nil else {
            return .failure(CancellationError())
        }
        PlozzLog.auth.debug("performPlexSwitch acct=\(accountID) home=\(homeUserID) pin?=\(pin != nil)")
        guard let adminToken = accountsProviders.accountStore.token(for: accountID) else {
            // Surface a user-visible error instead of silently returning; otherwise a
            // PIN submission with no cached admin token vanishes (no dismissal, no error)
            // and the user can't tell whether the PIN was accepted.
            PlozzLog.auth.error("no admin token cached for acct=\(accountID) — surfacing error")
            if pin != nil { plexPINError = "Couldn’t reach this Plex account. Try signing in again." }
            return .failure(AppError.unauthorized)
        }
        func isCurrentSwitch() -> Bool {
            !Task.isCancelled
                && accountsProviders.activeAccountIDs.contains(accountID)
                && activationGeneration == profileActivationGeneration
                && profileAccess == .init(profilesModel.activeProfile)
                && profilesModel.activeProfile.homeUserBinding(forPlexAccount: accountID) == savedBinding
                && (change.map(isCurrentBindingChange) ?? (pendingBindingChange?.request.accountID != accountID))
                && accountsProviders.accounts.first(where: { $0.id == accountID }).map(CredentialSource.init)
                    == CredentialSource(account)
                && accountsProviders.accountStore.token(for: accountID) == adminToken
                && (expectedGeneration == nil || expectedGeneration == plexAccountIdentityGenerations[accountID, default: 0])
                && (sharedAuthorization == nil
                    || sharedHomeAuthorization(for: account, homeUserID: homeUserID) == sharedAuthorization)
        }
        do {
            try Task.checkCancellation()
            try OfflineMode.shared.requireNetworkAccess()
            let token: String
            if let sharedAuthorization {
                token = sharedAuthorization.token
            } else {
                token = try await plexHomeUserSwitch(homeUserID, pin, adminToken, accountsProviders.deviceID)
            }
            try Task.checkCancellation()
            guard isCurrentSwitch() else { return .failure(CancellationError()) }
            guard !token.isEmpty else { throw AppError.unauthorized }
            PlozzLog.auth.debug("Plex Home-user switch authenticated")
            // The Home roster proves who belongs to the Home, not which servers
            // they can browse. Resolve the specific server as this viewer.
            let serverToken = refreshServerCredential
                ? try await plexServerTokenResolve(account.server.id, token, accountsProviders.deviceID) : nil
            try Task.checkCancellation()
            guard isCurrentSwitch() else { return .failure(CancellationError()) }
            let currentSource = hasCurrentCredentialSource(for: accountID)
            let previousToken = currentSource ? plexTokenOverrides[accountID] : nil
            let changedUser = !currentSource || plexResolvedHomeUser[accountID] != homeUserID
            // A confirmed empty grant can still open this viewer's empty
            // library. The provider verifies emptiness with their own cloud
            // token; it must never receive the stored owner's credential.
            guard let resolvedToken = refreshServerCredential ? (serverToken ?? token) : previousToken,
                  !resolvedToken.isEmpty else { throw AppError.accessRestricted }
            if !refreshServerCredential,
               plexResolvedHomeUser[accountID] == homeUserID,
               let currentToken = discoverToken(for: accountID) {
                return .success(currentToken)
            }
            var liveBinding = binding
            if checksWithoutPIN {
                liveBinding.requiresPIN = false
                liveBinding.pinRequirementVerified = true
            } else if pin?.isEmpty == false || sharedAuthorization != nil {
                // Repair a legacy false flag without depending on a Home-user list.
                liveBinding.requiresPIN = true
                liveBinding.pinRequirementVerified = true
            }
            let verifier: ProfileLock?
            if !offlineSignInEnabled {
                verifier = nil
            } else if let pin, !pin.isEmpty {
                verifier = await Task.detached { ProfileLock.make(pin: pin) }.value
            } else {
                do {
                    let source = sharedAuthorization.flatMap { authorization in
                        accountsProviders.accounts.first { $0.id == authorization.accountID }
                    } ?? account
                    verifier = try offlineSignInStore.load(
                        profile: profilesModel.activeProfile, account: source
                    )?.pinVerifier
                } catch {
                    PlozzLog.auth.error("Could not read device-local offline sign-in proof")
                    verifier = nil
                }
            }
            guard isCurrentSwitch() else { return .failure(CancellationError()) }
            if refreshServerCredential {
                setPlexTokenOverride(resolvedToken, for: accountID)
                if changedUser, previousToken == resolvedToken {
                    plexOverrideCredentialRevisions[accountID] = CredentialRevision()
                }
            }
            // `token` IS the Home user's account-level plex.tv token — the one
            // Discover (the watchlist) needs, as opposed to the per-server token
            // installed above. Publish even when retaining a cached server token,
            // but only after all identity and credential guards have passed.
            plexDiscoverTokens.setToken(token, for: accountID)
            plexResolvedHomeUser[accountID] = homeUserID
            plexPINVerifiedHomeUser[accountID] = pin?.isEmpty == false || sharedAuthorization != nil ? homeUserID : nil
            plexCredentialSources[accountID] = CredentialSource(account)
            plexHomeAuthorizationScopes[accountID] = authorizationScope
            foregroundReauthenticationAccounts.remove(accountID)
            var updated = profilesModel.activeProfile
            if liveBinding != savedBinding {
                updated = updated.settingHomeUserBinding(liveBinding, forPlexAccount: accountID)
            }
            // Onboarding can save the intended binding before it is proved.
            // Answer only after this exact profile, server and user authenticate.
            let answeredQuestion = updated.resolveAccountAwaitingIdentity(accountID)
            if updated != profilesModel.activeProfile { profilesModel.update(updated) }
            if change != nil { pendingBindingChange = nil }
            cachedIdentityAccounts.remove(accountID)
            if offlineSignInEnabled && refreshServerCredential && (liveBinding.requiresPIN != true || verifier != nil) {
                do {
                    try offlineSignInStore.save(
                        profile: profilesModel.activeProfile, account: account, pinVerifier: verifier,
                        serverToken: resolvedToken
                    )
                } catch {
                    PlozzLog.auth.error("Could not save device-local offline sign-in proof")
                }
            }
            HandoffDiagnostics.emit("plex-home SWITCH cloudReady=true serverRefresh=\(refreshServerCredential)")
            plexHomeUserTokenCache.remove(account: accountID, homeUser: homeUserID)
            if refreshServerCredential {
                let completedPINRequest = pendingPlexPINRequest?.accountID == accountID
                    && pendingPlexPINRequest?.homeUserID == homeUserID
                if completedPINRequest {
                    pendingPlexPINRequest = nil
                    plexPINEntryAvailability = .checking
                    plexPINError = nil
                }
                // A cloud-only repair must leave the browsing tree and its
                // provider credential revision intact.
                if previousToken != resolvedToken || changedUser {
                    accountsProviders.registry.invalidate(accountID: accountID)
                    bumpIdentityGeneration(for: accountID, site: "performPlexSwitch")
                } else {
                    PlozzLog.boot("refresh unchanged — no genBump acct=\(accountID) home=\(homeUserID)")
                    if answeredQuestion { onIdentityChanged() }
                }
                // Other servers in this login reuse the authorized Home session.
                if completedPINRequest { ensurePlexIdentityForActiveProfile() }
            }
            if refreshServerCredential || previousToken != nil {
                rememberAutomaticSignInIfReady()
            }
            return .success(token)
        } catch is CancellationError {
            return .failure(CancellationError())
        } catch AppError.unauthorized {
            guard isCurrentSwitch() else {
                return .failure(CancellationError())
            }
            invalidateCachedIdentity(for: accountID)
            PlozzLog.auth.info("Plex Home-user switch unauthorized")
            HandoffDiagnostics.emit("plex-home SWITCH failed=unauthorized")
            if refreshServerCredential, !checksWithoutPIN,
               pendingPlexPINRequest?.accountID == accountID {
                plexPINError = ProfileLockCopy.incorrectPIN
            }
            return .failure(AppError.unauthorized)
        } catch {
            guard isCurrentSwitch() else {
                return .failure(CancellationError())
            }
            PlozzLog.auth.error("Plex Home-user switch request failed")
            HandoffDiagnostics.emit("plex-home SWITCH failed=request")
            if refreshServerCredential, pendingPlexPINRequest?.accountID == accountID {
                plexPINError = ProfileLockCopy.plexSwitchFailed
            }
            return .failure(error)
        }
    }

    // MARK: Account lifecycle hooks (called by AppState's Events domain)

    /// Old imports have only local account keys. Capture their exact Plex identity
    /// while the signed-in accounts still identify the owner of each key.
    public func preserveLegacyOrigins(beforeRemoving ids: Set<String>) {
        let accounts = accountsProviders.accounts
        guard accounts.contains(where: { ids.contains($0.id) && $0.server.provider == .plex }) else { return }
        do {
            guard Set(try profilesModel.confirmedSourceRoster()) == Set(profilesModel.profiles) else {
                throw AppError.conflict
            }
            for var profile in profilesModel.profilesForSync where profile.plexHomeImportIdentity == nil {
                var keys = Set(profile.plexHomeUserBindings?.keys.map { $0 } ?? [])
                if let legacy = profile.plexHomeUserAccountID { keys.insert(legacy) }
                guard !keys.isDisjoint(with: ids) else { continue }
                let origins = keys.compactMap { key -> PlexHomeImportIdentity? in
                    guard let account = accounts.first(where: { $0.id == key && $0.server.provider == .plex }),
                          !account.userID.isEmpty, account.userID != "plex-user",
                          let binding = profile.homeUserBinding(forPlexAccount: key), !binding.homeUserID.isEmpty
                    else { return nil }
                    return .init(ownerUserID: account.userID, homeUserID: binding.homeUserID)
                }
                guard origins.count == keys.count, let origin = origins.first,
                      origins.allSatisfy({ $0 == origin }) else { continue }
                profile.plexHomeImportIdentity = origin
                profilesModel.update(profile)
                try profilesModel.confirmPersistedProfile(profile)
            }
        } catch {
            // A profile storage failure must not prevent the viewer from signing out.
            PlozzLog.auth.error("Could not preserve legacy Plex profile identity before sign-out")
        }
    }

    /// Forgets an account's Plex Home-user identity — drops any token override,
    /// the resolved-user marker, and every cached token for it. Called when an
    /// account is removed or signed out.
    public func forgetAccount(_ id: String) {
        if pendingPlexPINRequest?.accountID == id { cancelPlexReauthentication() }
        if pendingBindingChange?.request.accountID == id { discardPendingBindingChange() }
        if pinRequirementCheck?.context.request.accountID == id { cancelPINRequirementCheck() }
        if pendingPlexPINRequest?.accountID == id {
            pendingPlexPINRequest = nil
            plexPINEntryAvailability = .checking
            plexPINError = nil
        }
        invalidateAutomaticSignInSession()
        setPlexTokenOverride(nil, for: id)
        plexResolvedHomeUser[id] = nil
        plexCredentialSources[id] = nil
        plexHomeUserTokenCache.removeAll(account: id)
        // Invalidates any refresh still awaiting the network for this account.
        // Removal changes neither the profile's binding nor — without this — the
        // generation, so a switch that was already in flight would pass both
        // guards and re-install (and re-cache) credentials for an account the
        // user has just signed out of.
        bumpIdentityGeneration(for: id, site: "forgetAccount")
    }

    /// Wipes ALL Plex Home-user state (overrides, revisions, resolved-user map,
    /// the whole token cache, and any pending PIN / user-selection). Used by the
    /// debug "reset to first run" path once every account is gone.
    public func resetAllForDebug() {
        cancelPlexReauthentication()
        cancelPINRequirementCheck()
        pendingBindingChange = nil
        profileActivationGeneration += 1
        reconciledProfileID = nil
        startupProfileAccess = nil
        authenticatedProfileAccess = nil
        setAutomaticallySignIn(false, profileIsUnlocked: false)
        plexTokenOverrides.removeAll()
        plexDiscoverTokens.removeAll()
        plexAccountIdentityGenerations.removeAll()
        plexOverrideCredentialRevisions.removeAll()
        plexResolvedHomeUser.removeAll()
        plexPINVerifiedHomeUser.removeAll()
        plexCredentialSources.removeAll()
        plexHomeAuthorizationScopes.removeAll()
        plexHomeUserTokenCache.removeAll()
        clearUserSelection()
        pendingPlexPINRequest = nil
        plexPINEntryAvailability = .checking
        plexPINError = nil
    }

    /// Presents a previously fetched roster synchronously (e.g. a presentation fixture).
    func presentUserSelection(_ selection: PendingPlexUserSelection?) {
        guard var selection else { clearUserSelection(); return }
        beginOnboarding(accountIDs: selection.applyToAccountIDs, id: selection.id)
        if let owner = accountsProviders.accounts.first(where: { $0.id == selection.accountID }) {
            captureMatches(in: &selection, owner: owner, initiatingProfileID: profilesModel.activeProfileID)
        }
        presentPreparedUserSelection(selection)
    }

    /// Clears the pending user selection once the onboarding step consumes it.
    public func clearUserSelection() {
        importedOnboardingProfiles = [:]
        onboardingRequest = nil
        pendingPlexUserSelection = nil
    }
}
