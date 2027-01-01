import Foundation

public enum LiveTVGuideUpdateInterval: Int, CaseIterable, Sendable {
    case off = 0
    case hourly = 1
    case threeHours = 3
    case sixHours = 6
    case twelveHours = 12
    case daily = 24

    public var seconds: TimeInterval? { self == .off ? nil : TimeInterval(rawValue) * 3_600 }
}

public enum LiveTVPreviewStyle: String, CaseIterable, Sendable {
    case behindGuide, topRight, off
}

public enum LiveTVChannelFilterStyle: String, CaseIterable, Sendable {
    case favouriteFilters
    case providerGroups
}

public enum LiveTVGuideDensity: String, CaseIterable, Sendable {
    case normal
    case dense
}

public enum LiveTVGuideWallpaper: String, CaseIterable, Sendable {
    case horizon, aurora, tide, lagoon, twilight, mist

    public var next: LiveTVGuideWallpaper {
        let all = Self.allCases
        return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]
    }
}

public enum LiveTVGuideWallpaperChoice: Hashable, CaseIterable, Sendable, RawRepresentable {
    case rotate
    case always(LiveTVGuideWallpaper)

    public static let allCases = [.rotate] + LiveTVGuideWallpaper.allCases.map(Self.always)

    public init?(rawValue: String) {
        if rawValue == "rotate" { self = .rotate }
        else if let wallpaper = LiveTVGuideWallpaper(rawValue: rawValue) { self = .always(wallpaper) }
        else { return nil }
    }

    public var rawValue: String {
        switch self {
        case .rotate: "rotate"
        case .always(let wallpaper): wallpaper.rawValue
        }
    }
}

public enum LiveTVGuideDisplay: String, CaseIterable, Sendable {
    case guide
    case channelList

    public static func shown(preferred: LiveTVGuideDisplay, hasNoGuide: Bool) -> LiveTVGuideDisplay {
        hasNoGuide ? .channelList : preferred
    }
}

public struct LiveTVViewSettings: Equatable, Sendable {
    public var startsWithCategories: Bool
    public var sortByName: Bool
    public var cleanChannelNames: Bool
    public private(set) var previewStyle: LiveTVPreviewStyle
    public var autoPreview: Bool {
        get { previewStyle != .off }
        set { previewStyle = newValue ? .behindGuide : .off }
    }
    public var hasChosenAutoPreview: Bool
    public var keepWatchingWhileBrowsing: Bool
    public var favoritesOnly: Bool
    public var guideOnly: Bool
    public var wifiOnly: Bool
    public var previewAfterWatching: Bool
    public var showsRecentChannels: Bool
    public var guideUpdateInterval: LiveTVGuideUpdateInterval
    public var channelFilterStyle: LiveTVChannelFilterStyle
    public var guideDensity: LiveTVGuideDensity
    public var guideDisplay: LiveTVGuideDisplay
    public var guideWallpaper: LiveTVGuideWallpaperChoice
    public var deduplicateChannels: Bool
    public var providerPriority: [String]

    public init(
        sortByName: Bool = false,
        autoPreview: Bool = true,
        keepWatchingWhileBrowsing: Bool = false,
        favoritesOnly: Bool = false,
        guideOnly: Bool = false,
        wifiOnly: Bool = false,
        previewAfterWatching: Bool = true,
        showsRecentChannels: Bool = true,
        hasChosenAutoPreview: Bool = false,
        startsWithCategories: Bool = true,
        cleanChannelNames: Bool = true,
        guideUpdateInterval: LiveTVGuideUpdateInterval = .twelveHours,
        previewStyle: LiveTVPreviewStyle? = nil,
        channelFilterStyle: LiveTVChannelFilterStyle = .favouriteFilters,
        guideDensity: LiveTVGuideDensity = .dense,
        guideDisplay: LiveTVGuideDisplay = .guide,
        guideWallpaper: LiveTVGuideWallpaperChoice = .rotate,
        deduplicateChannels: Bool = true,
        providerPriority: [String] = []
    ) {
        self.channelFilterStyle = channelFilterStyle
        self.guideDensity = guideDensity
        self.guideDisplay = guideDisplay
        self.guideWallpaper = guideWallpaper
        self.startsWithCategories = startsWithCategories
        self.sortByName = sortByName
        self.cleanChannelNames = cleanChannelNames
        self.previewStyle = previewStyle ?? (autoPreview ? .behindGuide : .off)
        self.hasChosenAutoPreview = hasChosenAutoPreview
        self.keepWatchingWhileBrowsing = keepWatchingWhileBrowsing
        self.favoritesOnly = favoritesOnly
        self.guideOnly = guideOnly
        self.wifiOnly = wifiOnly
        self.previewAfterWatching = previewAfterWatching
        self.showsRecentChannels = showsRecentChannels
        self.guideUpdateInterval = guideUpdateInterval
        self.deduplicateChannels = deduplicateChannels
        self.providerPriority = Self.sanitizedProviderPriority(providerPriority)
    }

