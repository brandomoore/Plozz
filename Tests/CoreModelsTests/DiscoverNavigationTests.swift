import XCTest
@testable import CoreModels

@MainActor
final class DiscoverNavigationTests: XCTestCase {
    func testDiscoverDefaultsOnForAdultsWithoutPersistingIntent() throws {
        let suite = "DiscoverNavigationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NavigationLibraryLayoutStore(defaults: defaults)
        let model = NavigationStyleSettingsModel(
            store: NavigationStyleSettingsStore(defaults: defaults), layoutStore: store
        )
        let state = Policy()
        model.setDiscoveryPolicy { !state.isKids }
        let key = NavigationLibraryLayout.discoverKey
        XCTAssertTrue(model.showsDiscoverInSearch)
        XCTAssertTrue(model.resolvedLayout(
            additionallyHiddenKeys: NavigationDestinationDefaults.iOSAutomaticallyHiddenKeys
        ).isVisible(key))
        state.isKids = true
        XCTAssertFalse(model.showsDiscoverInSearch)
        XCTAssertEqual(store.load(), .default)
    }

    func testManualChoiceSurvivesNavigationResetButNeverEnablesKidsAccess() throws {
        let suite = "DiscoverNavigationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = NavigationLibraryLayout.discoverKey
        let store = NavigationLibraryLayoutStore(defaults: defaults)
        store.save(.init(shownKeys: [key]))
        let model = NavigationStyleSettingsModel(
            store: NavigationStyleSettingsStore(defaults: defaults), layoutStore: store
        )
        let state = Policy()
        model.setDiscoveryPolicy { !state.isKids }
        XCTAssertTrue(model.resolvedLibraryLayout.isVisible(key))
        state.isKids = true
        XCTAssertFalse(model.resolvedLibraryLayout.isVisible(key))
        XCTAssertFalse(model.availableNavigationKeys(NavigationDestinationDefaults.iOS).contains(key))
        let sections = model.librarySections(available: NavigationDestinationDefaults.iOS)
        XCTAssertFalse(sections.enabled.contains(key))
        XCTAssertFalse(sections.disabled.contains(key))
        XCTAssertTrue(store.load().shownKeys.contains(key), "Access policy must not rewrite saved adult intent.")
        state.isKids = false
        XCTAssertTrue(model.resolvedLibraryLayout.isVisible(key))
        model.showsDiscoverInSearch = false
        model.resetLibraryLayout()
        XCTAssertFalse(model.showsDiscoverInSearch)
        XCTAssertTrue(store.load().hiddenKeys.contains(key))
    }

    func testRetiredDiscoverRestoresSearchWithoutAddingAnotherDestination() {
        XCTAssertEqual(NavigationRailDestination(storageValue: "discover"), .search)
        XCTAssertNil(NavigationRailPlan.destination(for: NavigationLibraryLayout.discoverKey))
        for keys in [NavigationDestinationDefaults.compact(hasMusic: true),
                     NavigationDestinationDefaults.iOS, NavigationDestinationDefaults.rail(visibleLibraries: [], hasMusic: true)] {
            XCTAssertFalse(keys.contains(NavigationLibraryLayout.discoverKey))
            XCTAssertEqual(keys.filter { $0 == NavigationLibraryLayout.searchKey }.count, 1)
        }
    }

    func testAvailableNowRequiresLibraryProofNotSeerrAvailability() {
        let remote = MediaItem(
            id: "seer:movie:1", title: "Remote", kind: .movie,
            availability: .available, locallyValidatedPlayableSource: false
        )
        var owned = remote
        owned.locallyValidatedPlayableSource = true
        XCTAssertFalse(DiscoverFilters(availableNow: true).includes(remote))
        XCTAssertTrue(DiscoverFilters(availableNow: true).includes(owned))
        owned.isPlayed = true
        XCTAssertFalse(DiscoverFilters(availableNow: true, hideWatched: true).includes(owned))
        XCTAssertTrue(DiscoverFilters(hideWatched: true).includes(remote))
    }

    private final class Policy {
        var isKids = false
    }
}
