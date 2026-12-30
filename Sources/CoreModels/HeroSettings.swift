import Foundation
import Observation

public struct HeroSettings: Codable, Equatable, Sendable {
    /// Discovery access is runtime policy. A synced preference or settings edit must not lift
    /// the restriction.
    public private(set) var allowsDiscovery = true

    public func applyingDiscoveryPolicy(allowed: Bool) -> Self {
        var settings = self
        settings.allowsDiscovery = allowed
        if !allowed {
            settings.sources.removeAll { $0 == .featured }
            settings.discoverySources = []
            settings.showsDiscoverySources = false
            settings.showsDiscoverRow = false
        }
        return settings
    }

    public var isEnabled: Bool

    public var sources: [HeroSourceKind]

    public private(set) var discoveryFollowsSeerr: Bool

    public var maxItems: Int

    public var trailersEnabled: Bool

    public var hideWatched: Bool

    public var watchlistDiscoveryEnabled: Bool
    public var discoverySources: [HeroDiscoverySource]

    public var showsDiscoverySources: Bool

    public var showsRatings: Bool
    public var ratingPreferences: DetailPageSettings

    public var randomLibraryKeys: Set<String>
    public var collections: [HeroCollectionSelection]

    public var autoAdvance: Bool

    public var autoAdvanceSeconds: Int

    public var style: HeroStyle

    public var spotlightEnabled: Bool {
        get { isEnabled && style != .followsFocus }
        set {
            guard newValue != spotlightEnabled else { return }
            let immersive = immersiveRows
            isEnabled = newValue
            style = immersive ? (newValue ? .heroShowcase : .followsFocus) : .carousel
        }
    }

    public var immersiveRows: Bool {
        get { style != .carousel }
        set {
            guard newValue != immersiveRows else { return }
            let spotlight = spotlightEnabled
            isEnabled = spotlight
            style = newValue ? (spotlight ? .heroShowcase : .followsFocus) : .carousel
        }
    }

    public var logoSize: HeroLogoSize
    public var showcaseLogoSize: HeroLogoSize
    public var textSize: HeroTextSize
    public var showcaseTextSize: HeroTextSize

    public var showsCardCaptions: Bool

    public var showsDiscoverRow: Bool

    public static let `default` = HeroSettings(
        isEnabled: true,
        sources: HeroSourceKind.allCases.filter { $0 != .collection && $0 != .featured },
        maxItems: 8,
        trailersEnabled: false,
        hideWatched: true,
        randomLibraryKeys: [],
        autoAdvance: true,
        autoAdvanceSeconds: 12,
        style: .heroShowcase,
        discoveryFollowsSeerr: true
    )

    public static let maxItemsRange: ClosedRange<Int> = 1...20
    public static let autoAdvanceRange: ClosedRange<Int> = 4...60

