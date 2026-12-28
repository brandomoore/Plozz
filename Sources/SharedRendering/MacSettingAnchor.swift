#if os(macOS)
import SwiftUI

extension EnvironmentValues {
    @Entry package var macSettingsTarget: String? = nil
}

private struct MacSettingAnchor: ViewModifier {
    let id: String
    @Environment(\.macSettingsTarget) private var target

    func body(content: Content) -> some View {
        content
            .overlay {
                if target == id {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(.primary.opacity(0.7), lineWidth: 1.5)
                        .padding(-5).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .id(id)
    }
}

extension View {
    package func macSetting(_ id: String) -> some View {
        modifier(MacSettingAnchor(id: id))
    }
}
#endif
