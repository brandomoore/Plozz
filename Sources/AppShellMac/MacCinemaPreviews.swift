#if os(macOS)
import CoreModels
import CoreNetworking
import EnginePlozzigenMac
import PlaybackSelectionKit
import SharedRendering
import SwiftUI

extension MacSession {
    var cinemaSupport: CinemaPreviewSettingsSupport? {
        guard let root = library, let activeProfile, root.viewer === viewer, !switchingProfile else { return nil }
        let owners = ([root] + root.additional).filter(\.active)
        return CinemaPreviewSettingsSupport(
            isKids: activeProfile.isKids, accounts: owners.map(\.account),
            libraries: .loaded(owners.flatMap(\.accountLibraries)), disabledLibraryKeys: root.home.visibility.disabledKeys
        )
    }
}

/// A pre-show is part of the pending play intent. It never owns a feature
/// session, history reporter, track memory, or playlist position.
@MainActor @Observable
final class MacCinemaPreviews {
    private(set) var player: MacPlayer?
    private(set) var remaining = 0
    private(set) var advertised: MediaItem?
    private enum Command { case finished, skip, feature, failed }
    @ObservationIgnored private var pending: AsyncStream<Command>.Continuation?

    func cancel() {
        pending?.finish()
        pending = nil
        player?.stop()
    }

    func finished(_ clip: MacPlayer) { send(.finished, from: clip) }
    func skip(_ clip: MacPlayer) { send(.skip, from: clip) }
    func playFeature(_ clip: MacPlayer) { send(.feature, from: clip) }
    func failed(_ clip: MacPlayer) { send(.failed, from: clip) }

    private func send(_ command: Command, from clip: MacPlayer) {
        guard player === clip else { return }
        pending?.yield(command)
        pending?.finish()
        pending = nil
    }

    func run(before item: MediaItem, startPosition: TimeInterval, session: MacSession, volume: Double) async throws {
        guard let viewer = session.viewer, let root = session.library, session.activeProfile?.isKids == false,
              viewer.playback.settings.cinemaPreviews.isEnabled, !OfflineMode.shared.isEnabled,
              startPosition == 0, item.kind == .movie || item.kind == .episode,
              !item.isExtra, !item.isTrailer, item.effectiveDiscPlayback(default: viewer.playback.settings.discPlayback) != .openMenu
        else { return }
        let accounts = root.customRowAccounts
        let scope = root.discoveryScope
        let isCurrent: @MainActor () -> Bool = { [weak session, weak root, weak viewer] in
            guard let session, let root, let viewer, session.viewer === viewer, session.library === root,
                  session.player == nil, session.activeProfile?.isKids == false, !session.switchingProfile,
                  !OfflineMode.shared.isEnabled, root.discoveryScope == scope else { return false }
            return accounts.allSatisfy { root.source($0.account.id)?.authorized == true }
        }
        let discovery = CinemaPreviewDiscovery(settings: viewer.playback.settings.cinemaPreviews,
            accounts: accounts, profileID: viewer.profileID, isKids: false,
            disabledLibraryKeys: viewer.home.visibility.disabledKeys, defaults: viewer.defaults, isCurrent: isCurrent)
        let previews: [CinemaPreview]
        do {
            previews = try await discovery.previews(for: item, startPosition: startPosition)
        } catch {
            try Task.checkCancellation()
            guard isCurrent() else { throw AppError.accessRestricted }
            PlozzLog.playback.error("Cinema preview lookup failed; playing the feature.")
            return
        }
        defer { remaining = 0; advertised = nil }
        for (index, preview) in previews.enumerated() {
            try Task.checkCancellation()
            guard isCurrent() else { throw AppError.accessRestricted }
            let item = preview.clip
            guard let id = item.sourceAccountID, let owner = root.source(id), owner.authorized else {
                throw AppError.accessRestricted
            }
            let clip: MacPlayer
            do {
                clip = try await makePlayer(item, owner: owner, trailer: preview.isTrailer)
            } catch {
                try Task.checkCancellation()
                guard isCurrent() else { throw AppError.accessRestricted }
                PlozzLog.playback.error("Cinema preview unavailable; skipping clip.")
                continue
            }
            guard !Task.isCancelled, isCurrent() else { await clip.stop()?.value; throw CancellationError() }
            let (commands, continuation) = AsyncStream<Command>.makeStream()
            pending = continuation
            remaining = previews.count - index
            advertised = preview.advertised
            clip.volume = volume
            player = clip
            let watchdog = Task {
                var progress = ContinuousClock.now
                var previous = 0.0
                while !Task.isCancelled, self.player === clip {
                    try await Task.sleep(for: .seconds(1))
                    guard isCurrent() else { self.cancel(); return }
                    let time = clip.previewPosition
                    if time > previous || clip.previewIsPaused { progress = .now }
                    if progress.duration(to: .now) >= .seconds(12) { self.failed(clip); return }
                    previous = time
                }
            }
            var iterator = commands.makeAsyncIterator()
            let command = await iterator.next()
            watchdog.cancel()
            pending = nil
            player = nil
            await clip.stop()?.value
            try Task.checkCancellation()
            guard isCurrent(), let command else { throw AppError.accessRestricted }
            if command == .finished { discovery.markWatched(preview) }
            if command == .feature || command == .failed { return }
        }
    }

