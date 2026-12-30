import Foundation
import Observation
import CoreModels
import CoreNetworking
import MediaTransportCore
import FeatureAuthCore
import CryptoKit
import FeatureLiveTVCore
import CoreSecureStore
import CoreUI

@MainActor
@Observable
public final class AccountsProvidersModel {
    @ObservationIgnored public var onLocalAccountAuthentication: (String) -> Void = { _ in }
    public private(set) var activeSignInGeneration: UInt64 = 0

    public func didAuthenticateLocally(accountID: String) {
        onLocalAccountAuthentication(accountID)
        // A successful relink can return the same token, so token changes alone cannot tell
        // consumers when to rebuild providers.
        if activeAccountIDs.contains(accountID) { activeSignInGeneration &+= 1 }
    }

    public private(set) var accounts: [Account] = []
    /// An empty account list before the first reload is not evidence of sign-out. Pruning
    /// against it discards valid saved snapshots.
    public private(set) var hasResolvedAccounts = false
    private var publishedAccountIDs: Set<String> = []
    private var publishedProfileID: String?
    private var publishedSelection: [String]?
    public var activeAccountIDs: Set<String> {
        guard !accountSelectionIsUnavailable, publishedProfileID == profilesModel.activeProfileID,
              publishedSelection == profilesModel.storedActiveAccountIDs(for: profilesModel.activeProfileID)
        else { return [] }
        return publishedAccountIDs
    }
    @ObservationIgnored private var lastReloadedViewer: AutomaticSignInStore.Session.ProfileAccess?

    public private(set) var watchesNothingByChoice = false
    public var localProviders: [String: any MediaProvider]?

    @ObservationIgnored
    public let accountStore: AccountPersisting
    @ObservationIgnored
    public let registry: ProviderRegistry

    @ObservationIgnored
    private let profilesModel: ProfilesModel
    @ObservationIgnored private let serverPhotos = ServerPhotoRefresh()

    public func refreshProfilePhotos() {
        serverPhotos.schedule(hub: self, profiles: profilesModel, foreground: true)
    }

    func applyAccountPhoto(_ url: URL?, homeUserID: String?, expected: Account) throws {
        guard let index = accounts.firstIndex(where: { $0.id == expected.id }),
              accounts[index].credentialRevision == expected.credentialRevision else { throw AppError.conflict }
        let current = accounts[index]
        var updated = current
        updated.setPhoto(url, homeUserID: homeUserID)
        guard updated != current else { return }
        try accountStore.updateAvatar(expected: current, url: url, homeUserID: homeUserID)
        accounts[index] = updated
    }
    @ObservationIgnored
    private var liveTVAuthorizationCache: [String: (fingerprint: String, digest: String)] = [:]
    @ObservationIgnored private var sourceDiagnosticObserver: ObservationLease?
    public let historyRuntime = TrackerHistoryRuntime()
    public var historyProfile: Profile { profilesModel.activeProfile }
    @ObservationIgnored public var activePlaybackSettings: @MainActor () -> PlaybackSettingsModel? = { nil }
    @ObservationIgnored public weak var trackerLibraryIndex: IdentityIndexSnapshotStore?
    @ObservationIgnored private var fallbackPlaybackSettings: PlaybackSettingsModel?
    @ObservationIgnored private var trackerWatchHistoryLoader: TrackerWatchHistoryLoader?
    public func bindTrackerWatchHistory(_ readers: [any TrackerHistorySyncReading],
                                        isAuthorized: @escaping @MainActor () -> Bool) {
        trackerWatchHistoryLoader = TrackerWatchHistoryLoader(readers: readers) { [weak self] in
            guard let self else { return nil }
            return (trackerWatchHistory, profilesModel.activeNamespace, isAuthorized(), trackerHistorySyncIsForeground)
        }
    }

    public var trackerWatchHistory: TrackerWatchHistory {
        let namespace = profilesModel.activeNamespace
        let model: PlaybackSettingsModel
        if let active = activePlaybackSettings(), active.namespace == namespace { model = active }
        else if let fallbackPlaybackSettings, fallbackPlaybackSettings.namespace == namespace { model = fallbackPlaybackSettings }
        else {
            model = PlaybackSettingsModel(store: PlaybackSettingsStore(namespace: namespace))
            fallbackPlaybackSettings = model
        }
        model.trackerWatchHistory.libraryIndex = trackerLibraryIndex
        return model.trackerWatchHistory
    }

