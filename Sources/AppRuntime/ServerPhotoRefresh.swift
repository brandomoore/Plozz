import CoreModels
import CoreNetworking
import CoreUI
import FeatureAuthCore
import Foundation
import ProviderPlex

/// Refreshes only cosmetic metadata; never switches a Plex user or reads a
/// library on behalf of the profile borrowing the photo.
@MainActor
final class ServerPhotoRefresh {
    private struct Scope: Equatable {
        let revision: CredentialRevision
        let generation: Int
    }

    private var scopes: [String: Scope] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var started = false
    private let plexClient: (String) -> PlexAuthClient

    init(plexClient: @escaping (String) -> PlexAuthClient = {
        PlexAuthClient(deviceProfile: .init(clientIdentifier: $0))
    }) {
        self.plexClient = plexClient
    }

    @discardableResult
    func schedule(hub: AccountsProvidersModel, profiles: ProfilesModel, foreground: Bool) -> [Task<Void, Never>] {
        if foreground { started = true }
        guard started else { return [] }
        let online = hub.localProviders == nil && !OfflineMode.shared.isEnabled
        let eligible = online ? hub.accounts.filter {
            hub.activeAccountIDs.contains($0.id) && $0.server.provider.suppliesProfilePhoto
        } : []
        let ids = Set(eligible.map(\.id))
        for id in scopes.keys.filter({ !ids.contains($0) }) {
            tasks.removeValue(forKey: id)?.cancel()
            scopes.removeValue(forKey: id)
        }
        for account in eligible {
            let scope = Scope(revision: account.credentialRevision, generation: profiles.selectionGeneration)
            if scopes[account.id] == scope {
                if tasks[account.id] != nil || !foreground { continue }
            } else {
                tasks.removeValue(forKey: account.id)?.cancel()
            }
            scopes[account.id] = scope
            tasks[account.id] = Task(priority: .utility) { [weak self, weak hub] in
                guard let self, let hub else { return }
                defer { if !Task.isCancelled, scopes[account.id] == scope { tasks.removeValue(forKey: account.id) } }
                @MainActor func check() throws {
                    try Task.checkCancellation()
                    guard !OfflineMode.shared.isEnabled, hub.localProviders == nil,
                          profiles.selectionGeneration == scope.generation,
                          hub.activeAccountIDs.contains(account.id),
                          hub.accountStore.sessionAccounts().contains(where: {
                              $0.id == account.id && $0.credentialRevision == account.credentialRevision &&
                              $0.userID == account.userID && $0.server.identityKey == account.server.identityKey
                          }) else { throw CancellationError() }
                }
                do {
                    try check()
                    let aliases = ProfilePhotoAliases(accounts: hub.accounts, profiles: profiles.profiles)
                    if account.server.provider == .plex {
                        guard let token = hub.accountStore.plexAccountToken(for: account.id) else { throw AppError.unauthorized }
                        try await PlexProfilePhotos.refresh(account: account, token: token, client: plexClient(account.deviceID),
                                                            profiles: profiles.profiles, aliases: aliases, check: check) { photo, source, aliases in
                            try await self.refresh(photo, source: source, account: account, aliases: aliases,
                                                   hub: hub, profiles: profiles, check: check)
                        }
                    } else if let provider = hub.provider(forAccountID: account.id) as? any ServerProfilePhotoProviding {
                        let photo = try await provider.currentProfilePhoto()
                        try await refresh(photo, source: .init(accountID: account.id), account: account,
                                          aliases: aliases, hub: hub, profiles: profiles, check: check)
                    }
                } catch {
                    if !Task.isCancelled { PlozzLog.auth.info("Server profile photo refresh unavailable") }
                }
            }
        }
        return Array(tasks.values)
    }

    private func refresh(_ photo: ServerProfilePhoto?, source: ProfilePhotoSource, account: Account,
                         aliases: ProfilePhotoAliases, hub: AccountsProvidersModel, profiles: ProfilesModel,
                         check: @MainActor () throws -> Void) async throws {
        let snapshot = try await ProfilePhotoCache.shared.refresh(photo, source: source, check: check)
        try check()
        var publicURL: URL?
        if case .publicURL(let url) = photo { publicURL = url }
        let localAccountIDs = Set(hub.accounts.map(\.id))
        // Sources written by another device's account record (legacy per-device IDs)
        // would otherwise never refresh here and stay a placeholder.
        try profiles.applyServerPhoto(snapshot?.url, source: source, publicURL: publicURL, relinks: { foreign in
            source.relinks(foreign, account: account, localAccountIDs: localAccountIDs)
        }, restores: { profile in
            ProfilePhotoSource.suggested(for: profile, account: account,
                                         membership: profiles.storedActiveAccountIDs(for: profile.id)) == source
        }, legacySource: aliases.source)
        try hub.applyAccountPhoto(snapshot?.url, homeUserID: source.homeUserID, expected: account)
    }
}
