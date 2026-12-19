#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI
#if os(tvOS)
import AVFAudio
#endif

public struct LosslessAudioControl: View {
    @AppStorage private var isEnabled: Bool

    public init(defaults: UserDefaults = .standard) {
        _isEnabled = AppStorage(
            wrappedValue: LosslessAudioSettingsStore.defaultEnabled,
            LosslessAudioSettingsStore.storageKey,
            store: defaults
        )
    }

    public var body: some View {
        SettingsDescribedControl {
            Toggle(isOn: $isEnabled) {
                Text("Prefer lossless audio")
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("lossless-surround-toggle")
        } description: {
            Text("Turn off for surround sound over regular HDMI ARC, which requires compressed audio.")
        }
    }
}

#if os(tvOS)
extension EnvironmentValues {
    @Entry package var playbackOutputPorts: @Sendable () -> [AVAudioSession.Port] = {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
    }
}

struct HDMIAudioPassthroughControl: View {
    @AppStorage(HDMIAudioPassthrough.storageKey) private var mode = HDMIAudioPassthrough.off
    @Environment(\.playbackOutputPorts) private var outputPorts
    @Environment(\.scenePhase) private var scenePhase
    @State private var routeRevision = 0
    @State private var hdmiOnly: Bool?
    @State private var pending: HDMIAudioPassthrough?
    @FocusState private var menuFocused: Bool

    nonisolated static func isHDMIOnly(_ outputs: [AVAudioSession.Port]) -> Bool {
        !outputs.isEmpty && outputs.allSatisfy { $0 == .HDMI }
    }

    var body: some View {
        SettingsDescribedControl {
            SettingsMenuRow(title: "HDMI audio passthrough (Experimental)", value: Text(mode.title)) {
                Picker("HDMI audio passthrough", selection: selection) {
                    ForEach(HDMIAudioPassthrough.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
            }
            .accessibilityIdentifier("hdmi-audio-passthrough")
            .focused($menuFocused)
            .disabled(hdmiOnly != true)
        } description: {
            if hdmiOnly == false {
                Text("Passthrough is inactive. Switch audio output to HDMI to use your saved setting.")
            } else {
                Text("Sends supported audio to your receiver for decoding. Turn off Continuous Audio Connection in Apple TV settings.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in
            routeRevision += 1
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { routeRevision += 1 }
        }
        .task(id: routeRevision) {
            let available = await Task.detached(priority: .userInitiated) { [outputPorts] in
                Self.isHDMIOnly(outputPorts())
            }.value
            guard !Task.isCancelled else { return }
            hdmiOnly = available
            if !available { pending = nil }
        }
        .alert("Enable experimental passthrough?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { choice in
            Button("Cancel", role: .cancel) {}
            Button("Enable") {
                if hdmiOnly == true { mode = choice }
            }
        } message: { choice in
            if choice == .includeLossless {
                Text("Connect Apple TV directly to a compatible receiver. TrueHD and DTS-HD may produce loud static or no sound. Lower the receiver volume before playing.")
            } else {
                Text("An incompatible HDMI receiver may produce loud static or no sound. Lower the receiver volume before playing.")
            }
        }
        .onChange(of: pending) { _, choice in
            if choice == nil, hdmiOnly == true { menuFocused = true }
        }
    }

    private var selection: Binding<HDMIAudioPassthrough> {
        Binding(get: { mode }, set: { choice in
            guard choice != mode else { return }
            if choice == .off || mode == .includeLossless {
                mode = choice
            } else {
                pending = choice
            }
        })
    }
}
#endif
#endif