    public init(
        isEnabled: Bool,
        sources: [HeroSourceKind],
        maxItems: Int,
        trailersEnabled: Bool,
        hideWatched: Bool = true,
        watchlistDiscoveryEnabled: Bool = false,
        discoverySources: [HeroDiscoverySource] = HeroDiscoverySource.defaultSelection,
        showsDiscoverySources: Bool = false,
        showsRatings: Bool = false,
        ratingPreferences: DetailPageSettings = .default,
        randomLibraryKeys: Set<String>,
        autoAdvance: Bool,
        autoAdvanceSeconds: Int,
        style: HeroStyle = .carousel,
        logoSize: HeroLogoSize = .default,
        showcaseLogoSize: HeroLogoSize = .default,
        textSize: HeroTextSize = .default,
        showcaseTextSize: HeroTextSize = .default,
        showsCardCaptions: Bool = false,
        showsDiscoverRow: Bool = false,
        collections: [HeroCollectionSelection] = [],
        discoveryFollowsSeerr: Bool = false
    ) {
        self.isEnabled = isEnabled
        var seen = Set<HeroSourceKind>()
        self.sources = sources.filter { seen.insert($0).inserted }
        self.discoveryFollowsSeerr = discoveryFollowsSeerr
        self.maxItems = maxItems.clamped(to: HeroSettings.maxItemsRange)
        self.trailersEnabled = trailersEnabled
        self.hideWatched = hideWatched
        self.watchlistDiscoveryEnabled = watchlistDiscoveryEnabled
        self.discoverySources = HeroDiscoverySource.normalized(discoverySources)
        self.showsDiscoverySources = showsDiscoverySources
        self.showsRatings = showsRatings
        self.ratingPreferences = ratingPreferences
        self.randomLibraryKeys = randomLibraryKeys
        self.collections = HeroCollectionSelection.normalized(collections)
        self.autoAdvance = autoAdvance
        self.autoAdvanceSeconds = autoAdvanceSeconds.clamped(to: HeroSettings.autoAdvanceRange)
        self.style = style
        self.logoSize = logoSize
        self.showcaseLogoSize = showcaseLogoSize
        self.textSize = textSize
        self.showcaseTextSize = showcaseTextSize
        self.showsCardCaptions = showsCardCaptions
        self.showsDiscoverRow = showsDiscoverRow
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, sources, maxItems, trailersEnabled, hideWatched, showsRatings
        case watchlistDiscoveryEnabled
        case discoverySources, showsDiscoverySources
        case discoveryFollowsSeerr
        case ratingPreferences
        case randomLibraryKeys, autoAdvance, autoAdvanceSeconds
        case style, showsCardCaptions, showsDiscoverRow
        case logoSize, showcaseLogoSize
        case textSize, showcaseTextSize
        case offeredSourcesVersion
        case collections, collection
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = HeroSettings.default
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(type, forKey: key)) ?? nil) ?? fallback
        }
        self.init(
            isEnabled: value(Bool.self, .isEnabled, d.isEnabled),
            sources: HeroSettings.adoptingNewSources(
                value([HeroSourceKind].self, .sources, d.sources),
                offeredVersion: value(Int.self, .offeredSourcesVersion, 0)
            ),
            maxItems: value(Int.self, .maxItems, d.maxItems),
            trailersEnabled: value(Bool.self, .trailersEnabled, d.trailersEnabled),
            hideWatched: value(Bool.self, .hideWatched, d.hideWatched),
            watchlistDiscoveryEnabled: value(
                Bool.self, .watchlistDiscoveryEnabled, d.watchlistDiscoveryEnabled
            ),
            discoverySources: value(
                [String].self, .discoverySources, d.discoverySources.map(\.rawValue)
            ).compactMap(HeroDiscoverySource.init(rawValue:)),
            showsDiscoverySources: value(
                Bool.self, .showsDiscoverySources, d.showsDiscoverySources
            ),
            showsRatings: value(Bool.self, .showsRatings, d.showsRatings),
            ratingPreferences: value(DetailPageSettings.self, .ratingPreferences, d.ratingPreferences),
            randomLibraryKeys: value(Set<String>.self, .randomLibraryKeys, d.randomLibraryKeys),
            autoAdvance: value(Bool.self, .autoAdvance, d.autoAdvance),
            autoAdvanceSeconds: value(Int.self, .autoAdvanceSeconds, d.autoAdvanceSeconds),
            style: value(HeroStyle.self, .style, .carousel),
            logoSize: value(HeroLogoSize.self, .logoSize, d.logoSize),
            showcaseLogoSize: value(HeroLogoSize.self, .showcaseLogoSize, d.showcaseLogoSize),
            textSize: value(HeroTextSize.self, .textSize, d.textSize),
            showcaseTextSize: value(HeroTextSize.self, .showcaseTextSize, d.showcaseTextSize),
            showsCardCaptions: value(Bool.self, .showsCardCaptions, d.showsCardCaptions),
            showsDiscoverRow: value(Bool.self, .showsDiscoverRow, d.showsDiscoverRow),
            collections: c.contains(.collections)
                ? value([HeroCollectionSelection].self, .collections, [])
                : value(HeroCollectionSelection?.self, .collection, nil).map { [$0] } ?? [],
            // A saved source list may be an explicit choice even if it matches the old
            // default. Do not make it follow Seerr automatically.
            discoveryFollowsSeerr: value(Bool.self, .discoveryFollowsSeerr, !c.contains(.sources))
        )
    }

    static let currentOfferedSourcesVersion = 1

    /// Only offer new sources once or disabled sources return on reload. An empty list disables
    /// the hero and must stay empty.
    static func adoptingNewSources(
        _ stored: [HeroSourceKind],
        offeredVersion: Int
    ) -> [HeroSourceKind] {
        guard !stored.isEmpty, offeredVersion < currentOfferedSourcesVersion else { return stored }
        let known = Set(stored)
        return stored + HeroSourceKind.allCases.filter {
            !known.contains($0) && introducedSinceInitialRelease.contains($0)
        }
    }

    static let introducedSinceInitialRelease: Set<HeroSourceKind> = [.recentlyAdded]

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(isEnabled, forKey: .isEnabled)
        try c.encode(sources, forKey: .sources)
        try c.encode(discoveryFollowsSeerr, forKey: .discoveryFollowsSeerr)
        try c.encode(maxItems, forKey: .maxItems)
        try c.encode(trailersEnabled, forKey: .trailersEnabled)
        try c.encode(hideWatched, forKey: .hideWatched)
        try c.encode(watchlistDiscoveryEnabled, forKey: .watchlistDiscoveryEnabled)
        try c.encode(discoverySources, forKey: .discoverySources)
        try c.encode(showsDiscoverySources, forKey: .showsDiscoverySources)
        try c.encode(showsRatings, forKey: .showsRatings)
        try c.encode(ratingPreferences, forKey: .ratingPreferences)
        try c.encode(randomLibraryKeys, forKey: .randomLibraryKeys)
        try c.encode(HeroCollectionSelection.normalized(collections), forKey: .collections)
        try c.encode(autoAdvance, forKey: .autoAdvance)
        try c.encode(autoAdvanceSeconds, forKey: .autoAdvanceSeconds)
        try c.encode(style, forKey: .style)
        try c.encode(logoSize, forKey: .logoSize)
        try c.encode(showcaseLogoSize, forKey: .showcaseLogoSize)
        try c.encode(textSize, forKey: .textSize)
        try c.encode(showcaseTextSize, forKey: .showcaseTextSize)
        try c.encode(showsCardCaptions, forKey: .showsCardCaptions)
        try c.encode(showsDiscoverRow, forKey: .showsDiscoverRow)
        try c.encode(Self.currentOfferedSourcesVersion, forKey: .offeredSourcesVersion)
    }

    public func isEnabled(_ source: HeroSourceKind) -> Bool {
        sources.contains(source)
    }

    public mutating func setEnabled(_ source: HeroSourceKind, enabled: Bool) {
        if source == .featured { discoveryFollowsSeerr = false }
        var selected = Set(sources)
        if enabled { selected.insert(source) } else { selected.remove(source) }
        sources = HeroSourceKind.allCases.filter(selected.contains)
    }

    public func applyingSeerrDefault(isConfigured: Bool) -> Self {
        guard discoveryFollowsSeerr else { return self }
        var settings = self
        settings.sources.removeAll { $0 == .featured }
        if isConfigured { settings.sources.insert(.featured, at: 0) }
        return settings
    }

    public var isActive: Bool {
        isEnabled && !sources.isEmpty
    }

    public var followsFocus: Bool {
        style == .followsFocus || style == .heroShowcase
    }

    public var hasFeaturedHero: Bool { style != .followsFocus && isActive }

    public var usesDiscoveryWatchlistSeeds: Bool {
        isActive && isEnabled(.featured) && discoverySources.contains(where: \.usesTitleSeeds)
    }

    public var requiresDiscoveryVerification: Bool {
        isActive && isEnabled(.featured) && !discoverySources.isEmpty
    }

    public func shouldShowRatings(for item: MediaItem, spoilerSettings: SpoilerSettings) -> Bool {
        showsRatings && !spoilerSettings.shouldHideRatings(for: item)
    }

    public func discoveryAttributionSources(for item: MediaItem) -> [HeroDiscoverySource] {
        showsDiscoverySources ? HeroDiscoverySource.normalized(item.discoverySources) : []
    }

    public var requiresExternalWatchHistory: Bool {
        isActive && hideWatched
            && (isEnabled(.featured) || isEnabled(.randomFromLibrary) || isEnabled(.collection))
    }
}

