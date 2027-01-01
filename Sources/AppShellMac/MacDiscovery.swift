#if os(macOS)
import CoreModels
import CoreNetworking
import CoreSecureStore
import DiscoveryBrowseKit
import FeatureAuthCore
import Foundation
import ProviderJellyfin
import SeerService

extension MacLibrary {
    var searchDiscovery: MacDiscovery? {
        guard viewer.step == nil, viewer.navigation.showsDiscoverInSearch, let discovery = viewer.discovery,
              discovery.root === self, discovery.authorized else { return nil }
        return discovery
    }
}

@MainActor
final class MacDiscovery {
    struct Configuration {
        let connections: any SeerAccountConnectionStoring
        let makeService: @MainActor () -> SeerService

        static var production: Self {
            let keychain = KeychainStore(service: "com.plozz.app.household")
            return Self(connections: SeerAccountConnectionStore(secureStore: keychain)) {
                SeerService(connectionStore: HouseholdSeerConnectionStore(secureStore: keychain))
            }
        }
    }

    struct Audience: Hashable, Sendable {
        let activation: ObjectIdentifier
        let connection: UUID
        let hidden: Set<String>
        let accounts: Set<String>
    }

    struct SeasonCoverageKey: Hashable {
        let scope: Audience
        let itemKey: String
    }

    var seasonCoverage: [SeasonCoverageKey: MediaRequestAvailability] = [:]
    private weak var session: MacSession?
    private let connections: any SeerAccountConnectionStoring
    private(set) weak var root: MacLibrary?
    let seer: SeerService

    var authorized: Bool {
        guard let session, let root, root.active, session.library === root, session.viewer === root.viewer,
              session.profileID == root.profileID, session.activeProfile?.isKids == false,
              !session.switchingProfile, root.viewer.step == nil || root.viewer.step == .libraries,
              !OfflineMode.shared.isEnabled, session.authorizesLinks(to: root),
              root.hero.allowsDiscovery, seer.activeProfileID == root.profileID else { return false }
        return ([root] + root.additional).contains { $0.provider.kind != .subsonic && $0.authorized }
    }

    var audience: Audience? {
        guard authorized, let root else { return nil }
        return Audience(activation: ObjectIdentifier(self), connection: seer.connectionRevision,
                        hidden: root.home.visibility.disabledKeys, accounts: Set(root.customRowAccounts.map(\.account.id)))
    }

    var needsAdminConfirmation: Bool {
        seer.needsAdminConfirmation && (session?.roster.count ?? 0) > 1
    }

    var mediaRequestServers: MediaRequestServers? {
        guard authorized, let root, let profile = session?.activeProfile else { return nil }
        return MediaRequestServers(profile: profile, accounts: root.customRowAccounts)
    }

    var releaseRequests: MacHomeReleaseRequests? {
        guard seer.isConfigured, let server = seer.savedBaseURLString, let scope = audience else { return nil }
        let identity = seer.requestIdentity
        return MacHomeReleaseRequests(identity: identity, revision: scope.connection, serverURL: server) { [weak self] language in
            guard let self, self.audience == scope, self.seer.requestIdentity == identity,
                  !Task.isCancelled else { throw CancellationError() }
            let items = try await self.seer.personallyRequestedTitles(identity: identity, language: language)
            guard self.audience == scope, self.seer.requestIdentity == identity,
                  !Task.isCancelled else { throw CancellationError() }
            return items
        }
    }

    func permits(_ scope: Audience) -> Bool {
        !Task.isCancelled && audience == scope && root?.viewer.navigation.showsDiscoverInSearch == true
    }

    init(session: MacSession, root: MacLibrary, profile: Profile, configuration: Configuration) {
        self.session = session
        self.root = root
        connections = configuration.connections
        seer = configuration.makeService()
        seer.onConnectionsChanged = { [weak session] in session?.cloud.schedulePublish() }
        seer.configureProfiles(store: configuration.connections, profiles: session.roster, current: { profile })
        seer.refusesAdminRequests = { [weak self] in self?.authorized != true }
        configureAuthentication()
    }

    func retryStorage() {
        guard authorized, let session, let profile = session.activeProfile else { return }
        seer.configureProfiles(store: connections, profiles: session.roster, current: { profile })
    }

    func browse(_ scope: Audience, language: String) -> DiscoverBrowseModel? {
        guard permits(scope), let root else { return nil }
        return DiscoverRuntime.makeModel(
            namespace: root.viewer.namespace, accounts: root.customRowAccounts,
            identitySources: root.trackers?.identityIndex.identitySourcesProvider ?? { @Sendable _ in [] },
            visibility: root.home.visibility, seer: seer, language: language, defaults: root.viewer.defaults,
            pendingWatchMutations: { [weak trackers = root.trackers] in await trackers?.discoveryMutations() ?? [] },
            isCurrent: { [weak self] in self?.permits(scope) == true }
        )
    }

