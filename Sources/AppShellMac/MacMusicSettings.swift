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
                    MusicStyleSwatch(appearance: appearance, cornerRadius: CardGeometry.contentRadius)
                        .frame(height: 128)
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
#endif
