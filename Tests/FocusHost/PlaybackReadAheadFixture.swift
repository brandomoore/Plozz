import AppShell
import CoreModels
import CoreUI
import EnginePlozzigen
@testable import FeatureSettings
import SwiftUI

@MainActor
private final class SilentHDMIPlayback: HDMIAudioTestPlaying {
    func play(_ sample: HDMIAudioSample, progress: @escaping @MainActor (TimeInterval) -> Void) async throws {
        if ProcessInfo.processInfo.environment["PLOZZ_HDMI_UNAVAILABLE"] == sample.name {
            throw HDMIAudioTestError.unavailable
        }
        let start = ProcessInfo.processInfo.systemUptime
        let position = ProcessInfo.processInfo.environment["PLOZZ_HDMI_POSITION"].flatMap(Double.init)
        while !Task.isCancelled {
            let time = position ?? (ProcessInfo.processInfo.systemUptime - start)
            progress(time)
            if time >= sample.duration { return }
            try await Task.sleep(for: .milliseconds(40))
        }
    }

    func stop() {}
}

struct PlaybackReadAheadFixture: View {
    @State private var models: ProfileSettingsModel
    @AppStorage(PlaybackReadAheadStore.storageKey) private var selection = PlaybackReadAhead.default
    @AppStorage(LivePlaybackBufferStore.storageKey) private var liveSelection = LivePlaybackBuffer.default
    @AppStorage(HDMIAudioPassthrough.storageKey) private var hdmiSelection = HDMIAudioPassthrough.off
    @State private var preview: HDMIListeningTest?
    private let subtitleWorkspace = ProcessInfo.processInfo.arguments.contains("--subtitle-settings-workspace")
    private var inWorkspace: Bool {
        subtitleWorkspace || ProcessInfo.processInfo.arguments.contains("--playback-settings-workspace")
    }

    init() {
        if ProcessInfo.processInfo.arguments.contains("--reset-read-ahead") {
            PlaybackReadAheadStore().save(.default)
            LivePlaybackBufferStore().save(.default)
        }
        if ProcessInfo.processInfo.arguments.contains("--passthrough-settings-fixture") {
            UserDefaults.standard.removeObject(forKey: HDMIAudioPassthrough.storageKey)
        }
        let models = ProfileSettingsModel(namespace: "read-ahead-fixture")
        if ProcessInfo.processInfo.arguments.contains("--zoom-settings-fixture") {
            models.playbackModel.settings.videoZoom.television = .init(
                mode: ProcessInfo.processInfo.arguments.contains("--custom-zoom-fixture") ? .custom : .picture,
                customPercent: 117
            )
        }
        _models = State(initialValue: models)
        if ProcessInfo.processInfo.arguments.contains("--hdmi-silent-preview") {
            let lpcm = ProcessInfo.processInfo.arguments.contains("--hdmi-lpcm")
            let height = ProcessInfo.processInfo.arguments.contains("--hdmi-height")
            _preview = State(initialValue: HDMIListeningTest(height ? .height : lpcm ? .lpcm : .encoded(.ac3)))
        }
    }

    var body: some View {
        let arguments = ProcessInfo.processInfo.arguments
        let palette: ThemePalette = arguments.contains("--theme-light") ? .light :
            (arguments.contains("--gradient-black") ? .pureBlack : .dark)
        NavigationStack {
            let page = PlaybackDetailView(
                playback: models.playbackModel,
                subtitleBehavior: models.subtitleBehaviorModel,
                subtitleStyle: models.subtitleStyleModel,
                subtitlePolicy: models.subtitlePolicyModel,
                audioPolicy: models.audioPolicyModel,
                canDownloadSubtitles: false,
                section: subtitleWorkspace ? .subtitles : .playback
            )
            Group {
                if ProcessInfo.processInfo.arguments.contains("--hdmi-listening-room") {
                    HDMIListeningRoom(selection: $hdmiSelection, test: preview)
                        .task { preview?.start { SilentHDMIPlayback() } }
                } else if ProcessInfo.processInfo.arguments.contains("--passthrough-settings-fixture") {
                    SettingsSearchLanding(targetID: "hdmi-audio-passthrough") { page }
                } else if ProcessInfo.processInfo.arguments.contains("--zoom-settings-fixture") {
                    SettingsSearchLanding(targetID: "default-video-zoom") {
                        page
                    }
                } else {
                    page
                }
            }
            .environment(\.settingsInWorkspace, inWorkspace)
            .frame(maxWidth: inWorkspace ? SettingsFormMetrics.pageWidth : .infinity)
        }
        .environment(\.makeHDMIAudioTestPlayer, {
            if arguments.contains("--hdmi-silent-tests") { return SilentHDMIPlayback() }
            return HDMIAudioTestPlayer()
        })
        .environment(models.uiDensityModel)
        .environment(models.transparencyModel)
        .environment(\.themePalette, palette)
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .environment(\.locale, Locale(identifier: "en_US"))
        .overlay(alignment: .bottomLeading) {
            if !ProcessInfo.processInfo.arguments.contains("--zoom-settings-fixture"),
               !ProcessInfo.processInfo.arguments.contains("--hdmi-listening-room"),
               !ProcessInfo.processInfo.arguments.contains("--probe-playback-fixture") {
                VStack(alignment: .leading) {
                    Text(verbatim: selection.rawValue)
                        .accessibilityIdentifier("read-ahead-saved")
                    Text(verbatim: liveSelection.rawValue)
                        .accessibilityIdentifier("live-buffer-saved")
                }
            }
        }
    }
}
