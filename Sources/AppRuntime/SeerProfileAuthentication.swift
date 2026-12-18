import CoreModels
import CoreNetworking
import FeatureAuthCore
import Foundation
import ProviderJellyfin
import SeerService

@MainActor
public enum SeerProfileAuthentication {
    public static func configure(
        service: SeerService, profiles: ProfilesModel,
        accounts: AccountsProvidersModel, plex: PlexHomeUsersModel
    ) {
        service.setupSources = { [weak accounts, weak profiles] in
            guard let accounts, let profiles else { return [] }
            let allowed = Set(accounts.activeAccountIDs(forProfile: profiles.activeProfileID))
            return accounts.accounts.compactMap { account in
                guard allowed.contains(account.id) else { return nil }
                let type: Int
                switch account.server.provider {
                case .plex: type = 1
                case .jellyfin: type = 2
                case .emby: type = 3
                default: return nil
                }
                return .init(
                    scopeID: account.connectionScopeKey,
                    urls: [account.server.baseURL] + (account.server.alternateConnectionURLs ?? []),
                    mediaServerType: type
                )
            }
        }
        service.plexSignIn = { [weak profiles, weak accounts] url, showURL in
            guard let profiles, let accounts else { throw CancellationError() }
            let profileID = profiles.activeProfileID
            let plex = PlexAuthService(deviceID: accounts.deviceID)
            let challenge = try await plex.begin(strong: true)
            guard profiles.activeProfileID == profileID else { throw CancellationError() }
            showURL(plex.authorizationURL(for: challenge))
            let token = try await plex.awaitLink(for: challenge)
            guard profiles.activeProfileID == profileID else { throw CancellationError() }
            try Task.checkCancellation()
            let result = try await SeerAuthentication(baseURL: url).plex(token: token)
            guard profiles.activeProfileID == profileID else { throw CancellationError() }
            return result
        }
        service.embyUsernames = { [weak profiles, weak accounts] in
            guard let profiles, let accounts else { return [] }
            let allowed = Set(accounts.activeAccountIDs(forProfile: profiles.activeProfileID))
            return accounts.accounts.filter {
                allowed.contains($0.id) && $0.server.provider == .emby
            }.map(\.userName)
        }
        service.loginOptions = { [weak profiles, weak accounts, weak plex] in
            guard let profiles, let accounts, let plex else { return [] }
            // Credentials are deliberately unobserved; refresh choices when their identity becomes ready.
            _ = plex.plexIdentityGeneration
            let profile = profiles.activeProfile
            let allowed = Set(accounts.activeAccountIDs(forProfile: profile.id))
            return accounts.accounts.compactMap { account in
                guard allowed.contains(account.id),
                      account.server.provider == .jellyfin || account.server.provider == .plex else { return nil }
                if account.server.provider == .plex,
                   !plex.hasResolvedWatchMutationIdentity(forAccountID: account.id) { return nil }
                let revision = accounts.credentialRevision(account)
                let name = profile.homeUserBinding(forPlexAccount: account.id)?.name ?? account.userName
                return SeerLoginOption(
                    id: account.id, name: name, mediaServerType: account.server.provider == .plex ? 1 : 2,
                    serverName: account.server.name, serverURL: account.server.baseURL
                ) { url in
                    let requireCurrent: @MainActor @Sendable () throws -> Void = {
                        guard profiles.activeProfileID == profile.id,
                              Set(accounts.activeAccountIDs(forProfile: profile.id)).contains(account.id),
                              let current = accounts.accounts.first(where: { $0.id == account.id }),
                              current.connectionScopeKey == account.connectionScopeKey,
                              accounts.credentialRevision(current) == revision else { throw CancellationError() }
                        try Task.checkCancellation()
                    }
                    try requireCurrent()
                    let auth = SeerAuthentication(baseURL: url)
                    let result: SeerAuthenticatedAccount
                    let expectedID: String
                    if account.server.provider == .plex {
                        let token = try await plex.resolveCloudToken(for: account, expectedRevision: revision)
                        try requireCurrent()
                        if profile.homeUserBinding(forPlexAccount: account.id) != nil, token == nil { throw AppError.unauthorized }
                        guard let token = token ?? accounts.accountStore.token(for: account.id) else { throw AppError.unauthorized }
                        expectedID = profile.homeUserBinding(forPlexAccount: account.id)?.homeUserID ?? account.userID
                        result = try await auth.plex(token: token)
                    } else {
                        guard let token = accounts.accountStore.token(for: account.id) else { throw AppError.unauthorized }
                        expectedID = account.userID
                        let authorization = JellyfinDeviceProfile(deviceID: accounts.deviceID)
                            .authorizationHeaderValue(token: token)
                        result = try await auth.jellyfin(server: account.server.baseURL, authorization: authorization,
                                                        requireCurrent: requireCurrent)
                    }
                    try requireCurrent()
                    guard result.mediaUserID?.replacingOccurrences(of: "-", with: "").lowercased()
                            == expectedID.replacingOccurrences(of: "-", with: "").lowercased() else { throw AppError.unauthorized }
                    return result
                }
            }
        }
        service.suggestedAddresses = { [weak profiles, weak accounts] in
            guard let profiles, let accounts else { throw CancellationError() }
            let profileID = profiles.activeProfileID
            let allowed = Set(accounts.activeAccountIDs(forProfile: profileID))
            return await withTaskGroup(of: URL?.self) { group in
                for account in accounts.accounts where allowed.contains(account.id) && account.server.provider == .jellyfin {
                    group.addTask { @MainActor in
                        guard !Task.isCancelled, profiles.activeProfileID == profileID,
                              Set(accounts.activeAccountIDs(forProfile: profileID)).contains(account.id),
                              accounts.accounts.first(where: { $0.id == account.id })?.connectionScopeKey == account.connectionScopeKey,
                              let token = accounts.accountStore.token(for: account.id) else { return nil }
                        let revision = accounts.credentialRevision(account)
                        let authorization = JellyfinDeviceProfile(deviceID: accounts.deviceID)
                            .authorizationHeaderValue(token: token)
                        do {
                            let url = try await SeerAuthentication.suggestedAddress(server: account.server.baseURL,
                                                                                    authorization: authorization)
                            guard !Task.isCancelled, profiles.activeProfileID == profileID,
                                  Set(accounts.activeAccountIDs(forProfile: profileID)).contains(account.id),
                                  let current = accounts.accounts.first(where: { $0.id == account.id }),
                                  current.connectionScopeKey == account.connectionScopeKey,
                                  accounts.credentialRevision(current) == revision else { return nil }
                            return url
                        } catch {
                            if !Task.isCancelled { PlozzLog.networking.debug("Seerr plugin address lookup did not respond") }
                            return nil
                        }
                    }
                }
                for await url in group {
                    if let url { group.cancelAll(); return [url] }
                }
                return []
            }
        }
    }
}