public enum HeroStyle: String, Codable, CaseIterable, Sendable {
    case carousel
    case followsFocus
    case heroShowcase
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

// MARK: - Persistence

public protocol HeroSettingsStoring: Sendable {
    func load() -> HeroSettings
    func save(_ settings: HeroSettings)
}

public final class HeroSettingsStore: HeroSettingsStoring, @unchecked Sendable {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.key = SettingsKey.scoped("com.plozz.heroSettings", namespace: namespace)
    }

    public func load() -> HeroSettings {
        guard let data = defaults.data(forKey: key),
              let decoded = try? JSONDecoder().decode(HeroSettings.self, from: data)
        else { return .default }
        return decoded
    }

    public func save(_ settings: HeroSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

public final class InMemoryHeroSettingsStore: HeroSettingsStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var settings: HeroSettings

    public init(_ initial: HeroSettings = .default) {
        self.settings = initial
    }

    public func load() -> HeroSettings {
        lock.lock(); defer { lock.unlock() }
        return settings
    }

    public func save(_ settings: HeroSettings) {
        lock.lock(); defer { lock.unlock() }
        self.settings = settings
    }
}

@MainActor
@Observable
public final class HeroSettingsModel {
    public var settings: HeroSettings {
        didSet { if !reloading { store.save(settings) } }
    }