    public static func sanitizedProviderPriority(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.compactMap { raw -> String? in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
            return trimmed
        }
    }

    public var allowsAutomaticPreview: Bool { hasChosenAutoPreview && autoPreview }

    public mutating func choosePreviewStyle(_ style: LiveTVPreviewStyle) {
        previewStyle = style
        hasChosenAutoPreview = true
    }

    public mutating func chooseAutoPreview(_ enabled: Bool) {
        choosePreviewStyle(enabled ? .behindGuide : .off)
    }
}

public protocol LiveTVViewSettingsStoring: Sendable {
    func load() -> LiveTVViewSettings
    func save(_ settings: LiveTVViewSettings)
}

public final class LiveTVViewSettingsStore: LiveTVViewSettingsStoring, @unchecked Sendable {
    public static let didChange = Notification.Name("com.plozz.liveTV.view.didChange")
    static let sortByNameKey = "com.plozz.liveTV.view.sortByName"
    static let cleanChannelNamesKey = "com.plozz.liveTV.view.cleanChannelNames"
    static let autoPreviewKey = "com.plozz.liveTV.view.glassAutoPreview"
    static let previewStyleKey = "com.plozz.liveTV.view.glassPreviewStyle"
    static let hasChosenPreviewStyleKey = "com.plozz.liveTV.view.hasChosenGlassPreviewStyle"
    static let keepWatchingWhileBrowsingKey = "com.plozz.liveTV.view.keepWatchingWhileBrowsing"
    static let favoritesOnlyKey = "com.plozz.liveTV.view.favoritesOnly"
    static let guideOnlyKey = "com.plozz.liveTV.view.guideOnly"
    static let wifiOnlyKey = "com.plozz.liveTV.view.wifiOnly"
    static let previewAfterWatchingKey = "com.plozz.liveTV.view.previewAfterWatching"
    static let showsRecentChannelsKey = "com.plozz.liveTV.view.showsRecentChannels"
    static let startsWithCategoriesKey = "com.plozz.liveTV.view.startsWithCategories"
    static let guideUpdateIntervalKey = "com.plozz.liveTV.view.guideUpdateHours"
    static let channelFilterStyleKey = "com.plozz.liveTV.view.channelFilterStyle"
    static let guideDensityKey = "com.plozz.liveTV.view.guideDensity"
    static let guideDisplayKey = "com.plozz.liveTV.view.guideDisplay"
    static let guideWallpaperKey = "com.plozz.liveTV.view.guideWallpaper"
    static let deduplicateChannelsKey = "com.plozz.liveTV.view.deduplicateChannels"
    static let providerPriorityKey = "com.plozz.liveTV.view.providerPriority"

    private static let allBaseKeys: [String] = [
        sortByNameKey, cleanChannelNamesKey, autoPreviewKey, previewStyleKey,
        hasChosenPreviewStyleKey, keepWatchingWhileBrowsingKey, favoritesOnlyKey,
        guideOnlyKey, wifiOnlyKey, previewAfterWatchingKey, showsRecentChannelsKey,
        startsWithCategoriesKey, guideUpdateIntervalKey, channelFilterStyleKey,
        guideDensityKey, guideDisplayKey, guideWallpaperKey, deduplicateChannelsKey,
        providerPriorityKey
    ]

