#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

public struct PlaybackControlsDelayControl: View {
    @AppStorage(PlaybackControlsDelay.storageKey) private var seconds = PlaybackControlsInactivity.defaultGrace
    private let mode: PlaybackControlsAutoHide

    public init(mode: PlaybackControlsAutoHide) {
        self.mode = mode
    }

    public var body: some View {
        SettingsDescribedControl {
            #if os(tvOS)
            SettingsStepper(
                options: PlaybackControlsDelay.options, selection: $seconds,
                compact: true, label: "Auto-hide delay", textTitle: duration
            )
            .environment(\.settingsAdjustmentRepeatSpeed, .fast)
            #else
            VStack(spacing: 0) {
                LabeledContent {
                    duration(seconds).monospacedDigit()
                } label: {
                    Text("Auto-hide delay")
                }
                .accessibilityHidden(true)
                Slider(value: Binding(
                    get: { seconds },
                    set: { seconds = PlaybackControlsDelay.sliderValue($0) }
                ), in: PlaybackControlsDelay.range) {
                    Text("Auto-hide delay")
                }
                .accessibilityValue(duration(seconds))
                .accessibilityAdjustableAction { direction in
                    let step = PlaybackControlsDelay.sliderStep
                    let range = PlaybackControlsDelay.range
                    switch direction {
                    case .increment: seconds = min(range.upperBound, PlaybackControlsDelay.sliderValue(seconds + step))
                    case .decrement: seconds = max(range.lowerBound, PlaybackControlsDelay.sliderValue(seconds - step))
                    @unknown default: break
                    }
                }
                .frame(minHeight: 44)
                .background(alignment: .bottom) {
                    HStack(spacing: 0) {
                        ForEach(0...Int(PlaybackControlsDelay.range.upperBound), id: \.self) { second in
                            if second > 0 { Spacer(minLength: 0) }
                            Circle().frame(width: 3, height: 3)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, MobileSettingsMetrics.rowInset)
                    .padding(.bottom, 5)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                }
                .padding(.bottom, MobileSettingsMetrics.controlVerticalInset)
            }
            .padding(.top, MobileSettingsMetrics.rowInset - MobileSettingsMetrics.controlVerticalInset)
            #endif
        } description: {
            let manualDelay = duration(PlaybackControlsDelay.interactionDelay(for: seconds))
            if mode == .whilePlayingOrPaused {
                Text("Applies when you pause or resume. Controls you open stay visible for \(manualDelay).")
            } else {
                Text("Applies when you resume playback. Controls you open stay visible for \(manualDelay).")
            }
        }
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
            #if os(tvOS)
            Text("Keep up to 30 minutes of the channel you’re watching in temporary storage. HLS channels can only rewind as far as the provider allows.")
            #else
            Text("Keep up to 30 minutes of the channel you’re watching in temporary storage.")
            #endif
        }
    }
}
#endif
