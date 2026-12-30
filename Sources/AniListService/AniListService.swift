import Foundation
import Observation
import CoreModels
import CoreNetworking

/// Connection phase for AniList.
///
/// AniList doesn't support device-code flow, so we use a "token entry" approach:
/// show the user a URL/QR code to authorize, and they paste the resulting token
/// back on the TV.
public enum AniListConnectionPhase: Equatable, Sendable {
    case unknown
    case unavailable
    case disconnected
    /// Waiting for the user to enter their token from the authorization page.
    case awaitingToken(authorizationURL: String)
    case connected(username: String)
    case error(LocalizedStringResource)
}

/// App-level façade for the AniList integration.
@MainActor
@Observable
public final class AniListService: TrackerHistorySyncReading {
    public private(set) var phase: AniListConnectionPhase
    public let historySyncTrackerID = "anilist"
    public private(set) var historySyncNamespace: String?
    public var historySyncCategories: Set<TrackerHistorySyncCategory> { [.watched] }
    @ObservationIgnored public var onHistorySyncDisconnect: (@MainActor () throws -> Void)?
    @ObservationIgnored public var makeHistoryExport: (@MainActor () throws -> TrackerHistoryExportSession<AniListHistoryExportTarget>)?

    @ObservationIgnored public let scrobbler: any AniListScrobbling

    @ObservationIgnored private let config: AniListConfig
    @ObservationIgnored private let tokenStore: AniListTokenStoring
    @ObservationIgnored private let activation: TrackerActivationStore
    @ObservationIgnored private let http: HTTPClient
    @ObservationIgnored private var pendingSession: String?
    @ObservationIgnored private var profileGeneration: UInt64 = 0
    @ObservationIgnored private var historyViewer: AnimeListViewer?

    private func connected(_ user: AniListUser, tokens: AniListTokens) {
        phase = .connected(username: user.name)
        historyViewer = historyConnectionID.map {
            AnimeListViewer(id: user.id, connectionID: $0, accessToken: tokens.accessToken)
        }
    }

    /// The universal watchlist's AniList destination — anime series only, and
    /// `nil` when AniList is not configured in this build.
    @ObservationIgnored public let watchlistDestination:
        AniListWatchlistDestination?

    public init(
        config: AniListConfig, http: HTTPClient = URLSessionHTTPClient(),
        tokenStore: AniListTokenStoring, namespace: String? = nil
    ) {
        historySyncNamespace = namespace
        self.config = config
        self.http = http
        self.tokenStore = tokenStore
        let activation = TrackerActivationStore(historySyncTrackerID, namespace: namespace)
        self.activation = activation
        if config.isConfigured {
            self.scrobbler = AniListScrobbler(config: config, http: http, tokenStore: tokenStore, activation: activation)
            self.watchlistDestination = AniListWatchlistDestination(
                config: config,
                http: http,
                tokenStore: tokenStore, activation: activation
            )
            self.phase = .unknown
        } else {
            self.scrobbler = DisabledAniListScrobbler()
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
        guard case .connected = phase, let tokens = tokenStore.load() else { return nil }
        return "\(profileGeneration)#\(tokens.stableAccountIdentity)"
    }

    public var historySyncIdentity: TrackerHistorySyncIdentity? {
        guard case .connected = phase, let tokens = tokenStore.load() else { return nil }
        return .init(trackerID: historySyncTrackerID, connectionID: tokens.stableAccountIdentity)
    }

    public func historySnapshot(expectedConnectionID: String) async throws -> TrackerHistorySnapshot {
        guard let tokens = tokenStore.load() else { throw TrackerHistoryError.scopeChanged }
        let admission = historyActivationID
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard self?.historyConnectionID == expectedConnectionID, self?.tokenStore.load() == tokens,
                  self?.historyActivationID == admission else {
                throw TrackerHistoryError.scopeChanged
            }
        }
        try current()
        let snapshot = try await AniListClient(config: config, http: http).historySnapshot(
            accessToken: tokens.accessToken, connectionID: expectedConnectionID,
            viewerID: historyViewer?.id(for: expectedConnectionID, accessToken: tokens.accessToken),
            validateScope: { try await current() }
        )
        try current()
        return snapshot
    }

    public func makeHistoryExportSession(
        source: TrackerServerHistorySource, store: DurableLocalStateStore
    ) throws -> TrackerHistoryExportSession<AniListHistoryExportTarget> {
        guard let connection = historyConnectionID, let identity = historySyncIdentity,
              source.scope.profileID == (historySyncNamespace ?? ProfileStore.defaultProfileID) else {
            throw TrackerHistoryError.scopeChanged
        }
        let access: @MainActor @Sendable () throws -> String = { [weak self] in
            try source.requireCurrent()
            guard let self, self.historyConnectionID == connection,
                  let token = self.tokenStore.load()?.accessToken else { throw TrackerHistoryError.scopeChanged }
            return token
        }
        let current: @Sendable () async throws -> Void = { _ = try await access() }
        let client = AniListClient(config: config, http: http)
        return .init(
            trackerID: historySyncTrackerID, trackerName: "AniList",
            connectionID: identity.connectionID, snapshotConnectionID: connection,
            source: source, store: store, preservesWatchDates: false,
            isConnected: { [weak self] in self?.historyConnectionID == connection },
            supports: { AniListClient.supportsHistoryExport($0) },
            readAll: {
                try await client.historySnapshot(
                    accessToken: access(), connectionID: connection, validateScope: current
                )
            },
            resolve: {
                try await client.resolveHistoryExport($0, accessToken: access(), validateScope: current)
            },
            readTarget: {
                try await client.historyExportState($0, accessToken: access(), validateScope: current)
            },
            write: { target, _, _, authorize in
                try await client.exportMovieCompletion(target, accessToken: access()) {
                    try await current()
                    try await authorize()
                }
            }
        )
    }

