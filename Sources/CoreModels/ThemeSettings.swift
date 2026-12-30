import Foundation

public enum PlozzLogoChoice: String, CaseIterable, Identifiable, Sendable {
    case standard = "Default", mascot = "Mascot", classic = "Classic"
    public var id: Self { self }
    public var title: LocalizedStringResource {
        switch self {
        case .standard: "Default"
        case .mascot: "Plozzy"
        case .classic: "Classic"
        }
    }
}

public enum AppTheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark
    case pureBlack = "oled"

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .system:
            return LocalizedStringResource(
                "theme.appearance.system",
                defaultValue: "System",
                comment: "Appearance/theme option shown in the Settings theme picker."
            )
        case .light:
            return LocalizedStringResource(
                "theme.appearance.light",
                defaultValue: "Light",
                comment: "Appearance/theme option shown in the Settings theme picker."
            )
        case .dark:
            return LocalizedStringResource(
                "theme.appearance.dark",
                defaultValue: "Dark",
                comment: "Appearance/theme option shown in the Settings theme picker."
            )
        case .pureBlack:
            return LocalizedStringResource(
                "theme.appearance.pureBlack",
                defaultValue: "Black",
                comment: "Appearance/theme option shown in the Settings theme picker."
            )
        }
    }

    public var symbolName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .pureBlack: return "moon.stars.fill"
        }
    }

    public static let `default`: AppTheme = .pureBlack

    public static let pickerOrder: [AppTheme] = [.pureBlack, .dark, .light, .system]
}

public enum MusicPlayerAppearance: String, CaseIterable, Identifiable, Codable, Sendable {
    case matchTheme
    case light
    case artwork = "dark"
    case dark = "neutralDark"
    case pureBlack = "oled"

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .matchTheme:
            return LocalizedStringResource(
                "musicPlayerAppearance.matchAppTheme",
                defaultValue: "Match App Theme",
                comment: "Follow Plozz's app theme and Gradient Backgrounds preference, including their defaults."
            )
        case .light:
            return LocalizedStringResource(
                "musicPlayerAppearance.light",
                defaultValue: "Light",
                comment: "Music player appearance option in Settings."
            )
        case .dark:
            return LocalizedStringResource(
                "musicPlayerAppearance.dark",
                defaultValue: "Dark",
                comment: "Music player appearance option in Settings."
            )
        case .artwork:
            return LocalizedStringResource(
                "musicPlayerAppearance.artwork",
                defaultValue: "Artwork",
                comment: "Music player background sampled from the album artwork."
            )
        case .pureBlack:
            return LocalizedStringResource(
                "musicPlayerAppearance.black",
                defaultValue: "Black",
                comment: "Music player appearance option in Settings."
            )
        }
    }

    public var symbolName: String {
        switch self {
        case .matchTheme: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.fill"
        case .artwork: return "photo"
        case .pureBlack: return "moon.stars.fill"
        }
    }

    public static let `default`: MusicPlayerAppearance = .matchTheme

    public static let pickerOrder: [MusicPlayerAppearance] = [.matchTheme, .artwork, .pureBlack, .dark, .light]

    public static let storageKey = "musicPlayerAppearance"
}

public enum MusicLyricsPreference {
    public static let storageKey = "musicLyricsEnabled"
    public static let defaultEnabled = true
}

public enum TransparencyPreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case on
    case off

    public var id: String { rawValue }

    public var displayName: LocalizedStringResource {
        switch self {
        case .system:
            return LocalizedStringResource(
                "transparency.system",
                defaultValue: "tvOS Default",
                comment: "Interface transparency option in Settings > Appearance."
            )
        case .on:
            return LocalizedStringResource(
                "transparency.on",
                defaultValue: "On",
                comment: "Interface transparency option in Settings > Appearance."
            )
        case .off:
            return LocalizedStringResource(
                "transparency.off",
                defaultValue: "Off",
                comment: "Interface transparency option in Settings > Appearance."
            )
        }
    }

    public var symbolName: String {
        switch self {
        case .system: return "gearshape.fill"
        case .on: return "sparkles"
        case .off: return "square.fill"
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .system:
            return LocalizedStringResource(
                "transparency.detail.system",
                defaultValue: "Follow the tvOS “Reduce Transparency” accessibility setting.",
                comment: "One-line explanation shown under the transparency picker."
            )
        case .on:
            return LocalizedStringResource(
                "transparency.detail.on",
                defaultValue: "Always use translucent liquid-glass panels and cards.",
                comment: "One-line explanation shown under the transparency picker."
            )
        case .off:
            return LocalizedStringResource(
                "transparency.detail.off",
                defaultValue: "Always use solid backgrounds — no translucency.",
                comment: "One-line explanation shown under the transparency picker."
            )
        }
    }

    public static let `default`: TransparencyPreference = .system

    public static let storageKey = "transparencyPreference"

    public func reducesTransparency(systemReduceTransparency: Bool) -> Bool {
        switch self {
        case .system: return systemReduceTransparency
        case .on: return false
        case .off: return true
        }
    }
}
