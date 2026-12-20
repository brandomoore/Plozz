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
    private(set) var actions: MacCinemaMovieActions?
    @ObservationIgnored private var queue: CinemaPreviewQueue?

    func cancel() {
        queue?.cancel()
        player?.stop()
        clear()
    }

    private func clear() {
        queue = nil
        player = nil
        remaining = 0
        advertised = nil
        actions = nil
    }

    func finished(_ clip: MacPlayer) { send(clip.failed ? .failed : .finished, from: clip) }
    func skip(_ clip: MacPlayer) { send(.skip, from: clip) }
    func playFeature(_ clip: MacPlayer) { send(.feature, from: clip) }
    func failed(_ clip: MacPlayer) { send(.failed, from: clip) }

    private func send(_ command: CinemaPreviewQueue.Command, from clip: MacPlayer) {
        guard player === clip else { return }
        queue?.send(command)
    }

    func run(before item: MediaItem, startPosition: TimeInterval, session: MacSession, volume: Double) async throws {
        try Task.checkCancellation()
        guard let viewer = session.viewer, let root = session.library, let profile = session.activeProfile,
              self.queue == nil else { throw CancellationError() }
        guard !profile.isKids, !OfflineMode.shared.isEnabled,
              let feature = CinemaPreviewQueue.feature(before: item, startPosition: startPosition, settings: viewer.playback.settings,
                                                       primaryAccountID: root.account.id) else { return }
        let queue = CinemaPreviewQueue(log: PlozzLog.playback.error)
        self.queue = queue
        defer { if self.queue === queue { clear() } }
        let accounts = root.customRowAccounts
        let owners = accounts.compactMap { root.source($0.account.id) }
        guard owners.count == accounts.count, owners.contains(where: { $0.account.id == feature.sourceAccountID }) else {
            throw CancellationError()
        }
        let scope = root.discoveryScope
        let isCurrent: @MainActor () -> Bool = { [weak self, weak queue, weak session, weak root, weak viewer] in
            guard let queue, self?.queue === queue, let session, let root, let viewer,
                  session.viewer === viewer, session.library === root, root.viewer === viewer, session.profileID == viewer.profileID,
                  session.player == nil, session.activeProfile?.isKids == false, !session.switchingProfile,
                  !OfflineMode.shared.isEnabled, root.discoveryScope == scope else { return false }
            return session.authorizesLinks(to: root) &&
                owners.allSatisfy { root.source($0.account.id) === $0 && $0.viewer === viewer && $0.authorized }
        }
        let discovery = CinemaPreviewDiscovery(settings: viewer.playback.settings.cinemaPreviews,
            accounts: accounts, profileID: viewer.profileID, isKids: false,
            disabledLibraryKeys: viewer.home.visibility.disabledKeys, defaults: viewer.defaults,
            metadata: session.metadata.details, isCurrent: isCurrent)
        let previews = try await queue.discover(isCurrent: isCurrent) {
            try await discovery.previews(for: feature, startPosition: startPosition)
        }
        var position = CinemaPreviewQueue.Position()
        var durations = CinemaPreviewQueue.durations(for: previews)
        var clipVolume = volume
        while previews.indices.contains(position.index) {
            try queue.checkCurrent(isCurrent)
            let landing = position
            let index = landing.index
            let preview = previews[index]
            guard let owner = owners.first(where: { $0.account.id == preview.clip.sourceAccountID }) else {
                throw CancellationError()
            }
            remaining = previews.count - index
            advertised = preview.isTrailer ? preview.advertised : nil
            var preparationRelease: Task<Void, Never>?
            let command = await queue.waitForCommand(isCurrent: isCurrent, prepare: { [self] in
                let clip = try await makePlayer(preview, owner: owner, session: session, offset: landing.offset,
                                                isCurrent: isCurrent) { preparationRelease = $0 }
                guard queue.awaitingCommand, queue.canContinue(isCurrent) else {
                    clip.stop()
                    throw CancellationError()
                }
                clip.volume = clipVolume
                clip.configurePreview(at: landing, durations: durations) { [weak self, weak clip] target in
                    guard let self, let clip, self.player === clip, isCurrent() else { return }
                    if let target { self.send(.jump(target.index, target.offset, paused: target.paused), from: clip) }
                    else { self.playFeature(clip) }
                }
                player = clip
                if let advertised {
                    clip.episodeTitle = { advertised.title }
                    actions = MacCinemaMovieActions(advertised: advertised, session: session, clip: clip) { [weak self, weak clip] in
                        guard let self, let clip else { return false }
                        return self.player === clip && self.queue?.awaitingCommand == true && isCurrent()
                    }
                }
            }) { [self] in
                guard let player else { return (0, false, false) }
                return (player.previewPosition, true, player.previewIsPaused)
            }
            guard self.queue === queue else { throw CancellationError() }
            if let player {
                clipVolume = player.volume
                durations = player.previewDurations ?? durations
            }
            actions = nil
            let release = player?.stop() ?? preparationRelease
            player = nil
            let drained = await queue.drain { await release?.value }
            guard let next = try queue.next(after: index, preview: preview, command: command, drained: drained,
                                            isCurrent: isCurrent, markWatched: discovery.markWatched) else { return }
            position = next
        }
    }

    private func makePlayer(_ preview: CinemaPreview, owner: MacLibrary, session: MacSession, offset: TimeInterval,
                            isCurrent: @MainActor () -> Bool, onRelease: (Task<Void, Never>) -> Void) async throws -> MacPlayer {
        let clip = preview.clip
        let trailer = preview.isTrailer
        let provider = owner.provider
        var request: PlaybackRequest
        if let streaming = provider as? any StreamingQualityProviding {
            var options = StreamingPlaybackOptions(quality: .original)
            options.isCinemaPreview = true
            options.promotionalAssetID = preview.promotionalAssetID
            options.startPosition = offset
            request = try await streaming.playbackInfo(for: clip.id, mediaSourceID: clip.selectedVersionID,
                                                      forceTranscode: false, streaming: options)
        } else {
            request = try await provider.playbackInfo(for: clip.id, mediaSourceID: clip.selectedVersionID, forceTranscode: false)
        }
        request.startPosition = offset
        request.suppressOrdinaryWatchReporting = true
        request.item.isExtra = true
        request.item.isTrailer = trailer
        request.chapters = []
        let playback = MacPlaybackRequest.video(request)
        var settings = owner.playback.settings
        settings.identifySongs = false
        do {
            try Task.checkCancellation()
            guard isCurrent(), request.item.id == clip.id, !request.item.opensExternalSource, !request.item.isYouTubeTrailer,
                  request.item.sourceAccountID.map({ $0 == owner.account.id }) != false else { throw AppError.accessRestricted }
            let url: URL
            switch request.playbackSource {
            case .networkFile:
                return try session.sharePlayer(for: request, title: clip.title, owner: owner)
            case .authenticatedHTTP(let locator):
                guard locator.accountID == owner.account.id else { throw AppError.accessRestricted }
                url = try await owner.resolver.resolve(locator)
                try Task.checkCancellation()
                guard isCurrent() else { throw CancellationError() }
            case .publicURL(let source): url = source.url
            case nil:
                guard let stream = request.streamURL else { throw AppError.invalidResponse }
                url = stream
            default: throw AppError.invalidResponse
            }
            return try MacPlayer(url: url, title: clip.title, request: playback, provider: provider,
                                 settings: settings, subtitles: owner.subtitles)
        } catch {
            // A cancelled negotiation must still release any late server lease.
            onRelease(Task { await playback.release(on: provider) })
            throw error
        }
    }
}

