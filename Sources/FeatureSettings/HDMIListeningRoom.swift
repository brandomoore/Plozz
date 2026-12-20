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
    private static let stride = 9
    private var frame: Int { Int(min(time, sample.duration) * 50) * Self.stride }
    var level: Float {
        envelope.indices.contains(frame) ? Float(envelope[frame]) / 255 : 0
    }

    // A silent frame in a tutti phrase still has a layout; nil means no ensemble.
    var ensemble: SIMD8<Float>? {
        guard phase == .playing, sample.solo(at: time) == nil else { return nil }
        let start = frame + 1
        guard start + 8 <= envelope.count else { return .zero }
        return SIMD8<Float>(envelope[start..<(start + 8)].map(Float.init)) / 255
    }
    @ObservationIgnored private var player: (any HDMIAudioTestPlaying)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var timeout: Task<Void, Never>?

    init(_ sample: HDMIAudioSample) {
        self.sample = sample
        // Precomputed from the finished sample, never from encoded HDMI bursts.
        if let url = Bundle.main.url(forResource: sample.assetName, withExtension: "rms", subdirectory: "HDMITests"),
           let data = try? Data(contentsOf: url), data.count == Int(sample.duration * 50) * Self.stride {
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State var test: HDMIListeningTest?
    @State private var selectedSample = HDMIAudioSample.encoded(.ac3)
    @State private var pending: HDMIAudioFormat?
    @State private var showsSetup = false
    @FocusState private var focused: Control?

    private enum Control: Hashable {
        case choice(HDMIAudioSample), listen, options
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
        }
        return SpatialStageState(layout: sample.layout,
                                 activeChannel: test?.phase == .playing ? sample.solo(at: test?.time ?? 0) : nil,
                                 audioLevel: test?.level ?? 0,
                                 mode: test == nil ? .sidebarPreview : .fullScreenTest,
                                 previewYaw: (Float(index) - 2.5) * 0.026,
                                 ensemble: test?.ensemble)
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
                    HDMITrialControls(test: test, selection: selection) { result in
                        if case .encoded(let format) = test.sample, let result { set(format, enabled: result) }
                        closeTrial()
                    }
                    .transition(.opacity.animation(reduceMotion ? nil : .easeInOut(duration: 0.32).delay(0.18)))
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            Text("Audio passthrough").font(.title2.bold())
                            Text("Choose which formats your receiver decodes.")
                                .foregroundStyle(ThemePalette.dark.secondaryText)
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
        .environment(\.themePalette, .dark)
        .environment(\.colorScheme, .dark)
        .tint(.white)
        .background { Color.black.ignoresSafeArea() }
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
            Text("HDMI only. In Apple TV Settings → Video and Audio, turn off Enhance Dialogue and Reduce Loud Sounds. Under Audio Format, turn off Continuous Audio Connection and turn on Dolby Atmos.")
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
            Spacer(minLength: 0)
            Button { test = HDMIListeningTest(selectedSample) } label: {
                Text("Test \(selectedSample.name)")
                    .frame(minWidth: 335)
            }
            .focused($focused, equals: .listen)
            .accessibilityIdentifier("hdmi-test")
            .onMoveCommand { direction in
                if direction == .left || direction == .up { focused = .choice(selectedSample) }
            }
            Menu {
                Button("Apple TV setup") { showsSetup = true }
                if !selection.formats.isEmpty {
                    Button("Turn all off") { selection = .off }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("More options")
            .focused($focused, equals: .options)
            Spacer(minLength: 0)
        }
    }

    private var choices: some View {
        VStack(spacing: 12) {
            ForEach(HDMIAudioFormat.allCases.map(HDMIAudioSample.encoded) + [.lpcm], id: \.self) { sample in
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
                    case .lpcm:
                        Button { test = HDMIListeningTest(.lpcm) } label: {
                            HStack {
                                Text(verbatim: sample.name)
                                Spacer()
                                Text("7.1 reference").settingsRowSecondary()
                            }
                            .font(SettingsRowMetrics.titleFont)
                            .frame(minHeight: SettingsRowMetrics.minHeight(.primary))
                            .padding(.vertical, SettingsRowMetrics.verticalPadding(.primary))
                            .padding(.horizontal, SettingsRowMetrics.horizontalPadding)
                        }
                        .buttonStyle(SettingsFocusButtonStyle())
                    }
                }
                .accessibilityIdentifier("hdmi-choice-\(sample.name)")
                .focused($focused, equals: .choice(sample))
                .onPlayPauseCommand { test = HDMIListeningTest(sample) }
                .onMoveCommand { direction in
                    if direction == .right { focused = .listen }
                }
                .padding(.horizontal, 16)
                .background(ThemePalette.dark.cardSurface, in: RoundedRectangle(cornerRadius: SettingsFormMetrics.groupCornerRadius))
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

private struct HDMITrialControls: View {
    let test: HDMIListeningTest
    let selection: HDMIAudioPassthrough
    let finish: (Bool?) -> Void
    @Environment(\.makeHDMIAudioTestPlayer) private var makePlayer

    var body: some View {
        VStack(spacing: 18) {
            Text(verbatim: "\(test.sample.name) · \(test.sample.layout.rawValue)")
                .font(.body)
                .foregroundStyle(ThemePalette.dark.secondaryText)
            Spacer()
            switch test.phase {
            case .ready:
                if test.sample == .lpcm {
                    Text("Uncompressed audio · 24 seconds. Your system may combine channels.")
                } else {
                    Text("Start at low volume. Incompatible equipment may play loud static.")
                }
                Button("Start test", systemImage: "play.fill") { test.start(makePlayer) }
                    .accessibilityIdentifier("hdmi-start")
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
        case .rearLeft: "Rear Left"
        case .subwoofer: "Subwoofer"
        }
    }
}
#endif