    private func makePlayer(_ clip: MediaItem, owner: MacLibrary, trailer: Bool) async throws -> MacPlayer {
        let provider = owner.provider
        var request: PlaybackRequest
        if let streaming = provider as? any StreamingQualityProviding {
            var options = StreamingPlaybackOptions(quality: .original)
            options.isCinemaPreview = true
            options.startPosition = 0
            request = try await streaming.playbackInfo(for: clip.id, mediaSourceID: clip.selectedVersionID,
                                                      forceTranscode: false, streaming: options)
        } else {
            request = try await provider.playbackInfo(for: clip.id, mediaSourceID: clip.selectedVersionID, forceTranscode: false)
        }
        request.startPosition = 0
        request.suppressOrdinaryWatchReporting = true
        request.item.isExtra = true
        request.item.isTrailer = trailer
        request.chapters = []
        let playback = MacPlaybackRequest.video(request)
        var settings = owner.playback.settings
        settings.identifySongs = false
        do {
            try Task.checkCancellation()
            guard owner.authorized, request.item.id == clip.id, !request.item.opensExternalSource,
                  request.item.sourceAccountID.map({ $0 == owner.account.id }) != false else { throw AppError.accessRestricted }
            let url: URL
            switch request.playbackSource {
            case .networkFile(let file):
                guard let shares = owner.shares, file.accountID == owner.account.id,
                      file.credentialRevision == owner.account.credentialRevision else { throw AppError.accessRestricted }
                return try MacPlayer(networkFile: file, resolver: shares.resolver, title: clip.title, request: playback,
                                     provider: provider, settings: settings, subtitles: owner.subtitles)
            case .authenticatedHTTP(let locator):
                guard locator.accountID == owner.account.id else { throw AppError.accessRestricted }
                url = try await owner.resolver.resolve(locator)
            case .publicURL(let source): url = source.url
            case nil:
                guard let stream = request.streamURL else { throw AppError.invalidResponse }
                url = stream
            default: throw AppError.invalidResponse
            }
            return try MacPlayer(url: url, title: clip.title, request: playback, provider: provider,
                                 settings: settings, subtitles: owner.subtitles)
        } catch {
            await playback.release(on: provider)
            throw error
        }
    }
}

struct MacCinemaPresentation: View {
    let session: MacSession
    let clip: MacPlayer

    var body: some View {
        let cinema = session.cinema
        MacPlayerView(player: clip, close: session.cancelPreparation, ended: { cinema.finished(clip) })
            .onChange(of: clip.failed) { if clip.failed { cinema.failed(clip) } }
            .overlay(alignment: .bottomTrailing) {
                HStack {
                    if cinema.remaining > 1 {
                        Button("Skip", systemImage: "forward.end.fill") { cinema.skip(clip) }
                    }
                    Button("Skip to Feature", systemImage: "forward.end.alt.fill") { cinema.playFeature(clip) }
                }
                .buttonStyle(.bordered).buttonBorderShape(.capsule)
                .padding(.trailing, 22).padding(.bottom, 116)
            }
    }
}

