#if canImport(SwiftUI)
import SwiftUI
import CoreModels
#if canImport(UIKit)
import UIKit
#endif

public enum SurfaceLevel: Sendable {
    case raised
    case overlay
}

public struct SurfaceShadow: Equatable, Sendable {
    public let color: Color
    public let radius: CGFloat
    public let y: CGFloat
    public init(color: Color, radius: CGFloat, y: CGFloat) {
        self.color = color
        self.radius = radius
        self.y = y
    }
}

public struct SurfaceStyle: Equatable, Sendable {
    public let fill: Color
    public let border: Color?
    public let borderWidth: CGFloat
    public let shadow: SurfaceShadow?
    public init(fill: Color, border: Color? = nil, borderWidth: CGFloat = 1, shadow: SurfaceShadow? = nil) {
        self.fill = fill
        self.border = border
        self.borderWidth = borderWidth
        self.shadow = shadow
    }
}

public struct ThemePalette: Equatable, Sendable {
    public let backgroundBase: Color
    public let backgroundSecondary: Color
    public let settingsBackground: Color
    public let cardSurface: Color
    public let cardBorder: Color
    public let primaryText: Color
    public let secondaryText: Color
    public let tertiaryText: Color
    public let accent: Color
    public var onAccent: Color { isLight ? .white : .black }
    public let errorText: Color
    public let topGlow: Color?

    // MARK: Focused-card glass treatment (ported 1:1 from Strozz)

    public let focusedCardGlassTint: Color
    public let liftSurface: Color
    public let cardOpaqueSurface: Color
    public let cardOpaqueBorder: Color
    public let raised: SurfaceStyle
    public let overlay: SurfaceStyle
    public let separator: Color
    public let fill: Color
    public let fillSubtle: Color
    public let isLight: Bool

    public var dialogBackdropOpacity: Double { isLight ? 0.4 : 0.85 }

    public var toast: SurfaceStyle {
        SurfaceStyle(
            fill: isLight ? .white : Color(red: 0.24, green: 0.25, blue: 0.27),
            border: isLight ? Color.black.opacity(0.06) : Color.white.opacity(0.12),
            shadow: SurfaceShadow(color: .black.opacity(isLight ? 0.10 : 0.20), radius: 12, y: 4)
        )
    }

    init(
        backgroundBase: Color,
        backgroundSecondary: Color,
        settingsBackground: Color,
        cardSurface: Color,
        cardBorder: Color,
        primaryText: Color,
        secondaryText: Color,
        tertiaryText: Color,
        accent: Color,
        errorText: Color,
        topGlow: Color?,
        focusedCardGlassTint: Color,
        liftSurface: Color,
        cardOpaqueSurface: Color,
        cardOpaqueBorder: Color,
        raised: SurfaceStyle,
        overlay: SurfaceStyle,
        separator: Color,
        fill: Color,
        fillSubtle: Color,
        isLight: Bool
    ) {
        self.backgroundBase = backgroundBase
        self.backgroundSecondary = backgroundSecondary
        self.settingsBackground = settingsBackground
        self.cardSurface = cardSurface
        self.cardBorder = cardBorder
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.tertiaryText = tertiaryText
        self.accent = accent
        self.errorText = errorText
        self.topGlow = topGlow
        self.focusedCardGlassTint = focusedCardGlassTint
        self.liftSurface = liftSurface
        self.cardOpaqueSurface = cardOpaqueSurface
        self.cardOpaqueBorder = cardOpaqueBorder
        self.raised = raised
        self.overlay = overlay
        self.separator = separator
        self.fill = fill
        self.fillSubtle = fillSubtle
        self.isLight = isLight
    }

    public func surface(_ level: SurfaceLevel) -> SurfaceStyle {
        switch level {
        case .raised: return raised
        case .overlay: return overlay
        }
    }
}

// MARK: - Concrete palettes

public extension ThemePalette {
    static let gradientSurfaceFillOpacity = 0.05
    static let detailGradientSurfaceFillOpacity = 0.12

    var backgroundGradientIntensity: Double { self == .pureBlack ? 0.75 : 1 }

    var gradientSurfaceTint: Color { isLight ? .black : .white }

