import XCTest
import CoreModels
import CoreSecureStore
import CoreTrackerAuth
import CoreUI
import FeatureAuth
import FeatureHomeCore
import MDBListService
@testable import AppRuntime
@testable import AppShell

@MainActor
final class StartupDeferralTests: XCTestCase {
    private final class StubHomeProvider: MediaProvider, @unchecked Sendable {
        let kind: ProviderKind = .jellyfin
        let session: UserSession

        let latestItems: @Sendable () async -> [MediaItem]

        init(session: UserSession, latestItems: @escaping @Sendable () async -> [MediaItem]) {
            self.session = session
            self.latestItems = latestItems
        }

        func libraries() async throws -> [MediaLibrary] { [] }
        func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
        func latest(limit: Int) async throws -> [MediaItem] { await latestItems() }
        func item(id: String) async throws -> MediaItem { throw AppError.notFound }
        func children(of itemID: String) async throws -> [MediaItem] { [] }
        func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
            MediaPage(items: [], startIndex: 0, totalCount: 0)
        }
        func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
        func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
        func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
        func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "StartupDeferralTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeSeededStore(
        latestItems: @escaping @Sendable () async -> [MediaItem] = { [] }
    ) throws -> (AccountStore, ProviderRegistry) {
        let store = AccountStore(secureStore: InMemorySecureStore())
        let server = MediaServer(
            id: "srv-1",
            name: "Stub JF",
            baseURL: URL(string: "http://127.0.0.1:8096")!,
            provider: .jellyfin
        )
        let account = Account(
            id: "acct-1",
            server: server,
            userID: "user-1",
            userName: "Viewer",
            deviceID: "device-1"
        )
        try store.add(account, token: "token-1")
        let registry = ProviderRegistry()
        registry.register(.jellyfin) { context in StubHomeProvider(session: context.session, latestItems: latestItems) }
        return (store, registry)
    }

    func testHomePreloadRespectsAuthorizationAndReleasesStartupGateWhenLiveLoadSettles() async throws {
        let defaults = makeDefaults()
        let (store, registry) = try makeSeededStore()
        let gate = StartupBackgroundWorkGate(fallbackDelay: .seconds(30))
        let appState = AppState(
            accountStore: store,
            registry: registry,
            profilesModel: ProfilesModel(store: ProfileStore(defaults: defaults)),
            startupBackgroundWorkGate: gate
        )
        appState.bootstrap()
        XCTAssertTrue(appState.isActiveProfileAuthorized)
        XCTAssertFalse(gate.isReleased, "Bootstrap must keep background work gated until Home settles")

        let homeBox = LazyViewState<HomeViewModel>()
        let preloadTask = HomeTabRuntime.preloadHomeIfAuthorized(
            appState: appState,
            homeViewModelBox: homeBox
        )
        XCTAssertNotNil(preloadTask, "Authorized profile should overlap Home preload with startup")
        await preloadTask?.value

        XCTAssertTrue(gate.isReleased, "Settling initial Home load must release startupBackgroundWorkGate")

        // The preloaded HomeViewModel must be reused under the exact same scope key.
        XCTAssertNotNil(homeBox.existingValue(forKey: appState.currentHomeScopeKey))
    }

    func testCatalogReadinessKeepsThePreloadedHomeAndItsInFlightShelves() async throws {
        let started = expectation(description: "Home started fetching a shelf")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        let itemID = UUID().uuidString
        let (store, registry) = try makeSeededStore {
            started.fulfill()
            for await _ in release { break }
            return [MediaItem(id: itemID, title: "First movie", kind: .movie)]
        }
        let defaults = makeDefaults()
        let service = MDBListService(
            config: .init(deviceClientID: "fixture"), tokenStore: InMemoryTrackerTokenStore(), defaults: defaults
        )
        let app = AppState(
            accountStore: store, registry: registry,
            profilesModel: ProfilesModel(store: ProfileStore(defaults: defaults)), mdbListService: service
        )
        app.bootstrap()
        let box = LazyViewState<HomeViewModel>()
        let load = try XCTUnwrap(HomeTabRuntime.preloadHomeIfAuthorized(appState: app, homeViewModelBox: box))
        let model = try XCTUnwrap(box.existingValue(forKey: app.currentHomeScopeKey))
        defer { model.invalidate() }
        let initialKey = app.homeCatalogKey
        XCTAssertNil(model.mdbListHome)
        await fulfillment(of: [started], timeout: 5)
        await app.ensureTrackersScopedToActiveProfile()
        XCTAssertNotEqual(app.homeCatalogKey, initialKey)
        app.updateHomeCatalog(model)
        let reader = try XCTUnwrap(model.mdbListHome)
        XCTAssertTrue(reader.isCurrent())
        continuation.finish()
        await load.value
        XCTAssertTrue(model.state.value?.latest.contains { $0.id == itemID } == true)
        let revisit = HomeTabRuntime.preloadHomeIfAuthorized(appState: app, homeViewModelBox: box)
        await revisit?.value
        XCTAssertTrue(box.existingValue(forKey: app.currentHomeScopeKey) === model)
        app.profileFlow.requestProfileSelection()
        XCTAssertFalse(reader.isCurrent())
        XCTAssertNil(model.recommendationScope)
    }

    func testRevokedProfileCannotPublishInFlightHomeResponse() async throws {
        let started = expectation(description: "Home requested latest items")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        let lateID = UUID().uuidString
        let (store, registry) = try makeSeededStore {
            started.fulfill()
            for await _ in release { break }
            return [MediaItem(id: lateID, title: "Late movie", kind: .movie)]
        }
        let appState = AppState(
            accountStore: store, registry: registry,
            profilesModel: ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        )
        appState.bootstrap()
        let box = LazyViewState<HomeViewModel>()
        let task = try XCTUnwrap(HomeTabRuntime.preloadHomeIfAuthorized(appState: appState, homeViewModelBox: box))
        let model = try XCTUnwrap(box.existingValue(forKey: appState.currentHomeScopeKey))
        await fulfillment(of: [started], timeout: 5)
        appState.profileFlow.requestProfileSelection()
        XCTAssertFalse(appState.isActiveProfileAuthorized)
        continuation.finish()
        await task.value
        XCTAssertFalse(model.state.value?.latest.contains { $0.id == lateID } == true)
    }

    func testHomePreloadSkipsWhenProfileIsNotAuthorized() throws {
        let defaults = makeDefaults()
        let (store, registry) = try makeSeededStore()
        let profileStore = ProfileStore(defaults: defaults)
        let profilesModel = ProfilesModel(store: profileStore)
        // Adding a second profile triggers the launch profile picker so active profile is not yet authorized.
        _ = profilesModel.add(name: "Guest")
        let gate = StartupBackgroundWorkGate(fallbackDelay: .seconds(30))
        let appState = AppState(
            accountStore: store,
            registry: registry,
            profilesModel: profilesModel,
            startupBackgroundWorkGate: gate
        )
        appState.bootstrap()

        XCTAssertFalse(appState.isActiveProfileAuthorized)
        let homeBox = LazyViewState<HomeViewModel>()
        let preloadTask = HomeTabRuntime.preloadHomeIfAuthorized(
            appState: appState,
            homeViewModelBox: homeBox
        )
        XCTAssertNil(preloadTask, "Preload must never bypass profile picker / authorization boundaries")
    }
}