    public static func purge(namespace: String?, defaults: UserDefaults = .standard) {
        for base in allBaseKeys {
            defaults.removeObject(forKey: SettingsKey.scoped(base, namespace: namespace))
        }
    }

    private let defaults: UserDefaults
    private let sortByNameKey: String
    private let cleanChannelNamesKey: String
    private let autoPreviewKey: String
    private let previewStyleKey: String
    private let hasChosenPreviewStyleKey: String
    private let keepWatchingWhileBrowsingKey: String
    private let favoritesOnlyKey: String
    private let guideOnlyKey: String
    private let wifiOnlyKey: String
    private let previewAfterWatchingKey: String
    private let showsRecentChannelsKey: String
    private let startsWithCategoriesKey: String
    private let guideUpdateIntervalKey: String
    private let channelFilterStyleKey: String
    private let guideDensityKey: String
    private let guideDisplayKey: String
    private let guideWallpaperKey: String
    private let deduplicateChannelsKey: String
    private let providerPriorityKey: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.sortByNameKey = SettingsKey.scoped(Self.sortByNameKey, namespace: namespace)
        self.cleanChannelNamesKey = SettingsKey.scoped(Self.cleanChannelNamesKey, namespace: namespace)
        self.autoPreviewKey = SettingsKey.scoped(Self.autoPreviewKey, namespace: namespace)
        self.previewStyleKey = SettingsKey.scoped(Self.previewStyleKey, namespace: namespace)
        self.hasChosenPreviewStyleKey = SettingsKey.scoped(Self.hasChosenPreviewStyleKey, namespace: namespace)
        self.keepWatchingWhileBrowsingKey = SettingsKey.scoped(
            Self.keepWatchingWhileBrowsingKey, namespace: namespace
        )
        self.favoritesOnlyKey = SettingsKey.scoped(Self.favoritesOnlyKey, namespace: namespace)
        self.guideOnlyKey = SettingsKey.scoped(Self.guideOnlyKey, namespace: namespace)
        self.wifiOnlyKey = SettingsKey.scoped(Self.wifiOnlyKey, namespace: namespace)
        self.previewAfterWatchingKey = SettingsKey.scoped(Self.previewAfterWatchingKey, namespace: namespace)
        self.showsRecentChannelsKey = SettingsKey.scoped(Self.showsRecentChannelsKey, namespace: namespace)
        self.startsWithCategoriesKey = SettingsKey.scoped(Self.startsWithCategoriesKey, namespace: namespace)
        self.guideUpdateIntervalKey = SettingsKey.scoped(Self.guideUpdateIntervalKey, namespace: namespace)
        self.channelFilterStyleKey = SettingsKey.scoped(Self.channelFilterStyleKey, namespace: namespace)
        self.guideDensityKey = SettingsKey.scoped(Self.guideDensityKey, namespace: namespace)
        self.guideDisplayKey = SettingsKey.scoped(Self.guideDisplayKey, namespace: namespace)
        self.guideWallpaperKey = SettingsKey.scoped(Self.guideWallpaperKey, namespace: namespace)
        self.deduplicateChannelsKey = SettingsKey.scoped(Self.deduplicateChannelsKey, namespace: namespace)
        self.providerPriorityKey = SettingsKey.scoped(Self.providerPriorityKey, namespace: namespace)
    }

    public func load() -> LiveTVViewSettings {
        let fallback = LiveTVViewSettings()
        return LiveTVViewSettings(
            sortByName: value(forKey: sortByNameKey, default: fallback.sortByName),
            autoPreview: value(forKey: autoPreviewKey, default: fallback.autoPreview),
            keepWatchingWhileBrowsing: value(
                forKey: keepWatchingWhileBrowsingKey, default: fallback.keepWatchingWhileBrowsing
            ),
            favoritesOnly: value(forKey: favoritesOnlyKey, default: fallback.favoritesOnly),
            guideOnly: value(forKey: guideOnlyKey, default: fallback.guideOnly),
            wifiOnly: value(forKey: wifiOnlyKey, default: fallback.wifiOnly),
            previewAfterWatching: value(forKey: previewAfterWatchingKey, default: fallback.previewAfterWatching),
            showsRecentChannels: value(forKey: showsRecentChannelsKey, default: fallback.showsRecentChannels),
            hasChosenAutoPreview: value(forKey: hasChosenPreviewStyleKey, default: false),
            startsWithCategories: value(forKey: startsWithCategoriesKey, default: fallback.startsWithCategories),
            cleanChannelNames: value(forKey: cleanChannelNamesKey, default: fallback.cleanChannelNames),
            guideUpdateInterval: (defaults.object(forKey: guideUpdateIntervalKey) as? Int)
                .flatMap(LiveTVGuideUpdateInterval.init) ?? fallback.guideUpdateInterval,
            previewStyle: defaults.string(forKey: previewStyleKey).flatMap(LiveTVPreviewStyle.init(rawValue:)),
            channelFilterStyle: defaults.string(forKey: channelFilterStyleKey)
                .flatMap(LiveTVChannelFilterStyle.init(rawValue:)) ?? fallback.channelFilterStyle,
            guideDensity: defaults.string(forKey: guideDensityKey)
                .flatMap(LiveTVGuideDensity.init(rawValue:)) ?? fallback.guideDensity,
            guideDisplay: defaults.string(forKey: guideDisplayKey)
                .flatMap(LiveTVGuideDisplay.init(rawValue:)) ?? fallback.guideDisplay,
            guideWallpaper: defaults.string(forKey: guideWallpaperKey)
                .flatMap(LiveTVGuideWallpaperChoice.init(rawValue:)) ?? fallback.guideWallpaper,
            deduplicateChannels: value(forKey: deduplicateChannelsKey, default: fallback.deduplicateChannels),
            providerPriority: (defaults.object(forKey: providerPriorityKey) as? [String]) ?? fallback.providerPriority
        )
    }

    public func save(_ settings: LiveTVViewSettings) {
        defaults.set(settings.sortByName, forKey: sortByNameKey)
        defaults.set(settings.cleanChannelNames, forKey: cleanChannelNamesKey)
        defaults.set(settings.autoPreview, forKey: autoPreviewKey)
        if settings.hasChosenAutoPreview {
            defaults.set(settings.previewStyle.rawValue, forKey: previewStyleKey)
            defaults.set(true, forKey: hasChosenPreviewStyleKey)
        }
        defaults.set(settings.keepWatchingWhileBrowsing, forKey: keepWatchingWhileBrowsingKey)
        defaults.set(settings.favoritesOnly, forKey: favoritesOnlyKey)
        defaults.set(settings.guideOnly, forKey: guideOnlyKey)
        defaults.set(settings.wifiOnly, forKey: wifiOnlyKey)
        defaults.set(settings.previewAfterWatching, forKey: previewAfterWatchingKey)
        defaults.set(settings.showsRecentChannels, forKey: showsRecentChannelsKey)
        defaults.set(settings.startsWithCategories, forKey: startsWithCategoriesKey)
        defaults.set(settings.guideUpdateInterval.rawValue, forKey: guideUpdateIntervalKey)
        defaults.set(settings.channelFilterStyle.rawValue, forKey: channelFilterStyleKey)
        defaults.set(settings.guideDensity.rawValue, forKey: guideDensityKey)
        defaults.set(settings.guideDisplay.rawValue, forKey: guideDisplayKey)
        defaults.set(settings.guideWallpaper.rawValue, forKey: guideWallpaperKey)
        defaults.set(settings.deduplicateChannels, forKey: deduplicateChannelsKey)
        defaults.set(LiveTVViewSettings.sanitizedProviderPriority(settings.providerPriority), forKey: providerPriorityKey)
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func value(forKey key: String, default fallback: Bool) -> Bool {
        guard let stored = defaults.object(forKey: key) else { return fallback }
        return stored as? Bool ?? fallback
    }
}
