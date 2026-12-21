import CoreModels
import CoreNetworking
import CoreUI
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
                          hub.accountStore.loadAccounts().contains(where: {
                              $0.id == account.id && $0.credentialRevision == account.credentialRevision &&
                              $0.userID == account.userID && $0.server.identityKey == account.server.identityKey
                          }) else { throw CancellationError() }
                }
                do {
                    try check()
                    let aliases = PhotoAliases(accounts: hub.accounts, profiles: profiles.profiles)
                    if account.server.provider == .plex {
                        guard let token = hub.accountStore.plexAccountToken(for: account.id) else { throw AppError.unauthorized }
                        let client = plexClient(account.deviceID)
                        var needsSavedAccountPhoto = false
                        do {
                            let owner = try await client.user(authToken: token)
                            guard owner.id == account.userID else { throw AppError.conflict }
                            try await refresh(owner.avatarURL.map(ServerProfilePhoto.publicURL),
                                              source: .init(accountID: account.id), account: account,
                                              aliases: aliases, hub: hub, profiles: profiles, check: check)
                        } catch AppError.conflict {
                            throw AppError.conflict
                        } catch AppError.unauthorized {
                            try check()
                            needsSavedAccountPhoto = true
                        } catch {
                            try check()
                            PlozzLog.auth.info("Plex owner photo refresh unavailable")
                        }
                        let users: [PlexHomeUser]
                        do {
                            users = try await client.homeUsers(authToken: token)
                        } catch AppError.unauthorized {
                            // A working PMS token can be refused by plex.tv. Imported Home
                            // bindings still have their public thumbnails; no switch or PIN
                            // is needed to refresh those. A refused roster proves no removals.
                            try check()
                            for (source, url) in Self.savedPlexPhotos(account: account, profiles: profiles.profiles)
                                where source.homeUserID != nil || needsSavedAccountPhoto {
                                do {
                                    try await refresh(.publicURL(url), source: source, account: account, aliases: aliases,
                                                      hub: hub, profiles: profiles, check: check)
                                } catch {
                                    try check()
                                    PlozzLog.auth.info("Saved Plex profile photo unavailable")
                                }
                            }
                            return
                        }
                        try check()
                        var homeAliases = aliases
                        for user in users {
                            homeAliases.add(user.avatarURL, for: .init(accountID: account.id, homeUserID: user.id))
                        }
                        let observed = Set(users.map(\.id))
                        let followed = Set(profiles.profiles.compactMap { profile -> String? in
                            let source = profile.avatarPhotoSource
                            return source?.accountID == account.id ? source?.homeUserID : nil
                        })
                        let known = account.cachedHomePhotoIDs
                        for id in followed.union(known).subtracting(observed) {
                            try await refresh(nil, source: .init(accountID: account.id, homeUserID: id),
                                              account: account, aliases: homeAliases, hub: hub, profiles: profiles, check: check)
                        }
                        for user in users {
                            let source = ProfilePhotoSource(accountID: account.id, homeUserID: user.id)
                            do {
                                try await refresh(user.avatarURL.map(ServerProfilePhoto.publicURL), source: source,
                                                  account: account, aliases: homeAliases, hub: hub, profiles: profiles, check: check)
                            } catch {
                                try check()
                                PlozzLog.auth.info("Plex Home photo refresh unavailable")
                            }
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

    static func savedPlexPhotos(account: Account, profiles: [Profile]) -> [ProfilePhotoSource: URL] {
        var candidates: [ProfilePhotoSource: Set<URL>] = [:]
        func add(_ url: URL?, for source: ProfilePhotoSource) {
            guard let url, url.scheme == "https", url.host?.lowercased() == "plex.tv", url.port == nil,
                  url.pathComponents == ["/", "users", source.homeUserID ?? account.userID, "avatar"],
                  SyncURLSanitizer.sanitize(url) == url else { return }
            candidates[source, default: []].insert(url)
        }
        add(account.avatarURL, for: .init(accountID: account.id))
        for profile in profiles {
            if let binding = profile.homeUserBinding(forPlexAccount: account.id) {
                add(binding.avatarURL.flatMap(URL.init(string:)),
                    for: .init(accountID: account.id, homeUserID: binding.homeUserID))
            }
        }
        let bound = Set(candidates.keys)
        for profile in profiles {
            if let source = profile.avatarPhotoSource, source.accountID == account.id, !bound.contains(source) {
                add(profile.avatarPhotoFallbackURL.flatMap(URL.init(string:)), for: source)
            }
        }
        return candidates.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    private func refresh(_ photo: ServerProfilePhoto?, source: ProfilePhotoSource, account: Account,
                         aliases: PhotoAliases, hub: AccountsProvidersModel, profiles: ProfilesModel,
                         check: @MainActor () throws -> Void) async throws {
        try check()
        var snapshot: ProfilePhotoCache.Snapshot?
        if case .publicURL(let url) = photo, let probe = ServerProfilePhoto.gravatarPhotoProbe(url) {
            do { snapshot = try await ProfilePhotoCache.shared.prepare(.publicURL(probe), source: source) }
            catch AppError.notFound { snapshot = nil }
        } else if case .publicURL(let url) = photo, ServerProfilePhoto.isDefaultAvatar(url) {
            snapshot = nil
        } else if let photo {
            snapshot = try await ProfilePhotoCache.shared.prepare(photo, source: source)
        }
        try check()
        if let snapshot { try ProfilePhotoCache.shared.save(snapshot) }
        var publicURL: URL?
        if case .publicURL(let url) = photo { publicURL = url }
        let localAccountIDs = Set(hub.accounts.map(\.id))
        // Sources written by another device's account record (legacy per-device IDs)
        // would otherwise never refresh here and stay a placeholder.
        try profiles.applyServerPhoto(snapshot?.url, source: source, publicURL: publicURL, relinks: { foreign in
            guard !localAccountIDs.contains(foreign.accountID) else { return false }
            if foreign.accountID == account.mediaLinkSourceID { return foreign.homeUserID == source.homeUserID }
            return account.server.provider == .plex && source.homeUserID != nil && foreign.homeUserID == source.homeUserID
        }, restores: { profile in
            let binding = account.server.provider == .plex ? profile.homeUserBinding(forPlexAccount: account.id) : nil
            let imported = account.server.provider == .plex ? profile.plexHomeImportIdentity : nil
            guard let homeUserID = source.homeUserID else {
                guard binding == nil, imported == nil else { return false }
                if let linked = profile.linkedAccountID { return linked == account.id }
                // New local viewers choose sources during setup, not in the avatar editor.
                // Don't guess between logins, inherit household accounts, or assume a Plex owner.
                return profile.avatarPhotoDeclined == false && account.server.provider != .plex
                    && profile.plexHomeUserBindings?.isEmpty != false && profile.plexHomeUserID == nil
                    && profile.plexHomeImportIdentity == nil
                    && profiles.storedActiveAccountIDs(for: profile.id) == [account.id]
            }
            if let binding { return binding.homeUserID == homeUserID }
            return imported?.ownerUserID == account.userID && imported?.homeUserID == homeUserID
        }, legacySource: aliases.source)
        try hub.applyAccountPhoto(snapshot?.url, homeUserID: source.homeUserID, expected: account)
    }
}

private struct PhotoAliases {
    private var identities: [String: Set<ProfilePhotoSource>] = [:]

    init(accounts: [Account], profiles: [Profile]) {
        for account in accounts {
            add(account.avatarURL, for: .init(accountID: account.id))
            for profile in profiles {
                if let b = profile.homeUserBinding(forPlexAccount: account.id) {
                    add(b.avatarURL.flatMap(URL.init(string:)), for: .init(accountID: account.id, homeUserID: b.homeUserID))
                }
            }
        }
    }

    mutating func add(_ url: URL?, for source: ProfilePhotoSource) {
        guard let url else { return }
        identities[SyncURLSanitizer.sanitize(url).absoluteString, default: []].insert(source)
    }

    func source(for legacyURL: String?) -> ProfilePhotoSource? {
        guard let key = SyncURLSanitizer.sanitize(string: legacyURL),
              let matches = identities[key], matches.count == 1 else { return nil }
        return matches.first
    }
}
