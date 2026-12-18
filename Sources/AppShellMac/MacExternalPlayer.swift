#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import SharedRendering
import SwiftUI

struct MacExternalPlayerActions: View {
    let session: MacSession
    let play: (ExternalPlayer) -> Void

    var body: some View {
        let players = ExternalPlayer.supported.filter {
            $0 == .builtIn || MacExternalPlayer.application(for: $0) != nil
        }
        if players.count > 1 || session.externalPlayer.settings.player != .builtIn {
            Menu("Play With") {
                ForEach(players, id: \.self) { player in
                    Button { play(player) } label: { Text(verbatim: player.name) }
                }
            }
        }
    }
}

struct MacExternalPlayerPicker: View {
    let legacy: ExternalPlayerSettings
    @Bindable var model: ExternalPlayerSettingsModel
    var applicationURL: @MainActor (ExternalPlayer) -> URL? = MacExternalPlayer.application(for:)
    @Environment(\.scenePhase) private var scenePhase
    @State private var installed: Set<ExternalPlayer> = [.builtIn]

    var body: some View {
        LabeledContent {
            Menu {
                MacMenuChoices(ExternalPlayer.supported, selection: $model.settings.player,
                               isEnabled: installed.contains, label: title)
            } label: {
                title(model.settings.player)
            }
            .fixedSize()
            .accessibilityIdentifier("external-player-selection")
        } label: {
            Text("Default player")
            Text("Applies to everyone on this Mac. Video links may include server access tokens. Only choose an app you trust.")
            if model.settings.player != .builtIn {
                Text("Unsupported videos play in Plozz. Other apps don’t return watch progress.")
            }
            if let error = model.error { Text(error.message) }
        }
        .macSetting("external-player")
        .onAppear { model.migrateIfNeeded(from: legacy) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                installed = Set(ExternalPlayer.supported.filter {
                    $0 == .builtIn || applicationURL($0) != nil
                })
            }
        }
    }

    private func title(_ player: ExternalPlayer) -> Text {
        guard ExternalPlayer.supported.contains(player) else { return Text("\(player.name) (unavailable)") }
        guard installed.contains(player) else { return Text("\(player.name) (not installed)") }
        return Text(verbatim: player.name)
    }
}

@MainActor
enum MacExternalPlayer {
    static func application(for player: ExternalPlayer) -> URL? {
        let identifier: String
        switch player {
        case .infuse: identifier = "com.firecore.infuse"
        case .vlc: identifier = "org.videolan.vlc"
        case .builtIn, .nativePlayer, .custom: return nil
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
    }

    // Reuse the negotiated source so a fallback keeps the same version,
    // quality, server session and URL.
    static func launch(
        item: MediaItem, request: PlaybackRequest, url: URL, library: MacLibrary,
        model: ExternalPlayerSettingsModel,
        applicationURL: @MainActor (ExternalPlayer) -> URL? = application(for:),
        open: @MainActor (URL, URL) async throws -> Void = openURL,
        isCurrent: @MainActor () -> Bool
    ) async throws -> Bool {
        func checkCurrent() throws {
            try Task.checkCancellation()
            guard library.authorized, isCurrent() else { throw CancellationError() }
        }
        try checkCurrent()
        model.migrateIfNeeded(from: library.playback.settings.externalPlayer)
        let selection = item.effectiveExternalPlayer(default: model.settings)
        guard selection.player == .infuse || selection.player == .vlc,
              supports(item, request: request, account: library.account),
              ExternalPlayerURL.isSupportedMediaURL(url, player: selection.player),
              let application = applicationURL(selection.player) else { return false }
        do {
            // Desktop VLC accepts HTTP(S) directly, not the iOS x-callback scheme.
            let link = selection.player == .vlc ? url : try ExternalPlayerURL.make(
                settings: selection, mediaURL: url, title: request.sourceFileName ?? request.item.title,
                position: request.startPosition, subtitles: request.externalSubtitleURLs,
                callbackScheme: nil, nonce: UUID()
            )
            try checkCurrent()
            try await open(link, application)
            try checkCurrent()
            return true
        } catch {
            try checkCurrent()
            if error is CancellationError || (error as? CocoaError)?.code == .userCancelled
                || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            PlozzLog.playback.error("External player handoff failed; using Plozz.")
            return false
        }
    }

    static func supports(_ item: MediaItem, request: PlaybackRequest, account: Account) -> Bool {
        guard [.jellyfin, .emby, .plex].contains(account.server.provider),
              request.sourceProvider == account.server.provider,
              request.externalAudioURL == nil, !request.suppressOrdinaryWatchReporting,
              !request.usesUnidentifiedDiscTimeline, !request.isManifestStream,
              request.deliveryMode == .directPlay, !request.isTranscoding,
              request.streamingOptions?.requiresConversionPolicy != true,
              case .authenticatedHTTP(let locator) = request.playbackSource,
              locator.deliveryMode == .directFile, locator.purpose == .mediaStream,
              locator.provider == account.server.provider, locator.accountID == account.id,
              locator.credentialRevision == account.credentialRevision,
              locator.itemID == request.item.id else { return false }
        return [item, request.item].allSatisfy {
            [.movie, .episode, .video].contains($0.kind) && $0.locallyValidatedPlayableSource
                && !$0.isTrailer && !$0.isExtra && !$0.opensExternalSource && $0.discMenuAvailability == nil
                && ($0.sourceAccountID == nil || $0.sourceAccountID == account.id)
        }
    }

    private static func openURL(_ link: URL, application: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.open([link], withApplicationAt: application, configuration: configuration) { app, error in
                if let error { continuation.resume(throwing: error) }
                else if app == nil { continuation.resume(throwing: ExternalPlayerError.unavailable) }
                else { continuation.resume() }
            }
        }
    }
}
#endif
