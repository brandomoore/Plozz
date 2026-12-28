#if os(macOS)
import AppKit
import Combine
import CoreModels
import SwiftUI

/// The shell owns the authenticated library, playback routing and protected artwork.
@MainActor
package protocol MacPlayerPanelContent: AnyObject {
    var info: MacPlayerInfo { get }
    var hideSpoilers: Bool { get }
    var chapterArt: ((MediaChapter) -> AnyView?)? { get }
    var previous: (() -> Void)? { get }
    var next: (() -> Void)? { get }
    func load() async
    func shelf(_ tab: PlayerOptionalTab) -> AnyView?
}

package struct MacPlayerInfo {
    package let title: String // l10n:content — playing title
    package let subtitle: String? // l10n:content — episode or song metadata
    let name: String
    let facts: String?
    let overview: String?
    let artwork: AnyView?

    package init(title: String, subtitle: String? = nil, name: String? = nil, facts: String? = nil, // l10n:content — media metadata
                 overview: String? = nil, artwork: AnyView? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.name = name ?? title
        self.facts = facts
        self.overview = overview
        self.artwork = artwork
    }
}

private struct PlayerHeaderLayout: Layout {
    let fullScreen: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 760, height: 42)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let close = subviews[0], title = subviews[1], sound = subviews[2]
        let song = subviews.count > 3 ? subviews[3] : nil
        let left = bounds.minX + (fullScreen ? 10 : 80)
        let start = left + close.sizeThatFits(.unspecified).width + 8
        let end = bounds.maxX - 10
        let ideal = ceil(title.sizeThatFits(.unspecified).width)
        // Cap very long song metadata so it can't squeeze the title out of the window.
        let songWidth = min(ceil(song?.sizeThatFits(.unspecified).width ?? 0), max(0, end - start) / 3)
        let songSpace = song == nil ? 0 : songWidth + 8
        let available = max(0, end - start - 8 - ideal - songSpace)
        let soundSize = sound.sizeThatFits(.init(width: available, height: 36))
        let right = end - soundSize.width - 8
        let width = max(0, min(ideal + songSpace, right - start))
        // Center against the picture until an edge control would overlap the group.
        let x = max(start, min(bounds.midX - width / 2, right - width))
        close.place(at: .init(x: left, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        title.place(at: .init(x: x, y: bounds.midY), anchor: .leading,
                    proposal: .init(width: max(0, width - songSpace), height: 42))
        sound.place(at: .init(x: end, y: bounds.midY), anchor: .trailing, proposal: .init(soundSize))
        song?.place(at: .init(x: x + width, y: bounds.midY), anchor: .trailing,
                    proposal: .init(width: songWidth, height: 42))
    }
}

struct MacPlayerHeader: View {
    let player: MacPlayer
    let interactive: Bool
    let close: () -> Void
    let hover: (Bool) -> Void
    @State private var fullScreen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focus: MacPlayer.Panel?

    var body: some View {
        let info = player.panelContent?.info ?? MacPlayerInfo(title: player.title)
        VStack(spacing: 8) {
            PlayerHeaderLayout(fullScreen: fullScreen) {
                Button(action: close) {
                    Image(systemName: "xmark").font(.headline)
                        .frame(width: 36, height: 36).contentShape(Circle())
                }
                .buttonStyle(MacVideoButtonStyle(.pill))
                .modifier(MacPlayerGlass())
                .accessibilityLabel("Close player").help("Close player")
                .onHover(perform: hover)

                PlayerPill(title: info.title, subtitle: info.subtitle, art: info.artwork, square: false,
                           selected: player.panel == .title) {
                    player.panel = player.panel == .title ? nil : .title
                }
                .accessibilityHint("Show playback details")
                .accessibilityIdentifier("player-title")
                .focused($focus, equals: .title)
                .onHover(perform: hover)

                ViewThatFits(in: .horizontal) {
                    PlayerSound(player: player, compact: false)
                    PlayerSound(player: player, compact: true)
                }
                .background {
                    if interactive && !fullScreen { SoundWindowGuard() }
                }
                .onHover(perform: hover)

                if let song = player.songs.match, player.showsVideoControls {
                    PlayerPill(title: song.title, subtitle: song.artist, art: AnyView(PlayerAlbumCover(url: song.artworkURL)),
                               square: true, selected: player.panel == .song) {
                        player.panel = player.panel == .song ? nil : .song
                    }
                    .accessibilityHint("Show song details")
                    .accessibilityIdentifier("player-song")
                    .focused($focus, equals: .song)
                    .onHover(perform: hover)
                    .anchorPreference(key: SongAnchor.self, value: .bounds) { $0 }
                }
            }
            .overlayPreferenceValue(SongAnchor.self) { anchor in
                if let anchor, player.panel == .song, let song = player.songs.match {
                    GeometryReader { proxy in
                        let center = proxy[anchor].midX
                        let left = max(12, min(center - 155, proxy.size.width - 322))
                        PlayerSongDrawer(player: player, song: song).fixedSize()
                            .offset(x: left, y: 50)
                            .transition(.opacity)
                    }
                }
            }
            if player.panel == .title {
                MacTitleDrawer(player: player, info: info)
                    .padding(.horizontal, 16)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: player.panel)
        .onAppear { fullScreen = player.window?.styleMask.contains(.fullScreen) == true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification))) { notification in
                guard let window = notification.object as? NSWindow, window === player.window else { return }
                fullScreen = window.styleMask.contains(.fullScreen)
            }
        .onChange(of: player.songs.match) {
            if player.panel == .song { player.dismissPanel() }
        }
        .onChange(of: player.panel) { old, new in
            if new == nil, focus != nil { focus = old }
        }
    }
}

