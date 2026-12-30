import XCTest
import CoreModels
import FeatureHomeCore
import TestSupportContentRefresh
@testable import FeatureHome

@MainActor
final class HomeViewModelStalenessRefreshTests: XCTestCase {

    func testLifecycleRequestRechecksTheProviderOnBothPlatforms() async throws {
        for profile in [ContentRefreshProfile.tvOS, .iOS] {
            let harness = ContentRefreshHarness(profile: profile)
            let provider = CountingResumeProvider()
            let model = makeModel(provider: provider, policy: ContinueWatchingPolicy(refreshAfter: 600))
            defer { model.invalidate() }
            await model.loadIfNeeded(for: visibility)
            let initialCalls = provider.continueWatchingCalls
            harness.show(ContentRefreshTestConstants.home)
            XCTAssertNil(harness.coordinator.request)
            harness.coordinator.applicationWillResignActive()
            harness.advance(by: ContentRefreshTestConstants.shortAway)
            harness.coordinator.applicationDidBecomeActive()
            let request = try XCTUnwrap(harness.coordinator.request)
            XCTAssertEqual(request.action, .reloadHome)
            await model.loadIfNeeded(for: visibility, trigger: request.reason.diagnosticTrigger, forceRefresh: true)
            XCTAssertGreaterThan(provider.continueWatchingCalls, initialCalls)
            XCTAssertNotNil(model.state.value)
        }
    }

    func testBackgroundInvalidationWaitsForTheNextVisit() async {
        let provider = CountingResumeProvider()
        let model = makeModel(provider: provider, policy: ContinueWatchingPolicy(refreshAfter: 600))
        defer { model.invalidate() }
        await model.loadIfNeeded(for: visibility)
        let calls = provider.continueWatchingCalls
        let displayed = model.state
        model.setNeedsRefresh()
        XCTAssertEqual(provider.continueWatchingCalls, calls)
        XCTAssertEqual(model.state, displayed)
        await model.loadIfNeeded(for: visibility)
        XCTAssertEqual(provider.continueWatchingCalls, calls + 1)
        await model.loadIfNeeded(for: visibility)
        XCTAssertEqual(provider.continueWatchingCalls, calls + 1)
    }

    private func makeModel(
        provider: CountingResumeProvider,
        policy: ContinueWatchingPolicy
    ) -> HomeViewModel {
        let server = MediaServer(
            id: "srv", name: "S", baseURL: URL(string: "http://host")!, provider: .jellyfin
        )
        let account = Account(id: "acct", server: server, userID: "u", userName: "U", deviceID: "d")
        return HomeViewModel(
            accounts: [ResolvedAccount(account: account, provider: provider)],
            layoutStore: InMemoryHomeLayoutStore(),
            currentVisibility: { self.visibility },
            policy: policy
        )
    }

    private var visibility = HomeLibraryVisibility(mergeLibrariesOnHome: true)

    func testAStaleRowIsRefreshedOnReturningToHome() async {
        let provider = CountingResumeProvider()
        let model = makeModel(provider: provider, policy: ContinueWatchingPolicy(refreshAfter: 0))

        await model.loadIfNeeded(for: visibility)
        let afterFirstLoad = provider.continueWatchingCalls
        XCTAssertGreaterThan(afterFirstLoad, 0, "The first appearance must load")

        await model.loadIfNeeded(for: visibility)

        XCTAssertGreaterThan(
            provider.continueWatchingCalls,
            afterFirstLoad,
            "Returning to a stale row must ask the servers again"
        )
    }

    func testAFreshRowIsLeftAloneOnReturningToHome() async {
        let provider = CountingResumeProvider()
        let model = makeModel(provider: provider, policy: ContinueWatchingPolicy(refreshAfter: 600))

        await model.loadIfNeeded(for: visibility)
        let afterFirstLoad = provider.continueWatchingCalls

        await model.loadIfNeeded(for: visibility)
        await model.loadIfNeeded(for: visibility)

        XCTAssertEqual(
            provider.continueWatchingCalls,
            afterFirstLoad,
            "Within the window a reappearance stays a no-op, so the row cannot reshuffle under the viewer"
        )
    }

    func testTheStaleRefreshNeverFlashesTheSkeleton() async {
        let provider = CountingResumeProvider()
        let model = makeModel(provider: provider, policy: ContinueWatchingPolicy(refreshAfter: 0))

        await model.loadIfNeeded(for: visibility)
        XCTAssertNotNil(model.state.value, "Precondition: content is loaded")

        await model.loadIfNeeded(for: visibility)

        XCTAssertNotNil(
            model.state.value,
            "The refresh must keep content loaded throughout rather than passing through a loading state"
        )
    }

    func testAVisibilityChangeStillReloadsWithinTheWindow() async {
        let provider = CountingResumeProvider()
        let model = makeModel(provider: provider, policy: ContinueWatchingPolicy(refreshAfter: 600))

        await model.loadIfNeeded(for: visibility)
        let afterFirstLoad = provider.continueWatchingCalls

        visibility.mergeLibrariesOnHome = false
        await model.loadIfNeeded(for: visibility)

        XCTAssertGreaterThan(provider.continueWatchingCalls, afterFirstLoad)
    }
}

private final class CountingResumeProvider: MediaProvider, @unchecked Sendable {
    let kind: ProviderKind = .jellyfin
    let session = UserSession(
        server: MediaServer(
            id: "srv", name: "S", baseURL: URL(string: "http://host")!, provider: .jellyfin
        ),
        userID: "u",
        userName: "User",
        deviceID: "d",
        accessToken: "TOKEN"
    )

    private let lock = NSLock()
    private var calls = 0
    var continueWatchingCalls: Int {
        lock.lock(); defer { lock.unlock() }; return calls
    }

    func continueWatching(limit: Int) async throws -> [MediaItem] {
        lock.lock(); calls += 1; lock.unlock()
        var item = MediaItem(id: "resume-1", title: "Halfway", kind: .movie)
        item.resumePosition = 600
        item.lastPlayedAt = Date()
        return [item]
    }

    func libraries() async throws -> [MediaLibrary] {
        [MediaLibrary(id: "L1", title: "Movies", kind: .movie)]
    }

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
