#if os(macOS)
import AppKit
import Combine
import CoreModels
import EnginePlozzigenMac
import MetadataKit
import SharedRendering
import SwiftUI

extension MacSession {
    func toggleMusicFullscreen() {
        guard player?.isMusic == true, let window = playbackWindow, window.attachedSheet == nil else { return }
        let opening = musicPanel == nil
        if opening { musicPanel = .artwork }
        if !opening || !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    }
}

struct MacFullMusicPlayer: View {
    let track: MusicTrack
    let panel: MacSession.MusicPanel
    @Environment(MacSession.self) private var session
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fullscreen = false

    var body: some View {
        GeometryReader { geometry in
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
                        MacPlayerVolume(width: 116, player: player)
                            .padding(.horizontal, 14).frame(height: 36).modifier(MacPlayerGlass())
                    }
                }
                .padding(.leading, fullscreen ? 10 : 100).padding(.trailing, 10)
                HStack(spacing: inset) {
                    VStack(spacing: 16) {
                        MacMusicCover(url: track.artworkURL, kind: .track)
                            .frame(width: width, height: width)
                            .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
                            .scaleEffect(session.player?.musicPaused == true ? 0.73 : 1)
                            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: session.player?.musicPaused)
                        if let player = session.player, player.isMusic {
                            MacExpandedTransport(player: player, track: track)
                                .id(ObjectIdentifier(player))
                        } else if session.preparingMusic {
                            Text(verbatim: track.title).font(.title2.bold()).lineLimit(1)
                            ProgressView()
                            Button("Cancel", action: session.cancelPreparation)
                        }
                    }
                    .frame(width: width)
                    if let player = session.player, player.isMusic {
                        Group {
                            switch panel {
                            case .artwork: EmptyView()
                            case .queue: MacMusicQueue(player: player, embedded: true)
                            case .lyrics: MacLyricsPanel(player: player, track: track)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .id(ObjectIdentifier(player))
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
            }
            .padding(.vertical, 10)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .background {
            Color(nsColor: .windowBackgroundColor)
                .overlay {
                    if !opaque {
                        MacArtwork(url: track.artworkURL, maxPixels: 112) { image in
                            image?.resizable().scaledToFill().blur(radius: 72, opaque: true)
                        }
                        .overlay(.black.opacity(0.58))
                    }
                }
                .clipped().ignoresSafeArea().accessibilityHidden(true)
        }
        .environment(\.colorScheme, .dark)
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

private struct MacExpandedTransport: View {
    let player: MacPlayer
    let track: MusicTrack
    @Environment(MacSession.self) private var session

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                MacSongMenu(player: player, track: track, large: true)
                Spacer(minLength: 0)
                Menu("Playback Options", systemImage: "ellipsis") {
                    MacPlayerSkipActions(player: player)
                    Divider()
                    Button("Close Player", systemImage: "xmark") {
                        if session.player === player { session.closePlayer() }
                    }
                }
                .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly)
                .buttonStyle(MacVideoButtonStyle()).font(.title2).help("Playback Options")
            }
            MacPlayerView(player: player, showMusicTimes: true, close: session.closePlayer) {
                if session.player === player { session.advance(by: 1) }
            }
            MacMusicTransport(player: player, inlineModes: true, large: true)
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
        .task(id: retry) {
            state = .loading
            guard let owner = session.library?.source(track.sourceAccountID),
                  let provider = owner.provider as? any MusicProvider else { state = .failed; return }
            @MainActor func current() -> Bool {
                guard !Task.isCancelled, session.player === player, session.musicPanel == .lyrics else { return false }
                guard session.unlockRequest == nil, session.musicLibrariesAvailable,
                      session.library?.source(track.sourceAccountID) === owner, owner.authorized else {
                    state = .failed
                    return false
                }
                return true
            }
            guard current() else { return }
            do {
                let server = try await provider.lyrics(for: track.id)
                guard current() else { return }
                if let server, !server.isEmpty {
                    state = .loaded(server)
                } else if session.allowsLyricsFallback, let artist = track.artistName,
                          !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let result = await LRCLIBLyricsProvider().lyricsWithStatus(
                        title: track.title, artist: artist, album: track.albumTitle, duration: track.duration
                    )
                    guard current() else { return }
                    if let lyrics = result.lyrics, !lyrics.isEmpty { state = .loaded(lyrics) }
                    else { state = result.reachable ? .missing : .failed }
                } else {
                    state = .missing
                }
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
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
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
                        if session.player === player, session.unlockRequest == nil, session.musicLibrariesAvailable {
                            player.seek(start)
                        }
                    } label: {
                        Text(verbatim: line.text).multilineTextAlignment(.leading)
                            .foregroundStyle(.white)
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
