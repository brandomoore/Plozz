import XCTest
import CoreModels
import CoreNetworking
@testable import ProviderPlex

final class PlexDiscoverMetadataTests: XCTestCase {
    private func makeSession() -> UserSession {
        UserSession(
            server: MediaServer(id: "srv", name: "Home", baseURL: URL(string: "https://plex.host:32400")!, provider: .plex),
            userID: "u1", userName: "Alice", deviceID: "d1", accessToken: "TOKEN"
        )
    }

    private let discoverPayload = """
    {"MediaContainer":{"size":1,"Metadata":[
      {"ratingKey":"5d7768265af944001f1f6977","type":"movie",
       "title":"2 Fast 2 Furious","year":2003,
       "guid":"plex://movie/5d7768265af944001f1f6977",
       "thumb":"/library/metadata/5d7768265af944001f1f6977/thumb/1",
       "art":"/library/metadata/5d7768265af944001f1f6977/art/2",
       "summary":"Ex-cop Brian teams up with an old friend to bring down a drug lord.",
       "Image":[
         {"type":"clearLogo","url":"/library/metadata/5d7768265af944001f1f6977/logo/3"},
         {"type":"backgroundSquare","url":"/library/metadata/5d7768265af944001f1f6977/squareArt/5"},
         {"type":"background","url":"/library/metadata/5d7768265af944001f1f6977/art/4"}
       ],
       "Genre":[{"tag":"Action"},{"tag":"Crime"}],
       "Role":[{"tag":"Paul Walker","role":"Brian O'Conner"},
               {"tag":"Tyrese Gibson","role":"Roman Pearce"}],
       "Rating":[{"image":"imdb://image.rating","type":"audience","value":5.9}],
       "Guid":[{"id":"imdb://tt0322259"},{"id":"tmdb://584"}]}
    ]}}
    """

    // MARK: - discoverMetadataID heuristic

    func testDiscoverMetadataIDResolvesGuidAndBareHex() {
        XCTAssertEqual(
            PlexClient.discoverMetadataID(from: "plex://movie/5d7768265af944001f1f6977"),
            "5d7768265af944001f1f6977"
        )
        XCTAssertEqual(
            PlexClient.discoverMetadataID(from: "5d7768265af944001f1f6977"),
            "5d7768265af944001f1f6977"
        )
    }

    func testDiscoverMetadataIDRejectsNumericRatingKeyAndSlugs() {
        XCTAssertNil(PlexClient.discoverMetadataID(from: "12345"))
        XCTAssertNil(PlexClient.discoverMetadataID(from: ""))
        XCTAssertNil(PlexClient.discoverMetadataID(from: "not-a-hex-id"))
    }

    // MARK: - item(id:) resolution

    func testItemWithDiscoverIDResolvesViaDiscoverHost() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/5d7768265af944001f1f6977", json: discoverPayload)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "5d7768265af944001f1f6977")

        XCTAssertEqual(item.title, "2 Fast 2 Furious")
        XCTAssertFalse((item.overview ?? "").isEmpty)
        XCTAssertEqual(item.genres, ["Action", "Crime"])
        XCTAssertEqual(item.cast.map(\.name), ["Paul Walker", "Tyrese Gibson"])
        XCTAssertEqual(item.providerIDs["PlexGuid"], "plex://movie/5d7768265af944001f1f6977")
        XCTAssertEqual(item.posterURL?.host, "discover.provider.plex.tv")
        XCTAssertEqual(item.backdropURL?.host, "discover.provider.plex.tv")
        XCTAssertEqual(item.heroBackdropURL?.host, "discover.provider.plex.tv")
        XCTAssertEqual(item.logoURL?.host, "discover.provider.plex.tv")
        let square = try XCTUnwrap(item.artworkReferences(for: .squareHero).first)
        guard case .remote(let squareURL) = square else { return XCTFail("Expected remote square art") }
        XCTAssertEqual(squareURL.host, "discover.provider.plex.tv")
        XCTAssertTrue(squareURL.path.contains("/squareArt/5"))
        XCTAssertTrue(
            item.artworkSelections
                .flatMap(\.references)
                .allSatisfy {
                    guard case let .remote(url) = $0 else { return false }
                    return url.host == "discover.provider.plex.tv"
                }
        )
        let host = stub.baseURL(forPathSuffix: "/library/metadata/5d7768265af944001f1f6977")?.host
        XCTAssertEqual(host, "discover.provider.plex.tv")
    }

    func testItemWithGuidIDResolvesViaDiscoverHost() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/5d7768265af944001f1f6977", json: discoverPayload)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "plex://movie/5d7768265af944001f1f6977")

        XCTAssertEqual(item.title, "2 Fast 2 Furious")
        let host = stub.baseURL(forPathSuffix: "/library/metadata/5d7768265af944001f1f6977")?.host
        XCTAssertEqual(host, "discover.provider.plex.tv")
    }

    func testItemWithNumericRatingKeyStaysOnLibraryHost() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/12345", json: """
        {"MediaContainer":{"size":1,"Metadata":[
          {"ratingKey":"12345","type":"movie","title":"Owned Movie","year":2020,
           "Media":[{"id":1,"Part":[{"id":2,"key":"/library/parts/2/file.mkv"}]}]}
        ]}}
        """)
        let provider = PlexProvider(session: makeSession(), http: stub)

        let item = try await provider.item(id: "12345")

        XCTAssertEqual(item.title, "Owned Movie")
        let host = stub.baseURL(forPathSuffix: "/library/metadata/12345")?.host
        XCTAssertEqual(host, "plex.host")
    }

    func testItemWithNumericRatingKeyNotFoundRethrows() async {
        let stub = StubHTTPClient()
        let provider = PlexProvider(session: makeSession(), http: stub)
        do {
            _ = try await provider.item(id: "999")
            XCTFail("expected notFound")
        } catch {
            XCTAssertEqual(error as? AppError, .notFound)
        }
    }

    // MARK: - discoverMetadata parse

    func testDiscoverMetadataParsesFullBody() async throws {
        let stub = StubHTTPClient()
        stub.stub(pathSuffix: "/library/metadata/5d7768265af944001f1f6977", json: discoverPayload)
        let client = PlexClient(
            baseURL: URL(string: "https://plex.host:32400")!,
            deviceProfile: PlexDeviceProfile(clientIdentifier: "dev1"),
            token: "TOKEN",
            http: stub
        )

        let dto = try await client.discoverMetadata(metadataID: "5d7768265af944001f1f6977")

        XCTAssertEqual(dto.title, "2 Fast 2 Furious")
        XCTAssertEqual(dto.summary?.isEmpty, false)
        XCTAssertEqual(dto.Genre?.compactMap(\.tag), ["Action", "Crime"])
        XCTAssertEqual(dto.Role?.compactMap(\.tag), ["Paul Walker", "Tyrese Gibson"])
    }
}
