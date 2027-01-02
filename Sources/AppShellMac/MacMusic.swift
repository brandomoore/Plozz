#if os(macOS)
import class AVFoundation.AVPlayer
import class AVKit.AVRoutePickerView
import CoreModels
import CoreNetworking
import CoreImage
import EnginePlozzigenMac
import FeatureMusicCore
import ImageIO
import SharedRendering
import ShareRuntimeCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor enum MusicLayout {
    static let trackNumberWidth: CGFloat = 28
    static let sectionSpacing: CGFloat = 24
    static let gridSpacing: CGFloat = 18
    static let rowInset: CGFloat = 8
    static let rowSpacing: CGFloat = 12
    static let captionSpacing: CGFloat = 4
    static let thumbnail: CGFloat = 36
    static let playerCover: CGFloat = 40
    static let playerWidth: CGFloat = 700
    static let playerHeight: CGFloat = 54
    static let miniCover: CGFloat = 34
    static let utilityGap: CGFloat = 9
    static let playerMargin: CGFloat = 16
    nonisolated static let inlineModesWidth: CGFloat = 560
}

struct MacMusicCover: View {
    let url: URL?
    let kind: MusicItemKind
    var compact = false
    var playerArtwork = false
    private var symbol: String {
        switch kind {
        case .artist: "music.mic"
        case .album: "opticaldisc"
        case .playlist: "music.note.list"
        default: "music.note"
        }
    }

    var body: some View {
        Rectangle()
            .fill(.quaternary)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                MacArtwork(url: url, maxPixels: compact ? 112 : 560, fadeIn: !playerArtwork,
                           retainWhileLoading: playerArtwork) { image, unavailable in
                    if let image {
                        image.resizable().scaledToFill()
                    } else if unavailable {
                        Image(systemName: symbol).font(compact ? .headline : .largeTitle).foregroundStyle(.secondary)
                    } else { MediaArtworkSkeleton() }
                }
            }
            .clipShape(.rect(cornerRadius: kind == .artist ? DesktopMediaRailLayout.posterMaximum
                             : compact ? CardGeometry.contentRadius : CardGeometry.radius))
            .accessibilityHidden(true)
    }
}

private struct MacMusicSource: View {
    let accountID: String
    @Environment(MacSession.self) private var session

    var body: some View {
        if let library = session.library, !library.additional.isEmpty, let owner = library.source(accountID) {
            Text(verbatim: owner.sourceLabel)
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

@MainActor @Observable
final class MacMusicSkipState {
    private(set) var direction = MusicSkipDirection.forward
    private(set) var generation = 0

    func record(_ travel: MusicSkipDirection) {
        direction = travel
        generation &+= 1
    }
}

struct MacMusicDock: View {
    @Environment(MacSession.self) private var session
    @Environment(\.musicDockGeometry) private var dock

    var body: some View {
        if session.musicLibrariesAvailable, session.unlockRequest == nil,
           session.player?.isMusic == true || session.preparingMusic {
            MacMiniPlayer(player: session.player)
                .id(session.library?.source(session.queue[session.queueIndex].sourceAccountID)?.artwork.id)
                .modifier(MacDockFade(progress: dock?.progress ?? 0, opening: session.musicPanel != nil))
                .allowsHitTesting(session.musicPanel == nil)
        } else if let suspended = session.musicReturn {
            MacMusicReturnBar(suspended: suspended)
        } else {
            Color.clear.frame(height: 0)
        }
    }
}

@Animatable
private struct MacDockFade: ViewModifier {
    var progress: CGFloat
    let opening: Bool

    func body(content: Content) -> some View {
        content.opacity(opening ? 0 : MusicPlayerMorph(progress).miniOpacity)
    }
}

private struct MacMusicBar: ViewModifier {
    @Environment(\.themePalette) private var palette
    @Environment(\.musicDockGeometry) private var dock

    func body(content: Content) -> some View {
        content
            .tint(palette.accent)
            .padding(.horizontal, MusicLayout.rowSpacing)
            .frame(maxWidth: MusicLayout.playerWidth, minHeight: MusicLayout.playerHeight)
            .modifier(MacPlayerGlass())
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dock?.bar = $0 }
            .padding([.horizontal, .bottom], MusicLayout.playerMargin)
    }
}

struct MacSongLabel: View {
    let title: String // l10n:content — song name
    let subtitle: String? // l10n:content — artist and album
    var failed = false
    var large = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line(title).font(large ? .title2.bold() : .headline)
            if failed {
                Label { Text(MusicCopy.playbackFailed) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .labelStyle(.titleAndIcon).font(.subheadline)
            } else if let subtitle {
                line(subtitle).font(large ? .title3 : .subheadline).opacity(0.85)
            }
        }
        .lineLimit(1)
        .help([title, subtitle].compactMap { $0 }.joined(separator: " · "))
    }

    private func line(_ text: String) -> some View {
        ZStack(alignment: .leading) {
            Text(verbatim: text).id(text)
                .transition(.asymmetric(insertion: .offset(x: 16).combined(with: .opacity),
                                        removal: .offset(x: -16).combined(with: .opacity)))
        }
        .animation(reduceMotion ? nil : MusicPlayerMorph.songChange, value: text)
        .clipped()
    }
}

struct MacMusicRoute: Hashable {
    enum Target: Hashable {
        case album(MusicAlbum)
        case artist(MusicArtist)
        case playlist(MusicPlaylist)
    }

    let accountID: String
    let sectionID: String
    let target: Target

    @MainActor func scope(in session: MacSession) -> MacMusicScope? {
        guard let library = session.library, let owner = library.source(accountID),
              let provider = owner.provider as? any MusicProvider,
              let section = library.visibleLibraries(of: owner).first(where: { $0.id == sectionID && $0.isMusic })
        else { return nil }
        let scope = MacMusicScope(owner: owner, provider: provider, section: section)
        return scope.isCurrent(in: session) ? scope : nil
    }
}

struct MacLinkedMusicPage: View {
    let route: MacMusicRoute
    @Environment(MacSession.self) private var session

    var body: some View {
        if let scope = route.scope(in: session) {
            switch route.target {
            case .album(let album):
                MacAlbum(scope: scope, id: album.id, title: album.title, artworkURL: album.artworkURL,
                         duration: album.totalDuration, artist: album.artistName, year: album.year)
            case .artist(let artist):
                MacMusicPage(scope: scope, artist: artist)
            case .playlist(let playlist):
                MacAlbum(scope: scope, id: playlist.id, title: playlist.title, artworkURL: playlist.artworkURL,
                         duration: playlist.totalDuration, isPlaylist: true)
            }
        } else {
            ContentUnavailableView("Library unavailable", systemImage: "externaldrive.badge.xmark")
        }
    }
}

struct MacSongMenu: View {
    let player: MacPlayer?
    let track: MusicTrack?
    var large = false
    @Environment(MacSession.self) private var session

    var body: some View {
        let label = MacSongLabel(title: track?.title ?? player?.title ?? "", subtitle: track?.subtitle,
                                 failed: player?.failed == true, large: large)
        if let track, let account = track.sourceAccountID, let section = session.playingMusicSectionID,
           MusicTrackLinks.available(for: track) {
            Menu {
                MacSongLinks(player: player, track: track, account: account, section: section)
            } label: {
                label.contentShape(.rect)
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
            .disabled(player == nil || !session.canQueueMusic(from: account))
            .pointerStyle(.link)
        } else {
            label.allowsHitTesting(large)
        }
    }
}

private struct MacSongLinks: View {
    let player: MacPlayer?
    let track: MusicTrack
    let account: String
    let section: String
    @Environment(MacSession.self) private var session

    var body: some View {
        MusicTrackLinks(track: track) { link in
            let target: MacMusicRoute.Target = switch link {
            case .album(let album): .album(album)
            case .artist(let artist): .artist(artist)
            }
            let route = MacMusicRoute(accountID: account, sectionID: section, target: target)
            guard let player, session.player === player, session.playingMusicSectionID == section,
                  session.canQueueMusic(from: account), route.scope(in: session) != nil else { return }
            session.musicPanel = nil
            session.musicNavigation = route
        }
    }
}

struct MacSongActions: View {
    let player: MacPlayer
    @Environment(MacSession.self) private var session

    var body: some View {
        if let track = session.playingTrack, let account = track.sourceAccountID,
           let section = session.playingMusicSectionID, session.canQueueMusic(from: account) {
            MacSongLinks(player: player, track: track, account: account, section: section)
        }
        if let model = session.musicPlayer {
            Menu("Appearance", systemImage: "paintpalette") {
                MacMenuChoices(MusicPlayerAppearance.pickerOrder, selection: Binding(
                    get: { model.appearance },
                    set: { choice in
                        guard session.player === player, session.musicPlayer === model, !session.switchingProfile else { return }
                        model.appearance = choice
                    }
                )) { Text($0.displayName) }
            }
        }
        Button("Clear Up Next", systemImage: "text.badge.minus") {
            session.editQueue(.clearUpNext, for: player)
        }
        .disabled(session.queueIndex + 1 >= session.queue.count)
    }
}

struct MacMusicReturnBar: View {
    let suspended: MacSession.MusicReturn
    @Environment(MacSession.self) private var session

