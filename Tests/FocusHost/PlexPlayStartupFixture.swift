import AppRuntime
import CoreModels
import CoreUI
import FeatureHomeCore
import FeaturePlayback
import ProviderPlex
import SwiftUI
@testable import AppShell

/// A real remote Select, the production player cover, and a single native-compatible Plex movie.
@MainActor
struct PlexPlayStartupFixture: View {
    private struct Configuration: Decodable {
        let baseURL: URL
        let serverID, userID, username, token, itemID: String
    }

    @State private var movie: MediaItem?
    @State private var provider: PlexProvider?
    @State private var request: PlayRequest?
    @State private var model: PlayerViewModel?
    @State private var started = ContinuousClock.now
    @State private var modelCreatedMS = 0
    @State private var result = "pending"
    @State private var resolver = ManagedAuthenticatedHTTPResolver()
    @State private var settings = PlaybackSettingsModel(store: PlaybackSettingsStore(defaults: UserDefaults(suiteName: "plex-play-startup")!))
    @State private var preferences = VersionPreferenceStore(defaults: UserDefaults(suiteName: "plex-play-startup")!)

    private func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now).components
        return Int(duration.seconds * 1_000 + duration.attoseconds / 1_000_000_000_000_000)
    }

    var body: some View {
        Group {
            if let movie {
                Button("Play") {
                    started = .now
                    request = PlayRequest(item: movie, startPosition: 0, versionPreferences: preferences)
                }
                .accessibilityIdentifier("startup-play")
            } else {
                Text(verbatim: result).accessibilityIdentifier("startup-setup")
            }
        }
        .task {
            guard movie == nil else { return }
            var stage = "configuration"
            do {
                let config: Configuration = try await LiveFixtureBroker.read("PLOZZ_PLEX_STARTUP_BROKER")
                stage = "server identity"
                try await PlexProvider.verifyAddress(config.baseURL, serverID: config.serverID)
                let session = UserSession(
                    server: .init(id: config.serverID, name: "Test", baseURL: config.baseURL, provider: .plex),
                    userID: config.userID, userName: config.username, deviceID: UUID().uuidString, accessToken: config.token
                )
                let plex = PlexProvider(session: session)
                stage = "movie detail"
                let item = try await plex.item(id: config.itemID)
                guard item.id == config.itemID, item.kind == .movie else { throw AppError.invalidResponse }
                resolver.configure { _ in
                    .init(provider: .plex, accountID: plex.accountID, credentialRevision: plex.credentialRevision,
                          baseURL: config.baseURL, token: config.token, originProvider: plex)
                }
                settings.settings.versionSelectionMode = .serverOrder
                settings.settings.useCommunityMarkers = false
                provider = plex
                movie = item.taggingSource(plex.accountID)
            } catch is CancellationError {
                return
            } catch {
                result = "\(stage) failed (\((error as NSError).code))"
            }
        }
        .fullScreenCover(item: $request) { play in
            if let provider {
                PlayerPresentation(
                    request: play, make: { prepared, _, _ in
                        modelCreatedMS = milliseconds(since: started)
                        let engine = NativeVideoEngine(authenticatedHTTPResolver: resolver, startsMuted: true)
                        let player = PlayerViewModel(
                            provider: provider, itemID: prepared.item.id, mediaSourceID: prepared.item.selectedVersionID,
                            episodeItem: prepared.item, playbackSettings: settings.settings, startPosition: 0,
                            engineFactory: .init(makeNative: { _ in engine }), authenticatedHTTPResolver: resolver
                        )
                        model = player
                        return player
                    },
                    makeFailover: { _, _ in nil }, showDiagnostics: false, themePalette: .dark,
                    versionPreferences: preferences, prepareVersion: { choice, item in
                        try await choice.prepare(item, provider: provider, settings: settings, preferences: preferences)
                    },
                    versionAuthorizationScope: [provider.accountID], playbackSettings: settings.settings
                )
                .overlay(alignment: .topTrailing) {
                    Text(verbatim: result).accessibilityIdentifier("startup-frame-ms").allowsHitTesting(false)
                }
                .task {
                    var first: Int?
                    var ready: Int?
                    while !Task.isCancelled, started.duration(to: .now) < .seconds(30) {
                        if let engine = model?.videoEngine as? NativeVideoEngine, engine.status == .ready {
                            if ready == nil { ready = milliseconds(since: started) }
                            if first == nil, engine.hasPresentedVideoFrame { first = milliseconds(since: started) }
                            if let first, let ready, engine.currentTime > 0.5 {
                                result = "\(first),\(modelCreatedMS),\(ready)"
                                return
                            }
                        }
                        do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                    }
                    if !Task.isCancelled { result = "startup failed" }
                }
            }
        }
    }
}
