import CoreModels
import CoreNetworking
import CoreTrackerAuth
import Foundation
import Observation

public enum MDBListConnectionPhase: Equatable, Sendable {
    case unknown, unavailable, disconnected, authorizing, savingConnection
    case connecting(userCode: String, verificationURL: String, expiresAt: Date)
    case connected(username: String)
    case error(LocalizedStringResource)
    case syncError(message: LocalizedStringResource, canReconnect: Bool)
}

@MainActor
@Observable
public final class MDBListService: TrackerHistorySyncReading {
    public private(set) var namespace: String?
    public private(set) var phase: MDBListConnectionPhase
    public private(set) var codeLifetime: TimeInterval = 300
    public private(set) var verificationURLComplete: URL?
    public private(set) var connectionRevision: UInt64 = 0
    package var observedRatingProviders: [RatingProviderID: String] = [:]
    @ObservationIgnored public var onConnectionChanged: (@MainActor @Sendable () -> Void)?
    @ObservationIgnored public var onHistorySyncDisconnect: (@MainActor () throws -> Void)?
    @ObservationIgnored public var makeHistoryExport: (@MainActor () throws -> TrackerHistoryExportSession<MDBListHistoryExportTarget>)?
    @ObservationIgnored public var permitsTracking: @MainActor @Sendable () -> Bool = { true }
    @ObservationIgnored public var trackingViewerScope: @MainActor @Sendable () -> WatchMutationServerScope? = { nil }
    @ObservationIgnored public var resolveTrackingEpisode: (@MainActor @Sendable (Int, Int, Int) async throws -> MediaItem?)?
    @ObservationIgnored var watchlistCache: MDBListWatchlistDestination?
    @ObservationIgnored let historyReader = MDBListHistoryReader()
    @ObservationIgnored fileprivate var historyDirectory: URL?

    var historyBaseline: TrackerHistoryBaseline? {
        .init(directory: historyDirectory, tracker: historySyncTrackerID, namespace: namespace,
              grant: connectionID, admission: trackingAdmissionID)
    }

    @ObservationIgnored private(set) var publicFeeds: MDBListPublicFeeds
    @ObservationIgnored private let auth: MDBListAuthService
    @ObservationIgnored private let tokenStore: any TrackerTokenStoring
    @ObservationIgnored private let coordinator: TrackerTokenCoordinator
    @ObservationIgnored private let generation = TrackerProfileGeneration()
    @ObservationIgnored private let tracking: TrackerActivationStore
    @ObservationIgnored private let watchlist: TrackerActivationStore
    @ObservationIgnored private var connection: Connection?
    @ObservationIgnored private let quota = MDBListQuota()
    @ObservationIgnored private var disconnecting = false
    @ObservationIgnored private var statusTask: (id: UUID, scope: StatusScope, task: Task<Void, Never>)?
    @ObservationIgnored private var lastStatus: (scope: StatusScope, date: Date)?
    @ObservationIgnored var connectTask: Task<Void, Never>?

    private struct Connection {
        let identity: String
        let id: String
        var client: MDBListClient
    }

    private struct StatusScope: Equatable {
        let grant: String?
        let version: String?

        init(_ store: any TrackerTokenStoring) {
            let tokens = store.load()
            grant = tokens?.stableAccountIdentity
            version = tokens.map { WatchlistReconciliationIdentity.credential($0.accessToken) }
        }
    }

    public init(
        config: MDBListConfig, http: any HTTPClient = URLSessionHTTPClient(session: .plozzSignIn),
        tokenStore: any TrackerTokenStoring, namespace: String? = nil,
        coordinator: TrackerTokenCoordinator = .shared, defaults: UserDefaults = .standard
    ) {
        self.namespace = namespace
        self.tokenStore = tokenStore
        self.coordinator = coordinator
        auth = MDBListAuthService(config: config, http: http)
        publicFeeds = MDBListPublicFeeds(http: http)
        tracking = TrackerActivationStore("mdblist", namespace: namespace, defaults: defaults, defaultEnabled: false)
        watchlist = TrackerActivationStore("mdblist.watchlist", namespace: namespace, defaults: defaults, defaultEnabled: false)
        phase = config.isConfigured ? .unknown : .unavailable
        tokenStore.setNamespace(namespace)
    }

