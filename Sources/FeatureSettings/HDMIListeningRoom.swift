#if os(tvOS)
import AVFoundation
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

public extension EnvironmentValues {
    @Entry var makeHDMIAudioTestPlayer: (@MainActor @Sendable () -> any HDMIAudioTestPlaying)? = nil
}

private extension HDMIAudioFormat {
    var displayName: String {  // l10n:content — receiver format names and codec identifiers
        switch self {
        case .ac3: "Dolby Digital (AC-3)"
        case .eac3: "Dolby Digital Plus (E-AC-3)"
        case .dts: "DTS (core)"
        case .dtsHD: "DTS-HD"
        case .trueHD: "Dolby TrueHD"
        }
    }
}

private extension HDMIAudioSample {
    var title: Text {
        if self == .dtsHDHighBitRate { return Text("DTS-HD (high bitrate, 8-channel)") }
        return Text(verbatim: passthroughFormat?.displayName ?? name)
    }

    var focusHint: LocalizedStringResource {
        switch self {
        case .encoded(.ac3): "For standard Dolby Digital surround sound up to 5.1."
        case .encoded(.eac3): "For Dolby Digital Plus soundtracks, including those with Dolby Atmos."
        case .encoded(.dts): "For standard DTS surround sound."
        case .encoded(.dtsHD), .dtsHDHighBitRate:
            "Test standard or high bitrate for DTS-HD soundtracks. High bitrate can carry DTS:X on compatible receivers."
        case .encoded(.trueHD): "For Dolby TrueHD soundtracks, including those with Dolby Atmos."
        case .lpcm: "Check which speaker plays each sound without using passthrough."
        case .height: "Listen for four sounds above you. This test uses DTS-HD without changing your settings."
        }
    }
}

@MainActor @Observable
final class HDMIListeningTest {
    enum Phase: Equatable {
        case ready, preparing, playing, review, failed(HDMIAudioTestError)
    }

    let sample: HDMIAudioSample
    let offeredAfterEnabling: Bool
    private(set) var phase = Phase.ready
    private(set) var time: TimeInterval = 0
    private let envelope: [UInt8]
    private let stride: Int
    private var frame: Int { Int(min(time, sample.duration) * 50) * stride }
    var level: Float {
        phase == .playing && envelope.indices.contains(frame) ? Float(envelope[frame]) / 255 : 0
    }

    var channelLevels: SIMD16<Float>? {
        guard phase == .playing else { return nil }
        let start = frame + 1
        guard frame + stride <= envelope.count else { return .zero }
        var levels = SIMD16<Float>.zero
        for i in 0..<(stride - 1) { levels[i] = Float(envelope[start + i]) / 255 }
        return levels
    }
    @ObservationIgnored private var player: (any HDMIAudioTestPlaying)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var timeout: Task<Void, Never>?

    init(_ sample: HDMIAudioSample, offeredAfterEnabling: Bool = false) {
        self.sample = sample
        self.offeredAfterEnabling = offeredAfterEnabling
        stride = sample == .height ? 13 : 9
        // Precomputed from the finished sample, never from encoded HDMI bursts.
        if let url = Bundle.main.url(forResource: sample.assetName, withExtension: "rms", subdirectory: "HDMITests"),
           let data = try? Data(contentsOf: url), data.count == Int(sample.duration * 50) * stride {
            envelope = Array(data)
        } else {
            PlozzLog.playback.error("Missing HDMI visual envelope: \(sample.name)")
            envelope = []
        }
    }

