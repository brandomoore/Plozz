import CoreModels
import XCTest
@testable import ProviderPlex

final class LibraryItemBatchTests: XCTestCase {
    private func provider(http: StubHTTPClient) -> PlexProvider {
        PlexProvider(session: .init(
            server: .init(id: "server", name: "Fixture", baseURL: URL(string: "https://fixture.test")!,
                          provider: .plex),
            userID: "viewer", userName: "Viewer", deviceID: "fixture", accessToken: "fixture"
        ), http: http)
    }

    func testTagBrowseUsesFreeformTagsNotGenreOrLabelAndKeepsTheRawCursor() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/sections/4/all", json: """
        {"MediaContainer":{"offset":20,"totalSize":24,"Metadata":[
          {"ratingKey":"1","type":"movie","title":"Other","Label":[{"tag":"Space"}],"Genre":[{"tag":"Space"}]},
          {"ratingKey":"2","type":"movie","title":"First","Tag":[{"tag":"SPACE"}]},
          {"ratingKey":"3","type":"movie","title":"Other","Tag":[{"tag":"Spacesuit"}]}
        ]}}
        """)
        let page = try await provider(http: http).taggedPage("Space", in: "4", kind: .movie, start: 20, limit: 3)
        XCTAssertEqual(page.items.map(\.id), ["2"])
        XCTAssertEqual(page.items.first?.libraryID, "4")
        XCTAssertEqual(page.nextOffset, 23)
        XCTAssertEqual(http.sentPaths, ["/library/sections/4/all"])
    }

    func testBatchRetainsNativeTitlesArtworkIdentityAndWatchState() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/metadata/1,2", json: """
        {"MediaContainer":{"Metadata":[
          {"ratingKey":"2","type":"show","title":"Curated series","Guid":[{"id":"tmdb://22"}]},
          {"ratingKey":"1","type":"movie","title":"Curated movie","Guid":[{"id":"tmdb://11"}],
           "thumb":"/library/metadata/1/thumb/1","viewCount":1,"viewOffset":37000,"duration":100000}
        ]}}
        """)
        let items = try await provider(http: http).libraryItems(ids: ["2", "1", "1"])
        XCTAssertEqual(items.map(\.title), ["Curated series", "Curated movie"])
        let movie = try XCTUnwrap(items.first { $0.id == "1" })
        XCTAssertEqual(movie.providerIDs.providerID(.tmdb), "11")
        XCTAssertFalse(movie.isPlayed)
        XCTAssertTrue(movie.hasBeenPlayed)
        XCTAssertEqual(movie.resumePosition, 37)
        XCTAssertNotNil(movie.posterURL)
        XCTAssertEqual(http.sentPaths, ["/library/metadata/1,2"])
        XCTAssertTrue(http.sentQueryItems[0].contains(.init(name: "includeGuids", value: "1")))
    }

    func testPartialBatchDoesNotSynthesizeMissingCards() async throws {
        let http = StubHTTPClient()
        http.stub(pathSuffix: "/library/metadata/1,2", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"2","type":"movie","title":"Native"}]}}
        """)
        let items = try await provider(http: http).libraryItems(ids: ["1", "2"])
        XCTAssertEqual(items.map(\.id), ["2"])
    }

    func testEpisodeDownloadBatchMatchesIndividualDetailEvenWhenSeasonChildrenAreSparse() async throws {
        let http = StubHTTPClient()
        let episode = """
        {"ratingKey":"1","type":"episode","title":"Pilot","Media":[
          {"id":101,"height":1080,"Part":[{"key":"/library/parts/11/file","file":"Pilot.HD.mkv"}]},
          {"id":102,"height":2160,"Part":[{"key":"/library/parts/12/file","file":"Pilot.UHD.mkv"}]}]}
        """
        http.stub(pathSuffix: "/library/metadata/3/children", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"1","type":"episode","title":"Pilot",
          "Media":[{"id":101,"height":1080}]}]}}
        """)
        http.stub(pathSuffix: "/library/metadata/1,2", json: """
        {"MediaContainer":{"Metadata":[{"ratingKey":"2","type":"episode","title":"Second"},\(episode)]}}
        """)
        http.stub(pathSuffix: "/library/metadata/1", json: """
        {"MediaContainer":{"Metadata":[\(episode)]}}
        """)
        let source: any DownloadVersionBatchProviding = provider(http: http)
        let children = try await source.children(of: "3")
        XCTAssertFalse(try XCTUnwrap(children.first).hasMultipleVersions)
        let batch = try await source.downloadVersionItems(ids: ["1", "2"])
        let exact = try XCTUnwrap(batch.first { $0.id == "1" })
        let detail = try await source.item(id: "1")
        XCTAssertEqual(exact.versions, detail.versions)
        XCTAssertEqual(exact.versions.map(\.playbackMediaSourceID), ["101", "102"])
        XCTAssertEqual(exact.versions.map(\.fileName), ["Pilot.HD.mkv", "Pilot.UHD.mkv"])
    }

    func testUnexpectedMissingAndDuplicateRatingKeysFail() async {
        for records in [
            #"[{"ratingKey":"3","type":"movie"}]"#,
            #"[{"type":"movie"}]"#,
            #"[{"ratingKey":"1","type":"movie"},{"ratingKey":"1","type":"movie"}]"#
        ] {
            let http = StubHTTPClient()
            http.stub(pathSuffix: "/library/metadata/1", json: #"{"MediaContainer":{"Metadata":\#(records)}}"#)
            do {
                _ = try await provider(http: http).libraryItems(ids: ["1"])
                XCTFail("Unrequested or ambiguous metadata must be rejected.")
            } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
        }
    }

    func testOnlyBoundedNativeRatingKeysCanEnterBatchPath() async throws {
        let http = StubHTTPClient()
        let provider = provider(http: http)
        let empty = try await provider.libraryItems(ids: [])
        XCTAssertTrue(empty.isEmpty)
        for ids in [[""], ["1,2"], ["1/2"], ["plex:discover:123"], (0..<51).map(String.init)] {
            do {
                _ = try await provider.libraryItems(ids: ids)
                XCTFail("Invalid request must fail before transport.")
            } catch { XCTAssertEqual(error as? AppError, .invalidResponse) }
        }
        XCTAssertTrue(http.sentPaths.isEmpty)
    }
}
