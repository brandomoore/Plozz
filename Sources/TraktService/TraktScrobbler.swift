import Foundation
import CoreModels
import CoreNetworking

public protocol TraktScrobbling: TrackerPlaybackAdmitting {
    func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async

    /// Trakt 409 means the scrobble already landed, but missing identity must stay pending so
    /// the outbox can refresh metadata.
    func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws
}

public extension TraktScrobbling {
    func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws {
        await scrobble(item: item, progress: progress, event: event)
    }
}

public struct DisabledTraktScrobbler: TraktScrobbling {
    public init() {}
    public func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {}
}

public enum TraktScrobbleError: Error, Equatable, Sendable {
    case unidentifiableItem
}

public actor TraktScrobbler: TraktScrobbling {
    private let client: TraktClient
    private let auth: TraktAuthService
    private let tokenStore: TraktTokenStoring
    private let profileGeneration: TraktProfileGeneration
    private let activation: TrackerActivationStore

    public nonisolated var playbackAdmissionID: String? {
        activation.admission(for: tokenStore.load()?.stableAccountIdentity)
    }

    public init(
        config: TraktConfig,
        http: HTTPClient,
        tokenStore: TraktTokenStoring
    ) {
        self.init(
            config: config,
            http: http,
            tokenStore: tokenStore,
            profileGeneration: TraktProfileGeneration()
        )
    }

    init(
        config: TraktConfig,
        http: HTTPClient,
        tokenStore: TraktTokenStoring,
        profileGeneration: TraktProfileGeneration,
        activation: TrackerActivationStore = .init("trakt")
    ) {
        self.client = TraktClient(config: config, http: http)
        self.auth = TraktAuthService(config: config, http: http)
        self.tokenStore = tokenStore
        self.profileGeneration = profileGeneration
        self.activation = activation
    }

    public func scrobble(item: MediaItem, progress: Double, event: PlaybackEvent) async {
        guard let action = Self.action(for: event) else { return }
        guard let body = Self.scrobbleBody(for: item, progress: progress) else { return }
        do {
            guard let token = try await validAccessToken() else { return }
            try await client.scrobble(action: action, body: body, accessToken: token)
            PlozzLog.playback.debug("Trakt scrobble \(action) succeeded")
        } catch {
            PlozzLog.playback.debug("Trakt scrobble failed (non-fatal)")
        }
    }

    public func scrobbleResult(item: MediaItem, progress: Double, event: PlaybackEvent) async throws {
        guard let action = Self.action(for: event) else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "trakt", item: item, outcome: "skip(event=\(event) not scrobbled)"))
            return
        }
        guard item.kind == .movie || item.kind == .video || item.kind == .episode else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "trakt", item: item, outcome: "skip(unsupported kind)"))
            return
        }
        guard let token = try await validAccessToken() else {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "trakt", item: item, outcome: "skip(not connected)"))
            return
        }
        guard let body = Self.scrobbleBody(for: item, progress: progress) else {
            PlozzLog.playback.error("Trakt watch delivery deferred: missing media identity.")
            throw TraktScrobbleError.unidentifiableItem
        }
        do {
            try await client.scrobble(action: action, body: body, accessToken: token)
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "trakt", item: item, outcome: "OK(\(action))"))
        } catch {
            FanoutDiagnostics.emit(FanoutDiagnostics.scrobbleLine(tracker: "trakt", item: item, outcome: "THROW(\(error))"))
            throw error
        }
    }

    private func validAccessToken() async throws -> String? {  // l10n:content — returns an OAuth access token
        let generation = profileGeneration.current
        guard let admission = playbackAdmissionID else { return nil }
        let token = try await TraktTokenCoordinator.shared.accessToken(
            store: tokenStore.snapshot(), auth: auth
        )
        try Task.checkCancellation()
        guard generation == profileGeneration.current else { throw CancellationError() }
        guard admission == playbackAdmissionID else { return nil }
        return token
    }

    // MARK: - Mapping

    public static func canIdentify(_ item: MediaItem) -> Bool {
        scrobbleBody(for: item, progress: 0) != nil
    }

    static func action(for event: PlaybackEvent) -> String? {
        switch event {
        case .start, .unpause: return "start"
        case .pause: return "pause"
        case .stop: return "stop"
        case .progress: return nil
        }
    }

    static func scrobbleBody(for item: MediaItem, progress: Double) -> TraktScrobbleBody? {
        let clamped = min(max(progress, 0), 100)

        switch item.kind {
        case .episode:
            guard let season = item.seasonNumber, let number = item.episodeNumber else {
                return nil
            }
            let seriesIDs = traktSeriesIDs(from: item.providerIDs)
            if !seriesIDs.isEmpty {
                // Plex and some Jellyfin agents put show IDs in ordinary episode
                // fields. Use explicit series IDs and season and episode numbers to
                // avoid scrobbling an unrelated episode.
                let show = TraktShowRef(
                    title: item.parentTitle,
                    year: item.productionYear,
                    ids: seriesIDs
                )
                let episode = TraktEpisodeRef(
                    season: season,
                    number: number,
                    ids: TraktIDs()
                )
                return TraktScrobbleBody(
                    show: show,
                    episode: episode,
                    progress: clamped
                )
            }
            let episodeIDs = traktIDs(from: item.providerIDs)
            guard !episodeIDs.isEmpty else { return nil }
            let episode = TraktEpisodeRef(
                season: season,
                number: number,
                ids: episodeIDs
            )
            return TraktScrobbleBody(episode: episode, progress: clamped)
        case .movie, .video:
            let ids = traktIDs(from: item.providerIDs)
            guard !ids.isEmpty else { return nil }
            let movie = TraktMovieRef(title: item.title, year: item.productionYear, ids: ids)
            return TraktScrobbleBody(movie: movie, progress: clamped)
        default:
            return nil
        }
    }

    static func traktIDs(from providerIDs: [String: String]) -> TraktIDs {
        var ids = TraktIDs()
        for (key, rawValue) in providerIDs {
            let value = rawValue.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            switch key.lowercased() {
            case "imdb":
                if value.hasPrefix("tt") { ids.imdb = value }
            case "tmdb":
                ids.tmdb = Int(value)
            case "tvdb":
                ids.tvdb = Int(value)
            case "trakt":
                ids.trakt = Int(value)
            default:
                continue
            }
        }
        return ids
    }

    static func traktSeriesIDs(from providerIDs: [String: String]) -> TraktIDs {
        var ids = TraktIDs()
        for (key, rawValue) in providerIDs {
            let value = rawValue.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            switch key.lowercased() {
            case "seriesimdb":
                if value.hasPrefix("tt") { ids.imdb = value }
            case "seriestmdb":
                ids.tmdb = Int(value)
            case "seriestvdb":
                ids.tvdb = Int(value)
            case "seriestrakt":
                ids.trakt = Int(value)
            default:
                continue
            }
        }
        return ids
    }
}
