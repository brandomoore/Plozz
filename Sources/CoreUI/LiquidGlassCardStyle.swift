#if canImport(SwiftUI)
import SwiftUI

public struct PlozzGlassCardModifier: ViewModifier {
    private let cornerRadius: CGFloat
    private let isFocused: Bool
    private let glassAtRest: Bool

    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzNativeFocusSurface) private var nativeSurface
    @Environment(\.plozzRestingCardSurface) private var restingSurface
    @Environment(\.plozzGradientCardSurface) private var gradientSurface
    #if os(tvOS)
    @Environment(\.gradientBackgroundsEnabled) private var gradientEnabled
    #endif

    public init(cornerRadius: CGFloat, isFocused: Bool, glassAtRest: Bool = true) {
        self.cornerRadius = cornerRadius
        self.isFocused = isFocused
        self.glassAtRest = glassAtRest
    }

    /// On tvOS 27, applying glass directly to an async image and text can loop in layout on
    /// focus. Keep the glass on a separate background layer.
    @available(iOS 26.0, tvOS 26.0, *)
    @ViewBuilder
    private func glassUnderlay() -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Color.clear
            .glassEffect(
                isFocused ? .regular.tint(palette.focusedCardGlassTint) : .regular,
                in: .rect(cornerRadius: cornerRadius)
            )
            .background {
                if isFocused && palette.isLight { shape.fill(palette.cardOpaqueSurface) }
            }
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if nativeSurface {
            content
        } else if reduceTransparency {
            #if os(tvOS)
            let idleSurface = gradientEnabled ? palette.opaqueGradientSurface : palette.raised
            #else
            let idleSurface = palette.raised
            #endif
            content
                .background {
                    if isFocused {
                        shape.fill(palette.liftSurface)
                    } else if glassAtRest {
                        shape.fill(idleSurface.fill)
                    }
                }
                .overlay {
                    if !isFocused && glassAtRest, let border = idleSurface.border {
                        shape.strokeBorder(border, lineWidth: idleSurface.borderWidth)
                    }
                }
                .clipShape(shape)
        } else if #available(iOS 26.0, tvOS 26.0, *) {
            content
                .background {
                    if isFocused {
                        glassUnderlay()
                    } else if glassAtRest {
                        shape.fill(restingSurface.fill)
                    }
                }
                .overlay {
                    if !isFocused && glassAtRest, let border = restingSurface.border {
                        shape.strokeBorder(border, lineWidth: restingSurface.borderWidth)
                    }
                }
                .clipShape(shape)
        } else {
            let idleSurface = gradientSurface ? restingSurface : SurfaceStyle(
                fill: Color.primary.opacity(0.07),
                border: Color.primary.opacity(0.10)
            )
            content
                .background {
                    shape.fill(isFocused ? palette.liftSurface : idleSurface.fill)
                }
                .overlay {
                    shape.strokeBorder(
                        isFocused ? Color.primary.opacity(0.10) : (idleSurface.border ?? .clear),
                        lineWidth: isFocused ? 1 : idleSurface.borderWidth
                    )
                }
                .clipShape(shape)
        }
    }
}

public struct PlozzMediaEdgeModifier: ViewModifier {
    private let cornerRadius: CGFloat
    private let cornerStyle: RoundedCornerStyle
    private let isEnabled: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzNativeFocusSurface) private var nativeSurface
    @Environment(\.plozzMetrics) private var metrics

    public init(cornerRadius: CGFloat, cornerStyle: RoundedCornerStyle = .continuous, isEnabled: Bool = true) {
        self.cornerRadius = cornerRadius
        self.cornerStyle = cornerStyle
        self.isEnabled = isEnabled
    }

    public func body(content: Content) -> some View {
        content.overlay {
            if isEnabled && !nativeSurface {
                let edge = RoundedRectangle(cornerRadius: cornerRadius, style: cornerStyle)
                if metrics.alignsHomeRails {
                    edge.strokeBorder(palette.mediaEdgeColor, lineWidth: 1.5)
                } else {
                    edge.inset(by: -0.5).stroke(palette.mediaEdgeColor, lineWidth: 1.5)
                }
            }
        }
    }
}

public struct PlozzCardButtonStyle: ButtonStyle {
    private let cornerRadius: CGFloat
    private let focusedScale: CGFloat

