// Copyright (C) 2026 Mozz contributors. GPL-3.0-only with Apple distribution permission.
#if os(iOS)
import SwiftUI

enum AppIcon {
    case skipBack, skipForward, play, pause, shuffle, repeatTracks
    case lyrics, queue, overflow
    case skipArrow, skipBar

    private var customName: String? {
        switch self {
        case .skipBack: return "player-skip-back"
        case .skipForward: return "player-skip-forward"
        case .skipArrow: return "player-skip-arrow"
        case .skipBar: return "player-skip-bar"
        case .play: return "player-play"
        case .pause: return "player-pause"
        case .shuffle: return "arrows-shuffle"
        case .repeatTracks: return "repeat"
        case .lyrics: return "quote"
        case .queue: return "list"
        case .overflow: return "dots"
        }
    }

    var image: Image { Image(customName ?? "", bundle: .module) }

    @ViewBuilder
    func styled(size: CGFloat) -> some View {
        image.resizable().scaledToFit().frame(width: size, height: size)
    }
}

extension Image {
    init(mozz sfName: String) {
        if let asset = MozzIconMap.tabler[sfName] {
            self.init(asset, bundle: .module)
        } else {
            self.init(systemName: sfName)
        }
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ title: LocalizedStringResource, mozz sfName: String) {
        self.init { Text(title) } icon: { Image(mozz: sfName) }
    }
}

enum MozzIconMap {
    static let tabler: [String: String] = [
        "music.note": "music",
        "music.note.list": "playlist",
        "music.mic": "microphone-2",
        "music.note.house.fill": "home-filled",
        "server.rack": "server",
        "sparkles": "sparkles",
        "arrow.down.circle": "download",
        "arrow.down.circle.fill": "download",
        "square.stack": "disc",
        "square.stack.3d.up": "stack-3",
        "shuffle": "arrows-shuffle",
        "play.fill": "player-play",
        "forward.fill": "player-skip-forward",
        "backward.fill": "player-skip-back",
        "magnifyingglass": "search",
        "heart": "heart",
        "heart.fill": "heart-filled",
        "checkmark.circle.fill": "circle-check-filled",
        "checkmark": "check",
        "arrow.triangle.2.circlepath": "refresh",
        "xmark.circle.fill": "circle-x-filled",
        "xmark": "x",
        "waveform": "waveform",
        "text.quote": "quote",
        "wand.and.stars": "wand",
        "text.line.first.and.arrowtriangle.forward": "play-next",
        "text.append": "playlist-add",
        "tag": "tag",
        "stethoscope": "stethoscope",
        "star.slash": "star-off",
        "star": "star",
        "star.fill": "star-filled",
        "star.leadinghalf.filled": "star-half-filled",
        "checkmark.seal.fill": "circle-check-filled",
        "xmark.circle": "circle-x",
        "house.fill": "home",
        "square.stack.fill": "books",
        "pause.fill": "player-pause",
        "speedometer": "gauge",
        "speaker.wave.2.fill": "volume",
        "person.crop.circle.fill": "user-circle",
        "paintpalette": "palette",
        "number": "hash",
        "network": "network",
        "line.3.horizontal": "grip-horizontal",
        "internaldrive": "database",
        "info.circle": "info-circle",
        "house": "home",
        "guitars": "category",
        "exclamationmark.triangle": "alert-triangle",
        "ellipsis": "dots",
        "circle": "circle",
        "chevron.right": "chevron-right",
        "chevron.left.forwardslash.chevron.right": "code",
        "chevron.backward": "chevron-left",
        "arrow.forward": "arrow-right",
        "play.tv": "device-tv",
    ]
}

#endif