    var body: some View {
        if session.musicReturn?.id == suspended.id {
            let track = session.queue[session.queueIndex]
            HStack(spacing: MusicLayout.rowInset) {
                MacMusicCover(url: track.artworkURL, kind: .track, compact: true)
                    .frame(width: MusicLayout.playerCover, height: MusicLayout.playerCover)
                MacSongLabel(title: track.title, subtitle: track.subtitle)
                Spacer(minLength: 0)
                if session.queueShuffled {
                    Image(systemName: "shuffle").accessibilityLabel("Shuffle on").help("Shuffle on")
                }
                Text(verbatim: "\(session.queueIndex + 1) / \(session.queue.count)")
                    .accessibilityLabel("\(session.queueIndex + 1) of \(session.queue.count)")
                    .opacity(0.85)
                Text(Duration.seconds(suspended.position), format: .time(pattern: .minuteSecond))
                    .monospacedDigit()
                Button("Resume Music", systemImage: "play.fill") { session.resumeMusic(suspended.id) }
                    .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
                    .fixedSize()
                Menu("Playback options", systemImage: "ellipsis") {
                    Button("Close player") { session.discardMusic(suspended.id) }
                }
                .menuStyle(.button).menuIndicator(.hidden).labelStyle(.iconOnly)
                .buttonStyle(MacVideoButtonStyle()).help("Playback options")
            }
            .padding(.leading, MusicLayout.rowInset)
            .modifier(MacMusicBar())
        }
    }
}

private struct MusicModeIcon: View {
    let symbol: String
    let diameter: CGFloat?
    let isOn: Bool

    var body: some View {
        let large = diameter != nil
        Image(systemName: symbol)
            .resizable()
            .fontWeight(isOn ? .bold : .medium)
            .frame(width: large ? 19 : 13, height: large ? 15 : 11)
            .opacity(isOn ? 1 : 0.58)
            .frame(width: diameter ?? 26, height: diameter ?? 28)
    }
}

struct MacMusicTransport: View {
    let player: MacPlayer?
    let inlineModes: Bool
    var expandedWidth: CGFloat?
    private var large: Bool { expandedWidth != nil }
    @Environment(MacSession.self) private var session

    private var skipPitch: CGFloat { min(87, max(38, (expandedWidth ?? 0) * 0.1875)) }
    private var diameter: CGFloat? {
        guard let expandedWidth else { return nil }
        let outerPitch = max(35, expandedWidth / 2 - 15 - skipPitch)
        return 2 * (min(48, skipPitch, outerPitch) / 2).rounded(.down)
    }

    private func style(_ control: MacVideoButtonStyle.DockControl) -> MacVideoButtonStyle {
        MacVideoButtonStyle(diameter.map { .circle($0) } ?? .musicDock(control))
    }

    var body: some View {
        HStack(spacing: 0) {
            if inlineModes {
                Toggle(isOn: session.shuffleBinding(for: player)) {
                    MusicModeIcon(symbol: "shuffle", diameter: diameter, isOn: session.queueShuffled)
                }
                .toggleStyle(.button)
                .buttonStyle(style(.mode))
                .frame(width: large ? 30 : nil, height: large ? 36 : nil)
                .accessibilityLabel("Shuffle").help("Shuffle")
                .disabled(session.queue.count < 2 && !session.queueShuffled)
            }
            if large { Spacer(minLength: 0) }
            transport
                .frame(maxWidth: large ? 2 * skipPitch + 40 : nil)
                .layoutPriority(1)
            if large { Spacer(minLength: 0) }
            if inlineModes {
                Button {
                    if let player, session.player === player { session.repeatMode = session.repeatMode.next }
                } label: {
                    MusicModeIcon(symbol: session.repeatMode.symbol, diameter: diameter, isOn: session.repeatMode != .off)
                }
                .buttonStyle(style(.mode))
                .frame(width: large ? 30 : nil, height: large ? 36 : nil)
                .accessibilityLabel("Repeat")
                .accessibilityValue(Text(session.repeatMode.title))
                .help(Text(session.repeatMode.title))
            }
        }
        .labelStyle(.iconOnly)
        .disabled(player == nil)
    }

    private var transport: some View {
        let playing = player?.playing ?? true
        return HStack(spacing: 0) {
            Button {
                if session.player === player { session.advance(.previous) }
            } label: {
                skipIcon(.backward)
            }
            .buttonStyle(style(.previous))
            .frame(width: large ? 40 : nil, height: large ? 36 : nil)
            .accessibilityLabel("Previous").help("Previous")
            .disabled(session.musicStep(.previous) == nil)
            .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
            if large { Spacer(minLength: 0) }
            Button { if let player { session.toggleMusic(player) } } label: {
                MusicPlayPauseGlyph(playing: playing,
                                    play: Image(systemName: "play.fill").resizable().scaledToFit(),
                                    pause: Image(systemName: "pause.fill").resizable().scaledToFit())
                    .frame(height: large ? 23 : 18)
                    .frame(width: diameter ?? 36, height: diameter ?? 36)
            }
            .buttonStyle(style(.playPause))
            .frame(width: 36, height: 36)
            .accessibilityLabel(playing ? "Pause" : "Play").help(playing ? "Pause" : "Play")
            .keyboardShortcut(large ? KeyboardShortcut(.space, modifiers: []) : nil)
            if large { Spacer(minLength: 0) }
            Button {
                if session.player === player { session.advance(.next) }
            } label: {
                skipIcon(.forward)
            }
            .buttonStyle(style(.next))
            .frame(width: large ? 40 : nil, height: large ? 36 : nil)
            .accessibilityLabel("Next").help("Next")
            .disabled(session.musicStep(.next) == nil)
            .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
        }
    }

    private func skipIcon(_ travel: MusicSkipDirection) -> some View {
        let width: CGFloat = large ? 30 : 21
        let symbol = Image(systemName: "forward.fill").resizable().scaledToFit().frame(width: width, height: width)
        let state = session.musicSkip
        return MusicSkipGlyph(size: width, travel: travel, direction: state.direction, generation: state.generation,
                              arrow: symbol.mask(alignment: .leading) { Rectangle().frame(width: width / 2) },
                              stop: symbol.mask(alignment: .trailing) { Rectangle().frame(width: width / 2) },
                              shape: .doubleArrow)
            .environment(\.layoutDirection, .leftToRight)
            .frame(width: diameter ?? 29, height: diameter ?? 36)
    }
}

struct MacMusicOutput: View {
    let player: MacPlayer
    @State private var showingHelp = false

    var body: some View {
        Group {
            switch player.musicOutput {
            case .native(let native):
                MusicRoutePicker(player: native)
                    .help(Text(verbatim: "AirPlay"))
            case .system:
                Button { showingHelp = true } label: {
                    Label { Text(verbatim: "AirPlay") } icon: { Image(systemName: "airplayaudio") }
                }
                    .buttonStyle(MacVideoButtonStyle()).labelStyle(.iconOnly)
                    .help(Text(verbatim: "AirPlay"))
                    .popover(isPresented: $showingHelp) {
                        Text("Choose an AirPlay speaker in Control Center > Sound.")
                            .frame(width: 220).padding()
                    }
            case nil:
                Color.clear.accessibilityHidden(true)
            }
        }
        .frame(width: 28, height: 28)
    }
}

private struct MusicRoutePicker: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(.labelColor, for: .normal)
        return picker
    }

    func updateNSView(_ picker: AVRoutePickerView, context: Context) {
        picker.setAccessibilityLabel("AirPlay")
        if picker.player !== player { picker.player = player }
    }

    static func dismantleNSView(_ picker: AVRoutePickerView, coordinator: ()) {
        picker.player = nil
    }
}

struct MacMiniPlayer: View {
    let player: MacPlayer?
    @Environment(MacSession.self) private var session
    @State private var inlineModes = false

    var body: some View {
        let track = session.playingTrack
        HStack(spacing: MusicLayout.rowInset) {
            MacMusicTransport(player: player, inlineModes: inlineModes).fixedSize()
            MacNowPlaying(player: player, track: track) { options }
            HStack(spacing: inlineModes ? MusicLayout.utilityGap : MusicLayout.captionSpacing) {
                if inlineModes { lyricsButton.help("Lyrics").disabled(player == nil) }
                MacMusicQueueButton(player: player)
                if let player {
                    MacMusicOutput(player: player)
                    MacPlayerVolumeButton(player: player).imageScale(.large)
                } else {
                    Color.clear.frame(width: 28, height: 28).accessibilityHidden(true)
                    ProgressView().controlSize(.small).frame(width: 28, height: 28)
                }
            }
            .padding(.leading, inlineModes ? 6 : 0)
            .fixedSize()
        }
        .font(.title2.weight(.medium))
        .labelStyle(.iconOnly)
        .buttonStyle(MacVideoButtonStyle())
        .modifier(MacMusicBar())
        .onGeometryChange(for: Bool.self) { $0.size.width >= MusicLayout.inlineModesWidth } action: { inlineModes = $0 }
    }

    private var options: some View {
        @Bindable var session = session
        return Menu {
            if let player {
                Button("Now Playing", systemImage: "arrow.up.left.and.arrow.down.right") {
                    if session.player === player { session.showNowPlaying() }
                }
                if !inlineModes {
                    lyricsButton
                    MacShuffleToggle(player: player)
                    Menu("Repeat", systemImage: session.repeatMode.symbol) {
                        Picker("Repeat", selection: $session.repeatMode) {
                            ForEach(MusicRepeatMode.allCases, id: \.self) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }.pickerStyle(.inline).labelsHidden()
                    }
                    Divider()
                }
                MacSongActions(player: player)
                Divider()
                Button("Close player") {
                    if session.player === player { session.closePlayer() }
                }
            } else {
                Button("Cancel") {
                    if session.player == nil && session.preparingMusic { session.cancelPreparation() }
                }
            }
        } label: {
            Label("Playback options", systemImage: "ellipsis").labelStyle(.iconOnly)
        }
        // macOS Sequoia propagates the dock's icon-only label style to menu items.
        .labelStyle(.titleAndIcon)
        .menuStyle(.button).menuIndicator(.hidden).help("Playback options")
    }