    func start(_ makePlayer: (@MainActor () -> any HDMIAudioTestPlaying)?) {
        guard phase == .ready else { return }
        guard let player = makePlayer?() else { phase = .failed(.unavailable); return }
        self.player = player
        phase = .preparing
        timeout = Task {
            try? await Task.sleep(for: .seconds(45))
            guard !Task.isCancelled else { return }
            stop()
            phase = .failed(.interrupted)
        }
        task = Task {
            defer { stop() }
            do {
                try Task.checkCancellation()
                try await player.play(sample) { position in
                    guard self.player != nil, position.isFinite, position > self.time else { return }
                    self.time = position
                    if self.phase == .preparing { self.phase = .playing }
                }
                try Task.checkCancellation()
                phase = time >= sample.duration - 1 ? .review : .failed(.interrupted)
            } catch {
                guard !Task.isCancelled else { return }
                PlozzLog.playback.error("HDMI sample unavailable: \(self.sample.name)")
                phase = .failed(error as? HDMIAudioTestError ?? .interrupted)
            }
        }
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
    }
}

struct HDMIListeningRoom: View {
    @Binding var selection: HDMIAudioPassthrough
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State var test: HDMIListeningTest?
    @State private var lastControl = Control.choice(.encoded(.ac3))
    @State private var pending: HDMIAudioSample?
    @State private var choosingDTSHDTest = false
    @State private var confirmingDialnorm = false
    @State private var showsSetup = false
    @FocusState private var focused: Control?

    private enum Control: Hashable {
        case choice(HDMIAudioSample), listen(HDMIAudioSample)

        var sample: HDMIAudioSample {
            switch self {
            case .choice(let sample), .listen(let sample): sample
            }
        }
    }

