import Foundation

public enum NavigationRailDestination: Hashable, Sendable {
    case home
    case search
    case watchlist
    case upcoming
    case liveTV
    case music
    case settings
    case library(String)
    case allLibraries

    public var storageValue: String {
        switch self {
        case .home: return "home"
        case .search: return "search"
        case .watchlist: return "watchlist"
        case .upcoming: return "upcoming"
        case .liveTV: return "liveTV"
        case .music: return "music"
        case .settings: return "settings"
        case .allLibraries: return "allLibraries"
        case let .library(key): return "library:\(key)"
        }
    }

    public init?(storageValue: String) {
        switch storageValue {
        case "home": self = .home
        case "search", "discover": self = .search
        case "watchlist": self = .watchlist
        case "upcoming": self = .upcoming
        case "liveTV": self = .liveTV
        case "music": self = .music
        case "settings": self = .settings
        case "allLibraries": self = .allLibraries
        default:
            guard storageValue.hasPrefix("library:") else { return nil }
            self = .library(String(storageValue.dropFirst("library:".count)))
        }
    }
}

public struct NavigationRailLibraryEntry: Hashable, Sendable, Identifiable {
    public let key: String
    public let library: AggregatedLibrary?
    public let isOffline: Bool

    public init(key: String, library: AggregatedLibrary?, isOffline: Bool = false) {
        self.key = key
        self.library = library
        self.isOffline = isOffline
    }

    public var id: String { key }

    public var isAllLibraries: Bool { library == nil }

    public var destination: NavigationRailDestination {
        library == nil ? .allLibraries : .library(key)
    }
}

public enum NavigationDestinationDefaults {
    public static func topBar(
        destinations: [NavigationRailDestination],
        layout: NavigationLibraryLayout = .default
    ) -> [NavigationRailDestination] {
        let visible = destinations.filter { $0 != .settings || !layout.hiddenKeys.contains(NavigationLibraryLayout.settingsKey) }
        if visible.isEmpty, destinations.contains(.settings) { return [.settings] }
        guard layout.pinsSettingsInTopBar, visible.contains(.settings) else { return visible }
        return visible.filter { $0 != .settings } + [.settings]
    }

    public static func iPhoneOverflowKeys(visible: [String]) -> Set<String> {
        visible.count > 5 ? Set(visible.dropFirst(4)) : []
    }

    public static func compact(hasMusic: Bool) -> [String] {
        var keys = [
            NavigationLibraryLayout.homeKey,
            NavigationLibraryLayout.watchlistKey, NavigationLibraryLayout.upcomingKey
        ]
        keys.append(NavigationLibraryLayout.liveTVKey)
        keys.append(NavigationLibraryLayout.searchKey)
        if hasMusic { keys.append(NavigationLibraryLayout.musicKey) }
        keys.append(NavigationLibraryLayout.settingsKey)
        return keys
    }

    public static func sidebar(visibleLibraries: [AggregatedLibrary], hasMusic: Bool) -> [String] {
        var keys = compact(hasMusic: hasMusic)
        keys.insert(
            contentsOf: NavigationRailPlan.availableKeys(visibleLibraries: visibleLibraries),
            at: keys.count - 1
        )
        return keys
    }

    public static func rail(visibleLibraries: [AggregatedLibrary], hasMusic: Bool) -> [String] {
        var keys = sidebar(visibleLibraries: visibleLibraries, hasMusic: hasMusic)
        keys.removeAll { $0 == NavigationLibraryLayout.searchKey }
        keys.insert(NavigationLibraryLayout.searchKey, at: 0)
        return keys
    }

    public static let iOSDefaultVisibleKeys = [
        NavigationLibraryLayout.homeKey,
        NavigationLibraryLayout.upcomingKey,
        NavigationLibraryLayout.downloadsKey,
        NavigationLibraryLayout.searchKey,
    ]

    public static var iOS: [String] {
        iOSDefaultVisibleKeys + [
            NavigationLibraryLayout.watchlistKey,
            NavigationLibraryLayout.liveTVKey,
            NavigationLibraryLayout.settingsKey,
        ]
    }

    public static func iOS(visibleLibraries: [AggregatedLibrary], hasMusic: Bool = false) -> [String] {
        var keys = iOS
        if hasMusic { keys.insert(NavigationLibraryLayout.musicKey, at: 1) }
        let libraries = NavigationRailPlan.browsableLibraries(visibleLibraries)
        keys.insert(
            contentsOf: (libraries.count > 1 ? [NavigationLibraryLayout.allLibrariesKey] : [])
                + libraries.map(\.key),
            at: keys.count - 1
        )
        return keys
    }

    public static var iOSAutomaticallyHiddenKeys: Set<String> {
        iOSAutomaticallyHiddenKeys(available: iOS)
    }

    public static func iOSAutomaticallyHiddenKeys(
        available: [String], hasUpcomingContent: Bool = true, hasLiveTVSource: Bool = false
    ) -> Set<String> {
        var hidden = Set(available).subtracting(iOSDefaultVisibleKeys + [NavigationLibraryLayout.musicKey])
        if hasLiveTVSource { hidden.remove(NavigationLibraryLayout.liveTVKey) }
        if !hasUpcomingContent { hidden.insert(NavigationLibraryLayout.upcomingKey) }
        return hidden
    }
}

