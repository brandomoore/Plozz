#if os(macOS)
import CoreModels
import SharedRendering
import SwiftUI

struct MacMusicSettings: View {
    @Bindable var model: MusicPlayerSettingsModel
    @Environment(MacSession.self) private var session

    var body: some View {
        Form {
            MacSettingsSection(title: "Appearance", systemImage: "music.note") {
                MacPreviewPicker(options: MusicPlayerAppearance.pickerOrder, selection: $model.appearance,
                                 title: \.displayName, identifier: "music-player-appearance") { appearance in
                    MacMusicPreview(appearance: appearance)
                }
                .accessibilityLabel("Music player")
                .macSetting("music-style")
            }
            if let viewer = session.viewer {
                MacLyricsSettings(defaults: viewer.defaults)
            }
        }
    }
}

private struct MacLyricsSettings: View {
    @AppStorage private var enabled: Bool

    init(defaults: UserDefaults) {
        _enabled = AppStorage(wrappedValue: MusicLyricsPreference.defaultEnabled,
                              MusicLyricsPreference.storageKey, store: defaults)
    }

    var body: some View {
        MacSettingsSection(title: "Lyrics", systemImage: "quote.bubble") {
            Toggle(isOn: $enabled) {
                VStack(alignment: .leading) {
                    Text("Look up synced lyrics")
                    Text("When your server has no synced lyrics, Plozz sends the song title, artist, album and duration to LRCLIB. Applies to all profiles on this Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .macSetting("mac-lyrics")
            }
        }
    }
}

struct MacMusicStyle {
    let appearance: MusicPlayerAppearance

    init(_ selection: MusicPlayerAppearance, palette: ThemePalette, gradientEnabled: Bool) {
        if selection != .matchTheme { appearance = selection }
        else if gradientEnabled { appearance = .artwork }
        else if palette == .pureBlack { appearance = .pureBlack }
        else { appearance = palette.isLight ? .light : .dark }
    }

    var scheme: ColorScheme { appearance == .light ? .light : .dark }
    var background: Color {
        switch appearance {
        case .light: ThemePalette.light.backgroundBase
        case .dark: ThemePalette.dark.backgroundBase
        case .pureBlack, .artwork, .matchTheme: .black
        }
    }
}

private struct MacMusicPreview: View {
    let appearance: MusicPlayerAppearance
    @Environment(\.themePalette) private var palette
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled

    var body: some View {
        let style = MacMusicStyle(appearance, palette: palette, gradientEnabled: gradientEnabled)
        VStack {
            Image(systemName: "music.note.square.fill").font(.largeTitle)
            HStack {
                Image(systemName: "backward.end.fill")
                Image(systemName: "pause.fill")
                Image(systemName: "forward.end.fill")
            }
            .font(.caption)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, CardGeometry.inset)
        .background { MacMusicBackdrop(style: style, track: nil) }
        .clipShape(CardGeometry.content)
        .environment(\.colorScheme, style.scheme)
    }
}
#endif
