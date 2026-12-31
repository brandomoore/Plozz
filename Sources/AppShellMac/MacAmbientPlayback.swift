#if os(macOS)
import AppKit
import CoreModels
import EngineTransport
import SharedRendering
import SwiftUI

extension MacSession {
    var ambientBlocked: Bool {
        player != nil || busy || switchingProfile || needsUnlock || needsSetup || choosingServer || importing || failure != nil
    }

    func ambientSource(for item: MediaItem) -> MacLibrary? {
        guard !ambientBlocked, let root = library, root.viewer === viewer, root.profileID == profileID,
              let id = item.sourceAccountID, let source = root.source(id), source.viewer === viewer,
              !item.id.isEmpty, !item.isExtra, !item.isTrailer, !item.opensExternalSource,
              item.locallyValidatedPlayableSource, [.movie, .series, .episode].contains(item.kind),
              !spoilers.shouldHideText(for: item), !spoilers.shouldHideThumbnail(for: item),
              root.discoveryScope.allows(accountID: id, libraryID: item.libraryID) else { return nil }
        return source
    }
}

@MainActor
final class MacAmbientPlayback {
    let trailer = HeroTrailerController()
    let theme = ThemeMusicController()
    private var surface: UUID?
    private var generation = UUID()

    func release(_ id: UUID) {
        guard surface == id else { return }
        surface = nil
        trailer.stop()
    }

    func play(_ item: MediaItem, role: HeroTrailerSurfaceRole, surface id: UUID, in session: MacSession) async {
        guard !Task.isCancelled, let owner = session.ambientSource(for: item) else { return }
        let request = UUID()
        let key = item.stablePresentationID
        @MainActor func allowed() -> Bool {
            guard let root = session.library else { return false }
            let settings = owner.viewer.heroBackground.settings
            return !Task.isCancelled && generation == request && surface == id && !theme.isPreviewing &&
                (role == .home ? settings.homeTrailerPlaybackEnabled : settings.detailTrailerEnabled) &&
                session.ambientSource(for: item) === owner && owner.authorized && session.authorizesLinks(to: root)
        }
        generation = request
        surface = id
        guard allowed() else { release(id); return }
        if trailer.isShowing(key), trailer.isPlaying {
            trailer.claimSurface(role, itemID: key)
            return
        }
        trailer.stop()
        let resolver = owner.shares.map { shares in
            MacShareResolver(base: shares.resolver, accountID: owner.account.id,
                             revision: owner.account.credentialRevision) { [weak session, weak owner] in
                guard let session, let owner, let root = session.library else { return false }
                return session.ambientSource(for: item) === owner && owner.authorized && session.authorizesLinks(to: root)
            }
        }
        guard let source = await FastHeroTrailerResolver.resolve(
            item: item, identitySources: [],
            providerForAccountID: { $0 == owner.account.id && allowed() ? owner.provider : nil },
            authenticatedHTTPResolver: owner.resolver, networkFileResolver: resolver
        ), allowed() else { return }
        let settings = owner.viewer.heroBackground.settings
        let muted = role == .home ? settings.homeTrailerMuted : settings.detailTrailerMuted
        guard trailer.prepare(itemID: key, source: source, muted: muted) else { return }
        trailer.claimSurface(role, itemID: key)
        do {
            guard try await trailer.waitUntilReady(itemID: key) else { return }
            try await Task.sleep(for: .seconds(HeroTrailerTimeline.leadIn))
            guard generation == request else { return }
            guard allowed(), trailer.isClaimed(by: role, itemID: key) else { release(id); return }
            trailer.startPrepared()
        } catch {
            if generation == request { release(id) }
        }
    }
}

struct MacAmbientScope: ViewModifier {
    let session: MacSession
    let library: MacLibrary

    func body(content: Content) -> some View {
        let blocked = session.ambientBlocked || !library.active || session.library !== library
        let authorization = ThemeMusicPlaybackAuthorization(id: blocked ? nil : library.contextID) { account in
            guard !session.ambientBlocked, session.library === library, library.viewer === session.viewer,
                  session.authorizesLinks(to: library),
                  let source = library.source(account), source.authorized else { return nil }
            return source.provider
        }
        content.themeMusicScope(
            controller: session.ambient.theme, trailerController: session.ambient.trailer, model: library.viewer.themeMusic,
            background: library.viewer.heroBackground.settings, isBlocked: blocked,
            authorization: authorization, authenticatedHTTPResolver: library.resolver
        )
        .onChange(of: blocked) { if blocked { session.ambient.trailer.stop() } }
        .onDisappear { session.ambient.trailer.stop() }
    }
}

struct MacHeroAmbient: ViewModifier {
    let item: MediaItem
    let detail: Bool
    let enabled: Bool
    @Environment(MacSession.self) private var session
    @Environment(\.appearsActive) private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var surface = UUID()

    private struct Request: Equatable {
        let item: String
        let source: String
        let role: HeroTrailerSurfaceRole
    }