    private var lyricsButton: some View {
        Button("Lyrics", systemImage: "quote.bubble") {
            if session.player === player { session.musicPanel = .lyrics }
        }
    }
}

private struct MacNowPlaying<Options: View>: View {
    let player: MacPlayer?
    let track: MusicTrack?
    @ViewBuilder let options: () -> Options
    @Environment(MacSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var overCover = false
    @Environment(\.musicDockGeometry) private var dock

    var body: some View {
        let expanded = player?.musicTimelineExpanded == true
        HStack(spacing: MusicLayout.rowInset) {
            Button {
                if session.player === player { session.showNowPlaying() }
            } label: {
                MacMusicCover(url: track?.artworkURL, kind: .track, compact: true, playerArtwork: true)
                    .frame(width: MusicLayout.miniCover, height: MusicLayout.miniCover)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { dock?.cover = $0 }
                    .overlay {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.title3.bold()).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.black.opacity(0.45), in: .rect(cornerRadius: CardGeometry.contentRadius))
                            .opacity(overCover && !expanded ? 1 : 0)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: overCover)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .onHover { overCover = $0 }
                    .opacity(dock?.presented == nil ? 1 : 0)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Now Playing").help("Now Playing")
            MacSongMenu(player: player, track: track)
            Spacer(minLength: 0)
            options()
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: MusicLayout.playerHeight, alignment: .leading)
        .blur(radius: expanded ? MusicLayout.captionSpacing : 0)
        .opacity(expanded ? 0.1 : 1)
        .allowsHitTesting(!expanded)
        .background(alignment: .bottom) {
            if session.musicFinished {
                Capsule().fill(.primary.opacity(0.45)).frame(height: 2).padding(.bottom, 5)
            } else if let player {
                MacPlayerView(player: player, close: session.closePlayer, ended: {
                    session.finished(player)
                })
                .id(ObjectIdentifier(player))
            } else {
                Capsule().fill(.primary.opacity(0.18)).frame(height: 2).padding(.bottom, 5)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: expanded ? 0.14 : 0.34), value: expanded)
    }
}

private extension MacSession {
    func shuffleBinding(for player: MacPlayer?) -> Binding<Bool> {
        Binding(
            get: { self.queueShuffled },
            set: { enabled in
                if let player, enabled != self.queueShuffled { self.editQueue(.shuffle, for: player) }
            }
        )
    }
}

private struct MacShuffleToggle: View {
    let player: MacPlayer
    @Environment(MacSession.self) private var session

    var body: some View {
        Toggle("Shuffle", systemImage: session.queueShuffled ? "checkmark" : "shuffle",
               isOn: session.shuffleBinding(for: player))
            .disabled(session.queue.count < 2 && !session.queueShuffled)
    }
}

private struct MacMusicQueueButton: View {
    let player: MacPlayer?
    @Environment(MacSession.self) private var session
    @State private var showingQueue = false

    var body: some View {
        let available = session.queue.indices.contains(session.queueIndex)
        Button("Queue", systemImage: "list.bullet") { showingQueue.toggle() }
            .help("Queue")
            .keyboardShortcut("u", modifiers: [.command, .option])
            .disabled(player == nil || !available || session.busy)
            .accessibilityValue(Text("\(session.queueIndex + 1) of \(session.queue.count)"), isEnabled: available)
            .popover(isPresented: $showingQueue, arrowEdge: .top) {
                if let player { MacMusicQueue(player: player).environment(session) }
            }
            .onChange(of: session.player.map(ObjectIdentifier.init)) { showingQueue = false }
    }
}

struct MacMusicQueue: View {
    let player: MacPlayer
    var embedded = false
    @Environment(MacSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Int?

    var body: some View {
        let order = session.musicOrder
        let current = session.queueIndex
        VStack(spacing: 0) {
            if session.player === player, session.unlockRequest == nil, session.musicLibrariesAvailable,
               order.tracks.indices.contains(current) {
                HStack {
                    Text("Queue").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(verbatim: "\(current + 1) / \(order.tracks.count)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("\(current + 1) of \(order.tracks.count)")
                    Spacer()
                    if !embedded {
                        MacShuffleToggle(player: player)
                            .toggleStyle(.button).buttonBorderShape(.capsule)
                            .keyboardShortcut("s", modifiers: [.command, .shift])
                        Button("Close", systemImage: "xmark") { dismiss() }
                            .labelStyle(.iconOnly).buttonBorderShape(.circle).keyboardShortcut(.cancelAction)
                            .help("Close")
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            if current > 0 {
                                heading("History", clear: "Clear History", edit: .clearHistory, currentID: order.occurrences[current])
                                rows(order, indices: 0..<current, current: current)
                            }
                            Text("Now Playing").font(.headline).accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, 8).padding(.top, 8)
                            row(order, index: current, current: current)
                            if current + 1 < order.tracks.count {
                                heading("Up Next", clear: "Clear Up Next", edit: .clearUpNext, currentID: order.occurrences[current])
                                rows(order, indices: (current + 1)..<order.tracks.count, current: current)
                            }
                        }
                        .padding(10)
                    }
                    .onChange(of: order.isShuffled, initial: true) { _, _ in
                        let id = order.occurrences[current]
                        proxy.scrollTo(id, anchor: .center)
                        if !embedded { focused = id }
                    }
                    .onChange(of: focused) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                        guard let focused, let index = session.queueOccurrences.firstIndex(of: focused),
                              press.modifiers.isDisjoint(with: [.command, .control, .shift]) else { return .ignored }
                        let delta = press.key == .upArrow ? -1 : 1
                        if press.modifiers.contains(.option) {
                            session.editQueue(.move(focused, by: delta), for: player)
                        } else if session.queueOccurrences.indices.contains(index + delta) {
                            self.focused = session.queueOccurrences[index + delta]
                        }
                        return .handled
                    }
                }
            }
        }
        .frame(width: embedded ? nil : 390, height: embedded ? nil : min(390, 118 + CGFloat(order.tracks.count) * 48
            + (current > 0 ? 38 : 0) + (current + 1 < order.tracks.count ? 38 : 0)))
        .background(embedded ? Color.clear : Color(nsColor: .windowBackgroundColor))
        .tint(.primary)
        .onExitCommand { if embedded { session.musicPanel = nil } else { dismiss() } }
    }

    private func heading(_ title: LocalizedStringKey, clear: LocalizedStringKey,
                         edit: MacSession.MusicQueueEdit, currentID: Int) -> some View {
        HStack {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Spacer()
            Button(clear) {
                session.editQueue(edit, for: player)
                focused = currentID
            }
            .buttonStyle(.borderless).foregroundStyle(.primary).font(.callout)
        }
        .padding(.horizontal, 8).padding(.top, 8)
    }

    private func rows(_ order: MusicQueueOrder, indices: Range<Int>, current: Int) -> some View {
        ForEach(Array(zip(indices, order.occurrences[indices])), id: \.1) { index, _ in
            row(order, index: index, current: current)
        }
    }

    private func row(_ order: MusicQueueOrder, index: Int, current: Int) -> some View {
        let id = order.occurrences[index]
        let song = order.tracks[index]
        let playing = index == current
        func select() {
            guard !playing || session.musicFinished else { return }
            if !embedded { dismiss() }
            session.editQueue(.play(id), for: player)
        }
        func move(_ delta: Int) {
            session.editQueue(.move(id, by: delta), for: player)
            focused = id
        }
        return HStack(spacing: 6) {
            if index > current {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.secondary).frame(width: 24)
                    .contentShape(.rect)
                    .draggable(MacMusicQueueDrag(revision: session.musicQueueRevision, occurrence: id))
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
            }
            Button(action: select) {
                HStack(spacing: 10) {
                    if playing {
                        Image(systemName: "waveform").frame(width: 24).accessibilityHidden(true)
                    } else if index < current {
                        Text(index + 1, format: .number).monospacedDigit().foregroundStyle(.secondary).frame(width: 24)
                    }
                    MacMusicCover(url: song.artworkURL, kind: .track, compact: true).frame(width: 34, height: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: song.title).fontWeight(playing ? .semibold : .regular)
                        if let subtitle = song.subtitle {
                            Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focusable(true, interactions: .edit)
            .focused($focused, equals: id)
            .focusEffectDisabled()
            .accessibilityLabel(Text(verbatim: song.title))
            .accessibilityValue("\(index + 1) of \(order.tracks.count)")
            .accessibilityAddTraits(playing ? .isSelected : [])
            .help([song.title, song.subtitle].compactMap { $0 }.joined(separator: " · "))
            .onKeyPress(keys: [.return, .space], phases: .down) { _ in
                select()
                return .handled
            }
            if index > current {
                Button("Move Up", systemImage: "chevron.up") { move(-1) }
                    .disabled(index == current + 1).help("Move Up").accessibilityHint(Text(verbatim: song.title))
                Button("Move Down", systemImage: "chevron.down") { move(1) }
                    .disabled(index == order.tracks.count - 1).help("Move Down").accessibilityHint(Text(verbatim: song.title))
            }
        }
        .labelStyle(.iconOnly).buttonBorderShape(.circle)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(playing ? Color.primary.opacity(0.09) : .clear, in: .rect(cornerRadius: 10))
        .overlay {
            if focused == id {
                RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.7), lineWidth: 2)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .dropDestination(for: MacMusicQueueDrag.self) { items, _ in
            guard items.count == 1, let drag = items.first,
                  session.moveMusic(drag, to: id, for: player) else { return false }
            focused = drag.occurrence
            return true
        }
        .id(id)
    }
}

struct MacMusicQueueDrag: Codable, Transferable {
    let revision: UUID
    let occurrence: Int

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(for: Self.self, contentType: .json).visibility(.ownProcess)
    }
}

