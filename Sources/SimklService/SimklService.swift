import Foundation
import Observation
import CoreModels
import CoreNetworking

/// Connection phase for Simkl (mirrors Trakt's pattern).
public enum SimklConnectionPhase: Equatable, Sendable {
    case unknown
    case unavailable
    case disconnected
    case connecting(userCode: String, verificationURL: String, expiresAt: Date)
    case connected(username: String)
    case error(LocalizedStringResource)
}

/// App-level façade for the Simkl integration.
@MainActor
@Observable
public final class SimklService: TrackerHistorySyncReading {
    public private(set) var phase: SimklConnectionPhase
    public let historySyncTrackerID = "simkl"
    public private(set) var historySyncNamespace: String?
    @ObservationIgnored public var onHistorySyncDisconnect: (@MainActor () throws -> Void)?
    @ObservationIgnored public var makeHistoryExport: (@MainActor () throws -> TrackerHistoryExportSession<SimklHistoryExportTarget>)?
    public private(set) var codeLifetime: TimeInterval = 900

    @ObservationIgnored public let scrobbler: any SimklScrobbling

    @ObservationIgnored private let config: SimklConfig
    @ObservationIgnored private let client: SimklClient
    @ObservationIgnored private let auth: SimklAuthService
    @ObservationIgnored private let tokenStore: SimklTokenStoring
    @ObservationIgnored private let activation: TrackerActivationStore
    @ObservationIgnored private(set) var connectTask: Task<Void, Never>?
    @ObservationIgnored private var profileGeneration: UInt64 = 0
    @ObservationIgnored private let historyReader: SimklHistoryReader
    @ObservationIgnored fileprivate var historyDirectory: URL?

    private var historyBaseline: TrackerHistoryBaseline? {
        .init(directory: historyDirectory, tracker: historySyncTrackerID, namespace: historySyncNamespace,
              grant: historySyncIdentity?.connectionID, admission: historyActivationID, apiBaseURL: config.apiBaseURL)
    }

    /// The universal watchlist's Simkl destination, or `nil` when Simkl is not
    /// configured in this build. Mirrors `TraktService.watchlistDestination`.
    @ObservationIgnored public let watchlistDestination:
        SimklWatchlistDestination?

    public init(
        config: SimklConfig, http: HTTPClient = URLSessionHTTPClient(),
        tokenStore: SimklTokenStoring, namespace: String? = nil
    ) {
        historySyncNamespace = namespace
        self.config = config
        self.client = SimklClient(config: config, http: http)
        self.auth = SimklAuthService(config: config, http: http)
        self.tokenStore = tokenStore
        let activation = TrackerActivationStore(historySyncTrackerID, namespace: namespace)
        self.activation = activation
        self.historyReader = SimklHistoryReader(client: client)
        if config.isConfigured {
            self.scrobbler = SimklScrobbler(config: config, http: http, tokenStore: tokenStore, activation: activation)
            self.watchlistDestination = SimklWatchlistDestination(
                config: config,
                http: http,
                tokenStore: tokenStore
            )
            self.phase = .unknown
        } else {
            self.scrobbler = DisabledSimklScrobbler()
            self.watchlistDestination = nil
            self.phase = .unavailable
        }
    }

    public var isConfigured: Bool { config.isConfigured }

    public var historyActivationID: String? { activation.observedAdmission(for: historySyncIdentity?.connectionID) }
    public var trackerEnabled: Bool { historyActivationID != nil }
    public func setTrackerEnabled(_ enabled: Bool) throws {
        let previous = enabled ? nil : historyBaseline
        try activation.setEnabled(enabled, for: historySyncIdentity?.connectionID)
        previous?.remove()
    }

    public var historyConnectionID: String? {
        guard case .connected = phase, let tokens = tokenStore.load(), !tokens.accessToken.isEmpty else { return nil }
        return "\(profileGeneration):\(tokens.stableAccountIdentity)"
    }

    public var historySyncIdentity: TrackerHistorySyncIdentity? {
        guard case .connected = phase, let tokens = tokenStore.load(), !tokens.accessToken.isEmpty else { return nil }
        return .init(
            trackerID: historySyncTrackerID, connectionID: tokens.stableAccountIdentity
        )
    }