private struct SongAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct PlayerPill: View {
    let title: String // l10n:content — media title
    let subtitle: String? // l10n:content — episode or song metadata
    let art: AnyView?
    let square: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let label = [title, subtitle].compactMap { $0 }.joined(separator: " · ")
        Button(action: action) {
            HStack(spacing: 9) {
                if let art {
                    PlayerArtwork(image: art, square: square, height: 30, radius: 8)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: title).font(.body.weight(.semibold))
                    if let subtitle {
                        Text(verbatim: subtitle).font(.subheadline.weight(.medium)).opacity(0.83)
                    }
                }
                .lineLimit(1)
                Image(systemName: selected ? "chevron.up" : "chevron.down")
                    .font(.caption.bold()).opacity(0.86).fixedSize()
            }
            .padding(.leading, art == nil ? 14 : 11).padding(.trailing, 12)
            .frame(height: 42)
            .contentShape(Capsule())
            .background(.primary.opacity(selected ? 0.13 : 0), in: Capsule())
        }
        .buttonStyle(MacVideoButtonStyle(.pill))
        .modifier(MacPlayerGlass())
        .accessibilityLabel(Text(verbatim: label))
        .help(Text(verbatim: label))
    }
}

struct PlayerArtwork: View {
    let image: AnyView
    var square = false
    let height: CGFloat
    let radius: CGFloat

    var body: some View {
        Color.clear
            .frame(width: square ? height : height * 16 / 9, height: height)
            .overlay { image }
            .clipShape(.rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.18), lineWidth: 0.5) }
            .accessibilityHidden(true)
    }
}

package struct MacPlayerVolumeButton: View {
    let player: MacPlayer

    package init(player: MacPlayer) { self.player = player }

    package var body: some View {
        Button("Volume", systemImage: player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill") {
            player.panel = player.panel == .volume ? nil : .volume
        }
        .help("Volume")
        .accessibilityValue(Text(player.volume, format: .percent.precision(.fractionLength(0))))
        .popover(isPresented: Binding(get: { [weak player] in player?.panel == .volume },
                                      set: { [weak player] shown in
            if !shown, player?.panel == .volume { player?.dismissPanel() }
        }), arrowEdge: player.isMusic ? .top : .bottom) {
            MacPlayerVolume(width: 120, player: player).padding()
        }
        .onDisappear { if player.panel == .volume { player.dismissPanel() } }
    }
}

// The Window Server can start a title-bar drag before the slider receives
// mouseDown. Exclude the whole capsule, including the gaps around PiP.
struct SoundWindowGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {}
    static func dismantleNSView(_ view: Region, coordinator: ()) { view.releaseWindow() }

    final class Region: NSView {
        private weak var guardedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            releaseWindow()
            if window != nil, trackingAreas.isEmpty {
                addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                               owner: self, userInfo: nil))
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func mouseEntered(with event: NSEvent) {
            guard let window, window.isMovable else { return }
            guardedWindow = window
            window.isMovable = false
        }

        override func mouseExited(with event: NSEvent) { releaseWindow() }

        func releaseWindow() {
            guardedWindow?.isMovable = true
            guardedWindow = nil
        }
    }
}

private struct PlayerSound: View {
    let player: MacPlayer
    let compact: Bool

    var body: some View {
        let hasPiP = player.pip.active || player.pip.possible
        HStack(spacing: 4) {
            if hasPiP {
                Button(player.pip.active ? "Stop Picture in Picture" : "Picture in Picture",
                       systemImage: player.pip.active ? "pip.exit" : "pip.enter", action: player.pip.toggle)
                    .disabled(player.pip.transitioning)
                    .help(player.pip.active ? "Stop Picture in Picture" : "Picture in Picture")
                Divider().frame(height: 17)
            }
            if compact {
                MacPlayerVolumeButton(player: player)
            } else {
                MacPlayerVolume(width: 120, player: player, leading: hasPiP ? 5 : 10, trailing: 14)
            }
        }
        .buttonStyle(MacVideoButtonStyle()).labelStyle(.iconOnly).font(.headline)
        .padding(.leading, hasPiP || compact ? 5 : 0).padding(.trailing, compact ? 5 : 0)
        .frame(height: 36).fixedSize().modifier(MacPlayerGlass())
    }
}

private struct PlayerAlbumCover: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(.quaternary).overlay { Image(systemName: "music.note") }
        }
    }
}

private struct PlayerSongDrawer: View {
    let player: MacPlayer
    let song: SongMatch

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Music in this scene").font(.headline)
                Spacer()
                DrawerCloseButton(player: player)
            }
            HStack(spacing: 12) {
                PlayerArtwork(image: AnyView(PlayerAlbumCover(url: song.artworkURL)), square: true, height: 72, radius: 10)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: song.title).font(.title2.bold()).lineLimit(2).help(song.title)
                    if let artist = song.artist {
                        Text(verbatim: artist).font(.body).lineLimit(2).help(artist)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MacPlayerMenuButton(title: "Open in a music app", symbol: "arrow.up.forward.square",
                                    identifier: "player-song-services") {
                    ForEach(SongServiceLink.links(for: song)) { link in
                        Link(destination: link.url) {
                            if link.service == .appleMusic { Text("Open in Apple Music") }
                            else { Text(link.service.title) }
                        }
                    }
                }
                .font(.title3.weight(.medium))
            }
        }
        .padding(16).frame(width: 310)
        .modifier(MacPlayerGlass(RoundedRectangle(cornerRadius: 22)))
    }
}
#endif
