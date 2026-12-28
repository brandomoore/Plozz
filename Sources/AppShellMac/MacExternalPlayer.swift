#if os(macOS)
import AppKit
import CoreModels
import CoreNetworking
import SharedRendering
import SwiftUI

struct MacExternalPlayerActions: View {
    let players: [ExternalPlayer]
    let play: (ExternalPlayer) -> Void

    var body: some View {
        if !players.isEmpty {
            Menu("Play With") {
                ForEach(players, id: \.self) { player in
                    Button { play(player) } label: { MacExternalPlayer.title(player) }
                }
            }
        }
    }
}

struct MacExternalPlayerPicker: View {
    let legacy: ExternalPlayerSettings
    @Bindable var model: ExternalPlayerSettingsModel
    var applicationURL: MacExternalPlayer.ApplicationLookup = MacExternalPlayer.application(for:)
    @Environment(\.scenePhase) private var scenePhase
    @State private var installed: Set<ExternalPlayer> = [.builtIn]

    var body: some View {
        LabeledContent {
            Menu {
                MacMenuChoices(MacExternalPlayer.choices(model.settings), selection: $model.settings.player,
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
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refresh() }
        }
        .onChange(of: model.settings.customURLTemplate, initial: true) { refresh() }
    }

    private func refresh() {
        installed = Set(MacExternalPlayer.installed(model.settings, applicationURL: applicationURL))
    }

    private func title(_ player: ExternalPlayer) -> Text {
        guard MacExternalPlayer.choices(model.settings).contains(player) else { return Text("\(player.name) (unavailable)") }
        guard installed.contains(player) else { return Text("\(player.name) (not installed)") }
        return MacExternalPlayer.title(player)
    }
}

struct MacCustomPlayerEditor: View {
    let model: ExternalPlayerSettingsModel
    @State var expanded: Bool
    @State private var template = ""
    @State private var error: ExternalPlayerError?

    var body: some View {
        DisclosureGroup("Custom player", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Use {url} for the encoded video link. Custom players don't receive resume positions or return progress.")
                TextField("Player URL template", text: $template, prompt: Text(verbatim: "myplayer://play?url={url}"))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("external-player-custom-template")
                    .onChange(of: template) { error = nil }
                    .onSubmit(save)
                Text("Don't include passwords or access tokens in this template.")
                    .foregroundStyle(.secondary)
                if let error { Text(error.message).foregroundStyle(.red) }
                Button("Save and use custom player", action: save)
                    .accessibilityIdentifier("external-player-custom-save")
            }
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { template = model.settings.customURLTemplate }
        }
        .macSetting("external-template")
    }

    private func save() {
        guard MacExternalPlayer.customSchemeURL(template) != nil else {
            error = .invalidTemplate
            return
        }
        model.settings = .init(player: .custom, customURLTemplate: template)
        if model.error == nil { expanded = false }
    }
}

@MainActor
enum MacExternalPlayer {
    typealias ApplicationLookup = @MainActor (ExternalPlayerSettings) -> URL?

    static func title(_ player: ExternalPlayer) -> Text {
        player == .custom ? Text("Custom player") : Text(verbatim: player.name)
    }

    static func choices(_ settings: ExternalPlayerSettings) -> [ExternalPlayer] {
        guard customSchemeURL(settings.customURLTemplate) != nil else { return ExternalPlayer.supported }
        return ExternalPlayer.supported + [.custom]
    }

    static func installed(_ settings: ExternalPlayerSettings, applicationURL: ApplicationLookup) -> [ExternalPlayer] {
        choices(settings).filter { player in
            player == .builtIn || applicationURL(.init(player: player, customURLTemplate: settings.customURLTemplate)) != nil
        }
    }

    static func playWithOptions(_ settings: ExternalPlayerSettings,
                                applicationURL: ApplicationLookup = application(for:)) -> [ExternalPlayer] {
        let players = installed(settings, applicationURL: applicationURL)
        return players.count > 1 || settings.player != .builtIn ? players : []
    }

    static func customSchemeURL(_ template: String) -> URL? {
        guard (try? ExternalPlayerURL.validateCustomTemplate(template)) != nil else { return nil }
        // Launch Services needs only the scheme, never the authenticated video link.
        return URL(string: String(template.prefix { $0 != ":" }) + "://")
    }

    static func application(for settings: ExternalPlayerSettings) -> URL? {
        let identifier: String
        switch settings.player {
        case .infuse: identifier = "com.firecore.infuse"
        case .vlc: identifier = "org.videolan.vlc"
        case .custom:
            guard let scheme = customSchemeURL(settings.customURLTemplate),
                  let application = NSWorkspace.shared.urlForApplication(toOpen: scheme),
                  application != Bundle.main.bundleURL else { return nil }
            return application
        case .builtIn, .nativePlayer: return nil
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier)
    }

    // Reuse the negotiated source so a fallback keeps the same version,
    // quality, server session and URL.
    static func launch(
        item: MediaItem, request: PlaybackRequest, url: URL, library: MacLibrary,
        model: ExternalPlayerSettingsModel,
        applicationURL: ApplicationLookup = application(for:),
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
        guard selection.player != .builtIn, choices(selection).contains(selection.player),
              supports(item, request: request, account: library.account),
              ExternalPlayerURL.isSupportedMediaURL(url, player: selection.player) else { return false }
        guard let application = applicationURL(selection) else {
            try checkCurrent()
            PlozzLog.playback.error("External player unavailable; using Plozz.")
            return false
        }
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
