#if os(macOS)
import AppKit
import Combine
import CoreModels
import EnginePlozzigenMac
import FeatureMusicCore
import MetadataKit
import SharedRendering
import SwiftUI

extension MacViewer {
    // MusicLyricsPreference controls online lookups for every profile on this Mac.
    private var lyricsPanelKey: String {
        SettingsKey.scoped("com.plozz.mac.musicLyricsPanel", namespace: namespace)
    }

    var opensMusicWithLyrics: Bool {
        get { defaults.bool(forKey: lyricsPanelKey) }
        set { defaults.set(newValue, forKey: lyricsPanelKey) }
    }
}

extension MacSession {
    func toggleMusicFullscreen() {
        guard player?.isMusic == true, let window = playbackWindow, window.attachedSheet == nil else { return }
        let opening = musicPanel == nil
        if opening { showNowPlaying() }
        if !opening || !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    }
}

@MainActor @Observable
final class MacMusicDockGeometry {
    var bar = CGRect.zero
    var cover = CGRect.zero
    var progress: CGFloat = 0
    var presented: MacSession.MusicPanel?
}

extension EnvironmentValues {
    @Entry var musicDockGeometry: MacMusicDockGeometry?
}

struct MacMusicPresentation: View {
    let dock: MacMusicDockGeometry
    @Environment(MacSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let panel = dock.presented, let track = session.playingTrack {
                MacFullMusicPlayer(track: track, panel: panel,
                                   dock: dock, progress: dock.progress)
                    .allowsHitTesting(session.musicPanel != nil)
                    .accessibilityHidden(session.musicPanel == nil)
                    .onAppear { if session.musicPanel != nil { animate(opening: true) } }
            }
        }
        .onChange(of: session.musicPanel, initial: true) { _, panel in
            if let panel {
                let reversing = dock.presented != nil && dock.progress == 0
                dock.presented = panel
                if reversing { animate(opening: true) }
            } else if dock.presented != nil {
                animate(opening: false)
            }
        }
        .onDisappear {
            dock.presented = nil
            dock.progress = 0
        }
    }

    private func animate(opening: Bool) {
        let animation = opening ? MusicPlayerMorph.expand : MusicPlayerMorph.collapse
        withAnimation(reduceMotion || dock.bar.isEmpty ? nil : animation) {
            dock.progress = opening ? 1 : 0
        } completion: {
            if session.musicPanel == nil && dock.progress == 0 { dock.presented = nil }
        }
    }
}