struct MacCinemaSettings: View {
    @Bindable var model: PlaybackSettingsModel
    let support: CinemaPreviewSettingsSupport

    var body: some View {
        let settings = model.settings.cinemaPreviews
        MacSettingsSection(title: CinemaPreviewSettings.title, systemImage: "film.stack") {
            Toggle(isOn: Binding(get: { support.isEnabled(settings) }, set: { enabled in
                if enabled { model.settings.cinemaPreviews = support.enabling(settings, from: settings.source) }
                else { model.settings.cinemaPreviews.isEnabled = false }
            })) {
                if support.hasServer { Text("Play trailers & pre-rolls") } else { Text("Play trailers") }
            }.macSetting("cinema-previews")
            if support.isEnabled(settings) {
                if support.hasServer {
                    Picker("Source", selection: Binding(get: { settings.source }, set: {
                        model.settings.cinemaPreviews = support.enabling(settings, from: $0)
                    })) {
                        Text("Server").tag(CinemaPreviewSettings.Source.server)
                        Text("Automatic").tag(CinemaPreviewSettings.Source.automatic)
                        Text(verbatim: "Plozz").tag(CinemaPreviewSettings.Source.plozz)
                    }
                }
                if settings.source != .server || support.hasEpisodeServer {
                    Picker("Play before", selection: $model.settings.cinemaPreviews.playBefore) {
                        Text("Movies").tag(CinemaPreviewSettings.PlayBefore.movies)
                        Text("Episodes").tag(CinemaPreviewSettings.PlayBefore.episodes)
                        Text("Both").tag(CinemaPreviewSettings.PlayBefore.both)
                    }
                }
                if support.showsTrailerCount(settings) {
                    Picker(selection: $model.settings.cinemaPreviews.trailerCount) {
                        ForEach(Array(settings.source.trailerCounts), id: \.self) { count in
                            if count == 0 { Text("Pre-roll only").tag(0) } else { Text(count, format: .number).tag(count) }
                        }
                    } label: {
                        if settings.source == .server { Text("Plex trailers") } else { Text("Trailers") }
                    }
                }
                if support.showsWatchedFilters(settings) {
                    Toggle("Hide watched movies", isOn: $model.settings.cinemaPreviews.hideWatchedMovies)
                    Toggle("Hide watched trailers", isOn: $model.settings.cinemaPreviews.hideWatchedTrailers)
                }
                if support.showsLibraryEditor(settings) {
                    DisclosureGroup("Plozz trailer libraries") {
                        let keys = support.trailerLibraries.map(\.key)
                        let sections = settings.libraries.sections(available: keys)
                        ForEach(sections.combined, id: \.self) { key in
                            if let entry = support.trailerLibraries.first(where: { $0.key == key }) {
                                let enabled = sections.enabled.contains(key)
                                HStack {
                                    Toggle(isOn: Binding(get: { enabled }, set: { on in
                                        let next = on ? OrderedVisibilityList.enabling(key, in: sections)
                                            : OrderedVisibilityList.disabling(key, in: sections)
                                        model.settings.cinemaPreviews.libraries.apply(next, available: keys)
                                    })) { Text(verbatim: "\(entry.serverName) · ") + entry.library.displayName }
                                    .disabled(enabled && sections.enabled.count == 1)
                                    ForEach([-1, 1], id: \.self) { step in
                                        Button {
                                            var next = sections
                                            next.enabled = OrderedVisibilityList.moved(key, by: step, in: sections.enabled)
                                            model.settings.cinemaPreviews.libraries.apply(next, available: keys)
                                        } label: {
                                            if step < 0 { Label("Move Up", systemImage: "chevron.up") }
                                            else { Label("Move Down", systemImage: "chevron.down") }
                                        }
                                        .labelStyle(.iconOnly)
                                        .disabled(!enabled || key == (step < 0 ? sections.enabled.first : sections.enabled.last))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
#endif