    func match(_ items: [MediaItem], scope: Audience) async -> [MediaItem] {
        guard permits(scope), let root else { return [] }
        return await DiscoverRuntime.resolveLibrarySources(
            items, accounts: root.customRowAccounts,
            identitySources: root.trackers?.identityIndex.identitySourcesProvider ?? { @Sendable _ in [] },
            visibility: root.home.visibility, isCurrent: { [weak self] in self?.permits(scope) == true }
        )
    }

    private var sources: [MacLibrary] {
        guard authorized, let root else { return [] }
        return ([root] + root.additional).filter { $0.authorized && [.plex, .jellyfin, .emby].contains($0.provider.kind) }
    }

    private func configureAuthentication() {
        seer.setupSources = { [weak self] in
            (self?.sources ?? []).map { owner in
                let server = owner.account.server
                return .init(scopeID: owner.account.connectionScopeKey,
                             urls: [server.baseURL] + (server.alternateConnectionURLs ?? []),
                             mediaServerType: server.provider == .plex ? 1 : server.provider == .jellyfin ? 2 : 3)
            }
        }
        seer.embyUsernames = { [weak self] in
            (self?.sources ?? []).filter { $0.provider.kind == .emby }.map(\.account.userName)
        }
        seer.suggestedAddresses = { [weak self] in
            guard let self else { throw CancellationError() }
            for owner in sources where owner.provider.kind == .jellyfin {
                guard authorized, owner.authorized, let header = jellyfinAuthorization(owner) else { continue }
                do {
                    let url = try await SeerAuthentication.suggestedAddress(server: owner.account.server.baseURL,
                                                                           authorization: header)
                    guard authorized, owner.authorized, !Task.isCancelled else { throw CancellationError() }
                    if let url { return [url] }
                } catch is CancellationError { throw CancellationError() }
                catch { PlozzLog.networking.debug("Seerr address suggestion unavailable.") }
            }
            return []
        }
        seer.plexSignIn = { [weak self] url, show in
            guard let self, let scope = audience, let store = session?.store else { throw CancellationError() }
            let plex = PlexAuthService(deviceID: store.deviceID())
            let challenge = try await plex.begin(strong: true)
            guard audience == scope, !Task.isCancelled else { throw CancellationError() }
            show(plex.authorizationURL(for: challenge))
            let token = try await plex.awaitLink(for: challenge)
            guard audience == scope, !Task.isCancelled else { throw CancellationError() }
            let account = try await seer.authentication(url).plex(token: token)
            guard audience == scope, !Task.isCancelled else { throw CancellationError() }
            return account
        }
        seer.loginOptions = { [weak self] in
            guard let self, let scope = audience else { return [] }
            return sources.filter { $0.provider.kind != .emby }.map { owner in
                let account = owner.account
                let plex = owner.provider.kind == .plex
                return SeerLoginOption(id: account.id, name: owner.plexGrant?.user.name ?? account.userName,
                                       mediaServerType: plex ? 1 : 2, serverName: account.server.name,
                                       serverURL: account.server.baseURL) { [weak self, weak owner] url in
                    guard let self, let owner else { throw CancellationError() }
                    let check: @MainActor @Sendable () throws -> Void = {
                        guard !Task.isCancelled, self.audience == scope, owner.authorized,
                              self.root?.source(account.id) === owner else { throw CancellationError() }
                    }
                    try check()
                    let auth = self.seer.authentication(url)
                    let result: SeerAuthenticatedAccount
                    if plex {
                        guard let token = owner.plexGrant?.discoverToken ?? self.session?.store?.plexAccountToken(for: account.id)
                        else { throw AppError.unauthorized }
                        result = try await auth.plex(token: token)
                    } else {
                        guard let header = self.jellyfinAuthorization(owner) else { throw AppError.unauthorized }
                        result = try await auth.jellyfin(server: account.server.baseURL, authorization: header, requireCurrent: check)
                    }
                    try check()
                    let expected = owner.plexGrant?.user.id ?? account.userID
                    guard result.mediaUserID?.replacingOccurrences(of: "-", with: "").lowercased()
                            == expected.replacingOccurrences(of: "-", with: "").lowercased() else { throw AppError.unauthorized }
                    return result
                }
            }
        }
    }

    private func jellyfinAuthorization(_ owner: MacLibrary) -> String? {
        guard let store = session?.store, let token = store.token(for: owner.account.id) else { return nil }
        return JellyfinDeviceProfile(deviceID: store.deviceID()).authorizationHeaderValue(token: token)
    }
}
#endif