    public func historySnapshot(expectedConnectionID: String) async throws -> TrackerHistorySnapshot {
        let admission = historyActivationID
        let validate: @MainActor () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard self?.historyConnectionID == expectedConnectionID, self?.historyActivationID == admission else {
                throw TrackerHistoryError.scopeChanged
            }
        }
        try validate()
        guard let token = tokenStore.load()?.accessToken else { throw TrackerHistoryError.scopeChanged }
        let snapshot = try await historyReader.snapshot(
            accessToken: token, connectionID: expectedConnectionID, disk: historyBaseline, validateScope: validate
        )
        try validate()
        return snapshot
    }

    // An unqualified Simkl title removal also removes its list entry. Only
    // original, individually identified TV episodes are safe to send.
    private func removalBody(_ records: [TrackerHistoryObservation], for item: MediaItem) -> SimklHistoryBody? {
        guard records.count == 1, let watch = records.first, case .watched = watch.fact,
              watch.kind == .episode, watch.matches(item), let season = watch.season, let number = watch.episode,
              let id = watch.seriesIdentities.compactMap({ identity -> Int? in
                  guard case .external("simkl", let value) = identity else { return nil }
                  return Int(value)
              }).first, id > 0, watch.recordID == "shows/\(id):s\(season)e\(number)" else { return nil }
        return .init(shows: [.init(ids: .init(simkl: id), seasons: [.init(number: season, episodes: [.init(number: number)])])])
    }

    package func canRemoveWatches(_ records: [TrackerHistoryObservation], for item: MediaItem) -> Bool {
        removalBody(records, for: item) != nil
    }

    package func removeWatches(_ records: [TrackerHistoryObservation], for item: MediaItem,
                               validate: @escaping @MainActor @Sendable () throws -> Void) async throws {
        try validate()
        guard let grant = historyActivationID, let token = tokenStore.load()?.accessToken,
              let body = removalBody(records, for: item) else { throw TrackerHistoryError.invalidSelection }
        let request = try Endpoint(method: .post, path: "/sync/history/remove", headers: client.headers(accessToken: token),
                                   allowsAutomaticAddressRetry: false).jsonBody(body)
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try validate()
            guard self?.historyActivationID == grant else { throw TrackerHistoryError.scopeChanged }
        }
        struct Receipt: Decodable {
            struct Missing: Decodable {}
            let deleted: [String: Int]
            let not_found: [String: [Missing]]
        }
        let baseline = historyBaseline
        let data: Data
        do {
            (data, _) = try await client.send(request) { try await current() }
        } catch {
            await historyReader.invalidate(baseline)
            throw error
        }
        await historyReader.invalidate(baseline)
        try current()
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.deleted["episodes"] == 1,
              receipt.deleted.allSatisfy({ $0.key == "episodes" || $0.value == 0 }),
              receipt.not_found.values.allSatisfy(\.isEmpty) else { throw AppError.invalidResponse }
    }

    public func makeHistoryExportSession(
        source: TrackerServerHistorySource, store: DurableLocalStateStore
    ) throws -> TrackerHistoryExportSession<SimklHistoryExportTarget> {
        guard let connection = historyConnectionID, let identity = historySyncIdentity,
              source.scope.profileID == (historySyncNamespace ?? ProfileStore.defaultProfileID) else {
            throw TrackerHistoryError.scopeChanged
        }
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            try source.requireCurrent()
            guard self?.historyConnectionID == connection else { throw TrackerHistoryError.scopeChanged }
        }
        let access: @MainActor @Sendable () throws -> String = { [weak self] in
            try current()
            guard let token = self?.tokenStore.load()?.accessToken else { throw TrackerHistoryError.scopeChanged }
            return token
        }
        let adapter = SimklHistoryExportAdapter(client: client, connectionID: connection)
        return .init(
            trackerID: historySyncTrackerID, trackerName: "Simkl",
            connectionID: identity.connectionID, snapshotConnectionID: connection,
            source: source, store: store, preservesWatchDates: true,
            isConnected: { [weak self] in self?.historyConnectionID == connection },
            supports: { SimklHistoryExportAdapter.supports($0) },
            readAll: { try await adapter.snapshot(token: access(), validate: current) },
            resolve: { try await adapter.resolve($0, token: access(), validate: current) },
            readTarget: { try await adapter.state($0, token: access(), validate: current) },
            write: { [client] target, date, _, authorize in
                try await client.exportHistory(
                    target, date: date, token: access(),
                    authorize: { try await current(); try await authorize() },
                    validate: { try await current() }
                )
            }
        )
    }

    public func setActiveProfile(namespace: String?) async {
        historySyncNamespace = namespace
        profileGeneration &+= 1
        let generation = profileGeneration
        connectTask?.cancel()
        connectTask = nil
        activation.setNamespace(namespace) { tokenStore.setNamespace(namespace) }
        phase = config.isConfigured ? .unknown : .unavailable
        await refreshStatus(generation: generation)
    }

    public func refreshStatus() async {
        await refreshStatus(generation: profileGeneration)
    }

    private func refreshStatus(generation: UInt64) async {
        guard config.isConfigured else { phase = .unavailable; return }
        guard let tokens = tokenStore.load() else { phase = .disconnected; return }
        do {
            let settings = try await auth.userSettings(accessToken: tokens.accessToken)
            guard generation == profileGeneration, tokenStore.load() == tokens else { return }
            phase = .connected(username: settings.displayName)
        } catch {
            guard generation == profileGeneration, tokenStore.load() == tokens else { return }
            // A network blip is not evidence the token is bad; only the
            // server rejecting it is. Discarding it here made a momentary
            // failure a permanent sign-out.
            guard CredentialRejection.discardsStoredCredential(error) else {
                phase = .unknown
                return
            }
            await clearConnection()
        }
    }

    public func connect() {
        guard config.isConfigured else { phase = .unavailable; return }
        connectTask?.cancel()
        profileGeneration &+= 1
        let generation = profileGeneration
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                while true {
                    try Task.checkCancellation()
                    let code = try await self.auth.beginDeviceCode()
                    try Task.checkCancellation()
                    guard generation == self.profileGeneration else { return }
                    self.codeLifetime = code.expiresIn
                    self.phase = .connecting(
                        userCode: code.userCode,
                        verificationURL: code.verificationURL,
                        expiresAt: Date().addingTimeInterval(code.expiresIn)
                    )
                    do {
                        var tokens = try await self.auth.awaitToken(for: code)
                        try Task.checkCancellation()
                        guard generation == self.profileGeneration else { return }
                        tokens.accountIdentity = UUID().uuidString
                        do {
                            try self.onHistorySyncDisconnect?()
                            try self.tokenStore.save(tokens)
                            self.activation.didConnect(tokens.stableAccountIdentity)
                        } catch {
                            PlozzLog.app.error("Simkl connection persistence failed")
                            self.phase = (error as? TrackerHistorySyncError) == .revocationFailed
                                ? .error("Sync is paused. Retry before closing the app.")
                                : .error("Could not save the connection. Try again.")
                            return
                        }
                        let settings = try? await self.auth.userSettings(accessToken: tokens.accessToken)
                        guard generation == self.profileGeneration, self.tokenStore.load() == tokens else { return }
                        self.phase = .connected(username: settings?.displayName ?? "Simkl")
                        return
                    } catch let error as AppError where error == .quickConnectExpired {
                        continue
                    }
                }
            } catch is CancellationError {
                // Cancelled by user.
            } catch let error as AppError {
                if error == .cancelled { return }
                guard generation == self.profileGeneration else { return }
                self.phase = .error(error.userMessage)
            } catch {
                guard generation == self.profileGeneration else { return }
                self.phase = .error(AppError.unknown("").userMessage)
            }
        }
    }

    public func cancelConnect() {
        profileGeneration &+= 1
        connectTask?.cancel()
        connectTask = nil
        phase = config.isConfigured ? .disconnected : .unavailable
    }

    public func disconnect() async {
        profileGeneration &+= 1
        connectTask?.cancel()
        connectTask = nil
        await clearConnection()
    }

    private func clearConnection() async {
        let baseline = historyBaseline
        do {
            try onHistorySyncDisconnect?()
            try tokenStore.clear()
            phase = config.isConfigured ? .disconnected : .unavailable
            await historyReader.invalidate(baseline)
        } catch {
            PlozzLog.app.error("Simkl connection removal failed")
            phase = .error("Could not disconnect. Retry before closing the app.")
        }
    }
}

/// Factory for building SimklService.
public enum SimklServiceFactory {
    @MainActor
    public static func make(
        config: SimklConfig = .resolved(),
        http: HTTPClient = URLSessionHTTPClient(),
        tokenStore: SimklTokenStoring? = nil,
        namespace: String? = nil
    ) -> SimklService {
        let store = tokenStore ?? defaultTokenStore()
        store.setNamespace(namespace)
        let service = SimklService(config: config, http: http, tokenStore: store, namespace: namespace)
        service.historyDirectory = TrackerHistoryBaseline.appDirectory
        return service
    }

    public static func defaultTokenStore() -> SimklTokenStoring {
        #if canImport(Security)
        return KeychainSimklTokenStore()
        #else
        return InMemorySimklTokenStore()
        #endif
    }
}
