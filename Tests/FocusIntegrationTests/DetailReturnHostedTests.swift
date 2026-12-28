#if os(tvOS)
import CoreModels
import FeatureHome
import FeatureHomeCore
import Observation
import SwiftUI
import UIKit
import XCTest

/// A loaded detail page stays as it was when playback covers it or another page is
/// pushed over it; revealing it again must not repeat the page's initial load.
@MainActor
final class DetailReturnHostedTests: XCTestCase {
    func testMountingAfterACompletedLoadKeepsTheLoadedPage() async throws {
        let fixture = try await DetailReturnFixture()
        defer { fixture.close() }
        try await fixture.waitForAppearances(1)
        try await fixture.observeQuietPeriod()
        XCTAssertEqual(fixture.provider.itemRequests, 1)
    }

    func testClosingAFullScreenCoverKeepsTheLoadedPage() async throws {
        let fixture = try await DetailReturnFixture()
        defer { fixture.close() }
        try await fixture.waitForAppearances(1)
        try await fixture.observeQuietPeriod()
        let requestsBeforeCover = fixture.provider.itemRequests

        fixture.probe.covered = true
        try await waitUntil("cover presented") { fixture.probe.coverAppearances == 1 }
        fixture.probe.covered = false
        try await waitUntil("cover dismissed") { fixture.window.rootViewController?.presentedViewController == nil }
        try await fixture.observeQuietPeriod()

        XCTAssertEqual(fixture.probe.disappearances, 0, "A tvOS full-screen cover leaves the page mounted.")
        XCTAssertEqual(fixture.provider.itemRequests, requestsBeforeCover)
        XCTAssertEqual(fixture.detail.state.value?.item.id, fixture.provider.seed.id)
    }

    func testReturningFromAPushedPageKeepsTheLoadedPage() async throws {
        let fixture = try await DetailReturnFixture()
        defer { fixture.close() }
        try await fixture.waitForAppearances(1)
        try await fixture.observeQuietPeriod()
        let requestsBeforePush = fixture.provider.itemRequests

        fixture.probe.pushed = true
        try await waitUntil("page hidden by push") { fixture.probe.disappearances == 1 }
        fixture.probe.pushed = false
        try await fixture.waitForAppearances(2)
        try await fixture.observeQuietPeriod()

        XCTAssertEqual(fixture.provider.itemRequests, requestsBeforePush)
        XCTAssertEqual(fixture.detail.state.value?.item.id, fixture.provider.seed.id)
    }

    /// Without the repeated load, the return refresh alone carries server changes.
    func testReturnRefreshUpdatesProgressAfterAPushedPage() async throws {
        let leaf = ContentRefreshRule(foregroundAfter: 0, surfaceReturnAfter: 0, action: .refreshWatchStateOnly)
        let coordinator = ContentRefreshCoordinator(profile: .init(
            home: .init(foregroundAfter: 0, surfaceReturnAfter: 0, action: .reloadHome),
            seriesDetail: .init(foregroundAfter: 0, surfaceReturnAfter: 0, action: .reloadSeriesContext),
            episodeDetail: leaf, movieDetail: leaf
        ))
        let fixture = try await DetailReturnFixture(coordinator: coordinator)
        defer { fixture.close() }
        try await fixture.waitForAppearances(1)
        try await fixture.observeQuietPeriod()
        XCTAssertNil(fixture.detail.state.value?.item.resumePosition)

        fixture.provider.advance(resumePosition: 900)
        fixture.probe.pushed = true
        try await waitUntil("page hidden by push") { fixture.probe.disappearances == 1 }
        fixture.probe.pushed = false
        try await fixture.waitForAppearances(2)

        try await waitUntil("refreshed progress") { fixture.detail.state.value?.item.resumePosition == 900 }
    }
}

@MainActor
private final class DetailReturnFixture {
    let provider = DetailReturnProvider()
    let probe = DetailReturnProbe()
    let detail: ItemDetailViewModel
    let window: UIWindow
    private let previous: UIWindow?

    init(coordinator: ContentRefreshCoordinator? = nil) async throws {
        detail = ItemDetailViewModel(
            provider: provider, itemID: provider.seed.id, initialItem: provider.seed,
            sourceAccountID: "fixture", onlineTrailerResolver: { _ in [] },
            playableVideoIDResolver: { _ in nil }, trailerCache: TrailerResolutionCache()
        )
        // Matches the mounted locale; a different language is a real reload.
        detail.updateMetadataLanguage(DetailReturnRoot.locale.identifier)
        await detail.load()
        XCTAssertEqual(provider.itemRequests, 1)
        try await waitUntil("active scene") {
            UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive }
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        previous = scene.windows.first(where: \.isKeyWindow)
        window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        window.rootViewController = UIHostingController(rootView: DetailReturnRoot(
            detail: detail, probe: probe, coordinator: coordinator
        ))
        window.makeKeyAndVisible()
    }

