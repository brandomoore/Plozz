import CoreModels
import FeatureAuth
import FeatureProfiles
import XCTest
@testable import AppShell
@testable import ProviderPlex

@MainActor
final class SharedPlexAccountTokenTests: XCTestCase {
    func testAppleTVProviderSendsTheLinkedAccountTokenToPlexForASharedServer() async throws {
        let suite = "SharedPlexAccountToken.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(id: "shared", name: "Server", baseURL: URL(string: "https://plex.invalid")!, provider: .plex)
        var session = UserSession(server: server, userID: "friend", userName: "Friend", deviceID: "fixture",
                                  accessToken: "friend-server")
        session.plexAccountToken = "friend-cloud"
        let account = try store.registerAuthenticatedSession(session).account
        store.setActiveAccountIDs([account.id])
        let profiles = ProfilesModel(store: ProfileStore(defaults: defaults))
        profiles.markFirstRunProfileSetupComplete()
        profiles.setActiveAccountIDs([account.id], for: profiles.activeProfileID)
        let state = AppState(accountStore: store, profilesModel: profiles)
        state.accountsProviders.reloadAccounts()

        let provider = try XCTUnwrap(state.accountsProviders.provider(forAccountID: account.id) as? PlexProvider)
        XCTAssertEqual(provider.session.accessToken, "friend-server")
        let cloud = try await provider.client.resolvingAccountToken()
        XCTAssertEqual(cloud.discoverImageURL(path: "/library/metadata/1/thumb")?.query, "X-Plex-Token=friend-cloud")
        XCTAssertEqual(provider.client.discoverImageURL(path: "/library/metadata/1/thumb")?.query,
                       "X-Plex-Token=friend-server")
    }
}
