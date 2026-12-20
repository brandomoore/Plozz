import Foundation
import Observation
import CoreModels
import CoreNetworking

/// Connection phase for Last.fm (mirrors the Trakt/Simkl tracker pattern, but the
/// connecting case carries the approval URL to render as a QR — Last.fm's
/// desktop-auth flow has the user approve on their phone, no code typed on the TV).
public enum LastFmConnectionPhase: Equatable, Sendable {
    case unknown
    case unavailable
    case disconnected
    case connecting(authURL: String, expiresAt: Date)
    case connected(username: String)
    case error(LocalizedStringResource)
}

/// App-level façade for the Last.fm music-scrobbling integration.
@MainActor
@Observable
public final class LastFmService: TrackerActivationControlling {
    public private(set) var phase: LastFmConnectionPhase

    /// Stable scrobbler handle. Captured ONCE by the audio controller — it is
    /// never rebuilt on profile switch (only the token store's namespace changes),
    /// so the controller keeps scrobbling to whichever profile is active.
    @ObservationIgnored public let scrobbler: any LastFmScrobbling

    @ObservationIgnored private let config: LastFmConfig
    @ObservationIgnored private let auth: LastFmAuthService
    @ObservationIgnored private let http: HTTPClient
    @ObservationIgnored private let tokenStore: LastFmTokenStoring
    @ObservationIgnored private let activation: TrackerActivationStore
    @ObservationIgnored private(set) var connectTask: Task<Void, Never>?
    @ObservationIgnored private var historyGeneration: UInt64 = 0

    public init(config: LastFmConfig, http: HTTPClient = URLSessionHTTPClient(),
                tokenStore: LastFmTokenStoring, namespace: String? = nil) {
        self.config = config
        self.auth = LastFmAuthService(config: config, http: http)
        self.http = http
        self.tokenStore = tokenStore
        let activation = TrackerActivationStore("lastfm", namespace: namespace)
        self.activation = activation
        if config.isConfigured {
            self.scrobbler = LastFmScrobbler(config: config, http: http, tokenStore: tokenStore, activation: activation)
            self.phase = .unknown
        } else {
            self.scrobbler = DisabledLastFmScrobbler()
            self.phase = .unavailable
        }
    }

    public var isConfigured: Bool { config.isConfigured }

    private var connectedIdentity: String? {
        guard case .connected = phase else { return nil }
        return tokenStore.load()?.stableAccountIdentity
    }

    public var trackerEnabled: Bool { activation.observedAdmission(for: connectedIdentity) != nil }
    public func setTrackerEnabled(_ enabled: Bool) throws {
        try activation.setEnabled(enabled, for: connectedIdentity)
    }

    public var historyConnectionID: String? {
        guard case .connected = phase, let tokens = tokenStore.load() else { return nil }
        return "\(historyGeneration)#\(tokens.username)#\(WatchlistReconciliationIdentity.credential(tokens.sessionKey))"
    }

    public func listeningHistory(
        page: Int, before: Int, expectedConnectionID: String
    ) async throws -> LastFmListeningHistoryPage {
        let current: @MainActor @Sendable () throws -> Void = { [weak self] in
            try Task.checkCancellation()
            guard self?.historyConnectionID == expectedConnectionID else { throw TrackerHistoryError.scopeChanged }
        }
        try current()
        guard let tokens = tokenStore.load() else { throw TrackerHistoryError.scopeChanged }
        return try await LastFmClient(config: config, http: http).listeningHistory(
            username: tokens.username, page: page, before: before, validateScope: { try await current() }
        )
    }

    public func setActiveProfile(namespace: String?) async {
        historyGeneration &+= 1
        connectTask?.cancel()
        connectTask = nil
        activation.setNamespace(namespace) { tokenStore.setNamespace(namespace) }
        phase = config.isConfigured ? .unknown : .unavailable
        await refreshStatus()
    }

    /// The Last.fm session key never expires, so a stored token means connected;
    /// there is no cheap validation call to make (and staying offline-friendly is
    /// preferable). A revoked key surfaces as a scrobble failure, not here.
    public func refreshStatus() async {
        guard config.isConfigured else { phase = .unavailable; return }
        guard let tokens = tokenStore.load() else { phase = .disconnected; return }
        phase = .connected(username: tokens.username)
    }

    public func connect() {
        guard config.isConfigured, let apiKey = config.apiKey else { phase = .unavailable; return }
        historyGeneration &+= 1
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard let self else { return }
            do {
                while true {
                    try Task.checkCancellation()
                    let token = try await self.auth.beginToken()
                    try Task.checkCancellation()
                    let url = self.auth.authURL(token: token, apiKey: apiKey, base: self.config.authPageURL)
                    self.phase = .connecting(
                        authURL: url.absoluteString,
                        expiresAt: Date().addingTimeInterval(LastFmAuthService.tokenLifetime)
                    )
                    do {
                        var tokens = try await self.auth.awaitSession(token: token)
                        try Task.checkCancellation()
                        tokens.accountIdentity = UUID().uuidString
                        do {
                            try self.tokenStore.save(tokens)
                        } catch {
                            PlozzLog.app.error("Last.fm session could not be saved to Keychain")
                            self.phase = .error("Last.fm approved access, but Plozz couldn’t save the connection. Try again.")
                            return
                        }
                        self.activation.didConnect(tokens.stableAccountIdentity)
                        self.phase = .connected(username: tokens.username)
                        return
                    } catch let error as AppError where error == .quickConnectExpired {
                        // Request token expired before approval — mint a new one.
                        continue
                    }
                }
            } catch is CancellationError {
                // Cancelled by user.
            } catch let error as AppError {
                if Task.isCancelled || error == .cancelled { return }
                self.phase = .error(error.userMessage)
            } catch {
                guard !Task.isCancelled else { return }
                PlozzLog.app.error("Last.fm authorization failed")
                self.phase = .error("Couldn’t complete Last.fm sign-in. Try again.")
            }
        }
    }

    public func cancelConnect() {
        historyGeneration &+= 1
        connectTask?.cancel()
        connectTask = nil
        phase = config.isConfigured ? .disconnected : .unavailable
    }

    public func disconnect() async {
        historyGeneration &+= 1
        connectTask?.cancel()
        connectTask = nil
        do {
            try tokenStore.clear()
            phase = config.isConfigured ? .disconnected : .unavailable
        } catch {
            PlozzLog.app.error("Last.fm session could not be removed from Keychain")
            phase = .error("Couldn’t disconnect Last.fm. Try again.")
        }
    }
}

/// Factory for building `LastFmService`.
public enum LastFmServiceFactory {
    @MainActor
    public static func make(
        config: LastFmConfig = .resolved(),
        http: HTTPClient = URLSessionHTTPClient(),
        tokenStore: LastFmTokenStoring? = nil,
        namespace: String? = nil
    ) -> LastFmService {
        let store = tokenStore ?? defaultTokenStore()
        store.setNamespace(namespace)
        return LastFmService(config: config, http: http, tokenStore: store, namespace: namespace)
    }

    public static func defaultTokenStore() -> LastFmTokenStoring {
        #if canImport(Security)
        return KeychainLastFmTokenStore()
        #else
        return InMemoryLastFmTokenStore()
        #endif
    }
}