    var gradientSurface: SurfaceStyle {
        gradientSurface(fillOpacity: Self.gradientSurfaceFillOpacity)
    }

    var opaqueGradientSurface: SurfaceStyle {
        SurfaceStyle(
            fill: self == .dark ? raised.fill.mix(with: .white, by: 0.08) : raised.fill,
            border: raised.border ?? cardBorder,
            borderWidth: raised.borderWidth, shadow: raised.shadow
        )
    }

    func gradientSurface(fillOpacity: Double) -> SurfaceStyle {
        SurfaceStyle(
            fill: gradientSurfaceTint.opacity(fillOpacity),
            border: gradientSurfaceTint.opacity(fillOpacity),
            shadow: raised.shadow
        )
    }

    static func brandAccent(isLight: Bool) -> Color {
        isLight ? Color.black.opacity(0.90) : .white
    }

    static let darkHairline = Color(red: 0.62, green: 0.68, blue: 0.76)

    static let brandBlue = Color(red: 0.0, green: 0.643, blue: 0.863) // #00A4DC

    var mediaEdgeColor: Color {
        #if canImport(UIKit)
        let base = UIColor(backgroundSecondary)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getRed(&r, green: &g, blue: &b, alpha: &a)
        let lift: CGFloat = 0.09
        return Color(
            red: Double(r + (1 - r) * lift),
            green: Double(g + (1 - g) * lift),
            blue: Double(b + (1 - b) * lift)
        )
        #else
        return backgroundSecondary
        #endif
    }

    var informationSurface: Color {
        #if canImport(UIKit)
        let base = UIColor(backgroundBase)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getRed(&r, green: &g, blue: &b, alpha: &a)
        if isLight {
            let darken: CGFloat = 0.045
            return Color(
                red: Double(r * (1 - darken)),
                green: Double(g * (1 - darken)),
                blue: Double(b * (1 - darken))
            )
        }
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        if luminance < 0.05 {
            let darken: CGFloat = 0.30
            return Color(
                red: Double(r * (1 - darken)),
                green: Double(g * (1 - darken)),
                blue: Double(b * (1 - darken))
            )
        }
        let lift: CGFloat = 0.014
        return Color(
            red: Double(r + (1 - r) * lift),
            green: Double(g + (1 - g) * lift),
            blue: Double(b + (1 - b) * lift)
        )
        #else
        return backgroundSecondary
        #endif
    }

    static let dark = ThemePalette(
        backgroundBase: Color(red: 0.13, green: 0.13, blue: 0.14),
        backgroundSecondary: Color(red: 0.09, green: 0.09, blue: 0.10),
        settingsBackground: Color(red: 0.09, green: 0.09, blue: 0.10),
        cardSurface: Color(red: 0.10, green: 0.10, blue: 0.12),
        cardBorder: Color.white.opacity(0.16),
        primaryText: .white,
        secondaryText: Color.white.opacity(0.60),
        tertiaryText: Color.white.opacity(0.36),
        accent: ThemePalette.brandAccent(isLight: false),
        errorText: Color(red: 1.0, green: 0.42, blue: 0.40),
        topGlow: ThemePalette.brandBlue.opacity(0.075),
        focusedCardGlassTint: Color.white.opacity(0.13),
        liftSurface: .white,
        cardOpaqueSurface: Color(red: 0.10, green: 0.10, blue: 0.12),
        cardOpaqueBorder: Color.white.opacity(0.16),
        raised: SurfaceStyle(fill: Color(red: 0.16, green: 0.16, blue: 0.175)),
        overlay: SurfaceStyle(
            fill: Color(red: 0.18, green: 0.18, blue: 0.195),
            border: ThemePalette.darkHairline.opacity(0.16),
            borderWidth: 1,
            shadow: SurfaceShadow(color: .black.opacity(0.5), radius: 26, y: 14)
        ),
        separator: ThemePalette.darkHairline.opacity(0.16),
        fill: Color.white.opacity(0.11),
        fillSubtle: Color.white.opacity(0.06),
        isLight: false
    )