    public var isConfigured: Bool { auth.config.isConfigured }
    public var supportsBrowserAuthorization: Bool { auth.config.pkceClientID != nil }
    public var supportsDeviceAuthorization: Bool { auth.config.deviceClientID != nil }

    package func availableForPresentation(isAuthorized: Bool, profile: Profile, activeNamespace: String?) -> MDBListService? {
        guard isAuthorized, !profile.isKids, namespace == activeNamespace, supportsDeviceAuthorization else { return nil }
        return self
    }

    package func homeModelKey(scope: String) -> String {
        // A public-only reader must replace a model built before profile authorization.
        "\(scope)#mdblist:\(connectionRevision)"
    }

    public var hasSavedConnection: Bool { tokenStore.load() != nil }
    /// A cheap render key, never an authorization check.
    public var validatedConnectionRevision: UInt64? {
        let revision = connectionRevision
        return connection == nil ? nil : revision
    }
    public var connectionID: String? { currentConnection?.id }
    public var client: MDBListClient? { currentConnection?.client }
    package var homeReader: any MDBListReading {
        MDBListHomeReader(client: client, publicFeeds: publicFeeds)
    }
    package func expirePublicLists() async {
        await publicFeeds.expire()
    }
    public var trackingAdmissionID: String? { tracking.observedAdmission(for: connectionID) }
    public var watchlistAdmissionID: String? { watchlist.observedAdmission(for: connectionID) }
    public var isTrackingEnabled: Bool { trackingAdmissionID != nil }
    public var isWatchlistEnabled: Bool { watchlistAdmissionID != nil }

    private var currentConnection: Connection? {
        _ = connectionRevision
        guard let connection, connection.identity == tokenStore.load()?.stableAccountIdentity else { return nil }
        return connection
    }

    public func setTrackingEnabled(_ enabled: Bool) {
        setEnabled(enabled, for: tracking)
    }

    public func setWatchlistEnabled(_ enabled: Bool) {
        setEnabled(enabled, for: watchlist)
    }

    private func setEnabled(_ enabled: Bool, for activation: TrackerActivationStore) {
        guard let id = connectionID, enabled != (activation.observedAdmission(for: id) != nil) else { return }
        let previous = activation === tracking && !enabled ? historyBaseline : nil
        do {
            try activation.setEnabled(enabled, for: id)
            previous?.remove()
            if activation === watchlist { watchlistCache = nil }
            onConnectionChanged?()
        } catch {
            show(error)
        }
    }

    public func setActiveProfile(namespace: String?) async {
        if self.namespace != namespace {
            self.namespace = namespace
            publicFeeds = MDBListPublicFeeds(http: auth.http)
            disconnecting = false
            invalidate()
            tracking.setNamespace(namespace) { tokenStore.setNamespace(namespace) }
            watchlist.setNamespace(namespace) {}
            phase = isConfigured ? .unknown : .unavailable
            onConnectionChanged?()
        }
        await refreshStatus()
    }

    public func refreshStatus() async {
        guard isConfigured, !disconnecting else { return }
        switch phase {
        case .authorizing, .connecting, .savingConnection: return
        default: break
        }
        let scope = StatusScope(tokenStore)
        if let connection, connection.identity != scope.grant {
            invalidate()
            phase = .unknown
            onConnectionChanged?()
        }
        if connection != nil, let lastStatus, lastStatus.scope == scope, tokenStore.load()?.isExpired == false,
           auth.now().timeIntervalSince(lastStatus.date) < 300 { return }
        if let statusTask, statusTask.scope == scope {
            await statusTask.task.value
            return
        }
        statusTask?.task.cancel()
        let id = UUID()
        let version = generation.current
        let store = tokenStore.snapshot()
        let task = Task { await self.checkStatus(store: store, version: version) }
        statusTask = (id, scope, task)
        await task.value
        if statusTask?.id == id { statusTask = nil }
    }

