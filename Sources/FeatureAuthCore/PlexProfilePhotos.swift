import CoreModels
import CoreNetworking
import Foundation
import ProviderPlex

/// Fetches cosmetic identities without switching Plex users or granting playback access.
@MainActor
package enum PlexProfilePhotos {
    package static func refresh(
        account: Account, token: String, client: PlexAuthClient, profiles: [Profile],
        aliases: ProfilePhotoAliases, requested: Set<ProfilePhotoSource>? = nil,
        check: @MainActor () throws -> Void,
        receive: @MainActor (ServerProfilePhoto?, ProfilePhotoSource, ProfilePhotoAliases) async throws -> Void
    ) async throws {
        try check()
        let ownerSource = ProfilePhotoSource(accountID: account.id)
        var needsSavedAccountPhoto = false
        if requested?.contains(ownerSource) != false {
            do {
                let owner = try await client.user(authToken: token)
                guard owner.id == account.userID else { throw AppError.conflict }
                try check()
                try await receive(owner.avatarURL.map(ServerProfilePhoto.publicURL), ownerSource, aliases)
            } catch AppError.conflict {
                throw AppError.conflict
            } catch AppError.unauthorized {
                try check()
                needsSavedAccountPhoto = true
            } catch {
                try check()
                PlozzLog.auth.info("Plex owner photo refresh unavailable")
            }
        }
        let wantsHome = requested?.contains(where: { $0.homeUserID != nil }) ?? true
        let users: [PlexHomeUser]
        do {
            try check()
            users = wantsHome ? try await client.homeUsers(authToken: token) : []
        } catch AppError.unauthorized {
            try check()
            try await restoreSaved(includeHome: true)
            return
        }
        if needsSavedAccountPhoto { try await restoreSaved(includeHome: false) }
        guard wantsHome else { return }
        try check()
        guard Set(users.map(\.id)).count == users.count else { throw AppError.invalidResponse }
        var homeAliases = aliases
        for user in users {
            homeAliases.add(user.avatarURL, for: .init(accountID: account.id, homeUserID: user.id))
        }
        let observed = Set(users.map(\.id))
        let followed = Set(profiles.compactMap { profile -> String? in
            let source = profile.avatarPhotoSource
            return source?.accountID == account.id ? source?.homeUserID : nil
        })
        let known = requested.map { Set($0.compactMap(\.homeUserID)) } ?? followed.union(account.cachedHomePhotoIDs)
        for id in known.subtracting(observed) {
            try await receive(nil, .init(accountID: account.id, homeUserID: id), homeAliases)
        }
        for user in users {
            let source = ProfilePhotoSource(accountID: account.id, homeUserID: user.id)
            guard requested?.contains(source) != false else { continue }
            do {
                try await receive(user.avatarURL.map(ServerProfilePhoto.publicURL), source, homeAliases)
            } catch {
                try check()
                PlozzLog.auth.info("Plex Home photo refresh unavailable")
            }
        }

        // A server-scoped token can be refused by plex.tv. That is not proof of removal.
        @MainActor func restoreSaved(includeHome: Bool) async throws {
            for (source, url) in saved(account: account, profiles: profiles)
                where (source.homeUserID != nil ? includeHome : needsSavedAccountPhoto) && requested?.contains(source) != false {
                do {
                    try await receive(.publicURL(url), source, aliases)
                } catch {
                    try check()
                    PlozzLog.auth.info("Saved Plex profile photo unavailable")
                }
            }
        }
    }

    package static func saved(account: Account, profiles: [Profile]) -> [ProfilePhotoSource: URL] {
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
}
