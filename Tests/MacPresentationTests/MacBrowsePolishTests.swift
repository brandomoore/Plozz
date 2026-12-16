import CoreModels
import FeatureAuthCore
import XCTest
@testable import AppShellMac

@MainActor
final class MacBrowsePolishTests: XCTestCase {
    func testEmptySearchRechecksCachedTitlesAgainstVisibilityAndAccountAccess() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let viewer = MacViewer(profileID: "test", defaults: defaults)
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "s", name: "Test", baseURL: try XCTUnwrap(URL(string: "https://example.invalid")), provider: .jellyfin)
        let login = UserSession(server: server, userID: "u", userName: "Viewer", deviceID: "test", accessToken: "fixture")
        let account = try store.registerAuthenticatedSession(login).account
        let library = try MacLibrary(account: account, store: store, profileID: viewer.profileID, viewer: viewer)
        defer { library.deactivate() }

        func movie(_ id: String, libraryID: String? = "visible", played: Bool = false) -> MediaItem {
            MediaItem(id: id, title: id, kind: .movie, isPlayed: played, sourceAccountID: account.id, libraryID: libraryID)
        }
        var merged = movie("merged")
        merged.sources = [.init(accountID: account.id, itemID: "other", libraryID: "hidden", kind: .movie)]
        library.recent = [movie("new"), movie("hidden", libraryID: "hidden"), merged,
                          movie("unknown", libraryID: nil), movie("finished", played: true)]
        viewer.home.setGlobalRowEnabled(true, for: .recentlyAdded)
        viewer.home.setHideWatchedRecentlyAdded(true)
        XCTAssertEqual(library.searchSuggestions.map(\.id), ["new", "hidden", "merged", "unknown"])

        viewer.home.setEnabled(false, for: "\(account.id):hidden")
        XCTAssertEqual(library.searchSuggestions.map(\.id), ["new"])
        viewer.home.setGlobalRowEnabled(false, for: .recentlyAdded)
        XCTAssertTrue(library.searchSuggestions.isEmpty)
        viewer.home.setGlobalRowEnabled(true, for: .recentlyAdded)
        try store.remove(id: account.id)
        XCTAssertTrue(library.searchSuggestions.isEmpty)
    }
}