struct MacCinemaPresentation: View {
    let session: MacSession
    let clip: MacPlayer

    var body: some View {
        let cinema = session.cinema
        MacPlayerView(player: clip, close: {
            if cinema.player === clip { session.cancelPreparation() }
        }, ended: { cinema.finished(clip) })
            .onChange(of: clip.failed, initial: true) { if clip.failed { cinema.failed(clip) } }
            .overlay(alignment: .bottomTrailing) {
                if cinema.player === clip {
                    let visible = clip.previewControlsVisible || cinema.actions?.interacting == true
                    HStack(spacing: 16) {
                        if let actions = cinema.actions {
                            MacCinemaActionBar(actions: actions)
                                .id(ObjectIdentifier(actions))
                        }
                        if cinema.remaining > 1 {
                            Button("Skip", systemImage: "forward.end.fill") { cinema.skip(clip) }
                                .disabled(cinema.actions?.interacting == true)
                        }
                        Button("Skip to Feature", systemImage: "forward.end.alt.fill") { cinema.playFeature(clip) }
                            .disabled(cinema.actions?.interacting == true)
                    }
                    .lineLimit(1)
                    .buttonStyle(MacVideoButtonStyle(.pill))
                    .padding(.horizontal, 16)
                    .frame(minHeight: 40)
                    .modifier(MacPlayerGlass())
                    .onHover { [weak clip] inside in clip?.hoverPreviewActions(inside) }
                    .padding(.trailing, 22).padding(.bottom, 116)
                    .opacity(visible ? 1 : 0)
                    .accessibilityHidden(!visible)
                    .allowsHitTesting(visible)
                }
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
                        Text("My Libraries").tag(CinemaPreviewSettings.Source.plozz)
                        Text("Discover").tag(CinemaPreviewSettings.Source.discover)
                        Text("Mixed").tag(CinemaPreviewSettings.Source.mixed)
                    }
                }
                if (settings.source != .server && settings.source != .discover) || support.hasEpisodeServer {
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
