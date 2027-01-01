#if canImport(UIKit)
import CoreModels
@testable import EnginePlozzigen
import XCTest

@MainActor
final class PlozzigenForegroundGrantTests: XCTestCase {
    private final class Resolver: AuthenticatedHTTPResourceResolving {
        var token = "first"
        func resolve(_ locator: AuthenticatedHTTPPlaybackLocator) async throws -> URL {
            URL(string: "file:///missing-movie.mkv?token=\(token)")!
        }
    }

    func testForegroundReloadRefusesAURLWhoseTokenChanged() async throws {
        let resolver = Resolver()
        let engine = try PlozzigenVideoEngine(authenticatedHTTPResolver: resolver)
        engine.configureLiveOutput(.init(isAudible: false, sharesAudioSession: true, suppressesDisplayMatching: true))
        let locator = try AuthenticatedHTTPPlaybackLocator(
            provider: .silo, accountID: "account", credentialRevision: .init(), itemID: "movie",
            deliveryMode: .directFile,
            resource: AuthenticatedHTTPResource(pathBase: .serverRoot, path: "/movie.mkv")
        )
        await engine.load(request: PlaybackRequest(
            item: MediaItem(id: "movie", title: "Movie", kind: .movie), playbackSource: .authenticatedHTTP(locator)
        ), startPosition: 0)

        let unchanged = await reloadError(engine)
        XCTAssertNotEqual(unchanged as? AppError, .unauthorized)
        resolver.token = "second"
        let rotated = await reloadError(engine)
        XCTAssertEqual(rotated as? AppError, .unauthorized)
        engine.stop()
    }

    private func reloadError(_ engine: PlozzigenVideoEngine) async -> Error? {
        do { try await engine.reloadAfterForeground(); return nil } catch { return error }
    }
}
#endif
