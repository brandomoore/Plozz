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

public enum HeroBackgroundMode: String, Codable, CaseIterable, Sendable {
    case off
    case trailer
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

public struct HeroBackgroundSettings: Codable, Equatable, Sendable {
    public var trailerSources: TrailerSourcePolicy
    public var trailerVolume: AmbientVolume
    public var homeTrailerEnabled: Bool
    public var homeTrailerMuted: Bool
    public var detailMode: HeroBackgroundMode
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

    public var themeMusicEnabled: Bool { detailMode == .themeMusic }
    public var homeTrailerPlaybackEnabled: Bool { trailerSources.allowsServerTrailers && homeTrailerEnabled }
    public var detailTrailerEnabled: Bool { trailerSources.allowsServerTrailers && detailMode == .trailer }
    public var showsTrailerVolume: Bool { homeTrailerPlaybackEnabled || detailTrailerEnabled }
    public var availableDetailModes: [HeroBackgroundMode] {
        HeroBackgroundMode.allCases.filter { $0 != .trailer || trailerSources.allowsServerTrailers }
    }
    public var effectiveDetailMode: HeroBackgroundMode {
        detailMode == .trailer && !detailTrailerEnabled ? .off : detailMode
    }

    private enum CodingKeys: String, CodingKey {
        case homeTrailerEnabled, homeTrailerMuted, detailMode, detailTrailerMuted
        case trailerSources, trailerVolume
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