    func waitForAppearances(_ count: Int, file: StaticString = #filePath, line: UInt = #line) async throws {
        try await waitUntil("page appearance \(count)", file: file, line: line) { self.probe.appearances >= count }
    }

    /// A restarted appearance task requests the item within a few frames.
    func observeQuietPeriod() async throws {
        try await Task.sleep(for: .seconds(1))
    }

    func close() {
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        window.rootViewController = nil
        detail.suspendEnrichment()
        previous?.makeKeyAndVisible()
    }
}

@MainActor
private func waitUntil(
    _ state: String, file: StaticString = #filePath, line: UInt = #line, _ predicate: () -> Bool
) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !predicate(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertTrue(predicate(), "The detail return fixture did not reach: \(state)", file: file, line: line)
}

@MainActor @Observable
private final class DetailReturnProbe {
    var covered = false
    var pushed = false
    var appearances = 0
    var disappearances = 0
    var coverAppearances = 0
    let trailer = HeroTrailerController()
    let background = HeroBackgroundSettingsModel(store: InMemoryHeroBackgroundSettingsStore(
        HeroBackgroundSettings(homeTrailerEnabled: false, detailMode: .off)
    ))
}

private struct DetailReturnRoot: View {
    static let locale = Locale(identifier: "en_US")
    let detail: ItemDetailViewModel
    @Bindable var probe: DetailReturnProbe
    let coordinator: ContentRefreshCoordinator?

    var body: some View {
        NavigationStack {
            ItemDetailView(viewModel: detail, onPlay: { _ in }, onSelectChild: { _ in })
                .onAppear { probe.appearances += 1 }
                .onDisappear { probe.disappearances += 1 }
                .navigationDestination(isPresented: $probe.pushed) {
                    Text("Pushed page")
                }
        }
            .fullScreenCover(isPresented: $probe.covered) {
                Color.black.ignoresSafeArea()
                    .onAppear { probe.coverAppearances += 1 }
            }
            .environment(coordinator)
            .environment(probe.trailer)
            .environment(probe.background)
            .environment(\.themePalette, .dark)
            .environment(\.locale, Self.locale)
            .environment(\.scenePhase, .active)
    }
}

private final class DetailReturnProvider: MediaProvider, @unchecked Sendable {
    private let lock = NSLock()
    private var requests = 0
    private var serverResumePosition: TimeInterval?

    var itemRequests: Int { lock.withLock { requests } }
    func advance(resumePosition: TimeInterval) { lock.withLock { serverResumePosition = resumePosition } }
    var kind: ProviderKind { .jellyfin }
    var session: UserSession {
        UserSession(
            server: MediaServer(id: "fixture", name: "Fixture",
                               baseURL: URL(string: "https://fixture.invalid")!, provider: kind),
            userID: "fixture", userName: "Fixture", deviceID: "fixture", accessToken: ""
        )
    }
    var seed: MediaItem {
        MediaItem(id: "detail-return-movie", title: "Detail return", kind: .movie, runtime: 1800,
                  allowsTitleBasedMetadataMatching: false, sourceAccountID: "fixture")
    }
    func item(id: String) async throws -> MediaItem {
        let resume = lock.withLock {
            requests += 1
            return serverResumePosition
        }
        guard id == seed.id else { throw AppError.notFound }
        var item = seed
        item.resumePosition = resume
        item.playedPercentage = resume.map { $0 / 1800 }
        return item
    }
    func children(of itemID: String) async throws -> [MediaItem] { [] }
    func libraries() async throws -> [MediaLibrary] { [] }
    func continueWatching(limit: Int) async throws -> [MediaItem] { [] }
    func latest(limit: Int) async throws -> [MediaItem] { [] }
    func items(in containerID: String, kind: MediaItemKind, page: PageRequest) async throws -> MediaPage {
        MediaPage(items: [], startIndex: 0, totalCount: 0)
    }
    func search(query: String, limit: Int) async throws -> [MediaItem] { [] }
    func playbackInfo(for itemID: String) async throws -> PlaybackRequest { throw AppError.notFound }
    func reportPlayback(_ progress: PlaybackProgress, event: PlaybackEvent) async throws {}
    func imageURL(itemID: String, kind: ImageKind, maxWidth: Int?) -> URL? { nil }
}
#endif
