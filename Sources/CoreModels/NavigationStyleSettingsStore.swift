import Foundation
import Observation

/// Persists the selected `NavigationStyle` and tvOS exit behavior across
/// launches in standard `UserDefaults`.
///
/// Mirrors `MusicPlayerSettingsStore`: both preferences are stored **per profile**
/// with namespace-scoped keys. The primary profile keeps the legacy un-suffixed
/// navigation-style key so existing installs upgrade cleanly and inherit the
/// choice they already made while it was an app-wide setting.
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

    /// - Parameter namespace: per-profile scope. `nil` (the default/primary
    ///   profile) uses the legacy un-suffixed key (`NavigationStyle.storageKey`);
    ///   other profiles pass their `Profile.id`.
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

/// Observable wrapper so SwiftUI settings screens can two-way bind and have the
/// chosen navigation chrome persisted + broadcast to the view tree. Mirrors
/// `CardStyleSettingsModel`.
///
/// Owns all navigation preferences — which chrome, whether Back may leave the app
/// from top-level navigation, and how destinations are arranged in every style.
/// Keeping them together lets every shell and the Settings page share
/// one profile-scoped model.
@MainActor
@Observable
public final class NavigationStyleSettingsModel {
    public var style: NavigationStyle {
        didSet { store.save(style) }
    }

    /// Consumes short Back presses in the tvOS sidebar or tab bar without
    /// changing Back navigation inside content or system Home controls.
    public var preventsAccidentalExit: Bool {
        didSet { store.savePreventsAccidentalExit(preventsAccidentalExit) }
    }

    /// Which optional destinations and libraries navigation shows, plus the library
    /// order. Persisted regardless of style so switching chrome never loses it.
    public private(set) var libraryLayout: NavigationLibraryLayout

    public var automaticallyHiddenKeys: Set<String> = []
    public var hasWatchlistItems = false
    public var hasWatchlistTitles = false
    public private(set) var contentLibraries: [AggregatedLibrary]
    public private(set) var discoveredAccountIDs: Set<String>
    public private(set) var offlineAccountIDs: Set<String> = []
    @ObservationIgnored private var discoveryAllowed: @MainActor () -> Bool = { true }

    public var allowsDiscover: Bool { discoveryAllowed() }

    // Hiding the retired Discover tab was a layout choice, not a Search opt-out.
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

    public func availableNavigationKeys(_ keys: [String]) -> [String] {
        keys.filter { $0 != NavigationLibraryLayout.discoverKey }
    }

    private func resolvedHiddenKeys(_ additional: Set<String>) -> Set<String> {
        var hidden = automaticallyHiddenKeys.union(additional)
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
        // A child restriction wins over explicit Show and synced layout intent.
        if !allowsDiscover { layout.hiddenKeys.insert(NavigationLibraryLayout.discoverKey) }
        return layout
    }

    /// Ordering hints for library cards outside navigation; their visibility remains independent.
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

    /// The editable enabled/hidden split for the Settings reorder control.
    public func librarySections(
        available: [String], automaticallyHiddenKeys additionalHiddenKeys: Set<String> = []
    ) -> OrderedVisibilityList.Sections<String> {
        resolvedLayout(additionallyHiddenKeys: additionalHiddenKeys).sections(
            available: availableNavigationKeys(available), requiredEnabled: requiredNavigationKeys
        )
    }

    /// Applies an edit from the reorder control and persists it.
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

    /// Restores every destination's default visibility and order.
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
