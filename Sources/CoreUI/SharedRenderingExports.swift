@_exported import SharedRendering

#if os(iOS)
import CoreModels
import SwiftUI

public struct PlaybackVersionMenuStyle: ViewModifier {
    public func body(content: Content) -> some View {
        content.settingsMenuPicker(inset: false)
    }
}

public extension PlaybackVersionPreferencePicker where PickerModifier == PlaybackVersionMenuStyle {
    init(model: PlaybackSettingsModel) {
        self.init(model: model, pickerModifier: PlaybackVersionMenuStyle())
    }
}
#endif