extension MacSession {
    @discardableResult
    func moveMusic(_ drag: MacMusicQueueDrag, to target: Int, for current: MacPlayer) -> Bool {
        guard drag.revision == musicQueueRevision,
              let source = queueOccurrences.firstIndex(of: drag.occurrence),
              let destination = queueOccurrences.firstIndex(of: target),
              source > queueIndex, destination > queueIndex, source != destination else { return false }
        editQueue(.move(drag.occurrence, by: destination - source), for: current)
        return queueOccurrences[destination] == drag.occurrence
    }
}

struct MacMusic: View {
    let provider: any MusicProvider
    let accountID: String
    let section: MediaLibrary
    @Environment(MacSession.self) private var session

    private var scope: MacMusicScope? {
        guard let owner = session.library?.source(accountID) else { return nil }
        return MacMusicScope(owner: owner, provider: provider, section: section)
    }

    var body: some View {
        if let scope, scope.isCurrent(in: session) {
            MacMusicLibrary(scope: scope)
                .id(ObjectIdentifier(scope.owner))
                .id(section.id)
        } else {
            ContentUnavailableView("Library unavailable", systemImage: "externaldrive.badge.xmark")
        }
    }
}

private struct MacMusicLibrary: View {
    let scope: MacMusicScope
    @State private var kind: MusicItemKind?
    @State private var query = ""

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        Group {
            if term.isEmpty {
                if let kind {
                    MacMusicPage(scope: scope, selection: $kind).id(kind)
                } else {
                    MacMusicHome(scope: scope, selection: $kind)
                }
            } else {
                MacMusicPage(scope: scope, term: term)
            }
        }
        .searchable(text: $query, placement: .toolbar, prompt: "Search music")
    }
}

private struct MacMusicHeader: View {
    let scope: MacMusicScope
    var selection: Binding<MusicItemKind?>?
    @Environment(MacSession.self) private var session

    var body: some View {
        let source = session.library?.additional.isEmpty == false ? Text(verbatim: scope.owner.sourceLabel) : nil
        MacPageHeader(scope.section.displayName, subtitle: source) {
            if let selection {
                Picker("Browse", selection: selection) {
                    Text("Home").tag(nil as MusicItemKind?)
                    Text("Albums").tag(MusicItemKind.album)
                    Text("Artists").tag(MusicItemKind.artist)
                    Text(MusicCopy.songs).tag(MusicItemKind.track)
                    Text("Playlists").tag(MusicItemKind.playlist)
                }
                .labelsHidden().pickerStyle(.segmented)
                .frame(maxWidth: DesktopMediaRailLayout.landscapeMaximum)
            }
        }
    }
}

private struct MacMusicHome: View {
    let scope: MacMusicScope
    @Binding var selection: MusicItemKind?
    @Environment(MacSession.self) private var session
    @State private var model: MusicLandingViewModel
    @State private var retry = 0
    @State private var lastReport: Int
    private let sections: [MusicLandingSection]

    init(scope: MacMusicScope, selection: Binding<MusicItemKind?>) {
        self.scope = scope
        _selection = selection
        _lastReport = State(initialValue: scope.owner.musicHistoryRevision)
        let viewer = scope.owner.viewer
        sections = MusicLandingLayoutStore(defaults: viewer.defaults, namespace: viewer.namespace).load().visibleSections
        _model = State(initialValue: scope.owner.musicLanding(for: scope.section))
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                MacMusicHeader(scope: scope, selection: $selection)
                switch model.state {
                case .idle, .loading:
                    ForEach(sections.filter { $0 != .browse }, id: \.self) { section in
                        MacCardRail(title: Text(section.title), customTitle: nil,
                                    loadingCard: .init(layout: .music(artist: section == .artists))) { _ in EmptyView() }
                    }
                    .accessibilityHidden(true).allowsHitTesting(false)
                case .empty:
                    ContentUnavailableView("No music found", systemImage: "music.note")
                case .failed(let error):
                    VStack {
                        Text(error.userMessage)
                        Button("Retry") { retry += 1 }
                    }.frame(maxWidth: .infinity)
                case .loaded(let content):
                    if scope.isCurrent(in: session) {
                        ForEach(sections, id: \.self) { section in
                            rail(section, content: content)
                        }
                    }
                }
            }
            .padding(.vertical, MacPageLayout.verticalInset)
        }
        .task(id: retry) {
            guard scope.isCurrent(in: session) else { return }
            lastReport = scope.owner.musicHistoryRevision
            await model.load()
        }
        .task(id: scope.owner.musicHistoryRevision) {
            guard scope.owner.musicHistoryRevision != lastReport else { return }
            guard scope.isCurrent(in: session) else { return }
            lastReport = scope.owner.musicHistoryRevision
            await model.refreshAfterPlay()
        }
    }

    @ViewBuilder private func rail(_ section: MusicLandingSection, content: MusicLandingViewModel.Content) -> some View {
        switch section {
        case .recentlyPlayed where !content.recentlyPlayed.isEmpty:
            MacCardRail(title: Text(section.title), customTitle: nil) { width in
                ForEach(content.recentlyPlayed) { item in
                    switch item {
                    case .album(let album): albumLink(album, width: width)
                    case .playlist(let playlist): playlistLink(playlist, width: width)
                    case .track(let song):
                        Button {
                            scope.play([song], startingAt: 0, in: session)
                        } label: {
                            VStack(alignment: .leading, spacing: MusicLayout.rowInset) {
                                MacMusicCover(url: song.artworkURL, kind: .track)
                                VStack(alignment: .leading, spacing: MusicLayout.captionSpacing) {
                                    Text(verbatim: song.title).font(.headline)
                                    if let subtitle = song.subtitle {
                                        Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .lineLimit(1).frame(width: width, alignment: .leading).contentShape(.rect)
                        }
                        .buttonStyle(.plain).help("Play").accessibilityHint("Play")
                        .contextMenu {
                            if let player = session.player, session.canQueueMusic(from: scope.accountID) {
                                MacQueueActions(scope: scope, tracks: [song], player: player)
                            }
                        }
                    }
                }
            }
        case .albums where !content.albums.isEmpty:
            MacCardRail(title: Text(section.title), customTitle: nil) { width in
                ForEach(content.albums) { album in albumLink(album, width: width) }
            }
        case .playlists where !content.playlists.isEmpty:
            MacCardRail(title: Text(section.title), customTitle: nil) { width in
                ForEach(content.playlists) { playlist in playlistLink(playlist, width: width) }
            }
        case .artists where !content.artists.isEmpty:
            MacCardRail(title: Text(section.title), customTitle: nil) { width in
                ForEach(content.artists) { artist in
                    MacMusicLink(scope: scope, target: .artist(artist), compact: false).frame(width: width)
                }
            }
        default: EmptyView()
        }
    }

    private func albumLink(_ album: MusicAlbum, width: CGFloat) -> some View {
        MacMusicLink(scope: scope, target: .album(album), compact: false, subtitle: album.artistName)
            .frame(width: width)
    }

    private func playlistLink(_ playlist: MusicPlaylist, width: CGFloat) -> some View {
        MacMusicLink(scope: scope, target: .playlist(playlist), compact: false).frame(width: width)
    }
}

private struct MacMusicPage: View {
    let scope: MacMusicScope
    var selection: Binding<MusicItemKind?>?
    var artist: MusicArtist?
    var term = ""
    @Environment(MacSession.self) private var session
    @State private var catalog = MacMusicCatalog()
    @State private var searchPass = 0

    var body: some View {
        let kind = selection?.wrappedValue ?? .album
        let items = catalog.results(matching: term)
        let searching = !term.isEmpty
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MacPageLayout.spacing) {
                if let artist {
                    HStack(spacing: MusicLayout.gridSpacing) {
                        MacMusicCover(url: artist.artworkURL, kind: .artist).frame(width: 104, height: 104)
                        VStack(alignment: .leading, spacing: MusicLayout.captionSpacing) {
                            MacPageHeading(title: Text(verbatim: artist.name))
                            if !artist.genres.isEmpty {
                                Text(verbatim: GenreDisplayFormatter.displayNames(for: artist.genres).joined(separator: " · "))
                                    .foregroundStyle(.secondary).lineLimit(2)
                            }
                            MacMusicSource(accountID: scope.accountID)
                        }
                    }
                    .padding(.horizontal, MacPageLayout.inset)
                } else {
                    MacMusicHeader(scope: scope, selection: selection)
                }
                if !items.artists.isEmpty {
                    MacMusicGroup(title: "Artists", compact: searching) {
                        ForEach(items.artists) { artist in
                            MacMusicLink(scope: scope, target: .artist(artist), compact: searching)
                        }
                    }
                }
                if artist != nil || !items.albums.isEmpty {
                    MacMusicGroup(title: "Albums", compact: searching, showsGridHeading: artist != nil) {
                        ForEach(items.albums) { album in
                            MacMusicLink(scope: scope, target: .album(album), compact: searching,
                                         subtitle: [artist == nil ? album.artistName : nil, album.year.map(String.init)]
                                            .compactMap { $0 }.joined(separator: " · "))
                        }
                    }
                }
                if !items.playlists.isEmpty {
                    MacMusicGroup(title: "Playlists", compact: searching) {
                        ForEach(items.playlists) { playlist in
                            MacMusicLink(scope: scope, target: .playlist(playlist), compact: searching)
                        }
                    }
                }
                if !items.tracks.isEmpty {
                    LazyVStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
                        if searching {
                            HStack(spacing: MusicLayout.rowSpacing) {
                                Text(MusicCopy.songs).macRailHeading()
                                Spacer()
                                MacMusicPlayButtons(scope: scope, tracks: items.tracks)
                            }
                        }
                        MacMusicTracks(scope: scope, tracks: items.tracks, showArtwork: true)
                    }
                    .padding(.horizontal, MacPageLayout.inset)
                }
                if searching && catalog.loading {
                    ProgressView("Searching music…").frame(maxWidth: .infinity)
                } else if let failure = catalog.failure {
                    Text(failure).padding(.horizontal, MacPageLayout.inset)
                    Button("Retry", systemImage: "arrow.clockwise") {
                        catalog.resume()
                        searchPass += 1
                    }.keyboardShortcut("r").padding(.horizontal, MacPageLayout.inset)
                } else if searching && catalog.hasUnsearchedPages {
                    HStack(spacing: MusicLayout.rowSpacing) {
                        if items.count == 0 { Text("No matches yet").foregroundStyle(.secondary) }
                        Button("Continue Searching", systemImage: "magnifyingglass") {
                            catalog.resume()
                            searchPass += 1
                        }.buttonBorderShape(.capsule)
                    }
                    .padding(.horizontal, MacPageLayout.inset)
                } else if !searching && catalog.hasMore(kind) {
                    ProgressView("Loading music…").frame(maxWidth: .infinity)
                        .task(id: catalog.offset(kind)) {
                            await catalog.loadPage(kind, scope: scope, session: session, container: artist?.id ?? "")
                        }
                } else if items.count == 0 {
                    if searching { ContentUnavailableView.search(text: term) }
                    else { ContentUnavailableView("No music found", systemImage: "music.note") }
                }
            }.padding(.vertical, MacPageLayout.verticalInset)
        }
        .id(term)
        .task(id: searchPass) {
            if searching { await catalog.search(scope: scope, session: session) }
        }
    }
}

