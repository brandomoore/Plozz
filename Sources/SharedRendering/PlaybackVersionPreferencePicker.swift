#if canImport(SwiftUI)
import CoreModels
import SwiftUI

public struct VersionDisplayPicker: View {
    @Binding private var useServerFormatting: Bool

    public init(useServerFormatting: Binding<Bool>) {
        _useServerFormatting = useServerFormatting
    }

    public var body: some View {
        Picker("Version display", selection: $useServerFormatting) {
            Text("Plozz Standard").tag(false)
            Text("Server Formatting").tag(true)
        }
        .accessibilityIdentifier("playback-version-display")
    }
}

public struct PlaybackVersionPreferencePicker<PickerModifier: ViewModifier>: View {
    @Bindable private var model: PlaybackSettingsModel
    private let pickerModifier: PickerModifier

    package init(model: PlaybackSettingsModel, pickerModifier: PickerModifier) {
        self.model = model
        self.pickerModifier = pickerModifier
    }

    #if !os(iOS)
    public init(model: PlaybackSettingsModel) where PickerModifier == EmptyModifier {
        self.init(model: model, pickerModifier: EmptyModifier())
    }
    #endif

    public var body: some View {
        HStack {
            Picker("Version selection", selection: $model.settings.versionSelectionMode) {
                if model.settings.versionSelectionMode == nil {
                    Text("Choose on first play")
                        .tag(Optional<PlaybackVersionSelectionMode>.none)
                        .disabled(true)
                }
                ForEach(PlaybackVersionSelectionMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(Optional(mode))
                }
            }
            .modifier(pickerModifier)
            .accessibilityIdentifier("playback-version-selection")
            if model.settings.versionSelectionMode == .automatic {
                AutomaticVersionInfoButton()
            }
        }
        .accessibilityElement(children: .contain)
    }
}
#endif
