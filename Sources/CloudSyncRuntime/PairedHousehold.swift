import CoreModels
import CoreNetworking
import FeatureAuthCore
import FeatureSyncSetup
import Foundation

extension SyncSetupService.LocalConfig {
    @MainActor public static func household(accounts: [Account], profiles: ProfilesModel,
                                            defaults: UserDefaults = .standard) throws -> Self {
        let memberships = try profiles.confirmedAccountMemberships()
        let roster = profiles.profilesForSync
        return .init(accounts: accounts, profiles: roster, profileSettings: roster.map { profile in
            ProfileSettingsSnapshot(profileID: profile.id, entries: ProfileSettingsTransfer.capture(
                namespace: profile.settingsNamespace(isDefault: profiles.isDefault(profile)), defaults: defaults
            ))
        }, profileMemberships: memberships)
    }
}

extension SyncSecretsBundle {
    public static func portable(accounts: [Account], store: any AccountPersisting) -> Self {
        var bundle = Self()
        for account in accounts where account.server.provider.permitsCredentialTransfer {
            do {
                if account.server.provider == .mediaShare {
                    let credential = try store.mediaShareCredential(for: account.id)
                    if case .generatedKey = credential.authentication { continue }
                    bundle.shares.append(.init(accountID: account.id, credentialEnvelope: try MediaShareCredentialCodec.encode(credential)))
                } else if let token = store.token(for: account.id) {
                    if account.server.provider == .iptv, try IPTVCredential.decode(token).mode == .file { continue }
                    bundle.accounts.append(.init(accountID: account.id, provider: account.server.provider, token: token,
                                                 deviceID: account.deviceID, trustedOrigin: LocalAuthorization.origin(of: account.server.baseURL)))
                }
            } catch {
                PlozzLog.auth.error("Setup could not export a credential; sign-in will be required")
            }
        }
        return bundle
    }
}

extension SyncSetupService.ReceivedSetup {
    @MainActor public func install(
        in store: any AccountPersisting, profiles: ProfilesModel, defaults: UserDefaults = .standard,
        restrictingTo requested: String? = nil, prepare: () throws -> Void
    ) throws -> (outcome: SyncSetupService.ApplyOutcome, imported: [Profile]) {
        var outcome = installAccounts(in: store, restrictingTo: requested, prepare: prepare)
        guard !outcome.isTotalCredentialFailure else { return (outcome, []) }
        let configured = profiles.firstRunProfileSetupComplete
        let incoming = requested == nil ? config.profiles.map(\.profile) : []
        profiles.importProfiles(incoming)
        let roster = try profiles.confirmedSourceRoster()
        let incomingIDs = Set(incoming.map(\.id))
        let imported = roster.filter { incomingIDs.contains($0.id) && (!configured || $0.id != ProfileStore.defaultProfileID) }
        guard Set(roster) == Set(profiles.profiles), !imported.contains(where: { $0.pendingSyncedDeletion == true })
        else { throw AppError.invalidResponse }
        profiles.applySetupMemberships(from: config, receiverWasConfigured: configured, restrictToAccountID: requested)
        _ = try profiles.confirmedAccountMemberships()
        var pending = PendingSyncedServersStore(defaults: defaults)
        retainPendingServers(in: &pending, restrictToAccountID: requested)
        let allowed = Dictionary(uniqueKeysWithValues: imported.map { ($0.id, $0) })
        for snapshot in config.profileSettings {
            guard let profile = allowed[snapshot.profileID] else { continue }
            ProfileSettingsTransfer.apply(snapshot.entries, namespace: profile.settingsNamespace(isDefault: profiles.isDefault(profile)),
                                          defaults: defaults)
        }
        outcome.importedProfiles = imported.count
        return (outcome, imported)
    }

    /// A paired account descriptor alone neither grants access nor authorizes redirecting an
    /// existing sign-in to another endpoint.
    @MainActor private func installAccounts(in store: any AccountPersisting, restrictingTo requested: String?,
                                          prepare: () throws -> Void) -> SyncSetupService.ApplyOutcome {
        var outcome = SyncSetupService.ApplyOutcome(expectedCredentialed: 0, addedCredentialed: 0, failedAccountIDs: [],
                                                     importedProfiles: 0)
        let descriptors = Dictionary(config.accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let accounts = Dictionary((secrets?.accounts ?? []).map { ($0.accountID, $0) }, uniquingKeysWith: { first, _ in first })
        let shares = Dictionary((secrets?.shares ?? []).map { ($0.accountID, $0) }, uniquingKeysWith: { first, _ in first })
        for auth in application.authorizedAuthorizations where requested == nil || requested == auth.id {
            outcome.expectedCredentialed += 1
            do {
                guard let raw = descriptors[auth.id],
                      raw.provider.permitsCredentialTransfer else { throw AppError.invalidResponse }
                let descriptor = raw.sanitizingURLs()
                let share = descriptor.provider == .mediaShare
                let urls = share ? descriptor.candidateBaseURLs : auth.allowedURLs(from: descriptor)
                guard let baseURL = urls.first else { throw AppError.invalidResponse }
                let server = MediaServer(id: descriptor.serverID, name: descriptor.serverName, baseURL: baseURL,
                                         provider: descriptor.provider, connectionURLs: urls,
                                         mediaShareLibraryConfiguration: descriptor.mediaShareLibraryConfiguration)
                var account = Account(id: descriptor.id, server: server, userID: descriptor.userID, userName: descriptor.userName,
                                      avatarURL: descriptor.avatarURL, deviceID: store.deviceID())
                if share {
                    guard let secret = shares[auth.id] else { throw AppError.invalidResponse }
                    let envelope = try MediaShareCredentialCodec.decodeVersioned(secret.credentialEnvelope)
                    if case .generatedKey = envelope.authentication { throw AppError.invalidResponse }
                    try prepare()
                    try store.addMediaShare(account, credential: envelope, generatedPrivateKey: nil)
                } else {
                    guard let secret = accounts[auth.id],
                          secret.provider == descriptor.provider, !secret.token.isEmpty,
                          secret.trustedOrigin == LocalAuthorization.origin(of: baseURL) else { throw AppError.invalidResponse }
                    if secret.provider == .iptv, try IPTVCredential.decode(secret.token).mode == .file { throw AppError.invalidResponse }
                    account.deviceID = secret.deviceID
                    try prepare()
                    try store.add(account, token: secret.token)
                }
                outcome.addedCredentialed += 1
            } catch {
                outcome.failedAccountIDs.append(auth.id)
                PlozzLog.auth.error("Setup could not install a paired account")
            }
        }
        return outcome
    }
}
