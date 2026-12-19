#if canImport(SwiftUI)
import CoreModels
import CoreUI
import SwiftUI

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
struct HDMIAudioPassthroughControl: View {
    @AppStorage(HDMIAudioPassthrough.storageKey) private var mode = HDMIAudioPassthrough.off
    @State private var pending: HDMIAudioPassthrough?
    @FocusState private var menuFocused: Bool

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
        } description: {
            Text("On Apple TV, go to Settings → Video and Audio → Audio Format. Continuous Audio Connection must be off, and HDMI must be the only audio output.\nStandard: AC-3, E-AC-3 and DTS core. The lossless option also tries TrueHD and DTS-HD.")
        }
        .alert("Enable experimental passthrough?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { choice in
            Button("Cancel", role: .cancel) {}
            Button("Enable") { mode = choice }
        } message: { choice in
            if choice == .includeLossless {
                Text("Connect Apple TV directly to a compatible receiver. TrueHD and DTS-HD may produce loud static or no sound. Lower the receiver volume before playing.")
            } else {
                Text("An incompatible HDMI receiver may produce loud static or no sound. Lower the receiver volume before playing.")
            }
        }
        .onChange(of: pending) { _, choice in
            if choice == nil { menuFocused = true }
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
