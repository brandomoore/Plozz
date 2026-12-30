import Foundation

public enum TrailerSourcePolicy: String, Codable, CaseIterable, Sendable {
    case off
    case serverOnly
    case serverAndYouTube

    public var allowsServerTrailers: Bool { self != .off }
    public var allowsYouTube: Bool { self == .serverAndYouTube }

    public var displayName: LocalizedStringResource {
        switch self {
        case .off: "Off"
        case .serverOnly: "Server only"
        case .serverAndYouTube: "Server + YouTube"
        }
    }

    public func allows(_ trailer: MediaItem) -> Bool {
        trailer.isYouTubeTrailer ? allowsYouTube : allowsServerTrailers
    }
}

/// Detail-page background playback. Home autoplay and manual trailers are independent.
public enum HeroBackgroundMode: String, Codable, CaseIterable, Sendable {
    /// Static hero artwork only (today's classic behavior).
    case off
    /// Autoplay the item's trailer behind the hero (fast/local sources; see
    /// ``HeroBackgroundSettings/trailerVolume`` for audio).
    case trailer
    /// Play the item's theme music softly on the detail page (no trailer).
    case themeMusic

    public var displayName: LocalizedStringResource {
        switch self {
        case .off:
            return LocalizedStringResource(
                "heroBackground.off",
                defaultValue: "Off",
                comment: "Home hero background style option in Settings."
            )
        case .trailer:
            return LocalizedStringResource(
                "heroBackground.trailer",
                defaultValue: "Trailer",
                comment: "Home hero background style option in Settings."
            )
        case .themeMusic:
            return LocalizedStringResource(
                "heroBackground.themeMusic",
                defaultValue: "Theme music",
                comment: "Home hero background style option in Settings."
            )
        }
    }

    public var detail: LocalizedStringResource {
        switch self {
        case .off:
            return LocalizedStringResource(
                "heroBackground.detail.off",
                defaultValue: "Show static hero artwork only.",
                comment: "One-line explanation shown under the hero-background picker."
            )
        case .trailer:
            return LocalizedStringResource(
                "heroBackground.detail.trailer",
                defaultValue: "Play the title's trailer behind the hero.",
                comment: "One-line explanation shown under the hero-background picker."
            )
        case .themeMusic:
            return LocalizedStringResource(
                "heroBackground.detail.themeMusic",
                defaultValue: "Play a title's theme music while you browse its detail page.",
                comment: "One-line explanation shown under the hero-background picker."
            )
        }
    }
}

/// Per-profile hero background preferences, split by surface:
///  - the **Home** hero (carousel) can play a trailer behind the artwork;
///  - the **Detail** page hero can play a trailer OR the title's theme music
///    (mutually exclusive by construction — one `detailMode`).
/// Each surface owns its own mute *default* (`homeTrailerMuted`/`detailTrailerMuted`);
/// the in-hero mute button is a transient session override that never writes these.
///
/// Lenient decode with a migration from the legacy single-mode shape (`mode` +
/// `trailerMuted`): the old mode maps to the detail page (theme music was always
/// detail-only), and the home trailer inherits whether the old mode was `.trailer`.
public struct HeroBackgroundSettings: Codable, Equatable, Sendable {
    public var trailerSources: TrailerSourcePolicy
    public var trailerVolume: AmbientVolume
    /// Whether a trailer autoplays behind the HOME hero. Default `true`.
    public var homeTrailerEnabled: Bool
    /// Mute *default* for the home hero's trailer. Default `true`.
    public var homeTrailerMuted: Bool
    /// What plays behind the DETAIL page hero (static / trailer / theme music).
    public var detailMode: HeroBackgroundMode
    /// Mute *default* for the detail hero's trailer. Default `true`.
    public var detailTrailerMuted: Bool

    public init(
        homeTrailerEnabled: Bool = true,
        homeTrailerMuted: Bool = true,
        detailMode: HeroBackgroundMode = .trailer,
        detailTrailerMuted: Bool = true,
        trailerSources: TrailerSourcePolicy = .serverAndYouTube,
        trailerVolume: AmbientVolume = .default
    ) {
        self.homeTrailerEnabled = homeTrailerEnabled
        self.homeTrailerMuted = homeTrailerMuted
        self.detailMode = detailMode
        self.detailTrailerMuted = detailTrailerMuted
        self.trailerSources = trailerSources
        self.trailerVolume = trailerVolume
    }

    public static let `default` = HeroBackgroundSettings()

    /// Whether the DETAIL page should play theme music.
    public var themeMusicEnabled: Bool { detailMode == .themeMusic }
    public var homeTrailerPlaybackEnabled: Bool { trailerSources.allowsServerTrailers && homeTrailerEnabled }
    /// Whether the DETAIL page should autoplay a trailer.
    public var detailTrailerEnabled: Bool { trailerSources.allowsServerTrailers && detailMode == .trailer }
    public var showsTrailerVolume: Bool { homeTrailerPlaybackEnabled || detailTrailerEnabled }
    public var availableDetailModes: [HeroBackgroundMode] {
        HeroBackgroundMode.allCases.filter { $0 != .trailer || trailerSources.allowsServerTrailers }
    }
    public var effectiveDetailMode: HeroBackgroundMode {
        detailMode == .trailer && !detailTrailerEnabled ? .off : detailMode
    }