    private func checkStatus(store: any TrackerTokenStoring, version: UInt64) async {
        var scope = StatusScope(store)
        do {
            guard let token = try await coordinator.accessToken(store: store, auth: auth) else {
                guard !Task.isCancelled, generation.current == version, store.load() == nil else { return }
                let wasConnected = connection != nil
                if wasConnected { invalidate() }
                phase = .disconnected
                if wasConnected { onConnectionChanged?() }
                return
            }
            scope = StatusScope(store)
            guard !Task.isCancelled, generation.current == version,
                  let tokens = store.load(), tokens.accessToken == token, scope.grant == tokens.stableAccountIdentity
            else { return }
            await finishConnection(tokens, store: store, version: version)
        } catch {
            guard !Task.isCancelled, generation.current == version, scope == StatusScope(store) else { return }
            if error is CancellationError || (error as? AppError) == .cancelled { return }
            if connection != nil {
                invalidate()
                onConnectionChanged?()
            }
            show(error)
        }
    }

    public func connect() {
        guard supportsDeviceAuthorization else { phase = .unavailable; return }
        startConnection { [auth] present in
            let code = try await ServerConnectionDiagnostics.shared.capture(
                provider: nil, stage: .mdbListDeviceCode, baseURL: MDBListConfig.apiBaseURL
            ) {
                try await auth.beginDeviceCode()
            }
            let deadline = auth.now().addingTimeInterval(code.expiresIn)
            present(code, deadline)
            return try await ServerConnectionDiagnostics.shared.capture(
                provider: nil, stage: .mdbListApproval, baseURL: MDBListConfig.apiBaseURL
            ) {
                try await auth.awaitToken(for: code, expiresAt: deadline)
            }
        }
    }

    public func connect(authorize: @escaping @MainActor @Sendable (URL, URL) async throws -> URL) {
        guard supportsBrowserAuthorization else { phase = .unavailable; return }
        startConnection { [auth] _ in
            let request = try TrackerPKCE(
                clientID: auth.config.pkceClientID, authorizationEndpoint: MDBListConfig.authorizationEndpoint,
                redirectURI: MDBListConfig.redirectURI, scope: "write"
            )
            let callback = try await authorize(request.authorizationURL, request.redirectURI)
            try Task.checkCancellation()
            let code = try request.authorizationCode(from: callback)
            let verifier = request.verifier
            return try await ServerConnectionDiagnostics.shared.capture(
                provider: nil, stage: .mdbListBrowserExchange, baseURL: MDBListConfig.apiBaseURL
            ) {
                try await auth.exchange(code: code, verifier: verifier)
            }
        }
    }

