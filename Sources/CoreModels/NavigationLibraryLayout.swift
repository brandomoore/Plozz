import Foundation

public struct NavigationLibraryLayout: Codable, Equatable, Sendable {
    public static let homeKey = "plozz.navigation.home"
    public static let searchKey = "plozz.navigation.search"
    public static let watchlistKey = "plozz.navigation.watchlist"
    public static let upcomingKey = "plozz.navigation.upcoming"
    public static let discoverKey = "plozz.navigation.discover"
    public static let liveTVKey = "plozz.navigation.liveTV"
    public static let musicKey = "plozz.navigation.music"
    public static let downloadsKey = "plozz.navigation.downloads"
    public static let settingsKey = "plozz.navigation.settings"

    public static let allLibrariesKey = "plozz.navigation.allLibraries"

    public var order: [String]

    public var hiddenKeys: Set<String>

    public var shownKeys: Set<String>
    public private(set) var customNames: [String: String] = [:]

    public func customName(for key: String, homeVisibility: HomeLibraryVisibility) -> String? {
        if key == Self.watchlistKey { return homeVisibility.homeRowName(for: .global(.watchlist)) }
        return customNames[key]
    }

    public mutating func setCustomName(_ name: String, for key: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        customNames[key] = trimmed.isEmpty ? nil : trimmed
    }
    public private(set) var settingsWasMoved: Bool

    public init(
        order: [String] = [], hiddenKeys: Set<String> = [], shownKeys: Set<String> = [],
        settingsWasMoved: Bool? = nil
    ) {
        self.order = order
        self.hiddenKeys = hiddenKeys
        self.shownKeys = shownKeys.subtracting(hiddenKeys)
        self.settingsWasMoved = settingsWasMoved ?? Self.legacySettingsWasMoved(order, hiddenKeys: hiddenKeys)
    }

    private enum CodingKeys: String, CodingKey {
        case order, hiddenKeys, shownKeys, settingsWasMoved, customNames
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(order, forKey: .order)
        try values.encode(hiddenKeys.sorted(), forKey: .hiddenKeys)
        try values.encode(shownKeys.sorted(), forKey: .shownKeys)
        try values.encode(settingsWasMoved, forKey: .settingsWasMoved)
        try values.encode(customNames, forKey: .customNames)
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        order = try values.decode([String].self, forKey: .order)
        hiddenKeys = try values.decode(Set<String>.self, forKey: .hiddenKeys)
        shownKeys = try values.decodeIfPresent(Set<String>.self, forKey: .shownKeys)
            ?? Set(order.filter { Self.destinationKeys.contains($0) })
        shownKeys.subtract(hiddenKeys)
        settingsWasMoved = try values.decodeIfPresent(Bool.self, forKey: .settingsWasMoved)
            ?? Self.legacySettingsWasMoved(order, hiddenKeys: hiddenKeys)
        customNames = (try values.decodeIfPresent([String: String].self, forKey: .customNames) ?? [:])
            .compactMapValues {
                let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? nil : name
            }
    }

    public var pinsSettingsInTopBar: Bool {
        !settingsWasMoved && !hiddenKeys.contains(Self.settingsKey)
    }

    public mutating func recordMove(of key: String) {
        if key == Self.settingsKey { settingsWasMoved = true }
    }

    private static func legacySettingsWasMoved(_ order: [String], hiddenKeys: Set<String>) -> Bool {
        let visibleOrder = order.filter { !hiddenKeys.contains($0) }
        return visibleOrder.contains(Self.settingsKey) && visibleOrder.last != Self.settingsKey
    }

    public static let `default` = NavigationLibraryLayout()

    public func isVisible(_ key: String) -> Bool {
        key == Self.settingsKey || !hiddenKeys.contains(key)
    }

    public mutating func setVisible(_ visible: Bool, for key: String) {
        guard key != Self.settingsKey else {
            hiddenKeys.remove(key)
            return
        }
        if visible {
            hiddenKeys.remove(key)
            shownKeys.insert(key)
        } else {
            hiddenKeys.insert(key)
            shownKeys.remove(key)
        }
    }

    public func resolvingAutomaticVisibility(
        hidden automaticHiddenKeys: Set<String>,
        retainingWatchlist: Bool = false
    ) -> Self {
        var resolved = self
        resolved.hiddenKeys.formUnion(automaticHiddenKeys.subtracting(shownKeys))
        if retainingWatchlist, !hiddenKeys.contains(Self.watchlistKey) {
            resolved.hiddenKeys.remove(Self.watchlistKey)
        }
        return resolved
    }

