#if os(tvOS)
import AVFoundation
import CoreModels
import CoreNetworking
import CoreUI
import SwiftUI

public extension EnvironmentValues {
    @Entry var makeHDMIAudioTestPlayer: (@MainActor @Sendable () -> any HDMIAudioTestPlaying)? = nil
}

@MainActor @Observable
final class HDMIListeningTest {
    enum Phase: Equatable {
        case ready, preparing, playing, review, failed(HDMIAudioTestError)
    }

    let sample: HDMIAudioSample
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

    init(_ sample: HDMIAudioSample) {
        self.sample = sample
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
    @State private var selectedSample = HDMIAudioSample.encoded(.ac3)
    @State private var pending: HDMIAudioFormat?
    @State private var showsSetup = false
    @FocusState private var focused: Control?

    private enum Control: Hashable {
        case choice(HDMIAudioSample), listen
    }

    private var highlightedSample: HDMIAudioSample {
        test?.sample ?? selectedSample
    }

    private var stage: SpatialStageState {
        let sample = highlightedSample
        let index: Int
        switch sample {
        case .encoded(let format): index = HDMIAudioFormat.allCases.firstIndex(of: format) ?? 0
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
                    HDMITrialControls(test: test, selection: selection, showsSetup: $showsSetup) { result in
                        if case .encoded(let format) = test.sample, let result { set(format, enabled: result) }
                        closeTrial()
                    }
                    .transition(.opacity.animation(reduceMotion ? nil : .easeInOut(duration: 0.32).delay(0.18)))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Text("Audio passthrough").font(.title2.bold())
                            Text("Choose which formats your receiver decodes.")
                                .foregroundStyle(palette.secondaryText)
                            choices
                            actions.padding(.top, 14)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(32)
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
        .tint(palette.accent)
        .background { AppBackground(palette: palette) }
        .onChange(of: focused) { _, control in
            if case .choice(let sample) = control { selectedSample = sample }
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
        .alert("Enable experimental passthrough?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { format in
            Button("Cancel", role: .cancel) {}
            Button("Enable") { set(format, enabled: true) }
        } message: { format in
            Text("If your equipment can’t decode \(format.rawValue), you may hear loud static or no sound. Start at low volume.")
        }
    }

    private var actions: some View {
        HStack(spacing: 28) {
            Button { test = HDMIListeningTest(selectedSample) } label: {
                selectedSample == .height ? Text("Test heights") : Text("Test \(selectedSample.name)")
            }
            .focused($focused, equals: .listen)
            .accessibilityIdentifier("hdmi-test")
            .onMoveCommand { direction in
                if direction == .left || direction == .up { focused = .choice(selectedSample) }
            }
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

    private var choices: some View {
        VStack(spacing: 12) {
            ForEach(HDMIAudioFormat.allCases.map(HDMIAudioSample.encoded) + [.lpcm, .height], id: \.self) { sample in
                Group {
                    switch sample {
                    case .encoded(let format):
                        let enabled = selection.formats.contains(format)
                        SettingsSwitchButton(isOn: enabled, flushLeading: false) {
                            if enabled { set(format, enabled: false) } else { pending = format }
                        } label: {
                            Text(verbatim: format.rawValue)
                        }
                        .accessibilityLabel(Text(verbatim: format.rawValue))
                        .accessibilityValue(enabled ? Text("On") : Text("Off"))
                    case .lpcm, .height:
                        Button { test = HDMIListeningTest(sample) } label: {
                            HStack {
                                if sample == .height { Text("Height speakers") } else { Text(verbatim: sample.name) }
                                Spacer()
                                if sample == .height {
                                    Text(verbatim: "\(sample.name) · \(sample.layout.rawValue)").settingsRowSecondary()
                                } else {
                                    Text("7.1 reference").settingsRowSecondary()
                                }
                            }
                            .font(SettingsRowMetrics.titleFont)
                            .frame(minHeight: SettingsRowMetrics.minHeight(.primary))
                            .padding(.vertical, SettingsRowMetrics.verticalPadding(.primary))
                            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                        }
                        .buttonStyle(SettingsFocusButtonStyle())
                    }
                }
                .accessibilityIdentifier(sample == .height ? "hdmi-choice-height" : "hdmi-choice-\(sample.name)")
                .focused($focused, equals: .choice(sample))
                .onPlayPauseCommand { test = HDMIListeningTest(sample) }
                .onMoveCommand { direction in
                    if direction == .right { focused = .listen }
                }
                .padding(.horizontal, 16)
                .settingsGroupSurface(cornerRadius: SettingsFormMetrics.groupCornerRadius)
            }
        }
    }

    private func set(_ format: HDMIAudioFormat, enabled: Bool) {
        if enabled { selection.formats.insert(format) } else { selection.formats.remove(format) }
    }

    private func closeTrial() {
        guard let test else { return }
        test.stop()
        self.test = nil
        focused = .listen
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
    let finish: (Bool?) -> Void
    @Environment(\.makeHDMIAudioTestPlayer) private var makePlayer
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 18) {
            Text(verbatim: "\(test.sample.name) · \(test.sample.layout.rawValue)")
                .font(.body)
                .foregroundStyle(palette.secondaryText)
            Spacer()
            switch test.phase {
            case .ready:
                if test.sample == .lpcm {
                    Text("Uncompressed audio · 24 seconds. Your system may combine channels.")
                } else if test.sample == .height {
                    Text("Start at low volume. You may hear loud static. Listen for four height cues after the surrounds.")
                } else {
                    Text("Start at low volume. Incompatible equipment may play loud static.")
                }
                HStack(spacing: 36) {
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
                if case .encoded(let format) = test.sample {
                    let enabled = selection.formats.contains(format)
                    Text("Did your receiver play \(format.rawValue) clearly?")
                    HStack(spacing: 36) {
                        Button(enabled ? "Turn off" : "Leave off") { finish(false) }
                        Button(enabled ? "Keep enabled" : "Enable") { finish(true) }
                    }
                } else {
                    Text("Speaker test complete")
                    Button("Done") { finish(nil) }
                }
            case .failed(let reason):
                switch reason {
                case .noHDMI: Text("Select HDMI as the only Apple TV audio output, then try again.")
                case .unavailable: Text("Check your receiver and Apple TV audio settings, then try again.")
                case .interrupted: Text("Playback stopped before the test finished. Check your audio output and try again.")
                case .noSample: Text("The test track is missing.")
                }
                Button("Done") { finish(nil) }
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
