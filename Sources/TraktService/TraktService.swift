import Foundation
import Observation
import CoreModels
import CoreNetworking

public enum TraktConnectionPhase: Equatable, Sendable {
    case unknown
    /// This build lacks client credentials, distinct from a disconnected viewer.
    case unavailable
    case disconnected
    case connecting(userCode: String, verificationURL: String, expiresAt: Date)
    /// Browser sign-in keeps the PKCE verifier in memory only.
    case authorizing
    case savingConnection
    case connected(username: String)
    case error(LocalizedStringResource)
    case syncError(message: LocalizedStringResource, canReconnect: Bool)
}

/// Settings and the playback scrobbler share one token store so connection changes apply
/// immediately to both.
@MainActor
@Observable
public final class TraktService: TrackerHistorySyncReading {
    public private(set) var phase: TraktConnectionPhase
    public let historySyncTrackerID = "trakt"
    public private(set) var historySyncNamespace: String?
    @ObservationIgnored public var onHistorySyncDisconnect: (@MainActor () throws -> Void)?
    @ObservationIgnored public var makeHistoryExport: (@MainActor () throws -> TrackerHistoryExportSession<TraktHistoryExportTarget>)?

    /// Device code lifetime in seconds, used with its expiry to scale the countdown.
    public private(set) var codeLifetime: TimeInterval = 600

    @ObservationIgnored public let scrobbler: any TraktScrobbling
    @ObservationIgnored public let watchlistDestination:
        TraktWatchlistDestination?
    @ObservationIgnored public var onConnectionAvailable:
        (@MainActor @Sendable () -> Void)?

    @ObservationIgnored private let config: TraktConfig
    @ObservationIgnored private let auth: TraktAuthService
    @ObservationIgnored private let http: HTTPClient
    @ObservationIgnored private let historyCooldown = TraktHistoryReadCooldown()
    @ObservationIgnored private let historyCache: TraktHistoryCache
    @ObservationIgnored private let tokenStore: TraktTokenStoring
    @ObservationIgnored private let activation: TrackerActivationStore
    @ObservationIgnored private let coordinator: TraktTokenCoordinator
    @ObservationIgnored private(set) var connectTask: Task<Void, Never>?
    @ObservationIgnored private let profileGeneration:
        TraktProfileGeneration

    public convenience init(
        config: TraktConfig, http: HTTPClient = URLSessionHTTPClient(),
        tokenStore: TraktTokenStoring, namespace: String? = nil
    ) {
        self.init(config: config, http: http, tokenStore: tokenStore, coordinator: .shared, namespace: namespace)
    }

    init(
        config: TraktConfig, http: HTTPClient, tokenStore: TraktTokenStoring,
        coordinator: TraktTokenCoordinator, namespace: String? = nil, historyCache: TraktHistoryCache = .init()
    ) {
        historySyncNamespace = namespace
        self.historyCache = historyCache
        self.config = config
        self.auth = TraktAuthService(config: config, http: http)
        self.http = http
        self.tokenStore = tokenStore
        let activation = TrackerActivationStore(historySyncTrackerID, namespace: namespace)
        self.activation = activation
        self.coordinator = coordinator
        let profileGeneration = TraktProfileGeneration()
        self.profileGeneration = profileGeneration
        if config.isConfigured {
            self.scrobbler = TraktScrobbler(
                config: config,
                http: http,
                tokenStore: tokenStore,
                profileGeneration: profileGeneration, activation: activation
            )
            self.watchlistDestination = TraktWatchlistDestination(
                config: config,
                http: http,
                tokenStore: tokenStore,
                profileGeneration: profileGeneration
            )
            self.phase = .unknown
        } else {
            self.scrobbler = DisabledTraktScrobbler()
            self.watchlistDestination = nil
            self.phase = .unavailable
        }
    }

    public var isConfigured: Bool { config.isConfigured }

    public var historyActivationID: String? { activation.observedAdmission(for: historySyncIdentity?.connectionID) }
    public var trackerEnabled: Bool { historyActivationID != nil }
    public func setTrackerEnabled(_ enabled: Bool) throws {
        try activation.setEnabled(enabled, for: historySyncIdentity?.connectionID)
    }

    public var historyConnectionID: String? {
        historySyncIdentity.map { historyConnectionID(for: $0.connectionID) }
    }

    private func historyConnectionID(for identity: String) -> String {
        "\(tokenStore.coordinationID)#\(profileGeneration.current)#\(identity)"
    }

    public var historySyncIdentity: TrackerHistorySyncIdentity? {
        guard case .connected = phase, let tokens = tokenStore.load() else { return nil }
        return .init(trackerID: historySyncTrackerID, connectionID: tokens.stableAccountIdentity)
    }