private struct MacMusicGroup<Content: View>: View {
    let title: LocalizedStringKey
    let compact: Bool
    var showsGridHeading = false
    @ViewBuilder let content: () -> Content
    @Environment(\.macCardScale) private var scale

    var body: some View {
        LazyVStack(alignment: .leading, spacing: DesktopMediaRailLayout.headingSpacing) {
            if compact || showsGridHeading { Text(title).macRailHeading() }
            if compact {
                content()
            } else {
                let size = GridItem.Size.adaptive(minimum: 145 * scale, maximum: DesktopMediaRailLayout.posterMaximum * scale)
                LazyVGrid(columns: [GridItem(size, spacing: MusicLayout.gridSpacing * scale)],
                          alignment: .leading, spacing: MusicLayout.sectionSpacing * scale) {
                    content()
                }
            }
        }
        .padding(.horizontal, MacPageLayout.inset)
    }
}

private struct MacMusicLink: View {
    let route: MacMusicRoute
    let title: String // l10n:content — provider music item name
    let kind: MusicItemKind
    let url: URL?
    let compact: Bool
    var count: Int?
    var subtitle: String? // l10n:content — artist and year
    @State private var hovered = false

    init(scope: MacMusicScope, target: MacMusicRoute.Target, compact: Bool, subtitle: String? = nil) { // l10n:content — album artist and year
        route = MacMusicRoute(accountID: scope.accountID, sectionID: scope.section.id, target: target)
        self.compact = compact
        self.subtitle = subtitle
        switch target {
        case .artist(let artist):
            (title, kind, url, count) = (artist.name, .artist, artist.artworkURL, artist.albumCount)
        case .album(let album):
            (title, kind, url) = (album.title, .album, album.artworkURL)
        case .playlist(let playlist):
            (title, kind, url, count) = (playlist.title, .playlist, playlist.artworkURL, playlist.trackCount)
        }
    }

    var body: some View {
        NavigationLink(value: route) {
            let alignment: HorizontalAlignment = kind == .artist && !compact ? .center : .leading
            let layout = compact ? AnyLayout(HStackLayout(spacing: MusicLayout.rowSpacing))
                : AnyLayout(VStackLayout(alignment: alignment, spacing: MusicLayout.rowInset))
            layout {
                MacMusicCover(url: url, kind: kind, compact: compact)
                    .frame(width: compact ? MusicLayout.thumbnail : nil, height: compact ? MusicLayout.thumbnail : nil)
                VStack(alignment: alignment, spacing: MusicLayout.captionSpacing) {
                    Text(verbatim: title).font(.headline).underline(hovered)
                    if let count {
                        Group {
                            if kind == .artist { Text("^[\(count) album](inflect: true)") }
                            else { Text(MusicCopy.songCount(count)) }
                        }.font(.subheadline).foregroundStyle(.secondary)
                    } else if let subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                if compact {
                    Spacer()
                    Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                }
            }
            .lineLimit(1)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovered = $0 }
        .help([title, subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
        .accessibilityHint(kind == .artist ? Text("Show albums") : Text("Show songs"))
    }
}

private struct MacAlbum: View {
    let scope: MacMusicScope
    let id: String
    let title: String // l10n:content — album or playlist name
    let artworkURL: URL?
    let duration: TimeInterval?
    var isPlaylist = false
    var artist: String?
    var year: Int?
    @Environment(MacSession.self) private var session
    @State private var tracks: [MusicTrack]?
    @State private var failure: LocalizedStringResource?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MusicLayout.sectionSpacing) {
                HStack(spacing: MusicLayout.sectionSpacing) {
                    MacMusicCover(url: artworkURL, kind: isPlaylist ? .playlist : .album)
                        .containerRelativeFrame(.horizontal) { width, _ in
                            min(DesktopMediaRailLayout.posterMaximum, width * 0.28)
                        }
                        .shadow(color: .black.opacity(0.16), radius: MusicLayout.rowInset, y: MusicLayout.captionSpacing)
                    VStack(alignment: .leading, spacing: MusicLayout.rowInset) {
                        MacPageHeading(title: Text(verbatim: title))
                        if let artist { Text(verbatim: artist).font(.title3) }
                        HStack(spacing: MusicLayout.rowInset) {
                            if isPlaylist { Text("Playlist") }
                            if let year { Text(verbatim: String(year)) }
                            if let tracks { Text(MusicCopy.songCount(tracks.count)) }
                            if let duration, duration.isFinite, duration > 0 {
                                Text(Duration.seconds(duration), format: .units(allowed: [.hours, .minutes], width: .abbreviated))
                            }
                        }.font(.subheadline).foregroundStyle(.secondary)
                        MacMusicSource(accountID: scope.accountID)
                        MacMusicPlayButtons(scope: scope, tracks: tracks ?? [])
                            .padding(.top, MusicLayout.rowInset)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if let tracks {
                    if tracks.isEmpty { ContentUnavailableView("No songs", systemImage: "music.note") }
                    else { MacMusicTracks(scope: scope, tracks: tracks, showArtwork: isPlaylist, albumArtist: artist) }
                } else if let failure {
                    Text(failure)
                    Button("Retry", systemImage: "arrow.clockwise") { self.failure = nil }.keyboardShortcut("r")
                } else {
                    ProgressView("Loading songs…").frame(maxWidth: .infinity).task(id: id) { await loadTracks() }
                }
            }
            .padding(.horizontal, MacPageLayout.inset)
            .padding(.vertical, MacPageLayout.verticalInset)
            .frame(maxWidth: .infinity)
        }
    }

    private func loadTracks() async {
        do {
            tracks = try await scope.tracks(in: id, playlist: isPlaylist, session: session)
        } catch {
            if !Task.isCancelled { failure = (error as? AppError)?.userMessage ?? "Couldn’t load songs." }
        }
    }
}

private struct MacMusicPlayButtons: View {
    let scope: MacMusicScope
    let tracks: [MusicTrack]
    @Environment(MacSession.self) private var session

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: MusicLayout.rowSpacing) {
                play
                secondaryActions(compact: false)
            }
            HStack(spacing: MusicLayout.rowSpacing) {
                play
                secondaryActions(compact: true)
            }
            VStack(alignment: .leading, spacing: MusicLayout.rowSpacing) {
                play
                secondaryActions(compact: true)
            }
        }
        .environment(\.macHeroControlSize, MacHeroButtonMetrics.controlSize)
        .disabled(tracks.isEmpty)
    }

    private var play: some View {
        Button {
            scope.play(tracks, startingAt: 0, in: session)
        } label: {
            Label("Play", systemImage: "play.fill").padding(.horizontal, 6)
        }
        .modifier(MacHeroButton(.play))
        .fixedSize()
    }

    private func secondaryActions(compact: Bool) -> some View {
        HStack(spacing: MusicLayout.rowSpacing) {
            Button {
                scope.play(tracks, startingAt: 0, shuffled: true, in: session)
            } label: {
                let label = Label("Shuffle", systemImage: "shuffle")
                if compact { label.labelStyle(.iconOnly) }
                else { label.padding(.horizontal, 6) }
            }
            .modifier(MacHeroButton(compact ? .icon : .secondary))
            .help("Shuffle")
            if let player = session.player, session.canQueueMusic(from: scope.accountID) {
                Menu("Queue", systemImage: "ellipsis") {
                    MacQueueActions(scope: scope, tracks: tracks, player: player)
                }
                .labelStyle(.iconOnly).menuIndicator(.hidden)
                .modifier(MacHeroButton(.menu)).fixedSize().help("Queue")
            }
        }
    }
}

