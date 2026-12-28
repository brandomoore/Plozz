import Foundation

/// How often a saved programme guide is brought up to date while the app is open.
/// `off` updates it only when Live TV asks for listings.
public enum LiveTVGuideUpdateInterval: Int, CaseIterable, Sendable {
    case off = 0
    case hourly = 1
    case threeHours = 3
    case sixHours = 6
    case twelveHours = 12
    case daily = 24

    /// The longest a saved guide is reused; nil leaves that to the guide's own lifetime.
    public var seconds: TimeInterval? { self == .off ? nil : TimeInterval(rawValue) * 3_600 }
}

public enum LiveTVPreviewStyle: String, CaseIterable, Sendable {
    case behindGuide, topRight, off
}

/// Profile-scoped preferences that control how Live TV channels are presented.
public struct LiveTVViewSettings: Equatable, Sendable {
    public var startsWithCategories: Bool
    public var sortByName: Bool
    public var cleanChannelNames: Bool
    public private(set) var previewStyle: LiveTVPreviewStyle
    public var autoPreview: Bool { previewStyle != .off }
    public var hasChosenAutoPreview: Bool
    public var keepWatchingWhileBrowsing: Bool
    public var favoritesOnly: Bool
    public var guideOnly: Bool
    public var wifiOnly: Bool
    /// Keep the channel playing in the guide after leaving fullscreen.
    public var previewAfterWatching: Bool
    /// Show the Recently watched row at the top of the guide.
    public var showsRecentChannels: Bool
    public var guideUpdateInterval: LiveTVGuideUpdateInterval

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
        previewStyle: LiveTVPreviewStyle? = nil
    ) {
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
    }

    public var allowsAutomaticPreview: Bool { hasChosenAutoPreview && autoPreview }

    public mutating func chooseAutoPreview(_ enabled: Bool) {
        choosePreviewStyle(enabled ? .behindGuide : .off)
    }

    public mutating func choosePreviewStyle(_ style: LiveTVPreviewStyle) {
        previewStyle = style
        hasChosenAutoPreview = true
    }
}

public protocol LiveTVViewSettingsStoring: Sendable {
    func load() -> LiveTVViewSettings
    func save(_ settings: LiveTVViewSettings)
}

/// Persists Live TV view preferences as independent typed values.
///
/// Each key is profile-scoped so changing channel presentation for one household
/// profile does not affect another profile.
public final class LiveTVViewSettingsStore: LiveTVViewSettingsStoring, @unchecked Sendable {
    public static let didChange = Notification.Name("com.plozz.liveTV.view.didChange")
    static let sortByNameKey = "com.plozz.liveTV.view.sortByName"
    static let cleanChannelNamesKey = "com.plozz.liveTV.view.cleanChannelNames"
    static let autoPreviewKey = "com.plozz.liveTV.view.autoPreview"
    static let previewStyleKey = "com.plozz.liveTV.view.previewStyle"
    // Earlier builds could save a style inferred from the old Yes/No answer.
    static let hasChosenPreviewStyleKey = "com.plozz.liveTV.view.hasChosenPreviewStyle"
    static let keepWatchingWhileBrowsingKey = "com.plozz.liveTV.view.keepWatchingWhileBrowsing"
    static let favoritesOnlyKey = "com.plozz.liveTV.view.favoritesOnly"
    static let guideOnlyKey = "com.plozz.liveTV.view.guideOnly"
    static let wifiOnlyKey = "com.plozz.liveTV.view.wifiOnly"
    static let previewAfterWatchingKey = "com.plozz.liveTV.view.previewAfterWatching"
    static let showsRecentChannelsKey = "com.plozz.liveTV.view.showsRecentChannels"
    static let startsWithCategoriesKey = "com.plozz.liveTV.view.startsWithCategories"
    static let guideUpdateIntervalKey = "com.plozz.liveTV.view.guideUpdateHours"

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

    /// - Parameter namespace: per-profile scope. `nil` (the default/primary
    ///   profile) uses un-suffixed keys; other profiles pass their `Profile.id`.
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
            previewStyle: defaults.string(forKey: previewStyleKey).flatMap(LiveTVPreviewStyle.init(rawValue:))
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
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }

    private func value(forKey key: String, default fallback: Bool) -> Bool {
        guard let stored = defaults.object(forKey: key) else { return fallback }
        return stored as? Bool ?? fallback
    }
}