    private var stage: SpatialStageState {
        let sample = test?.sample ?? lastControl.sample
        let index: Int
        switch sample {
        case .encoded(let format): index = HDMIAudioFormat.allCases.firstIndex(of: format) ?? 0
        case .dtsHDHighBitRate: index = HDMIAudioFormat.allCases.firstIndex(of: .dtsHD) ?? 0
        case .lpcm: index = HDMIAudioFormat.allCases.count
        case .height: index = HDMIAudioFormat.allCases.count + 1
        }
        return SpatialStageState(layout: sample.layout,
                                 activeChannel: test?.phase == .playing ? sample.solo(at: test?.time ?? 0) : nil,
                                 audioLevel: test?.level ?? 0,
                                 mode: test == nil ? .sidebarPreview : .fullScreenTest,
                                 previewYaw: (Float(index) - 2.5) * 0.026,
                                 channelLevels: test?.channelLevels)
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            let full = test != nil
            ZStack {
                SpatialStageView(state: stage)
                    .frame(width: min(width, height * 1.11), height: height * 0.82)
                    .scaleEffect(full ? 1 : 0.78)
                    .offset(x: full ? 0 : -width * 0.25, y: full ? -height * 0.045 : 0)
                    .animation(reduceMotion ? nil : .timingCurve(0.22, 0.04, 0.12, 1, duration: 0.76), value: full)
                    .accessibilityHidden(true)
                if let test {
                    HDMITrialControls(test: test, selection: selection, showsSetup: $showsSetup) {
                        self.test = HDMIListeningTest(test.sample)
                    } finish: { result in
                        if let result { selection.applyTestChoice(test.sample, enabled: result) }
                        closeTrial()
                    }
                    .transition(.opacity.animation(reduceMotion ? nil : .easeInOut(duration: 0.32).delay(0.18)))
                } else {
                    if let focused {
                        Text(focused.sample.focusHint)
                            .font(.callout)
                            .foregroundStyle(palette.secondaryText)
                            .multilineTextAlignment(.center)
                            .frame(width: width * 0.42)
                            .offset(x: -width * 0.25, y: height * 0.37)
                            .accessibilityIdentifier("hdmi-focus-hint")
                    }
                    ScrollView {
                        VStack(alignment: .leading, spacing: SettingsFormMetrics.sectionSpacing) {
                            SettingsPageHeader("Audio passthrough")
                            SettingsControlGroup {
                                ForEach(HDMIAudioFormat.allCases, id: \.self) { format in
                                    formatRow(format)
                                }
                            }
                            SettingsFormGroup(title: Text("Speaker tests")) {
                                speakerTest(.lpcm)
                                speakerTest(.height)
                            }
                            dialnormControl
                            actions
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, SettingsFormMetrics.pageInset)
                        .padding(.top, SettingsFormMetrics.pageTopInset)
                        .padding(.bottom, SettingsFormMetrics.pageBottomInset)
                    }
                    .scrollClipDisabled()
                    .scrollBounceBehavior(.basedOnSize)
                    .defaultScrollAnchor(.center, for: .alignment)
                    .frame(width: width * 0.49)
                    .offset(x: width * 0.25)
                    .transition(.opacity.animation(reduceMotion ? nil : .easeInOut(duration: 0.26)))
                }
            }
            .frame(width: width, height: height)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: full)
        }
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .tint(nil)
        .background { AppBackground(palette: palette) }
        .onChange(of: focused) { _, control in
            if let control, test == nil { lastControl = control }
        }
        .onExitCommand {
            if test != nil { closeTrial() } else { dismiss() }
        }
        .onDisappear { test?.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { closeTrial() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)) { _ in
            closeTrial()
        }
        .alert("Apple TV setup", isPresented: $showsSetup) {
            Button("Done", role: .cancel) {}
        } message: {
            Text("""
            Connect Apple TV directly to your receiver or soundbar over HDMI.

            In Settings → Video and Audio, turn off Enhance Dialogue and Reduce Loud Sounds. Under Audio Format, turn off Continuous Audio Connection and turn on Dolby Atmos if available.

            Start at low volume. Stop if you hear static. To confirm passthrough, check your receiver’s input display for the format you’re testing. For example, AC-3 may appear as Dolby Digital.
            """)
        }
        .alert("Test DTS-HD", isPresented: $choosingDTSHDTest) {
            Button("Standard (5.1 test)") { test = HDMIListeningTest(.encoded(.dtsHD)) }
            Button("High bitrate (7.1 test)") { test = HDMIListeningTest(.dtsHDHighBitRate) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("High bitrate uses eight HDMI channels. Some receivers may play loud static.")
        }
        .alert("Enable experimental passthrough?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { sample in
            Button("Cancel", role: .cancel) {}
            if sample == .encoded(.dtsHD) {
                Button("Standard") { enable(sample) }
                Button("High bitrate") { enable(.dtsHDHighBitRate) }
            } else {
                Button("Enable") { enable(sample) }
            }
        } message: { sample in
            if sample == .encoded(.dtsHD) {
                Text("Start at low volume. High bitrate uses eight HDMI channels and may cause loud static on incompatible receivers.")
            } else if case .encoded(let format) = sample {
                Text("If your equipment can’t decode \(format.displayName), you may hear loud static or no sound. Start at low volume.")
            }
        }
    }

    private var dialnormControl: some View {
        SettingsControlGroup {
            SettingsDescribedControl {
                SettingsSwitchButton(isOn: selection.ignoresDialnorm) {
                    if selection.ignoresDialnorm { selection.setIgnoresDialnorm(false) }
                    else { confirmingDialnorm = true }
                } label: {
                    Text("Ignore dialogue normalization")
                }
                .disabled(!selection.supportsDialnorm)
                .accessibilityIdentifier("hdmi-ignore-dialnorm")
            } description: {
                Text("Keep receivers from turning down AC-3 and E-AC-3.")
            }
        }
        .alert("Ignore dialogue normalization?", isPresented: $confirmingDialnorm) {
            Button("Cancel", role: .cancel) {}
            Button("Enable") { selection.setIgnoresDialnorm(true) }
        } message: {
            Text("Lower the volume first. Playback can be much louder, and some receivers may lose spatial audio on E-AC-3 tracks.")
        }
    }

    private var actions: some View {
        HStack(spacing: SettingsFormMetrics.controlSpacing) {
            HDMISetupButton(showsSetup: $showsSetup)
            if !selection.formats.isEmpty {
                Menu {
                    Button("Turn all off") { selection = .off }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More options")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func formatRow(_ format: HDMIAudioFormat) -> some View {
        let sample = HDMIAudioSample.encoded(format)
        let enabled = selection.formats.contains(format)
        let title = sample == .encoded(.dtsHD) && selection.usesEightChannelDTSHD
            ? HDMIAudioSample.dtsHDHighBitRate.title : sample.title
        return HStack(spacing: SettingsFormMetrics.controlSpacing) {
            SettingsSwitchButton(isOn: enabled) {
                if enabled { selection.formats.remove(format) } else { pending = sample }
            } label: {
                title
            }
            .accessibilityLabel(title)
            .accessibilityValue(enabled ? Text("On") : Text("Off"))
            .accessibilityHint(Text(sample.focusHint))
            .accessibilityIdentifier("hdmi-choice-\(format.rawValue)")
            .focused($focused, equals: .choice(sample))
            Button("Test") { chooseTest(sample) }
                .controlSize(.small)
                .accessibilityLabel(Text("Test \(sample.title)"))
                .accessibilityHint(Text(sample.focusHint))
                .accessibilityIdentifier("hdmi-test-\(format.rawValue)")
                .focused($focused, equals: .listen(sample))
        }
        .onPlayPauseCommand { chooseTest(sample) }
    }

    private func chooseTest(_ sample: HDMIAudioSample) {
        if sample == .encoded(.dtsHD) { choosingDTSHDTest = true }
        else { test = HDMIListeningTest(sample) }
    }

    private func enable(_ sample: HDMIAudioSample) {
        selection.applyTestChoice(sample, enabled: true)
        test = HDMIListeningTest(sample, offeredAfterEnabling: true)
    }

    private func speakerTest(_ sample: HDMIAudioSample) -> some View {
        Button { test = HDMIListeningTest(sample) } label: {
            SettingsDisclosureLabel {
                if sample == .height { Text("Height speakers") } else { Text("Surround speakers") }
            } value: {
                Text(verbatim: "\(sample.name) · \(sample.layout.rawValue)")
            }
        }
        .buttonStyle(SettingsFormButtonStyle())
        .accessibilityHint(Text(sample.focusHint))
        .accessibilityIdentifier(sample == .height ? "hdmi-choice-height" : "hdmi-choice-\(sample.name)")
        .focused($focused, equals: .choice(sample))
        .onPlayPauseCommand { test = HDMIListeningTest(sample) }
    }

    private func closeTrial() {
        guard let test else { return }
        test.stop()
        self.test = nil
        focused = lastControl
    }
}

private struct HDMISetupButton: View {
    @Binding var showsSetup: Bool

    var body: some View {
        Button("Troubleshooting") { showsSetup = true }
            .accessibilityIdentifier("hdmi-troubleshooting")
    }
}

private struct HDMITrialControls: View {
    let test: HDMIListeningTest
    let selection: HDMIAudioPassthrough
    @Binding var showsSetup: Bool
    let retry: () -> Void
    let finish: (Bool?) -> Void
    @Environment(\.makeHDMIAudioTestPlayer) private var makePlayer
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 18) {
            (test.sample.title + Text(verbatim: " · \(test.sample.layout.rawValue)"))
                .font(.body)
                .foregroundStyle(palette.secondaryText)
            if test.sample == .dtsHDHighBitRate, test.phase == .ready || test.phase == .playing {
                Text("Check your receiver for DTS-HD. Listen for each of the eight speakers as it lights up.")
            } else if case .encoded(let format) = test.sample, test.phase == .ready || test.phase == .playing {
                switch format {
                case .eac3, .trueHD:
                    Text("Check your receiver for \(format.displayName). This 5.1 sample doesn’t include Dolby Atmos.")
                case .dtsHD:
                    Text("Check your receiver for DTS-HD. This 5.1 sample doesn’t include DTS:X.")
                case .ac3, .dts:
                    Text("Check that your receiver shows this input format, not PCM.")
                }
            }
            Spacer()
            switch test.phase {
            case .ready:
                if test.sample == .lpcm {
                    Text("Listen for sound from each speaker as it lights up. This test doesn’t use passthrough.")
                } else if test.sample == .height {
                    Text("Start at low volume. You may hear loud static. Listen for four height cues after the surrounds.")
                } else {
                    Text("Start at low volume. Incompatible equipment may play loud static.")
                }
                HStack(spacing: 36) {
                    if test.offeredAfterEnabling {
                        Button("Not now") { finish(nil) }
                            .accessibilityIdentifier("hdmi-skip")
                    }
                    Button("Start test", systemImage: "play.fill") { test.start(makePlayer) }
                        .accessibilityIdentifier("hdmi-start")
                    if test.sample != .lpcm {
                        HDMISetupButton(showsSetup: $showsSetup)
                    }
                }
            case .preparing, .playing:
                if test.phase == .preparing {
                    Text("Preparing HDMI…")
                } else {
                    Text(test.sample.solo(at: test.time)?.title ?? "All speakers")
                        .font(.title3)
                        .contentTransition(.opacity)
                        .animation(.easeInOut(duration: 0.24), value: test.sample.solo(at: test.time))
                        .accessibilityIdentifier("hdmi-channel")
                }
                Button("Stop", systemImage: "stop.fill") { finish(nil) }
                    .onPlayPauseCommand { finish(nil) }
            case .review:
                if let format = test.sample.passthroughFormat, test.sample != .height {
                    let enabled = selection.isSelected(test.sample)
                    Text("Did your receiver show \(format.displayName) as the input and play clear sound?")
                    HStack(spacing: 36) {
                        Button(enabled ? "Turn off" : "Leave off") { finish(false) }
                        Button(enabled ? "Keep enabled" : "Enable") { finish(true) }
                    }
                } else {
                    if test.sample == .lpcm {
                        Text("This was a speaker test, not passthrough. To check passthrough, choose Test next to a format.")
                    } else {
                        Text("Speaker test complete")
                    }
                    Button("Done") { finish(nil) }
                }
            case .failed(let reason):
                switch reason {
                case .noHDMI: Text("Select HDMI as the only Apple TV audio output, then try again.")
                case .unavailable:
                    if let format = test.sample.passthroughFormat {
                        Text("Plozz couldn’t start \(format.displayName) passthrough. No test audio was sent.")
                    } else {
                        Text("Apple TV couldn’t play the speaker test. Check your HDMI connection and try again.")
                    }
                case .interrupted: Text("Playback stopped before the test finished. Check your audio output and try again.")
                case .noSample: Text("The test track is missing.")
                }
                HStack(spacing: 36) {
                    Button("Done") { finish(nil) }
                    if reason != .noSample {
                        if test.sample != .lpcm {
                            HDMISetupButton(showsSetup: $showsSetup)
                        }
                        Button("Try again", action: retry)
                            .accessibilityIdentifier("hdmi-retry")
                    }
                }
            }
        }
        .multilineTextAlignment(.center)
        .font(.callout)
        .padding(.vertical, 20)
    }
}

private extension SpeakerChannel {
    var title: LocalizedStringResource {
        switch self {
        case .frontLeft: "Front Left"
        case .center: "Center"
        case .frontRight: "Front Right"
        case .surroundRight: "Surround Right"
        case .surroundLeft: "Surround Left"
        case .rearRight: "Rear Right"
        case .heightFrontLeft: "Front Left Height"
        case .heightFrontRight: "Front Right Height"
        case .heightRearRight: "Rear Right Height"
        case .heightRearLeft: "Rear Left Height"
        case .rearLeft: "Rear Left"
        case .subwoofer: "Subwoofer"
        }
    }
}
#endif
