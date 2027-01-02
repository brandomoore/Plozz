import Foundation
import Observation

public protocol NavigationStyleSettingsStoring: Sendable {
    func load() -> NavigationStyle
    func save(_ style: NavigationStyle)
    func loadPreventsAccidentalExit() -> Bool
    func savePreventsAccidentalExit(_ preventsExit: Bool)
    func loadShowsDiscoverInSearch() -> Bool
    func saveShowsDiscoverInSearch(_ showsDiscover: Bool)
}

public final class NavigationStyleSettingsStore: NavigationStyleSettingsStoring, @unchecked Sendable {
    static let discoverInSearchKey = "com.plozz.search.showsDiscover"
    private let defaults: UserDefaults
    private let styleKey: String
    private let preventsAccidentalExitKey: String
    private let discoverKey: String

    public init(defaults: UserDefaults = .standard, namespace: String? = nil) {
        self.defaults = defaults
        self.styleKey = SettingsKey.scoped(NavigationStyle.storageKey, namespace: namespace)
        self.discoverKey = SettingsKey.scoped(Self.discoverInSearchKey, namespace: namespace)
        self.preventsAccidentalExitKey = SettingsKey.scoped(
            "preventsAccidentalExit",
            namespace: namespace
        )
    }

    public func load() -> NavigationStyle {
        guard let raw = defaults.string(forKey: styleKey),
              let style = NavigationStyle(rawValue: raw) else {
            return .default
        }
        return style
    }

    public func save(_ style: NavigationStyle) {
        defaults.set(style.rawValue, forKey: styleKey)
    }

    public func loadPreventsAccidentalExit() -> Bool {
        defaults.bool(forKey: preventsAccidentalExitKey)
    }

    public func savePreventsAccidentalExit(_ preventsExit: Bool) {
        defaults.set(preventsExit, forKey: preventsAccidentalExitKey)
    }

    public func loadShowsDiscoverInSearch() -> Bool {
        defaults.object(forKey: discoverKey) as? Bool ?? true
    }

    public func saveShowsDiscoverInSearch(_ showsDiscover: Bool) {
        defaults.set(showsDiscover, forKey: discoverKey)
    }
}

@MainActor
@Observable
public final class NavigationStyleSettingsModel {
    public var style: NavigationStyle {
        didSet { store.save(style) }
    }

    public var preventsAccidentalExit: Bool {
        didSet { store.savePreventsAccidentalExit(preventsAccidentalExit) }
    }

    public private(set) var libraryLayout: NavigationLibraryLayout

    public var automaticallyHiddenKeys: Set<String> = []
    public var hasWatchlistItems = false
    public var hasWatchlistTitles = false
    package var hasEnrolledLiveTVServer = false
    public private(set) var contentLibraries: [AggregatedLibrary]
    public private(set) var discoveredAccountIDs: Set<String>
    public private(set) var offlineAccountIDs: Set<String> = []
    @ObservationIgnored private var discoveryAllowed: @MainActor () -> Bool = { true }

    public var allowsDiscover: Bool { discoveryAllowed() }

    private var discoverInSearchPreference: Bool
    public var showsDiscoverInSearch: Bool {
        get { allowsDiscover && discoverInSearchPreference }
        set {
            guard allowsDiscover, newValue != discoverInSearchPreference else { return }
            discoverInSearchPreference = newValue
            store.saveShowsDiscoverInSearch(newValue)
        }
    }

    public func setDiscoveryPolicy(_ allowed: @escaping @MainActor () -> Bool) {
        discoveryAllowed = allowed
    }

    package func retainAvailability(from previous: NavigationStyleSettingsModel) {
        hasWatchlistItems = previous.hasWatchlistItems
        hasWatchlistTitles = previous.hasWatchlistTitles
        hasEnrolledLiveTVServer = previous.hasEnrolledLiveTVServer
        automaticallyHiddenKeys = previous.automaticallyHiddenKeys
    }

    public func availableNavigationKeys(_ keys: [String]) -> [String] {
        keys.filter { $0 != NavigationLibraryLayout.discoverKey }
    }

    private func resolvedHiddenKeys(_ additional: Set<String>) -> Set<String> {
        var hidden = automaticallyHiddenKeys.union(additional)
        if hasEnrolledLiveTVServer { hidden.remove(NavigationLibraryLayout.liveTVKey) }
        hidden.remove(NavigationLibraryLayout.discoverKey)
        return hidden
    }

    public var resolvedLibraryLayout: NavigationLibraryLayout {
        resolvedLayout()
    }

    public func resolvedLayout(
        additionallyHiddenKeys: Set<String> = [],
        retainingWatchlist: Bool = false
    ) -> NavigationLibraryLayout {
        var layout = libraryLayout.resolvingAutomaticVisibility(
            hidden: resolvedHiddenKeys(additionallyHiddenKeys),
            retainingWatchlist: retainingWatchlist
        )
        if !allowsDiscover { layout.hiddenKeys.insert(NavigationLibraryLayout.discoverKey) }
        return layout
    }

    public var libraryOrderingKeys: [String] {
        libraryLayout.order + contentLibraries.map(\.key)
    }