    @ObservationIgnored private var reloading = false
    private let store: HeroSettingsStoring
    private var discoveryAllowed: @MainActor () -> Bool = { true }
    private var isSeerrConfigured: @MainActor () -> Bool = { false }
    private var sharedRatingSources: @MainActor () -> DetailPageSettingsModel? = { nil }

    public init(store: HeroSettingsStoring = HeroSettingsStore()) {
        self.store = store
        self.settings = store.load()
    }

    public var allowsDiscovery: Bool { discoveryAllowed() }

    package func reloadStoredValues() {
        let updated = store.load()
        guard updated != settings else { return }
        reloading = true
        settings = updated
        reloading = false
    }

    public var effectiveSettings: HeroSettings {
        var effective = settings.applyingSeerrDefault(isConfigured: isSeerrConfigured())
            .applyingDiscoveryPolicy(allowed: allowsDiscovery)
        if let shared = sharedRatingSources() {
            effective.ratingPreferences = effective.ratingPreferences.sharingRatingSources(of: shared.settings)
        }
        return effective
    }

    public var ratingSources: DetailPageSettings {
        get { sharedRatingSources()?.settings ?? settings.ratingPreferences }
        set {
            if let shared = sharedRatingSources() { shared.settings = newValue } else { settings.ratingPreferences = newValue }
        }
    }

    public func setRatingSources(_ shared: @escaping @MainActor () -> DetailPageSettingsModel?) {
        sharedRatingSources = shared
    }

    public func setSeerrConnection(_ isConfigured: @escaping @MainActor () -> Bool) {
        isSeerrConfigured = isConfigured
    }

    public func setDiscoveryPolicy(_ allowed: @escaping @MainActor () -> Bool) {
        discoveryAllowed = allowed
    }
}
