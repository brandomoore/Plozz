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
    @State private var showsRoom = false
    private var value: Text { mode == .off ? Text("Off") : Text("\(mode.formats.count) selected") }

    var body: some View {
        Button { showsRoom = true } label: {
            SettingsSectionLabel(title: Text("HDMI audio passthrough"), icon: nil, assetIcon: nil,
                                 value: value, subtitle: nil, isExperimental: true)
        }
        .buttonStyle(SettingsFocusButtonStyle(size: .contained))
        .accessibilityLabel(Text("HDMI audio passthrough") + Text(verbatim: ", ") + Text("Experimental"))
        .accessibilityValue(value)
        .accessibilityIdentifier("hdmi-audio-passthrough")
        .plozzFullScreenCover(isPresented: $showsRoom) { HDMIListeningRoom(selection: $mode) }
    }
}
#endif
#endif