    public func setActiveProfile(namespace: String?) async {
        historySyncNamespace = namespace
        profileGeneration &+= 1
        let generation = profileGeneration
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
        let client = AniListClient(config: config, http: http)
        do {
            let user = try await client.viewer(accessToken: tokens.accessToken)
            guard generation == profileGeneration, tokenStore.load() == tokens else { return }
            connected(user, tokens: tokens)
        } catch {
            guard generation == profileGeneration, tokenStore.load() == tokens else { return }
            // A network blip is not evidence the token is bad; only the
            // server rejecting it is. Discarding it here made a momentary
            // failure a permanent sign-out.
            guard CredentialRejection.discardsStoredCredential(error) else {
                phase = .unknown
                return
            }
            clearConnection()
        }
    }

    /// Begins the connection flow: shows the authorization URL for the user to visit.
    public func connect() {
        guard config.isConfigured else { phase = .unavailable; return }
        guard let url = config.authorizationURL else { phase = .unavailable; return }
        profileGeneration &+= 1
        // Mint a 32-char TV session so the short redeem code is bound to this TV.
        let session = Self.randomSession()
        pendingSession = session
        phase = .awaitingToken(authorizationURL: "\(url)?s=\(session)")
    }

    /// Completes the connection by redeeming a short code from the auth relay.
    public func submitToken(_ input: String) async {
        profileGeneration &+= 1
        let generation = profileGeneration
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            phase = .error("Code cannot be empty")
            return
        }

        do {
            guard let relayURL = URL(string: config.relayBaseURL) else { throw AppError.invalidResponse }
            var query = [URLQueryItem(name: "code", value: trimmed)]
            if let session = pendingSession {
                query.append(.init(name: "session", value: session))
            }
            var endpoint = Endpoint(
                path: "/api/redeem", queryItems: query, redirectPolicy: .sameOrigin, allowsAutomaticAddressRetry: false
            )
            endpoint.redactsURLForLogging = true
            let (data, _) = try await http.send(endpoint, baseURL: relayURL)
            guard generation == profileGeneration else { return }
            let result = try JSONDecoder().decode(RelayRedeemResponse.self, from: data)

            let accessToken = result.accessToken
            let client = AniListClient(config: config, http: http)
            let user = try await client.viewer(accessToken: accessToken)
            guard generation == profileGeneration else { return }
            let tokens = AniListTokens(accessToken: accessToken, accountIdentity: UUID().uuidString)
            do {
                try onHistorySyncDisconnect?()
                try tokenStore.save(tokens)
                activation.didConnect(tokens.stableAccountIdentity)
            } catch {
                PlozzLog.app.error("AniList connection persistence failed")
                phase = (error as? TrackerHistorySyncError) == .revocationFailed
                    ? .error("Sync is paused. Retry before closing the app.")
                    : .error("Could not save the connection. Try again.")
                return
            }
            pendingSession = nil
            connected(user, tokens: tokens)
        } catch {
            guard generation == profileGeneration else { return }
            phase = .error("Invalid or expired code — please try again")
        }
    }

    /// 32-char URL-safe session id binding a redeem code to this TV.
    private static func randomSession() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<32).map { _ in chars.randomElement()! })
    }

    /// Cancels an in-flight connection attempt.
    public func cancelConnect() {
        profileGeneration &+= 1
        pendingSession = nil
        phase = config.isConfigured ? .disconnected : .unavailable
    }

    /// Disconnects: clears the stored token.
    public func disconnect() async {
        profileGeneration &+= 1
        pendingSession = nil
        clearConnection()
    }

    private func clearConnection() {
        historyViewer = nil
        do {
            try onHistorySyncDisconnect?()
            try tokenStore.clear()
            phase = config.isConfigured ? .disconnected : .unavailable
        } catch {
            PlozzLog.app.error("AniList connection removal failed")
            phase = .error("Could not disconnect. Retry before closing the app.")
        }
    }
}

/// Factory for building AniListService.
public enum AniListServiceFactory {
    @MainActor
    public static func make(
        config: AniListConfig = .resolved(),
        http: HTTPClient = URLSessionHTTPClient(),
        tokenStore: AniListTokenStoring? = nil,
        namespace: String? = nil
    ) -> AniListService {
        let store = tokenStore ?? defaultTokenStore()
        store.setNamespace(namespace)
        return AniListService(config: config, http: http, tokenStore: store, namespace: namespace)
    }

    public static func defaultTokenStore() -> AniListTokenStoring {
        #if canImport(Security)
        return KeychainAniListTokenStore()
        #else
        return InMemoryAniListTokenStore()
        #endif
    }
}

/// Response from the auth relay's /api/redeem endpoint.
private struct RelayRedeemResponse: Decodable {
    let service: String
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Int?

    enum CodingKeys: String, CodingKey {
        case service
        case accessToken
        case refreshToken
        case expiresIn
    }
}
