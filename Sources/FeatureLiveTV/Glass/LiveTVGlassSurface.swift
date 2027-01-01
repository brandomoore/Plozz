#if os(tvOS)
import CoreUI
import SwiftUI

struct LiveTVGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    var tinted = true
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzReducePanelGlass) private var reducePanelGlass
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background { surface(shape) }
            .shadow(color: .black.opacity(0.7), radius: 45, x: 0, y: 40)
    }

    @ViewBuilder
    private func surface(_ shape: RoundedRectangle) -> some View {
        let isPureBlack = palette == .pureBlack
        let rim = ThemePalette.darkHairline.opacity(isPureBlack ? 0.22 : 0.18)
        if reducePanelGlass || reduceTransparency {
            shape.fill(palette.overlay.fill)
                .overlay { shape.strokeBorder(palette.overlay.border ?? rim, lineWidth: 1) }
        } else if #available(tvOS 26.0, *) {
            let tintOpacity = isPureBlack ? 0.55 : PrototypePlayingGlass.panelTintOpacity
            PlayerNativeGlassSurface(shape, glass: tinted ? .regular.tint(.black.opacity(tintOpacity)) : .regular)
                .overlay { shape.strokeBorder(rim, lineWidth: 1) }
        } else {
            shape.fill(.ultraThinMaterial)
                .overlay { shape.fill(Color.black.opacity(isPureBlack ? 0.68 : 0.45)) }
                .overlay { shape.strokeBorder(rim, lineWidth: 1) }
        }
    }
}

extension View {
    func liveTVGlassSurface(cornerRadius: CGFloat, tinted: Bool = true) -> some View {
        modifier(LiveTVGlassSurface(cornerRadius: cornerRadius, tinted: tinted))
    }
}


struct LiveTVGlassButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

enum LiveTVGlassInk {
    static let focusedFill = Color(red: 0xf5 / 255, green: 0xf5 / 255, blue: 0xf7 / 255)
    static let focusedInk = Color(red: 0x0b / 255, green: 0x0b / 255, blue: 0x0d / 255)
    static let selectedCheck = Color(red: 0x4a / 255, green: 0xa3 / 255, blue: 0xff / 255)
    static let focusedCheck = Color(red: 0x1a / 255, green: 0x6f / 255, blue: 0xe0 / 255)
    static let secondary = Color.white.opacity(0.55)
    static let menuFocusedFill = Color.white.opacity(0.94)
    static let menuFocusedInk = focusedInk
    static let menuCount = Color.white.opacity(0.5)
    static let menuTertiary = Color.white.opacity(0.6)
    static let menuSecondary = Color.white.opacity(0.6)
}
#endif