private struct MacFullMusicPlayer: View, Animatable {
    let track: MusicTrack
    let panel: MacSession.MusicPanel
    let dock: MacMusicDockGeometry
    var progress: CGFloat
    @Environment(MacSession.self) private var session
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fullscreen = false

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let motion = MusicPlayerMorph(progress)
        let origin = dock.cover
        let paused = session.player?.musicPaused == true || session.musicFinished
        let style = (session.musicPlayer?.appearance ?? .default)
            .resolved(palette: palette, gradientEnabled: gradientEnabled)
        GeometryReader { geometry in
            let bounds = geometry.frame(in: .global)
            let dockBar = dock.bar.isEmpty ? bounds : dock.bar
            let opening = session.musicPanel != nil
            let grow = opening ? 0 : motion.receiveGrow
            let slide = (1 - motion.progress) * (dockBar.minY - bounds.minY)
            let surface = CGRect(
                x: motion.interpolate(dockBar.minX - bounds.minX, 0),
                y: motion.interpolate(dockBar.minY - bounds.minY, 0) - grow,
                width: motion.interpolate(dockBar.width, bounds.width),
                height: motion.interpolate(dockBar.height, bounds.height) + grow
            )
            let width = min(geometry.size.width * 0.37, max(180, geometry.size.height - 264), 560)
            let inset = max(28, min(100, geometry.size.width * 0.06))
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        Button("Minimize Player", systemImage: "xmark") { session.musicPanel = nil }
                            .help("Minimize Player").keyboardShortcut(.cancelAction)
                        Button("Toggle Full Screen", systemImage: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                               action: session.toggleMusicFullscreen)
                            .help("Toggle Full Screen").keyboardShortcut("f", modifiers: [])
                            .disabled(session.player == nil)
                    }
                    .buttonStyle(MacVideoButtonStyle()).labelStyle(.iconOnly).font(.title2)
                    .padding(4).modifier(MacPlayerGlass())
                    Spacer()
                    if let player = session.player, player.isMusic {
                        HStack(spacing: 8) {
                            MacMusicOutput(player: player)
                            MacPlayerVolume(width: 116, player: player, trailing: 14)
                        }
                        .padding(.leading, 14).frame(height: 36).modifier(MacPlayerGlass())
                    }
                }
                .padding(.leading, fullscreen ? 10 : 100).padding(.trailing, 10)
                .offset(x: surface.midX - bounds.width / 2, y: slide)
                .opacity(motion.bodyOpacity)
                HStack(spacing: inset) {
                    VStack(spacing: 16) {
                        MacMusicCover(url: track.artworkURL, kind: .track, playerArtwork: true)
                            .id(session.library?.source(track.sourceAccountID)?.artwork.id)
                            .frame(width: width, height: width)
                            .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
                            .visualEffect { cover, proxy in
                                let slot = proxy.frame(in: .global)
                                let start = origin.isEmpty ? slot : origin
                                let t = 1 - motion.progress
                                return cover
                                    .scaleEffect(motion.interpolate(start.width / max(slot.width, 1), paused ? 0.73 : 1))
                                    .offset(x: (start.midX - slot.midX) * t, y: (start.midY - slot.midY) * t)
                            }
                            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: paused)
                            .zIndex(1)
                        MacExpandedTransport(player: session.player, track: track, width: width)
                            .offset(y: slide)
                            .opacity(motion.bodyOpacity)
                    }
                    .frame(width: width)
                    if panel != .artwork, let player = session.player, player.isMusic {
                        ZStack {
                            if panel == .queue {
                                MacMusicQueue(player: player, embedded: true)
                                    .transition(.opacity)
                            } else {
                                MacLyricsPanel(player: player, track: track)
                                    .defaultAppStorage(session.viewer?.defaults ?? .standard)
                                    .compositingGroup()
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .animation(reduceMotion ? nil : MusicPlayerMorph.panelSwap, value: panel)
                        .id(ObjectIdentifier(player))
                        .transition(.identity)
                        .offset(y: slide)
                        .opacity(motion.bodyOpacity)
                    } else if panel != .artwork {
                        Spacer()
                    }
                }
                .padding(.horizontal, inset)
                .frame(maxWidth: 1_600, maxHeight: .infinity)
                .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: panel == .artwork)
                HStack {
                    Spacer()
                    HStack(spacing: 4) {
                        panelButton(.lyrics, title: "Lyrics", symbol: "quote.bubble")
                        panelButton(.queue, title: "Queue", symbol: "list.bullet")
                    }
                    .padding(4).modifier(MacPlayerGlass())
                }
                .padding(.trailing, 10)
                .offset(y: slide)
                .opacity(motion.bodyOpacity)
            }
            .padding(.vertical, 10)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .background {
                MacMusicBackdrop(style: style, track: track, settled: opening && motion.progress == 1)
                    .id(session.library?.source(track.sourceAccountID)?.artwork.id)
                    .opacity(motion.solidBackground)
                    .background { Rectangle().fill(.regularMaterial) }
                    .opacity(opening ? 1 : 1 - motion.miniOpacity)
            }
            .mask(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: motion.interpolate(dockBar.height / 2, 0))
                    .frame(width: surface.width, height: surface.height)
                    .offset(x: surface.minX, y: surface.minY)
            }
        }
        .environment(\.colorScheme, style == .light ? .light : .dark)
        .environment(\.themePalette, style == .light ? .light : style == .pureBlack ? .pureBlack : .dark)
        .tint(.primary)
        .onAppear { fullscreen = session.playbackWindow?.styleMask.contains(.fullScreen) == true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification))) { notification in
                guard let window = notification.object as? NSWindow, window === session.playbackWindow else { return }
                fullscreen = window.styleMask.contains(.fullScreen)
            }
        .onExitCommand { session.musicPanel = nil }
    }

    private func panelButton(_ target: MacSession.MusicPanel, title: LocalizedStringKey, symbol: String) -> some View {
        let selected = panel == target
        return Toggle(title, systemImage: symbol, isOn: Binding(
            get: { panel == target },
            set: { session.musicPanel = $0 ? target : .artwork }
        ))
        .toggleStyle(.button).buttonBorderShape(.circle).controlSize(.large)
        .labelStyle(.iconOnly).imageScale(.large).help(Text(title))
        .opacity(selected || panel == .artwork ? 1 : 0.64)
    }
}

