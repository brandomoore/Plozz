import CoreModels
import Foundation
import XCTest
@testable import ProviderIPTV

/// An import leaves out SD `.avi` files and camcorder recordings of titles the panel also offers in another copy;
/// a low-grade copy that is the title's only one in its language stays.
final class IPTVLowGradeCopyTests: XCTestCase {
    func testImportHidesLowGradeCopiesOfTitlesWithAnotherCopy() async throws {
        IPTVFixture.state.reset()
        defer { IPTVFixture.state.reset() }
        let movies = """
        [{"stream_id":"1","name":"EN - Film (2020)","tmdb":"7","container_extension":"mkv"},
         {"stream_id":"2","name":"FR - Film (2020)","tmdb":"7","container_extension":"avi"},
         {"stream_id":"3","name":"EN-CAM - Film (2020)","tmdb":"7","container_extension":"mkv"},
         {"stream_id":"4","name":"FR - Solo (1999)","tmdb":"8","container_extension":"avi"},
         {"stream_id":"7","name":"EN - Film (2020)","tmdb":"7","container_extension":"avi"},
         {"stream_id":"5","name":"4K-EN - Film (2020)","tmdb":"7","container_extension":"mkv"},
         {"stream_id":"6","name":"EN-CAM - Premiere (2026)","tmdb":"9","container_extension":"mkv"}]
        """
        let series = """
        [{"series_id":"10","name":"EN - Show (2024)","tmdb":"70"},
         {"series_id":"11","name":"EN-CAM - Show (2024)","tmdb":"70"},
         {"series_id":"12","name":"IN-CAM - Show (2024)","tmdb":"70"}]
        """
        IPTVFixture.state.handler = { request in
            let action = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "action" }?.value
            let payload: String
            switch action {
            case nil: payload = #"{"user_info":{"auth":1,"status":"Active","allowed_output_formats":["m3u8"]}}"#
            case "get_vod_streams": payload = movies
            case "get_series": payload = series
            case "get_vod_categories", "get_series_categories", "get_live_categories", "get_live_streams": payload = "[]"
            default: throw URLError(.unsupportedURL)
            }
            return (200, ["Content-Type": "application/json"], Data(payload.utf8))
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let credential = try IPTVCredential(
            mode: .xtream, address: XCTUnwrap(URL(string: "https://provider.test")),
            username: "fixture-user", password: "fixture-password"
        )
        let session = try await IPTVProvider.signIn(
            credential: credential, name: "Fixture", deviceID: "fixture",
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        let provider = try IPTVProvider(
            context: .init(session: session, accountID: "account", credentialRevision: .init(),
                           localMediaContext: .init(accountID: "account", profileID: "fixture", profileNamespace: nil)),
            cacheDirectory: root, configuration: IPTVFixture.configuration()
        )
        addTeardownBlock { await provider.teardown() }

        let page = try await provider.items(in: "movies", kind: .movie, page: .init(limit: 50)).items
        XCTAssertEqual(Set(page.map(\.id)), ["movie:1", "movie:2", "movie:4", "movie:5", "movie:6"],
                       "The English .avi and CAM copies of Film go; its only French copy, Solo and Premiere stay.")
        let badges = Dictionary(uniqueKeysWithValues: page.map { ($0.id, $0.technicalBadges.map(\.label)) })
        XCTAssertEqual(badges["movie:5"], ["4K"])
        XCTAssertEqual(badges["movie:1"], [], "No 720p or 1080p is claimed for a name without 4K.")
        let shows = try await provider.items(in: "series", kind: .series, page: .init(limit: 50)).items
        XCTAssertEqual(Set(shows.map(\.id)), ["series:10", "series:12"])
    }
}
