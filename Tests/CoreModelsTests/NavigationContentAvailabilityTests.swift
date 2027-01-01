import Foundation
import XCTest
@testable import CoreModels

final class NavigationContentAvailabilityTests: XCTestCase {
    private let automaticKeys: Set<String> = [
        NavigationLibraryLayout.homeKey,
        NavigationLibraryLayout.searchKey,
        NavigationLibraryLayout.watchlistKey,
        NavigationLibraryLayout.upcomingKey,
    ]

    func testLiveOnlySourcesHideUpcomingWithoutChangingOtherMobileDefaults() {
        for accounts in [[], [account("iptv", provider: .iptv)]] {
            let facts = availability(accounts: accounts)
            XCTAssertEqual(facts.hasLiveTVSource, !accounts.isEmpty)
            XCTAssertEqual(facts.automaticallyHiddenKeys, automaticKeys)
            XCTAssertTrue(facts.prefersLiveTV)
            let layout = NavigationLibraryLayout.default.resolvingAutomaticVisibility(
                hidden: facts.automaticallyHiddenKeys.union([NavigationLibraryLayout.discoverKey])
            )
            for keys in [
                NavigationDestinationDefaults.compact(hasMusic: false),
                NavigationDestinationDefaults.sidebar(visibleLibraries: [], hasMusic: false),
                NavigationDestinationDefaults.rail(visibleLibraries: [], hasMusic: false),
            ] {
                XCTAssertEqual(NavigationRailPlan.destinations(
                    visibleLibraries: [], layout: layout, availableKeys: keys
                ), [.liveTV, .settings])
            }
            XCTAssertEqual(NavigationLibraryLayout.default.resolvingAutomaticVisibility(
                hidden: NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(
                    available: NavigationDestinationDefaults.iOS, hasUpcomingContent: facts.hasUpcomingContent,
                    hasLiveTVSource: facts.hasLiveTVSource
                )
            ).sections(
                available: NavigationDestinationDefaults.iOS, requiredEnabled: []
            ).enabled, [
                NavigationLibraryLayout.homeKey, NavigationLibraryLayout.downloadsKey,
                NavigationLibraryLayout.searchKey
            ] + (accounts.isEmpty ? [] : [NavigationLibraryLayout.liveTVKey]))
        }
    }

    func testMobileLiveTVTabAppearsOnceATVSourceExistsAndExplicitHideWins() {
        let available = NavigationDestinationDefaults.iOS
        let key = NavigationLibraryLayout.liveTVKey
        XCTAssertTrue(NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(available: available).contains(key))
        let emby = account("emby", provider: .emby)
        XCTAssertFalse(availability(accounts: [emby], known: [emby.id]).hasLiveTVSource)
        let withSource = availability(accounts: [emby, account("iptv", provider: .iptv)], known: [emby.id])
        XCTAssertTrue(withSource.hasLiveTVSource)
        let hidden = NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(
            available: available, hasLiveTVSource: true
        )
        XCTAssertFalse(hidden.contains(key))
        let base = NavigationLibraryLayout.default
        XCTAssertTrue(base.resolvingAutomaticVisibility(hidden: hidden)
            .sections(available: available, requiredEnabled: []).enabled.contains(key))
        var explicit = base
        explicit.hiddenKeys.insert(key)
        XCTAssertFalse(explicit.resolvingAutomaticVisibility(hidden: hidden)
            .sections(available: available, requiredEnabled: []).enabled.contains(key))
    }

    func testIPTVMoviesOrSeriesEnableHomeAndSearch() {
        for kind in [MediaItemKind.movie, .series] {
            let facts = availability(
                accounts: [account("iptv", provider: .iptv)],
                libraries: [library("iptv", kind: kind)]
            )
            XCTAssertEqual(facts.automaticallyHiddenKeys, [NavigationLibraryLayout.watchlistKey])
            XCTAssertFalse(facts.prefersLiveTV)
        }
    }