    private func startConnection(
        authorize: @escaping @MainActor @Sendable (
            @escaping @MainActor @Sendable (MDBListDeviceCode, Date) -> Void
        ) async throws -> TrackerTokens
    ) {
        guard !disconnecting, permitsTracking() else { return }
        // A device approval belongs to the profile, not a particular Settings view.
        switch phase {
        case .authorizing, .connecting, .savingConnection: return
        default: break
        }
        let wasConnected = connection != nil
        invalidate()
        let version = generation.current
        let store = tokenStore.snapshot()
        phase = .authorizing
        if wasConnected { onConnectionChanged?() }
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let context = try await coordinator.prepareConnection(store: store)
                try Task.checkCancellation()
                guard generation.current == version else { return }
                var tokens = try await authorize { [weak self] code, deadline in
                    guard let self, generation.current == version else { return }
                    codeLifetime = code.expiresIn
                    verificationURLComplete = code.verificationURLComplete
                    phase = .connecting(userCode: code.userCode, verificationURL: code.verificationURL, expiresAt: deadline)
                }
                try Task.checkCancellation()
                guard generation.current == version else { return }
                guard permitsTracking() else { throw CancellationError() }
                verificationURLComplete = nil
                phase = .savingConnection
                tokens.accountIdentity = UUID().uuidString
                if store.load() != nil { try onHistorySyncDisconnect?() }
                try await coordinator.save(tokens, store: store, context: context)
                guard accepts(tokens, from: store, version: version) else { return }
                tracking.didConnect(connectionID(for: tokens.stableAccountIdentity))
                await finishConnection(tokens, store: store, version: version)
            } catch {
                guard generation.current == version else { return }
                verificationURLComplete = nil
                if error is CancellationError || (error as? AppError) == .cancelled {
                    phase = .unknown
                    await refreshStatus()
                } else {
                    show(error)
                }
            }
        }
    }

    private func connectionID(for identity: String) -> String {
        WatchlistReconciliationIdentity.credential("mdblist\u{0}\(namespace ?? "")\u{0}\(identity)")
    }

    private func finishConnection(
        _ tokens: TrackerTokens, store: any TrackerTokenStoring, version: UInt64
    ) async {
        struct User: Decodable, Sendable {
            let username: String
            let user_id: Int?
            let is_supporter: Bool?
        }
        let id = connectionID(for: tokens.stableAccountIdentity)
        let name: String
        var isSupporter: Bool?
        var verified = false
        do {
            let status = MDBListClient(
                http: auth.http, accessToken: tokens.accessToken, quota: quota, quotaID: id, now: auth.now
            ) { [generation] in
                guard generation.current == version, store.load() == tokens else { throw CancellationError() }
            }
            let user: User = try await status.get("/user")
            guard !user.username.isEmpty else { throw AppError.invalidResponse }
            if let account = user.user_id { await quota.identify(id, account: account) }
            name = user.username
            isSupporter = user.is_supporter
            verified = true
        } catch {
            guard accepts(tokens, from: store, version: version) else { return }
            if (error as? AppError)?.requiresSignIn == true {
                reject(tokens.accessToken, version: version)
                return
            }
            if error is CancellationError || (error as? AppError) == .cancelled {
                if phase == .savingConnection { phase = .unknown }
                return
            }
            // A successful token exchange need not be repeated just because the display name is unavailable.
            if case let .connected(username) = phase, connection?.identity == tokens.stableAccountIdentity {
                name = username
            } else if phase == .savingConnection || (error as? AppError) == .serverUnreachable {
                name = "MDBList"
            } else {
                show(error)
                return
            }
        }
        guard accepts(tokens, from: store, version: version) else { return }
        let changed = connection?.identity != tokens.stableAccountIdentity
        if changed {
            let identity = tokens.stableAccountIdentity
            let clientVersion = connection == nil ? version : generation.advance()
            let client = MDBListClient(
                auth: auth, store: store, coordinator: coordinator,
                identity: identity, generation: generation, version: clientVersion, quota: quota, quotaID: id
            ) { [weak self] token in
                await self?.reject(token, version: clientVersion)
            }
            connection = Connection(identity: identity, id: id, client: client)
            observedRatingProviders = [:]
            watchlistCache = nil
            connectionRevision &+= 1
        }
        if let isSupporter { connection?.client.isSupporter = isSupporter }
        phase = .connected(username: name)
        let scope = StatusScope(store)
        let rotated = lastStatus.map { $0.scope.version != scope.version } ?? false
        lastStatus = verified ? (scope, auth.now()) : nil
        if changed || rotated { onConnectionChanged?() }
    }

    private func accepts(_ tokens: TrackerTokens, from store: any TrackerTokenStoring, version: UInt64) -> Bool {
        guard !Task.isCancelled, generation.current == version else { return false }
        guard store.load() == tokens else {
            // A shared credential changed during the lookup. Never publish the previous user's name.
            invalidate()
            phase = .unknown
            onConnectionChanged?()
            connectTask = Task { [weak self] in await self?.refreshStatus() }
            return false
        }
        return true
    }

    private func reject(_ token: String, version: UInt64) {
        guard generation.current == version, tokenStore.load()?.accessToken == token else { return }
        invalidate()
        show(AppError.unauthorized)
        onConnectionChanged?()
    }

    public func cancelConnect() {
        switch phase {
        case .authorizing, .connecting: break
        default: return
        }
        invalidate()
        phase = tokenStore.load() == nil ? .disconnected : .unknown
        if phase == .unknown {
            connectTask = Task { [weak self] in await self?.refreshStatus() }
        }
    }

    public func disconnect() async {
        guard !disconnecting else { return }
        disconnecting = true
        let store = tokenStore.snapshot()
        let id = connectionID
        let baseline = historyBaseline
        invalidate()
        let version = generation.current
        defer { if generation.current == version { disconnecting = false } }
        phase = .unknown
        onConnectionChanged?()
        do {
            if let id {
                try tracking.setEnabled(false, for: id)
                try watchlist.setEnabled(false, for: id)
            }
            try onHistorySyncDisconnect?()
            let tokens = try await coordinator.disconnect(store: store)
            await historyReader.invalidate(baseline)
            guard generation.current == version else { return }
            if let tokens {
                do { try await auth.revoke(tokens) }
                catch {
                    guard generation.current == version else { return }
                    phase = .error("Disconnected from Plozz. Remove Plozz from your connected apps on MDBList.")
                    return
                }
            }
            guard generation.current == version else { return }
            phase = isConfigured ? .disconnected : .unavailable
        } catch {
            guard generation.current == version else { return }
            show(error)
        }
    }

    private func invalidate() {
        _ = generation.advance()
        statusTask?.task.cancel()
        statusTask = nil
        lastStatus = nil
        connectTask?.cancel()
        connectTask = nil
        connection = nil
        observedRatingProviders = [:]
        verificationURLComplete = nil
        watchlistCache = nil
        connectionRevision &+= 1
    }

    private func show(_ error: Error) {
        PlozzLog.app.error("MDBList connection needs attention")
        if let failure = error as? TrackerSharedRefreshError {
            phase = .syncError(
                message: "Plozz couldn’t sync your MDBList connection. Try again or reconnect this profile.",
                canReconnect: [.outcomeUnknown, .refreshInProgress, .superseded, .invalidRecord].contains(failure)
            )
        } else if error is TrackerPKCE.CallbackError {
            phase = .error("Plozz couldn’t verify the MDBList sign-in. Start again.")
        } else if case MDBListAuthorizationError.denied = error {
            phase = .error("MDBList sign-in was declined.")
        } else if case MDBListAuthorizationError.insufficientScope = error {
            phase = .error("MDBList didn’t grant write access. Reconnect to allow tracking and sync.")
        } else if case MDBListAuthorizationError.invalidClient = error {
            phase = .error("MDBList rejected this app’s registration.")
        } else if (error as? AppError) == .serverUnreachable {
            phase = .error("Can’t reach MDBList. Check your internet connection and try again.")
        } else if let failure = error as? AppError {
            phase = .error(failure.userMessage)
        } else {
            phase = .error("Plozz couldn’t update your MDBList connection. Try again.")
        }
    }
}

public enum MDBListServiceFactory {
    @MainActor
    public static func make(
        config: MDBListConfig = .resolved(), http: any HTTPClient = URLSessionHTTPClient(session: .plozzSignIn),
        tokenStore: (any TrackerTokenStoring)? = nil, namespace: String? = nil
    ) -> MDBListService {
        let service = MDBListService(
            config: config, http: http,
            tokenStore: tokenStore ?? KeychainTrackerTokenStore(account: "mdblist.oauth", namespace: namespace),
            namespace: namespace
        )
        service.historyDirectory = TrackerHistoryBaseline.appDirectory
        return service
    }
}
