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
    private final class LaunchStore: SecureStore, @unchecked Sendable {
        private let base = InMemorySecureStore()
        private let lock = NSLock()
        private var firstRosterReadOnMain: Bool?

        func beginLaunch() { lock.withLock { firstRosterReadOnMain = nil } }
        var launchedOnMain: Bool? { lock.withLock { firstRosterReadOnMain } }

        func readString(for key: String) throws -> String? {
            if key == "com.plozz.accounts.v2" {
                lock.withLock {
                    if firstRosterReadOnMain == nil { firstRosterReadOnMain = Thread.isMainThread }
                }
            }
            return try base.readString(for: key)
        }

        func string(for key: String) -> String? { base.string(for: key) }
        func setString(_ value: String, for key: String) throws { try base.setString(value, for: key) }
        func insertStringIfAbsent(_ value: String, for key: String) throws -> Bool {
            try base.insertStringIfAbsent(value, for: key)
        }
        func removeValue(for key: String) throws { try base.removeValue(for: key) }
    }

    private final class StubHomeProvider: MediaProvider, @unchecked Sendable {
        let kind: ProviderKind = .jellyfin
        let session: UserSession

        let resume: [MediaItem]
        let latestItems: @Sendable () async -> [MediaItem]

        init(session: UserSession, resume: [MediaItem], latestItems: @escaping @Sendable () async -> [MediaItem]) {
            self.session = session
            self.resume = resume
            self.latestItems = latestItems
        }

        func libraries() async throws -> [MediaLibrary] { [] }
        func continueWatching(limit: Int) async throws -> [MediaItem] { resume }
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
        secureStore: any SecureStore = InMemorySecureStore(),
        resume: [MediaItem] = [],
        latestItems: @escaping @Sendable () async -> [MediaItem] = { [] }
    ) throws -> (AccountStore, ProviderRegistry) {
        let store = AccountStore(secureStore: secureStore)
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
        registry.register(.jellyfin) { context in
            StubHomeProvider(session: context.session, resume: resume, latestItems: latestItems)
        }
        return (store, registry)
    }

    func testSetupWarmsResumeBeforeRecentlyAddedFinishes() async throws {
        let url = try XCTUnwrap(URL(string: "https://fixture.invalid/resume.jpg"))
        let resume = MediaItem(id: "resume", title: "Resume", kind: .movie, backdropURL: url)
        let (release, continuation) = AsyncStream<Void>.makeStream()
        let (store, registry) = try makeSeededStore(resume: [resume]) {
            for await _ in release { break }
            return []
        }
        let defaults = makeDefaults()
        let app = AppState(
            accountStore: store, registry: registry,
            profilesModel: ProfilesModel(store: ProfileStore(defaults: defaults))
        )
        app.bootstrap()
        let layout = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults))
        let setup = try XCTUnwrap(HomeHeroSetup(
            scope: app.currentHomeScopeKey, selection: app.profilesModel.selectionGeneration,
            accounts: app.accountsProviders, visibility: layout, settings: .default
        ))
        let warmed = expectation(description: "Resume preview ready while recent movies are pending")
        let task = Task {
            await setup.prepare(
                accounts: app.accountsProviders, layout: layout, artwork: .default, style: .landscape,
                isCurrent: { true }, warm: { reference in
                    XCTAssertEqual(reference, .remote(url))
                    warmed.fulfill()
                }
            )
        }
        await fulfillment(of: [warmed], timeout: 5)
        continuation.finish()
        await task.value
    }

    func testSetupWarmsOnlyFirstPreviewAndRejectsLateResultsAfterSelectionChanges() async throws {
        let first = try XCTUnwrap(URL(string: "https://fixture.invalid/first.jpg"))
        let (store, registry) = try makeSeededStore {
            [MediaItem(id: "first", title: "First", kind: .movie, backdropURL: first),
             MediaItem(id: "second", title: "Second", kind: .movie, backdropURL: first)]
        }
        let defaults = makeDefaults()
        let app = AppState(
            accountStore: store, registry: registry,
            profilesModel: ProfilesModel(store: ProfileStore(defaults: defaults))
        )
        app.bootstrap()
        let layout = HomeLibraryVisibilityModel(store: HomeLibraryVisibilityStore(defaults: defaults))
        let preparation = try XCTUnwrap(HomeHeroSetup(
            scope: app.currentHomeScopeKey, selection: app.profilesModel.selectionGeneration,
            accounts: app.accountsProviders, visibility: layout, settings: .default
        ))
        var warmed: [ArtworkReference] = []
        await preparation.prepare(
            accounts: app.accountsProviders, layout: layout, artwork: .default, style: .landscape,
            isCurrent: { true }, warm: { warmed.append($0) }
        )
        XCTAssertEqual(warmed, [.remote(first)])

        let started = expectation(description: "Second setup reads its feed")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        let (otherStore, otherRegistry) = try makeSeededStore {
            started.fulfill()
            for await _ in release { break }
            return [MediaItem(id: "late", title: "Late", kind: .movie, backdropURL: first)]
        }
        let other = AppState(
            accountStore: otherStore, registry: otherRegistry,
            profilesModel: ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        )
        other.bootstrap()
        let late = try XCTUnwrap(HomeHeroSetup(
            scope: other.currentHomeScopeKey, selection: other.profilesModel.selectionGeneration,
            accounts: other.accountsProviders, visibility: layout, settings: .default
        ))
        let task = Task {
            await late.prepare(
                accounts: other.accountsProviders, layout: layout, artwork: .default, style: .landscape,
                isCurrent: { other.isActiveProfileAuthorized }, warm: { warmed.append($0) }
            )
        }
        await fulfillment(of: [started], timeout: 5)
        other.profileFlow.requestProfileSelection()
        continuation.finish()
        await task.value
        XCTAssertEqual(warmed.count, 1)
    }

    func testHomePreloadRespectsAuthorizationAndReleasesStartupGateWhenLiveLoadSettles() async throws {
        let defaults = makeDefaults()
        let secureStore = LaunchStore()
        let (store, registry) = try makeSeededStore(secureStore: secureStore)
        let gate = StartupBackgroundWorkGate(fallbackDelay: .seconds(30))
        let appState = AppState(
            accountStore: store,
            registry: registry,
            profilesModel: ProfilesModel(store: ProfileStore(defaults: defaults)),
            startupBackgroundWorkGate: gate
        )
        secureStore.beginLaunch()
        await appState.bootstrapForLaunch()
        XCTAssertEqual(secureStore.launchedOnMain, false)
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

        XCTAssertNotNil(homeBox.existingValue(forKey: appState.currentHomeScopeKey))
    }

    func testProfileSelectionGetsItsOwnWindowAfterLaunchFallbackAndPreviousHome() async throws {
        let (store, registry) = try makeSeededStore()
        let profiles = ProfilesModel(store: ProfileStore(defaults: makeDefaults()))
        let first = profiles.activeProfileID
        profiles.setActiveAccountIDs(["acct-1"], for: first)
        let second = profiles.add(name: "Guest", activeAccountIDs: ["acct-1"], isAwaitingSetup: false).id
        profiles.markFirstRunProfileSetupComplete()
        let app = AppState(accountStore: store, registry: registry, profilesModel: profiles)
        app.bootstrap()
        app.startupBackgroundWorkGate.release()
        let box = LazyViewState<HomeViewModel>()
        defer { box.discard { $0.invalidate() } }
        for id in [first, second] {
            app.profileFlow.requestProfileSelection()
            app.profileFlow.selectProfileFromPicker(to: id)
            XCTAssertEqual(profiles.activeProfileID, id)
            let gate = app.homeWorkGate
            XCTAssertFalse(gate.isReleased)
            let load = try XCTUnwrap(HomeTabRuntime.preloadHomeIfAuthorized(appState: app, homeViewModelBox: box))
            await load.value
            XCTAssertTrue(gate.isReleased)
            XCTAssertTrue(app.homeWorkGate === gate)
        }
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