    func testLiveOnlyIPTVStartsInLiveTVEvenWithDiscoveryConfigured() {
        for discovery in [false, true] {
            let facts = availability(accounts: [account("iptv", provider: .iptv)], discovery: discovery)
            XCTAssertTrue(facts.prefersLiveTV)
            XCTAssertEqual(facts.hasHomeContent, discovery)
            XCTAssertEqual(AppAdmissionNavigation.initialSelection(
                current: "home", visible: ["home", "liveTV", "settings"],
                liveTV: "liveTV", fallback: "settings",
                admission: AppAdmissionContext(hasMediaAccounts: true),
                hasPendingLiveTVEntry: false, prefersLiveTV: facts.prefersLiveTV
            ), "liveTV")
        }
        for kind in [MediaItemKind.movie, .series] {
            XCTAssertFalse(availability(
                accounts: [account("iptv", provider: .iptv)],
                libraries: [library("iptv", kind: kind)], discovery: true
            ).prefersLiveTV)
        }
        XCTAssertFalse(availability(
            accounts: [account("iptv", provider: .iptv), account("media", provider: .jellyfin)],
            discovery: true
        ).prefersLiveTV)
        XCTAssertFalse(availability(discovery: true).prefersLiveTV)
    }

    func testUnresolvedMediaServerKeepsNavigationDuringLoadingAndOfflineStartup() {
        for provider in [ProviderKind.jellyfin, .plex, .emby] {
            let facts = availability(accounts: [account("server", provider: provider)])
            XCTAssertTrue(facts.hasHomeContent)
            XCTAssertTrue(facts.hasSearchContent)
            XCTAssertTrue(facts.hasUpcomingContent)
        }
    }

    func testUpcomingUsesEligibleProfileSourcesAndSavedTitlesNotUnrelatedContent() {
        let iptv = account("iptv", provider: .iptv)
        for kind in [MediaItemKind.movie, .series, .folder, .unknown] {
            XCTAssertTrue(availability(accounts: [iptv], libraries: [library("iptv", kind: kind)])
                .hasUpcomingContent)
        }
        XCTAssertFalse(availability(accounts: [iptv], libraries: [library("iptv", kind: .video)])
            .hasUpcomingContent)
        XCTAssertFalse(availability(
            accounts: [iptv], libraries: [library("other-profile")], known: ["iptv"]
        ).hasUpcomingContent)
        XCTAssertFalse(availability(
            accounts: [iptv], libraries: [library("iptv")], disabled: ["iptv:movies"]
        ).hasUpcomingContent)
        XCTAssertFalse(availability(accounts: [iptv], watchlist: true).hasUpcomingContent)
        XCTAssertTrue(availability(accounts: [iptv], watchlist: true, titles: true).hasUpcomingContent)
        XCTAssertTrue(availability(accounts: [iptv], discovery: true).hasUpcomingContent)
    }

    func testUpcomingStaysVisibleAfterDiscoveringOnlyAnEmbyMixedLibrary() {
        let emby = account("emby", provider: .emby)
        let mixed = AggregatedLibrary(
            accountID: emby.id, accountName: "Viewer", serverName: "Server", providerKind: .emby,
            library: MediaLibrary(id: "mixed", title: "Mixed", kind: .mixedLibrary)
        )
        let facts = availability(accounts: [emby], libraries: [mixed], known: [emby.id])
        XCTAssertFalse(facts.automaticallyHiddenKeys.contains(NavigationLibraryLayout.upcomingKey))
        XCTAssertFalse(availability(accounts: [emby], libraries: [mixed], known: [emby.id],
                                    disabled: [mixed.key]).hasUpcomingContent)
    }

    @MainActor
    func testExplicitUpcomingShowIsProfileScopedAndResetRestoresAutomaticHiding() {
        let suite = "NavigationContentAvailabilityTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = NavigationLibraryLayout.upcomingKey
        let available = NavigationDestinationDefaults.iOS
        let hidden = NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys(
            available: available, hasUpcomingContent: false
        )
        func model(_ profile: String) -> NavigationStyleSettingsModel {
            let model = NavigationStyleSettingsModel(
                store: NavigationStyleSettingsStore(defaults: defaults, namespace: profile),
                layoutStore: NavigationLibraryLayoutStore(defaults: defaults, namespace: profile)
            )
            model.automaticallyHiddenKeys = hidden
            return model
        }
        let viewer = model("viewer")
        let initial = viewer.librarySections(available: available)
        XCTAssertTrue(initial.disabled.contains(key))
        viewer.applyLibrarySections(
            .init(enabled: initial.enabled + [key], disabled: initial.disabled.filter { $0 != key }),
            available: available
        )
        XCTAssertEqual(viewer.libraryLayout.shownKeys, [key])
        XCTAssertTrue(model("viewer").librarySections(available: available).enabled.contains(key))
        XCTAssertFalse(model("other").librarySections(available: available).enabled.contains(key))
        viewer.resetLibraryLayout()
        XCTAssertFalse(model("viewer").librarySections(available: available).enabled.contains(key))
    }