private struct MacMusicBackdrop: View {
    let style: MusicPlayerAppearance
    let track: MusicTrack
    let settled: Bool
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private static let palettes = MacWordmarkSamples<[Color]> { ArtworkColorExtractor.palette(from: $0) }

    var body: some View {
        if style == .artwork {
            // Use the same decoded bitmap as the cover, including during a track change.
            MacArtwork(candidates: track.artworkURL.map { [.remote($0)] } ?? [],
                       maxPixels: 560, retainWhileLoading: true) { image, _, _ in
                let sample = Self.palettes.sample(for: image)
                LiquidArtworkBackground(
                    palette: sample?.value ?? MusicBackdropPalette.fallbackColors(seed: track.albumID ?? track.id),
                    animate: settled && phase == .active && !lowPower && !opaque,
                    paletteCrossfade: reduceMotion ? 0 : 0.22
                )
                // Keep white lyrics readable even when the cover is almost entirely white.
                .overlay(.black.opacity(0.38))
                .task(id: sample.map(ObjectIdentifier.init)) { await sample?.resolve() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .accessibilityHidden(true)
        } else {
            style.neutralBackground
        }
    }
}

private struct MacExpandedTransport: View {
    let player: MacPlayer?
    let track: MusicTrack
    let width: CGFloat
    @Environment(MacSession.self) private var session

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                MacSongMenu(player: player, track: track, large: true)
                Spacer(minLength: 0)
                if let player {
                    Menu("Playback options", systemImage: "ellipsis") {
                        MacSongActions(player: player)
                        Divider()
                        Button("Close player", systemImage: "xmark") {
                            if session.player === player { session.closePlayer() }
                        }
                    }
                    .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly)
                    .buttonStyle(MacVideoButtonStyle()).font(.title2).help("Playback options")
                } else {
                    Button("Cancel", action: session.cancelPreparation)
                }
            }
            if session.musicFinished {
                ProgressView(value: 1).accessibilityLabel("Playback complete")
            } else if let player {
                MacMusicTimeline(player: player, fullPlayer: true).id(ObjectIdentifier(player))
            } else {
                ProgressView().controlSize(.small).frame(height: 35)
            }
            MacMusicTransport(player: player, inlineModes: true, expandedWidth: width)
        }
    }
}

private struct MacLyricsPanel: View {
    let player: MacPlayer
    let track: MusicTrack
    @Environment(MacSession.self) private var session
    private enum State {
        case loading, loaded(Lyrics), missing, failed
    }
    @State private var state = State.loading
    @State private var retry = 0
    @AppStorage(MusicLyricsPreference.storageKey) private var allowsOnlineLyrics = MusicLyricsPreference.defaultEnabled

