import AppRuntime
import CoreModels
import EnginePlozzigen
import FeatureAuthCore
@testable import FeaturePlayback
import Foundation
import ProviderJellyfin
import ProviderPlex
import ProviderShare
import ProviderSilo

private final class NoLiveRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct BorrowedSiloCredential: RotatingCredentialStoring {
    let account: Account
    let token: String

    func credential(accountID: String, revision: CredentialRevision) throws -> String {
        guard account.id == accountID, account.credentialRevision == revision else { throw AppError.unauthorized }
        return token
    }

    func rotateCredential(accountID: String, revision: CredentialRevision, expected: String, replacement: String) throws {
        throw AppError.unauthorized
    }
}

@MainActor
final class LiveCinemaSources {
    typealias Failure = LivePlaybackConfiguration.Failure

    struct Source {
        let name: String
        let resolved: ResolvedAccount
        let configuration: LivePlaybackConfiguration
        let featureID: String
        var mediaSourceID: String? {
            configuration.itemIDs?.first == featureID ? configuration.mediaSourceID : nil
        }

        func verify(_ request: PlaybackRequest, item: MediaItem, preview: Bool) throws {
            let account = resolved.account
            guard request.sourceProvider == account.server.provider,
                  request.suppressOrdinaryWatchReporting == preview else { throw Failure.identity }
            switch request.playbackSource {
            case nil:
                guard preview, account.server.provider == .plex, request.item.id == item.id,
                      request.item.sourceAccountID == account.id, request.item.isTrailer,
                      let url = request.streamURL, url.scheme == "https", url.host == "video.internetvideoarchive.net",
                      url.path == "/video.mp4", !url.absoluteString.lowercased().contains("x-plex-token"),
                      !url.absoluteString.contains(resolved.provider.session.accessToken)
                else { throw Failure.identity }
            case .authenticatedHTTP(let locator):
                guard request.item.id == item.id, locator.itemID == item.id, locator.accountID == account.id,
                      locator.provider == account.server.provider, locator.credentialRevision == account.credentialRevision,
                      preview || mediaSourceID == nil || locator.mediaSourceID == mediaSourceID
                else { throw Failure.identity }
            case .networkFile(let locator):
                // Shares may fold a file's ID into the logical movie for watch state.
                // The network locator must still name the exact approved file.
                let fileID = preview ? item.id : featureID
                guard account.server.provider == .mediaShare, locator.accountID == account.id,
                      locator.sourceID == account.id, locator.credentialRevision == account.credentialRevision,
                      !preview || request.item.id == item.id,
                      "f:" + locator.relativePath == fileID, locator.representation.size > 0,
                      configuration.fileSizes == nil || configuration.fileSizes?[fileID] == locator.representation.size
                else { throw Failure.identity }
            default:
                throw Failure.identity
            }
        }
    }

    let profileID = UUID().uuidString
    private(set) var sources: [Source] = []
    let resolver = ManagedAuthenticatedHTTPResolver()
    private var runtime: DefaultMediaShareRuntime?
    private var scanFinished = false

    var engines: EngineFactory {
        EngineFactory(makeNative: { [resolver] style in
            NativeVideoEngine(style: style, authenticatedHTTPResolver: resolver, startsMuted: true)
        }, makePlozzigen: { [runtime, resolver] in
            let engine = try? PlozzigenVideoEngine(
                networkFileResolver: runtime?.networkFileResolver, authenticatedHTTPResolver: resolver
            )
            engine?.configureLiveOutput(.init(isAudible: false))
            return engine
        })
    }