private struct MacQueueActions: View {
    let scope: MacMusicScope
    let tracks: [MusicTrack]
    let player: MacPlayer
    @Environment(MacSession.self) private var session

    var body: some View {
        Button("Play Next", systemImage: "text.insert") {
            session.enqueue(tracks, at: .next, from: scope, for: player)
        }
        Button("Add to Queue", systemImage: "text.append") {
            session.enqueue(tracks, at: .last, from: scope, for: player)
        }
    }
}

private struct MacMusicTracks: View {
    let scope: MacMusicScope
    let tracks: [MusicTrack]
    let showArtwork: Bool
    var albumArtist: String?
    @Environment(MacSession.self) private var session

    var body: some View {
        let current = session.player?.isMusic == true && session.queue.indices.contains(session.queueIndex)
            ? session.queue[session.queueIndex] : nil
        LazyVStack(spacing: 0) {
            Divider()
            ForEach(tracks.indices, id: \.self) { index in
                let track = tracks[index]
                MacMusicTrackRow(scope: scope, track: track, index: index, showArtwork: showArtwork,
                                 subtitle: showArtwork ? track.subtitle : track.artistName == albumArtist ? nil : track.artistName,
                                 isCurrent: current?.isSameQueueEntry(as: track) == true) {
                    scope.play(tracks, startingAt: index, in: session)
                } playOnly: {
                    session.playTracks([track], startingAt: 0, from: scope, replaceCurrent: true)
                }
                .accessibilityValue(Text("\(index + 1) of \(tracks.count)"), isEnabled: track.playlistEntryID != nil)
            }
        }
    }
}

