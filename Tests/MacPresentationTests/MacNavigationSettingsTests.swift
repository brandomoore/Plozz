import AppKit
import CoreModels
import FeatureAuthCore
import SwiftUI
import XCTest
@testable import AppShellMac

@MainActor
final class MacNavigationSettingsTests: XCTestCase {
    private typealias Key = NavigationLibraryLayout

    private func makeLibrary(defaults: UserDefaults, profileID: String = ProfileStore.defaultProfileID) throws -> MacLibrary {
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        let login = UserSession(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let viewer = MacViewer(profileID: profileID, defaults: defaults, liveTVStorage: InMemorySecureStore())
        let library = try MacLibrary(account: account, store: store, http: StubHTTPClient(), profileID: profileID, viewer: viewer)
        library.libraries = [.init(id: "films", title: "Films", kind: .movie), .init(id: "tv", title: "TV", kind: .series)]
        return library
    }

    func testShortcutEditsSurviveDiscoveryAndProfileReloadWithoutChangingLibraryAccess() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = try makeLibrary(defaults: defaults, profileID: "guest")
        defer { root.deactivate() }
        let films = try XCTUnwrap(root.accountLibraries.first)
        let route = MacBrowser.Destination.library(root.account.id, films.library.id)
        func plan() -> MacNavigationPlan { MacNavigationPlan(library: root) }
        XCTAssertEqual(plan().destinations, [.home, .search, .watchlist])
        XCTAssertTrue(plan().sections.disabled.contains(Key.allLibrariesKey))
        XCTAssertTrue(MacNavigationPlan(library: root, including: route).destinations.contains(route))
        XCTAssertEqual(root.viewer.navigation.libraryLayout, .default)

        plan().apply(.show, to: films.key)
        let index = try XCTUnwrap(plan().sections.enabled.firstIndex(of: films.key))
        plan().move(from: IndexSet(integer: index), to: 0)
        plan().apply(.hide, to: Key.homeKey)
        plan().apply(.hide, to: Key.watchlistKey)
        root.viewer.navigation.renameDestination(films.key, to: "  Cinema  ", homeVisibility: root.home)
        XCTAssertEqual(plan().destinations, [route, .search])
        XCTAssertEqual(plan().resolvedSelection(.search), .search)
        XCTAssertEqual(plan().resolvedSelection(.home), route)
        XCTAssertEqual(plan().visible.first?.title, Text(verbatim: "Cinema"))
        root.home.setEnabled(false, for: films.key)
        XCTAssertNil(plan().shortcuts[Key.allLibrariesKey])
        XCTAssertNil(MacNavigationPlan(library: root, including: route).shortcuts[films.key])
        XCTAssertEqual(plan().resolvedSelection(route), .search)
        plan().apply(.show, to: Key.watchlistKey)
        root.home.setEnabled(true, for: films.key)
        root.viewer.refreshSyncedSettings()
        XCTAssertEqual(plan().destinations, [route, .search, .watchlist])
        XCTAssertEqual(MacViewer(profileID: ProfileStore.defaultProfileID, defaults: defaults).navigation.libraryLayout, .default)
        plan().apply(.hide, to: films.key)
        XCTAssertTrue(root.home.isEnabled(films.key))
        root.viewer.navigation.resetLibraryLayout()
        XCTAssertEqual(plan().destinations, [.home, .search, .watchlist])
        XCTAssertEqual(plan().shortcuts[films.key]?.title, Text(verbatim: "Cinema"))
    }

    func testUnavailableOnlySelectionUsesTemporaryFallbackAndNeverHidesLastDestination() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = try makeLibrary(defaults: defaults)
        defer { root.deactivate() }
        let layout = Key(hiddenKeys: [Key.homeKey, Key.searchKey, Key.watchlistKey], shownKeys: [Key.allLibrariesKey])
        NavigationLibraryLayoutStore(defaults: defaults).save(layout)
        root.viewer.refreshSyncedSettings()
        let loaded = MacNavigationPlan(library: root)
        XCTAssertEqual(loaded.destinations, [.allLibraries])
        loaded.apply(.hide, to: Key.allLibrariesKey)
        XCTAssertEqual(root.viewer.navigation.libraryLayout, layout)