    func testMusicOnlyStartupNeverPrefersLiveTV() {
        for discovery in [false, true] {
            let facts = availability(
                accounts: [account("music", provider: .subsonic)], discovery: discovery
            )
            XCTAssertFalse(facts.prefersLiveTV)
            XCTAssertEqual(facts.prefersMusic, !discovery)
        }
        let mixed = availability(accounts: [
            account("music", provider: .subsonic), account("iptv", provider: .iptv)
        ])
        XCTAssertTrue(mixed.prefersLiveTV)
        XCTAssertFalse(mixed.prefersMusic)
    }

    func testKnownEmptyDisabledAndOtherProfileLibrariesDoNotEnableSearch() {
        let server = account("server", provider: .jellyfin)
        for (libraries, disabled) in [
            ([], Set<String>()),
            ([library("other-profile")], Set<String>()),
            ([library("server")], ["server:movies"]),
            ([library("server", isMusic: true)], Set<String>()),
        ] {
            let facts = availability(
                accounts: [server], libraries: libraries, known: ["server"], disabled: disabled
            )
            XCTAssertFalse(facts.hasHomeContent)
            XCTAssertFalse(facts.hasSearchContent)
        }
    }

    func testDiscoveryAndWatchlistAreIndependentOfMediaLibraries() {
        let discovery = availability(discovery: true)
        XCTAssertTrue(discovery.hasHomeContent)
        XCTAssertTrue(discovery.hasSearchContent)
        XCTAssertFalse(discovery.hasWatchlistItems)
        let watchlist = availability(watchlist: true)
        XCTAssertFalse(watchlist.hasHomeContent)
        XCTAssertFalse(watchlist.hasSearchContent)
        XCTAssertTrue(watchlist.hasWatchlistItems)
        let plex = availability(accounts: [account("plex", provider: .plex)], known: ["plex"])
        XCTAssertTrue(plex.hasHomeContent)
        XCTAssertFalse(plex.hasSearchContent)
    }

    func testAnEmptyOpenWatchlistStaysUntilLeavingButManualHideWins() {
        var layout = NavigationLibraryLayout.default
        let open = layout.resolvingAutomaticVisibility(hidden: automaticKeys, retainingWatchlist: true)
        XCTAssertTrue(open.isVisible(NavigationLibraryLayout.watchlistKey))
        XCTAssertFalse(layout.resolvingAutomaticVisibility(hidden: automaticKeys)
            .isVisible(NavigationLibraryLayout.watchlistKey))
        XCTAssertEqual(layout, .default)
        layout.setVisible(false, for: NavigationLibraryLayout.watchlistKey)
        XCTAssertFalse(layout.resolvingAutomaticVisibility(hidden: automaticKeys, retainingWatchlist: true)
            .isVisible(NavigationLibraryLayout.watchlistKey))
    }

    func testManualShowSurvivesEmptyContentAndRelaunch() throws {
        var layout = NavigationLibraryLayout.default
        for key in automaticKeys { layout.setVisible(true, for: key) }
        let restored = try JSONDecoder().decode(
            NavigationLibraryLayout.self, from: JSONEncoder().encode(layout)
        )
        XCTAssertEqual(restored.shownKeys, automaticKeys)
        for key in automaticKeys {
            XCTAssertTrue(restored.resolvingAutomaticVisibility(hidden: automaticKeys).isVisible(key))
        }
    }