    /// Keep OLED pixels slightly active to reduce smearing when they switch on during motion.
    static let pureBlack = ThemePalette(
        backgroundBase: Color(red: 0.025, green: 0.025, blue: 0.03),
        backgroundSecondary: Color(red: 0.012, green: 0.012, blue: 0.016),
        settingsBackground: Color(red: 0.012, green: 0.012, blue: 0.016),
        cardSurface: Color(red: 0.045, green: 0.045, blue: 0.055),
        cardBorder: Color.white.opacity(0.16),
        primaryText: .white,
        secondaryText: Color.white.opacity(0.60),
        tertiaryText: Color.white.opacity(0.36),
        accent: ThemePalette.brandAccent(isLight: false),
        errorText: Color(red: 1.0, green: 0.42, blue: 0.40),
        topGlow: nil,
        focusedCardGlassTint: Color.white.opacity(0.10),
        liftSurface: .white,
        cardOpaqueSurface: Color(red: 0.045, green: 0.045, blue: 0.055),
        cardOpaqueBorder: Color.white.opacity(0.12),
        raised: SurfaceStyle(
            fill: Color(red: 0.025, green: 0.025, blue: 0.03),
            border: ThemePalette.darkHairline.opacity(0.26),
            borderWidth: 1
        ),
        overlay: SurfaceStyle(
            fill: Color(red: 0.025, green: 0.025, blue: 0.03),
            border: ThemePalette.darkHairline.opacity(0.13),
            borderWidth: 1,
            shadow: SurfaceShadow(color: .black.opacity(0.6), radius: 28, y: 16)
        ),
        separator: ThemePalette.darkHairline.opacity(0.26),
        fill: Color.white.opacity(0.13),
        fillSubtle: Color.white.opacity(0.07),
        isLight: false
    )

    static let light = ThemePalette(
        backgroundBase: Color(white: 1.0),
        backgroundSecondary: Color(white: 0.97),
        settingsBackground: Color(red: 0.949, green: 0.949, blue: 0.969),
        cardSurface: .white,
        cardBorder: Color.black.opacity(0.08),
        primaryText: Color.black.opacity(0.90),
        secondaryText: Color.black.opacity(0.60),
        tertiaryText: Color.black.opacity(0.45),
        accent: ThemePalette.brandAccent(isLight: true),
        errorText: Color(red: 0.78, green: 0.11, blue: 0.09),
        topGlow: ThemePalette.brandBlue.opacity(0.14),
        focusedCardGlassTint: Color.black.opacity(0.05),
        liftSurface: .white,
        cardOpaqueSurface: .white,
        cardOpaqueBorder: Color.black.opacity(0.08),
        raised: SurfaceStyle(
            fill: .white,
            shadow: SurfaceShadow(color: .black.opacity(0.06), radius: 10, y: 3)
        ),
        overlay: SurfaceStyle(
            fill: .white,
            shadow: SurfaceShadow(color: .black.opacity(0.16), radius: 28, y: 16)
        ),
        separator: Color.black.opacity(0.08),
        fill: Color.black.opacity(0.11),
        fillSubtle: Color.black.opacity(0.05),
        isLight: true
    )

    static func palette(for theme: AppTheme, systemColorScheme: ColorScheme) -> ThemePalette {
        switch theme {
        case .system: return systemColorScheme == .dark ? .dark : .light
        case .dark: return .dark
        case .pureBlack: return .pureBlack
        case .light: return .light
        }
    }
}

// MARK: - AppTheme colour scheme

public extension AppTheme {
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark, .pureBlack: return .dark
        }
    }
}

// MARK: - Environment plumbing

private struct GradientBackgroundsKey: EnvironmentKey {
    static let defaultValue = ThemeSettingsStore.defaultGradientEnabled
}

public extension EnvironmentValues {
    var gradientBackgroundsEnabled: Bool {
        get { self[GradientBackgroundsKey.self] }
        set { self[GradientBackgroundsKey.self] = newValue }
    }
}

private struct ThemePaletteKey: EnvironmentKey {
    static let defaultValue: ThemePalette = .dark
}

public extension EnvironmentValues {
    var themePalette: ThemePalette {
        get { self[ThemePaletteKey.self] }
        set { self[ThemePaletteKey.self] = newValue }
    }
}

#endif