    @ObservationIgnored
    public var tokenResolver: @MainActor (String) -> String? = { _ in nil }
    @ObservationIgnored
    public var credentialRevision: @MainActor (Account) -> CredentialRevision = { $0.credentialRevision }
    @ObservationIgnored
    public var cloudTokenResolver: @MainActor (Account, CredentialRevision) async throws -> String? = { _, _ in nil }
    @ObservationIgnored var embyConnectService: (String) -> EmbyConnectService = { .init(deviceID: $0) }
    @ObservationIgnored
    public var onActiveAccountsChanged: @MainActor (Set<String>, [Account]) -> Void = { _, _ in }
    public var onAccountsInvalidated: @MainActor () -> Void = {}
    @ObservationIgnored private let removedAccountIDs: () -> Set<String>

    public init(
        accountStore: AccountPersisting,
        registry: ProviderRegistry,
        profilesModel: ProfilesModel,
        removedAccountIDs: @escaping () -> Set<String> = { RemovedAccountsStore().removedIDs }
    ) {
        self.accountStore = accountStore
        self.registry = registry
        self.profilesModel = profilesModel
        self.removedAccountIDs = removedAccountIDs
        try? prepareSourceRegistration()
        let token = NotificationCenter.default.addObserver(
            forName: LiveTVSourceDiagnostics.snapshotRequested, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureLiveTVSourceDiagnostics() }
        }
        sourceDiagnosticObserver = ObservationLease(center: .default, token: token)
    }

    public var deviceID: String { accountStore.deviceID() }

    public func configureAuthenticatedArtwork() {
        ArtworkSession.authenticatedLoader = { [weak self] reference in
            guard let self else { throw AppError.cancelled }
            let profileID = self.profilesModel.activeProfileID
            @MainActor func authorizedProvider() throws -> any AuthenticatedArtworkProviding {
                guard self.localProviders == nil, !self.accountSelectionIsUnavailable,
                      self.profilesModel.activeProfileID == profileID,
                      self.homeAccounts.contains(where: {
                          $0.account.id == reference.accountID
                            && self.credentialRevision($0.account) == reference.credentialRevision
                      }),
                      let provider = self.provider(forAccountID: reference.accountID)
                        as? any AuthenticatedArtworkProviding else { throw AppError.unauthorized }
                return provider
            }
            let bytes = try await authorizedProvider().artworkData(for: reference)
            try Task.checkCancellation()
            _ = try authorizedProvider()
            return bytes
        }
    }

    public func downloadUserID(for accountID: String, profileID: String) -> String? {
        guard profilesModel.activeProfileID == profileID, activeAccountIDs.contains(accountID),
              let account = accounts.first(where: { $0.id == accountID }) else { return nil }
        return WatchMutationServerScope.AccountIdentity(
            account: account, profile: profilesModel.activeProfile
        ).downloadUserID
    }

    public func profileUnlockAccount(for error: AppError) -> Account? {
        guard case let .profilePINRequired(id, revision) = error, !accountSelectionIsUnavailable else { return nil }
        return navigationAccounts.first { $0.id == id && $0.credentialRevision == revision && $0.server.provider == .silo }
    }

    public func makeAccountReauthentication(
        account: Account, profilePINOnly: Bool = false,
        isAuthorized: @escaping () -> Bool, onComplete: @escaping () -> Void
    ) -> AccountReauthenticationModel {
        let profile = AutomaticSignInStore.Session.ProfileAccess(profilesModel.activeProfile)
        let generation = profilesModel.selectionGeneration
        return AccountReauthenticationModel(
            account: account, deviceID: deviceID, store: accountStore,
            isAuthorized: { [weak self] in
                guard let self else { return false }
                return generation == self.profilesModel.selectionGeneration
                    && profile == .init(self.profilesModel.activeProfile) && isAuthorized()
                    && (try? self.profilesModel.confirmedSourceMembership(for: profile.id).contains(account.id)) == true
            },
            profileVerifier: profilePINOnly ? { [weak self] in
                guard let self, self.accounts.contains(account),
                      let verifier = self.provider(forAccountID: account.id) as? any ServerProfilePINVerifying
                else { throw AppError.conflict }
                return verifier
            } : nil,
            onAuthenticated: { [weak self] in self?.onLocalAccountAuthentication(account.id) },
            onComplete: { [weak self] in
                guard let self else { return }
                if self.activeAccountIDs.contains(account.id) { self.activeSignInGeneration &+= 1 }
                self.registry.invalidate(accountID: account.id)
                self.reloadAccounts()
                onComplete()
            }
        )
    }

    private var accountSelectionIsUnavailable: Bool {
        !profilesModel.sourceMembershipsPrepared ||
            profilesModel.unconfirmedAccountSelectionProfileIDs.contains(profilesModel.activeProfileID)
    }

    public var pendingIdentityAccount: Account? {
        let pending = profilesModel.activeProfile.pendingIdentityAccountIDs
        guard !pending.isEmpty else { return nil }
        let active = activeAccountIDs
        return accounts.filter {
            $0.server.provider == .plex && active.contains($0.id) && pending.contains($0.id)
        }.min { $0.id < $1.id }
    }

    public var activeProfileAwaitsIdentity: Bool {
        pendingIdentityAccount != nil
    }

    public var liveTVServerChoices: [LiveTVServerChoice] {
        guard !accountSelectionIsUnavailable else { return [] }
        return accounts.compactMap { account in
            guard activeAccountIDs.contains(account.id),
                  let kind = Self.liveTVKind(account.server.provider) else { return nil }
            let name = account.server.name.isEmpty
                ? (account.server.baseURL.host ?? kind.rawValue)
                : account.server.name
            return LiveTVServerChoice(
                id: account.id, name: name, userName: account.userName, kind: kind
            )
        }
    }

    public var liveTVAuthorizationID: String {
        let identities = accounts.filter { activeAccountIDs.contains($0.id) }
            .map(liveTVAuthorizationID(for:)).sorted()
        return profilesModel.activeProfileID + (localProviders == nil ? "|online|" : "|offline|")
            + identities.joined(separator: "|")
    }

    public var watchMutationServerScope: WatchMutationServerScope {
        let primaryID = primaryActiveAccount?.id
        return WatchMutationServerScope(
            profile: profilesModel.activeProfile,
            accounts: accounts.filter { activeAccountIDs.contains($0.id) || $0.id == primaryID }
        )
    }

    public func requireWatchMutationServerScope(
        _ scope: WatchMutationServerScope,
        isPlexIdentityResolved: (String) -> Bool
    ) throws {
        guard profilesModel.activeProfileID == scope.profileID else {
            throw WatchMutationServerScopeError.unavailable
        }
        let current = watchMutationServerScope
        guard scope.accounts.allSatisfy({ expected in
            current.accounts.contains(expected)
                && (expected.providerKind != .plex || isPlexIdentityResolved(expected.accountID))
        }) else {
            throw WatchMutationServerScopeError.unavailable
        }
    }

    public func isCurrentWatchMutationServerScope(
        _ scope: WatchMutationServerScope?,
        isPlexIdentityResolved: (String) -> Bool
    ) -> Bool {
        guard let scope else { return true }
        do {
            try requireWatchMutationServerScope(scope, isPlexIdentityResolved: isPlexIdentityResolved)
            return true
        } catch {
            return false
        }
    }

    /// Suspending between validation and provider lookup can route a watch mutation to a
    /// different viewer after a profile switch.
    public func provider(
        forWatchMutationAccountID accountID: String,
        isPlexIdentityResolved: (String) -> Bool
    ) -> (any MediaProvider)? {
        if let scope = WatchMutationDeliveryAuthorization.current?.serverScope {
            guard scope.accounts.contains(where: { $0.accountID == accountID }) else { return nil }
            do {
                try requireWatchMutationServerScope(scope, isPlexIdentityResolved: isPlexIdentityResolved)
            } catch {
                return nil
            }
        }
        return provider(forAccountID: accountID)
    }

    public func liveTVProviderResolver() -> LiveTVServerProviderResolver {
        let expectedProfile = profilesModel.activeProfileID
        return { [weak self] accountID in
            guard let self, self.profilesModel.activeProfileID == expectedProfile,
                  !self.accountSelectionIsUnavailable,
                  self.activeAccountIDs.contains(accountID),
                  let account = self.accounts.first(where: { $0.id == accountID }),
                  let kind = Self.liveTVKind(account.server.provider),
                  let provider = self.provider(forAccountID: accountID) as? any ServerLiveTVProviding
            else { return nil }
            return LiveTVAuthorizedServerProvider(
                accountID: accountID, authorizationID: self.liveTVAuthorizationID(for: account),
                kind: kind, provider: provider, viewerScopeID: self.liveTVViewerScopeID(for: account)
            )
        }
    }

    private func liveTVViewerScopeID(for account: Account) -> String? {
        let identity = WatchMutationServerScope.AccountIdentity(account: account, profile: profilesModel.activeProfile)
        guard !identity.accountID.isEmpty, !identity.serverID.isEmpty, !identity.userID.isEmpty,
              identity.plexHomeUserID?.isEmpty != true else { return nil }
        let fields = [profilesModel.activeProfileID, identity.accountID, identity.downloadUserID]
        let fingerprint = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(fingerprint.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func liveTVAuthorizationID(for account: Account) -> String {
        let fields = [
            profilesModel.activeProfileID, account.id, account.server.id,
            account.server.provider.rawValue, account.server.baseURL.absoluteString,
            account.userID, account.deviceID, credentialRevision(account).rawValue.uuidString,
            liveTVViewerScopeID(for: account) ?? "unscoped"
        ] + (account.server.connectionURLs ?? []).map(\.absoluteString)
        let fingerprint = fields.map { "\($0.utf8.count):\($0)" }.joined()
        if let cached = liveTVAuthorizationCache[account.id],
           cached.fingerprint.utf8.elementsEqual(fingerprint.utf8) {
            return cached.digest
        }
        let digest = SHA256.hash(data: Data(fingerprint.utf8)).map { String(format: "%02x", $0) }.joined()
        liveTVAuthorizationCache[account.id] = (fingerprint, digest)
        return digest
    }

    private static func liveTVKind(_ kind: ProviderKind) -> LiveTVPrototypeSource? {
        switch kind {
        case .plex: .plex
        case .jellyfin: .jellyfin
        case .emby: .emby
        case .iptv: .iptv
        case .mediaShare, .silo, .subsonic: nil
        }
    }

    public var primaryProvider: (any MediaProvider)? {
        if let localProviders {
            return primaryActiveAccount.flatMap { localProviders[$0.id] }
        }
        guard let account = primaryActiveAccount,
              let token = tokenResolver(account.id) else { return nil }
        return resolveProvider(for: providerResolutionContext(for: account, token: token))
    }

    public var primaryActiveAccount: Account? {
        guard !accountSelectionIsUnavailable else { return nil }
        return accounts.first { activeAccountIDs.contains($0.id) }
    }

    public var resolvedActiveAccounts: [ResolvedAccount] {
        guard !accountSelectionIsUnavailable else { return [] }
        if let localProviders {
            return accounts.compactMap { account in
                guard activeAccountIDs.contains(account.id), let provider = localProviders[account.id] else { return nil }
                return resolvedAccount(account, provider: provider)
            }
        }
        return accounts.compactMap { account in
            guard activeAccountIDs.contains(account.id),
                  let token = tokenResolver(account.id),
                  let provider = resolveProvider(
                      for: providerResolutionContext(for: account, token: token)
                  )
            else { return nil }
            return resolvedAccount(account, provider: provider)
        }
    }

    public func resolvedAccounts(withIDs ids: [String]) -> [ResolvedAccount] {
        guard !accountSelectionIsUnavailable else { return [] }
        if let localProviders {
            return accounts.compactMap { account in
                guard ids.contains(account.id), activeAccountIDs.contains(account.id),
                      let provider = localProviders[account.id] else { return nil }
                return resolvedAccount(account, provider: provider)
            }
        }
        return ids.compactMap { id in
            guard activeAccountIDs.contains(id), let account = accounts.first(where: { $0.id == id }),
                  let token = tokenResolver(account.id),
                  let provider = resolveProvider(
                      for: providerResolutionContext(for: account, token: token)
                  )
            else { return nil }
            return resolvedAccount(account, provider: provider)
        }
    }

    public var homeAccounts: [ResolvedAccount] { resolvedActiveAccounts }

    /// Configured sources count for navigation while credentials are pending, but their
    /// presence does not authorize data access.
    public var navigationAccounts: [Account] {
        let ids = activeAccountIDs
        return accounts.filter { ids.contains($0.id) }
    }

    private func resolvedAccount(_ account: Account, provider: any MediaProvider) -> ResolvedAccount {
        ResolvedAccount(
            account: account, provider: provider,
            plexHomeUserID: account.server.provider == .plex
                ? profilesModel.activeProfile.homeUserBinding(forPlexAccount: account.id)?.homeUserID : nil,
            credentialRevision: credentialRevision(account)
        )
    }

    public func provider(forAccountID id: String) -> (any MediaProvider)? {
        guard activeAccountIDs.contains(id), !accountSelectionIsUnavailable else { return nil }
        if let localProviders {
            return localProviders[id]
        }
        guard let account = accounts.first(where: { $0.id == id }),
              let token = tokenResolver(account.id)
        else { return nil }
        return resolveProvider(for: providerResolutionContext(for: account, token: token))
    }

    public func providerResolutionContext(
        for account: Account,
        token: String
    ) -> ProviderResolutionContext {
        let localMediaContext = account.server.provider.supportsVideoHistoryProjection
            ? LocalMediaContext(
                accountID: account.id,
                profileID: profilesModel.activeProfileID,
                profileNamespace: profilesModel.activeNamespace,
                serverUserID: account.server.provider == .plex
                    ? (profilesModel.activeProfile.homeUserBinding(forPlexAccount: account.id)?.homeUserID ?? account.userID)
                    : nil
            )
            : nil
        let revision = credentialRevision(account)
        let cloudTokenResolver: (@Sendable () async throws -> String?)?
        if account.server.provider == .plex {
            cloudTokenResolver = { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.cloudTokenResolver(account, revision)
            }
        } else {
            cloudTokenResolver = nil
        }
        let embyConnectionToken: (@Sendable () async throws -> String)?
        if account.server.provider == .emby, accountStore.requiresEmbyConnectExchange(for: account) {
            let generation = profilesModel.selectionGeneration
            embyConnectionToken = { @MainActor [weak self] in
                guard let self else { throw CancellationError() }
                @MainActor func currentAccount() throws -> Account {
                    guard self.profilesModel.selectionGeneration == generation,
                          self.localProviders == nil, self.activeAccountIDs.contains(account.id),
                          let current = self.accounts.first(where: { $0.id == account.id }),
                          current.credentialRevision == revision else { throw AppError.conflict }
                    return current
                }
                let expected = try currentAccount()
                guard let grant = try self.accountStore.embyConnectGrant(for: expected) else { throw AppError.conflict }
                let session = try await self.embyConnectService(expected.deviceID).reconnect(grant, account: expected)
                try Task.checkCancellation()
                guard try currentAccount() == expected,
                      try self.accountStore.embyConnectGrant(for: expected) == grant else { throw AppError.conflict }
                return session.accessToken
            }
        } else {
            embyConnectionToken = nil
        }
        return ProviderResolutionContext(
            session: account.session(token: token),
            accountID: account.id,
            credentialRevision: revision,
            localMediaContext: localMediaContext,
            trackerWatchHistory: account.server.provider.supportsVideoHistoryProjection ? trackerWatchHistory : nil,
            cloudTokenResolver: cloudTokenResolver, embyConnectionToken: embyConnectionToken
        )
    }

    public func trackerWatchHistory(forProfileID id: String) -> TrackerWatchHistory? {
        profilesModel.activeProfileID == id ? trackerWatchHistory : nil
    }

    private func resolveProvider(for context: ProviderResolutionContext) -> (any MediaProvider)? {
        do {
            return try registry.provider(for: context)
        } catch {
            PlozzLog.app.error("Provider resolution failed for account \(context.accountID): \(error)")
            return nil
        }
    }

    public func activeAccountIDs(forProfile id: String) -> [String] {
        guard profilesModel.sourceMembershipsPrepared else { return [] }
        let known = Set(accounts.map(\.id))
        return (profilesModel.storedActiveAccountIDs(for: id) ?? []).filter(known.contains)
    }

    public func scopedSetupDescriptors(_ candidates: [SyncedAccountDescriptor]) -> [SyncedAccountDescriptor] {
        guard !accountSelectionIsUnavailable else { return [] }
        let members = Set(profilesModel.storedActiveAccountIDs(for: profilesModel.activeProfileID) ?? [])
        return candidates.compactMap { candidate in
            guard members.contains(candidate.id) else { return nil }
            guard candidate.provider == .iptv else { return candidate }
            var display = candidate
            display.serverName = candidate.provider.displayName
            display.candidateBaseURLs = []
            display.userName = ""
            display.avatarURL = nil
            return display
        }
    }

    public func profileShowsPINLock(_ profile: Profile) -> Bool {
        let plexIDs = Set(accounts.filter { $0.server.provider == .plex }.map(\.id))
        return profile.showsPINLock(
            activePlexAccountIDs: Set(activeAccountIDs(forProfile: profile.id)).intersection(plexIDs)
        )
    }

    public func prepareSourceRegistration() throws {
        try profilesModel.prepareSourceMemberships {
            let legacy = try accountStore.legacySourceSelection()
            let removed = removedAccountIDs()
            return (legacy.active.filter { !removed.contains($0) }, legacy.playlists)
        }

    }

    public func connectedIPTVMode(accountID: String) throws -> IPTVCredential.Mode {
        guard activeAccountIDs.contains(accountID),
              accounts.contains(where: { $0.id == accountID && $0.server.provider == .iptv }),
              try profilesModel.confirmedSourceMembership(for: profilesModel.activeProfileID).contains(accountID),
              let token = accountStore.token(for: accountID) else { throw AppError.unauthorized }
        return try IPTVCredential.decode(token).mode
    }

    public func configureAuthenticatedHTTP(_ resolver: ManagedAuthenticatedHTTPResolver) {
        resolver.configure { [weak self] locator in
            guard let self, activeAccountIDs.contains(locator.accountID),
                  let published = accounts.first(where: { $0.id == locator.accountID }),
                  let account = accountStore.loadAccounts().first(where: { $0.id == locator.accountID }),
                  account.server.provider == locator.provider, published.server.provider == locator.provider,
                  account.userID == published.userID, account.server.id == published.server.id,
                  account.credentialRevision == published.credentialRevision,
                  credentialRevision(account) == locator.credentialRevision,
                  let token = tokenResolver(account.id), !token.isEmpty else {
                throw MediaTransportError.authentication(reason: "inactive authenticated HTTP identity")
            }
            let provider = published.connectionScopeKey == account.connectionScopeKey
                ? self.provider(forAccountID: account.id) : nil
            let origin = provider as? any AuthenticatedHTTPOriginProviding
            if account.server.provider == .emby, accountStore.requiresEmbyConnectExchange(for: account),
               origin == nil { throw AppError.conflict }
            guard account.server.provider != .plex || origin != nil else {
                throw MediaTransportError.unsupportedCapability("dynamic authenticated HTTP origin")
            }
            return ManagedAuthenticatedHTTPResolver.Context(
                provider: locator.provider, accountID: account.id, credentialRevision: locator.credentialRevision,
                baseURL: origin?.authenticatedHTTPOrigin ?? account.server.baseURL, token: token,
                resourceResolver: provider as? any ProviderHTTPResourceResolving, originProvider: origin,
                connectionScopeKey: "\(profilesModel.selectionGeneration)|\(profilesModel.activeProfileID)|\(account.connectionScopeKey)"
            )
        }
    }

    public func beginSourceAuthentication() throws {
        try prepareSourceRegistration()
        try profilesModel.confirmPersistedProfile(profilesModel.activeProfile)
        _ = try profilesModel.confirmedSourceMembership(for: profilesModel.activeProfileID)
    }

    public func connectAuthenticatedSource(_ account: Account) throws {
        guard account.server.provider != .plex else { return }
        let profileID = profilesModel.activeProfileID
        try profilesModel.addSourceMemberships([account.id], for: profileID)
        if account.server.provider == .iptv {
            let store = LiveTVSourceStorage.approvalAwareStore(profileID: profileID, namespace: profilesModel.activeNamespace)
            try store.restoreRemovedServer(.init(
                id: LiveTVServerEnrollmentCoordinator.sourceID(accountID: account.id),
                name: account.server.name, accountID: account.id
            ))
        }
    }

    public func registerMediaShare(
        _ prepared: PreparedMediaShareAccount, using service: MediaShareAccountConfigurationService
    ) throws {
        try beginSourceAuthentication()
        try service.persist(prepared)
        try connectAuthenticatedSource(prepared.account)
    }

    public func needsPlexConnectionDecision(for accountID: String) throws -> Bool {
        let roster = try profilesModel.confirmedSourceRoster()
        return try !roster.contains {
            if $0.homeUserBinding(forPlexAccount: accountID) != nil { return true }
            return try profilesModel.confirmedSourceMembership(for: $0.id).contains(accountID)
        }
    }

    public func beginsFirstRun(adding provider: ProviderKind) throws -> Bool {
        guard !profilesModel.firstRunProfileSetupComplete else { return false }
        if accounts.isEmpty { return true }
        guard provider == .plex, accounts.allSatisfy({ $0.server.provider == .plex }),
              try profilesModel.confirmedSourceRoster().count == 1 else { return false }
        return try profilesModel.confirmedSourceMembership(for: profilesModel.activeProfileID).isEmpty
    }

    public func recoverablePlaylistAccountIDs(referencedBy configuration: LiveTVSourcesConfiguration) -> Set<String> {
        profilesModel.legacyPlaylistRecoveryIDs.intersection(configuration.servers.map(\.accountID))
            .intersection(accounts.filter { $0.server.provider == .iptv }.map(\.id))
    }

    public func recoverPlaylistAccount(
        _ id: String, referencedBy configuration: LiveTVSourcesConfiguration, for profileID: String
    ) throws {
        guard recoverablePlaylistAccountIDs(referencedBy: configuration).contains(id),
              accountStore.loadAccounts().contains(where: { $0.id == id && $0.server.provider == .iptv }),
              !removedAccountIDs().contains(id) else { throw AppError.unauthorized }
        try profilesModel.restoreLegacyPlaylistMembership(id, for: profileID)
        refreshActiveAccountSelection()
    }

    public func reloadAccounts(updatingServerAddressesFor addressAccountID: String? = nil, usePreparedSession: Bool = false) {
        try? prepareSourceRegistration()
        profilesModel.retryUnconfirmedAccountSelections()
        liveTVAuthorizationCache = [:]
        let removed = removedAccountIDs()
        let roster = usePreparedSession ? accountStore.sessionAccounts() : accountStore.loadAccounts()
        let revoked = roster.filter { removed.contains($0.id) }
        for account in revoked {
            do { try accountStore.remove(id: account.id) }
            catch { PlozzLog.auth.error("Household account removal is pending local credential storage recovery") }
        }
        // Household revocation takes effect even if Keychain deletion fails and the
        // credential remains on disk.
        let updated = revoked.isEmpty ? roster : accountStore.loadAccounts().filter { !removed.contains($0.id) }
        let viewer = AutomaticSignInStore.Session.ProfileAccess(profilesModel.activeProfile)
        let selectedIDs = Set(profilesModel.storedActiveAccountIDs(for: viewer.id) ?? [])
        if let addressAccountID,
           viewer == lastReloadedViewer, !accountSelectionIsUnavailable,
           activeAccountIDs == selectedIDs.intersection(updated.map(\.id)),
           let account = updated.first(where: { $0.id == addressAccountID }),
           accounts.map({ old in
               var expected = old
               if old.id == addressAccountID {
                   expected.server.alternateConnectionURLs = account.server.alternateConnectionURLs
               }
               return expected
           }) == updated {
            registry.updateServerAddresses(accountID: addressAccountID,
                                           alternatives: account.server.alternateConnectionURLs ?? [])
        } else {
            let retained = updated.compactMap { account -> ProviderResolutionContext? in
                let isMediaShare = account.server.provider == .mediaShare
                guard [.mediaShare, .silo, .iptv].contains(account.server.provider), viewer == lastReloadedViewer,
                      localProviders == nil, !accountSelectionIsUnavailable,
                      activeAccountIDs.contains(account.id), selectedIDs.contains(account.id),
                      let token = tokenResolver(account.id), isMediaShare || !token.isEmpty else { return nil }
                return providerResolutionContext(for: account, token: token)
            }
            registry.invalidateCache(preserving: retained)
        }
        lastReloadedViewer = viewer
        onAccountsInvalidated()
        accounts = updated
        hasResolvedAccounts = true
        publishActiveAccountSelection()
    }

    public func refreshActiveAccountSelection() {
        profilesModel.retryUnconfirmedAccountSelections()
        let resolved = Set(activeAccountIDs(forProfile: profilesModel.activeProfileID))
        for id in publishedAccountIDs.subtracting(resolved) {
            registry.invalidate(accountID: id)
        }
        onAccountsInvalidated()
        publishActiveAccountSelection()
    }

    private func publishActiveAccountSelection() {
        let resolved = Set(activeAccountIDs(forProfile: profilesModel.activeProfileID))
        publishedProfileID = profilesModel.activeProfileID
        publishedSelection = profilesModel.storedActiveAccountIDs(for: profilesModel.activeProfileID)
        publishedAccountIDs = resolved
        watchesNothingByChoice = resolved.isEmpty
            && !accountSelectionIsUnavailable
            && profilesModel.storedActiveAccountIDs(for: profilesModel.activeProfileID) != nil
        recordLiveTVAccountState(.accountsReloaded)
        onActiveAccountsChanged(resolved, accounts)
        serverPhotos.schedule(hub: self, profiles: profilesModel, foreground: false)
    }

    private func recordLiveTVAccountState(_ event: LiveTVSourceDiagnostics.Event) {
        let profileID = profilesModel.activeProfileID
        let namespace = profilesModel.activeNamespace
        let selected = profilesModel.storedActiveAccountIDs(for: profileID)
        var identities: [LiveTVSourceDiagnostics.Identity: String] = [
            .profile: profileID, .namespace: namespace ?? "default"
        ]
        identities[.rootNamespaceOwner] = profilesModel.rootNamespaceOwnerID
        LiveTVSourceDiagnostics.shared.record(
            event, identities: identities,
            counts: [
                .accounts: accounts.count, .activeAccounts: activeAccountIDs.count,
                .selectedAccounts: selected?.count ?? 0,
                .iptvAccounts: accounts.filter { $0.server.provider == .iptv }.count
            ],
            flags: [
                .selectionUnavailable: accountSelectionIsUnavailable,
                .explicitSelection: selected != nil,
                .identityPending: profilesModel.activeProfile.awaitsIdentity(amongAccounts: activeAccountIDs),
                .actionableIdentityPending: activeProfileAwaitsIdentity,
                .defaultNamespace: namespace == nil,
                .storageNamespaceMatches: namespace == LiveTVLibraryStorage.preferencesNamespace(
                    profileID: profileID, profiles: profilesModel
                )
            ]
        )
        for account in accounts {
            LiveTVSourceDiagnostics.shared.record(
                .accountSnapshot, identities: [.profile: profileID, .account: account.id],
                flags: [
                    .active: activeAccountIDs.contains(account.id), .iptv: account.server.provider == .iptv,
                    .plex: account.server.provider == .plex, .jellyfin: account.server.provider == .jellyfin,
                    .emby: account.server.provider == .emby
                ]
            )
        }
    }

    private func captureLiveTVSourceDiagnostics() {
        recordLiveTVAccountState(.reportSnapshot)
        let profileID = profilesModel.activeProfileID
        let namespace = profilesModel.activeNamespace
        let expected = LiveTVLibraryStorage.preferencesNamespace(profileID: profileID, profiles: profilesModel)
        var namespaces = [namespace]
        if expected != namespace { namespaces.append(expected) }
        for namespace in namespaces {
            do {
                let configuration = try LiveTVSourceStorage.store(namespace: namespace).load()
                LiveTVSourceDiagnostics.shared.configuration(configuration, namespace: namespace, event: .reportSnapshot)
                let suppression = try LiveTVServerEnrollmentSuppressionStore(
                    profileID: profileID, namespace: namespace
                ).records()
                LiveTVSourceDiagnostics.shared.record(
                    .reportSnapshot, identities: [.profile: profileID, .namespace: namespace ?? "default"],
                    counts: [.suppressedAccounts: suppression.values.filter { $0 }.count]
                )
                for (account, suppressed) in suppression.sorted(by: { $0.key < $1.key }).prefix(64) {
                    LiveTVSourceDiagnostics.shared.record(
                        .suppressionChanged,
                        identities: [.profile: profileID, .namespace: namespace ?? "default", .account: account],
                        flags: [.suppressed: suppressed]
                    )
                }
            } catch {
                LiveTVSourceDiagnostics.shared.record(
                    .reportSnapshot, identities: [.profile: profileID, .namespace: namespace ?? "default"],
                    flags: [.failed: true], reason: .storage, error: error
                )
            }
        }
    }

    public func applySyncedMediaShareLibraries(_ descriptors: [SyncedAccountDescriptor]) {
        let localShareIDs = Set(accounts.filter { $0.server.provider == .mediaShare }.map(\.id))
        var updated = false
        for descriptor in descriptors
        where descriptor.provider == .mediaShare && localShareIDs.contains(descriptor.id) {
            do {
                if try accountStore.updateMediaShareLibrary(from: descriptor) {
                    updated = true
                }
            } catch {
                PlozzLog.sync.error("Could not apply synced share library \(descriptor.id): \(error)")
            }
        }
        if updated { reloadAccounts() }
    }

    @discardableResult
    public func retryUnconfirmedCredentials() -> Bool {
        let membershipsRecovered = profilesModel.retryUnconfirmedAccountSelections()
        let credentialsRecovered = accountStore.retryUnconfirmedCredentials()
        guard membershipsRecovered || credentialsRecovered else { return false }
        reloadAccounts()
        return true
    }

    public func refreshServerNames() {
        guard !OfflineMode.shared.isEnabled else { return }
        let store = accountStore
        Task { @MainActor [weak self] in
            let updated = await ServerNameRefresher(accountStore: store).refresh()
            if updated > 0 { self?.reloadAccounts() }
        }
    }
}