    var body: some View {
        Group {
            switch state {
            case .loading: ProgressView("Searching for lyrics…")
            case .loaded(let lyrics): MacLyricLines(player: player, lyrics: lyrics)
            case .missing: ContentUnavailableView("No lyrics found", systemImage: "quote.bubble")
            case .failed:
                ContentUnavailableView {
                    Label("Couldn’t load lyrics.", systemImage: "quote.bubble")
                } actions: {
                    Button("Retry") { retry += 1 }
                }
            }
        }
        .onChange(of: allowsOnlineLyrics) { _, _ in retry += 1 }
        .task(id: session.musicPanel == .lyrics ? retry : nil) {
            // The closing animation can reverse before this view unmounts.
            guard session.musicPanel == .lyrics else { return }
            state = .loading
            guard let owner = session.library?.source(track.sourceAccountID),
                  let provider = owner.provider as? any MusicProvider else { state = .failed; return }
            @MainActor func current() -> Bool {
                guard !Task.isCancelled, session.player === player, session.musicPanel == .lyrics else { return false }
                guard !session.switchingProfile, session.viewer === owner.viewer, session.musicLibrariesAvailable,
                      session.library?.source(track.sourceAccountID) === owner, owner.authorized else {
                    state = .failed
                    return false
                }
                return true
            }
            guard current() else { return }
            do {
                let result = try await MusicLyricsLookup.resolve(
                    track: track, policy: .serverFirst, isCurrent: current, allowsFallback: { session.allowsLyricsFallback },
                    server: { try await provider.lyrics(for: track.id) }
                ) { artist, allowTitleOnlyFallback in
                    await LRCLIBLyricsProvider().lyricsWithStatus(
                        title: track.title, artist: artist, album: track.albumTitle, duration: track.duration,
                        allowTitleOnlyFallback: allowTitleOnlyFallback
                    )
                }
                guard current() else { return }
                state = result.lyrics.map(State.loaded) ?? .missing
            } catch {
                guard current() else { return }
                state = .failed
            }
        }
    }
}

private struct MacLyricLines: View {
    let player: MacPlayer
    let lyrics: Lyrics
    @Environment(MacSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @State private var active: Int?
    @State private var hovered: Int?
    @FocusState private var focused: Int?
    private static let anchor = UnitPoint(x: 0.5, y: 0.38)

    var body: some View {
        let synced = lyrics.isSynced
        let soften = synced && !opaque && contrast == .standard
        GeometryReader { geometry in
            let size = min(46, max(25, geometry.size.width * 0.064))
            ScrollViewReader { proxy in
                ScrollView {
                    lines(size: size, soften: soften)
                        .padding(.top, synced ? geometry.size.height * Self.anchor.y : 20)
                        .padding(.bottom, synced ? geometry.size.height * (1 - Self.anchor.y) : 20)
                }
                .scrollIndicators(.hidden)
                .mask {
                    if soften {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0), .init(color: .black, location: 0.13),
                            .init(color: .black, location: 0.84), .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    } else {
                        Rectangle()
                    }
                }
                .onReceive(player.activeLyricLine(in: lyrics)) { index in
                    guard synced, index != active else { return }
                    withAnimation(reduceMotion ? nil : LyricLineAppearance.advance) {
                        active = index
                        proxy.scrollTo(index ?? 0, anchor: Self.anchor)
                    }
                }
                .onChange(of: geometry.size) {
                    if let active { proxy.scrollTo(active, anchor: Self.anchor) }
                }
            }
        }
    }

    private func lines(size: CGFloat, soften: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: size * 0.85) {
            ForEach(lyrics.lines.indices, id: \.self) { index in
                let line = lyrics.lines[index]
                let appearance = LyricLineAppearance(index: index, active: active)
                let highlighted = hovered == index || focused == index || index == active
                let adjacent = active.map { abs(index - $0) == 1 } == true
                let dimmed = adjacent ? 0.62 : appearance.opacity
                if let start = line.start, start.isFinite, start >= 0, !line.text.isEmpty {
                    Button {
                        session.seekMusic(to: start, for: player)
                    } label: {
                        Text(verbatim: line.text).multilineTextAlignment(.leading)
                            .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                            .fixedSize(horizontal: false, vertical: true)
                            .scaleEffect(highlighted || reduceMotion ? 1 : appearance.scale, anchor: .leading)
                            .blur(radius: soften && !highlighted ? appearance.blur : 0)
                            .opacity(highlighted ? 1 : soften ? dimmed : 0.8)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .focused($focused, equals: index)
                    .onHover { inside in
                        if inside { hovered = index }
                        else if hovered == index { hovered = nil }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered == index)
                    .accessibilityAddTraits(index == active ? .isSelected : [])
                } else {
                    Text(verbatim: line.text.isEmpty ? " " : line.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let source = lyrics.source {
                Text(verbatim: source.displayName).font(.callout).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: size, weight: .bold))
        .lineSpacing(size * 0.1)
        .padding(.horizontal, 8)
    }
}
#endif
