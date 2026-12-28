import XCTest
@testable import CoreModels

@MainActor
final class HomeLibraryVisibilityBackgroundRefreshTests: XCTestCase {
    private actor AsyncLatch {
        private var opened = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if opened { return }
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }

        func open() {
            guard !opened else { return }
            opened = true
            let pending = waiters
            waiters.removeAll()
            pending.forEach { $0.resume() }
        }
    }

    private final class StubLayoutProvider: MediaProvider, @unchecked Sendable {
        let kind: ProviderKind = .jellyfin
        let session: UserSession
        private let lock = NSLock()
        private var layouts: [ServerHomeLayout?]
        private var gate: AsyncLatch?
        private var calls = 0

        init(session: UserSession, layouts: [ServerHomeLayout?]) {
            self.session = session
            self.layouts = layouts
        }

        func setGate(_ gate: AsyncLatch?) {
            lock.lock()
            self.gate = gate
            lock.unlock()
        }

        var layoutCallCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return calls
        }

        func serverHomeLayout() async throws -> ServerHomeLayout? {
            let activeGate: AsyncLatch?
            let nextLayout: ServerHomeLayout?
            lock.lock()
            calls += 1
            activeGate = gate
            if layouts.count > 1 {
                nextLayout = layouts.removeFirst()
            } else {
                nextLayout = layouts.first ?? nil
            }
            lock.unlock()
            if let activeGate {
                await activeGate.wait()
            }
            return nextLayout
        }

        func libraries() async throws -> [MediaLibrary] { [] }
        func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
        func latest(limit: Int) async throws -> [MediaItem] { [] }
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
        let suite = "HomeLibraryVisibilityBackgroundRefreshTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeAccount(layouts: [ServerHomeLayout?]) -> (ResolvedAccount, StubLayoutProvider) {
        let server = MediaServer(
            id: "srv-1",
            name: "Home JF",
            baseURL: URL(string: "http://127.0.0.1:8096")!,
            provider: .jellyfin
        )
        let session = UserSession(
            server: server,
            userID: "user-1",
            userName: "viewer",
            deviceID: "device-1",
            accessToken: "token"
        )
        let provider = StubLayoutProvider(session: session, layouts: layouts)
        let account = Account(
            id: "acct-jf",
            server: server,
            userID: "user-1",
            userName: "viewer",
            deviceID: "device-1"
        )
        return (ResolvedAccount(account: account, provider: provider), provider)
    }

    func testCachedServerDefaultsReturnImmediatelyAndRefreshInBackground() async {
        let defaults = makeDefaults()
        let store = HomeLibraryVisibilityStore(defaults: defaults, namespace: "profile-bg")
        let initialLayout = ServerHomeLayout(
            sections: [ServerHomeSection(id: "sec-1", kind: .recentlyAdded, libraryID: "lib-1")],
            source: .webPreferences
        )
        let updatedLayout = ServerHomeLayout(
            sections: [
                ServerHomeSection(id: "sec-1", kind: .recentlyAdded, libraryID: "lib-1"),
                ServerHomeSection(id: "sec-2", kind: .nextUp, libraryID: "lib-2")
            ],
            source: .webPreferences
        )
        let (account, provider) = makeAccount(layouts: [initialLayout, updatedLayout])
        let accounts = [account]

        // Cold pass persists the server layout to disk.
        let coldModel = HomeLibraryVisibilityModel(store: store)
        coldModel.useRowDefaults(.matchServer)
        await coldModel.prepareServerDefaults(accounts: accounts, refreshCachedInBackground: true)
        XCTAssertEqual(provider.layoutCallCount, 1)
        XCTAssertEqual(coldModel.visibility.rowCustomization?.resolvedDefaults?.serverRows.map(\.section.id), ["sec-1"])

        // Warm launch: gate the network refresh so blocking would deadlock.
        let warmModel = HomeLibraryVisibilityModel(store: store)
        warmModel.restoreServerDefaults(accounts: accounts)
        XCTAssertEqual(warmModel.visibility.rowCustomization?.resolvedDefaults?.serverRows.map(\.section.id), ["sec-1"])
        warmModel.restoreServerDefaults(accounts: [])
        XCTAssertNil(warmModel.visibility.rowCustomization?.resolvedDefaults)
        warmModel.restoreServerDefaults(accounts: accounts)
        XCTAssertEqual(provider.layoutCallCount, 1, "First paint must not start or satisfy a live refresh.")
        let networkGate = AsyncLatch()
        provider.setGate(networkGate)
        var backgroundUpdates = 0

        await warmModel.prepareServerDefaults(
            accounts: accounts,
            refreshCachedInBackground: true,
            onBackgroundUpdate: { backgroundUpdates += 1 }
        )

        // Returned immediately with cached defaults without waiting for the gated network fetch.
        XCTAssertEqual(
            warmModel.visibility.rowCustomization?.resolvedDefaults?.serverRows.map(\.section.id),
            ["sec-1"]
        )
        XCTAssertEqual(backgroundUpdates, 0)

        // Release network refresh and wait for the updated layout to land.
        await networkGate.open()
        for _ in 0..<200 {
            if backgroundUpdates > 0 { break }
            try? await Task.sleep(for: .milliseconds(5))
        }

        XCTAssertEqual(backgroundUpdates, 1)
        XCTAssertEqual(
            warmModel.visibility.rowCustomization?.resolvedDefaults?.serverRows.map(\.section.id),
            ["sec-1", "sec-2"]
        )
    }

    func testUnchangedBackgroundRefreshDoesNotFireRedundantUpdateCallback() async {
        let defaults = makeDefaults()
        let store = HomeLibraryVisibilityStore(defaults: defaults, namespace: "profile-unchanged")
        let stableLayout = ServerHomeLayout(
            sections: [ServerHomeSection(id: "sec-1", kind: .recentlyAdded, libraryID: "lib-1")],
            source: .webPreferences
        )
        let (account, provider) = makeAccount(layouts: [stableLayout, stableLayout])
        let accounts = [account]

        let coldModel = HomeLibraryVisibilityModel(store: store)
        coldModel.useRowDefaults(.matchServer)
        await coldModel.prepareServerDefaults(accounts: accounts, refreshCachedInBackground: true)

        let warmModel = HomeLibraryVisibilityModel(store: store)
        var backgroundUpdates = 0
        await warmModel.prepareServerDefaults(
            accounts: accounts,
            refreshCachedInBackground: true,
            onBackgroundUpdate: { backgroundUpdates += 1 }
        )
        for _ in 0..<100 {
            if provider.layoutCallCount >= 2 { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        try? await Task.sleep(for: .milliseconds(25))

        XCTAssertEqual(provider.layoutCallCount, 2)
        XCTAssertEqual(backgroundUpdates, 0)
    }
}
