#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct PlaybackControlsDelayControl: View {
    @AppStorage(PlaybackControlsDelay.storageKey) private var seconds = PlaybackControlsInactivity.defaultGrace

    public init() {}

    public var body: some View {
        #if os(tvOS)
        SettingsStepper(
            options: PlaybackControlsDelay.options, selection: $seconds,
            compact: true, label: "Auto-hide controls after", textTitle: duration
        )
        .environment(\.settingsAdjustmentRepeatSpeed, .fast)
        #else
        Stepper(value: $seconds, in: PlaybackControlsDelay.range, step: PlaybackControlsDelay.step) {
            LabeledContent {
                duration(seconds)
            } label: {
                Text("Auto-hide controls after")
            }
        }
        #endif
    }

    private func duration(_ value: Double) -> Text {
        Text(Measurement(value: value, unit: UnitDuration.seconds), format: .measurement(
            width: .wide, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...2))
        ))
    }
}

public struct PlaybackReadAheadControl: View {
    @AppStorage private var selection: PlaybackReadAhead

    public init(defaults: UserDefaults = .standard) {
        _selection = AppStorage(
            wrappedValue: PlaybackReadAhead.default,
            PlaybackReadAheadStore.storageKey,
            store: defaults
        )
    }

    public var body: some View {
        SettingsDescribedControl {
            #if os(tvOS)
            SettingsMenuRow(title: "Video buffer", value: Text(selection.title)) {
                picker
            }
            .accessibilityIdentifier("playback-read-ahead")
            #else
            picker.settingsMenuPicker(inset: false).accessibilityIdentifier("playback-read-ahead")
            #endif
        } description: {
            PlaybackReadAheadHelp()
        }
    }

    private var picker: some View {
        Picker("Video buffer", selection: $selection) {
            ForEach(PlaybackReadAhead.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }
}

private struct PlaybackReadAheadHelp: View {
    var body: some View {
        Text("Larger buffers use more temporary storage. Duration depends on the video and available space. Unavailable with Apple’s native player.")
            .fixedSize(horizontal: false, vertical: true)
    }
}

public struct LivePlaybackBufferControl: View {
    @AppStorage private var selection: LivePlaybackBuffer

    public init(defaults: UserDefaults = .standard) {
        _selection = AppStorage(
            wrappedValue: LivePlaybackBuffer.default,
            LivePlaybackBufferStore.storageKey,
            store: defaults
        )
    }

    public var body: some View {
        SettingsDescribedControl {
            #if os(tvOS)
            SettingsMenuRow(title: "Live TV buffer", value: Text(selection.title)) {
                picker
            }
            .accessibilityIdentifier("live-playback-buffer")
            #else
            picker.settingsMenuPicker(inset: false).accessibilityIdentifier("live-playback-buffer")
            #endif
        } description: {
            help
        }
    }

    private var picker: some View {
        Picker("Live TV buffer", selection: $selection) {
            ForEach(LivePlaybackBuffer.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }

    private var help: some View {
        Text("More buffering can reduce interruptions, but adds live delay and may slow channel changes.")
            .fixedSize(horizontal: false, vertical: true)
    }
}

public struct LocalLiveRewindControl: View {
    @Binding private var isOn: Bool

    public init(isOn: Binding<Bool>) {
        _isOn = isOn
    }

    public var body: some View {
        SettingsDescribedControl {
            Toggle("Local live rewind", isOn: $isOn)
        } description: {
            Text("Keep up to 30 minutes of the channel you’re watching in temporary storage.")
        }
    }
}
#endif