    public var showsWatchlist: Bool {
        get { resolvedLibraryLayout.isVisible(NavigationLibraryLayout.watchlistKey) }
        set { setDestination(newValue, key: NavigationLibraryLayout.watchlistKey) }
    }

    public var showsMusic: Bool {
        get { libraryLayout.isVisible(NavigationLibraryLayout.musicKey) }
        set { setDestination(newValue, key: NavigationLibraryLayout.musicKey) }
    }

    public var showsLiveTV: Bool {
        get { resolvedLibraryLayout.isVisible(NavigationLibraryLayout.liveTVKey) }
        set { setDestination(newValue, key: NavigationLibraryLayout.liveTVKey) }
    }

    private let store: NavigationStyleSettingsStoring
    private let layoutStore: NavigationLibraryLayoutStoring
    private let librariesSnapshotStore: (any NavigationLibrariesSnapshotStoring)?

    public init(
        store: NavigationStyleSettingsStoring = NavigationStyleSettingsStore(),
        layoutStore: NavigationLibraryLayoutStoring = NavigationLibraryLayoutStore(),
        librariesSnapshotStore: (any NavigationLibrariesSnapshotStoring)? = nil
    ) {
        self.store = store
        self.layoutStore = layoutStore
        self.style = store.load()
        self.preventsAccidentalExit = store.loadPreventsAccidentalExit()
        self.discoverInSearchPreference = store.loadShowsDiscoverInSearch()
        self.libraryLayout = layoutStore.load()
        self.librariesSnapshotStore = librariesSnapshotStore
        let libraries = librariesSnapshotStore?.load() ?? []
        self.contentLibraries = libraries
        self.discoveredAccountIDs = Set(libraries.map(\.accountID))
    }

    public func updateContentLibraries(
        _ discovered: [AggregatedLibrary],
        accountIDs: Set<String>,
        unreachableAccountIDs: Set<String>,
        failures: [String: AppError] = [:]
    ) {
        let libraries = NavigationContentAvailability.reconcileLibraries(
            discovered: discovered,
            unreachableAccountIDs: unreachableAccountIDs.filter {
                failures[$0]?.deniesLibraryAccess != true
            },
            remembered: contentLibraries
        ).filter { accountIDs.contains($0.accountID) }
        if contentLibraries != libraries { contentLibraries = libraries }
        let discoveredIDs = discoveredAccountIDs.intersection(accountIDs)
            .union(accountIDs.subtracting(unreachableAccountIDs))
        if discoveredAccountIDs != discoveredIDs { discoveredAccountIDs = discoveredIDs }
        let offline = unreachableAccountIDs.intersection(accountIDs).filter {
            failures[$0] == nil || failures[$0] == .serverUnreachable
        }
        if offlineAccountIDs != offline { offlineAccountIDs = offline }
        librariesSnapshotStore?.save(contentLibraries)
    }

    public var requiredNavigationKeys: Set<String> {
        #if os(iOS)
        []
        #else
        style == .tabBar ? [] : [NavigationLibraryLayout.settingsKey]
        #endif
    }

    public func librarySections(
        available: [String], automaticallyHiddenKeys additionalHiddenKeys: Set<String> = []
    ) -> OrderedVisibilityList.Sections<String> {
        resolvedLayout(additionallyHiddenKeys: additionalHiddenKeys).sections(
            available: availableNavigationKeys(available), requiredEnabled: requiredNavigationKeys
        )
    }

    public func applyLibrarySections(
        _ sections: OrderedVisibilityList.Sections<String>,
        available: [String],
        automaticallyHiddenKeys additionalHiddenKeys: Set<String> = []
    ) {
        var next = libraryLayout
        next.apply(
            sections, available: availableNavigationKeys(available), requiredEnabled: requiredNavigationKeys,
            automaticallyHiddenKeys: resolvedHiddenKeys(additionalHiddenKeys)
        )
        guard next != libraryLayout else { return }
        libraryLayout = next
        layoutStore.save(next)
    }

    public func recordNavigationMove(of key: String) {
        var next = libraryLayout
        next.recordMove(of: key)
        guard next != libraryLayout else { return }
        libraryLayout = next
        layoutStore.save(next)
    }

    public func resetLibraryLayout() {
        var next = NavigationLibraryLayout.default
        for (key, name) in libraryLayout.customNames { next.setCustomName(name, for: key) }
        guard libraryLayout != next else { return }
        libraryLayout = next
        layoutStore.save(libraryLayout)
    }

    public func renameDestination(_ key: String, to name: String, homeVisibility: HomeLibraryVisibilityModel) {
        if key == NavigationLibraryLayout.watchlistKey {
            homeVisibility.setHomeRowName(name, for: .global(.watchlist))
            return
        }
        var next = libraryLayout
        next.setCustomName(name, for: key)
        guard next != libraryLayout else { return }
        libraryLayout = next
        layoutStore.save(next)
    }

    private func setDestination(_ visible: Bool, key: String) {
        var next = libraryLayout
        next.setVisible(visible, for: key)
        guard next != libraryLayout else { return }
        libraryLayout = next
        layoutStore.save(next)
    }
}