    func open(_ name: String, broker: String, mixedFeature: Bool = false) async throws -> Source {
        guard let url = URL(string: broker), url.scheme == "http", url.host == "127.0.0.1",
              (1...65535).contains(url.port ?? 0), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, url.pathComponents.count == 2,
              url.lastPathComponent.range(of: "^[A-Za-z0-9_-]{22,}$", options: .regularExpression) != nil
        else { throw Failure.configuration }
        let transport = URLSession(configuration: .ephemeral, delegate: NoLiveRedirect(), delegateQueue: nil)
        defer { transport.invalidateAndCancel() }
        let (data, response) = try await transport.data(for: URLRequest(
            url: url.appendingPathComponent(name), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20
        ))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.configuration }
        let config = try JSONDecoder().decode(LivePlaybackConfiguration.self, from: data)
        guard let ids = config.itemIDs, ids.count == 1, !ids[0].isEmpty else { throw Failure.configuration }
        let featureID = mixedFeature ? config.mixedFeatureID ?? ids[0] : ids[0]
        guard !featureID.isEmpty else { throw Failure.configuration }
        let account: Account
        let session: UserSession
        let registry: ProviderRegistry
        if let kind = ProviderKind(rawValue: name), [.jellyfin, .plex, .emby, .silo].contains(kind) {
            session = try await serverSession(kind, config: config, transport: transport)
            account = Account(from: session)
            registry = ManagedProviderRegistry.make(
                siloCredentials: kind == .silo ? BorrowedSiloCredential(account: account, token: session.accessToken) : nil
            )
        } else {
            let root = ["webdav", "ftp", "ftps"].contains(name) ? config.baseURL?.path : config.path
            guard let root, !root.split(separator: "/").isEmpty, ids[0].hasPrefix("f:"),
                  !root.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                  runtime == nil else { throw Failure.configuration }
            if name == "ftp" || name == "ftps" {
                guard config.baseURL?.scheme?.lowercased() == name else { throw Failure.identity }
            }
            if name == "smb" {
                guard config.username?.isEmpty == false, config.password?.isEmpty == false else {
                    throw Failure.configuration
                }
            }
            let secure = InMemorySecureStore()
            let store = AccountStore(
                secureStore: secure, mediaCredentialVault: MediaCredentialVault(secureStore: secure),
                credentialJournal: try CredentialMutationJournal(store: .init(secureStore: InMemorySecureStore()))
            )
            let service = MediaShareAccountConfigurationService(accountStore: store)
            let value = try config.prepareShare(
                name, service: service, library: .init(name: "Cinema tests", contentType: .movies)
            )
            try service.persist(value)
            guard let saved = store.loadAccounts().first(where: { $0.id == value.account.id }) else {
                throw Failure.identity
            }
            session = value.session
            account = saved
            let share = DefaultMediaShareRuntime.make(accountStore: store)
            runtime = share
            registry = ManagedProviderRegistry.make()
            share.registerProvider(into: registry, durableLocalStateStore: nil)
        }
        let provider = try registry.provider(for: .init(
            session: session, accountID: account.id, credentialRevision: account.credentialRevision,
            localMediaContext: .init(
                accountID: account.id, profileID: profileID, profileNamespace: nil, serverUserID: account.userID
            )
        ))
        let source = Source(
            name: name, resolved: .init(account: account, provider: provider), configuration: config, featureID: featureID
        )
        sources.append(source)
        resolver.configure { [weak self] locator in
            guard let source = self?.sources.first(where: { $0.resolved.account.id == locator.accountID }),
                  let token = source.configuration.token else { throw Failure.identity }
            let account = source.resolved.account
            return .init(
                provider: account.server.provider, accountID: account.id, credentialRevision: account.credentialRevision,
                baseURL: account.server.baseURL, token: token,
                resourceResolver: source.resolved.provider as? any ProviderHTTPResourceResolving,
                originProvider: source.resolved.provider as? any AuthenticatedHTTPOriginProviding
            )
        }
        if let share = provider as? ShareProvider {
            var reporter = ShareScanReporter.noop
            reporter.scanFinished = { [weak self] id in
                if id == account.id { Task { @MainActor in self?.scanFinished = true } }
            }
            await runtime?.configure(reporter: reporter)
            // Explicitly scan this approved movie root only; leave automatic work paused.
            await share.rescan()
            let deadline = ContinuousClock.now + .seconds(45)
            while !scanFinished, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
            guard scanFinished else { throw Failure.configuration }
        }
        return source
    }

    private func serverSession(
        _ kind: ProviderKind, config: LivePlaybackConfiguration, transport: URLSession
    ) async throws -> UserSession {
        guard let base = config.baseURL, ["http", "https"].contains(base.scheme ?? ""), base.host != nil,
              base.user == nil, base.password == nil, base.query == nil, base.fragment == nil
        else { throw Failure.configuration }
        let session = try UserSession(
            server: .init(id: config.required(config.serverID), name: "Cinema tests", baseURL: base, provider: kind),
            userID: config.required(config.userID), userName: config.required(config.username),
            deviceID: config.required(config.deviceID), accessToken: config.required(config.token)
        )
        if kind == .plex {
            try await PlexProvider.verifyAddress(base, serverID: session.server.id)
        } else if kind == .silo {
            let credential = try SiloCredential.decode(session.accessToken)
            guard credential.expiresAt.timeIntervalSinceNow > 360 else { throw Failure.configuration }
        } else {
            struct User: Decodable {
                struct PolicyFields: Decodable { let IsAdministrator: Bool }
                let Name: String
                let Id: String
                let Policy: PolicyFields
            }
            try await JellyfinClient.verifyAddress(base, serverID: session.server.id)
            guard session.userID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
            else { throw Failure.identity }
            let userURL = base.appendingPathComponent("Users").appendingPathComponent(kind == .emby ? session.userID : "Me")
            var request = URLRequest(url: userURL, timeoutInterval: 15)
            request.setValue(
                JellyfinDeviceProfile(deviceID: session.deviceID).authorizationHeaderValue(token: session.accessToken),
                forHTTPHeaderField: "Authorization"
            )
            let (data, response) = try await transport.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.identity }
            let user = try JSONDecoder().decode(User.self, from: data)
            guard !user.Policy.IsAdministrator, user.Id == session.userID, user.Name == session.userName
            else { throw Failure.identity }
        }
        return session
    }

    func close() async {
        await runtime?.setBackgroundWorkAllowed(false, revision: 1)
        for source in sources {
            let account = source.resolved.account
            await (source.resolved.provider as? any ProviderTeardown)?.teardown()
            if account.server.provider == .mediaShare {
                await runtime?.retire(accountID: account.id, credentialRevision: account.credentialRevision)
            }
        }
        sources.removeAll()
    }
}