    private enum CodingKeys: String, CodingKey {
        // New per-surface keys.
        case homeTrailerEnabled, homeTrailerMuted, detailMode, detailTrailerMuted
        case trailerSources, trailerVolume
        // Legacy single-mode keys (read for migration only).
        case mode, trailerMuted
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(homeTrailerEnabled, forKey: .homeTrailerEnabled)
        try c.encode(homeTrailerMuted, forKey: .homeTrailerMuted)
        try c.encode(detailMode, forKey: .detailMode)
        try c.encode(detailTrailerMuted, forKey: .detailTrailerMuted)
        try c.encode(trailerSources, forKey: .trailerSources)
        try c.encode(trailerVolume, forKey: .trailerVolume)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HeroBackgroundSettings.default
        trailerSources = (try? c.decodeIfPresent(TrailerSourcePolicy.self, forKey: .trailerSources))
            ?? d.trailerSources
        // Legacy single-mode values (present only in a pre-split persisted blob).
        let legacyMode = ((try? c.decodeIfPresent(String.self, forKey: .mode)) ?? nil)
            .flatMap { HeroBackgroundMode(rawValue: $0) }
        let legacyMuted = (try? c.decodeIfPresent(Bool.self, forKey: .trailerMuted)) ?? nil
        // Previously saved trailer preferences used the player's full gain when unmuted.
        let savedTrailerSettings = c.contains(.homeTrailerMuted) || c.contains(.detailTrailerMuted)
            || legacyMuted != nil || legacyMode != nil
        trailerVolume = (try? c.decode(AmbientVolume.self, forKey: .trailerVolume))
            ?? (savedTrailerSettings && !c.contains(.trailerVolume) ? AmbientVolume(1) : d.trailerVolume)

        homeTrailerEnabled = ((try? c.decodeIfPresent(Bool.self, forKey: .homeTrailerEnabled)) ?? nil)
            ?? legacyMode.map { $0 == .trailer } ?? d.homeTrailerEnabled
        homeTrailerMuted = ((try? c.decodeIfPresent(Bool.self, forKey: .homeTrailerMuted)) ?? nil)
            ?? legacyMuted ?? d.homeTrailerMuted
        detailMode = ((try? c.decodeIfPresent(String.self, forKey: .detailMode)) ?? nil)
            .flatMap { HeroBackgroundMode(rawValue: $0) }
            ?? legacyMode ?? d.detailMode
        detailTrailerMuted = ((try? c.decodeIfPresent(Bool.self, forKey: .detailTrailerMuted)) ?? nil)
            ?? legacyMuted ?? d.detailTrailerMuted
    }
}

// MARK: - Persistence

/// Persists ``HeroBackgroundSettings`` per profile, mirroring the theme-music and
/// hero-settings stores: the primary profile keeps an un-suffixed key so upgrading
/// installs inherit cleanly; additional profiles pass their namespace.
public protocol HeroBackgroundSettingsStoring: Sendable {
    func load() -> HeroBackgroundSettings
    func save(_ settings: HeroBackgroundSettings)
}

public final class HeroBackgroundSettingsStore: HeroBackgroundSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String
    private let legacyThemeMusicKey: String
    private let namespace: String?

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.namespace = namespace
        self.key = SettingsKey.scoped("com.plozz.heroBackgroundSettings", namespace: namespace)
        self.legacyThemeMusicKey = SettingsKey.scoped(
            "com.plozz.themeMusicSettings",
            namespace: namespace
        )
    }

    public func load() -> HeroBackgroundSettings {
        let themeData = defaults.data(forKey: legacyThemeMusicKey)
        let themeMusic = themeData.flatMap {
            try? JSONDecoder().decode(ThemeMusicSettings.self, from: $0)
        }
        var settings: HeroBackgroundSettings
        if let data = defaults.data(forKey: key),
           let decoded = try? JSONDecoder().decode(HeroBackgroundSettings.self, from: data) {
            settings = decoded
        } else {
            // One-time upgrade migration: preserve a profile that already opted
            // into theme music instead of silently switching it to the new
            // default (muted trailer).
            settings = themeMusic?.isEnabled == true
                ? HeroBackgroundSettings(detailMode: .themeMusic) : .default
        }
        let legacyVolume = themeData.flatMap {
            try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
        }?["volume"] as? String
        if var themeMusic, legacyVolume == "off" {
            if settings.detailMode == .themeMusic {
                settings.detailMode = .off
            }
            // Persist silence before restoring an audible level for a future opt-in.
            save(settings)
            themeMusic.isEnabled = false
            themeMusic.volume = ThemeMusicSettings.default.volume
            ThemeMusicSettingsStore(defaults: defaults, namespace: namespace).save(themeMusic)
        }
        return settings
    }

    public func save(_ settings: HeroBackgroundSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

/// In-memory store for tests and previews.
public final class InMemoryHeroBackgroundSettingsStore: HeroBackgroundSettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: HeroBackgroundSettings

    public init(_ initial: HeroBackgroundSettings = .default) {
        self.settings = initial
    }

    public func load() -> HeroBackgroundSettings {
        lock.lock(); defer { lock.unlock() }
        return settings
    }

    public func save(_ settings: HeroBackgroundSettings) {
        lock.lock(); defer { lock.unlock() }
        self.settings = settings
    }
}

/// Observable wrapper so SwiftUI settings screens can two-way bind and have the
/// change persisted + broadcast. Mirrors `ThemeMusicSettingsModel`.
@MainActor
@Observable
public final class HeroBackgroundSettingsModel {
    public var settings: HeroBackgroundSettings {
        didSet { store.save(settings) }
    }

    private let store: HeroBackgroundSettingsStoring

    public init(store: HeroBackgroundSettingsStoring = HeroBackgroundSettingsStore()) {
        self.store = store
        self.settings = store.load()
    }
}
