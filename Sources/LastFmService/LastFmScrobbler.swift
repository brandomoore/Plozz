import Foundation
import CoreModels
import CoreNetworking

public protocol LastFmScrobbling: Sendable {
    func handle(track: MusicTrack, event: PlaybackEvent, position: TimeInterval, duration: TimeInterval) async
}

public struct DisabledLastFmScrobbler: LastFmScrobbling {
    public init() {}
    public func handle(track: MusicTrack, event: PlaybackEvent, position: TimeInterval, duration: TimeInterval) async {}
}

/// Last.fm requires a track longer than 30 seconds and at least half the track or four minutes of
/// play, whichever comes first. The Plex completion threshold does not apply.
public actor LastFmScrobbler: LastFmScrobbling {
    private let client: LastFmClient
    private let tokenStore: LastFmTokenStoring
    private let activation: TrackerActivationStore

    public init(config: LastFmConfig, http: HTTPClient, tokenStore: LastFmTokenStoring) {
        self.init(config: config, http: http, tokenStore: tokenStore, activation: .init("lastfm"))
    }

    init(config: LastFmConfig, http: HTTPClient, tokenStore: LastFmTokenStoring, activation: TrackerActivationStore) {
        self.client = LastFmClient(config: config, http: http)
        self.tokenStore = tokenStore
        self.activation = activation
    }

    public func handle(track: MusicTrack, event: PlaybackEvent, position: TimeInterval, duration: TimeInterval) async {
        guard event != .pause, event != .progress,
              let grant = activation.capture(tokenStore.load, identity: \.stableAccountIdentity) else { return }
        let sessionKey = grant.tokens.sessionKey
        guard let params = LastFmTrackParams(track, durationSeconds: duration) else { return }

        switch event {
        case .start, .unpause:
            do {
                try await client.updateNowPlaying(params, sessionKey: sessionKey)
                PlozzLog.playback.debug("Last.fm nowplaying '\(params.artist) – \(params.track)'")
            } catch {
                PlozzLog.playback.error("Last.fm nowplaying failed: \(String(describing: error))")
            }
        case .stop:
            guard Self.isScrobbleEligible(position: position, duration: duration) else { return }
            let timestamp = Int((Date().timeIntervalSince1970 - position).rounded())
            do {
                try await client.scrobble(params, timestamp: timestamp, sessionKey: sessionKey)
                PlozzLog.playback.debug("Last.fm scrobble '\(params.artist) – \(params.track)' @\(timestamp)")
            } catch {
                PlozzLog.playback.error("Last.fm scrobble failed: \(String(describing: error))")
            }
        case .pause, .progress:
            break
        }
    }

    static func isScrobbleEligible(position: TimeInterval, duration: TimeInterval) -> Bool {
        guard duration > 30 else { return false }
        let threshold = min(duration * 0.5, 240)
        return position >= threshold
    }
}
