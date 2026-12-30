#if canImport(SwiftUI)
import SwiftUI

private struct SonosReduceTransparencyKey: EnvironmentKey { static let defaultValue = false }
private struct SonosReduceMotionKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Reduce Transparency, carried by hand into hosted subtrees that do not inherit the system environment.
    var sonosReduceTransparency: Bool {
        get { self[SonosReduceTransparencyKey.self] }
        set { self[SonosReduceTransparencyKey.self] = newValue }
    }
    /// Reduce Motion, carried the same way.
    var sonosReduceMotion: Bool {
        get { self[SonosReduceMotionKey.self] }
        set { self[SonosReduceMotionKey.self] = newValue }
    }
}

/// The colours the Sonos screens share: a white focus plate with dark text (inverted in a light theme), and
/// the quiet tints the mock draws text and hairlines in.
struct SonosInk {
    let scheme: ColorScheme

    var plate: Color { scheme == .dark ? Color(white: 0.96) : Color(white: 0.08) }
    var onPlate: Color { scheme == .dark ? Color(white: 0.04) : .white }
    func text(_ opacity: Double = 1) -> Color { Color.primary.opacity(opacity) }
    func onPlateText(_ opacity: Double = 1) -> Color { onPlate.opacity(opacity) }
    func ink(_ opacity: Double, focused: Bool) -> Color { focused ? onPlateText(opacity * 0.7) : text(opacity) }

    /// Strengths from the mock: t2 .7, t3 .46, row names .86, hairlines .075, resting groove .11, fill .56.
    static let secondary = 0.7
    static let tertiary = 0.46
}

/// A sheet of glass behind a piece of the Sonos UI: native Liquid Glass on tvOS 26 / iOS 26, a material below,
/// and a solid tint when Reduce Transparency is on. Drawn as a background underlay (never wrapped around
/// focusable content), as the rest of the app does, so focus never stalls.
struct SonosGlass<S: InsettableShape>: View {
    let shape: S
    var brighter = false
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.sonosReduceTransparency) private var carriedReduceTransparency

    init(shape: S, brighter: Bool = false) {
        self.shape = shape
        self.brighter = brighter
    }

    var body: some View {
        if systemReduceTransparency || carriedReduceTransparency {
            shape.fill(Color.primary.opacity(brighter ? 0.2 : 0.1))
        } else if #available(iOS 26.0, tvOS 26.0, *) {
            Color.clear
                .glassEffect(brighter ? .regular.tint(.white.opacity(0.12)) : .regular, in: shape)
        } else {
            shape.fill(.ultraThinMaterial)
                .overlay { shape.fill(Color.white.opacity(brighter ? 0.12 : 0)) }
        }
    }
}

/// A pill button: glass at rest, the white focus plate when focused. `quiet` is the dimmer "Look again" / "Clear" look.
struct SonosPillStyle: ButtonStyle {
    var height: CGFloat
    var horizontalPadding: CGFloat
    var font: Font
    var quiet = false
    var focusScale: CGFloat = 1.05

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, style: self)
    }

    private struct PillBody: View {
        let configuration: Configuration
        let style: SonosPillStyle
        @Environment(\.isFocused) private var isFocused
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
        @Environment(\.sonosReduceMotion) private var carriedReduceMotion
        private var reduceMotion: Bool { systemReduceMotion || carriedReduceMotion }

        var body: some View {
            let ink = SonosInk(scheme: scheme)
            configuration.label
                .font(style.font)
                .foregroundStyle(isFocused ? ink.onPlate : ink.text(style.quiet ? 0.6 : 0.86))
                .padding(.horizontal, style.horizontalPadding)
                .frame(height: style.height)
                .background {
                    if isFocused {
                        Capsule().fill(ink.plate).shadow(color: .black.opacity(0.4), radius: 14, y: 10)
                    } else {
                        SonosGlass(shape: Capsule())
                    }
                }
                .scaleEffect(isFocused && !reduceMotion ? style.focusScale : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isFocused)
        }
    }
}
#endif