    public func sections(
        available: [String], requiredEnabled: Set<String> = [Self.settingsKey]
    ) -> OrderedVisibilityList.Sections<String> {
        let available = deduplicated(available)
        let hidden = hiddenKeys.subtracting(requiredEnabled)
        let sections: OrderedVisibilityList.Sections<String>

        if hasExplicitDestinationOrder {
            sections = OrderedVisibilityList.resolving(
                available: available,
                order: order,
                hidden: hidden
            )
        } else {
            let libraryKeys = available.filter { !Self.destinationKeys.contains($0) }
            let orderedLibraries = OrderedVisibilityList.resolving(
                available: libraryKeys,
                order: order,
                hidden: []
            ).combined
            var libraryIterator = orderedLibraries.makeIterator()
            let resolvedOrder = available.map { key in
                Self.destinationKeys.contains(key) ? key : (libraryIterator.next() ?? key)
            }
            sections = OrderedVisibilityList.resolving(
                available: available,
                order: resolvedOrder,
                hidden: hidden
            )
        }

        guard available.contains(Self.settingsKey),
              requiredEnabled.contains(Self.settingsKey) || sections.enabled.isEmpty,
              !sections.enabled.contains(Self.settingsKey) else {
            return sections
        }
        return OrderedVisibilityList.Sections(
            enabled: sections.enabled + [Self.settingsKey],
            disabled: sections.disabled.filter { $0 != Self.settingsKey }
        )
    }

    public func visibleKeys(available: [String]) -> [String] {
        sections(available: available).enabled
    }

    /// Missing keys can belong to an offline server, so edits must preserve their saved
    /// positions and visibility.
    public mutating func apply(
        _ sections: OrderedVisibilityList.Sections<String>,
        available: [String],
        requiredEnabled: Set<String> = [Self.settingsKey],
        automaticallyHiddenKeys: Set<String> = []
    ) {
        let available = deduplicated(available)
        let availableSet = Set(available)
        let previous = resolvingAutomaticVisibility(hidden: automaticallyHiddenKeys)
            .sections(available: available, requiredEnabled: requiredEnabled)
        var enabled = sections.enabled
        var disabled = sections.disabled
        if availableSet.contains(Self.settingsKey),
           requiredEnabled.contains(Self.settingsKey) || enabled.isEmpty {
            disabled.removeAll { $0 == Self.settingsKey }
            if !enabled.contains(Self.settingsKey) {
                enabled.append(Self.settingsKey)
            }
        }
        order = OrderedVisibilityList.mergingOrder(enabled + disabled, into: order, available: available)
        let changed = Set(previous.enabled).symmetricDifference(Set(enabled))
        for key in changed.intersection(availableSet).subtracting(requiredEnabled) {
            if enabled.contains(key) {
                hiddenKeys.remove(key)
                shownKeys.insert(key)
            } else {
                hiddenKeys.insert(key)
                shownKeys.remove(key)
            }
        }
    }

    /// All Libraries also appears in library-only layouts, so it cannot identify a saved
    /// whole-navigation arrangement.
    private static var destinationKeys: Set<String> {
        var keys: Set<String> = [
            homeKey,
            searchKey,
            watchlistKey,
            upcomingKey,
            discoverKey,
            musicKey,
            downloadsKey,
            settingsKey,
        ]
        keys.insert(liveTVKey)
        return keys
    }

    private var hasExplicitDestinationOrder: Bool {
        order.contains(where: Self.destinationKeys.contains)
    }

    private func deduplicated(_ keys: [String]) -> [String] {
        var seen: Set<String> = []
        return keys.filter { seen.insert($0).inserted }
    }
}

public protocol NavigationLibraryLayoutStoring: Sendable {
    func load() -> NavigationLibraryLayout
    func save(_ layout: NavigationLibraryLayout)
}

public final class NavigationLibraryLayoutStore: NavigationLibraryLayoutStoring, @unchecked Sendable {
    static let storageKey = "com.plozz.navigationLibraryLayout"
    private let defaults: UserDefaults
    private let key: String
    private let defaultLayout: NavigationLibraryLayout

    public init(
        defaults: UserDefaults = .standard,
        namespace: String? = nil,
        defaultLayout: NavigationLibraryLayout = .default
    ) {
        self.defaults = defaults
        self.key = SettingsKey.scoped(Self.storageKey, namespace: namespace)
        self.defaultLayout = defaultLayout
    }

    public func load() -> NavigationLibraryLayout {
        guard let data = defaults.data(forKey: key),
              let layout = try? JSONDecoder().decode(NavigationLibraryLayout.self, from: data) else {
            return defaultLayout
        }
        return layout
    }

    public func save(_ layout: NavigationLibraryLayout) {
        if let data = try? JSONEncoder().encode(layout) {
            defaults.set(data, forKey: key)
        }
    }
}