    public func historySnapshot(expectedConnectionID: String) async throws -> TrackerHistorySnapshot {
        let read = try await readHistory(expectedConnectionID: expectedConnectionID, policy: .complete)
        guard let snapshot = read.snapshot else { throw TrackerHistoryError.incompleteSnapshot }
        return snapshot
    }

    package func readHistory(
        expectedConnectionID: String, policy: TraktHistoryReadPolicy,
        onRecent: (@Sendable (TrackerWatchHistory.Read, Date) async -> Void)? = nil,
        upcoming: TrackerWatchHistory.UpcomingPreview? = nil
    ) async throws -> TrackerWatchHistory.Read {
        let activation = historyActivationID
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard let self, let identity = self.historySyncIdentity?.connectionID,
                  self.historyConnectionID(for: identity) == expectedConnectionID,
                  self.activation.observedAdmission(for: identity) == activation
            else { throw TrackerHistoryError.scopeChanged }
        }
        try current()
        try historyCooldown.requireReady()
        guard let cacheScope = historyCacheScope else { throw TrackerHistoryError.scopeChanged }
        let store = tokenStore.snapshot()
        guard let access = try await coordinator.accessToken(store: store, auth: auth) else { throw AppError.unauthorized }
        try current()
        let attempt = TraktHistoryReadAttempt(cooldown: historyCooldown)
        defer { attempt.reportSnapshotRequests() }
        let snapshot = try await TraktClient(config: config, http: http, historyRead: attempt).readHistory(
            accessToken: access, connectionID: expectedConnectionID, cache: historyCache, cacheScope: cacheScope,
            policy: policy, admission: activation, onRecent: onRecent, upcoming: upcoming,
            validateScope: { try await current() }
        )
        try current()
        return snapshot
    }

    package func removePause(
        _ pause: TrackerHistoryObservation, validate: @escaping @MainActor @Sendable () throws -> Void
    ) async throws {
        try validate()
        try historyCooldown.requireReady()
        guard let token = try await coordinator.accessToken(store: tokenStore.snapshot(), auth: auth) else {
            throw AppError.unauthorized
        }
        try validate()
        try await TraktClient(config: config, http: http).removePause(pause, token: token) { try await validate() }
    }

    package func removeWatches(
        _ records: [TrackerHistoryObservation], validate: @escaping @MainActor @Sendable () throws -> Void
    ) async throws {
        guard let connection = historyConnectionID, let admission = historyActivationID, let scope = historyCacheScope else {
            throw TrackerHistoryError.scopeChanged
        }
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            try validate()
            guard self?.historyConnectionID == connection, self?.historyActivationID == admission else {
                throw TrackerHistoryError.scopeChanged
            }
        }
        try current()
        try historyCooldown.requireReady()
        guard let token = try await coordinator.accessToken(store: tokenStore.snapshot(), auth: auth) else {
            throw AppError.unauthorized
        }
        try current()
        let client = TraktClient(config: config, http: http, historyRead: .init(cooldown: historyCooldown))
        try await client.removeWatches(records, token: token, cache: historyCache, scope: scope) { try await current() }
        try current()
    }

    private var historyCacheScope: String? {
        guard let identity = tokenStore.load()?.stableAccountIdentity else { return nil }
        return WatchlistReconciliationIdentity.credential(
            "\(config.apiBaseURL.absoluteString)\u{0}\(tokenStore.coordinationID)\u{0}\(identity)"
        )
    }

    public func makeHistoryExportSession(
        source: TrackerServerHistorySource, store: DurableLocalStateStore
    ) throws -> TrackerHistoryExportSession<TraktHistoryExportTarget> {
        guard let connection = historyConnectionID, let identity = historySyncIdentity,
              source.scope.profileID == (historySyncNamespace ?? ProfileStore.defaultProfileID) else {
            throw TrackerHistoryError.scopeChanged
        }
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            try source.requireCurrent()
            guard self?.historyConnectionID == connection else { throw TrackerHistoryError.scopeChanged }
        }
        let access: @MainActor @Sendable () async throws -> String = { [weak self] in
            try current()
            guard let self, let token = try await self.coordinator.accessToken(
                store: self.tokenStore.snapshot(), auth: self.auth
            ) else { throw AppError.unauthorized }
            try current()
            return token
        }
        let client = TraktClient(config: config, http: http)
        let adapter = TraktHistoryExportAdapter(client: client)
        let validate: @Sendable () async throws -> Void = { try await current() }
        return .init(
            trackerID: historySyncTrackerID, trackerName: "Trakt",
            connectionID: identity.connectionID, snapshotConnectionID: connection,
            source: source, store: store, preservesWatchDates: true,
            isConnected: { [weak self] in self?.historyConnectionID == connection },
            supports: { TraktHistoryExportAdapter.supports($0) },
            readAll: { try await adapter.snapshot(token: access(), connectionID: connection, validate: validate) },
            resolve: { try await adapter.resolve($0, token: access(), validate: validate) },
            readTarget: { try await adapter.state($0, token: access(), validate: validate) },
            write: { target, date, _, authorize in
                try await client.exportHistory(
                    target, date: date, accessToken: { try await access() },
                    authorize: {
                        try await validate()
                        try await authorize()
                    }, validate: validate
                )
            }
        )
    }

    public func playbackScrobbler() -> any TraktScrobbling {
        guard config.isConfigured else { return DisabledTraktScrobbler() }
        return TraktScrobbler(config: config, http: http, tokenStore: tokenStore.snapshot(),
                              profileGeneration: TraktProfileGeneration(), activation: activation.snapshot())
    }

    /// Switch the shared scrobbler with the profile and cancel pending authorization. Nil
    /// selects the default profile's legacy namespace.
    public func setActiveProfile(namespace: String?) async {
        historySyncNamespace = namespace
        let generation = profileGeneration.advance {
            activation.setNamespace(namespace) { tokenStore.setNamespace(namespace) }
        }
        connectTask?.cancel()
        connectTask = nil
        phase = config.isConfigured ? .unknown : .unavailable
        await refreshStatus(generation: generation)
    }

    public func refreshStatus() async {
        switch phase {
        case .connecting, .authorizing, .savingConnection: return
        default: break
        }
        await refreshStatus(generation: profileGeneration.current)
    }

    private func refreshStatus(generation: UInt64) async {
        guard config.isConfigured else { phase = .unavailable; return }
        let store = tokenStore.snapshot()
        do {
            guard let access = try await coordinator.accessToken(store: store, auth: auth) else {
                guard generation == profileGeneration.current else { return }
                phase = .disconnected
                return
            }
            let settings = try await auth.userSettings(accessToken: access)
            guard generation == profileGeneration.current else { return }
            phase = .connected(username: settings.displayName)
            onConnectionAvailable?()
        } catch {
            guard generation == profileGeneration.current else { return }
            if error is CancellationError || (error as? AppError) == .cancelled { return }
            // An invalid_grant requires authorization, but keep the synced credential
            // because another device's rotation may still arrive.
            show(error)
        }
    }

    /// Renew unapproved device codes on expiry so the activation screen remains usable.
    public func connect() {
        guard config.isConfigured else { phase = .unavailable; return }
        connectTask?.cancel()
        let generation = profileGeneration.advance()
        let store = tokenStore.snapshot()
        phase = .authorizing
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let context = try await coordinator.prepareConnection(store: store)
                try Task.checkCancellation()
                guard generation == profileGeneration.current else { return }
                while true {
                    try Task.checkCancellation()
                    let code: TraktDeviceCode
                    do {
                        code = try await self.auth.beginDeviceCode()
                    } catch let error as AppError where error == .unauthorized {
                        // Before code approval a 401 rejects the build's
                        // client credentials, not the viewer's account.
                        // Reauthentication cannot fix it.
                        guard generation == self.profileGeneration.current else { return }
                        self.phase = .error(LocalizedStringResource(
                            "trakt.error.clientRejected",
                            defaultValue: "Trakt rejected this app's API credentials. The application may have been removed, or its API access may no longer be active.",
                            comment: "Shown when Trakt refuses the app's own client credentials, so no sign-in can succeed until they are replaced."
                        ))
                        return
                    }
                    try Task.checkCancellation()
                    guard generation == self.profileGeneration.current else {
                        return
                    }
                    self.codeLifetime = code.expiresIn
                    self.phase = .connecting(
                        userCode: code.userCode,
                        verificationURL: code.verificationURL,
                        expiresAt: Date().addingTimeInterval(code.expiresIn)
                    )
                    do {
                        let tokens = try await self.auth.awaitToken(for: code)
                        try Task.checkCancellation()
                        try await self.finishConnection(tokens, store: store, generation: generation, context: context)
                        return
                    } catch let error as AppError where error == .quickConnectExpired {
                        continue // Code lapsed unapproved — issue a fresh one.
                    }
                }
            } catch is CancellationError {
            } catch let error as AppError {
                guard generation == self.profileGeneration.current else {
                    return
                }
                self.show(error)
            } catch {
                guard generation == self.profileGeneration.current else {
                    return
                }
                self.show(error)
            }
        }
    }

    public func connect(
        authorize: @escaping @MainActor @Sendable (_ url: URL, _ callback: URL) async throws -> URL
    ) {
        guard config.isConfigured else { phase = .unavailable; return }
        connectTask?.cancel()
        let generation = profileGeneration.advance()
        let store = tokenStore.snapshot()
        phase = .authorizing
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                let context = try await coordinator.prepareConnection(store: store)
                try Task.checkCancellation()
                guard generation == profileGeneration.current else { return }
                let request = try TraktPKCE(config: config)
                let callback = try await authorize(request.authorizationURL, request.redirectURI)
                try Task.checkCancellation()
                guard generation == profileGeneration.current else { return }
                let code = try request.authorizationCode(from: callback)
                let tokens = try await auth.exchangeCode(code, verifier: request.verifier)
                try Task.checkCancellation()
                try await finishConnection(tokens, store: store, generation: generation, context: context)
            } catch {
                guard generation == profileGeneration.current else { return }
                show(error)
            }
        }
    }

    public func cancelConnect() {
        switch phase {
        case .connecting, .authorizing: break
        default: return
        }
        _ = profileGeneration.advance()
        connectTask?.cancel()
        connectTask = nil
        phase = config.isConfigured ? .disconnected : .unavailable
    }

    public func disconnect() async {
        let cacheScope = historyCacheScope
        let generation = profileGeneration.advance()
        connectTask?.cancel()
        connectTask = nil
        let store = tokenStore.snapshot()
        do {
            try onHistorySyncDisconnect?()
            let tokens = try await coordinator.disconnect(store: store)
            if let cacheScope { await historyCache.remove(scope: cacheScope) }
            guard generation == profileGeneration.current else { return }
            phase = config.isConfigured ? .disconnected : .unavailable
            if let tokens {
                do { try await auth.revoke(accessToken: tokens.accessToken) }
                catch { PlozzLog.app.error("Trakt disconnected locally; server revocation failed") }
            }
        } catch {
            guard generation == profileGeneration.current else { return }
            show(error)
        }
    }

    private func finishConnection(
        _ tokens: TraktTokens,
        store: any TraktTokenStoring,
        generation: UInt64,
        context: TraktTokenCoordinator.ConnectionContext
    ) async throws {
        try Task.checkCancellation()
        guard generation == profileGeneration.current else { throw CancellationError() }
        var tokens = tokens
        tokens.accountIdentity = UUID().uuidString
        phase = .savingConnection
        try onHistorySyncDisconnect?()
        try await coordinator.save(tokens, store: store, context: context)
        guard generation == profileGeneration.current else { return }
        activation.didConnect(tokens.stableAccountIdentity)
        phase = .connected(username: "Trakt")
        onConnectionAvailable?()
        do {
            let settings = try await auth.userSettings(accessToken: tokens.accessToken)
            guard generation == profileGeneration.current else { return }
            phase = .connected(username: settings.displayName)
        } catch {
            // A persisted grant is already usable. Missing display metadata must not
            // undo it or offer cancellation.
            PlozzLog.app.debug("Trakt connected; account display information unavailable")
        }
    }

    private func show(_ error: Error) {
        if (error as? TrackerHistorySyncError) == .revocationFailed {
            PlozzLog.app.error("Trakt history permission revocation failed")
            phase = .error("Sync is paused. Retry before closing the app.")
            return
        }
        if let error = error as? TraktSharedRefreshError {
            PlozzLog.app.error("Trakt shared connection needs recovery")
            phase = .syncError(
                message: error.userMessage,
                canReconnect: error == .outcomeUnknown || error == .refreshInProgress
            )
        } else if error is CancellationError || (error as? AppError) == .cancelled {
            phase = .disconnected
        } else {
            PlozzLog.app.error("Trakt connection operation failed")
            let appError: AppError = error is TraktPKCE.CallbackError
                ? .invalidResponse : (error as? AppError ?? .unknown(""))
            phase = .error(appError.userMessage)
        }
    }
}

public enum TraktServiceFactory {
    @MainActor
    public static func make(
        config: TraktConfig = .resolved(),
        http: HTTPClient = URLSessionHTTPClient(),
        tokenStore: TraktTokenStoring? = nil,
        namespace: String? = nil
    ) -> TraktService {
        let store = tokenStore ?? defaultTokenStore()
        store.setNamespace(namespace)
        return TraktService(config: config, http: http, tokenStore: store, coordinator: .shared, namespace: namespace,
                            historyCache: .init(directory: TraktHistoryCache.appDirectory))
    }

    public static func defaultTokenStore() -> TraktTokenStoring {
        #if canImport(Security)
        return KeychainTraktTokenStore()
        #else
        return InMemoryTraktTokenStore()
        #endif
    }
}