public enum NavigationRailPlan {
    public static func includedLibraries(
        _ libraries: [AggregatedLibrary], accountIDs: Set<String>, visibility: HomeLibraryVisibility
    ) -> [AggregatedLibrary] {
        libraries.filter {
            accountIDs.contains($0.accountID) && visibility.isEnabled($0.key) && !$0.isRetiredCollectionShortcut
        }
    }

    public static func customizableKeys(
        visibleLibraries: [AggregatedLibrary],
        style: NavigationStyle = .sidebar
    ) -> [String] {
        let keys: [String]
        switch style {
        case .tabBar:
            keys = NavigationDestinationDefaults.sidebar(visibleLibraries: visibleLibraries, hasMusic: true)
        case .sidebar:
            keys = NavigationDestinationDefaults.sidebar(visibleLibraries: visibleLibraries, hasMusic: true)
        case .rail: keys = NavigationDestinationDefaults.rail(visibleLibraries: visibleLibraries, hasMusic: true)
        }
        return deduplicated(keys)
    }

    public static func availableKeys(visibleLibraries: [AggregatedLibrary]) -> [String] {
        [NavigationLibraryLayout.allLibrariesKey] + browsableLibraries(visibleLibraries).map(\.key)
    }

    public static func browsableLibraries(_ libraries: [AggregatedLibrary]) -> [AggregatedLibrary] {
        libraries.filter { !$0.library.isMusic }
    }

    public static func entries(
        visibleLibraries: [AggregatedLibrary],
        layout: NavigationLibraryLayout,
        offlineAccountIDs: Set<String> = []
    ) -> [NavigationRailLibraryEntry] {
        let browsable = browsableLibraries(visibleLibraries)
        let byKey = Dictionary(
            browsable.map { ($0.key, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let available = availableKeys(visibleLibraries: visibleLibraries)
        return layout.visibleKeys(available: available).compactMap { key in
            if key == NavigationLibraryLayout.allLibrariesKey {
                guard browsable.count > 1 else { return nil }
                return NavigationRailLibraryEntry(
                    key: key, library: nil,
                    isOffline: browsable.allSatisfy { offlineAccountIDs.contains($0.accountID) }
                )
            }
            guard let library = byKey[key] else { return nil }
            return NavigationRailLibraryEntry(
                key: key, library: library,
                isOffline: offlineAccountIDs.contains(library.accountID)
            )
        }
    }

    public static func destinations(
        visibleLibraries: [AggregatedLibrary],
        layout: NavigationLibraryLayout,
        availableKeys: [String]
    ) -> [NavigationRailDestination] {
        destinations(
            libraryEntries: entries(visibleLibraries: visibleLibraries, layout: layout),
            layout: layout,
            availableKeys: availableKeys
        )
    }

    public static func destinations(
        libraryEntries: [NavigationRailLibraryEntry],
        layout: NavigationLibraryLayout,
        availableKeys: [String]
    ) -> [NavigationRailDestination] {
        let libraryDestinations = Dictionary(
            uniqueKeysWithValues: libraryEntries.map { ($0.key, $0.destination) }
        )
        let validKeys = deduplicated(availableKeys).filter { key in
            if key == NavigationLibraryLayout.allLibrariesKey {
                return libraryDestinations[key] != nil
            }
            if isBuiltInKey(key) {
                return true
            }
            return libraryDestinations[key] != nil
        }
        let orderedKeys = layout.visibleKeys(available: validKeys)
        var destinations = orderedKeys.compactMap { key -> NavigationRailDestination? in
            if let libraryDestination = libraryDestinations[key] {
                return libraryDestination
            }
            return destination(for: key)
        }

        if validKeys.contains(NavigationLibraryLayout.settingsKey),
           !destinations.contains(.settings) {
            destinations.append(.settings)
        }
        return destinations
    }

    public static func destination(for key: String) -> NavigationRailDestination? {
        switch key {
        case NavigationLibraryLayout.homeKey: return .home
        case NavigationLibraryLayout.searchKey: return .search
        case NavigationLibraryLayout.watchlistKey: return .watchlist
        case NavigationLibraryLayout.upcomingKey: return .upcoming
        case NavigationLibraryLayout.liveTVKey: return .liveTV
        case NavigationLibraryLayout.musicKey: return .music
        case NavigationLibraryLayout.settingsKey: return .settings
        case NavigationLibraryLayout.allLibrariesKey: return .allLibraries
        default: return nil
        }
    }

    public static func key(for destination: NavigationRailDestination) -> String {
        switch destination {
        case .home: return NavigationLibraryLayout.homeKey
        case .search: return NavigationLibraryLayout.searchKey
        case .watchlist: return NavigationLibraryLayout.watchlistKey
        case .upcoming: return NavigationLibraryLayout.upcomingKey
        case .liveTV: return NavigationLibraryLayout.liveTVKey
        case .music: return NavigationLibraryLayout.musicKey
        case .settings: return NavigationLibraryLayout.settingsKey
        case .allLibraries: return NavigationLibraryLayout.allLibrariesKey
        case let .library(key): return key
        }
    }

    public static func resolvedSelection(
        _ selection: NavigationRailDestination,
        destinations: [NavigationRailDestination]
    ) -> NavigationRailDestination {
        destinations.contains(selection) ? selection : (destinations.first ?? .settings)
    }

    private static func isBuiltInKey(_ key: String) -> Bool {
        destination(for: key) != nil
    }

    private static func deduplicated(_ keys: [String]) -> [String] {
        var seen: Set<String> = []
        return keys.filter { seen.insert($0).inserted }
    }
}