    public init(cornerRadius: CGFloat, focusedScale: CGFloat = PlozzTheme.Metrics.mediumFocusedCardScale) {
        self.cornerRadius = cornerRadius
        self.focusedScale = focusedScale
    }

    public func makeBody(configuration: Configuration) -> some View {
        CardBody(configuration: configuration, cornerRadius: cornerRadius, focusedScale: focusedScale)
    }

    private struct CardBody: View {
        let configuration: ButtonStyle.Configuration
        let cornerRadius: CGFloat
        let focusedScale: CGFloat
        @Environment(\.isFocused) private var isFocused
        @Environment(\.plozzCardFocusStyle) private var focusStyle

        var body: some View {
            if focusStyle.usesSystemEffect {
                configuration.label
                    .plozzGlassCard(cornerRadius: cornerRadius, isFocused: false)
                    .plozzSystemCardProjection(cornerRadius: cornerRadius)
            } else {
                configuration.label
                    .plozzGlassCard(cornerRadius: cornerRadius, isFocused: isFocused)
                    .shadow(color: .black.opacity(isFocused ? 0.36 : 0), radius: 20, y: 10)
                    .scaleEffect(isFocused ? (configuration.isPressed ? focusedScale * 0.97 : focusedScale) : 1)
                    .animation(.easeOut(duration: 0.18), value: isFocused)
                    .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            }
        }
    }
}

public extension View {
    func plozzGlassCard(cornerRadius: CGFloat, isFocused: Bool, glassAtRest: Bool = true) -> some View {
        modifier(PlozzGlassCardModifier(cornerRadius: cornerRadius, isFocused: isFocused, glassAtRest: glassAtRest))
    }

    func plozzFocusableCard(
        cornerRadius: CGFloat,
        variant: PlozzFocusableCardVariant = .filled
    ) -> some View {
        modifier(PlozzFocusableCardModifier(cornerRadius: cornerRadius, variant: variant))
    }

    func plozzMediaEdge(cornerRadius: CGFloat, cornerStyle: RoundedCornerStyle = .continuous, isEnabled: Bool = true) -> some View {
        modifier(PlozzMediaEdgeModifier(cornerRadius: cornerRadius, cornerStyle: cornerStyle, isEnabled: isEnabled))
    }

    func plozzCardButton(
        cornerRadius: CGFloat = PlozzTheme.Metrics.Radius.card,
        focusedScale: CGFloat = PlozzTheme.Metrics.mediumFocusedCardScale
    ) -> some View {
        plozzCardFocusButtonStyle(
            PlozzCardButtonStyle(cornerRadius: cornerRadius, focusedScale: focusedScale),
            cornerRadius: cornerRadius
        )
    }

    /// Live glass needs the real backdrop. Isolating it in a drawing or compositing group can
    /// crash the render server when the card gains focus.
    @ViewBuilder
    func plozzCardRasterize(reduceTransparency: Bool) -> some View {
        modifier(CardRasterization(reduceTransparency: reduceTransparency))
    }

    func plozzGlassPanel(cornerRadius: CGFloat, scrimOpacity: Double = 0.1, refractEdgesOnly: Bool = false) -> some View {
        modifier(PlozzGlassPanelModifier(cornerRadius: cornerRadius, scrimOpacity: scrimOpacity, refractEdgesOnly: refractEdgesOnly))
    }
}

public enum PlozzFocusableCardVariant: Sendable {
    case filled
    case borderless(focusPadding: CGFloat = 18)
}

private struct CardRasterization: ViewModifier {
    let reduceTransparency: Bool
    @Environment(\.plozzCardFocusStyle) private var style

    func body(content: Content) -> some View {
        if reduceTransparency && !style.usesSystemEffect {
            content.drawingGroup()
        } else {
            content
        }
    }
}

