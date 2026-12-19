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
            Text("Only applies when audio needs conversion. Turn off for surround sound over regular HDMI ARC.")
        }
    }
}

#if os(tvOS)
struct HDMIAudioPassthroughControl: View {
    @AppStorage(HDMIAudioPassthrough.storageKey) private var mode = HDMIAudioPassthrough.off
    @State private var pending: HDMIAudioPassthrough?
    @FocusState private var menuFocused: Bool

    private var confirmationTitle: LocalizedStringResource {
        pending == .includeLossless ? "Try lossless audio passthrough?" : "Enable experimental passthrough?"
    }

    var body: some View {
        SettingsDescribedControl {
            SettingsMenuRow(title: "HDMI audio passthrough", value: Text(mode.title), isExperimental: true) {
                Picker("HDMI audio passthrough", selection: selection) {
                    ForEach(HDMIAudioPassthrough.allCases, id: \.self) { option in
                        Text(option.menuTitle).tag(option)
                    }
                }
            }
            .accessibilityIdentifier("hdmi-audio-passthrough")
            .focused($menuFocused)
        } description: {
            Text("HDMI only. Turn off Continuous Audio Connection in Apple TV Settings → Video and Audio → Audio Format.")
        }
        .alert(Text(confirmationTitle), isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { choice in
            Button("Cancel", role: .cancel) {}
            Button("Enable") { mode = choice }
        } message: { choice in
            if choice == .includeLossless {
                Text("Connect Apple TV directly to a compatible receiver. You may hear loud static or no sound. Start playback at low volume.")
            } else {
                Text("An incompatible TV or receiver may produce loud static or no sound. Start playback at low volume.")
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