    func body(content: Content) -> some View {
        let ambient = session.ambient
        let settings = session.viewer?.heroBackground.settings
        let owner = enabled && active ? session.ambientSource(for: item) : nil
        let key = item.stablePresentationID
        let role: HeroTrailerSurfaceRole = detail ? .detail : .home
        let wantsTrailer = detail ? settings?.detailTrailerEnabled : settings?.homeTrailerPlaybackEnabled
        let request = visible && !reduceMotion && wantsTrailer == true && !ambient.theme.isPreviewing && !ambient.theme.isPlaying
            ? owner.map { Request(item: key, source: $0.contextID, role: role) } : nil
        let themeSource = detail && settings?.themeMusicEnabled == true && item.kind != .episode
            ? owner.map { MediaSourceRef(accountID: $0.account.id, itemID: item.id, kind: item.kind) } : nil
        content
            .onScrollVisibilityChange(threshold: 0.5) { visible = $0 }
            .task(id: request) {
                guard !Task.isCancelled else { return }
                guard request != nil else { ambient.release(surface); return }
                await ambient.play(item, role: role, surface: surface, in: session)
            }
            .onDisappear { ambient.release(surface) }
            .themeMusicPlayback(playbackID: themeSource == nil ? nil : key, source: themeSource, isActive: themeSource != nil)
            .environment(\.themeMusicAuthenticatedHTTPResolver, owner?.resolver)
            .toolbar {
                if request != nil, ambient.trailer.showsVideo(on: role, itemID: key) {
                    MacDetailToolbarSpacer()
                    ToolbarItem(placement: .primaryAction) {
                        mute(ambient.trailer.isMuted, theme: false, action: ambient.trailer.toggleMuted)
                    }
                } else if themeSource != nil, ambient.theme.currentPlaybackID == key, ambient.theme.isPlaying {
                    MacDetailToolbarSpacer()
                    ToolbarItem(placement: .primaryAction) {
                        mute(ambient.theme.isMuted, theme: true, action: ambient.theme.toggleMuted)
                    }
                }
            }
    }

    private func mute(_ muted: Bool, theme: Bool, action: @escaping () -> Void) -> some View {
        let label: LocalizedStringKey = theme ? (muted ? "Unmute theme music" : "Mute theme music")
            : (muted ? "Unmute trailer" : "Mute trailer")
        return Button(action: action) { Label(label, systemImage: muted ? "speaker.slash.fill" : "speaker.wave.2.fill") }
            .labelStyle(.iconOnly)
            .help(Text(label)).accessibilityIdentifier(theme ? "theme-music-mute" : "trailer-mute")
    }
}

struct MacTrailerLayer: NSViewRepresentable {
    let surface: NSView

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard surface.superview !== view else { return }
        surface.removeFromSuperview()
        surface.frame = view.bounds
        surface.autoresizingMask = [.width, .height]
        view.addSubview(surface)
    }
}

struct MacAmbientSettings: View {
    let session: MacSession
    @Bindable var background: HeroBackgroundSettingsModel
    @Bindable var theme: ThemeMusicSettingsModel

    var body: some View {
        Form {
            MacSettingsSection(title: "Trailers", systemImage: "film") {
                Picker("Trailers", selection: $background.settings.trailerSources) {
                    ForEach(TrailerSourcePolicy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }.macSetting("trailer-sources")
                if background.settings.showsTrailerVolume {
                    MacAmbientVolumeControl(session: session, audio: .trailer, volume: $background.settings.trailerVolume)
                        .macSetting("trailer-volume")
                }
                if background.settings.trailerSources.allowsServerTrailers {
                    Toggle("Home autoplay", isOn: $background.settings.homeTrailerEnabled).macSetting("hero-trailers")
                    if background.settings.homeTrailerEnabled {
                        Toggle("Start muted", isOn: $background.settings.homeTrailerMuted).macSetting("hero-trailers-muted")
                    }
                }
            }
            if let support = session.cinemaSupport, let viewer = session.viewer {
                MacCinemaSettings(model: viewer.playback, support: support)
            }
            MacSettingsSection(title: "Movie & show details", systemImage: "play.rectangle") {
                Picker("Detail background", selection: Binding(get: { background.settings.effectiveDetailMode },
                                                               set: { background.settings.detailMode = $0 })) {
                    ForEach(background.settings.availableDetailModes, id: \.self) { Text($0.displayName).tag($0) }
                }.macSetting("detail-background")
                if background.settings.detailTrailerEnabled {
                    Toggle("Start muted", isOn: $background.settings.detailTrailerMuted).macSetting("detail-trailer-muted")
                } else if background.settings.themeMusicEnabled {
                    MacAmbientVolumeControl(session: session, audio: .themeMusic, volume: $theme.settings.volume)
                        .macSetting("theme-music-volume")
                }
            }
        }
    }
}

private struct MacAmbientVolumeControl: View {
    let session: MacSession
    let audio: AmbientAudio
    @Binding var volume: AmbientVolume
    @State private var preview: UUID?

    var body: some View {
        let controller = session.ambient.theme
        let playing = preview != nil && controller.previewOwner == preview
        LabeledContent {
            Slider(value: Binding(get: { volume.level }, set: { volume = .init($0) }), in: 0...1, step: 0.01) {
                Text(audio.title)
            }.labelsHidden()
            Text(volume.level, format: .percent).monospacedDigit().frame(width: 48)
        } label: {
            Text(audio.title)
        }
        Button(playing ? "Stop preview" : "Play preview") {
            if playing, let preview { controller.stopPreview(owner: preview); self.preview = nil }
            else { preview = UUID() }
        }
        .accessibilityIdentifier(audio.previewID)
        .accessibilityHint(Text(audio.title))
        .disabled(session.ambientBlocked || controller.isBlocked)
        .task(id: preview) {
            guard !Task.isCancelled, let preview, !session.ambientBlocked else { return }
            session.ambient.trailer.stop()
            await controller.preview(owner: preview, volume: volume, resolve: { nil }, authenticatedHTTPResolver: nil)
        }
        .onChange(of: volume) { _, volume in
            if playing { controller.updateVolume(volume) }
        }
        .onChange(of: controller.previewOwner) { _, owner in
            if let owner, owner != preview { preview = nil }
        }
        .onDisappear { if let preview { controller.stopPreview(owner: preview) } }
        if preview != nil, let failure = controller.failure { Text(failure) }
    }
}
#endif