    func testReorderingDoesNotPersistAutomaticHidingOrShowing() throws {
        let available = NavigationDestinationDefaults.compact(hasMusic: false)
        let automaticKeys = self.automaticKeys.union([NavigationLibraryLayout.discoverKey])
        var layout = NavigationLibraryLayout.default
        layout.apply(
            .init(
                enabled: [NavigationLibraryLayout.settingsKey, NavigationLibraryLayout.liveTVKey],
                disabled: available.filter { automaticKeys.contains($0) }
            ),
            available: available,
            automaticallyHiddenKeys: automaticKeys
        )
        XCTAssertTrue(layout.hiddenKeys.isEmpty)
        XCTAssertTrue(layout.shownKeys.isEmpty)
        let restored = try JSONDecoder().decode(
            NavigationLibraryLayout.self, from: JSONEncoder().encode(layout)
        )
        XCTAssertEqual(restored, layout)
        XCTAssertEqual(Set(restored.visibleKeys(available: available)), Set(available))
        XCTAssertFalse(restored.resolvingAutomaticVisibility(hidden: automaticKeys)
            .isVisible(NavigationLibraryLayout.watchlistKey))
    }

    func testShowingAutomaticallyHiddenWatchlistCreatesOnlyThatOverride() {
        let available = NavigationDestinationDefaults.compact(hasMusic: false)
        let automaticKeys = self.automaticKeys.union([NavigationLibraryLayout.discoverKey])
        var layout = NavigationLibraryLayout.default
        layout.apply(
            .init(
                enabled: [
                    NavigationLibraryLayout.liveTVKey, NavigationLibraryLayout.watchlistKey,
                    NavigationLibraryLayout.settingsKey,
                ],
                disabled: [
                    NavigationLibraryLayout.homeKey, NavigationLibraryLayout.searchKey,
                    NavigationLibraryLayout.discoverKey, NavigationLibraryLayout.upcomingKey
                ]
            ),
            available: available,
            automaticallyHiddenKeys: automaticKeys
        )
        XCTAssertEqual(layout.shownKeys, [NavigationLibraryLayout.watchlistKey])
        XCTAssertTrue(layout.hiddenKeys.isEmpty)
        XCTAssertTrue(layout.resolvingAutomaticVisibility(hidden: automaticKeys)
            .isVisible(NavigationLibraryLayout.watchlistKey))
    }

    func testLegacyDefaultsAreAutomaticButExplicitArrangementsArePreserved() throws {
        func decode(order: [String], hidden: [String] = []) throws -> NavigationLibraryLayout {
            try JSONDecoder().decode(
                NavigationLibraryLayout.self,
                from: JSONSerialization.data(withJSONObject: ["order": order, "hiddenKeys": hidden])
            )
        }
        for order in [[], ["server:movies", NavigationLibraryLayout.allLibrariesKey]] {
            let untouched = try decode(order: order)
            XCTAssertTrue(untouched.shownKeys.isEmpty)
            XCTAssertFalse(untouched.resolvingAutomaticVisibility(hidden: automaticKeys)
                .isVisible(NavigationLibraryLayout.watchlistKey))
        }
        let arranged = try decode(
            order: [NavigationLibraryLayout.watchlistKey, NavigationLibraryLayout.searchKey],
            hidden: [NavigationLibraryLayout.searchKey]
        )
        XCTAssertEqual(arranged.shownKeys, [NavigationLibraryLayout.watchlistKey])
        XCTAssertEqual(arranged.hiddenKeys, [NavigationLibraryLayout.searchKey])
    }

    func testAccountBackedIPTVStartupPrefersLiveTVWithoutChangingAdmission() {
        let admission = AppAdmissionContext(hasMediaAccounts: true)
        XCTAssertTrue(admission.canEnterApp)
        XCTAssertEqual(AppAdmissionNavigation.initialSelection(
            current: "home", visible: ["watchlist", "liveTV", "settings"],
            liveTV: "liveTV", fallback: "settings", admission: admission,
            hasPendingLiveTVEntry: false, prefersLiveTV: true
        ), "liveTV")
        XCTAssertEqual(AppAdmissionNavigation.initialSelection(
            current: "home", visible: ["home", "liveTV", "settings"],
            liveTV: "liveTV", fallback: "settings", admission: admission,
            hasPendingLiveTVEntry: false, prefersLiveTV: false
        ), "home")
        XCTAssertEqual(AppAdmissionNavigation.initialSelection(
            current: "home", visible: ["watchlist", "settings"],
            liveTV: "liveTV", fallback: "settings", admission: admission,
            hasPendingLiveTVEntry: false, prefersLiveTV: true
        ), "watchlist")
    }