        let entries = root.libraries
        root.libraries = []
        XCTAssertEqual(MacNavigationPlan(library: root).resolvedSelection(.allLibraries), .home)
        XCTAssertEqual(root.viewer.navigation.libraryLayout, layout)
        root.libraries = entries
        XCTAssertEqual(MacNavigationPlan(library: root).resolvedSelection(.home), .allLibraries)
    }

    func testNavigationEditorAndSearchRetireForKidsAndLockedProfiles() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = MacSession(defaults: defaults, initialVolume: 0)
        session.restore { AccountStore(secureStore: InMemorySecureStore()) }
        let server = MediaServer(id: "s", name: "Cinema", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")),
                                 provider: .jellyfin)
        session.choosingServer = true
        try session.connect(.init(server: server, userID: "viewer", userName: "Viewer", deviceID: "test", accessToken: "fixture"))
        defer { session.library?.deactivate() }
        let adult = session.profileID
        XCTAssertTrue(MacNavigationSettings.canEdit(session))
        let settings = MacPlaybackSettings(session: session)
        XCTAssertTrue(settings.sidebarGroups.flatMap(\.pages).contains(.navigation))
        XCTAssertEqual(MacSettingsCatalog(session: session).pages["navigation-order"], .navigation)
        session.addProfile(named: "Child", kids: true)
        XCTAssertTrue(try XCTUnwrap(session.activeProfile).isKids)
        XCTAssertNotNil(session.library)
        XCTAssertFalse(MacNavigationSettings.canEdit(session))
        let childPages = Set(settings.sidebarGroups.flatMap(\.pages))
        XCTAssertTrue(childPages.isDisjoint(with: [.navigation, .downloads, .seerr, .profiles, .sync, .metadata, .support]))
        XCTAssertTrue(childPages.isSuperset(of: [.playback, .ratingsAndSpoilers, .language]))
        XCTAssertNil(MacSettingsCatalog(session: session).pages["navigation-order"])
        session.select(profile: adult)
        try await session.setProfilePIN("1234")
        session.lockCurrentProfile()
        XCTAssertTrue(session.needsUnlock)
        XCTAssertEqual(settings.sidebarGroups.flatMap(\.pages), [.playback, .appearance])
        XCTAssertFalse(MacNavigationSettings.canEdit(session))
        XCTAssertNil(MacSettingsCatalog(session: session).pages["navigation-order"])
    }

    func testMountedSidebarKeepsSelectionThroughReorderAndRecoversWhenHidden() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = try makeLibrary(defaults: defaults)
        defer { root.deactivate() }
        root.loaded = true
        root.hero.settings.isEnabled = false
        let session = MacSession(defaults: defaults, initialVolume: 0)
        let host = NSHostingView(rootView: MacBrowser(library: root).environment(session)
            .defaultAppStorage(defaults).transaction { $0.disablesAnimations = true })
        let window = offscreenWindow(size: .init(width: 1040, height: 680))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func sidebar(_ view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            for child in view.subviews {
                if let table = sidebar(child) { return table }
            }
            return nil
        }
        func expectSidebar(rows: Int, selected: Int) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            repeat {
                await Task.yield()
                host.layoutSubtreeIfNeeded()
                if let table = sidebar(host), table.numberOfRows == rows, table.selectedRow == selected { return }
            } while ContinuousClock.now < deadline
            let table = try XCTUnwrap(sidebar(host))
            XCTAssertEqual(table.numberOfRows, rows)
            XCTAssertEqual(table.selectedRow, selected)
        }
        try await expectSidebar(rows: 3, selected: 0)
        MacNavigationPlan(library: root).apply(.moveUp, to: Key.searchKey)
        try await expectSidebar(rows: 3, selected: 1)
        MacNavigationPlan(library: root).apply(.hide, to: Key.homeKey)
        try await expectSidebar(rows: 2, selected: 0)
    }
}