private struct MacMusicTrackRow: View {
    let scope: MacMusicScope
    let track: MusicTrack
    let index: Int
    let showArtwork: Bool
    let subtitle: String? // l10n:content — artist and album
    let isCurrent: Bool
    let play: () -> Void
    let playOnly: () -> Void
    @Environment(MacSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false

    var body: some View {
        Button(action: play) {
            HStack(spacing: MusicLayout.rowSpacing) {
                ZStack {
                    if isCurrent { Image(systemName: "waveform") }
                    else if hovered { Image(systemName: "play.fill") }
                    else {
                        Text((showArtwork ? nil : track.trackNumber) ?? index + 1, format: .number)
                            .monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                .frame(width: MusicLayout.trackNumberWidth)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
                .accessibilityHidden(true)
                if showArtwork {
                    MacMusicCover(url: track.artworkURL, kind: .track, compact: true)
                        .frame(width: MusicLayout.thumbnail, height: MusicLayout.thumbnail)
                }
                VStack(alignment: .leading, spacing: MusicLayout.captionSpacing) {
                    Text(verbatim: track.title).fontWeight(isCurrent ? .bold : .medium).underline(hovered)
                    if let subtitle { Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let duration = track.duration, duration.isFinite, duration > 0 {
                    Text(Duration.seconds(duration), format: .time(pattern: .minuteSecond))
                        .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
            }
            .padding(MusicLayout.rowInset)
            .frame(minHeight: MusicLayout.thumbnail)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .onKeyPress(.return, phases: .down) { press in
            if press.modifiers == .option { playOnly() }
            else if press.modifiers.isEmpty { play() }
            else { return .ignored }
            return .handled
        }
        .help([track.title, subtitle].compactMap { $0 }.joined(separator: " · "))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityHint("Play from this song")
        .contextMenu {
            Button("Play from Here", systemImage: "play.fill", action: play)
            Button("Play Only This Song", systemImage: "music.note", action: playOnly)
            if let player = session.player, session.canQueueMusic(from: scope.accountID) {
                Divider()
                MacQueueActions(scope: scope, tracks: [track], player: player)
            }
        }
        .accessibilityAction(named: "Play Only This Song", playOnly)
        .overlay(alignment: .bottom) { Divider().allowsHitTesting(false) }
    }
}

@MainActor
final class MacArtworkCache {
    let refreshed = RefreshedArtwork()
    let id = UUID()
    let memory: MacArtworkMemory
    private let images: MacArtworkMemory.Partition
    private let fallbackChoices = NSCache<NSArray, NSNumber>()
    private let slots = ConcurrencyLimiter(limit: 6)
    private let collageSlots = ConcurrencyLimiter(limit: 2)
    private var emptyCovers: [String: ContinuousClock.Instant] = [:]
    private let client: URLSession
    private struct Transfer {
        let task: Task<CGImage, Error>
        var readers: Set<UUID>
    }
    private var transfers: [String: Transfer] = [:]
    private var retired = false
    #if DEBUG
    private(set) var decodes = 0
    private(set) var hits = 0
    private(set) var joins = 0
    #endif

    init(memory: MacArtworkMemory? = nil) {
        self.memory = memory ?? MacArtworkMemory()
        images = MacArtworkMemory.Partition(self.memory)
        fallbackChoices.countLimit = 256
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        client = URLSession(configuration: configuration)
    }

    func invalidate() {
        retired = true
        for transfer in transfers.values { transfer.task.cancel() }
        transfers.removeAll()
        emptyCovers.removeAll()
        client.invalidateAndCancel()
        images.removeAllObjects()
        fallbackChoices.removeAllObjects()
    }

    private func sharePrefix(_ accountID: String, _ revision: CredentialRevision) -> String {
        "share:\(revision.rawValue.uuidString):\(accountID.utf8.count):\(accountID):"
    }

    func purgeShare(accountID: String, revision: CredentialRevision) {
        let prefix = sharePrefix(accountID, revision)
        for key in transfers.keys where key.hasPrefix(prefix) {
            transfers.removeValue(forKey: key)?.task.cancel()
        }
        emptyCovers = emptyCovers.filter { !$0.key.hasPrefix(prefix) }
        images.removeAllObjects(withPrefix: prefix)
    }

    private func cacheKey(_ reference: ArtworkReference, maxPixels: Int, blurred: Bool) -> String {
        let variant = blurred ? "spoiler" : String(maxPixels)
        switch reference {
        case .remote(let url): return "\(variant):\(url.absoluteString)"
        case .networkFile(let file):
            return sharePrefix(file.accountID, file.credentialRevision) + "\(variant):\(reference.privacySafeIdentity)"
        }
    }

    func cached(_ url: URL, maxPixels: Int, blurred: Bool = false) -> Image? {
        cachedBitmap(url, maxPixels: maxPixels, blurred: blurred).map { Image(decorative: $0, scale: 1) }
    }

    func cachedBitmap(_ url: URL, maxPixels: Int, blurred: Bool) -> CGImage? {
        cachedBitmap(.remote(url), maxPixels: maxPixels, blurred: blurred)
    }

    func cachedBitmap(_ reference: ArtworkReference, maxPixels: Int, blurred: Bool) -> CGImage? {
        let key = cacheKey(reference, maxPixels: maxPixels, blurred: blurred)
        guard !retired, let image = images.object(forKey: key as NSString) else { return nil }
        #if DEBUG
        hits += 1
        #endif
        return image
    }

    func preferred(in references: [ArtworkReference], maxPixels: Int, blurred: Bool) -> ArtworkReference? {
        guard references.count > 1, let index = fallbackChoices.object(forKey: references as NSArray)?.intValue,
              references.indices.contains(index),
              images.object(forKey: cacheKey(references[index], maxPixels: maxPixels, blurred: blurred) as NSString) != nil,
              let first = references.first,
              images.object(forKey: cacheKey(first, maxPixels: maxPixels, blurred: blurred) as NSString) == nil else {
            return references.first
        }
        return references[index]
    }

    func rememberFallback(_ reference: ArtworkReference, in references: [ArtworkReference]) {
        // Retry higher-priority network shares before reusing a remote fallback cached
        // during an outage.
        guard let index = references.firstIndex(of: reference),
              !references[..<index].contains(where: { if case .networkFile = $0 { true } else { false } }) else { return }
        fallbackChoices.setObject(NSNumber(value: index), forKey: references as NSArray)
    }

    func image(url: URL, maxPixels: Int, library: MacLibrary, blurred: Bool = false) async throws -> CGImage {
        try await image(reference: .remote(url), maxPixels: maxPixels, library: library, blurred: blurred)
    }

    func image(reference: ArtworkReference, maxPixels: Int, library: MacLibrary, blurred: Bool = false) async throws -> CGImage {
        let key = cacheKey(reference, maxPixels: maxPixels, blurred: blurred)
        switch reference {
        case .remote(let url):
            return try await image(key: key, library: library) {
                try await self.load(url, maxPixels: maxPixels, library: library, blurred: blurred)
            }
        case .networkFile(let file):
            try Task.checkCancellation()
            guard !retired, library.active else { throw CancellationError() }
            guard let owner = library.shares?.artwork.owner(for: file, in: library) else { throw AppError.accessRestricted }
            let bitmap = try await image(key: key, library: library) {
                let loader = try library.shareArtworkLoader(for: file)
                await loader.prepareArtwork(file)
                let bitmap = try await self.slots.runUnlessCancelled {
                    try await Self.load(file, with: loader, maxPixels: maxPixels, blurred: blurred)
                }
                try Task.checkCancellation()
                guard library.shares?.artwork.owner(for: file, in: library) === owner else {
                    throw AppError.accessRestricted
                }
                return bitmap
            }
            guard library.shares?.artwork.owner(for: file, in: library) === owner else { throw AppError.accessRestricted }
            return bitmap
        }
    }

    @concurrent private static func load(_ file: NetworkArtworkReference, with loader: MediaShareArtworkLoader,
                                         maxPixels: Int, blurred: Bool) async throws -> CGImage {
        do {
            let data = try await loader.loadArtwork(file, maximumBytes: ArtworkNetworkFileService.maximumBytes)
            try Task.checkCancellation()
            if let failure = ArtworkNetworkFileService.stillImageFailure(data) {
                throw ArtworkNetworkFileLoadError(failure)
            }
            do { return try await decode(data, maxPixels: maxPixels, blurred: blurred) }
            catch AppError.invalidResponse { throw ArtworkNetworkFileLoadError(.malformed) }
        } catch let error as ArtworkNetworkFileLoadError {
            try Task.checkCancellation()
            await loader.reportArtworkFailure(error.failure, for: file)
            throw error
        }
    }

    private func image(key: String, library: MacLibrary,
                       load: @escaping @MainActor () async throws -> CGImage) async throws -> CGImage {
        try Task.checkCancellation()
        guard !retired, library.active, library.artwork === self else { throw CancellationError() }
        if let image = images.object(forKey: key as NSString) { return image }
        let reader = UUID()
        let task: Task<CGImage, Error>
        if let pending = transfers[key] {
            task = pending.task
            transfers[key]?.readers.insert(reader)
            #if DEBUG
            joins += 1
            #endif
        } else {
            task = Task {
                let image = try await load()
                try Task.checkCancellation()
                guard !retired, library.active else { throw CancellationError() }
                images.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
                return image
            }
            transfers[key] = Transfer(task: task, readers: [reader])
        }
        defer { release(reader, key: key) }
        return try await withTaskCancellationHandler {
            let result = await task.result
            try Task.checkCancellation()
            guard !retired, !task.isCancelled else { throw CancellationError() }
            return try result.get()
        } onCancel: {
            Task { @MainActor in self.release(reader, key: key) }
        }
    }

    private func release(_ reader: UUID, key: String) {
        guard transfers[key]?.readers.remove(reader) != nil, transfers[key]?.readers.isEmpty == true else { return }
        transfers.removeValue(forKey: key)?.task.cancel()
    }

    private func load(_ url: URL, maxPixels: Int, library: MacLibrary, blurred: Bool) async throws -> CGImage {
        let fetch: @Sendable () async throws -> Data
        let managedOwner: MacLibrary?
        if let reference = AuthenticatedArtworkReference(url: url) {
            guard let owner = library.source(reference.accountID), owner.authorized,
                  owner.account.credentialRevision == reference.credentialRevision,
                  let provider = owner.provider as? any AuthenticatedArtworkProviding else { throw AppError.unauthorized }
            managedOwner = owner
            fetch = { try await provider.artworkData(for: reference) }
        } else if url.isFileURL {
            managedOwner = nil
            fetch = { try await Self.readFile(url) }
        } else {
            managedOwner = nil
            guard url.scheme == "https" || url.scheme == "http" else { throw AppError.invalidResponse }
            fetch = { [client] in
                let (data, response) = try await client.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AppError.invalidResponse }
                return data
            }
        }
        let image = try await slots.runUnlessCancelled { () async throws -> CGImage in
            let data = try await fetch()
            try Task.checkCancellation()
            return try await Self.decode(data, maxPixels: maxPixels, blurred: blurred)
        }
        try Task.checkCancellation()
        guard !retired, library.active else { throw CancellationError() }
        if let managedOwner, !managedOwner.authorized { throw AppError.unauthorized }
        #if DEBUG
        decodes += 1
        #endif
        return image
    }

    @concurrent private static func readFile(_ url: URL) async throws -> Data {
        try Task.checkCancellation()
        return try Data(contentsOf: url, options: .mappedIfSafe)
    }

    private func coverOwner(_ entry: AggregatedLibrary, in library: MacLibrary) throws -> MacLibrary {
        guard !retired, library.artwork === self, entry.library.imageURL == nil,
              let owner = library.source(entry.accountID), owner.authorized,
              owner.libraries.contains(where: { $0.taggingSource(entry.accountID) == entry.library.taggingSource(entry.accountID) }),
              library.home.isVisibleOnHome(entry) else { throw AppError.accessRestricted }
        if owner.provider.kind == .mediaShare, owner.shares?.artwork.admits(owner) != true {
            throw AppError.accessRestricted
        }
        return owner
    }

    private func coverKey(_ source: LibraryArtworkSource, owner: MacLibrary) -> String {
        guard owner.provider.kind == .mediaShare else { return source.cacheIdentity }
        return sharePrefix(owner.account.id, owner.account.credentialRevision) + source.cacheIdentity
    }

    func cachedCollage(for entry: AggregatedLibrary, library: MacLibrary) -> CGImage? {
        guard let owner = try? coverOwner(entry, in: library) else { return nil }
        let source = LibraryArtworkSource(library: entry, account: owner.resolvedAccount, scope: library.profileID)
        return images.object(forKey: coverKey(source, owner: owner) as NSString)
    }

    func collage(for entry: AggregatedLibrary, library: MacLibrary) async throws -> CGImage {
        let owner = try coverOwner(entry, in: library)
        let source = LibraryArtworkSource(library: entry, account: owner.resolvedAccount, scope: library.profileID)
        let key = coverKey(source, owner: owner)
        if let retry = emptyCovers[key], retry > .now { throw AppError.notFound }
        let image = try await image(key: key, library: library) {
            do {
                let cover = try await self.collageSlots.runUnlessCancelled {
                    guard try await self.coverOwner(entry, in: library) === owner else { throw AppError.accessRestricted }
                    let candidates = try await source.artworkCandidates()
                    try Task.checkCancellation()
                    guard try await self.coverOwner(entry, in: library) === owner else { throw AppError.accessRestricted }
                    return try await self.compose(candidates, library: library)
                }
                guard try self.coverOwner(entry, in: library) === owner else { throw AppError.accessRestricted }
                return cover
            } catch AppError.notFound {
                try Task.checkCancellation()
                self.emptyCovers = self.emptyCovers.filter { $0.value > .now }
                self.emptyCovers[key] = .now.advanced(by: .seconds(60))
                throw AppError.notFound
            }
        }
        guard try coverOwner(entry, in: library) === owner else { throw AppError.accessRestricted }
        return image
    }

    @concurrent private func compose(_ candidates: [LibraryArtworkSource.Candidate], library: MacLibrary) async throws -> CGImage {
        let images = await withTaskGroup(of: (Int, CGImage?).self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask {
                    let item = candidate.item.artworkLookupItem
                    let references = item.kind == .episode
                        ? item.protectedSeriesArtworkReferences(prefersPortrait: true) : candidate.references
                    for reference in references.prefix(2) {
                        do {
                            let image = try await self.image(reference: reference, maxPixels: 360, library: library)
                            if image.width <= image.height || item.isPersonalVideo { return (index, image) }
                        } catch is CancellationError {
                            return (index, nil)
                        } catch {
                            PlozzLog.networking.error("Mac library poster unavailable.")
                        }
                    }
                    return (index, nil)
                }
            }
            var loaded: [(Int, CGImage)] = []
            for await (index, image) in group {
                if let image { loaded.append((index, image)) }
            }
            return loaded.sorted { $0.0 < $1.0 }.map(\.1)
        }
        try Task.checkCancellation()
        guard !images.isEmpty else { throw AppError.notFound }
        let size = LibraryCollage.size
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw AppError.invalidResponse }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        LibraryCollage.draw(images, in: context, dimensions: { CGSize(width: $0.width, height: $0.height) }) { image, rect in
            context.translateBy(x: 0, y: 2 * rect.midY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: rect)
        }
        guard let image = context.makeImage() else { throw AppError.invalidResponse }
        return image
    }

    private nonisolated static let blurContext = CIContext(options: [.cacheIntermediates: false])

    @concurrent private static func decode(_ data: Data, maxPixels: Int, blurred: Bool) async throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: blurred ? 128 : maxPixels,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw AppError.invalidResponse
        }
        guard blurred else { return image }
        // A spoiler-protected view must never receive the original still, even during
        // resizing or compositing.
        let sourceImage = CIImage(cgImage: image)
        let softened = sourceImage.clampedToExtent().applyingGaussianBlur(sigma: 10)
        guard let result = blurContext.createCGImage(softened, from: sourceImage.extent) else { throw AppError.invalidResponse }
        return result
    }
}

struct MacArtwork<Content: View>: View {
    private let candidates: [ArtworkReference]
    let maxPixels: Int
    let blurred: Bool
    private let fadeIn: Bool
    private var retainWhileLoading = false
    private var prefersLandscape = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.macArtworkSelectionPending) private var selectingArtwork
    private let content: (CGImage?, ArtworkReference?, Bool) -> Content
    @Environment(MacSession.self) private var session
    private struct Request: Hashable {
        let candidates: [ArtworkReference]
        let maxPixels: Int
        let blurred: Bool
        let owner: UUID
        let prefersLandscape: Bool

        @MainActor func cached(in cache: MacArtworkCache) -> (CGImage?, ArtworkReference?) {
            guard let first = cache.preferred(in: candidates, maxPixels: maxPixels, blurred: blurred) else { return (nil, nil) }
            let bitmap = cache.cachedBitmap(first, maxPixels: maxPixels, blurred: blurred)
            guard prefersLandscape, let bitmap else { return (bitmap, first) }
            var choice = LandscapeChoice()
            if choice.accepts(bitmap, for: first) { return (bitmap, first) }
            for reference in candidates.drop(while: { $0 != first }).dropFirst() {
                guard let image = cache.cachedBitmap(reference, maxPixels: maxPixels, blurred: blurred) else { return (nil, nil) }
                if choice.accepts(image, for: reference) { return (image, reference) }
            }
            return (choice.poster?.image, choice.poster?.reference)
        }
    }

    private struct LandscapeChoice {
        var poster: (image: CGImage, reference: ArtworkReference)?

        mutating func accepts(_ image: CGImage, for reference: ArtworkReference) -> Bool {
            guard image.width <= 3 * image.height else { return false }
            if image.width > image.height { return true }
            if poster == nil { poster = (image, reference) }
            return false
        }
    }
    @State private var resolved: (request: Request, image: CGImage?, reference: ArtworkReference?)?

    init(url: URL?, maxPixels: Int = 560, blurred: Bool = false, fadeIn: Bool = false, retainWhileLoading: Bool = false,
         @ViewBuilder content: @escaping (Image?) -> Content) {
        self.init(url: url, maxPixels: maxPixels, blurred: blurred, fadeIn: fadeIn,
                  retainWhileLoading: retainWhileLoading) { image, _ in content(image) }
    }

    init(url: URL?, maxPixels: Int = 560, blurred: Bool = false, fadeIn: Bool = false, retainWhileLoading: Bool = false,
         @ViewBuilder content: @escaping (_ image: Image?, _ unavailable: Bool) -> Content) {
        candidates = url.map { [.remote($0)] } ?? []
        self.retainWhileLoading = retainWhileLoading
        self.maxPixels = maxPixels
        self.blurred = blurred
        self.content = { bitmap, _, unavailable in
            let image = bitmap.map { Image(decorative: $0, scale: 1) }
            return content(image, unavailable)
        }
        self.fadeIn = fadeIn
    }

    init(candidates: [ArtworkReference], maxPixels: Int = 560, blurred: Bool = false, fadeIn: Bool = false,
         retainWhileLoading: Bool = false, prefersLandscape: Bool = false,
         @ViewBuilder content: @escaping (CGImage?, ArtworkReference?, Bool) -> Content) {
        self.candidates = candidates
        self.retainWhileLoading = retainWhileLoading
        self.prefersLandscape = prefersLandscape
        self.maxPixels = maxPixels
        self.blurred = blurred
        self.fadeIn = fadeIn
        self.content = content
    }

    private static func wasInterrupted(_ error: Error) -> Bool {
        switch error {
        case let error as ArtworkNetworkFileLoadError: error.failure == .unavailable
        case let error as AppError: error == .serverUnreachable
        default: true
        }
    }

    var body: some View {
        let library = session.library.flatMap { $0.active ? $0 : nil }
        let awaitingMetadata = retainWhileLoading && candidates.isEmpty && session.preparingMusic
        let request = library.flatMap { owner -> Request? in
            let candidates = owner.artwork.refreshed.resolve(owner.cards.artwork.allowedArtwork(self.candidates))
            if awaitingMetadata, resolved?.request.owner == owner.artwork.id { return resolved?.request }
            guard !candidates.isEmpty else { return nil }
            for case let .networkFile(file) in candidates {
                guard owner.shares?.artwork.owner(for: file, in: owner) != nil else { return nil }
            }
            return Request(candidates: candidates, maxPixels: maxPixels, blurred: blurred, owner: owner.artwork.id,
                           prefersLandscape: prefersLandscape)
        }
        let current = resolved?.request == request
        let (bitmap, reference): (CGImage?, ArtworkReference?) = if current {
            (resolved?.image, resolved?.reference)
        } else if let request, let library {
            request.cached(in: library.artwork)
        } else {
            (nil, nil)
        }
        let visible = bitmap.flatMap { prefersLandscape && selectingArtwork && $0.width <= $0.height ? nil : $0 }
        // Retain artwork during an upgrade only for the same source and spoiler policy.
        let retained = resolved.flatMap { prior -> CGImage? in
            guard !current, prior.request.owner == request?.owner, prior.request.blurred == blurred,
                  prior.request.maxPixels == maxPixels, prior.request.prefersLandscape == prefersLandscape,
                  let previous = prior.reference,
                  request?.candidates.contains(where: previous.isSameArtwork) == true else { return nil }
            if prefersLandscape, let image = prior.image, image.width <= image.height { return nil }
            return prior.image
        }
        let unavailable = !selectingArtwork && (request == nil || (current && visible == nil))
        let selected = visible == nil && retained != nil ? resolved?.reference : reference
        let logicalReference = selected.map { library?.artwork.refreshed.original(for: $0) ?? $0 }
        Group {
            if retainWhileLoading {
                let held = !unavailable && visible == nil && resolved?.request.owner == request?.owner
                let thumbnail = maxPixels > 112 && visible == nil ? reference.flatMap {
                    library?.artwork.cachedBitmap($0, maxPixels: 112, blurred: false)
                } : nil
                let shown = (held ? resolved?.image : visible) ?? thumbnail
                let identity = held ? resolved?.reference : reference
                content(shown, identity.map { library?.artwork.refreshed.original(for: $0) ?? $0 }, unavailable)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: identity)
            } else if fadeIn {
                MacPosterReveal(image: visible ?? retained, unavailable: unavailable) { image in
                    content(image, logicalReference, unavailable)
                }
                .id(request)
                .transition(.identity)
            } else {
                content(visible ?? retained, logicalReference, unavailable)
            }
        }
        .task(id: request) {
            guard !Task.isCancelled else { return }
            guard let request, let library else { resolved = nil; return }
            guard resolved?.request != request || resolved?.image == nil else { return }
            if let visible { resolved = (request, visible, reference); return }
            if !retainWhileLoading, retained == nil, resolved != nil { resolved = nil }
            var choice = LandscapeChoice()
            for attempt in 1...ArtworkResolveRetry.maxAttempts {
                var interrupted = false
                for candidate in request.candidates {
                    do {
                        let image = try await library.artwork.image(reference: candidate, maxPixels: maxPixels, library: library,
                                                                     blurred: request.blurred)
                        try Task.checkCancellation()
                        guard session.library === library, library.active else { return }
                        if request.prefersLandscape, !choice.accepts(image, for: candidate) { continue }
                        if candidate != request.candidates.first { library.artwork.rememberFallback(candidate, in: request.candidates) }
                        resolved = (request, image, candidate)
                        return
                    } catch is CancellationError {
                        return
                    } catch {
                        guard !Task.isCancelled, session.library === library, library.active else { return }
                        PlozzLog.networking.error("Mac artwork unavailable.")
                        if (error as? AppError) == .unauthorized || (error as? AppError) == .accessRestricted {
                            resolved = (request, nil, nil)
                            return
                        }
                        if Self.wasInterrupted(error) { interrupted = true }
                    }
                }
                guard interrupted, choice.poster == nil, attempt < ArtworkResolveRetry.maxAttempts else { break }
                do { try await ArtworkResolveRetry.pause() } catch { return }
            }
            if let poster = choice.poster, poster.reference != request.candidates.first {
                library.artwork.rememberFallback(poster.reference, in: request.candidates)
            }
            resolved = (request, choice.poster?.image, choice.poster?.reference)
        }
    }
}