    @MainActor
    func testLibrarySnapshotsSurviveFailureButNotSuccessfulRemovalOrAccountRemoval() {
        let suite = "NavigationContentAvailabilityTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let snapshot = NavigationLibrariesSnapshotStore(defaults: defaults, namespace: "viewer")
        snapshot.save([library("iptv")])
        let model = NavigationStyleSettingsModel(
            store: NavigationStyleSettingsStore(defaults: defaults, namespace: "viewer"),
            layoutStore: NavigationLibraryLayoutStore(defaults: defaults, namespace: "viewer"),
            librariesSnapshotStore: snapshot
        )
        XCTAssertEqual(model.contentLibraries, [library("iptv")])
        model.updateContentLibraries([], accountIDs: ["iptv"], unreachableAccountIDs: ["iptv"])
        XCTAssertEqual(model.contentLibraries, [library("iptv")])
        XCTAssertEqual(snapshot.load(), model.contentLibraries)
        model.updateContentLibraries([], accountIDs: ["iptv"], unreachableAccountIDs: [])
        XCTAssertTrue(model.contentLibraries.isEmpty)
        XCTAssertEqual(model.discoveredAccountIDs, ["iptv"])
        model.updateContentLibraries([library("iptv")], accountIDs: ["iptv"], unreachableAccountIDs: [])
        model.updateContentLibraries([], accountIDs: [], unreachableAccountIDs: [])
        XCTAssertTrue(model.contentLibraries.isEmpty)
        XCTAssertTrue(model.discoveredAccountIDs.isEmpty)
    }

    @MainActor
    func testManualWatchlistShowIsProfileScopedAndResetRestoresAutomaticDefault() {
        let suite = "NavigationContentAvailabilityTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        func model(_ namespace: String?) -> NavigationStyleSettingsModel {
            let result = NavigationStyleSettingsModel(
                store: NavigationStyleSettingsStore(defaults: defaults, namespace: namespace),
                layoutStore: NavigationLibraryLayoutStore(defaults: defaults, namespace: namespace)
            )
            result.automaticallyHiddenKeys = automaticKeys
            return result
        }
        let primary = model(nil)
        XCTAssertFalse(primary.showsWatchlist)
        primary.showsWatchlist = true
        XCTAssertTrue(model(nil).showsWatchlist)
        XCTAssertFalse(model("child").showsWatchlist)
        primary.resetLibraryLayout()
        XCTAssertFalse(primary.showsWatchlist)
        XCTAssertFalse(model(nil).showsWatchlist)
    }

    private func availability(
        accounts: [Account] = [], libraries: [AggregatedLibrary] = [],
        known: Set<String> = [], disabled: Set<String> = [],
        discovery: Bool = false, watchlist: Bool = false, titles: Bool = false
    ) -> NavigationContentAvailability {
        NavigationContentAvailability(
            accounts: accounts, libraries: libraries, discoveredAccountIDs: known,
            disabledLibraryKeys: disabled, hasDiscoverySearch: discovery, hasWatchlistItems: watchlist,
            hasWatchlistTitles: titles
        )
    }

    private func account(_ id: String, provider: ProviderKind) -> Account {
        Account(
            id: id,
            server: MediaServer(id: id, name: id, baseURL: URL(string: "https://example.invalid")!, provider: provider),
            userID: "user", userName: "User", deviceID: "device"
        )
    }

    private func library(
        _ accountID: String, kind: MediaItemKind = .movie, isMusic: Bool = false
    ) -> AggregatedLibrary {
        AggregatedLibrary(
            accountID: accountID, accountName: accountID, serverName: "Server", providerKind: .iptv,
            library: MediaLibrary(id: "movies", title: "Movies", kind: kind, isMusic: isMusic)
        )
    }
}
