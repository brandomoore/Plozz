import Foundation
import CoreModels
import CoreNetworking

/// Sends anime watch progress to MyAnimeList. Only fires for anime content.
public protocol MALScrobbling: TrackerPlaybackAdmitting {
    func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async
    func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws
}

public extension MALScrobbling {
    func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws {
        await scrobble(item: item, progress: progress, event: event)
    }
}

/// No-op scrobbler when MAL is unconfigured/disconnected.
public struct DisabledMALScrobbler: MALScrobbling {
    public init() {}
    public func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {}
}

final class MALProfileGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: UInt64 = 0

    func advance(performing update: () -> Void = {}) -> UInt64 {
        lock.lock()
        storage &+= 1
        update()
        let value = storage
        lock.unlock()
        return value
    }

    func performIfCurrent(
        _ generation: UInt64,
        operation: () throws -> Void
    ) rethrows -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard generation == storage else { return false }
        try operation()
        return true
    }

    var current: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

/// Reports eligible movie and episode plays against current account list evidence.
public actor MALScrobbler: MALScrobbling {
    private let client: MALClient
    private let auth: MALAuthService
    private let tokenStore: MALTokenStoring
    private let idMapper: AnimeIDMapper
    private let profileGeneration: MALProfileGeneration
    private let activation: TrackerActivationStore

    public nonisolated var playbackAdmissionID: String? {
        activation.admission(for: tokenStore.load()?.stableAccountIdentity)
    }

    public init(config: MALConfig, http: HTTPClient, tokenStore: MALTokenStoring, idMapper: AnimeIDMapper = .shared) {
        self.init(
            config: config,
            http: http,
            tokenStore: tokenStore,
            idMapper: idMapper,
            profileGeneration: MALProfileGeneration()
        )
    }

    init(
        config: MALConfig,
        http: HTTPClient,
        tokenStore: MALTokenStoring,
        idMapper: AnimeIDMapper = .shared,
        profileGeneration: MALProfileGeneration, activation: TrackerActivationStore = .init("myanimelist")
    ) {
        self.client = MALClient(config: config, http: http)
        self.auth = MALAuthService(config: config, http: http)
        self.tokenStore = tokenStore
        self.idMapper = idMapper
        self.profileGeneration = profileGeneration
        self.activation = activation
    }

    public func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {
        try? await scrobbleResult(item: item, progress: progress, event: event)
    }

    public func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws {
        guard event == .stop, (80...100).contains(progress) else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "mal", item: item, outcome: "skip(playback gate)"))
            return
        }
        guard let play = AnimeListPlay(item), let ids = AnimeMappedIDs(tracking: item) else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "mal", item: item, outcome: "skip(unsupported identity or numbering)"))
            return
        }
        let generation = profileGeneration.current
        guard let grant = activation.capture(tokenStore.load, identity: \.stableAccountIdentity) else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "mal", item: item, outcome: "skip(not connected)"))
            return
        }
        do {
            let mapped = ids.mal == nil ? await idMapper.enrich(ids) : ids
            guard let malID = mapped.mal else { return }
            try await MALClient.mutationGate.runUnlessCancelled { [self] in
                let tokens = try await validTokens(grant.tokens, admission: grant.admission, generation: generation)
                try await updateList(play, malID: malID, tokens: tokens, admission: grant.admission, generation: generation)
            }
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "mal", item: item, outcome: "OK"))
        } catch TrackerHistoryExportError.unsupported {
            return
        } catch {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "mal", item: item, outcome: "THROW(\(error))"))
            throw error
        }
    }

    // MARK: - Internal

    private func updateList(
        _ play: AnimeListPlay, malID: Int, tokens: MALTokens, admission: String, generation: UInt64
    ) async throws {
        let validate: @Sendable () async throws -> Void = { [self] in
            try await WatchMutationDeliveryAuthorization.check()
            try Task.checkCancellation()
            guard profileGeneration.current == generation, playbackAdmissionID == admission,
                  tokenStore.load() == tokens else { throw TrackerHistoryError.scopeChanged }
        }
        let result = try await client.listTarget(
            malID, kind: play == .movie ? .movie : .series, accessToken: tokens.accessToken, validateScope: validate
        )
        let existing = try result.state.observations.first?.mutationListProgress()
        guard let update = try play.update(existing: existing, total: result.episodes) else { return }
        try await validate()
        try await client.updateAnimeListStatus(
            animeID: malID,
            status: update.completed ? .completed : (existing?.status == .watching ? nil : .watching),
            numWatchedEpisodes: update.progress, accessToken: tokens.accessToken
        )
        try await validate()
    }

    /// Returns a usable access token, refreshing an expired one.
    private func validTokens(_ tokens: MALTokens, admission: String, generation: UInt64) async throws -> MALTokens {
        guard generation == profileGeneration.current, playbackAdmissionID == admission,
              tokenStore.load() == tokens else { throw TrackerHistoryError.scopeChanged }
        guard tokens.isExpired else { return tokens }
        let refreshed = try await auth.refresh(tokens.refreshToken).inheritingAccountIdentity(from: tokens)
        guard try profileGeneration.performIfCurrent(generation, operation: {
            guard tokenStore.load() == tokens, playbackAdmissionID == admission else { throw CancellationError() }
            try tokenStore.save(refreshed)
        }) else { throw TrackerHistoryError.scopeChanged }
        return refreshed
    }
}
