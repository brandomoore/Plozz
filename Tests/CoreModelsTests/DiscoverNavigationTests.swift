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
        model.showsDiscoverInSearch = false
        state.isKids = false
        XCTAssertTrue(model.showsDiscoverInSearch)
        XCTAssertFalse(ProfileSettingsTransfer.capture(namespace: nil, defaults: defaults)
            .keys.contains(NavigationStyleSettingsStore.discoverInSearchKey))
        XCTAssertEqual(store.load(), .default)
    }

    func testHiddenLegacyTabDoesNotOptOutAndNewSearchChoiceSurvivesNavigationReset() throws {
        let suite = "DiscoverNavigationTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = NavigationLibraryLayout.discoverKey
        let store = NavigationLibraryLayoutStore(defaults: defaults)
        let oldLayout = NavigationLibraryLayout(order: [key], hiddenKeys: [key])
        store.save(oldLayout)
        func load(_ namespace: String? = nil) -> NavigationStyleSettingsModel {
            NavigationStyleSettingsModel(
                store: NavigationStyleSettingsStore(defaults: defaults, namespace: namespace),
                layoutStore: NavigationLibraryLayoutStore(defaults: defaults, namespace: namespace)
            )
        }
        let model = load()
        XCTAssertTrue(model.showsDiscoverInSearch)
        model.showsDiscoverInSearch = false
        XCTAssertEqual(store.load(), oldLayout)
        model.resetLibraryLayout()
        XCTAssertFalse(load().showsDiscoverInSearch)
        XCTAssertTrue(load("other").showsDiscoverInSearch)

        let entries = ProfileSettingsTransfer.capture(namespace: nil, defaults: defaults)
        ProfileSettingsTransfer.apply(entries, namespace: "receiver", defaults: defaults)
        let received = load("receiver")
        XCTAssertFalse(received.showsDiscoverInSearch)
        let state = Policy()
        received.setDiscoveryPolicy { !state.isKids }
        state.isKids = true
        received.showsDiscoverInSearch = true
        XCTAssertFalse(received.showsDiscoverInSearch)
        state.isKids = false
        XCTAssertFalse(received.showsDiscoverInSearch, "A Kids session cannot replace adult intent.")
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
