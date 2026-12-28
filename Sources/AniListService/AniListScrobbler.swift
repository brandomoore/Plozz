import Foundation
import CoreModels
import CoreNetworking

/// Sends anime watch progress to AniList. Only fires for anime content
/// (items with an `anilist` or `mal` provider ID, indicating anime).
public protocol AniListScrobbling: TrackerPlaybackAdmitting {
    func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async
    func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws
}

public extension AniListScrobbling {
    func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws {
        await scrobble(item: item, progress: progress, event: event)
    }
}

/// No-op scrobbler when AniList is unconfigured/disconnected.
public struct DisabledAniListScrobbler: AniListScrobbling {
    public init() {}
    public func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {}
}

/// Reports eligible movie and episode plays against current viewer-owned list evidence.
public actor AniListScrobbler: AniListScrobbling {
    private let client: AniListClient
    private let tokenStore: AniListTokenStoring
    private let idMapper: AnimeIDMapper
    private let activation: TrackerActivationStore

    public nonisolated var playbackAdmissionID: String? {
        activation.admission(for: tokenStore.load()?.stableAccountIdentity)
    }

    public init(config: AniListConfig, http: HTTPClient, tokenStore: AniListTokenStoring, idMapper: AnimeIDMapper = .shared) {
        self.init(config: config, http: http, tokenStore: tokenStore, idMapper: idMapper, activation: .init("anilist"))
    }

    init(config: AniListConfig, http: HTTPClient, tokenStore: AniListTokenStoring, idMapper: AnimeIDMapper = .shared,
         activation: TrackerActivationStore) {
        self.client = AniListClient(config: config, http: http)
        self.tokenStore = tokenStore
        self.idMapper = idMapper
        self.activation = activation
    }

    public func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {
        try? await scrobbleResult(item: item, progress: progress, event: event)
    }

    public func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws {
        guard event == .stop, (80...100).contains(progress) else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "anilist", item: item, outcome: "skip(playback gate)"))
            return
        }
        guard let play = AnimeListPlay(item), let ids = AnimeMappedIDs(tracking: item) else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "anilist", item: item, outcome: "skip(unsupported identity or numbering)"))
            return
        }
        let generation = activation.profileGeneration
        guard let grant = activation.capture(tokenStore.load, identity: \.stableAccountIdentity) else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "anilist", item: item, outcome: "skip(not connected)"))
            return
        }
        do {
            try await updateList(play, ids: ids, tokens: grant.tokens, admission: grant.admission, generation: generation)
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "anilist", item: item, outcome: "OK"))
        } catch {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "anilist", item: item, outcome: "THROW(\(error))"))
            throw error
        }
    }

    // MARK: - Internal

    private func updateList(
        _ play: AnimeListPlay, ids: AnimeMappedIDs, tokens: AniListTokens, admission: String, generation: UInt64
    ) async throws {
        let validate: @Sendable () async throws -> Void = { [self] in
            try await WatchMutationDeliveryAuthorization.check()
            try Task.checkCancellation()
            guard activation.profileGeneration == generation, playbackAdmissionID == admission,
                  tokenStore.load() == tokens else { throw TrackerHistoryError.scopeChanged }
        }
        let mapped = ids.anilist == nil && ids.mal == nil ? await idMapper.enrich(ids) : ids
        guard mapped.anilist != nil || mapped.mal != nil else { return }
        do {
            try await AniListClient.mutationGate.runUnlessCancelled { [client] in
                let result = try await client.listTarget(
                    mediaID: mapped.anilist, malID: mapped.mal, kind: play == .movie ? .movie : .series,
                    accessToken: tokens.accessToken, validateScope: validate
                )
                guard let media = result.Media else { return }
                let existing = try media.mediaListEntry?.observation().mutationListProgress()
                guard let update = try play.update(existing: existing, total: media.episodes) else { return }
                try await validate()
                try await client.saveMediaListEntry(
                    mediaId: media.id, userID: result.Viewer.id,
                    status: update.completed ? .completed : (existing?.status == .watching ? nil : .current),
                    progress: update.progress, accessToken: tokens.accessToken
                )
                try await validate()
            }
        } catch TrackerHistoryExportError.unsupported {
            return
        }
    }
}
