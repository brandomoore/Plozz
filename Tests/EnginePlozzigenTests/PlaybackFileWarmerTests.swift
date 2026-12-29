import CoreModels
@testable import EngineTransport
import XCTest

@MainActor
final class PlaybackFileWarmerTests: XCTestCase {
    private let probe = WarmProbe()
    private var cleared = 0

    private func makeWarmer(isWarm: @escaping (URL) -> Bool = { _ in false }) -> PlaybackFileWarmer {
        PlaybackFileWarmer(
            fetch: { [probe] in await probe.fetch($0) }, isWarm: isWarm, clear: { self.cleared += 1 }
        )
    }

    private func locator(_ id: String) throws -> AuthenticatedHTTPPlaybackLocator {
        try AuthenticatedHTTPPlaybackLocator(
            provider: .jellyfin, accountID: "account", credentialRevision: .init(), itemID: id,
            deliveryMode: .directFile,
            resource: AuthenticatedHTTPResource(pathBase: .configuredBaseURL, path: "Videos/\(id)/stream.mkv")
        )
    }

    private func url(_ id: String) -> URL { URL(string: "https://server.test/Videos/\(id)/stream.mkv")! }

    func testPlayKeepsItsOwnDownloadButStopsAnotherTitles() async throws {
        let warmer = makeWarmer()
        await warmer.warm(try locator("a"), resolver: ImmediateResolver())
        await probe.waitForStart(url("a"))

        warmer.playbackWillOpen(url("a"))
        await warmer.warm(try locator("a"), resolver: ImmediateResolver())
        let kept = await probe.cancelled
        XCTAssertTrue(kept.isEmpty)
        let started = await probe.started
        XCTAssertEqual(started, [url("a")])

        warmer.playbackWillOpen(url("b"))
        await probe.waitForCancellation(url("a"))
    }

    func testLatestTitleReplacesTheEarlierOneAndDiscardStopsIt() async throws {
        let warmer = makeWarmer()
        await warmer.warm(try locator("a"), resolver: ImmediateResolver())
        await probe.waitForStart(url("a"))
        await warmer.warm(try locator("b"), resolver: ImmediateResolver())
        await probe.waitForStart(url("b"))
        await probe.waitForCancellation(url("a"))

        let before = cleared
        warmer.discard()
        await probe.waitForCancellation(url("b"))
        XCTAssertEqual(cleared, before + 1)
    }

    func testAnAddressThatArrivesAfterDiscardOrPlayIsNotFetched() async throws {
        let warmer = makeWarmer()
        for end in [{ warmer.discard() }, { warmer.playbackWillOpen(self.url("other")) }] {
            await warmer.warm(try locator("a"), resolver: ImmediateResolver(beforeReturning: end))
        }
        await warmer.warm(try locator("a"), resolver: ImmediateResolver()) { false }
        let started = await probe.started
        XCTAssertTrue(started.isEmpty)
    }

    func testAFileAlreadyHeldIsNotFetchedAgain() async throws {
        await makeWarmer(isWarm: { _ in true }).warm(try locator("a"), resolver: ImmediateResolver())
        let started = await probe.started
        XCTAssertTrue(started.isEmpty)
        XCTAssertEqual(cleared, 0)
    }
}

@MainActor
private final class ImmediateResolver: AuthenticatedHTTPResourceResolving {
    private let beforeReturning: @MainActor () -> Void
    init(beforeReturning: @escaping @MainActor () -> Void = {}) { self.beforeReturning = beforeReturning }

    func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
        beforeReturning()
        return URL(string: "https://server.test/\(locator.resource.path)")!
    }
}

private actor WarmProbe {
    private(set) var started: [URL] = []
    private(set) var cancelled: [URL] = []

    func fetch(_ url: URL) async {
        started.append(url)
        do { try await Task.sleep(for: .seconds(60)) } catch { cancelled.append(url) }
    }

    func waitForStart(_ url: URL) async { while !started.contains(url) { await Task.yield() } }
    func waitForCancellation(_ url: URL) async { while !cancelled.contains(url) { await Task.yield() } }
}