struct MacPosterReveal<Content: View>: View {
    let image: CGImage?
    let unavailable: Bool
    let content: (CGImage?) -> Content
    @State private var pending: MacPendingPoster.Reference?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(image: CGImage?, unavailable: Bool, @ViewBuilder content: @escaping (CGImage?) -> Content) {
        self.image = image
        self.unavailable = unavailable
        self.content = content
        _pending = State(initialValue: image == nil && !unavailable ? .init() : nil)
    }

    var body: some View {
        let reveal = !reduceMotion && image != nil && pending?.isVisible == true
        ZStack {
            if image == nil || pending != nil {
                content(nil)
                    .accessibilityHidden(image != nil)
                    .transition(.identity)
            }
            if let image {
                content(image)
                    .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .background {
            if let pending, image == nil, !unavailable {
                MacPendingPoster(reference: pending)
                    .frame(minWidth: 1, minHeight: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .transaction(value: image != nil) { transaction in
            transaction.animation = reveal ? .easeInOut(duration: MediaArtworkPlaceholder.revealDuration) : nil
            guard image != nil, pending != nil else { return }
            transaction.addAnimationCompletion(criteria: .removed) { pending = nil }
        }
    }
}

private struct MacPendingPoster: NSViewRepresentable {
    @MainActor final class Reference {
        weak var view: NSView?
        var isVisible: Bool {
            guard let view, view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor else { return false }
            return !view.visibleRect.isEmpty
        }
    }

    let reference: Reference

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        reference.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
#endif