public struct PlozzFocusableCardModifier: ViewModifier {
    private let cornerRadius: CGFloat
    private let variant: PlozzFocusableCardVariant
    @PlozzCardFocus private var focused: Bool
    @Environment(\.themePalette) private var palette
    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.plozzCardFocusStyle) private var focusStyle
    @Environment(\.plozzRestingCardSurface) private var restingSurface
    @Environment(\.plozzNativeInformationFocus) private var informationFocus

    public init(
        cornerRadius: CGFloat,
        variant: PlozzFocusableCardVariant = .filled
    ) {
        self.cornerRadius = cornerRadius
        self.variant = variant
    }

    private var focusPadding: CGFloat {
        switch variant {
        case .filled: 0
        case .borderless(let padding): padding
        }
    }

    public func body(content: Content) -> some View {
        #if os(tvOS)
        if focusStyle.usesSystemEffect {
            if informationFocus {
                Button {} label: { content.padding(focusPadding) }
                    .modifier(NativeInformationCardStyle(cornerRadius: cornerRadius))
                    .accessibilityRemoveTraits(.isButton)
            } else {
                NativeTVCard(content: content.padding(focusPadding), focus: $focused, isEnabled: true, action: {})
                    .focused($focused.focusState)
                    .zIndex(focused ? 1 : 0)
                    .accessibilityRemoveTraits(.isButton)
            }
        } else {
            content
                .background { surface }
                .focusable(true)
                .focused($focused.focusState)
                .focusEffectDisabled()
                .scaleEffect(focused ? PlozzTheme.Metrics.readOnlyFocusedCardScale : 1)
                .zIndex(focused ? 1 : 0)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
        #else
        content.background { surface }
        #endif
    }

    @ViewBuilder
    private var surface: some View {
        let surfaceCorner = cornerRadius
        let shape = RoundedRectangle(cornerRadius: surfaceCorner, style: .continuous)

        if focused && !focusStyle.usesSystemEffect {
            if reduceTransparency {
                shape
                    .fill(palette.raised.fill)
                    .overlay {
                        shape.strokeBorder(palette.primaryText.opacity(0.9), lineWidth: 4)
                    }
                    .padding(-focusPadding)
                    .shadow(color: .black.opacity(0.30), radius: 14, y: 7)
            } else {
                Color.clear
                    .plozzGlassCard(cornerRadius: surfaceCorner, isFocused: true)
                    .padding(-focusPadding)
                    .shadow(color: .black.opacity(0.30), radius: 18, y: 9)
            }
        } else if case .filled = variant {
            let style = restingSurface
            shape
                .fill(style.fill)
                .overlay {
                    if let border = style.border {
                        shape.strokeBorder(border, lineWidth: style.borderWidth)
                    }
                }
                .modifier(OptionalSurfaceShadow(shadow: style.shadow))
        }
    }
}

public struct PlozzGlassPanelModifier: ViewModifier {
    private let cornerRadius: CGFloat
    private let scrimOpacity: Double
    private let refractEdgesOnly: Bool

    @Environment(\.plozzReduceTransparency) private var reduceTransparency
    @Environment(\.themePalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    public init(cornerRadius: CGFloat, scrimOpacity: Double = 0.1, refractEdgesOnly: Bool = false) {
        self.cornerRadius = cornerRadius
        self.scrimOpacity = scrimOpacity
        self.refractEdgesOnly = refractEdgesOnly
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let scrim = (colorScheme == .dark ? Color.black : Color.white).opacity(scrimOpacity)

        // A full-panel blur samples live video every frame and can stall playback.
        if refractEdgesOnly {
            content
                .background { shape.fill(scrim) }
                .modifier(RefractiveRimGlass(cornerRadius: cornerRadius))
                .clipShape(shape)
        } else {
            content
                .background { shape.fill(scrim) }
                .modifier(GlassSurface(shape: shape, reduceTransparency: reduceTransparency, palette: palette))
                .overlay { shape.strokeBorder(palette.cardBorder.opacity(0.6), lineWidth: 1) }
                .clipShape(shape)
        }
    }
}

private struct RefractiveRimGlass: ViewModifier {
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content.overlay { shape.strokeBorder(fauxRim, lineWidth: 1) }
    }

    private var fauxRim: LinearGradient {
        LinearGradient(
            colors: [.white.opacity(0.22), .white.opacity(0.20), .white.opacity(0.18)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

private struct GlassSurface: ViewModifier {
    let shape: RoundedRectangle
    let reduceTransparency: Bool
    let palette: ThemePalette

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background { shape.fill(palette.cardSurface) }
        } else if #available(iOS 26.0, tvOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

#endif
